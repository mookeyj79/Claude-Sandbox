// What the plan-usage segment shows, shared by the server part (index.ts) and the TUI part
// (tui.tsx). A plan is a list of windows; the segment reads like Claude's statusline
// (sandbox/statusline.sh): "5h 42% (1h20m) 7d 18% (3d4h)", coloured by percentage.

/** One usage window: percent used, its length in seconds, and when it resets (Unix seconds). */
export type Window = { used: number; seconds: number; resetsAt: number }
/** The last windows seen for each plan. */
export type Plans = { claude?: Window[]; chatgpt?: Window[] }
export type Part = { text: string; colour: "green" | "yellow" | "red" | "muted" }

/** The plan whose numbers a model's provider shows; any other provider has none. */
export function planOf(providerID: string | undefined): keyof Plans | undefined {
  if (providerID === "claude-agent") return "claude"
  if (providerID === "openai") return "chatgpt"
  return undefined
}

const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v)

const NUMBERS: Record<string, number> = {
  one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10,
  eleven: 11, twelve: 12, fourteen: 14, thirty: 30,
}
const UNITS: Record<string, number> = { minute: 60, hour: 3600, day: 86400, week: 604800 }

// A Claude window name ("five_hour", "seven_day") -> its length in seconds.
function claudeLength(name: string): number | undefined {
  const m = /^([a-z]+|\d+)_(minute|hour|day|week)s?$/.exec(name)
  if (!m) return undefined
  const n = /^\d+$/.test(m[1]) ? Number(m[1]) : NUMBERS[m[1]]
  return n ? n * UNITS[m[2]] : undefined
}

/** Claude's windows from a step's native.rateLimit (claude-agent): utilization is a fraction. */
export function fromClaude(rateLimit: any): Window[] {
  const windows: Window[] = []
  for (const [name, w] of Object.entries<any>(rateLimit?.unifiedWindows ?? {})) {
    const seconds = claudeLength(name)
    if (seconds && isNum(w?.utilization) && isNum(w?.resetsAt)) {
      windows.push({ used: w.utilization * 100, seconds, resetsAt: w.resetsAt })
    }
  }
  return windows
}

/** ChatGPT's windows from a wham/usage answer. */
export function fromWham(body: any): Window[] {
  const limits = body?.rate_limit ?? body
  const windows: Window[] = []
  for (const w of [limits?.primary_window, limits?.secondary_window]) {
    if (isNum(w?.used_percent) && isNum(w?.limit_window_seconds) && w.limit_window_seconds > 0 && isNum(w?.reset_at)) {
      windows.push({ used: w.used_percent, seconds: w.limit_window_seconds, resetsAt: w.reset_at })
    }
  }
  return windows
}

// 18000 -> "5h", 604800 -> "7d", 5400 -> "90m"
function label(seconds: number): string {
  if (seconds % 86400 === 0) return `${seconds / 86400}d`
  if (seconds % 3600 === 0) return `${seconds / 3600}h`
  return `${Math.round(seconds / 60)}m`
}

// Seconds until reset -> "2h13m" / "3d4h" / "5m", as statusline.sh's until_reset.
function untilReset(diff: number): string {
  const d = Math.floor(diff / 86400)
  const h = Math.floor((diff % 86400) / 3600)
  const m = Math.floor((diff % 3600) / 60)
  if (d > 0) return `${d}d${h}h`
  if (h > 0) return `${h}h${m}m`
  return `${m}m`
}

// Green <70, yellow <90, red otherwise, on the whole percent (as statusline.sh's pct_color).
function colour(used: number): Part["colour"] {
  const p = Math.floor(used)
  if (p >= 90) return "red"
  if (p >= 70) return "yellow"
  return "green"
}

/**
 * The segment for the session's model at `now` (Unix seconds), shortest window first, or
 * undefined (hidden) when the provider has no plan or the plan has no window left before its reset.
 */
export function segment(plans: Plans | undefined, providerID: string | undefined, now: number): Part[] | undefined {
  const plan = planOf(providerID)
  const windows = (plan && plans?.[plan]?.filter((w) => w.resetsAt > now)) || []
  if (!windows.length) return undefined
  const parts: Part[] = []
  for (const w of [...windows].sort((a, b) => a.seconds - b.seconds)) {
    if (parts.length) parts.push({ text: " ", colour: "muted" })
    parts.push({ text: `${label(w.seconds)} ${Math.round(w.used)}%`, colour: colour(w.used) })
    parts.push({ text: ` (${untilReset(w.resetsAt - now)})`, colour: "muted" })
  }
  return parts
}
