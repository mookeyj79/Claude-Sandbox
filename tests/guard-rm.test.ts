// sandbox/guard-rm.ts, OpenCode's rm guard plugin, installed as prepare installs it:
// plugins/guard-rm.ts with guard-rm.py one folder up. Each test calls its execute.before hook
// as OpenCode would. guard-rm.py's own rules are tested in guard-rm.bats, not here.
import { afterAll, beforeAll, describe, expect, test } from "bun:test"
import { chmodSync, copyFileSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const repo = join(import.meta.dir, "..")
let root: string
let project: string
let hook: (event: any) => Promise<void>

beforeAll(async () => {
  root = realpathSync(mkdtempSync(join(tmpdir(), "guard-rm-")))
  const config = join(root, "config")
  mkdirSync(join(config, "plugins"), { recursive: true })
  copyFileSync(join(repo, "sandbox", "guard-rm.ts"), join(config, "plugins", "guard-rm.ts"))
  copyFileSync(join(repo, "sandbox", "guard-rm.py"), join(config, "guard-rm.py"))
  project = join(root, "project")
  mkdirSync(join(project, "sub", ".git"), { recursive: true })
  mkdirSync(join(project, "sub", "build"), { recursive: true })
  const plugin = (await import(join(config, "plugins", "guard-rm.ts"))).default
  await plugin.setup({
    location: { directory: project },
    tool: { hook: async (name: string, fn: any) => { if (name === "execute.before") hook = fn } },
  })
})

afterAll(() => rmSync(root, { recursive: true, force: true }))

const shell = (command: string, workdir?: string) =>
  hook({ tool: "shell", input: { command, workdir }, sessionID: "ses_1", agent: "build" })

// Runs fn with no python3 on PATH.
async function withoutPython(fn: () => Promise<unknown>) {
  const path = process.env.PATH
  process.env.PATH = join(root, "empty-bin")
  try { return await fn() } finally { process.env.PATH = path }
}

// Runs fn with a python3 on PATH that runs the given shell body instead of guard-rm.py.
async function withPython(body: string, fn: () => Promise<unknown>) {
  const bin = mkdtempSync(join(root, "bin-"))
  writeFileSync(join(bin, "python3"), `#!/bin/sh\ncat >/dev/null\n${body}\n`)
  chmodSync(join(bin, "python3"), 0o755)
  const path = process.env.PATH
  process.env.PATH = `${bin}:${path}`
  try { return await fn() } finally { process.env.PATH = path }
}

describe("guard-rm plugin", () => {
  test("a recursive rm of a repo in the project throws with the script's message", async () => {
    await expect(shell(`rm -rf ${project}/sub`)).rejects.toThrow(
      `Blocked: this would delete ${project}/sub, a project folder or a repo in ${project}.`,
    )
  })

  test("the script's advice to run it by hand reaches the agent", async () => {
    await expect(shell("rm -rf sub")).rejects.toThrow(`they run it themselves with: ! rm -rf ${project}/sub`)
  })

  test("a relative path is read from the call's workdir", async () => {
    await expect(shell("rm -r ../../sub", join(project, "sub", "build"))).rejects.toThrow("Blocked:")
  })

  test("an allowed rm passes", async () => {
    await expect(shell("rm -rf sub/build")).resolves.toBeUndefined()
  })

  test("other tools are not checked", async () => {
    await expect(hook({ tool: "read", input: { filePath: `${project}/sub` } })).resolves.toBeUndefined()
  })

  test("no Python: a recursive rm is refused, and the user is told to run it", async () => {
    await withoutPython(() =>
      expect(shell("rm -rf sub/build")).rejects.toThrow("! rm -rf sub/build"),
    )
    await withoutPython(() => expect(shell("echo x && rm -R -v sub/build")).rejects.toThrow("python3"))
    await withoutPython(() => expect(shell("sudo rm --recursive sub/build")).rejects.toThrow("python3"))
  })

  // A timeout kills the script the same way (spawn's timeout sends SIGTERM).
  for (const [what, body] of [
    ["is killed", "kill -TERM $$"],
    ["is killed with SIGKILL", "kill -KILL $$"],
    ["exits with an unknown code", "exit 1"],
  ]) {
    test(`the script ${what}: a recursive rm is refused, and the user is told to run it`, async () => {
      await withPython(body, () =>
        expect(shell("rm -rf sub/build")).rejects.toThrow("! rm -rf sub/build"),
      )
    })

    test(`the script ${what}: other commands still run`, async () => {
      await withPython(body, () => expect(shell("ls -r")).resolves.toBeUndefined())
    })
  }

  test("no Python: other commands still run", async () => {
    await withoutPython(() => expect(shell("rm -f notes.txt && ls -r")).resolves.toBeUndefined())
  })
})

// OpenCode's shared service can hand a plugin instance another folder it served sessions in
// (host check #103 saw ctx.location.directory = /tmp), so setup records the sandbox's project
// in agent-sandbox-project beside guard-rm.py, and the plugin takes that first.
describe("guard-rm plugin: which project it guards", () => {
  // Installs the plugin in a fresh layout, with the project file holding `recorded` (none if
  // null), and returns its execute.before hook as set up with ctx.location.directory `located`.
  async function install(recorded: string | null, located: string | undefined) {
    const config = mkdtempSync(join(root, "layout-"))
    mkdirSync(join(config, "plugins"))
    copyFileSync(join(repo, "sandbox", "guard-rm.ts"), join(config, "plugins", "guard-rm.ts"))
    copyFileSync(join(repo, "sandbox", "guard-rm.py"), join(config, "guard-rm.py"))
    if (recorded !== null) writeFileSync(join(config, "agent-sandbox-project"), `${recorded}\n`)
    const plugin = (await import(join(config, "plugins", "guard-rm.ts"))).default
    let fn: (event: any) => Promise<void> = async () => {}
    await plugin.setup({
      location: located === undefined ? undefined : { directory: located },
      tool: { hook: async (name: string, f: any) => { if (name === "execute.before") fn = f } },
    })
    return (command: string) => fn({ tool: "shell", input: { command }, sessionID: "ses_1", agent: "build" })
  }

  test("the recorded project wins over ctx.location.directory", async () => {
    const elsewhere = mkdtempSync(join(root, "elsewhere-"))
    mkdirSync(join(elsewhere, "free"))
    const run = await install(project, elsewhere)
    await expect(run(`rm -rf ${project}/sub`)).rejects.toThrow(`a project folder or a repo in ${project}.`)
    await expect(run(`rm -rf ${elsewhere}/free`)).resolves.toBeUndefined()
  })

  test("without a recorded project, ctx.location.directory is the project", async () => {
    const run = await install(null, project)
    await expect(run(`rm -rf ${project}/sub`)).rejects.toThrow(`a repo in ${project}.`)
  })

  test("an empty recorded project counts as none", async () => {
    const run = await install("", project)
    await expect(run(`rm -rf ${project}/sub`)).rejects.toThrow(`a repo in ${project}.`)
  })
})
