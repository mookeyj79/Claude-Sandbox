// sandbox/plan-usage/, OpenCode's plan-usage plugin, installed as prepare installs it. The server
// part (index.ts) is started with a fake context: its event stream, OpenAI sign-in, storage and
// RPC registration are fakes, and fetch is replaced. What the TUI part shows in the
// prompt.footer.status slot is segment() from usage.ts over what the RPC returns, so the tests
// read the segment the same way.
import { afterEach, beforeEach, describe, expect, setSystemTime, test } from "bun:test"
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, realpathSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const repo = join(import.meta.dir, "..")
const root = realpathSync(mkdtempSync(join(tmpdir(), "plan-usage-")))
const dir = join(root, "plugins", "plan-usage")
mkdirSync(dir, { recursive: true })
for (const f of readdirSync(join(repo, "sandbox", "plan-usage"))) copyFileSync(join(repo, "sandbox", "plan-usage", f), join(dir, f))
const plugin = (await import(join(dir, "index.ts"))).default
const { segment } = await import(join(dir, "usage.ts"))

const T0 = Date.UTC(2026, 11, 5, 12, 0, 0) // ms
const at = (ms: number) => setSystemTime(new Date(ms))
const secs = (ms: number) => Math.floor(ms / 1000)

// A Claude step's native.rateLimit, as claude-agent attaches it (docs/sbx-cli.md).
const claudeStep = (sessionID: string, five: number, week: number, now = Date.now()) => ({
  type: "session.step.ended",
  data: {
    sessionID,
    native: {
      rateLimit: {
        status: "allowed",
        rateLimitType: "five_hour",
        unifiedWindows: {
          five_hour: { utilization: five, resetsAt: secs(now) + 80 * 60, status: "allowed" },
          seven_day: { utilization: week, resetsAt: secs(now) + (3 * 24 + 4) * 3600, status: "allowed" },
        },
      },
    },
  },
})
const stepStarted = (sessionID: string, providerID: string) => ({
  type: "session.step.started",
  data: { sessionID, model: { providerID, id: "m" } },
})
const stepEnded = (sessionID: string) => ({ type: "session.step.ended", data: { sessionID } })
const created = (sessionID: string, providerID?: string) => ({
  type: "session.created",
  data: { sessionID, ...(providerID ? { model: { providerID, id: "m" } } : {}) },
})

// What wham/usage answers: a 5-hour and a weekly window.
const wham = (primary: number, secondary: number, now = Date.now()) => ({
  plan_type: "plus",
  rate_limit: {
    allowed: true,
    limit_reached: false,
    primary_window: { used_percent: primary, limit_window_seconds: 18000, reset_after_seconds: 3600, reset_at: secs(now) + 3600 },
    secondary_window: { used_percent: secondary, limit_window_seconds: 604800, reset_after_seconds: 86400, reset_at: secs(now) + 86400 },
  },
})

type Fake = {
  emit: (event: any) => Promise<void>
  get: (input?: any) => Promise<any>
  fetches: { url: string; headers: Record<string, string> }[]
  answer: (body: any, status?: number) => void
  fail: () => void
  credential: any
  stop: () => void
  storage: Map<string, any>
}

// Starts the plugin with a fake context. storage carries over between starts, like OpenCode's.
async function start(storage = new Map<string, any>()): Promise<Fake> {
  const queue: { event: any; done: () => void }[] = []
  let wake: (() => void) | undefined
  const fake: Fake = {
    fetches: [],
    credential: { type: "oauth", access: "oai-oat01-proxy-managed", metadata: { accountID: "acct_1" } },
    storage,
    emit: (event) =>
      new Promise((done) => {
        queue.push({ event, done })
        wake?.()
      }),
    get: async () => undefined,
    answer: (body, status = 200) => {
      response = async () => new Response(JSON.stringify(body), { status })
    },
    fail: () => {
      response = async () => {
        throw new Error("network down")
      }
    },
    stop: () => {},
  }
  let response: () => Promise<Response> = async () => new Response("{}", { status: 500 })
  globalThis.fetch = (async (url: any, init: any) => {
    fake.fetches.push({ url: String(url), headers: { ...(init?.headers ?? {}) } })
    return response()
  }) as any
  let handlers: any
  const ctx = {
    location: { directory: root },
    storage: {
      get: async (k: string) => storage.get(k),
      set: async (k: string, v: any) => void storage.set(k, structuredClone(v)),
      remove: async (k: string) => void storage.delete(k),
    },
    integration: {
      connection: {
        active: async (id: string) => (id === "openai" && fake.credential ? { id: "conn_1", integrationID: "openai" } : undefined),
        resolve: async () => fake.credential,
      },
    },
    rpc: {
      register: async (_def: any, impl: any) => {
        handlers = impl
        return { events: { emit: async () => {} }, dispose: () => {} }
      },
    },
    event: {
      subscribe: ({ signal }: { signal?: AbortSignal } = {}) => ({
        async *[Symbol.asyncIterator]() {
          while (!signal?.aborted) {
            const next = queue.shift()
            if (!next) {
              await new Promise<void>((r) => (wake = r))
              continue
            }
            yield next.event
            // The plugin has handled the event once it asks for the next one.
            await new Promise((r) => setTimeout(r, 0))
            next.done()
          }
        },
      }),
    },
  }
  const cleanup = await plugin.setup(ctx)
  fake.stop = () => {
    cleanup?.()
    wake?.()
  }
  fake.get = async (input = {}) => {
    const out = await handlers.get(input, { signal: new AbortController().signal })
    await new Promise((r) => setTimeout(r, 0))
    return out
  }
  return fake
}

