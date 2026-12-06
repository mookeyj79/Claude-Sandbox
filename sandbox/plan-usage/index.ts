// OpenCode's plan-usage plugin, server part. setup.sh puts this folder in
// ~/.config/opencode/plugins/plan-usage/; OpenCode loads index.ts here and tui.tsx in the TUI.
//
// It keeps the last windows of each plan and hands them to the TUI over the PlanUsage RPC:
// - Claude (claude-agent): each session.step.ended carries native.rateLimit, with both windows
//   in unifiedWindows. Nothing is fetched.
// - ChatGPT (openai on a ChatGPT sign-in): GET chatgpt.com/backend-api/wham/usage, at session
//   start (session.created, or the TUI asking with an openai model) and after each step of an
//   openai session, at most once every 60 s. Nothing runs between events, so nothing polls while
//   idle. In a sandbox the token is sbx's stand-in, which the proxy swaps for the real one.
// A failed fetch keeps the last value; the segment drops each window at its reset.
//
// OpenCode reloads plugins between runs, so the plans and the last poll time live in storage.
// No import of @opencode/plugin: the kit has no npm, and Plugin.define returns its argument.
import { PlanUsage } from "./rpc.ts"
import { fromClaude, fromWham, planOf, type Plans, type Window } from "./usage.ts"

const WHAM_URL = "https://chatgpt.com/backend-api/wham/usage"
const POLL_GAP_MS = 60_000
const FETCH_TIMEOUT_MS = 10_000
const EVENTS = ["session.created", "session.model.selected", "session.step.started", "session.step.ended"]

export default {
  id: "agent-sandbox.plan-usage",
  async setup(ctx: any) {
    const stored = async (key: string) => {
      try { return await ctx.storage.get(key) } catch { return undefined }
    }
    let plans: Plans = ((await stored("plans")) as Plans) ?? {}
    let lastPoll = Number((await stored("polled")) ?? 0) || 0
    const providers = new Map<string, string>() // session -> provider of its model
    let registration: any

    async function keep(plan: keyof Plans, windows: Window[]) {
      plans = { ...plans, [plan]: windows }
      await ctx.storage.set("plans", plans).catch(() => {})
      await registration?.events?.emit("updated", {})?.catch?.(() => {})
    }

    async function pollChatGPT() {
      const now = Date.now()
      if (now - lastPoll < POLL_GAP_MS) return
      lastPoll = now
      await ctx.storage.set("polled", now).catch(() => {})
      try {
        const connection = await ctx.integration.connection.active("openai")
        const credential = connection && (await ctx.integration.connection.resolve(connection))
        if (credential?.type !== "oauth" || !credential.access) return
        const headers: Record<string, string> = { Authorization: `Bearer ${credential.access}` }
        if (credential.metadata?.accountID) headers["ChatGPT-Account-Id"] = String(credential.metadata.accountID)
        const response = await fetch(WHAM_URL, { headers, signal: AbortSignal.timeout(FETCH_TIMEOUT_MS) })
        if (!response.ok) return
        const windows = fromWham(await response.json())
        if (windows.length) await keep("chatgpt", windows)
      } catch {}
    }

    async function handle(event: any) {
      const data = event?.data ?? {}
      const session = String(data.sessionID ?? "")
      switch (event?.type) {
        case "session.created":
          if (data.model?.providerID) providers.set(session, data.model.providerID)
          if (planOf(data.model?.providerID) === "chatgpt") await pollChatGPT()
          break
        case "session.model.selected":
        case "session.step.started":
          if (data.model?.providerID) providers.set(session, data.model.providerID)
          break
        case "session.step.ended": {
          const windows = fromClaude(data.native?.rateLimit)
          if (windows.length) await keep("claude", windows)
          if (planOf(providers.get(session)) === "chatgpt") await pollChatGPT()
          break
        }
      }
    }

    registration = await ctx.rpc.register(PlanUsage, {
      get: async (input: any) => {
        if (planOf(input?.providerID) === "chatgpt") void pollChatGPT()
        return { plans }
      },
    })

    const controller = new AbortController()
    void (async () => {
      for await (const event of ctx.event.subscribe({ types: EVENTS, signal: controller.signal })) {
        try { await handle(event) } catch {}
      }
    })().catch(() => {})
    return () => {
      controller.abort()
      registration?.dispose?.()
    }
  },
}
