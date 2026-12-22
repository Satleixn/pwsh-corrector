---
name: on
description: Turn pwsh-corrector on for all agents
disable-model-invocation: true
shell: powershell
allowed-tools: PowerShell(& "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" on)
---

!`& "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" on`

Repeat the line above to the user and do nothing else.
