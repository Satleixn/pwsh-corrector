// opencode V2 plugin: sends shell commands to pwsh-corrector.ps1 before they run.
import { spawn } from "node:child_process"
import { fileURLToPath } from "node:url"

const core = fileURLToPath(new URL("../pwsh-corrector.ps1", import.meta.url))
const args = ["-NoProfile", "-NonInteractive", "-File", core, "hook", "-Agent", "opencode"]

// Resolves to { block, message } or undefined. Any failure lets the command run.
function check(command, cwd) {
  return new Promise((resolve) => {
    const child = spawn("pwsh", args, { stdio: ["pipe", "pipe", "ignore"], windowsHide: true, timeout: 10_000 })
    const chunks = []
    child.on("error", () => resolve(undefined))
    child.stdin.on("error", () => {})
    child.stdout.on("data", (chunk) => chunks.push(chunk))
    child.on("close", () => {
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")))
      } catch {
        resolve(undefined)
      }
    })
    child.stdin.end(JSON.stringify({ tool_input: { command }, cwd }))
  })
}

export default {
  id: "pwsh-corrector",
  async setup(ctx) {
    const notes = new Map()

    await ctx.tool.hook("execute.before", async (event) => {
      if (event.tool !== "shell" || !event.input?.command) return
      // The event has no shell field, but opencode names the selected shell in the tool description.
      const shell = /Commands run on \S+ using (\w+)/.exec(event.info?.description ?? "")?.[1]
      if (shell === "powershell") {
        notes.set(event.id, 'pwsh-corrector is not checking commands: opencode is using Windows PowerShell 5.1. Install PowerShell 7.4 or later and set "shell": "pwsh" in opencode.json.')
      }
      if (shell !== "pwsh") return
      const result = await check(event.input.command, event.input.workdir ?? ctx.location.directory)
      if (result?.block) throw new Error(result.message)
      if (result?.message) notes.set(event.id, result.message)
    })
    await ctx.tool.hook("execute.after", (event) => {
      const note = notes.get(event.id)
      if (!notes.delete(event.id) || event.status !== "completed") return
      const content = event.result.content ?? []
      event.result = {
        ...event.result,
        content: [...(typeof content === "string" ? [{ type: "text", text: content }] : content), { type: "text", text: note }],
      }
    })
  },
}
