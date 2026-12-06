# Agent Sandbox

Running a coding agent (Claude Code, OpenCode) in a throwaway Docker Sandbox per launch, while keeping session history and skills as if it ran on the host.

## Language

**Agent**:
A coding agent a sandbox runs, named by its sbx agent id (`claude`, `opencode`). Each sandbox runs one agent.
_Avoid_: environment, tool, harness, `code` (for Claude Code)

**Chosen agents**:
The agents whose `<id>` and `<id>-local` commands the wrapper defines, picked at install. Choosing an agent only adds its commands: any agent can still be run with `agent-sandbox --agent <id>`.
_Avoid_: installed agents, enabled agents

**Wrapper**:
The shell functions a user's shell loads (bash/zsh or PowerShell): `agent-sandbox`, plus `<id>` and `<id>-local` for each chosen agent. They replace running an agent on the host with running it in a fresh sandbox. There are two, and they must behave the same.
_Avoid_: launcher, script

**Install**:
The re-runnable `install.sh` / `install.ps1` that readies a machine to run the wrapper: tools, sign-ins, sandbox settings, the clone, and loading the wrapper in new shells.
_Avoid_: setup (that's `sandbox/setup.sh`), bootstrap (Nowhere's), installer

**Project**:
The host folder an agent was launched from. Sessions, history and sandbox names all belong to a project.
_Avoid_: workspace, repo

**Project key**:
The name of a project in the history store, derived from its folder path. It doesn't depend on the agent. Both wrappers must give the same key for the same folder.
_Avoid_: base, base name, hash

**History store**:
The host folder holding each project's saved sessions and prompt history, so `--resume` works across throwaway sandboxes.
_Avoid_: backup, cache

**Earlier sessions**:
Read-only views of the history store (and the host's own sessions) mounted into a sandbox so the agent can look things up in past chats.
_Avoid_: shared history

**Prepare (a sandbox)**:
Copy this repo's `sandbox/` folder and the project's history into a new sandbox, then run `sandbox/setup.sh` once. If any step fails, the agent isn't started.
_Avoid_: setup (that's the script), init, bootstrap

**Staging folder**:
`/tmp/agent-sandbox` inside a sandbox, where prepare puts `sandbox/` and the project's history (`history/`), and close's save step writes the history to copy out (`out/`). It's the only path the wrappers and `sandbox/setup.sh` both know.

**Close (a sandbox)**:
Save a sandbox's history to the history store (the agent's save step writes it to `out/`, which is copied to the store), then delete it. If the save step or the copy fails, the sandbox is kept, stopped, instead.
_Avoid_: cleanup, remove, release

**Leftover sandbox**:
A stopped sandbox of ours that was never closed, because its window was killed or its save failed.
_Avoid_: orphan, stale sandbox

**Sweep**:
Closing every leftover sandbox at the start of a launch.

**Skill sync**:
Making sure every skill in this repo, and every skill repo the wrappers list (`mattpocock/skills`), is installed in sbx once, and refreshing installed skills at most once a day.
_Avoid_: skill install, skill update
