# Agent Sandbox

**Type `claude`, `opencode` or another agent's command as usual: the agent runs in a fresh Docker Sandbox, not on your machine.**

[Install](#install) ·
[Agents](#agents) ·
[Settings](#settings) ·
[Setup by hand](docs/setup.md) ·
[Troubleshooting](docs/troubleshooting.md) ·
[Network policy](NETWORK-POLICY.md) ·
[Glossary](GLOSSARY.md) ·
[Licence](LICENSE)

[![Lint](https://github.com/mookeyj79/Agent-Sandbox/actions/workflows/lint.yml/badge.svg)](https://github.com/mookeyj79/Agent-Sandbox/actions/workflows/lint.yml)
[![Test](https://github.com/mookeyj79/Agent-Sandbox/actions/workflows/test.yml/badge.svg)](https://github.com/mookeyj79/Agent-Sandbox/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Coding agents install packages, run scripts and start processes as they work. Agent Sandbox gives every run of an agent its own [Docker Sandbox](https://docs.docker.com/ai/sandboxes/) (`sbx`), a microVM that's deleted when the agent exits. Your project folder is mounted in, the same skills, tools and working rules are there every time, and nothing the agent installs touches your machine. It runs [Claude Code](https://claude.com/claude-code), [OpenCode](https://opencode.ai), Codex, GitHub Copilot CLI, Devin and Droid; you choose which at install.

It works the same from PowerShell on Windows and from bash or zsh on Linux and macOS. It used to be called Claude-Sandbox: see [Moving from Claude-Sandbox](#moving-from-claude-sandbox).

## Install

You need Windows 11 with Windows Hypervisor Platform turned on, or Linux with KVM. See [Requirements](docs/setup.md#1-requirements) to check.

**Windows** (Windows PowerShell 5.1 or PowerShell 7):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mookeyj79/Agent-Sandbox/main/install.ps1)))
```

**Ubuntu 24.04+ or Debian 13+**, or a distro built on them such as Linux Mint 22+:

```bash
curl -fsSL https://raw.githubusercontent.com/mookeyj79/Agent-Sandbox/main/install.sh | bash
```

The install does every step in [Setup](docs/setup.md) for you:

- First it asks which [agents](#agents) you want, from a numbered list; agents it finds on your machine are ticked, and Claude is ticked on a first install. Enter keeps the ticked ones. Your choice is saved as `AGENT_SANDBOX_AGENTS` in your shell profile. When you choose both `claude` and `opencode`, it also asks whether OpenCode should use your Claude subscription (see [Claude subscription in OpenCode](#claude-subscription-in-opencode); `--opencode-claude-subscription` or `--no-opencode-claude-subscription` answer it without asking, `-OpenCodeClaudeSubscription` or `-NoOpenCodeClaudeSubscription` in PowerShell).
- It installs sbx, Git and the GitHub CLI (with winget, or apt), and PowerShell 7 on Windows. On Linux it adds you to the `kvm` group.
- It signs you in to GitHub and Docker, each in your browser, and sets the network policy and GitHub access for sandboxes. It doesn't sign you in to any agent: see [Signing in](#signing-in).
- It clones this repo to `~/Agent-Sandbox` (set `AGENT_SANDBOX_DIR` to put it elsewhere), and loads the wrapper in every new terminal. If you run it from a clone, it uses that clone.

To choose the agents without being asked, pass them, separated by commas:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mookeyj79/Agent-Sandbox/main/install.ps1))) -Agents claude,opencode
```

```bash
curl -fsSL https://raw.githubusercontent.com/mookeyj79/Agent-Sandbox/main/install.sh | bash -s -- --agents claude,opencode
```

The list replaces your current choice. With no terminal to ask in and no list, the install keeps your current choice (Claude on a first install).

It's safe to run again: anything already done is left alone, and the agent list starts from your current choice. If you use [Nowhere](https://github.com/mookeyj79/Nowhere), the wrapper is loaded from Nowhere's local override, and `goto as` takes you to the clone. Anything the install couldn't do, such as a sign-in with no terminal to ask in, is listed at the end with the command to run.

On Fedora, RHEL, macOS or another distro, or to do it by hand, follow [Setup by hand](docs/setup.md#by-hand).

### Try it

In a new terminal (on Windows, PowerShell 7: `pwsh`):

```text
cd <some project>
claude          # first run downloads the sandbox image (~430 MB)
/login          # inside Claude, once. Later sandboxes start signed in.
```

The launch prints `agent-sandbox (<commit>): starting claude-<folder>-<hash>-<id>`. Inside Claude, check where you are:

```text
! echo $SANDBOX_NAME
claude-my-project-1a2b3c4d-x7k2
```

Outside a sandbox that prints nothing. OpenCode works the same way: run `opencode`, and its sandbox is named `opencode-<folder>-<hash>-<id>`. More ways to tell:

| Check | Sandboxed | Not sandboxed |
|---|---|---|
| `Get-Command claude` (PowerShell) / `type claude` (bash) | `Function` / `claude is a function` | `Application` / a file path |
| On launch | `agent-sandbox (<commit>): starting claude-<folder>-<hash>-<id>` | nothing |
| `! echo $SANDBOX_NAME` inside Claude | `claude-my-project-1a2b3c4d-x7k2` | empty |
| `! whoami` inside Claude | `agent` | your username |
| `sbx ls` in another terminal | sandbox listed as `● running` | nothing |

## Agents

| Agent | Id | Runs as | What it keeps between sandboxes |
|---|---|---|---|
| [Claude Code](https://claude.com/claude-code) | `claude` | `claude`, with your [defaults](#settings) | Sessions and prompt history, so `--resume` works |
| [OpenCode](https://opencode.ai) | `opencode` | `opencode`, with a model [judging each action](#opencodes-approval-mode) | Sessions, so `opencode -c` works |
| Codex | `codex` | `codex`, without approval prompts (set in the sbx kit's config) | Nothing: each sandbox starts with no sessions |
| GitHub Copilot CLI | `copilot` | `copilot --yolo` | Nothing |
| Cursor CLI | `cursor` | `cursor-agent --yolo` | Nothing |
| Devin | `devin` | `devin --permission-mode dangerous --respect-workspace-trust=false` | Nothing |
| Docker Agent | `docker-agent` | `docker-agent run --yolo` | Nothing |
| Droid | `droid` | `droid --auto high` | Nothing |
| Kiro CLI | `kiro` | `kiro-cli chat --trust-all-tools` | Nothing, not even the sign-in |

Every agent gets the same sandbox: the same [skills](#skills), the same tools (Chromium, ShellCheck, Python 3, PowerShell, prek), the sandbox's working rules in its own guidance file, and read-only access to [earlier sessions](#earlier-sessions). Cursor has no guidance file to put the rules in. sbx doesn't give Docker Agent and Kiro the skills, so the wrapper copies them in at each start.

`cursor` and `kiro` are the Cursor and Kiro IDE launchers on your machine, so they're left alone: run those agents with `agent-sandbox --agent cursor` or `--agent kiro`, or `cursor-local` / `kiro-local` on the host. `cursor-local` runs `cursor-agent`, or `agent` if that's what you have, and `docker-agent-local` falls back to `docker agent` when Docker's Docker Agent plugin is installed.

### Signing in

The install signs you in to no agent. Each agent signs in once, and sbx keeps the sign-in for every later sandbox:

| Agent | How it signs in |
|---|---|
| Claude Code | Run `/login` inside Claude in the first sandbox. To use an API key instead, run `sbx secret set anthropic` on the host. |
| OpenCode | On the host, before the first `opencode` run: `sbx secret set openai --oauth` to sign in with ChatGPT, or `sbx secret set openai` for an OpenAI API key. Other providers need an API key stored the same way (`sbx secret set anthropic`, `google`, `groq`, `openrouter`, `xai`); a Claude subscription works only [through `claude-agent`](#claude-subscription-in-opencode). Without any, OpenCode starts on its free `opencode/*` models. |
| Codex | On the host: `sbx secret set openai --oauth` for a ChatGPT plan, or `sbx secret set openai` for an API key. |
| Copilot | It uses the GitHub sign-in the install stored. Your GitHub account needs Copilot access. |
| Cursor | On the host: `sbx secret set cursor` with a Cursor API key, or sign in when Cursor asks in the first sandbox. |
| Devin | Sign in when Devin asks in the first sandbox, by opening the URL it prints. |
| Docker Agent | On the host, an API key for the model provider, such as `sbx secret set anthropic` or `sbx secret set openai`. A Claude subscription doesn't work. |
| Droid | On the host: `sbx secret set droid` with a Factory API key, or sign in when Droid asks in the first sandbox. |
| Kiro | A device sign-in inside the sandbox (`kiro-cli login`). sbx keeps no Kiro sign-in, and the sandbox is deleted on exit, so expect to sign in at every start. |

The Cursor, Devin, Docker Agent, Droid and Kiro sign-ins haven't been tried on a real install yet. If one doesn't work as described, please [open an issue](https://github.com/mookeyj79/Agent-Sandbox/issues).

### Choosing agents

Each **chosen agent** gets two commands, `<id>` and `<id>-local`. Any agent, chosen or not, also runs with `agent-sandbox --agent <id>`. An agent you don't choose keeps its plain command, so `opencode` still runs the OpenCode on your machine until you choose it.

To change your choice, run the install again, or edit `AGENT_SANDBOX_AGENTS` in your shell profile and open a new terminal. If you set up by hand, set it yourself; unset means `claude`:

```powershell
$env:AGENT_SANDBOX_AGENTS = 'claude,opencode'    # bash: export AGENT_SANDBOX_AGENTS=claude,opencode
```

Removing an agent only removes its commands in new terminals. Its saved history and any sandboxes it left are kept.

## What you get

- **Same commands:** `claude`, `claude --resume`, `claude -c`, `claude "fix the bug"`, `opencode`, `opencode run "fix the bug"`, ...
- **Host agents still there:** `claude-local` and `opencode-local` run the agent installed on your machine, with the same arguments, when there is one.
- **A fresh sandbox every run,** deleted when the agent exits. Packages, binaries and stray processes never touch your machine.
- **History is kept:** sessions are saved on your machine and restored into the next sandbox, so `claude --resume` and `opencode -c` work.
- **Old chats are searchable:** any agent can read earlier sessions from your other projects and from host Claude, read-only.
- **Any number of windows,** with the same agent or different ones, in the same folder or different ones. Each gets its own sandbox.
- **Your Claude defaults:** Opus, medium effort, auto permission mode.
- **An auto approval mode for OpenCode:** a model judges each action, so routine work runs, risky actions ask you first and destructive ones are refused.
- **A guard on `rm -r`:** a hook in Claude, and a plugin in OpenCode, stops the agent from recursively deleting the project folder, a folder at its top, or a git repo inside it.
- **Plan usage in view:** Claude's status line, and a segment in OpenCode's prompt footer, show how much of your plan's 5-hour and weekly windows is used and when each resets (`5h 42% (1h20m) 7d 18% (3d4h)`): green under 70%, yellow under 90%, red above. In OpenCode it follows the session's model: a ChatGPT sign-in on an `openai` model, or a Claude subscription through `claude-agent` (after its first reply). Other models and API keys have no plan numbers, so it stays hidden.
- **Commits as your GitHub noreply address**, so a push is never rejected for publishing a private email. Setup reads the account with `gh api user` and leaves an identity you already set.
- **Chromium, ShellCheck, Python 3, PowerShell (`pwsh`) and [prek](https://github.com/j178/prek) installed** in every sandbox before the agent starts, with `pre-commit` running prek so hooks set up elsewhere still work (about a minute, alongside the agent's own update). If an install fails, the launch says so and how to retry.
- **Skills installed for you:** [Matt Pocock's skills](https://github.com/mattpocock/skills) and this repo's own [`/clean-git`](skills/clean-git/SKILL.md), [`/clean-repo`](skills/clean-repo/SKILL.md), [`/clean-docs`](skills/clean-docs/SKILL.md), [`/create-human-guide`](skills/create-human-guide/SKILL.md), [`/land`](skills/land/SKILL.md) and [`/update-readme`](skills/update-readme/SKILL.md), refreshed daily, in every agent.

## Usage

| Command | What happens |
|---|---|
| `<id>`, such as `claude` or `opencode` | Fresh sandbox for this folder, history restored, the agent starts. Deleted on exit. Defined for each chosen agent. |
| `claude --resume` / `claude -c` | Resume an earlier Claude session from this folder. |
| `opencode -c` | Continue the newest OpenCode session from this folder. |
| `claude "do X"` | Start with a prompt. Every argument goes to the agent unchanged. |
| `agent-sandbox --agent <id> ...` | The same as `<id> ...`, for scripts, and for any agent, chosen or not: every argument after the agent id goes to the agent unchanged. Without `--agent` it lists the agents, with the chosen ones marked. |
| `<id>-local ...` | Run the agent installed on the host, with the same arguments. Only there if that agent is on your `PATH` when the terminal opens. |
| `claude.exe ...` (PowerShell) / `command claude ...` (bash) | The same, even when `claude-local` isn't there. |
| `$env:AGENT_SANDBOX_NO_SANDBOX='1'` / `export AGENT_SANDBOX_NO_SANDBOX=1` | Make every `<id>` command use the host for the rest of this shell session. |

## Settings

Set these in your profile (bash: `export NAME=value`), then open a new terminal. The install writes `AGENT_SANDBOX_AGENTS` for you.

| Setting | Default | What it does |
|---|---|---|
| `AGENT_SANDBOX_AGENTS` | `claude` | The [chosen agents](#choosing-agents), separated by commas. |
| `AGENT_SANDBOX_SHARE_HISTORY` | `1` | `0` keeps [earlier sessions](#earlier-sessions) out of every agent's sandbox. |
| `AGENT_SANDBOX_CLAUDE_MODEL` | `opus` | Claude's model: any model alias or ID. |
| `AGENT_SANDBOX_CLAUDE_EFFORT` | `medium` | Claude's effort: `low`, `medium`, `high`, ... |
| `AGENT_SANDBOX_CLAUDE_PERMISSION_MODE` | `auto` | Claude's permission mode: `auto`, `bypassPermissions`, `default`, `acceptEdits` or `plan`. |
| `AGENT_SANDBOX_OPENCODE_PERMISSION_MODE` | `auto` | OpenCode's [approval mode](#opencodes-approval-mode): `auto` or `allow`. |
| `AGENT_SANDBOX_OPENCODE_MODEL` | picked | OpenCode's [default model](#opencodes-model-and-providers), as `provider/model`. |
| `AGENT_SANDBOX_OLLAMA` | unset | OpenCode, Codex, Copilot and Docker Agent: an [Ollama](#ollama) server's `host:port`, such as `localhost:11434`, whose models the agent can use. |
| `AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION` | unset | OpenCode only: `1` runs OpenCode on your [Claude subscription](#claude-subscription-in-opencode). |
| `AGENT_SANDBOX_NO_SANDBOX` | unset | `1` makes every `<id>` command run the host agent instead. |
| `AGENT_SANDBOX_DIR` | `~/Agent-Sandbox` | Install only: where to clone this repo. |
| `AGENT_SANDBOX_REPO` | `https://github.com/mookeyj79/Agent-Sandbox.git` | Install only: the repo to clone. |

### Claude's defaults

New Claude sandboxes start with **Opus, medium effort, auto mode**. A flag overrides these for one run (`claude --model sonnet`), and so do in-session changes (`/model`, Shift+Tab). To change the defaults:

```powershell
$env:AGENT_SANDBOX_CLAUDE_MODEL           = 'opus'      # any model alias or ID
$env:AGENT_SANDBOX_CLAUDE_EFFORT          = 'medium'    # low | medium | high | ...
$env:AGENT_SANDBOX_CLAUDE_PERMISSION_MODE = 'auto'      # auto | bypassPermissions | default | acceptEdits | plan
```

`unset` keeps the sandbox's own default (bash also accepts an empty string). For the permission mode, that default is `bypassPermissions`. The defaults themselves are at the top of `sandbox/setup.sh`.

### Earlier sessions

Every agent can look things up in earlier chats, including ones from other projects and other agents. Each sandbox gets two read-only mounts, and `sandbox/setup.sh` adds a note to the agent's guidance file (`~/.claude/CLAUDE.md`, or `~/.config/opencode/AGENTS.md`) saying where they are:

| Path in the sandbox | Contents |
|---|---|
| `/agent-sandbox-history` | The history store: sessions run in sandboxes, for every agent and project (`claude/<project>/`, `opencode/<project>/`) |
| `/claude-history-host` | The host's `~/.claude/projects`: Claude sessions run directly on the host (mounted only if the folder exists) |

Ask naturally, such as "check how we fixed this in the blog project". Other limits:

- **Reading, not resuming:** `--resume` still only finds the current folder's sessions, so run it from the project the session belongs to.
- **Open windows:** a sandbox's sessions reach the store when it exits, so a chat in a window that's still open isn't visible yet.
- **Privacy:** transcripts hold everything from those sessions, including file contents, command output and anything you pasted, so any sandboxed agent can read all of it. To keep them out, set `AGENT_SANDBOX_SHARE_HISTORY` to `0`. Sessions from the current folder are still restored, because `--resume` needs them.

**Why auto and not bypass?** The sandbox protects your machine, but your project folder is mounted read-write and GitHub is reachable. Auto mode runs routine work without prompts and still blocks risky actions like deleting the project or force-pushing. Choose `bypassPermissions` only if your work is always committed and pushed.

### OpenCode's approval mode

In `auto` mode, the default, a model judges each action OpenCode takes before it runs: routine work (building, testing, editing project files, commits) runs, risky actions (`git push`, discarding work, changes outside the project) ask you first, and plainly destructive ones (deleting the project or a repo, force-pushing to `main`, sending secrets) are refused with a reason OpenCode sees. If the judge fails, times out or gives no clear answer, OpenCode asks you. Reading and searching files aren't judged.

```powershell
$env:AGENT_SANDBOX_OPENCODE_PERMISSION_MODE = 'auto'   # auto | allow   (bash: export AGENT_SANDBOX_OPENCODE_PERMISSION_MODE=auto)
```

- **The judge** is your `small_model` from OpenCode's config if you set one, else the session's model. Each judged action adds a model call, about 2 seconds with a fast model, and uses your plan or API credit.
- **Asking:** the TUI shows the judge's reason in its approval prompt. `opencode run` has no one to ask, so it refuses the action and the agent carries on without it.
- **Your own rules win:** a `deny` in your OpenCode `permission` config stays final.
- **`allow`** (or `unset`) turns the judge off and keeps the sbx kit's setting, which allows every action. The `rm -r` guard still runs either way.

The judge lives in `sandbox/approval-judge.ts`, which setup copies to `~/.config/opencode/plugins/`.

### OpenCode's model and providers

The sbx kit makes every OpenCode provider look signed in, but only a provider with a key stored on the host works; the rest fail with `invalid x-api-key` or the like. So each OpenCode sandbox reads your sbx secrets (`sbx secret ls`) and turns off Anthropic, Google, Groq, OpenRouter, xAI and OpenAI unless one of these gives them a key:

- a secret for it, global or for that sandbox (`sbx secret set <provider>`); an `anthropic` secret counts only as an API key, since sbx's Claude sign-in (`(oauth configured)`) works only in a `claude` sandbox;
- a sign-in OpenCode keeps itself (`opencode auth list` says `stored`);
- your project's own `opencode.json`, which configures that provider or picks one of its models.

Free `opencode/*` models, Ollama and `claude-agent` are never turned off.

The default model is `AGENT_SANDBOX_OPENCODE_MODEL` if you set it (`unset` keeps OpenCode's own choice), else the one your project's `opencode.json` picks. Otherwise each sandbox picks one that works: `claude-agent/sonnet` when the [Claude subscription](#claude-subscription-in-opencode) is on and logged in, else an OpenAI model when `openai` has a secret, else a free `opencode/*` model. Switch models with `/models` in OpenCode; `opencode` itself has no `-m` (only `opencode run` does). A model you pick isn't carried to the next sandbox: set `AGENT_SANDBOX_OPENCODE_MODEL` to keep one.

```powershell
$env:AGENT_SANDBOX_OPENCODE_MODEL = 'openai/gpt-5.6-luna'   # bash: export AGENT_SANDBOX_OPENCODE_MODEL=openai/gpt-5.6-luna
```

### Ollama

OpenCode, Codex, Copilot and Docker Agent can use models from an [Ollama](https://ollama.com) server. Point them at the server in your profile:

```powershell
$env:AGENT_SANDBOX_OLLAMA = 'localhost:11434'   # bash: export AGENT_SANDBOX_OLLAMA=localhost:11434
```

Each new sandbox for one of these agents then asks the server for its models and sets the agent up to use them:

| Agent | What it gets | Using a model |
|---|---|---|
| OpenCode | An `ollama` provider listing the models, beside its other providers | `/models` in OpenCode, or `opencode run -m ollama/<model> "<prompt>"` for one prompt (`opencode` itself has no `-m`) |
| Codex | An `agent-sandbox-ollama` provider in `~/.codex/config.toml` (Codex reserves the name `ollama`), with the models listed in a comment | `codex -c model_provider=agent-sandbox-ollama -m <model>` |
| Copilot | An `ollama` provider and the models in `~/.copilot/providers.json` | `copilot --model ollama/<model>` |
| Docker Agent | An agent file, `~/.agents/ollama.yaml`, listing the models; plain `docker-agent` still runs its default agent | `docker-agent /home/agent/.agents/ollama.yaml` (or `agent-sandbox --agent docker-agent /home/agent/.agents/ollama.yaml`) runs that agent file, on the first model the server lists. Give the full path: a `~` would be read on your machine, not in the sandbox |

Otherwise your default model and sign-in don't change. `localhost` and `127.0.0.1` reach your machine (they become `host.docker.internal` inside the sandbox). If the server doesn't answer, the agent starts anyway, without Ollama, after one warning. Agent Sandbox doesn't install, start or update Ollama, pull models, or change network policy.

**Context:** Ollama's default context (4096 tokens) is too small for a coding agent. Give the server 64k or more, for example by starting it with `OLLAMA_CONTEXT_LENGTH=65536`. At 4096, OpenCode fails as soon as it compacts a session (`Compaction summary did not match the required template`), so a new OpenCode sandbox warns about each model it finds running with under 16k: set `OLLAMA_CONTEXT_LENGTH` (32768 or more) on the Ollama host, restart Ollama, and start a new sandbox.

OpenCode is told each model's context, so it compacts the conversation before Ollama silently drops the start of it. It uses the `num_ctx` the model's Modelfile sets, else the context the model is loaded with when the sandbox starts, and otherwise sets no limit. `OLLAMA_CONTEXT_LENGTH` isn't visible to it, so the reliable way is a model with its context built in:

```
# Modelfile
FROM qwen3:8b
PARAMETER num_ctx 65536
```

Create it with `ollama create qwen3-64k -f Modelfile`, then use `qwen3-64k`.

**A server on another machine** is blocked by the private-range denies in [`NETWORK-POLICY.md`](NETWORK-POLICY.md). There are two ways to reach it:

1. **Forward a port on your machine (keeps the denies).** Forward `localhost:11434` to the server, and leave the setting at `localhost:11434`:
   - Windows (admin PowerShell): `netsh interface portproxy add v4tov4 listenaddress=127.0.0.1 listenport=11434 connectaddress=192.168.1.20 connectport=11434`
   - Linux/macOS: `socat TCP-LISTEN:11434,bind=127.0.0.1,fork,reuseaddr TCP:192.168.1.20:11434`, or `ssh -N -L 11434:localhost:11434 you@192.168.1.20`
2. **Remove the deny for its range**, such as `sbx policy rm network --resource 192.168.0.0/16`, and set `AGENT_SANDBOX_OLLAMA=192.168.1.20:11434`. This opens the whole range to every sandbox.

### Claude subscription in OpenCode

OpenCode can run on your Claude subscription instead of an API key, through its `claude-agent` models. The install turns this on when you answer yes; to turn it on by hand, set this in your profile and open a new terminal:

```powershell
$env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION = '1'    # bash: export AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1
```

Each OpenCode sandbox then gets Claude Code (installed once, about a minute, then reused), connects `claude-agent`, and, once Claude is logged in, makes `claude-agent/sonnet` the default model. A project's own `opencode.json` or `AGENT_SANDBOX_OPENCODE_MODEL` still picks the model. Claude Code updates itself in the sandbox, and the updated version is kept for the next one. The Claude Code that OpenCode runs never sees the sandbox's Anthropic API key, so a turn uses the subscription or fails; it's never billed to the key.

To log in, the first time:

1. Run `opencode` in a project. It prints a warning with a command like `sbx exec -it opencode-myproject-1a2b3c4d-x9k2 claude auth login`.
2. Run that command in a second terminal, while OpenCode is open, and finish in your browser.

When OpenCode exits, the login is saved on your machine (beside the history store, in `agent-sandbox/claude-subscription`, under `%LOCALAPPDATA%` or `~/.local/share`), and later OpenCode sandboxes reuse it. Your host's own Claude login is never copied into a sandbox.

**Known limit:** two OpenCode sandboxes open at once start from the same saved login, and when one refreshes it the other can be logged out. The next start then asks you to log in again.

## Skills

There's nothing to set up. The first time you run an agent, the wrapper installs these into `sbx`, so every sandbox has them, whichever agent it runs:

- **All of [Matt Pocock's skills](https://github.com/mattpocock/skills)** (`mattpocock/skills`), including drafts that the Claude plugin leaves out.
- **This repo's own skills:**

| Skill | What it does |
|---|---|
| `/clean-git` | Merges open PRs that are ready (not a draft, no conflicts, checks passing), then removes dead worktrees and merged branches. Keeps anything with unpushed or unmerged work and reports it. |
| `/clean-repo` | Tidies the files on disk: deletes leftover junk (OS and editor files, merge leftovers, logs, stale build output), untracks junk that was committed, and adds `.gitignore` patterns so it stays out. Never deletes anything it can't identify as junk, runs the repo's checks afterwards, and leaves the change uncommitted for you to review. |
| `/clean-docs` | Cleans AI leftovers out of the docs people read: the agent explaining its own choices, decision records and "alternatives considered" inside a guide, echoed prompts and notes-to-self. Decisions worth keeping move to `docs/adr/` or the agent docs (`CLAUDE.md`, `docs/agents/`); the rest is deleted. The agent can also run it on its own when a doc reads like an agent's notes. Leaves the change uncommitted for you to review. |
| `/create-human-guide` | For the `ready-for-human` issues: tasks the agent can't do for you, because they need your machine, a login, a secret, a browser or your decision. Turns them all into one step-by-step guide so you can clear them in one sitting: tasks in dependency order, copy-paste commands checked against the repo, where to run each one, how to confirm it worked, and how to close the issue. Writes `human-guide.md` and leaves it uncommitted. |
| `/land` | Commits the current work, opens a PR (or uses the one already open), waits for CI on that commit, then squash-merges and updates your local default branch. Stops without merging if a check fails. |
| `/update-readme` | Writes or refreshes the project's README as a GitHub/GitLab front page: a short pitch, a one-command install with a command that proves it works, runnable examples with their output, and links out to the docs for depth. Checks every command, link and example against the repo, recommends the images the page is missing (header, diagram, screenshots, icons) with a path, size and generation prompt for each, and leaves the change uncommitted for you to review. |

This happens silently. If an install fails, you'll see a message, and it's retried on the next run. Installed skills are refreshed at most once a day. A new skill in this repo is installed on the next run after a `git pull`. A skill added to `mattpocock/skills` after the first install isn't picked up by the refresh, so run `sbx skills add mattpocock/skills` to get it.

To remove one of the installed skills, run `sbx skills rm <name>`. It stays removed, because the wrapper installs each skill and skill repo only once. When a skill is deleted or renamed in this repo, the wrapper removes the old one for you on the next run.

To also copy in skills you already have locally (`~/.claude/skills`, `~/.agents/skills`, ...), run `sbx skills import`. Add `--dry-run` first to preview. List the installed skills with `sbx skills ls`.

## How it works

```mermaid
flowchart LR
    A["claude / opencode"] --> B[Clean up stopped sandboxes<br>save their history]
    B --> C[Create sandbox<br>mount earlier sessions]
    C --> D[Prepare: restore history,<br>tools, guidance, defaults]
    D --> E[Agent runs]
    E -->|exit or Ctrl+C| F[Save history<br>delete sandbox]
    F -.->|next run| A
```

Each run of an agent:

1. **Cleans up** stopped sandboxes left from earlier runs of any agent (for example a window closed with the X button): saves their history, then deletes them. If the save fails, it warns you and keeps the sandbox to retry on the next run.
2. **Creates** a sandbox for the agent, named `<agent>-<folder>-<hash>-<id>`, such as `claude-my-project-1a2b3c4d-x7k2`. The hash of the full path keeps `D:\Dev\api` and `D:\Work\api` apart. The random id lets several windows share a folder.
   Then, at most once a day, it deletes every image no sandbox uses, running or stopped. `sbx` keeps each version of an agent's image it downloads and never deletes old ones, which can add up to tens of GB. The new sandbox's own image is in use by then, so it's kept.
3. **Prepares** the sandbox: copies in `sandbox/` and that folder's history for the agent (and, for Docker Agent and Kiro, sbx's skills), then runs `sandbox/setup.sh`. For every agent, setup sets the git identity, makes git ignore the empty `shim-start.lock` that sbx leaves in each workspace, installs Chromium, ShellCheck, Python 3, PowerShell and prek, and adds the sandbox's working rules and the earlier-sessions note to the agent's guidance file. For Claude it also restores the history, installs the `rm -r` guard hook, updates Claude Code and applies your defaults. For OpenCode it imports the saved sessions, updates OpenCode to the newest 2.x, adds your [Ollama](#ollama) server's models when `AGENT_SANDBOX_OLLAMA` is set (as it does for Codex, Copilot and Docker Agent), installs the `rm -r` guard and plan-usage plugins and, in `auto` [approval mode](#opencodes-approval-mode), the approval plugin. If any of this fails, the agent isn't started and the message says why. Earlier sessions are mounted read-only when the sandbox is created.
4. **Starts the agent** in the sandbox, with your arguments.
5. **On exit**, including Ctrl+C, has setup save the agent's history inside the sandbox (`setup.sh --save`), copies it back out and deletes the sandbox. If the save fails, it warns you and stops the sandbox instead, so the next run can retry.

**History store:** `%LOCALAPPDATA%\agent-sandbox\history\` on Windows (shared by PowerShell and Git Bash), or `~/.local/share/agent-sandbox/history/` on Linux/macOS (under `$XDG_DATA_HOME` instead, if you set it). There's one folder per agent, then one per project (`claude/<folder>-<hash>/`). Claude's hold session files (`projects/`) and prompt history (`history.jsonl`); OpenCode's hold one exported file per session (`<session-id>.json`). Delete a project's folder to forget its history.

**Good to know:**
- Several windows on one folder never lose sessions, because session files have unique names. Only the up-arrow prompt history keeps whichever window closed last.
- Anything the agent installs inside the sandbox (apt packages, global npm/pip tools) is gone next run. Files in your project folder are kept.
- Sandboxes are microVMs, not Docker containers, so `docker ps` won't show them. Use `sbx ls`.

## Updating

- **Skills** update automatically: the wrapper runs `sbx skills update` in the background at most once a day. To update now: `sbx skills update`.
- **Claude Code** updates inside each sandbox before it starts, so a new session is already on the latest version. If the update fails, Claude starts on the image's version.
- **OpenCode** updates inside each sandbox before it starts, to the newest 2.x (never to a new major version). If the update fails, OpenCode starts on the image's version.
- **`sbx`:**
  - Windows: `winget upgrade Docker.sbx`
  - Ubuntu: `sudo apt update && sudo apt upgrade docker-sbx`
  - Debian, Fedora, RHEL, tarball: these installs have no repository to update from, so run the same [install command](docs/setup.md#2-install-sbx) again. It downloads the latest release.
  - macOS: `brew upgrade sbx`
- **These scripts:** run `git pull` in the folder you cloned. The next run uses the new versions (open a new terminal first, so the wrapper reloads).

## Moving from Claude-Sandbox

An install from before the rename keeps working, and moves itself over:

- **Your shell profile:** a line that loads `claude-sandbox.sh` or `claude-sandbox.ps1` still works, through a shim that prints a one-line notice per terminal with the line to use instead. Re-running the install replaces its old `# >>> claude-sandbox >>>` block with the new one, and warns about a line you wrote yourself rather than editing it.
- **Settings:** the old `CLAUDE_SANDBOX_*` names still work when the new `AGENT_SANDBOX_*` name isn't set, with one warning per terminal naming the new one. `CLAUDE_SANDBOX_MODEL`, `CLAUDE_SANDBOX_EFFORT` and `CLAUDE_SANDBOX_PERMISSION_MODE` are now `AGENT_SANDBOX_CLAUDE_MODEL`, `AGENT_SANDBOX_CLAUDE_EFFORT` and `AGENT_SANDBOX_CLAUDE_PERMISSION_MODE`, and `CLAUDE_NO_SANDBOX` is now `AGENT_SANDBOX_NO_SANDBOX`.
- **History:** saved history under `claude-sandbox/history/` is moved to `agent-sandbox/history/claude/` at the next start, and again whenever a window still running the old wrapper saves there. If a move fails, the warning gives the command to finish it by hand, and the agent starts anyway. Stopped sandboxes from the old wrapper are saved and cleaned up as usual.
- **The clone:** the install reuses an existing `~/Claude-Sandbox` when there's no `~/Agent-Sandbox`, and leaves it where it is. Its `origin` moves to the new repo URL only when it's exactly the old one, so a fork keeps its remote. The Nowhere bookmark `goto cs` becomes `goto as`.

The shims and the old names go away in a later release.

## Limitations

- **Host agent config isn't used:** your host's `~/.claude` (global settings, status line, plugins, MCP servers, memory) and OpenCode config stay on the host. Project-level config in the repo (`.claude/`, `CLAUDE.md`, `AGENTS.md`, `.mcp.json`) *is* used.
- **Separate history:** `--resume` doesn't mix host and sandboxed sessions, or sessions from different folders. Agents can still [read them](#earlier-sessions).
- **Pasting images** is off by default. Turn it on with `sbx settings set clipboard.imagePaste true`.
- **Linux only inside:** Windows tools (`powershell.exe`, host `.exe` files) aren't available. PowerShell 7 for Linux (`pwsh`) is.
- **Blocked traffic:** local-network UDP (mDNS/SSDP) and ICMP (`ping`).

## Contributing

| File | Purpose |
|---|---|
| `install.ps1`, `install.sh` | The install for Windows and for Ubuntu/Debian (see [Install](#install)) |
| `agent-sandbox.ps1` | PowerShell wrapper (Windows) |
| `agent-sandbox.sh` | bash/zsh wrapper (Linux, macOS, Git Bash) |
| `claude-sandbox.ps1`, `claude-sandbox.sh` | Shims for profiles that still load the old names (see [Moving from Claude-Sandbox](#moving-from-claude-sandbox)) |
| `sandbox/` | Everything that runs inside the sandbox. The wrappers copy it into each new sandbox. |
| `sandbox/setup.sh` | Prepares each new sandbox: restores history, points Claude at earlier sessions, adds the sandbox's working rules to the agent's guidance file (`~/.claude/CLAUDE.md`; `~/.config/opencode/AGENTS.md`, `~/.codex/AGENTS.md`, `~/.copilot/copilot-instructions.md`, `~/.config/devin/AGENTS.md` or `~/.factory/AGENTS.md` for the other agents) and moves the image's rarely needed guidance (network, git auth, workspace mode) to `sbx-reference.md` beside it behind a pointer list, sets the git identity and a global ignore for sbx's `shim-start.lock`, installs a hook (for OpenCode, the `guard-rm.ts` plugin) that stops `rm -r` from deleting the project folder or a repo in it, installs Chromium, ShellCheck, Python 3, PowerShell and prek, updates Claude Code (or OpenCode, to its newest 2.x), adds an Ollama server's models to OpenCode, Codex, Copilot or Docker Agent when one is set, installs OpenCode's approval plugin (`approval-judge.ts`) in auto mode, and applies defaults. The defaults are set here. On close (`--save`) it writes the history for the wrapper to copy out. |
| `sandbox/launch.sh` | Starts the agent in the sandbox with your arguments, once setup has prepared it |
| `sandbox/guard-rm.py`, `sandbox/guard-rm.ts` | The `rm -r` guard: the check itself, and the OpenCode plugin that runs it before each shell call |
| `sandbox/approval-judge.ts` | OpenCode's [approval mode](#opencodes-approval-mode): the plugin that has a model judge each action |
| `sandbox/plan-usage/` | OpenCode's plan-usage plugin: the server part reads the numbers (Claude's from each reply, ChatGPT's from `chatgpt.com`, at most once a minute and only while a session runs), the TUI part shows them in the prompt footer |
| `sandbox/statusline.sh` | Status line (model, folder, branch, context %, tokens, rate limits), installed into each sandbox |
| `skills/` | Skills this repo adds to every sandbox, installed by the wrappers on the first run after each one appears |
| `tests/` | Tests for both wrappers, run against a fake `sbx` (needs Python 3): `tests/check.sh` runs ShellCheck, bats and the OpenCode plugin tests (`bun test`, when Bun is installed) as CI does; `Invoke-Pester tests` (Pester 5) on Windows |
| `tests/agents.tsv` | The agent table both wrappers must match: each agent's id, host binary and the settings passed to setup |
| `docs/sbx-cli.md` | Real `sbx` output the wrappers depend on, for working on them from inside a sandbox, where `sbx` isn't available |
| `docs/setup.md`, `docs/troubleshooting.md` | Setup by hand, requirements and uninstall; fixes for common problems and managing sandboxes by hand |
| `GLOSSARY.md` | The terms the code and docs use (agent, chosen agents, project key, history store, sweep, ...) |
| `CODING_STANDARDS.md` | What a review checks beyond the linters: both wrappers changed together, real `sbx` behaviour, messages that show the wrapper's commit |
| `.githooks/` | Optional pre-commit lint, the same as CI's (ShellCheck is skipped where it isn't installed): `git config core.hooksPath .githooks` |

Keep these files and `skills/` together, as the clone leaves them: the wrappers look for the others next to themselves.

Run `tests/check.sh` before committing: it runs ShellCheck, the text checks, the bats tests and, when Bun is installed, the OpenCode plugin tests, as CI does. PowerShell is tested only in CI. [CODING_STANDARDS.md](CODING_STANDARDS.md) lists what a review checks beyond the linters. Report bugs and requests in [GitHub Issues](https://github.com/mookeyj79/Agent-Sandbox/issues).

---

[Setup by hand](docs/setup.md) · [Troubleshooting](docs/troubleshooting.md) · [Network policy](NETWORK-POLICY.md) · [Glossary](GLOSSARY.md) · [`sbx` reference](docs/sbx-cli.md) · [Issues](https://github.com/mookeyj79/Agent-Sandbox/issues)

## License

[MIT](LICENSE)
