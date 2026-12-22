---
name: status
description: Show whether pwsh-corrector is on and which PowerShell it uses
disable-model-invocation: true
allowed-tools: Bash(pwsh -NoProfile -File *)
---

!`pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" status`

Repeat the line above to the user and do nothing else.
