// OpenCode's plan-usage plugin, TUI part: one segment in the prompt.footer.status slot, like
// Claude's statusline ("5h 42% (1h20m) 7d 18% (3d4h)"). It follows the prompt's selected model
// (claude-agent shows Claude, openai shows ChatGPT, anything else hides it) and reads the plans
// from the server part (index.ts) over the PlanUsage RPC. Hidden when there are no numbers.
//
// The text and colours come from segment() in usage.ts, which tests/plan-usage.test.ts covers;
// this file only draws it. OpenCode provides solid-js and the JSX runtime to TUI plugins. The
// clock tick only redraws the countdown: it fetches nothing.
import { createEffect, createMemo, createSignal, For, Show } from "solid-js"
import { PlanUsage } from "./rpc.ts"
import { segment, type Plans } from "./usage.ts"

const COLOURS = { green: "#5faf5f", yellow: "#d7af00", red: "#d75f5f" } as const
const TICK_MS = 30_000

export default {
  id: "agent-sandbox.plan-usage",
  setup(context: any) {
    const usage = () => context.client.rpc(PlanUsage)
    const [plans, setPlans] = createSignal<Plans>({})
    const [now, setNow] = createSignal(Date.now())
    const refresh = (providerID?: string) =>
      usage()
        .get(providerID ? { providerID } : {})
        .then((r: any) => setPlans(r?.plans ?? {}))
        .catch(() => {})

    const stop = usage().events.on("updated", () => void refresh())
    const tick = setInterval(() => setNow(Date.now()), TICK_MS)

    const unslot = context.ui.slot({
      append: "prompt.footer.status",
      render: () => {
        const provider = createMemo(() => context.ui.model.current()?.providerID as string | undefined)
        // Opening the prompt or switching model: get the numbers, and start a ChatGPT poll for openai.
        createEffect(() => void refresh(provider()))
        const parts = createMemo(() => segment(plans(), provider(), Math.floor(now() / 1000)))
        return (
          <Show when={parts()}>
            {(list: any) => (
              <text wrapMode="none" flexShrink={0}>
                <For each={list()}>
                  {(part: any) => (
                    <span style={{ fg: part.colour === "muted" ? context.theme.text.muted : COLOURS[part.colour as keyof typeof COLOURS] }}>
                      {part.text}
                    </span>
                  )}
                </For>
              </text>
            )}
          </Show>
        )
      },
    })

    return () => {
      stop?.()
      clearInterval(tick)
      unslot?.()
    }
  },
}
