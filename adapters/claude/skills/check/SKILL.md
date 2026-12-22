---
name: check
description: Check a PowerShell command with pwsh-corrector without running it
argument-hint: <command>
disable-model-invocation: true
---

Check the PowerShell command between the markers with pwsh-corrector. Never run the command itself.

<command-to-check>
$ARGUMENTS
</command-to-check>

Use the PowerShell tool once, with the command copied exactly into the single-quoted here-string:

```powershell
@'
COMMAND
'@ | pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" check
```

Show the user the output.
