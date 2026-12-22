---
name: off
description: Turn pwsh-corrector off for all agents
disable-model-invocation: true
shell: powershell
allowed-tools: PowerShell(& "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" off)
---

!`& "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" off`

Repeat the line above to the user and do nothing else.
