---
name: status
description: Show whether pwsh-corrector is on and which PowerShell it uses
disable-model-invocation: true
shell: powershell
allowed-tools: PowerShell(& "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" status)
---

!`& "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" status`

Repeat the line above to the user and do nothing else.