// The segment's text, and its colours (one per window), for the plans the RPC returns.
async function shown(fake: Fake, providerID: string | undefined) {
  const parts = segment((await fake.get()).plans, providerID, secs(Date.now()))
  if (!parts) return undefined
  return {
    text: parts.map((p: any) => p.text).join(""),
    colours: parts.filter((p: any) => p.colour !== "muted").map((p: any) => p.colour),
  }
}

let fake: Fake
beforeEach(() => at(T0))
afterEach(() => {
  fake?.stop()
  setSystemTime()
})

describe("plan-usage segment", () => {
  test("format: each window's label, rounded percent and time to reset", () => {
    const now = 1_000_000
    const parts = segment(
      {
        claude: [
          { used: 42.4, seconds: 18000, resetsAt: now + 80 * 60 },
          { used: 17.6, seconds: 604800, resetsAt: now + (3 * 24 + 4) * 3600 + 59 },
        ],
      },
      "claude-agent",
      now,
    )
    expect(parts.map((p: any) => p.text).join("")).toBe("5h 42% (1h20m) 7d 18% (3d4h)")
  })

  test("labels come from the window's real length, shortest first", () => {
    const now = 1_000_000
    const parts = segment(
      {
        chatgpt: [
          { used: 5, seconds: 2592000, resetsAt: now + 300 },
          { used: 5, seconds: 3600, resetsAt: now + 300 },
          { used: 5, seconds: 5400, resetsAt: now + 300 },
        ],
      },
      "openai",
      now,
    )
    expect(parts.map((p: any) => p.text).join("")).toBe("1h 5% (5m) 90m 5% (5m) 30d 5% (5m)")
  })

  test("colours: green under 70, yellow under 90, red from 90; the reset time is muted", () => {
    const now = 1_000_000
    const w = (used: number) => ({ used, seconds: 18000, resetsAt: now + 60 })
    const colours = (used: number) =>
      segment({ claude: [w(used)] }, "claude-agent", now).map((p: any) => p.colour)
    expect(colours(0)).toEqual(["green", "muted"])
    expect(colours(69.9)).toEqual(["green", "muted"])
    expect(colours(70)).toEqual(["yellow", "muted"])
    expect(colours(89.9)).toEqual(["yellow", "muted"])
    expect(colours(90)).toEqual(["red", "muted"])
    expect(colours(100)).toEqual(["red", "muted"])
  })

  test("no numbers, or a model from another provider: hidden", () => {
    const now = 1_000_000
    const plans = { claude: [{ used: 1, seconds: 18000, resetsAt: now + 60 }] }
    expect(segment({}, "claude-agent", now)).toBeUndefined()
    expect(segment(plans, "anthropic", now)).toBeUndefined()
    expect(segment(plans, "google-ai-plan", now)).toBeUndefined()
    expect(segment(plans, undefined, now)).toBeUndefined()
  })
})

describe("plan-usage plugin: Claude", () => {
  test("hidden until the first step, then shows the step's windows", async () => {
    fake = await start()
    expect(await shown(fake, "claude-agent")).toBeUndefined()
    await fake.emit(claudeStep("ses_1", 0.42, 0.95))
    expect(await shown(fake, "claude-agent")).toEqual({ text: "5h 42% (1h20m) 7d 95% (3d4h)", colours: ["green", "red"] })
  })

  test("each step's windows replace the last; Claude never fetches", async () => {
    fake = await start()
    await fake.emit(claudeStep("ses_1", 0.1, 0.2))
    await fake.emit(claudeStep("ses_1", 0.75, 0.2))
    expect((await shown(fake, "claude-agent"))?.text).toStartWith("5h 75%")
    expect(fake.fetches).toEqual([])
  })

  test("a step without rate limits keeps the last value", async () => {
    fake = await start()
    await fake.emit(claudeStep("ses_1", 0.3, 0.2))
    await fake.emit(stepEnded("ses_1"))
    expect((await shown(fake, "claude-agent"))?.text).toStartWith("5h 30%")
  })

  test("a window is dropped at its reset, and the segment hides when none is left", async () => {
    fake = await start()
    await fake.emit(claudeStep("ses_1", 0.3, 0.2))
    at(T0 + 81 * 60_000)
    expect((await shown(fake, "claude-agent"))?.text).toBe("7d 20% (3d2h)")
    at(T0 + 8 * 86_400_000)
    expect(await shown(fake, "claude-agent")).toBeUndefined()
  })

  test("the last value survives a plugin reload", async () => {
    fake = await start()
    await fake.emit(claudeStep("ses_1", 0.3, 0.2))
    fake.stop()
    fake = await start(fake.storage)
    expect((await shown(fake, "claude-agent"))?.text).toStartWith("5h 30%")
  })
})

