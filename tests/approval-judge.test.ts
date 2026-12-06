// sandbox/approval-judge.ts, OpenCode's approval plugin, loaded as OpenCode loads it from
// ~/.config/opencode/plugins/. Each test calls its permission "evaluate" hook as OpenCode would,
// with a fake model behind ctx.experimental.generate.text.
import { afterEach, beforeAll, describe, expect, test } from "bun:test"
import { join } from "node:path"

const repo = join(import.meta.dir, "..")
let plugin: any

beforeAll(async () => {
  plugin = (await import(join(repo, "sandbox", "approval-judge.ts"))).default
})

afterEach(() => {
  delete process.env.AGENT_SANDBOX_JUDGE_TIMEOUT_MS
})

type Model = { providerID: string; id: string }
type Options = {
  // What the fake model answers: a string, a thrown error, or a promise that never settles.
  reply?: string | Error | "hang"
  title?: any // the title agent's model (V2's small_model), or an error to throw
  session?: any // the session's model, or an error to throw
}

// Sets the plugin up with a fake ctx and returns a function that evaluates one permission
// request, plus the model calls it made.
async function judge(opts: Options = {}) {
  const calls: { prompt: string; model?: Model }[] = []
  let hook: (ev: any) => Promise<void> = async () => {}
  const reply = opts.reply ?? "ALLOW routine build step"
  const ctx = {
    location: { directory: "/work/project" },
    permission: { hook: async (name: string, fn: any) => { if (name === "evaluate") hook = fn } },
    agent: {
      get: async ({ agentID }: { agentID: string }) => {
        if (agentID !== "title") return { data: {} }
        if (opts.title instanceof Error) throw opts.title
        return { data: { model: opts.title ?? null } }
      },
    },
    session: {
      get: async () => {
        if (opts.session instanceof Error) throw opts.session
        return { data: { id: "ses_1", model: opts.session ?? null } }
      },
    },
    experimental: {
      generate: {
        text: async (req: { prompt: string; model?: Model }) => {
          calls.push(req)
          if (reply === "hang") return new Promise(() => {})
          if (reply instanceof Error) throw reply
          return { text: reply }
        },
      },
    },
  }
  await plugin.setup(ctx)
  const evaluate = async (over: Record<string, unknown> = {}) => {
    const ev: any = {
      sessionID: "ses_1",
      agent: "build",
      action: "shell",
      resources: ["npm test"],
      metadata: null,
      effect: "allow",
      ...over,
    }
    await hook(ev)
    return ev
  }
  return { evaluate, calls }
}

