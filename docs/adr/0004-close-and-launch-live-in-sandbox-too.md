# Close and launch go through `sandbox/` too

ADR 0002 put the work of preparing a sandbox in `sandbox/setup.sh`. It now covers close and launch as well, so the wrappers stay agent-neutral and each agent's steps are written once, in bash, inside the sandbox. Prepare runs `setup.sh --agent <id>` with the agent's settings as `NAME-` (not set) or `NAME=value`. Launch runs `launch.sh --agent <id> [args...]`, which `exec`s the agent's own command. Close runs `setup.sh --agent <id> --save`, which writes the agent's history to `out/` in the staging folder (`/tmp/agent-sandbox`), then copies `out/` into `history/<agent>/<key>` and deletes the sandbox. A close succeeds only when the save step exited 0 and the copy worked; otherwise the sandbox is kept, stopped, for the next sweep.

The wrappers know only the agent table (id, host binary, whether it defines `<id>`, how it gets skills, and its settings names) and the staging folder. Where an agent keeps its history, which file it is, and how it is filtered (Claude's `lost+found`) belong to `setup.sh`, tested in `tests/setup.bats`.

## Considered Options

- **Copy each agent's history paths out with `sbx cp` from the wrappers.** What we had for Claude: two paths in both wrappers, and the `lost+found` cleanup twice. Every new agent would add its paths, written twice.
- **`launch.sh` reads the agent from a file setup writes.** Saves an argument, but hides which agent starts, and a stale file could start the wrong one. The wrappers pass `--agent <id>` instead.

## Consequences

The staging folder arrives owned by root (`sbx cp`), so the save step makes `out/` with `sudo`. The fake `sbx` only imitates what the wrappers see of setup (a failed prepare, a failed save, what lands in `out/`), the same for every agent.

## Exception: OpenCode's Claude subscription

With `AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1` (#106), the wrappers do know one agent: they copy a saved Claude login and `claude` binary in for OpenCode sandboxes, keep the newer login at close, and turn setup's `claude-login-needed` line into a warning naming the sandbox. That state is a login, not history: it lives beside the history store, never in it, and is shared by every OpenCode sandbox, so it doesn't fit the per-project `history/<agent>/<key>` copy, and keeping it out of the store keeps a login out of the earlier-session mounts. Making prepare and close carry a second, per-user folder for any agent would have been a larger change for this one case. If a second agent needs per-user state, generalize it then: a per-agent folder beside the store, copied in and out by the agent-neutral prepare and close.
