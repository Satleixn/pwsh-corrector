---
name: on
description: Turn pwsh-corrector on for all agents
disable-model-invocation: true
allowed-tools: Bash(pwsh -NoProfile -File *)
---

!`pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/pwsh-corrector.ps1" on`

Repeat the line above to the user and do nothing else.
