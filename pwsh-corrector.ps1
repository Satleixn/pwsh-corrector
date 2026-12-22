# pwsh-corrector: checks a PowerShell command written by an AI agent before it runs.
#   pwsh -File pwsh-corrector.ps1 on|off|status
#   'command text' | pwsh -File pwsh-corrector.ps1 check
#   pwsh -File pwsh-corrector.ps1 hook -Agent claude|codex|agy|opencode    (hook JSON on stdin)
# Dot-source it to use Test-PwshCommand directly.
param(
    [Parameter(Position = 0)][ValidateSet('hook', 'check', 'on', 'off', 'status')][string]$Action = 'status',
    [ValidateSet('claude', 'codex', 'agy', 'opencode')][string]$Agent = 'claude'
)

$MinVersion = [version]'7.4'
# The path every clean command takes uses .NET instead of cmdlets: loading the first cmdlet module costs
# about 100 ms. For the same reason it avoids -like, whose first use costs about 80 ms.
$StateFile = [IO.Path]::Combine($HOME, '.pwsh-corrector', 'disabled')
$OnWindows = $IsWindows

$DeleteNames = 'Remove-Item', 'rm', 'del', 'erase', 'rd', 'rmdir', 'ri'
$LocationNames = 'Set-Location', 'cd', 'chdir', 'sl', 'Push-Location', 'pushd'
$FileNames = $DeleteNames + $LocationNames + 'Get-Content', 'gc', 'cat', 'type', 'Set-Content', 'sc', 'Add-Content', 'ac',
    'Out-File', 'Tee-Object', 'tee', 'Get-ChildItem', 'gci', 'ls', 'dir', 'New-Item', 'ni', 'mkdir', 'md', 'Copy-Item', 'cp',
    'copy', 'cpi', 'Move-Item', 'mv', 'move', 'mi', 'Get-Item', 'gi', 'Test-Path'
$SwitchNames = 'Recurse', 'Force', 'WhatIf', 'Confirm', 'PassThru', 'Verbose', 'Debug', 'File', 'Directory', 'Name', 'Hidden',
    'Append', 'Raw', 'NoNewline', 'NoClobber', 'Container', 'AsByteStream'
$BashEnvNames = 'PATH', 'USER', 'USERNAME', 'USERPROFILE', 'TEMP', 'TMP', 'APPDATA', 'LOCALAPPDATA', 'JAVA_HOME', 'ANDROID_HOME'

# Our own wording, because the parser's messages follow the system language.
$ParseHints = @{
    InvalidVariableReferenceWithDrive     = 'A ":" right after a variable name is read as a drive. Write ${name}: instead of $name:.'
    TerminatorExpectedAtEndOfString       = 'A string is never closed. Check for unescaped or curly quotes inside it; for long text use a here-string: @''...''@.'
    WhitespaceBeforeHereStringFooter      = 'The closing ''@ or "@ of a here-string must be the first characters on its line.'
    UnexpectedCharactersAfterHereStringHeader = 'Nothing may follow @'' or @" on the line that opens a here-string.'
    MissingOpenParenthesisInIfStatement   = 'This is bash. In PowerShell: if (Test-Path file) { ... }'
    MissingOpenParenthesisAfterKeyword    = 'This is bash. In PowerShell: foreach ($f in Get-ChildItem *.txt) { ... } or while (...) { ... }'
    RedirectionNotSupported               = 'PowerShell has no < or << redirection. Pipe the text in: @''...''@ | command'
    MissingFileSpecification              = 'Bad redirection. PowerShell has no <<; use @''...''@ | command. For stderr use 2>&1 or [Console]::Error.WriteLine().'
    UnexpectedToken                       = 'If the line starts with a quoted program path, call it with &: & "C:\path\app.exe" args. Otherwise look for an extra quote or bracket.'
}

function New-Finding($Id, $Severity, $Extent, $Hint, $Fix) {
    [pscustomobject]@{
        Id = $Id; Severity = $Severity; Line = $Extent.StartLineNumber; Column = $Extent.StartColumnNumber
        Text = $Extent.Text; Fix = $Fix; Hint = $Hint
    }
}

# Extent for rules that match on the text instead of the AST.
function New-Extent([string]$Command, [int]$Start, [int]$Length) {
    $before = $Command.Substring(0, $Start)
    [pscustomobject]@{
        StartLineNumber   = $before.Split("`n").Count
        StartColumnNumber = $Start - $before.LastIndexOf("`n")
        Text              = $Command.Substring($Start, $Length)
    }
}

