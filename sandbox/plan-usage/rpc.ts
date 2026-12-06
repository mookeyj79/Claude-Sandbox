// The contract between the plan-usage plugin's server part (index.ts) and its TUI part (tui.tsx).
// A plain object: Rpc.define from @opencode/plugin/rpc only checks error names and returns it.
//   get({ providerID? })  the last windows of each plan ({ plans: { claude?, chatgpt? } }). With
//                         an openai providerID it also starts a ChatGPT poll (at most once per 60 s).
//   updated               a plan's numbers changed: call get again.
export const PlanUsage = {
  id: "agent-sandbox.plan-usage",
  methods: {
    get: {
      input: {
        type: "object",
        properties: { providerID: { type: "string" } },
        additionalProperties: false,
      },
      output: {
        type: "object",
        properties: { plans: { type: "object" } },
        required: ["plans"],
      },
    },
  },
  events: {
    updated: { schema: { type: "object", additionalProperties: false } },
  },
} as const
