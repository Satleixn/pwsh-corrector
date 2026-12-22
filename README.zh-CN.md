# pwsh-corrector

[![CI](https://github.com/Satleixn/pwsh-corrector/actions/workflows/ci.yml/badge.svg)](https://github.com/Satleixn/pwsh-corrector/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

[English](README.md) | **简体中文**

AI agent 写 PowerShell 时，经常带着 bash 习惯、写错引号，或者用了可能失败的 `cd`。pwsh-corrector 是一个 hook，在每条 PowerShell 命令**执行之前**做检查。命令写错时不会执行，agent 会收到出错位置、替换内容和原因，从而一次改对。

```text
> git commit -F - @'
  修复登录页
  '@; git push

pwsh-corrector: the command was NOT run. Fix every item below and send it again.
PSC006 error at line 1, column 15: -
  The here-string after - is passed as an argument, not as stdin. Pipe it in: @'...'@ | git commit -F -
```

如果没有这个 hook，提交会失败，但 `git push` 会成功，整条命令看上去一切正常。

## 支持的 agent

| Agent | 状态 |
|---|---|
| Claude Code | 支持 |
| Codex（CLI 和 ChatGPT 桌面客户端） | 仅 Windows。hook 命令已测试，尚未在 Codex 中完整实测 |
| opencode V2 | 支持 |
| Antigravity CLI（`agy`） | 支持（Windows） |
| Antigravity 桌面端 | **实验性**：按官方文档编写，尚未实测 |
| 其他 | [直接调用检查器](#在其他工具中使用) |

## 环境要求

需要 [PowerShell 7.4 或更高版本](https://aka.ms/powershell)，并且 `pwsh` 在 `PATH` 中。不支持 Windows PowerShell 5.1。

- `pwsh` 版本过低时不做任何检查，并在每次执行命令时提醒你和 agent 升级。
- 没有安装 `pwsh` 时，hook 无法启动：命令会直接执行，也不会有提醒。

## 安装

### Claude Code

```text
/plugin marketplace add Satleixn/pwsh-corrector
/plugin install pwsh-corrector@pwsh-corrector
```

<details>
<summary>不使用插件系统</summary>

克隆本仓库，然后在 `~/.claude/settings.json` 中加入：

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

### Codex CLI 和 ChatGPT 桌面客户端

两者使用同一个配置目录（`~/.codex`），安装一次即可：

```powershell
codex plugin marketplace add Satleixn/pwsh-corrector
codex plugin add pwsh-corrector@pwsh-corrector
```

信任这个 hook 之后它才会运行：

- **Codex CLI**：打开 `/hooks`。
- **桌面客户端**：重启客户端，然后打开 **Settings > Hooks**。

插件每次更新后都需要重新信任。

### opencode V2

```powershell
opencode plugin add github:Satleixn/pwsh-corrector
```

### Antigravity CLI 和桌面端

两者都从 `~/.gemini/config/plugins/` 加载插件，安装一次即可：

```powershell
agy plugin install https://github.com/Satleixn/pwsh-corrector
```

- **CLI**：运行 `/hooks`，确认 hook 已加载。
- **桌面端**：打开 **Plugins > Installed**。如果插件标着 **Needs review**，启用它并确认 hook 命令。
- **只有桌面端、没有 CLI**：把本仓库克隆到 `~/.gemini/config/plugins/pwsh-corrector`。

## 让 agent 默认使用 pwsh

| Agent | 设置方法 |
|---|---|
| Claude Code | 安装 `pwsh` 后自动使用。如果 PowerShell 工具未启用，设置 `CLAUDE_CODE_USE_POWERSHELL_TOOL=1` |
| Codex CLI | `pwsh` 在 `PATH` 中就会使用。如果选错了版本，把 `C:\Program Files\PowerShell\7` 放到微软商店别名之前。环境变量 `CODEX_POWERSHELL_PATH` 只存在于源码中，官方文档没有说明 |
| opencode | 在 `opencode.json` 中设置 `"shell": "pwsh"` |
| Antigravity | CLI 没有设置项。如果 `pwsh` 是 MSIX 版（来自微软商店或 `winget`），它会改用 Windows PowerShell 5.1。请改用 [ZIP 版](https://github.com/PowerShell/PowerShell/releases)，解压后把所在目录加入 `PATH`，并在 Windows **设置 > 应用执行别名**中关闭 `pwsh`，否则它可能仍然排在前面。官方文档没有说明桌面端使用哪个 PowerShell |
| pi | 在 `~/.pi/agent/settings.json` 的 `defaultTools` 中加入 `"powershell"` |
| DeepSeek Harness（`dsh`） | Windows 上默认使用 `pwsh` |

## 开启和关闭

在 Claude Code 中：

| 命令 | 作用 |
|---|---|
| `/pwsh-corrector:off` | 停止检查 |
| `/pwsh-corrector:on` | 恢复检查 |
| `/pwsh-corrector:status` | 查看当前状态 |
| `/pwsh-corrector:check <命令>` | 只检查命令，不执行 |

使用其他 agent 时，在本仓库的克隆目录中运行：

```powershell
pwsh -File pwsh-corrector.ps1 off
```

开关是一个文件 `~/.pwsh-corrector/disabled`，对所有 agent 生效，并一直保持到下次切换。

如果只想在一条命令中跳过某条规则，在该命令里加注释：`# pwsh-corrector: disable=PSC010`。

## 规则

**error** 会阻止命令执行；**warning** 放行命令，并附一条提示给 agent。

| 规则 | 检查内容 | 级别 |
|---|---|---|
| **语法** | | |
| PSC001 | PowerShell 无法解析的内容；如果是 bash 写法（`if [ ]`、`for … in`、`<<EOF`）会给出提示 | error |
| **bash 习惯** | | |
| PSC002 | `export X=1` | error |
| PSC003 | `X=1 command`、`x=5` | error |
| PSC004 | 在 Windows 上使用 `/dev/null` | error |
| PSC005 | 用 `` `command` `` 做命令替换 | error |
| PSC009 | `rm -rf`、`ls -la` 等 PowerShell 别名不支持的参数 | error |
| PSC024 | 用 `$PATH`、`$TEMP` 等代替 `$env:PATH` | error |
| PSC025 | 用行尾的 `\` 续行 | error |
| PSC026 | `&>`（error）；行尾的 `&`（warning） | error / warning |
| PSC027 | `unset`、`set -e`、`source`、`test -f`、`\|\| true` | error |
| **引号和文本截断** | | |
| PSC006 | `-` 后面直接跟 here-string：内容被当作参数，没有进入 stdin | error |
| PSC007 | 弯引号让字符串提前结束 | error |
| PSC013 | 双引号字符串里使用 `\"` | error |
| PSC014 | `"$5"` 会展开为空 | warning |
| PSC015 | 传给 `.cmd` 或 `.bat` 的参数里含有双引号 | warning |
| PSC016 | 续行反引号后面有空格 | error |
| **目录或文件选错** | | |
| PSC017 | 删除或 `cd` 的路径里有未赋值的变量，例如 `"$dir\*"` 变成 `\*` | error |
| PSC018 | 删除含 `[ ]` 的路径却没用 `-LiteralPath`，会匹配到其他文件 | error |
| PSC019 | 递归删除盘根、用户目录或系统目录 | error |
| PSC020 | 通过 `cmd /c` 或嵌套 shell 删除 | error |
| PSC021 | 递归删除 `.`、`*` 或含 `..` 的路径 | error |
| PSC022 | `cd` 到不存在的目录；或在可能失败的 `cd` 之后删除相对路径 | error |
| PSC023 | 在 Windows 的文件命令中使用 `/tmp`、`/c/…` 等路径 | error |
| **Shell** | | |
| PSC008 | 启动 Windows PowerShell 5.1 | error |
| PSC010 | `pwsh -Command "…"` 或 `cmd /c "…"` 使用双引号命令 | warning |

## 局限

- 它只纠正写错的命令，**不是**安全工具，不会拦截写法正确的危险命令。
- 它无法保证程序怎样拆分收到的参数，那一步发生在 PowerShell 启动程序之后。
- 它不检查 `.ps1` 文件的内容，也不检查发送到其他机器上的命令。
- 检查器出错或超过 10 秒时，命令会照常执行。
- 每条 PowerShell 命令会增加约 0.3 秒。
- Codex 不会告诉 hook 它使用哪个 shell，所以在 Windows 上，Codex 的所有命令都按 PowerShell 检查。
- 在 ChatGPT 桌面客户端中，agent 在 WSL 里运行时不检查命令。在云端运行的 ChatGPT 任务不支持插件 hook。
- Antigravity：不显示 warning 和升级提醒。hook 无法得知命令由哪个 PowerShell 执行；如果是 5.1，`&&` 等只有 `pwsh` 支持的语法会通过检查，但执行时报错。独立的 Antigravity IDE 也读取同一个插件目录，但官方文档没有说明它会运行插件里的 hook。

## 在其他工具中使用

从 stdin 传入命令。存在 error 时退出码为 1：

```powershell
'export FOO=1' | pwsh -NoProfile -File pwsh-corrector.ps1 check
```

## 开发

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser
Invoke-Pester ./tests
```

## 许可证

[MIT](LICENSE)