# The value of an argument when it is certain: constants, $HOME, $PWD, $env:X, and variables assigned one known value.
function Resolve-Value($Ast, $Known, [string]$Cwd) {
    if ($Ast -is [Management.Automation.Language.StringConstantExpressionAst]) { return $Ast.Value }
    if ($Ast -is [Management.Automation.Language.VariableExpressionAst]) {
        $name = $Ast.VariablePath.UserPath
        if ($Known.ContainsKey($name)) { return $Known[$name] }
        if ($name -eq 'HOME') { return $HOME }
        if ($name -eq 'PWD') { return $Cwd ? $Cwd : $null }
        if ($name -match '^env:') { return [Environment]::GetEnvironmentVariable($name.Substring(4)) }
        return $null
    }
    if ($Ast -is [Management.Automation.Language.ExpandableStringExpressionAst]) {
        $text = $Ast.Extent.Text
        if ($Ast.StringConstantType -eq 'DoubleQuoted') { $text = $text.Substring(1, $text.Length - 2) }
        foreach ($nested in $Ast.NestedExpressions) {
            $value = Resolve-Value $nested $Known $Cwd
            if ($null -eq $value) { return $null }
            $text = $text.Replace($nested.Extent.Text, $value)
        }
        return $text
    }
    return $null
}

# Splits a file command into its path arguments and switches, without resolving the command.
function Get-FileArguments($CommandAst) {
    $paths = [Collections.Generic.List[object]]::new()
    $info = @{ Paths = $paths; Recurse = $false; Stop = $false }
    $elements = $CommandAst.CommandElements
    $maxPositional = $elements[0].Extent.Text -in 'Copy-Item', 'cp', 'copy', 'cpi', 'Move-Item', 'mv', 'move', 'mi' ? 2 : 1
    $positional = 0
    for ($i = 1; $i -lt $elements.Count; $i++) {
        $element = $elements[$i]
        $kind = 'Positional'
        if ($element -is [Management.Automation.Language.CommandParameterAst]) {
            $name = $element.ParameterName
            if ($name -match '^r(ec|ecurse|ecur|ecu)?$') { $info.Recurse = $true; continue }
            if (-not $element.Argument -and $SwitchNames.Where({ $_.StartsWith($name, 'OrdinalIgnoreCase') }) -and $name -notmatch '^(p|pa|f|d)$') { continue }
            $value = $element.Argument
            if (-not $value) { $i++; if ($i -ge $elements.Count) { break }; $value = $elements[$i] }
            if ($name -in 'ErrorAction', 'ea') { $info.Stop = $value.Extent.Text.Trim("'", '"') -eq 'Stop'; continue }
            $kind = switch -Regex ($name) { '^(l.*|psp.*)$' { 'LiteralPath' } '^(p|pa|pat|path|dest.*|filep.*)$' { 'Path' } default { $null } }
            if (-not $kind) { continue }
            $element = $value
        } elseif (++$positional -gt $maxPositional) { continue }
        $items = $element -is [Management.Automation.Language.ArrayLiteralAst] ? $element.Elements : @($element)
        foreach ($item in $items) { $paths.Add([pscustomobject]@{ Kind = $kind; Ast = $item }) }
    }
    return $info
}

