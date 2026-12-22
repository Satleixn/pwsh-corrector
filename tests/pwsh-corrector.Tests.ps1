#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeDiscovery {
    $lq = [char]0x201C; $rq = [char]0x201D
    # Id, command that must be reported, expected fix ('' = no fix expected to be checked)
    $bad = @(
        ,@('PSC001', 'if [ -f x ]; then echo hi; fi')
        ,@('PSC001', "cat <<EOF`nhi`nEOF")
        ,@('PSC001', 'for f in *.txt; do echo $f; done')
        ,@('PSC001', '"C:\Program Files\x.exe" --version')
        ,@('PSC001', 'Write-Output "$name: done"')
        ,@('PSC001', "git commit -m @'`nmsg`n  '@")
        ,@('PSC001', 'echo hi >&2')
        ,@('PSC002', 'export FOO=1', "`$env:FOO = '1'")
        ,@('PSC003', 'FOO=1 node app.js', "`$env:FOO = '1';")
        ,@('PSC003', 'count=5', "`$count = '5'")
        ,@('PSC005', 'Write-Output `git rev-parse HEAD`', '$(git rev-parse HEAD)')
        ,@('PSC006', "git commit -q -F - @'`nmsg`n'@")
        ,@('PSC006', "python - @'`nprint(1)`n'@")
        ,@('PSC006', "gh pr create --body-file - @'`nbody`n'@")
        ,@('PSC007', "git commit -m `"say ${lq}hi${rq} now`"")
        ,@('PSC007', "Write-Output 'it$([char]0x2019)s fine'")
        ,@('PSC008', 'powershell -File x.ps1', 'pwsh')
        ,@('PSC010', 'pwsh -Command "Get-Date; $x"')
        ,@('PSC010', 'cmd /c "adb exec-out screencap -p > $p"')
        ,@('PSC013', 'python -c "print(\"hi\")"', '`"')
        ,@('PSC013', 'git commit -m "say \"hi there\" ok"', '`"')
        ,@('PSC013', 'python -c "x = \" a \" + 1"', '`"')
        ,@('PSC014', 'Write-Output "costs $5"', '`$5')
        ,@('PSC014', '"abc" -replace "(b)", "[$1]"', '`$1')
        ,@('PSC016', "git clean -fdx ``  `n  -n", '`')
        ,@('PSC017', 'Remove-Item "$dir\*" -Recurse -Force')
        ,@('PSC017', 'Set-Location $nope; Get-Date')
        ,@('PSC017', 'Remove-Item "$env:PSC_NOT_SET\*" -Recurse')
        ,@('PSC018', "Remove-Item 'C:\x\a[bc].txt'", "-LiteralPath 'C:\x\a[bc].txt'")
        ,@('PSC018', "Remove-Item -Path 'C:\x\a[bc].txt'")
        ,@('PSC019', 'Remove-Item -Recurse -Force D:\')
        ,@('PSC019', 'Remove-Item -Recurse -Force C:\*')
        ,@('PSC019', 'Remove-Item -Recurse -Force $HOME')
        ,@('PSC019', 'Remove-Item -Recurse -Force ~')
        ,@('PSC020', 'cmd /c rd /s /q "D:\some dir"')
        ,@('PSC020', 'pwsh -c "Remove-Item -Recurse D:\x"')
        ,@('PSC021', 'Remove-Item -Recurse -Force *')
        ,@('PSC021', 'Remove-Item -Recurse -Force ..\other')
        ,@('PSC022', 'Set-Location Q:\no-such-dir; Get-ChildItem')
        ,@('PSC022', 'Set-Location (Get-Target); Remove-Item build -Recurse', 'Set-Location (Get-Target) -ErrorAction Stop')
        ,@('PSC022', 'Set-Location (Get-Target) && Get-Date; Remove-Item build -Recurse')
        ,@('PSC024', 'Write-Output $PATH', '$env:PATH')
        ,@('PSC025', "git commit \`n  -m msg", '`')
        ,@('PSC026', 'node x.js &> out.txt', '*>')
        ,@('PSC026', 'node server.js &')
        ,@('PSC027', 'unset FOO')
        ,@('PSC027', 'set -e')
        ,@('PSC027', 'source venv/bin/activate')
    ) | ForEach-Object { @{ Id = $_[0]; Command = $_[1]; Fix = $_[2] } }

    $badOnWindows = @(
        ,@('PSC004', 'git status 2>/dev/null', '$null')
        ,@('PSC009', 'rm -rf C:\x\build', '-Recurse -Force')
        ,@('PSC009', 'rm -r -f C:\x\build', '-Force')
        ,@('PSC009', 'ls -la', '-Force')
        ,@('PSC023', 'Remove-Item -Recurse /tmp/x', '"$env:TEMP/x"')
        ,@('PSC023', 'Set-Location "/d/Vibe Coding"; Get-Date', '"D:/Vibe Coding"')
        ,@('PSC027', 'test -f x.txt && Get-Date')
        ,@('PSC027', 'git pull || true')
    ) | ForEach-Object { @{ Id = $_[0]; Command = $_[1]; Fix = $_[2] } }

    $good = @(
        'Get-ChildItem | Select-Object -First 3'
        'git add *.md; git commit -m "plain message"'
        'git commit -m "docs: 2>/dev/null, export FOO=1 and rm -rf / are only text here"'
        "@'`nsay ${lq}hi${rq} and \`"x\`" for `$5`n'@ | git commit -F -"
        "git commit -m '他说${lq}你好${rq}'"
        "Write-Output ${lq}hello${rq}"
        "@'`nprint(1)`n'@ | python -"
        'python ~/x.py ~'
        'python -c ''print({"a": 1})'''
        'Get-ChildItem "D:\some dir\" | Out-Null'
        '$a = "D:\x\", "D:\y\"'
        "Get-ChildItem D:\foo\`nGet-Date"
        'Write-Output "line1`nline2 `"quoted`" `$5"'
        "Get-ChildItem ```n  -Force"
        "'abc' -replace '(b)', '[`$1]'"
        '$path = 1; $TEMP = 2; Write-Output "$path $TEMP"'
        'powercfg /a; cmd /c ver; adb shell ls /tmp/x'
        'robocopy C:\a C:\b /e'
        'docker run -v /tmp:/tmp alpine ls /home'
        'Remove-Item -LiteralPath .pt -Recurse -Force -ErrorAction SilentlyContinue'
        '$d = Join-Path $env:PATH x; Remove-Item -LiteralPath $d -Recurse'
        'foreach ($n in 1, 2) { Remove-Item "C:\x\$n.txt" }'
        "Remove-Item -LiteralPath 'C:\x\a[bc].txt'"
        'Remove-Item C:\x\build -Recurse -Force'
        'Remove-Item "C:\x\$($list[0]).txt" -ErrorAction Ignore; $list = 1'
        'Get-ChildItem C:\x | ForEach-Object { Remove-Item $_.FullName }'
        'Set-Location (Get-Target) -ErrorAction Stop; Remove-Item build -Recurse'
        'Set-Location (Get-Target) && Remove-Item build -Recurse'
        'Set-Location (Get-Target); Remove-Item C:\x\build -Recurse'
        'Set-Location (Get-Target); Get-ChildItem'
        '$ErrorActionPreference = ''Stop''; Set-Location (Get-Target); Remove-Item build -Recurse'
        'if (Test-Path Q:\nope) { Set-Location Q:\nope; Get-Date }'
        'New-Item -ItemType Directory Q:\fresh; Set-Location Q:\fresh; Get-Date'
        'Set-Location Q:\no-such-dir'
        'function export { "mine" }; export FOO=1'
        'pwsh -NoProfile -File build.ps1'
        'node a.js 2>&1 | Out-String; node b.js *> log.txt'
        '. ./env.ps1; Remove-Item $fromEnvScript'
        'Write-Output "$HOME $PWD $PSVersionTable"'
        'Get-Process | Where-Object { $_.CPU -gt 5 } | Sort-Object CPU'
    ) | ForEach-Object { @{ Command = $_ } }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'pwsh-corrector.ps1')
    $OnWindows = $true  # check the Windows rules on every CI system
    $core = Join-Path $PSScriptRoot '..' 'pwsh-corrector.ps1'

    # Runs the real hook process with raw UTF-8 stdin and no console, as an agent does.
    function Invoke-HookProcess($AgentName, $Payload, $HomeDir) {
        $info = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
        foreach ($a in '-NoProfile', '-NonInteractive', '-File', $core, 'hook', '-Agent', $AgentName) { $info.ArgumentList.Add($a) }
        $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
        $info.CreateNoWindow = $true
        $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
        if ($HomeDir) { $info.Environment['USERPROFILE'] = $info.Environment['HOME'] = $HomeDir; $info.Environment.Remove('HOMEPATH') | Out-Null }
        $process = [Diagnostics.Process]::Start($info)
        $json = $Payload -is [string] ? $Payload : ($Payload | ConvertTo-Json -Depth 5 -Compress)
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
        $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        $process.StandardInput.Close()
        $out = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        [pscustomobject]@{ ExitCode = $process.ExitCode; Raw = $out; Json = $out.Trim() ? ($out | ConvertFrom-Json) : $null }
    }
}

