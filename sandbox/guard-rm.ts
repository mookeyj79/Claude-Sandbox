// OpenCode's rm guard: the same check as Claude's PreToolUse hook, run before each shell call.
// setup.sh puts this file in ~/.config/opencode/plugins/, and guard-rm.py and agent-sandbox-project
// (the sandbox's project folder) one folder up. Each
// shell call goes to guard-rm.py as JSON in Claude's shape; its exit 2 rejects the call, with
// the script's message for the agent, and its exit 0 lets it run. When the script can't give an
// answer (no python3, a timeout, killed, or any other exit) nothing has checked the targets, so
// any recursive rm is refused (fails closed) and the user is told to run it themselves.
//
// No import of @opencode/plugin: the kit has no node or npm to install it, and Plugin.define
// only returns its argument. OpenCode reloads plugins between runs, so this keeps no state.
import { spawn } from "node:child_process"
import { readFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const config = join(dirname(fileURLToPath(import.meta.url)), "..")
const script = join(config, "guard-rm.py")
const TIMEOUT_MS = 10_000

type Result = { code: number | null; stderr: string; missing: boolean }

// Runs guard-rm.py with the call on stdin. missing: python3 couldn't be started.
function check(call: object, project: string): Promise<Result> {
  return new Promise((done) => {
    let stderr = ""
    let child
    try {
      child = spawn("python3", [script], {
        env: { ...process.env, CLAUDE_PROJECT_DIR: project },
        stdio: ["pipe", "ignore", "pipe"],
        timeout: TIMEOUT_MS,
      })
    } catch {
      return done({ code: null, stderr, missing: true })
    }
    child.stderr.on("data", (d) => (stderr += d))
    child.on("error", (e: any) => done({ code: null, stderr, missing: e?.code === "ENOENT" }))
    child.on("close", (code) => done({ code, stderr, missing: false }))
    child.stdin.on("error", () => {})
    child.stdin.end(JSON.stringify(call))
  })
}

// A rough look for a recursive rm, for when guard-rm.py can't run: any command word rm
// (after sudo and the like) with -r, -R or --recursive.
function recursiveRm(command: string): boolean {
  for (const seg of command.split(/\n|;|&&|\|\||\||&|\(|\)/)) {
    let words = seg.trim().split(/\s+/).filter(Boolean)
    while (words.length && (["sudo", "command", "builtin", "exec"].includes(words[0]) || /^[A-Za-z_][A-Za-z0-9_]*=/.test(words[0]))) {
      words = words.slice(1)
    }
    if (!words.length || words[0].split("/").pop() !== "rm") continue
    if (words.slice(1).some((w) => w === "--recursive" || (/^-[^-]/.test(w) && /[rR]/.test(w)))) return true
  }
  return false
}

// The project folder setup recorded, or "". OpenCode's shared service can give an instance a
// folder it served other sessions in as ctx.location.directory (/tmp in host check #103), so
// that is only the fallback.
function recordedProject(): string {
  try {
    return readFileSync(join(config, "agent-sandbox-project"), "utf8").trim()
  } catch {
    return ""
  }
}

export default {
  id: "guard-rm",
  async setup(ctx: any) {
    await ctx.tool.hook("execute.before", async (event: any) => {
      if (event?.tool !== "shell") return
      const command = String(event.input?.command ?? "")
      if (!command) return
      const project = recordedProject() || ctx.location?.directory || process.cwd()
      const cwd = event.input?.workdir ? resolve(project, event.input.workdir) : project
      const r = await check({ tool_name: "Bash", tool_input: { command }, cwd }, project)
      if (r.code === 0) return
      if (r.code === 2) throw new Error(r.stderr.trim())
      if (!recursiveRm(command)) return
      const why = r.missing ? "python3 is missing" : "its check didn't finish"
      throw new Error(
        `Blocked: ${why}, so the rm guard can't check this recursive rm and refuses it. ` +
          `Ask the user to run it themselves with: ! ${command}`,
      )
    })
  },
}
