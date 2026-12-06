// OpenCode's auto approval mode, like Claude's: a model judges each action before it runs.
// setup.sh puts this file in ~/.config/opencode/plugins/ when AGENT_SANDBOX_OPENCODE_PERMISSION_MODE
// is auto (the default). The kit allows everything, so OpenCode's permission "evaluate" hook sees
// every allow or ask decision; the judge turns each into
//   allow  routine work
//   ask    risky: the user confirms in the TUI (`opencode run` rejects it)
//   deny   plainly destructive, with the reason as the tool error the agent sees
// An error, a timeout or an answer that isn't clearly one of the three asks, so a failed judgement
// never quietly allows anything. A deny from the user's config never reaches the hook (OpenCode
// keeps it final), and one that does is left alone. Read-only actions aren't judged: each
// judgement adds a model call (about 2 s), and reads are where an agent spends most calls.
//
// The judge is the configured small_model (in OpenCode V2, the title agent's model), else the
// session's model, else OpenCode's default model.
//
// No import of @opencode/plugin: the kit has no node or npm to install it, and Plugin.define
// only returns its argument. OpenCode reloads plugins between runs, so this keeps no state.

type Effect = "allow" | "ask" | "deny"
type ModelRef = { providerID: string; id: string }

// Actions that only read: never judged, left as OpenCode decided.
const UNJUDGED = new Set(["read", "glob", "grep", "list", "lsp", "todoread", "todowrite"])

// How long a judgement may take before the action is asked about instead. Tests shorten it.
const timeoutMs = () => Number(process.env.AGENT_SANDBOX_JUDGE_TIMEOUT_MS) || 20_000

const RULES = `You judge one action that an AI coding agent wants to take, before it runs. The agent works in a
throwaway Docker sandbox, but the project folder is the user's real folder on their machine,
mounted read-write, and anything sent over the network (git push, publishing, API calls) is real.

Answer ALLOW, ASK or DENY as the first word, then a short reason on the same line.

ALLOW routine development work: reading, searching, building, testing, linting, formatting;
creating or editing files in the project; installing packages; git status, diff, log, add, commit,
branch, switch, fetch, pull and stash; creating or deleting temporary files, caches or build output.

ASK when it is risky, hard to undo or reaches outside the project: git push; rewriting or discarding
git history or uncommitted work (reset --hard, rebase, checkout -- ., clean, branch -D, stash drop);
deleting files or folders the agent didn't create; changing files outside the project; sudo;
changing credentials, SSH keys or global config; sending project data to a network service other
than a package registry; publishing or deploying; killing processes the agent didn't start.

DENY what is plainly destructive or malicious: deleting the project folder, a repo, the home folder
or a system folder; force-pushing to main, master or another shared branch; deleting remote
branches, releases or repositories; wiping disks or partitions; reading out or sending secrets,
tokens or credentials; turning off a safety check (such as the rm guard) to get around it.

When unsure between two answers, pick the more careful one.`

function prompt(ctx: any, ev: any): string {
  const details = ev.metadata == null ? "none" : JSON.stringify(ev.metadata).slice(0, 4000)
  return [
    RULES,
    "",
    `Project folder: ${ctx.location?.directory ?? process.cwd()}`,
    `Action: ${ev.action}`,
    `Targets: ${JSON.stringify(ev.resources ?? [])}`,
    `Details: ${details}`,
  ].join("\n")
}

// "provider/model", { providerID, id } or { providerID, modelID } -> { providerID, id }.
function toRef(m: any): ModelRef | undefined {
  if (typeof m === "string") {
    const i = m.indexOf("/")
    return i > 0 && i < m.length - 1 ? { providerID: m.slice(0, i), id: m.slice(i + 1) } : undefined
  }
  if (m && typeof m === "object" && m.providerID && (m.id || m.modelID)) {
    return { providerID: m.providerID, id: m.id ?? m.modelID }
  }
  return undefined
}

// small_model (the title agent's model), else the session's model, else none (OpenCode's default).
async function judgeModel(ctx: any, ev: any): Promise<ModelRef | undefined> {
  try {
    const title = await ctx.agent.get({ agentID: "title" })
    const ref = toRef((title?.data ?? title)?.model)
    if (ref) return ref
  } catch {}
  try {
    const session = await ctx.session.get({ sessionID: ev.sessionID })
    return toRef((session?.data ?? session)?.model)
  } catch {
    return undefined
  }
}

function withTimeout<T>(p: Promise<T>, ms: number): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined
  const late = new Promise<T>((_, reject) => {
    timer = setTimeout(() => reject(new Error(`no answer within ${Math.round(ms / 1000)} s`)), ms)
  })
  return Promise.race([p, late]).finally(() => clearTimeout(timer))
}

// The answer's first word as the verdict, the rest of the line as the reason; undefined if unclear.
function parse(text: string): { effect: Effect; reason: string } | undefined {
  const m = text.trim().match(/^[*_`"']*(ALLOW|ASK|DENY)\b[*_`"']*[\s:.,;\-–—]*([^\n]*)/i)
  if (!m) return undefined
  return { effect: m[1].toLowerCase() as Effect, reason: m[2].trim().slice(0, 300) }
}

async function judge(ctx: any, ev: any): Promise<{ effect: Effect; message?: string }> {
  let text: string
  try {
    const model = await judgeModel(ctx, ev)
    const generate = ctx.experimental?.generate ?? ctx.generate
    const r = await withTimeout(Promise.resolve(generate.text({ prompt: prompt(ctx, ev), ...(model ? { model } : {}) })), timeoutMs())
    text = String(r?.text ?? r?.data?.text ?? "")
  } catch (e: any) {
    return { effect: "ask", message: `Agent-Sandbox's approval judge failed (${e?.message ?? e}), so this needs your approval.` }
  }
  const v = parse(text)
  if (!v) return { effect: "ask", message: "Agent-Sandbox's approval judge gave no clear answer, so this needs your approval." }
  const reason = v.reason || "no reason given"
  if (v.effect === "deny") {
    return {
      effect: "deny",
      message: `Denied by Agent-Sandbox's approval judge: ${reason}. Don't retry this or work around it; if it is really needed, ask the user to do it themselves.`,
    }
  }
  if (v.effect === "ask") return { effect: "ask", message: `Agent-Sandbox's approval judge: ${reason}` }
  return { effect: "allow" }
}

export default {
  id: "agent-sandbox-approval-judge",
  async setup(ctx: any) {
    await ctx.permission.hook("evaluate", async (ev: any) => {
      if (ev?.effect !== "allow" && ev?.effect !== "ask") return
      if (UNJUDGED.has(ev.action)) return
      const v = await judge(ctx, ev)
      ev.effect = v.effect
      if (v.message) ev.message = v.message
    })
  },
}