Describe 'rules' {
    It 'reports <Id>: <Command>' -ForEach $bad {
        $result = Test-PwshCommand $Command $TestDrive
        $result.Id | Should -Contain $Id
        if ($Fix) { ($result | Where-Object Id -eq $Id).Fix | Should -Contain $Fix }
    }
    It 'reports <Id>: <Command>' -ForEach $badOnWindows -Skip:(-not $IsWindows) {
        $result = Test-PwshCommand $Command $TestDrive
        $result.Id | Should -Contain $Id
        if ($Fix) { ($result | Where-Object Id -eq $Id).Fix | Should -Contain $Fix }
    }
    It 'allows: <Command>' -ForEach $good {
        Test-PwshCommand $Command $TestDrive | ForEach-Object { "$($_.Id) $($_.Text)" } | Should -BeNullOrEmpty
    }
    It 'warns about quotes only for .cmd programs' -Skip:(-not $IsWindows) {
        Set-Content -LiteralPath "$TestDrive\tool.cmd" -Value '@echo off'
        (Test-PwshCommand "& '$TestDrive\tool.cmd' '{`"a`":1}'" $TestDrive).Id | Should -Be 'PSC015'
        Test-PwshCommand "python '{`"a`":1}'" $TestDrive | Should -BeNullOrEmpty
    }
    It 'accepts a cd to a folder that exists, also through a variable' {
        $OnWindows = $IsWindows  # on Linux the test folder is below /tmp
        $dir = Join-Path $TestDrive 'real dir'; [void](New-Item -ItemType Directory $dir)
        Test-PwshCommand "Set-Location '$dir'; Remove-Item build -Recurse" $TestDrive | Should -BeNullOrEmpty
        Test-PwshCommand "`$d = '$dir'; Set-Location -LiteralPath `$d; Remove-Item build -Recurse" $TestDrive | Should -BeNullOrEmpty
    }
    It 'reports the position and skips rules disabled in a comment' {
        $f = Test-PwshCommand "Get-Date`n  unset FOO" $TestDrive
        "$($f.Line):$($f.Column)" | Should -Be '2:3'
        Test-PwshCommand "unset FOO # pwsh-corrector: disable=PSC027" $TestDrive | Should -BeNullOrEmpty
    }
}