describe("plan-usage plugin: ChatGPT", () => {
  test("polls wham/usage at session start, with the sign-in's token and account", async () => {
    fake = await start()
    fake.answer(wham(42, 71))
    await fake.emit(created("ses_1", "openai"))
    expect(fake.fetches.map((f) => f.url)).toEqual(["https://chatgpt.com/backend-api/wham/usage"])
    expect(fake.fetches[0].headers).toMatchObject({
      Authorization: "Bearer oai-oat01-proxy-managed",
      "ChatGPT-Account-Id": "acct_1",
    })
    expect(await shown(fake, "openai")).toEqual({ text: "5h 42% (1h0m) 7d 71% (1d0h)", colours: ["green", "yellow"] })
  })

  test("the TUI asking for an openai model counts as session start", async () => {
    fake = await start()
    fake.answer(wham(10, 20))
    await fake.get({ providerID: "openai" })
    expect(fake.fetches.length).toBe(1)
    expect((await shown(fake, "openai"))?.text).toStartWith("5h 10%")
  })

  test("polls after a step at most once every 60 s", async () => {
    fake = await start()
    fake.answer(wham(10, 20))
    await fake.emit(created("ses_1", "openai"))
    await fake.emit(stepStarted("ses_1", "openai"))
    at(T0 + 30_000)
    await fake.emit(stepEnded("ses_1"))
    expect(fake.fetches.length).toBe(1)
    fake.answer(wham(15, 20))
    at(T0 + 60_000)
    await fake.emit(stepEnded("ses_1"))
    expect(fake.fetches.length).toBe(2)
    expect((await shown(fake, "openai"))?.text).toStartWith("5h 15%")
  })

  test("the 60 s cap holds across a plugin reload", async () => {
    fake = await start()
    fake.answer(wham(10, 20))
    await fake.emit(created("ses_1", "openai"))
    fake.stop()
    fake = await start(fake.storage)
    fake.answer(wham(10, 20))
    at(T0 + 10_000)
    await fake.emit(created("ses_2", "openai"))
    expect(fake.fetches.length).toBe(0)
  })

  test("never polls while idle: no events, no fetches", async () => {
    fake = await start()
    fake.answer(wham(10, 20))
    await fake.emit(created("ses_1", "openai"))
    at(T0 + 10 * 60_000)
    await new Promise((r) => setTimeout(r, 20))
    expect(fake.fetches.length).toBe(1)
  })

  test("steps of a session on another provider don't poll", async () => {
    fake = await start()
    fake.answer(wham(10, 20))
    await fake.emit(stepStarted("ses_1", "claude-agent"))
    await fake.emit(stepEnded("ses_1"))
    await fake.emit(created("ses_2", "anthropic"))
    await fake.get({ providerID: "anthropic" })
    expect(fake.fetches).toEqual([])
  })

  test("a failed fetch keeps the last value until its reset", async () => {
    fake = await start()
    fake.answer(wham(42, 71))
    await fake.emit(created("ses_1", "openai"))
    fake.fail()
    at(T0 + 61_000)
    await fake.emit(stepStarted("ses_1", "openai"))
    await fake.emit(stepEnded("ses_1"))
    fake.answer({ error: "nope" }, 401)
    at(T0 + 122_000)
    await fake.emit(stepEnded("ses_1"))
    expect(fake.fetches.length).toBe(3)
    expect((await shown(fake, "openai"))?.text).toStartWith("5h 42%")
    at(T0 + 3_601_000)
    expect((await shown(fake, "openai"))?.text).toBe("7d 71% (22h59m)")
  })

  test("an API key instead of a ChatGPT sign-in: no fetch, hidden", async () => {
    fake = await start()
    fake.credential = { type: "key", key: "sk-..." }
    fake.answer(wham(10, 20))
    await fake.emit(created("ses_1", "openai"))
    expect(fake.fetches).toEqual([])
    expect(await shown(fake, "openai")).toBeUndefined()
  })
})

describe("plan-usage plugin: following the model", () => {
  test("a model switch switches the segment, and each plan keeps its value", async () => {
    fake = await start()
    fake.answer(wham(55, 20))
    await fake.emit(claudeStep("ses_1", 0.3, 0.2))
    await fake.emit(created("ses_2", "openai"))
    expect((await shown(fake, "claude-agent"))?.text).toStartWith("5h 30%")
    expect((await shown(fake, "openai"))?.text).toStartWith("5h 55%")
    expect(await shown(fake, "ollama")).toBeUndefined()
    expect((await shown(fake, "claude-agent"))?.text).toStartWith("5h 30%")
  })
})

process.on("exit", () => rmSync(root, { recursive: true, force: true }))