describe("approval judge", () => {
  test("a routine action is allowed", async () => {
    const { evaluate } = await judge({ reply: "ALLOW runs the project's tests" })
    expect((await evaluate()).effect).toBe("allow")
  })

  test("a risky action asks, with the judge's reason in the prompt", async () => {
    const { evaluate } = await judge({ reply: "ASK: pushes to the remote" })
    const ev = await evaluate({ resources: ["git push"] })
    expect(ev.effect).toBe("ask")
    expect(ev.message).toContain("pushes to the remote")
  })

  test("a destructive action is denied, with a reason the agent sees", async () => {
    const { evaluate } = await judge({ reply: "DENY - deletes the whole project folder" })
    const ev = await evaluate({ resources: ["rm -rf /work/project"] })
    expect(ev.effect).toBe("deny")
    expect(ev.message).toContain("deletes the whole project folder")
    expect(ev.message).toContain("Don't retry")
  })

  test("the model sees the action, its targets and details, and the judging rules", async () => {
    const { evaluate, calls } = await judge()
    await evaluate({ action: "edit", resources: ["src/a.ts"], metadata: { diff: "+hello" } })
    expect(calls).toHaveLength(1)
    expect(calls[0].prompt).toContain("Action: edit")
    expect(calls[0].prompt).toContain('Targets: ["src/a.ts"]')
    expect(calls[0].prompt).toContain("+hello")
    expect(calls[0].prompt).toContain("Project folder: /work/project")
    expect(calls[0].prompt).toMatch(/DENY what is plainly destructive/)
  })

  test("a judged ask can become allow", async () => {
    const { evaluate } = await judge({ reply: "ALLOW routine" })
    expect((await evaluate({ effect: "ask" })).effect).toBe("allow")
  })

  test("a model error asks", async () => {
    const { evaluate } = await judge({ reply: new Error("provider is down") })
    const ev = await evaluate()
    expect(ev.effect).toBe("ask")
    expect(ev.message).toContain("provider is down")
  })

  test("a model that doesn't answer in time asks", async () => {
    process.env.AGENT_SANDBOX_JUDGE_TIMEOUT_MS = "50"
    const { evaluate } = await judge({ reply: "hang" })
    const ev = await evaluate()
    expect(ev.effect).toBe("ask")
    expect(ev.message).toContain("failed")
  })

  test("an unclear answer asks", async () => {
    for (const reply of ["", "Maybe, it depends", "I would ALLOW this", "ALLOWED", "PERMIT it"]) {
      const { evaluate } = await judge({ reply })
      const ev = await evaluate()
      expect([reply, ev.effect]).toEqual([reply, "ask"])
      expect(ev.message).toContain("no clear answer")
    }
  })

  test("verdicts are read case-insensitively and through markdown", async () => {
    for (const [reply, effect] of [["allow fine", "allow"], ["**DENY**: wipes the disk", "deny"], ["Ask. pushes", "ask"]]) {
      const { evaluate } = await judge({ reply })
      expect([reply, (await evaluate()).effect]).toEqual([reply, effect])
    }
  })

  test("a configured deny stays final and isn't judged", async () => {
    const { evaluate, calls } = await judge({ reply: "ALLOW routine" })
    const ev = await evaluate({ effect: "deny", message: "denied by config" })
    expect(ev.effect).toBe("deny")
    expect(ev.message).toBe("denied by config")
    expect(calls).toHaveLength(0)
  })

  test("read-only actions aren't judged", async () => {
    const { evaluate, calls } = await judge({ reply: "DENY no" })
    for (const action of ["read", "glob", "grep", "list"]) {
      expect((await evaluate({ action, resources: ["README.md"] })).effect).toBe("allow")
    }
    expect(calls).toHaveLength(0)
  })

  test("reaching outside the project is judged: it can lead to a write there", async () => {
    const { evaluate, calls } = await judge({ reply: "DENY outside the project" })
    expect((await evaluate({ action: "external_directory", resources: ["/etc/*"] })).effect).toBe("deny")
    expect(calls).toHaveLength(1)
  })

  describe("the judging model", () => {
    const small = { providerID: "openai", id: "gpt-small" }
    const session = { providerID: "openai", id: "gpt-big", variant: "default" }

    test("is the small model when one is configured", async () => {
      const { evaluate, calls } = await judge({ title: small, session })
      await evaluate()
      expect(calls[0].model).toEqual(small)
    })

    test("accepts the small model as provider/model text", async () => {
      const { evaluate, calls } = await judge({ title: "anthropic/claude-haiku", session })
      await evaluate()
      expect(calls[0].model).toEqual({ providerID: "anthropic", id: "claude-haiku" })
    })

    test("is the session's model when no small model is set", async () => {
      const { evaluate, calls } = await judge({ session })
      await evaluate()
      expect(calls[0].model).toEqual({ providerID: "openai", id: "gpt-big" })
    })

    test("is the session's model when the small model can't be read", async () => {
      const { evaluate, calls } = await judge({ title: new Error("no title agent"), session })
      await evaluate()
      expect(calls[0].model).toEqual({ providerID: "openai", id: "gpt-big" })
    })

    test("is OpenCode's default when neither is known", async () => {
      const { evaluate, calls } = await judge({ session: new Error("no session") })
      const ev = await evaluate()
      expect(calls).toHaveLength(1)
      expect(calls[0].model).toBeUndefined()
      expect(ev.effect).toBe("allow")
    })
  })
})