Describe 'hook process' {
    BeforeAll {
        $lq = [char]0x201C; $rq = [char]0x201D
        $badText = "git commit -m `"他说${lq}你好${rq}了`""
        $goodText = "git commit -m '他说${lq}你好${rq}了'"
    }
    It 'denies for Claude Code and keeps non-ASCII text intact' {
        $r = Invoke-HookProcess claude @{ tool_name = 'PowerShell'; tool_input = @{ command = $badText }; cwd = "$TestDrive" } $TestDrive
        $r.ExitCode | Should -Be 0
        $r.Json.hookSpecificOutput.permissionDecision | Should -Be 'deny'
        $r.Json.hookSpecificOutput.permissionDecisionReason | Should -Match "PSC007.*他说$lq"
        (Invoke-HookProcess claude @{ tool_name = 'PowerShell'; tool_input = @{ command = $goodText } } $TestDrive).Raw | Should -BeNullOrEmpty
    }
    It 'adds a note without a decision for warnings' {
        $r = Invoke-HookProcess claude @{ tool_name = 'PowerShell'; tool_input = @{ command = 'Write-Output "costs $5"' } } $TestDrive
        $r.Json.hookSpecificOutput.additionalContext | Should -Match 'PSC014'
        $r.Json.hookSpecificOutput.PSObject.Properties.Name | Should -Not -Contain 'permissionDecision'
    }
    It 'ignores the Bash tool in Claude Code' {
        (Invoke-HookProcess claude @{ tool_name = 'Bash'; tool_input = @{ command = 'export FOO=1' } } $TestDrive).Raw | Should -BeNullOrEmpty
    }
    It 'checks Codex shell calls on Windows only' {
        $r = Invoke-HookProcess codex @{ tool_name = 'Bash'; tool_input = @{ command = 'export FOO=1' } } $TestDrive
        $r.Json.hookSpecificOutput.permissionDecision | Should -Be ($IsWindows ? 'deny' : $null)
    }
    It 'answers agy in its own format' -Skip:(-not $IsWindows) {
        $r = Invoke-HookProcess agy @{ toolCall = @{ name = 'run_command'; args = @{ CommandLine = 'export FOO=1' } } } $TestDrive
        $r.Json.decision | Should -Be 'deny'
        $r.Json.reason | Should -Match 'PSC002'
    }
    It 'tells opencode whether to block' {
        $r = Invoke-HookProcess opencode @{ tool_input = @{ command = 'export FOO=1' } } $TestDrive
        $r.Json.block | Should -BeTrue
        (Invoke-HookProcess opencode @{ tool_input = @{ command = 'Write-Output "$5"' } } $TestDrive).Json.block | Should -BeFalse
    }
    It 'knows the parameters of an alias in a fresh process' -Skip:(-not $IsWindows) {
        (Invoke-HookProcess claude @{ tool_name = 'PowerShell'; tool_input = @{ command = 'cp -r C:\a C:\b' } } $TestDrive).Raw | Should -BeNullOrEmpty
        $r = Invoke-HookProcess claude @{ tool_name = 'PowerShell'; tool_input = @{ command = 'rm -rf C:\a' } } $TestDrive
        $r.Json.hookSpecificOutput.permissionDecisionReason | Should -Match 'alias of Remove-Item'
    }
    It 'fails open on bad input' {
        $r = Invoke-HookProcess claude 'not json' $TestDrive
        $r.ExitCode | Should -Be 0
        $r.Raw | Should -BeNullOrEmpty
    }
    It 'does nothing while switched off' {
        [void](New-Item -ItemType File -Force (Join-Path $TestDrive 'off' '.pwsh-corrector' 'disabled'))
        (Invoke-HookProcess claude @{ tool_name = 'PowerShell'; tool_input = @{ command = 'export FOO=1' } } (Join-Path $TestDrive 'off')).Raw | Should -BeNullOrEmpty
    }
}

Describe 'version check' {
    It 'tells both the user and the agent to upgrade' {
        $out = Get-HookOutput claude @() 'please upgrade'
        $out.systemMessage | Should -Be 'please upgrade'
        $out.hookSpecificOutput.additionalContext | Should -Be 'please upgrade'
        $out.hookSpecificOutput.ContainsKey('permissionDecision') | Should -BeFalse
    }
}