function Test-PwshCommand {
    param([string]$Command, [string]$Cwd)

    $found = [Collections.Generic.List[object]]::new()
    $tokens = $null; $parseErrors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)

    # --- Rules on tokens: they still work when the command does not parse, and explain why it does not.
    $masked = [Text.StringBuilder]::new($Command)
    foreach ($token in $tokens) {
        $isString = $token -is [Management.Automation.Language.StringToken] -and $token.Kind -ne 'Generic'
        if ($isString -or $token.Kind -eq 'Comment') {
            for ($i = $token.Extent.StartOffset; $i -lt $token.Extent.EndOffset; $i++) {
                if ($Command[$i] -notin "`r", "`n") { $masked[$i] = [char]'x' }
            }
        }
        if ($token.Kind -notin 'StringExpandable', 'StringLiteral') { continue }
        $text = $token.Text
        if ($text.Length -lt 2) { continue }
        $rest = $Command.Substring($token.Extent.EndOffset)

        if ($token.Kind -eq 'StringExpandable' -and $text.EndsWith('\"')) {
            $looksLikePath = $text -match '^"([A-Za-z]:|\\|\.|\$)[^"]*\\"$'
            if ($rest -match '^[\p{L}\d_$\\%<#]' -or (-not $looksLikePath -and $text.Length -gt 3 -and $rest.Contains('\"'))) {
                $at = $token.Extent.EndOffset - 2
                $found.Add((New-Finding 'PSC013' 'error' (New-Extent $Command $at 2) `
                    'Backslash does not escape a quote in PowerShell; the string ends here. Escape every inner quote with a backtick, or put the text in single quotes or a here-string (@''...''@ | program -).' '`"'))
                break  # everything after this point is tokenized wrongly
            }
        }
        $curly = '[\u201C\u201D\u201E\u2018\u2019\u201A\u201B]'
        if (($text[0] -match $curly) -ne ($text[-1] -match $curly)) {
            $found.Add((New-Finding 'PSC007' 'error' $token.Extent `
                'PowerShell treats curly quotes as string delimiters, so this string is cut short. Put the text in a single-quoted here-string (@''...''@), or in the other kind of straight quote.'))
            break
        }
    }
    $masked = $masked.ToString()
    foreach ($m in [regex]::Matches($masked, '`(?<gap>[ \t]+)(?=\r?\n)')) {
        $found.Add((New-Finding 'PSC016' 'error' (New-Extent $Command $m.Index $m.Length) `
            'A space after the backtick cancels the line continuation, so the next line runs as a separate command. Remove the trailing space.' '`'))
    }
    foreach ($m in [regex]::Matches($masked, '(?<![\w`])`(?<cmd>[A-Za-z][^`\r\n]*)`(?=[\s;|)]|$)')) {
        $inner = $Command.Substring($m.Groups['cmd'].Index, $m.Groups['cmd'].Length)
        $found.Add((New-Finding 'PSC005' 'error' (New-Extent $Command $m.Index $m.Length) `
            'Backticks escape characters in PowerShell; they do not run a command.' "`$($inner)"))
    }
    foreach ($m in [regex]::Matches($masked, '&>')) {
        $found.Add((New-Finding 'PSC026' 'error' (New-Extent $Command $m.Index 2) `
            'In PowerShell & starts a background job, so &> loses the output and creates an empty file.' '*>'))
    }

    if ($parseErrors.Count) {
        if (-not $found.Count) {
            foreach ($e in $parseErrors | Select-Object -First 3) {
                $hint = $ParseHints[$e.ErrorId]
                if (-not $hint) { $hint = 'Syntax error: ' + ($e.ErrorId -creplace '(?<=[a-z])(?=[A-Z])', ' ').ToLowerInvariant() + '.' }
                if ($e.Extent.Text -match '^\[' -or $e.ErrorId -eq 'MissingTypename') { $hint += ' For a bash [ ] or [[ ]] test use Test-Path, -eq or -match.' }
                # The parser often points at one character, so show the text around it.
                $line = $e.Extent.StartScriptPosition.Line
                $from = [Math]::Max(0, $e.Extent.StartColumnNumber - 41)
                $around = $line.Substring($from, [Math]::Min(80, $line.Length - $from))
                $found.Add([pscustomobject]@{
                    Id = 'PSC001'; Severity = 'error'; Line = $e.Extent.StartLineNumber; Column = $e.Extent.StartColumnNumber
                    Text = $around; Fix = $null; Hint = $hint
                })
            }
        }
        return Select-Enabled $found $tokens
    }

    # --- Rules on the AST.
    $all = $ast.FindAll({ $true }, $true)
    $assigned = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $functions = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $known = @{}; $stopAt = [int]::MaxValue; $commands = [Collections.Generic.List[object]]::new(); $openScope = $false
    foreach ($node in $all) {
        switch ($node.GetType().Name) {
            'AssignmentStatementAst' {
                $targets = $node.Left.FindAll({ $args[0] -is [Management.Automation.Language.VariableExpressionAst] }, $true)
                foreach ($v in $targets) {
                    $name = $v.VariablePath.UserPath -replace '^(script|global|local|private):', ''
                    $isFirst = $assigned.Add($name)
                    $value = $null
                    if ($isFirst -and $node.Operator -eq 'Equals' -and $node.Left -is [Management.Automation.Language.VariableExpressionAst] -and
                        $node.Right -is [Management.Automation.Language.CommandExpressionAst]) {
                        $value = Resolve-Value $node.Right.Expression $known $Cwd
                    }
                    if ($name -eq 'ErrorActionPreference' -and $value -eq 'Stop') { $stopAt = [Math]::Min($stopAt, $node.Extent.StartOffset) }
                    if ($null -ne $value) { $known[$name] = $value } elseif (-not $isFirst -or $known.ContainsKey($name)) { $known.Remove($name) }
                }
            }
            'ForEachStatementAst' { [void]$assigned.Add($node.Variable.VariablePath.UserPath) }
            'ParameterAst' { [void]$assigned.Add($node.Name.VariablePath.UserPath) }
            'FunctionDefinitionAst' { [void]$functions.Add($node.Name) }
            'CommandAst' {
                $commands.Add($node)
                # These can create variables we cannot see.
                if ($node.InvocationOperator -eq 'Dot' -or $node.GetCommandName() -in 'Set-Variable', 'New-Variable', 'sv', 'nv', 'Invoke-Expression', 'iex') { $openScope = $true }
                foreach ($p in $node.CommandElements) {
                    if ($p -is [Management.Automation.Language.CommandParameterAst] -and $p.ParameterName -match '^(Out|Error|Pipeline|Warning|Information)Variable$|^[oepwi]v$') {
                        $next = $p.Argument ? $p.Argument : $node.CommandElements[$node.CommandElements.IndexOf($p) + 1]
                        if ($next) { [void]$assigned.Add($next.Extent.Text.Trim('+', "'", '"')) }
                    }
                }
            }
            'FileRedirectionAst' {
                if ($OnWindows -and $node.Location.Extent.Text.Trim("'", '"') -eq '/dev/null') {
                    $found.Add((New-Finding 'PSC004' 'error' $node.Location.Extent 'Windows has no /dev/null.' '$null'))
                }
            }
            'VariableExpressionAst' {
                $name = $node.VariablePath.UserPath
                if ($name -cin $BashEnvNames -and -not $assigned.Contains($name) -and -not $openScope) {
                    $env = $OnWindows -and $name -ceq 'USER' ? 'USERNAME' : $name
                    $found.Add((New-Finding 'PSC024' 'error' $node.Extent 'This is an empty PowerShell variable, not the environment variable.' "`$env:$env"))
                }
                if ($name -match '^\d+$' -and $node.Parent -is [Management.Automation.Language.ExpandableStringExpressionAst]) {
                    $found.Add((New-Finding 'PSC014' 'warning' $node.Extent 'Inside double quotes this expands to nothing. Escape the $ or use single quotes.' "``$($node.Extent.Text)"))
                }
            }
        }
        if ($node.GetType().Name -in 'PipelineAst', 'PipelineChainAst' -and $node.Background -and
            $Command.Substring($node.Extent.EndOffset - 1).TrimStart('&')[0] -ne '>') {
            $found.Add((New-Finding 'PSC026' 'warning' $node.Extent 'The trailing & runs this as a background job: its output is not shown and it ends with this shell.'))
        }
    }

    $virtualCwd = $Cwd
    $unproven = $null  # the last cd that may fail and leave later commands in the wrong folder
    foreach ($c in $commands) {
        $first = $c.CommandElements[0]
        $name = $c.GetCommandName()
        if (-not $name) { $name = $first.Extent.Text }
        if ($functions.Contains($name)) { continue }
        $second = $c.CommandElements.Count -gt 1 ? $c.CommandElements[1].Extent.Text : ''

        # bash commands and syntax
        if ($name -ceq 'export') {
            $fix = $second -match '^(?<n>[A-Za-z_]\w*)=(?<v>.*)$' ? "`$env:$($Matches.n) = $($Matches.v -match '^[''"]' ? $Matches.v : "'$($Matches.v)'")" : $null
            if ($second -match '\$') { $fix = $null }
            $found.Add((New-Finding 'PSC002' 'error' $c.Extent 'export is bash. Set environment variables with $env:NAME = ''value''.' $fix))
            continue
        }
        if ($first.Extent.Text -cmatch '^(?<n>[A-Za-z_]\w*)=(?<v>.*)$') {
            $value = $Matches.v -match '^[''"$]' ? $Matches.v : "'$($Matches.v)'"
            $fix = $second ? "`$env:$($Matches.n) = $value;" : "`$$($Matches.n) = $value"
            $found.Add((New-Finding 'PSC003' 'error' $first.Extent 'NAME=value is bash. PowerShell runs this as a command name.' $fix))
            continue
        }
        if ($name -match '^powershell(\.exe)?$') {
            $found.Add((New-Finding 'PSC008' 'error' $first.Extent 'This starts Windows PowerShell 5.1, which has different syntax and encoding.' 'pwsh'))
        }
        $bashHint = switch -CaseSensitive -Regex ("$name $second") {
            '^unset \w' { 'Use Remove-Item Env:NAME.'; break }
            '^set [-+][euxo]+$' { 'Use $ErrorActionPreference = ''Stop'' instead of set -e.'; break }
            '^source \S' { 'Use . ./script.ps1 to run a PowerShell script in this scope.'; break }
            '^test -[a-z]$' { if ($OnWindows) { 'Use Test-Path, for example if (Test-Path file) { ... }.' }; break }
            '^(true|false) ' { if ($OnWindows) { 'There is no true/false command. Drop "|| true"; use -ErrorAction Ignore to ignore errors.' }; break }
        }
        if ($bashHint) { $found.Add((New-Finding 'PSC027' 'error' $c.Extent "$name is a bash command. $bashHint")) }

        if ($name -cin 'rm', 'ls', 'cp', 'mv', 'cat' -and ($alias = Get-Alias -Name $name -ErrorAction Ignore)) {
            $cmdlet = Get-Command -Name $alias.Definition  # also loads its module, which $alias.ResolvedCommand does not
            foreach ($p in $c.CommandElements) {
                if ($p -isnot [Management.Automation.Language.CommandParameterAst] -or $p.ParameterName -cnotmatch '^[a-zA-Z]{1,4}$' -or $p.ParameterName -cmatch '^[A-Z][a-z]+$') { continue }
                $flag = $p.ParameterName
                $matching = $cmdlet.Parameters.Values.Where({ $_.Name.StartsWith($flag, 'OrdinalIgnoreCase') -or $flag -in $_.Aliases })
                if ($matching.Count -eq 1 -or $matching.Where({ $flag -in $_.Aliases -or $_.Name -eq $flag }).Count) { continue }
                $map = $name -ceq 'ls' ? @{ a = '-Force'; l = ''; h = ''; t = '' } : @{ r = '-Recurse'; f = '-Force'; v = '-Verbose' }
                $parts = foreach ($ch in $flag.ToCharArray()) { $map.ContainsKey("$ch") ? $map["$ch"] : '?' }
                $fix = $parts -contains '?' ? $null : (($parts | Where-Object { $_ } | Select-Object -Unique) -join ' ')
                $hint = "$name is an alias of $($cmdlet.Name), which has no -$flag."
                if ($fix -eq '') { $fix = $null; $hint += ' Remove it.' }
                $found.Add((New-Finding 'PSC009' 'error' $p.Extent $hint $fix))
            }
        }

        # arguments to native programs
        $elements = $c.CommandElements
        $firstInPipe = $c.Parent -isnot [Management.Automation.Language.PipelineAst] -or $c.Parent.PipelineElements[0] -eq $c
        for ($i = 1; $i -lt $elements.Count; $i++) {
            if ($firstInPipe -and $elements[$i].Extent.Text -match '^@[''"]' -and $elements[$i - 1].Extent.Text -match '^(-|--?[\w-]+=-)$') {
                $before = ($elements[0..($i - 1)].Extent.Text) -join ' '
                $found.Add((New-Finding 'PSC006' 'error' $elements[$i - 1].Extent "The here-string after - is passed as an argument, not as stdin. Pipe it in: @'...'@ | $before"))
            }
        }
        $last = $elements[-1]
        if ($last.Extent.Text -ceq '\' -and $elements.Count -gt 1 -and $name -notin $FileNames -and $Command.Substring($last.Extent.EndOffset) -match '^[ \t]*\r?\n') {
            $found.Add((New-Finding 'PSC025' 'error' $last.Extent 'A trailing \ does not continue the line, so the next line runs as a separate command.' '`'))
        }
        if ($OnWindows) {
            foreach ($e in $elements) {
                if ($e -isnot [Management.Automation.Language.StringConstantExpressionAst] -or -not $e.Value.Contains('"')) { continue }
                if (Test-BatchFile $name) {
                    $found.Add((New-Finding 'PSC015' 'warning' $e.Extent 'Double quotes inside an argument are lost when the program is a .cmd or .bat file. Pass the text through a file or stdin.'))
                }
                break
            }
        }

        # nested shells
        if ($name -match '^(pwsh|powershell|cmd)(\.exe)?$' -and $c.Extent.Text -match '\s(-c|-Command|/c|/k)\s+(?<inner>.+)$') {
            if ($Matches.inner -match '(^|[\s"''&|;(`])(rd|rmdir|del|erase|rm|ri|Remove-Item)\s') {
                $found.Add((New-Finding 'PSC020' 'error' $c.Extent 'Deleting through a nested shell: quotes are parsed twice, and a path with spaces can be split and delete the wrong folder. Call Remove-Item -LiteralPath directly.'))
            } elseif ($elements.Where({ $_ -is [Management.Automation.Language.ExpandableStringExpressionAst] -or $_.StringConstantType -eq 'DoubleQuoted' })) {
                $found.Add((New-Finding 'PSC010' 'warning' $first.Extent 'Nested shell with a double-quoted command: variables expand and quotes are parsed twice. Run the command directly, or use single quotes or a script file.'))
            }
        }

        if ($name -notin $FileNames) { continue }
        $file = Get-FileArguments $c
        $isDelete = $name -in $DeleteNames
        $isLocation = $name -in $LocationNames

        foreach ($p in $file.Paths) {
            $text = $p.Ast.Extent.Text
            if ($OnWindows -and $text -match '^(?<q>[''"]?)(?<root>/(?<drive>[A-Za-z])(?=/)|/(tmp|home|usr|etc|var|opt|mnt|dev)(?=/|[''"]|$))(?<rest>.*)$') {
                $fix = if ($Matches.drive) { "$($Matches.q)$($Matches.drive.ToUpperInvariant()):$($Matches.rest)" }
                elseif ($Matches.root -eq '/tmp') { '"$env:TEMP' + $Matches.rest.TrimEnd("'", '"') + '"' }
                elseif ($text.Trim("'", '"') -eq '/dev/null') { '$null' }
                $found.Add((New-Finding 'PSC023' 'error' $p.Ast.Extent 'On Windows a path starting with / means the root of the current drive.' $fix))
                continue
            }
            if (-not ($isDelete -or $isLocation)) { continue }

            foreach ($v in $p.Ast.FindAll({ $args[0] -is [Management.Automation.Language.VariableExpressionAst] }, $true)) {
                $var = $v.VariablePath.UserPath -replace '^(script|global|local|private|using):', ''
                if ($var -match '^env:') { $missing = -not $assigned.Contains($var) -and -not [Environment]::GetEnvironmentVariable($var.Substring(4)) }
                elseif ($v.VariablePath.IsDriveQualified) { $missing = $false }
                else {
                    $missing = -not $openScope -and -not $assigned.Contains($var) -and $var -notin '_', 'PSItem', 'this', 'args', 'input', 'Matches', 'PSScriptRoot', 'PSCommandPath' -and
                        -not (Get-Variable -Name $var -Scope Global -ErrorAction Ignore)
                }
                if ($missing) {
                    $found.Add((New-Finding 'PSC017' 'error' $v.Extent "$($v.Extent.Text) has no value in this command (variables do not survive between tool calls), so the path collapses, for example to the drive root. Assign it first or write the full path."))
                }
            }
        }

        if ($isDelete) {
            foreach ($p in $file.Paths) {
                $text = $p.Ast.Extent.Text
                $value = Resolve-Value $p.Ast $known $Cwd
                if ($p.Kind -ne 'LiteralPath' -and $p.Ast -is [Management.Automation.Language.StringConstantExpressionAst] -and $value -match '(?<!`)\[[^\]]+\]') {
                    $fix = $p.Kind -eq 'Positional' -and $value -notmatch '[*?]' ? "-LiteralPath $text" : $null
                    $found.Add((New-Finding 'PSC018' 'error' $p.Ast.Extent 'With -Path, [ ] is a wildcard: this deletes other files and not the one named. Use -LiteralPath.' $fix))
                }
                if ($null -eq $value) {
                    # Unknown value, but a string that starts with plain text is still a known relative path.
                    if ($p.Ast -isnot [Management.Automation.Language.ExpandableStringExpressionAst] -or $text -match '^"\$') { continue }
                    $value = $text.Trim('"')
                }
                $plain = $value.Replace('/', '\')
                $homePath = $HOME.Replace('/', '\')
                $isRoot = $plain -match '^([A-Za-z]:)?\\*\*?$' -and $plain -notin '', '*' -or
                    $plain -match '^~\\*\*?$' -or $plain.TrimEnd('*').TrimEnd('\') -eq $homePath -or
                    $plain -match '^[A-Za-z]:\\+(Windows|Users|Program Files( \(x86\))?|ProgramData)(\\\*?)?$' -or
                    (-not $OnWindows -and $plain -match '^\\(etc|usr|home|bin|lib|var|root|opt|boot|Users|System|Library|Applications)(\\\*?)?$')
                $isRelative = $plain -notmatch '^([A-Za-z]:|\\|~|\w{2,}:)'
                if ($file.Recurse -and $isRoot) {
                    $found.Add((New-Finding 'PSC019' 'error' $p.Ast.Extent 'This deletes a whole drive, home or system folder. Name the exact subfolder.'))
                } elseif ($isRelative -and $unproven -and -not (Test-SameChain $unproven $c)) {
                    $found.Add((New-Finding 'PSC022' 'error' $unproven.Extent 'If this cd fails, the delete after it still runs, in the old folder. && protects only the command right after it.' "$($unproven.Extent.Text) -ErrorAction Stop"))
                    $unproven = $null
                } elseif ($file.Recurse -and ($plain -match '^(\.\\?|\*|\.\\\*)$' -or $plain -match '(^|\\)\.\.(\\|$)')) {
                    $found.Add((New-Finding 'PSC021' 'error' $p.Ast.Extent 'What this deletes depends on the current folder. Use an absolute path.'))
                }
            }
        }

        if ($isLocation -and $file.Paths.Count) {
            $rest = $Command.Substring($c.Extent.EndOffset)
            if ($file.Stop -or $c.Extent.StartOffset -gt $stopAt -or $rest -notmatch '[^\s;)}]' -or (Test-GuardedByTestPath $c)) { $unproven = $null; continue }
            $target = Resolve-Value $file.Paths[0].Ast $known $virtualCwd
            if (-not $target -or $target.StartsWith('\\') -or $target -in '-', '+') { $unproven = $c; $virtualCwd = $null; continue }
            $target = $target -replace '^~', $HOME.Replace('$', '$$')
            $rooted = $target -match '^([A-Za-z]:[\\/]|/|\w{2,}:)'
            if (-not $rooted) {
                if (-not $virtualCwd) { $unproven = $c; continue }
                $target = [IO.Path]::Combine($virtualCwd, $target)
            }
            $exists = $target -match '^\w{2,}:' ? (Test-Path -LiteralPath $target) : [IO.Directory]::Exists($target)
            if ($exists) { $virtualCwd = $target; $unproven = $null; continue }
            # It may be created earlier in the same command, and the hook's cwd may not be the shell's.
            $leaf = [IO.Path]::GetFileName($target.TrimEnd('\', '/'))
            if (-not $rooted -or $Command.Substring(0, $c.Extent.StartOffset).Contains($leaf)) { $unproven = $c; $virtualCwd = $null; continue }
            $found.Add((New-Finding 'PSC022' 'error' $file.Paths[0].Ast.Extent 'This folder does not exist. The cd fails, but the commands after it still run, in the old folder. Correct the path.'))
            $unproven = $null; $virtualCwd = $null
        }
    }
    return Select-Enabled $found $tokens
}

# Is this program a .cmd or .bat file? Searches PATH directly because the first Get-Command call costs about 90 ms.
function Test-BatchFile([string]$Name) {
    if ($Name -match '\.(cmd|bat)$') { return $true }
    if ($Name -match '[\\/]|\.\w+$|^\w+-\w+$') { return $false }
    foreach ($dir in $env:PATH.Split(';', [StringSplitOptions]::RemoveEmptyEntries)) {
        foreach ($ext in '.ps1', '.com', '.exe', '.bat', '.cmd') {
            if ([IO.File]::Exists([IO.Path]::Combine($dir, $Name + $ext))) { return $ext -in '.bat', '.cmd' }
        }
    }
    return $false
}

# cd X && rm Y: the delete is skipped when the cd fails.
function Test-SameChain($Location, $Delete) {
    for ($node = $Location.Parent; $node; $node = $node.Parent) {
        if ($node -is [Management.Automation.Language.PipelineChainAst] -and $node.Operator -eq 'AndAnd' -and
            $Delete.Extent.StartOffset -ge $node.Extent.StartOffset -and $Delete.Extent.EndOffset -le $node.Extent.EndOffset) { return $true }
    }
    return $false
}

function Test-GuardedByTestPath($CommandAst) {
    for ($node = $CommandAst.Parent; $node; $node = $node.Parent) {
        if ($node -is [Management.Automation.Language.IfStatementAst] -and $node.Clauses.Item1.Extent.Text -match 'Test-Path') { return $true }
    }
    return $false
}

# Drops rules named in a "# pwsh-corrector: disable=PSC010,PSC015" comment.
function Select-Enabled($Findings, $Tokens) {
    if (-not $Findings.Count) { return }
    $off = foreach ($t in $Tokens) {
        if ($t.Kind -eq 'Comment' -and $t.Text -match 'pwsh-corrector:\s*disable=(?<ids>[\w, ]+)') { $Matches.ids -split '[, ]+' }
    }
    return @($Findings | Where-Object { $_.Id -notin $off } | Sort-Object Line, Column)
}

function Format-Findings($Findings) {
    $lines = foreach ($f in $Findings) {
        $text = $f.Text -replace '\s+', ' '
        if ($text.Length -gt 100) { $text = $text.Substring(0, 100) + '...' }
        "$($f.Id) $($f.Severity) at line $($f.Line), column $($f.Column): $text"
        if ($f.Fix) { "  replace with: $($f.Fix)" }
        "  $($f.Hint)"
    }
    return $lines -join "`n"
}

function Get-HookOutput([string]$AgentName, $Findings, [string]$Notice) {
    $errors = @($Findings | Where-Object Severity -eq 'error')
    $body = Format-Findings $Findings
    if ($errors) { $body = "pwsh-corrector: the command was NOT run. Fix every item below and send it again.`n$body" }
    elseif ($body) { $body = "pwsh-corrector: the command was allowed, but check this:`n$body" }
    if ($Notice) { $body = $Notice }
    if (-not $body) { return $null }

    if ($AgentName -eq 'opencode') { return @{ block = [bool]$errors; message = $body } }
    if ($AgentName -eq 'agy') {
        # agy has no documented way to add a note without also deciding the permission, so warnings are dropped.
        return $errors ? @{ decision = 'deny'; reason = $body } : $null
    }
    $specific = @{ hookEventName = 'PreToolUse' }
    if ($errors) { $specific.permissionDecision = 'deny'; $specific.permissionDecisionReason = $body }
    else { $specific.additionalContext = $body }
    $output = @{ hookSpecificOutput = $specific }
    if ($Notice) { $output.systemMessage = $Notice }
    return $output
}

# The console code page can be a legacy one (GBK on Chinese Windows), so read and write UTF-8 bytes directly.
function Read-Stdin {
    return [IO.StreamReader]::new([Console]::OpenStandardInput(), [Text.UTF8Encoding]::new($false)).ReadToEnd()
}
function Write-Stdout([string]$Text) {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text + "`n")
    $stream = [Console]::OpenStandardOutput()
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()
}

function Invoke-Hook([string]$AgentName) {
    if ([IO.File]::Exists($StateFile)) { return }
    $data = [Text.Json.Nodes.JsonNode]::Parse((Read-Stdin))
    if ($AgentName -eq 'agy') { $name = "$($data['toolCall']['name'])"; $command = "$($data['toolCall']['args']['CommandLine'])" }
    else { $name = "$($data['tool_name'])"; $command = "$($data['tool_input']['command'])" }

    # Codex reports every shell call as "Bash"; on Windows that shell is PowerShell. agy names no shell either.
    $checked = switch ($AgentName) {
        'claude' { $name -eq 'PowerShell' }
        'codex' { $name -eq 'Bash' -and $OnWindows }
        'agy' { $name -eq 'run_command' -and $OnWindows }
        'opencode' { $true }
    }
    if (-not $checked -or -not $command) { return }

    if ($PSVersionTable.PSVersion -lt $MinVersion) {
        $notice = "pwsh-corrector is not checking commands: it needs PowerShell $MinVersion or later and found $($PSVersionTable.PSVersion). Please upgrade PowerShell: https://aka.ms/powershell"
        $output = Get-HookOutput $AgentName @() $notice
    } else {
        $output = Get-HookOutput $AgentName (Test-PwshCommand $command "$($data['cwd'])")
    }
    if ($output) { Write-Stdout ($output | ConvertTo-Json -Depth 5 -Compress) }
}

if ($MyInvocation.InvocationName -eq '.') { return }

switch ($Action) {
    'hook' {
        # Fail open: a broken checker must never stop the agent from working.
        try { Invoke-Hook $Agent } catch { [Console]::Error.WriteLine("pwsh-corrector failed: $_") }
        exit 0
    }
    'check' {
        $findings = Test-PwshCommand (Read-Stdin).TrimEnd() (Get-Location).Path
        Write-Stdout ($findings ? (Format-Findings $findings) : 'No problems found.')
        exit ($findings.Severity -contains 'error' ? 1 : 0)
    }
    'off' {
        [void](New-Item -ItemType File -Path $StateFile -Force)
        'pwsh-corrector is OFF for all agents.'
    }
    'on' {
        Remove-Item -LiteralPath $StateFile -ErrorAction Ignore
        'pwsh-corrector is ON for all agents.'
    }
    'status' {
        $state = (Test-Path -LiteralPath $StateFile) ? 'OFF' : 'ON'
        "pwsh-corrector is $state. PowerShell $($PSVersionTable.PSVersion) (needs $MinVersion or later)."
    }
}
