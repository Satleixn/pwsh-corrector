# pwsh-corrector

[![CI](https://github.com/Satleixn/pwsh-corrector/actions/workflows/ci.yml/badge.svg)](https://github.com/Satleixn/pwsh-corrector/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**English** | [简体中文](README.zh-CN.md)

AI agents often write PowerShell with bash habits, broken quotes or a `cd` that may fail. pwsh-corrector is a hook that checks each PowerShell command **before it runs**. If the command is wrong, it does not run, and the agent gets the exact position, the replacement text and the reason, so it can fix the command in one try.

```text
> git commit -F - @'
  Fix the login page
  '@; git push

pwsh-corrector: the command was NOT run. Fix every item below and send it again.
PSC006 error at line 1, column 15: -
  The here-string after - is passed as an argument, not as stdin. Pipe it in: @'...'@ | git commit -F -
```

Without the hook, that commit fails, `git push` succeeds, and the whole command looks successful.

## Supported agents

| Agent | Status |
|---|---|
| Claude Code | Supported |
| Codex (CLI and ChatGPT desktop app) | Windows only. The hook command is tested; a full run inside Codex is not yet |
| opencode V2 | Supported |
| Antigravity CLI (`agy`) | Supported on Windows |
| Antigravity desktop app | **Experimental**: written from the documentation, not yet tested |
| Others | Call the [checker directly](#use-it-from-another-tool) |

## Requirements

[PowerShell 7.4 or later](https://aka.ms/powershell) as `pwsh` on your `PATH`. Windows PowerShell 5.1 is not supported.

- With an older `pwsh`, nothing is checked, and you and the agent are asked to upgrade on every command.
- Without `pwsh`, the hook cannot start. Commands run unchecked and there is no reminder.

## Install

### Claude Code

```text
/plugin marketplace add Satleixn/pwsh-corrector
/plugin install pwsh-corrector@pwsh-corrector
```

<details>
<summary>Without the plugin system</summary>

Clone this repository and add the hook to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "PowerShell",
        "hooks": [
          {
            "type": "command",
            "command": "pwsh",
            "args": ["-NoProfile", "-NonInteractive", "-File", "C:/path/to/pwsh-corrector/pwsh-corrector.ps1", "hook", "-Agent", "claude"],
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

</details>

### Codex CLI and the ChatGPT desktop app

Both use the same configuration folder (`~/.codex`), so you install once for both:

```powershell
codex plugin marketplace add Satleixn/pwsh-corrector
codex plugin add pwsh-corrector@pwsh-corrector
```

The hook does not run until you trust it:

- **Codex CLI**: open `/hooks`.
- **Desktop app**: restart the app, then open **Settings > Hooks**.

Codex asks for this again after every update of the plugin.

### opencode V2

```powershell
opencode plugin add github:Satleixn/pwsh-corrector
```

### Antigravity CLI and desktop app

Both load plugins from `~/.gemini/config/plugins/`, so you install once for both:

```powershell
agy plugin install https://github.com/Satleixn/pwsh-corrector
```

- **CLI**: run `/hooks` to see that the hook is loaded.
- **Desktop app**: open **Plugins > Installed**. If the plugin is marked **Needs review**, enable it and confirm the hook command.
- **Desktop app without the CLI**: clone this repository into `~/.gemini/config/plugins/pwsh-corrector`.

## Make your agent use pwsh

| Agent | How |
|---|---|
| Claude Code | Uses `pwsh` when it is installed. If the PowerShell tool is off, set `CLAUDE_CODE_USE_POWERSHELL_TOOL=1` |
| Codex CLI | Uses `pwsh` when it is on `PATH`. If it picks the wrong one, put `C:\Program Files\PowerShell\7` before the Microsoft Store alias. The variable `CODEX_POWERSHELL_PATH` exists in the source code but is not documented |
| opencode | Set `"shell": "pwsh"` in `opencode.json` |
| Antigravity | The CLI has no setting. It uses Windows PowerShell 5.1 when `pwsh` is the MSIX package (from the Microsoft Store or `winget`). Unpack the [ZIP package](https://github.com/PowerShell/PowerShell/releases) instead, put its folder on `PATH`, and turn off the `pwsh` alias in Windows **Settings > App execution aliases**, which can otherwise still come first. The documentation does not say which PowerShell the desktop app uses |
| pi | Add `"powershell"` to `defaultTools` in `~/.pi/agent/settings.json` |
| DeepSeek Harness (`dsh`) | Uses `pwsh` on Windows by default |

## Turn it on and off

In Claude Code:

| Command | Effect |
|---|---|
| `/pwsh-corrector:off` | Stop checking |
| `/pwsh-corrector:on` | Check again |
| `/pwsh-corrector:status` | Show the current state |
| `/pwsh-corrector:check <command>` | Check a command without running it |

With any agent, from a clone of this repository:

```powershell
pwsh -File pwsh-corrector.ps1 off
```

The switch is one file, `~/.pwsh-corrector/disabled`, so it applies to all agents and stays until you change it.

To skip a rule for one command, add a comment to that command: `# pwsh-corrector: disable=PSC010`.

## Rules

An **error** stops the command. A **warning** lets it run and adds a note for the agent.

| Rule | Finds | Level |
|---|---|---|
| **Syntax** | | |
| PSC001 | Anything PowerShell cannot parse, with a hint when it is bash (`if [ ]`, `for … in`, `<<EOF`) | error |
| **bash habits** | | |
| PSC002 | `export X=1` | error |
| PSC003 | `X=1 command`, `x=5` | error |
| PSC004 | `/dev/null` on Windows | error |
| PSC005 | `` `command` `` used as command substitution | error |
| PSC009 | `rm -rf`, `ls -la` and other flags the PowerShell alias does not have | error |
| PSC024 | `$PATH`, `$TEMP` and similar instead of `$env:PATH` | error |
| PSC025 | `\` at the end of a line as line continuation | error |
| PSC026 | `&>` (error); trailing `&` (warning) | error / warning |
| PSC027 | `unset`, `set -e`, `source`, `test -f`, `\|\| true` | error |
| **Quotes and cut-off text** | | |
| PSC006 | A here-string after `-`, which is passed as an argument and not as stdin | error |
| PSC007 | A curly quote that ends a string early | error |
| PSC013 | `\"` inside a double-quoted string | error |
| PSC014 | `"$5"`, which expands to nothing | warning |
| PSC015 | Double quotes in an argument to a `.cmd` or `.bat` file | warning |
| PSC016 | A space after the line-continuation backtick | error |
| **Wrong folder, wrong file** | | |
| PSC017 | An unset variable in the path of a delete or `cd`, such as `"$dir\*"` becoming `\*` | error |
| PSC018 | Deleting a path with `[ ]` without `-LiteralPath`, which matches other files | error |
| PSC019 | Recursive delete of a drive, home or system folder | error |
| PSC020 | Deleting through `cmd /c` or a nested shell | error |
| PSC021 | Recursive delete of `.`, `*` or a path with `..` | error |
| PSC022 | A `cd` to a missing folder, or a `cd` that may fail before a relative delete | error |
| PSC023 | `/tmp`, `/c/…` and similar paths in file commands on Windows | error |
| **Shells** | | |
| PSC008 | Starting Windows PowerShell 5.1 | error |
| PSC010 | `pwsh -Command "…"` or `cmd /c "…"` with a double-quoted command | warning |

## Limits

- It corrects mistakes. It is **not** a security tool and does not block a dangerous command that is written correctly.
- It cannot guarantee how a program splits the arguments it receives. That happens after PowerShell has started the program.
- It does not look inside `.ps1` files or commands sent to another machine.
- If the checker fails or takes longer than 10 seconds, the command runs.
- It adds about 0.3 seconds to each PowerShell command.
- Codex does not tell hooks which shell it uses, so on Windows every Codex command is checked as PowerShell.
- In the ChatGPT desktop app, commands are not checked when the agent runs in WSL. ChatGPT tasks that run in the cloud do not support plugin hooks.
- Antigravity: warnings and the reminder to upgrade are not shown. The hook cannot see which PowerShell runs the command. If it is 5.1, syntax that only works in `pwsh`, such as `&&`, passes the check and then fails. The separate Antigravity IDE reads the same plugin folder, but its documentation does not say that it runs plugin hooks.

## Use it from another tool

Send the command on stdin. The exit code is 1 when there is an error:

```powershell
'export FOO=1' | pwsh -NoProfile -File pwsh-corrector.ps1 check
```

## Development

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser
Invoke-Pester ./tests
```

## License

[MIT](LICENSE)
