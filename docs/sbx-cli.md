# `sbx` as the wrappers see it

`sbx` runs only on the host, never inside a sandbox, so an agent working on the wrappers can't run it. This page is what we know about the `sbx` calls the wrappers make, captured from real output. `tests/fake-sbx/sbx` imitates it, so keep the two in step.

If you need behaviour that isn't here, ask the user to run the command on the host and paste the output. Then add it to this page in the same change.

Last captured from **0.55.0**. Minimum version: **0.51.0** (`sbx version`), the first one with the read-only mounts the wrappers add.

## `sbx skills add`

```
❯ sbx skills add --help

  EXPERIMENTAL: this command may change or be removed in future releases.

  Description:
    Install skills from a Git repository for use in Docker Sandboxes. The
    repository must contain one or more valid SKILL.md files.

    All discovered skills are installed when --skill is omitted. Use --skill one
    or more times, or pass a comma-separated list, to install only named skills.
    Replacing an installed skill requires confirmation; use --force to skip
    prompts.

    The repository can be specified as a Git URL or as GitHub owner/repository
    shorthand. Skills installed with this command can later be refreshed with
    'sbx skills update'.

  Usage:
    sbx skills add REPOSITORY [flags]

  Flags:
    -f, --force               Overwrite existing skills without prompting
    -h, --help                help for add
    -s, --skill stringArray   Add only the named skill (repeatable or comma-separated)

  Global Flags:
        --cloud      Dispatch to Docker Cloud Sandboxes API instead of local sandboxd
    -D, --debug      Enable debug logging
        --no-input   Never prompt; commands that need an answer fail with the command to run instead
```

**Already installed:** `sbx` asks before replacing each skill:

```
❯ sbx skills add mookeyj79/Claude-Sandbox

  Overwrite "clean-git"? (y/N) y

  Replaced skill clean-git

  Overwrite "update-readme"? (y/N) y

  Replaced skill update-readme
  Added 2 skills into C:\Users\mooke\AppData\Local\DockerSandboxes\sandboxes\state\agent-skills
  Sandboxes sharing skills read-only link store entries at start, so a newly stored skill appears there after their next start; read-write sandboxes see it immediately. Agents may also scan skills only on startup.
```

How that question fails with no one to answer it:

| Run as | Output | Exit |
|---|---|---|
| stdin not a terminal (no `--no-input`) | `error: stdin is not a terminal; run this command in a terminal to answer the prompt` | non-zero |
| `--no-input` | `error: prompts are disabled by --no-input; run without --no-input to answer the prompt` | 1 |

With stdin attached to a console and output hidden, it waits for an answer forever. That was the 30-minute launch hang fixed in #8.

The wrappers install one skill (or one whole repo) per call with `--no-input`. Overwriting is the only question `sbx skills add --skill <name>` asks, so the `--no-input` error means the skill is already installed.

## `sbx skills update`

Re-downloads every skill installed with `sbx skills add` from the repo it came from. It **doesn't** add skills that were never installed, which is why the wrappers install new repo skills themselves (#11).

It still works for skills installed from the repo's old name, `mookeyj79/Claude-Sandbox`, through GitHub's redirect to `mookeyj79/Agent-Sandbox`, so no `rm` and re-add is needed. From #97, sbx 0.55.0 on Windows, with this repo's six skills installed under the old name:

```
❯ sbx skills update
Skill "ai-behavior-trees-utility-ai" is already up to date
...
Updated skill clean-docs
Updated skill clean-git
Updated skill clean-repo
Updated skill create-human-guide
...
Updated skill land
...
Updated skill update-readme
...
Updated 6 skills in C:\Users\<user>\AppData\Local\DockerSandboxes\sandboxes\state\agent-skills
```

The same redirect serves `git ls-remote` on the old URL (same `HEAD`), the old raw `install.sh` and `install.ps1` URLs (HTTP 200, same size) and `gh repo view mookeyj79/Claude-Sandbox` (prints `"nameWithOwner":"mookeyj79/Agent-Sandbox"`).

## `sbx skills rm` and `sbx skills ls`

`sbx skills rm SKILL... [-f|--force]` (aliases `remove`, `delete`) removes skills from the store; it asks for confirmation unless given `--force`. Removal reaches running sandboxes at once: their link to the skill stops resolving.

The wrappers remove a skill they installed from this repo's `skills/` once it's gone from there (deleted or renamed), so sandboxes stop loading it. For a skill that isn't installed, `rm` fails and prints:

```
❯ sbx skills rm --force ship --no-input
error: skill "ship" is not installed
  try: sbx skills ls
```

The wrappers count that as removed, since it's usually a skill already removed by hand, and warn only on other failures.

`sbx skills ls` lists every installed skill and its store:

```
❯ sbx skills ls

  SKILL                             STORE
  ai-behavior-trees-utility-ai      C:\Users\mooke\AppData\Local\DockerSandboxes\sandboxes\state\agent-skills
  land                              C:\Users\mooke\AppData\Local\DockerSandboxes\sandboxes\state\agent-skills
```

Captured with stdout not a terminal (sbx 0.55.0), the table has no leading blank line or indent; the wrappers split on whitespace, so both parse.

For agents whose kit mounts no skills store (`docker-agent`, `kiro`; see [the basic agents' kits](#the-basic-agents-kits)), the wrappers read the store's path from the first row's STORE column (everything after the skill name, which has no spaces) and `sbx cp` that folder into the sandbox. With no skills installed they copy nothing. What `ls` prints with no skills isn't captured; the fake prints only the header.

## Disk usage: `sbx df`, `sbx prune`, `sbx reset`

Nearly all of sbx's disk use is under `%LOCALAPPDATA%\DockerSandboxes\sandboxes\state\sandboxd\containerd`, and most of it is cached images, not sandboxes. With one sandbox running (sbx 0.54.0), that folder held 62.7 GB: 44.6 GB of image snapshots (`io.containerd.snapshotter.v1.erofs`), 8 GB of image layers (`io.containerd.content.v1.content`) and a 10 GB block volume (sparse, see below). `sbx df` showed 23 images with one in use, and couldn't measure their size:

```
❯ sbx df

  TYPE            TOTAL   ACTIVE   SIZE      RECLAIMABLE
  Images          23      1        unknown   unknown
  Containers      1       1        1.285GB   0B (0%)
  Local Volumes   1       1        9.503MB   0B (0%)
```

Each sandbox has two sparse disk files, sized at their maximum: a 20 GB writable layer (`root\io.containerd.snapshotter.v1.erofs\snapshots\<n>\rwlayer.img`) and a 10 GB Docker volume (`root\com.docker.volume.driver.v1.block\images\<sandbox>-docker.img`). Explorer's Size, a folder's Properties and `Get-ChildItem` count those full 30 GB; only "Size on disk", WizTree's Allocated column and drive free space show what they hold. With one sandbox running and one image cached (sbx 0.54.0), `DockerSandboxes` was 32.4 GB by size but 3.7 GB allocated: `rwlayer.img` 1.24 GB, the volume under 30 MB. Space the sandbox frees inside its disk may not be handed back to Windows, so a long-lived sandbox's files can grow toward their maximum; both are deleted with the sandbox.

`sbx df` also takes `--format table|json|yaml` / `--json` (JSON shape not captured). `--verbose` lists each image, container and volume. Most images are untagged old `sbx/claude` pulls; `CONTAINERS` counts stopped sandboxes too. An image shows on two rows (same IMAGE ID) when it's also tagged as a template:

```
❯ sbx df --verbose

  Images space usage
  REPOSITORY                                TAG                IMAGE ID       CREATED   SIZE      SHARED SIZE   UNIQUE SIZE   CONTAINERS
  docker.io/library/sandbox-kit-assembled   3344a263200166f7   55dabccee96c   2w        unknown   0B            unknown       0
  docker.io/sbx/claude                      <none>             55dabccee96c   2w        unknown   0B            unknown       0
  docker.io/library/sandbox-kit-assembled   8c076eb8c89a6a0d   6925fc818508   3h        unknown   0B            unknown       1
  docker.io/sbx/claude                      <none>             6925fc818508   3h        unknown   0B            unknown       1
  docker.io/sbx/claude                      <none>             01b847e74f7a   1w        unknown   25.71kB       unknown       0

  Containers space usage
  CONTAINER ID   IMAGE                                    LOCAL VOLUMES   SIZE      CREATED   STATUS    NAMES
  26fd3c64ec27   sandbox-kit-assembled:8c076eb8c89a6a0d   1               1.332GB   16m       running   claude-ai-environment-48af6ad7-7oab

  Local volumes space usage
  VOLUME NAME                                  LINKS   SIZE
  claude-ai-environment-48af6ad7-7oab-docker   1       9.503MB
```

`sbx template ls` lists only the tagged `sandbox-kit-assembled` images, but `sbx template rm TAG|DIGEST|ID` (aliases `remove`, `delete`; `-f/--force` skips the confirmation) removes any image by ID or ID prefix, untagged ones included:

```
❯ sbx template rm fd56087ae3f3

  Remove template "fd56087ae3f3"? This cannot be undone. (y/N) y

  Removed template fd56087ae3f3
```

Removing the image ID removes all of its rows. Once a day the wrappers remove every image whose rows all show 0 containers and that is not the newest (by CREATED) of one of its repositories, just after creating their own sandbox, so the image it runs on is in use. `sandbox-kit-assembled` is shared by every kit, so it counts only for an image with no other repository. Keeping each kit's newest image matters with several agents: a start whose kit image was removed shows `image — pulling…` and took 5 minutes or more on the host. sbx has no command of its own to prune images.

`sbx prune` removes only **stopped sandboxes**, never images. `--dry-run` lists them, `--force` skips the confirmation, and `--filter until=<RFC 3339 | Unix time | Go duration>` keeps sandboxes stopped more recently. It also deletes secrets scoped to each pruned sandbox.

`sbx reset` (`--force`, `--preserve-secrets`) returns sbx to a fresh install. It clears the image cache, but it also stops every sandbox, deletes all local policy rules (see [`NETWORK-POLICY.md`](../NETWORK-POLICY.md)), signs you out and deletes stored secrets unless `--preserve-secrets` is passed.

## `sbx ls`

The table, real output. A stopped sandbox has a hollow `○`, a running one `●`. The STATUS column holds both the dot and the word, so with plain whitespace splitting the word is field 3 or 4.

```
❯ sbx ls

  SANDBOX                               AGENT    STATUS      PORTS   WORKSPACE                                                                                               CREATED
  claude-claude-sandbox-a2047990-vsqj   claude   ● running           D:\Dev\Claude-Sandbox, C:\Users\mooke\AppData\Local\claude-sandbox\history:/claude-history-sandbox:ro   48m
  stop-test                             claude   ○ stopped           C:\Users\mooke
```

A mount whose host folder is gone is marked `(missing)` in WORKSPACE (sbx 0.55.0). Here a sandbox from the old wrapper lost its history folder when the new wrapper moved `claude-sandbox\history` (#113):

```
claude-ai-environment-48af6ad7-pxru   claude   ● running           D:\Dev\AI-Environment, C:\Users\<user>\AppData\Local\claude-sandbox\history:/claude-history-sandbox:ro (missing), C:\Users\<user>\.claude\projects:/claude-history-host:ro   10h
```

`sbx ls --json` (the PowerShell wrapper reads `name` and `status`):

```json
[
  {
    "name": "stop-test",
    "id": "f0754bfc-9847-4e8c-ad4a-7a8002107bc9",
    "agent": "claude",
    "status": "stopped",
    "last_used_at": "2026-11-09T20:58:47.2102051Z",
    "mounts": [
      "C:\\Users\\mooke:/c/Users/mooke",
      "C:\\Users\\mooke\\AppData\\Local\\DockerSandboxes\\sandboxes\\state\\agent-skills:/home/agent/.claude/skills:ro"
    ],
    "workspaces": [
      "C:\\Users\\mooke"
    ],
    "created_at": "2026-11-09T20:58:32Z"
  }
]
```

## For the install: `sbx version`, `sbx diagnose`, `sbx login`, `sbx policy` and `sbx secret`

`install.sh` and `install.ps1` call these. Real output from sbx 0.54.1 on Windows, shortened.

`sbx version` prints the version, then the commit:

```
v0.54.1 3df896d5784200e8dfe6dca28ebd7102fe064169
```

sbx 0.55.0 adds a prefix and the build: `sbx version v0.55.0 4e3a1998da25c1634f14e4c6ddc6ccefc9904449 (build 46438929366.1)`. The install takes the first `x.y.z`, so both match.

sbx has no `whoami` or status command, and `sbx login --no-input` fails the same way whether or not you're signed in:

```
❯ sbx login --no-input

  error: interactive sign-in is disabled by --no-input
    try: echo "$DOCKER_PAT" | sbx login --username <user> --password-stdin
```

`sbx login` when you're already signed in says so. On Linux Mint 22.3 (sbx version not recorded) it also printed a warning about sbx's schedule service:

```
❯ sbx login

  You are signed in [username: <user>]
  warning: schedule credential exchange failed: the schedule service could not verify your Docker sign-in
```

The sign-in itself worked: the install then finished and sandboxes started. Nothing here uses sbx's schedule service, so the warning can be ignored.

`sbx diagnose` is what reports both the sign-in and the global network policy, in its CONNECTION section. It takes a few seconds:

```
❯ sbx diagnose

  INSTALLATION
    ✓ CLI binary — found
    ✓ Binary version — v0.54.1
    ✓ Daemon — healthy
        version v0.54.1
  ...
  CONNECTION
    ✓ Version match — v0.54.1
    ✓ Socket — path configured
    ✓ SSH client config — not configured
    ⊘ Claude Desktop SSH shell — local SSH not configured
    ✓ Authentication — authenticated
    ✓ Global network policy — initialized
    ✓ TLS trust store — not overridden in this shell

    17 passed · 3 skipped
```

The install counts you as signed in only on an `Authentication <mark> authenticated` line, and the policy as set only on `Global network policy <mark> initialized`. The signed-out and not-initialized lines aren't captured yet, so anything else means "not done". Windows PowerShell may decode the marks and the dash as other characters, so the patterns don't match on them.

`sbx policy init --help`: `init allow-all|balanced|deny-all` is "a one-time setup. Use sbx policy reset to clear all policies and start over." What a second `init` does isn't captured, so the install runs it only when `diagnose` doesn't say initialized. `sbx policy ls` lists the global policies as `local` policies that apply to `all`:

```
  POLICY                                 SOURCE   APPLIES TO                          SUMMARY
  2c36de72-5d19-4c32-bfed-477d9f113ec6   kit      sandbox:claude-example-48af6ad7-2d8i   network: 8 allow
  default-deny-all                       local    all                                 network: deny when no rule decides
  local-policy                           local    all                                 network: 213 allow, 7 deny; filesystem read: 1 allow; filesystem write: 1 allow
```

`sbx secret ls` never shows a value. A secret stored with `-t` shows as `(stored)`; how a `--command` secret shows isn't captured:

```
  SCOPE                                TYPE      NAME        SECRET
  (global)                             service    github      (stored)
  claude-example-c0a307ea-fry4         service    github      (stored)
  (global)                             service    anthropic   (oauth configured)
```

`sbx secret set [SERVICE]` (from `--help`): service secrets are global unless `--sandbox` is given. `--command <cmd>` stores a command instead of a value; sbx runs it on the host, from a fresh temporary folder, when it needs the value, and caches the value for `--refresh` (default `55m`). It runs the command once when storing, and fails if it fails:

```
  error: verify command failed (exit_status): command: exit status 1 (use --show-error to show the resolver error); use --no-verify to store without resolving now
    try: sbx secret set --help
```

`-f` / `--force` overwrites an existing secret without asking, so the install runs `sbx secret set github --command 'gh auth token' -f --no-input` on every run. `-t` puts the value in shell history. `sbx secret set github --command --help` doesn't show help: it stores `--help` as the command, and the verify step fails.

## `sbx create`

The wrappers run `sbx create --no-input --name <name> claude <workspace> [<host>:<path>:ro ...]`. Real output from sbx 0.55.0 on Linux Mint, with the wrappers' two history mounts:

```
❯ sbx create --name sbx-test claude "$PWD" \
    "$HOME/.local/share/claude-sandbox/history:/claude-history-sandbox:ro" \
    "$HOME/.claude/projects:/claude-history-host:ro"

    ○ claude — now ships as a kit; resolving docker.io/sbx/claude:latest

  Workspace directory /home/<user>/.local/share/claude-sandbox/history does not exist. Would you like to create it? (y/N) y

  Created workspace directory /home/<user>/.local/share/claude-sandbox/history

  SANDBOX
    Name:       sbx-test
    Agent:      claude
    Kit:        docker.io/sbx/claude@sha256:50775e14...
    Workspace:  ~/Dev/<project> (rw)
                ~/.local/share/claude-sandbox/history → /claude-history-sandbox (ro)
                ~/.claude/projects → /claude-history-host (ro)
    ...

  IMAGE
    ✓ image — ready

    ✓ Created sandbox sbx-test
        try: sbx run --name sbx-test
```

**A missing mount folder:** sbx asks before creating it, as above. The wrappers hide `create`'s output, so without `--no-input` that question was invisible and the first `claude` on a new machine waited forever. The wrappers now create the history folder first, and pass `--no-input` so any other question fails at once. What `--no-input` prints for this question isn't captured; the fake sbx uses the generic message from [`sbx skills add`](#sbx-skills-add).

**A workspace that holds sbx's own state:** sbx refuses it. On Windows that state is under `%LOCALAPPDATA%\DockerSandboxes\`, so the home folder or anything above it can't be a workspace. Real output from sbx 0.55.0 on Windows:

```
error: mount "C:\\Users\\<user>" overlaps Sandboxes configuration, data, state or credentials; choose a narrower host source or explicitly enable mounts.allowSensitiveState
```

The wrappers match `overlaps Sandboxes configuration` and stop with their own message, without the retry below. They don't enable `mounts.allowSensitiveState`: it would hand the sandbox sbx's credentials. Not captured: which folders count on macOS and Linux, and where that setting lives.

**An `opencode` sandbox:** the same shape, `sbx create --no-input --name <name> opencode <workspace> [mounts]`. It asks nothing under `--no-input`; with no OpenAI sign-in stored it only warns. Real output from sbx 0.55.0 on Windows (kit OpenCode 2.4.4), with the mounts the wrappers used then:

```
❯ sbx create --no-input --name sbx-oc-test opencode D:\Dev\AI-Environment\Claude-Sandbox C:\Users\<user>\AppData\Local\claude-sandbox\history:/claude-history-sandbox:ro C:\Users\<user>\.claude\projects:/claude-history-host:ro
  ○ opencode — now ships as a kit; resolving docker.io/sbx/opencode:latest

SANDBOX
  Name:       sbx-oc-test
  Agent:      opencode
  Kit:        docker.io/sbx/opencode@sha256:6d197ab2...
  Workspace:  D:\Dev\AI-Environment\Claude-Sandbox → /d/Dev/AI-Environment/Claude-Sandbox (rw)
              C:\Users\<user>\AppData\Local\claude-sandbox\history → /claude-history-sandbox (ro)
              C:\Users\<user>\.claude\projects → /claude-history-host (ro)
  Skills:     122 entries · read-only
    Source:   C:\Users\<user>\AppData\Local\DockerSandboxes\sandboxes\state\agent-skills
    Target:   /home/agent/.config/opencode/skills
  ...

IMAGE
  ○ image — checking…
  ✓ image — ready
warning: no OpenAI credentials available; opencode will start logged-out. Set credentials on the host before creating sandboxes: sign in with ChatGPT (recommended) or store an OpenAI API key read from stdin
  try: sbx secret set openai --oauth
   or: sbx secret set openai

  ✓ Created sandbox sbx-oc-test
```

`sbx ls` shows `opencode` in the AGENT column (`"agent": "opencode"` in `--json`). `sbx exec` starts in the project's same-path mount, as for `claude`, and inherits `OPENCODE_CONFIG_CONTENT={"permission":{"*":"allow"}}`. The kit's `~/.config/opencode/AGENTS.md` holds sbx's `<!-- sbx:guidance start/end -->` block and an `# OpenCode` note; because it exists, OpenCode never loads `~/.claude/CLAUDE.md` (which doesn't exist there either). The kit has no `python3`. From #59.

### The basic agents' kits

From #113: sbx 0.55.0 on Windows, `sbx create --no-input --name <name> <agent> <workspace> <history mounts>` for each kit, with 122 skills installed. Every create asked nothing and exited 0. The kits run as `agent` (uid 1000, `HOME=/home/agent`), start in the project's same-path mount and set `GH_TOKEN`.

| Agent | Kit | `Skills:` line, Target | Store mounted at (`sbx ls --json`) | Binary, version | Guidance file in the kit |
|---|---|---|---|---|---|
| `codex` | `sha256:1021dd3b…` | `read-only`, `~/.agents/skills` | `~/.agents/skills` | `~/.local/bin/codex`, codex-cli 0.174.0 | `~/.codex/AGENTS.md` (404 lines) |
| `copilot` | `sha256:2b5769bb…` | `linked, read-only`, `~/.copilot/skills` | `/run/sbx/skills-shared` | `~/.local/bin/copilot`, 1.0.121 | none |
| `cursor` | `sha256:20baa863…` | `read-only`, `~/.cursor/skills` | `~/.cursor/skills` | `~/.local/bin/cursor-agent`, 2026.12.04-3564be9 | none |
| `devin` | `sha256:d14fb29e…` | `linked, read-only`, `~/.agents/skills` | `/run/sbx/skills-shared` | `~/.local/bin/devin`, 3000.16.16 | `~/AGENTS.md` (390 lines) |
| `docker-agent` | `sha256:523e9cd0…` | no `Skills:` line | none | `/usr/local/bin/docker-agent`, v1.170.1 | `~/AGENTS.md` (373 lines) |
| `droid` | `sha256:692f4441…` | `linked, read-only`, `~/.factory/skills` | `/run/sbx/skills-shared` | `~/.local/bin/droid`, 1.28.0 | none |
| `kiro` | `sha256:84f4ccb3…` | no `Skills:` line | none | `~/.local/bin/kiro-cli`, 3.8.2 | none |

`linked` kits mount the store at `/run/sbx/skills-shared` and fill the Target with links to it; either way the Target listed 122 entries. `docker-agent` and `kiro` really mount no store, and the kit has no `~/.agents` folder. Only `codex` prints a credential line (`✓ OpenAI — using stored OAuth credentials`, from the stored `openai` secret). A `linked` kit, and one with no store:

```
❯ sbx create --no-input --name hc113-copilot copilot D:\...\create-copilot C:\Users\<user>\AppData\Local\agent-sandbox\history:/agent-sandbox-history:ro C:\Users\<user>\.claude\projects:/claude-history-host:ro
  ○ copilot — now ships as a kit; resolving docker.io/sbx/copilot:latest

SANDBOX
  Name:       hc113-copilot
  Agent:      copilot
  Kit:        docker.io/sbx/copilot@sha256:2b5769bb...
  Workspace:  D:\...\create-copilot → /d/.../create-copilot (rw)
              C:\Users\<user>\AppData\Local\agent-sandbox\history → /agent-sandbox-history (ro)
              C:\Users\<user>\.claude\projects → /claude-history-host (ro)
  Skills:     122 entries · linked, read-only
    Source:   C:\Users\<user>\AppData\Local\DockerSandboxes\sandboxes\state\agent-skills
    Target:   /home/agent/.copilot/skills
  ...
  ✓ Created sandbox hc113-copilot

❯ sbx create --no-input --name hc113-kiro kiro ...
  ...
              C:\Users\<user>\.claude\projects → /claude-history-host (ro)
  Image:      docker.io/sbx/kiro@sha256:84f4ccb3...
  ...
  ✓ Created sandbox hc113-kiro
```

In each kit: `codex`'s `~/.codex/config.toml` sets `approval_policy = "never"`, `sandbox_mode = "danger-full-access"` and `model_provider = "sandboxd"`. The launch flags the wrappers pass are all in `--help`: `copilot --yolo`, `cursor-agent --yolo` ("Alias for --force"), `devin --permission-mode dangerous` and `--respect-workspace-trust`, `docker-agent run --yolo` (also `--exec` and `--model [agent=]provider/model`, repeatable), `droid --auto low|medium|high`, `kiro-cli chat --trust-all-tools`. Credential variables (names only): `codex` `OPENAI_API_KEY`; `copilot` `COPILOT_GITHUB_TOKEN`; `droid` `FACTORY_API_KEY`; `docker-agent` `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GITHUB_TOKEN`; `cursor` and `kiro` none. `docker-agent run --help` says its agent picker offers "the built-in agents plus any configs in ~/.agents", and `--no-kit` skips staging "a docker-agent kit (skills, prompt files) when running in a sandbox". `kiro-cli whoami` prints `Not logged in`; `kiro-cli login` takes `--use-device-flow`, `--license free|pro` and `--social google|github`.

**Through the wrapper** (`agent-sandbox --agent <id>`, d875927): `codex` and `copilot` signed in as the README says, started without an approval prompt, saw the skills and the sandbox's working rules, ran a shell command in the project, and close deleted the sandbox. `docker-agent`'s close also deleted its sandbox. Not run, for want of an account: `cursor`, `devin`, `docker-agent` (a turn), `droid`, `kiro`. Not captured: turns against an Ollama server (none was running), and what `sbx skills ls` prints with no skills installed.

## `sbx exec` on a stopped sandbox

`sbx exec` starts a stopped sandbox first, then runs the command. The sandbox stays running afterwards. There is no `sbx start`. `sbx rm --force` removes the sandbox whether it is running or stopped. Captured in PowerShell, where `$?` is `True` when the exit code is 0:

```
❯ sbx stop exec-test

  Stopped sandbox exec-test
    try: sbx run --name exec-test

❯ sbx exec exec-test true; echo "exit $?"

    ✓ sandbox exec-test — started

exit True

❯ sbx ls

  SANDBOX     AGENT    STATUS      PORTS   WORKSPACE                              CREATED
  exec-test   claude   ● running           D:\Dev\AI-Environment\Claude-Sandbox   13s

❯ sbx start exec-test; echo "exit $?"

  error: sbx: unknown command: sbx start
    try: sbx --help

exit False

❯ sbx exec exec-test true; echo "exit $?"
exit True

❯ sbx rm --force exec-test

  Removed sandbox exec-test
```

The start took about 3 s. The `started` line shows only when the sandbox had to be started, but this capture doesn't show whether it goes to stdout or stderr. `sbx start` printed the full `sbx --help` before the error. The full command list (0.55) has no `start`: `attach` starts only a stopped *cloud* sandbox.

## Claude in an `opencode` sandbox

The `opencode` kit has no `claude` binary and no Claude sign-in. Captured with sbx 0.55 on Windows (kit `sha256:6d197ab2…`, OpenCode 2.4.4), with the host signed in to sbx with a Claude subscription and an OpenAI OAuth secret stored:

```
❯ sbx create --no-input --name cc-oc opencode "$PWD"
    ...
  IMAGE
    ✓ image — ready
    ✓ OpenAI — using stored OAuth credentials
    ...
❯ sbx exec cc-oc bash -lc 'command -v claude; claude --version'
bash: line 1: claude: command not found
❯ sbx exec cc-oc bash -lc 'ls -la ~/.claude'
ls: cannot access '/home/agent/.claude': No such file or directory
```

`create` lists only the OpenAI credential. There's no Claude line, and sbx injects no Claude token for `api.anthropic.com` (a call with an empty bearer gets `authentication_error`, `Invalid bearer token`).

**Installing and signing in by hand works.** The native installer runs in the sandbox (about 50 s) and `claude auth login` completes through the browser:

```
❯ sbx exec cc-oc bash -lc 'curl -fsSL https://claude.ai/install.sh | bash; sudo ln -sf ~/.local/bin/claude /usr/local/bin/claude; claude --version'
...
✔ Claude Code successfully installed!
  Version: 2.1.337
  Location: ~/.local/bin/claude
...
2.1.337 (Claude Code)
❯ sbx exec -it cc-oc bash -lc 'claude auth login'
Opening browser to sign in…
If the browser didn't open, visit:
https://claude.ai/oauth/authorize?...
Paste code here if prompted > Login successful.
❯ sbx exec cc-oc bash -lc 'claude auth status; jq -r ".claudeAiOauth | keys" ~/.claude/.credentials.json'
{
  "loggedIn": true,
  "authMethod": "api_key",
  "apiProvider": "firstParty",
  ...
  "apiKeySource": "ANTHROPIC_API_KEY"
}
[ "accessToken", "accountUuid", "expiresAt", "organizationUuid", "rateLimitTier",
  "refreshToken", "refreshTokenExpiresAt", "scopes", "subscriptionType", "subscriptionTypeSource" ]
```

The login writes a real OAuth token to `~/.claude/.credentials.json`. This kit sets `ANTHROPIC_API_KEY` in the environment, though, so `claude auth status` reports the API key, not the subscription.

**OpenCode lists no `claude-agent` models**, even with `claude` installed and signed in. `opencode models` takes no provider argument (`Unexpected positional argument: "claude-agent"`). Its full list has only `anthropic/*` and `openrouter/*` Claude models. `opencode run -m ""` fell back to the default `qwen/qwen4-35b-a3b` and failed with `Missing Authentication header`.

**`oauth/usage` answers from inside the sandbox** with the token from that login:

```
❯ sbx exec cc-oc bash -lc 'curl -s https://api.anthropic.com/api/oauth/usage -H "Authorization: Bearer $(jq -r .claudeAiOauth.accessToken ~/.claude/.credentials.json)" -H "anthropic-beta: oauth-2025-04-20"'
{"five_hour":{"utilization":3.0,"utilization_precise":3.0,"resets_at":"2026-12-05T07:10:00.291290+00:00",...},
 "seven_day":{"utilization":16.0,"utilization_precise":15.2,"resets_at":"2026-12-10T14:00:00.291314+00:00",...},
 ...
 "limits":[{"kind":"session","group":"session","percent":3,...},
           {"kind":"weekly_all","group":"weekly","percent":16,...},
           {"kind":"weekly_scoped","group":"weekly","percent":3,"scope":{"model":{"id":null,"display_name":"Fable"},...},...}],
 ...}
```

`utilization` is a percent (0 to 100), not a fraction. Both windows are there.

`opencode session list` prints nothing when there are no sessions. `opencode session list --format json` works, and `session export` with an empty id fails with `Expected a string starting with "ses"`.

### `claude-agent` on the subscription

OpenCode lists `claude-agent` models only after the integration is connected. Captured with sbx 0.55 on Windows (kit `sha256:93dcef58…`), with `claude` 2.1.337 installed and signed in as above, and no Anthropic secret stored in sbx:

```
❯ sbx exec cc-oc bash -lc 'echo "key set: ${ANTHROPIC_API_KEY:+yes}"; claude auth status | grep -E "authMethod|apiKeySource"; ANTHROPIC_API_KEY= claude auth status | grep -E "authMethod|apiKeySource"'
key set: yes
  "authMethod": "api_key",
  "apiKeySource": "ANTHROPIC_API_KEY"
  "authMethod": "claude.ai",
❯ sbx exec cc-oc bash -lc 'opencode service restart; opencode auth login claude-agent'   # stdin from an empty file, no terminal
http://127.0.0.1:49374
┌  Connect an integration
◇  Connected to Claude Agent
└  Done
❯ sbx exec cc-oc bash -lc 'opencode models | grep ^claude-agent/; opencode auth list'
claude-agent/claude-fable-5-2[1m]
claude-agent/haiku
claude-agent/opus
claude-agent/sonnet
Anthropic       ANTHROPIC_API_KEY           environment
Claude Agent    Claude Agent                stored
...
```

`opencode service restart` starts the service, and `opencode auth login claude-agent` connects with no terminal. The models show at once.

**The kit's `ANTHROPIC_API_KEY` reaches the spawned `claude` and fails.** Setting `providers.claude-agent.settings.apiKey` to `""` in `~/.config/opencode/opencode.json` doesn't change that. Both ways, a turn ends in the same error:

```
❯ sbx exec cc-oc bash -lc 'opencode run -m claude-agent/sonnet --format json "Reply with the single word: pong" | jq -c "select(.type==\"text\" or .type==\"step_finish\" or .type==\"error\") | {type, text: .part.text, cost: .part.cost, error}"'
{"type":"error","text":null,"cost":null,"error":{"type":"provider.unknown","message":"Invalid API key · Fix external API key"}}
```

This sbx holds no Anthropic secret, so the kit's key is not a valid key. With one stored, the same route might bill the API key instead of failing. That case isn't captured.

**A wrapper set as `OPENCODE_CLAUDE_PATH` works.** It runs `claude` without the key:

```
❯ sbx exec cc-oc bash -lc 'printf "#!/bin/sh\nexec env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN /usr/local/bin/claude \"\$@\"\n" | sudo tee /usr/local/bin/claude-sub >/dev/null; sudo chmod +x /usr/local/bin/claude-sub; claude-sub auth status | grep authMethod; opencode service set env OPENCODE_CLAUDE_PATH /usr/local/bin/claude-sub; opencode service restart'
  "authMethod": "claude.ai",
http://127.0.0.1:49374
❯ sbx exec cc-oc bash -lc 'opencode run -m claude-agent/sonnet --format json "Reply with the single word: pong" | jq -c ...'
{"type":"text","text":"pong","cost":null,"error":null}
{"type":"step_finish","text":null,"cost":0.0864715,"error":null}
❯ sbx exec cc-oc bash -lc 'id=$(opencode session list --format json | jq -r ".[0].id"); opencode session export $id | jq -c "[.. | objects | select(.native? | type == \"object\" and has(\"rateLimit\")) | {cost, rateLimit: .native.rateLimit}]"'
[{"cost":0.0864715,"rateLimit":{"status":"allowed","resetsAt":1796500200,"rateLimitType":"five_hour",
  "overageStatus":"rejected","overageDisabledReason":"out_of_credits","isUsingOverage":false,
  "unifiedWindows":{"five_hour":{"utilization":0.04,"resetsAt":1796500200,"status":"allowed"},
                    "seven_day":{"utilization":0.16,"resetsAt":1796911200,"status":"allowed"}}}}]
```

`cost` is the price the turn would have at API rates, even on the subscription. The `rateLimit` shows the turn ran on the subscription. `oauth/usage` stayed at `utilization_precise` 3.7 across the turn, too small a change to show.

`native.rateLimit` holds both windows under `unifiedWindows`, not just the latest one. There, `utilization` is a fraction (0 to 1), where `oauth/usage` gives a percent, and `resetsAt` is in Unix seconds.

### `claude-agent` through the wrapper

From #107: sbx 0.55.0 on Windows, `opencode` kit `sha256:93dcef58…`, `claude` 2.1.337, the wrapper at 8b22ff9 with the Claude subscription on, the global `anthropic` and `openai` secrets `(oauth configured)` and no Anthropic API key stored. Turns used `claude-agent/haiku`.

**Before a login**, a turn fails with `Claude Code is not logged in. Run \`claude auth login\` in a terminal.` `sbx exec -it <box> claude auth login` finds `claude` (through the `/usr/local/bin` link) and ends with `Login successful`, and so does `sbx exec <box> claude --version`, with no shell.

**A fresh login is picked up without `opencode service restart`.** The next turn replied `pong`, with `native.rateLimit` set, so on the subscription.

**A refresh rotates both tokens.** With `expiresAt` set a minute in the past, one turn refreshed first: new access and refresh tokens, `expiresAt` 8 hours on. `refreshTokenExpiresAt` didn't move forward: it went from `2027-01-04 09:49:41Z` to `09:49:40Z`, one second earlier. It is fixed at login (about 30 days), so it can't tell a refreshed login from the one it replaced. So the wrappers keep whichever saved login has the later `expiresAt`; the older file's refresh token has been rotated away. "Expired" still means `refreshTokenExpiresAt` has passed.

**A second sandbox restores the saved login and the cached `claude`.** `authMethod` was `claude.ai` and a turn ran on the subscription with no new login. The cached binary is a plain file at `~/.local/bin/claude`, so `claude update` won't replace it:

```
$ claude update        # in the sandbox
Current version: 2.1.337
Checking for updates to latest version…

Warning: /home/agent/.local/bin/claude was not created by the native installer (it is not a symlink into the versions/ directory), so auto-update leaves it untouched.
Fix: If you put a launcher wrapper there on purpose, this is expected — new versions still install under $XDG_DATA_HOME/claude/versions, your launcher decides what runs, ...
Claude Code is up to date (2.1.337)
```

It exits 0. So setup now puts the cached binary in `~/.local/share/claude/versions/<version>` with `~/.local/bin/claude` linked to it, as the native installer does, and close saves the version the link points to. Whether `claude update` then moves the link to a newer version isn't captured: none was out.

**ChatGPT `wham/usage` needs no account id.** OpenCode's `openai` credential is `oauth`, with the 23-character stand-in `oai-oat01-proxy-managed` as access token and no account id in its metadata. The request with that stand-in answers HTTP 200 with and without `ChatGPT-Account-Id`, so the proxy swaps it for the real token. The body's windows: `primary` (`limit_window_seconds` 18000) and `secondary` (604800), each with `used_percent` and `reset_at` in Unix seconds. The plan-usage footer was reported working, with no detail recorded.

Not captured: whether a turn still uses the subscription with a sandbox-scoped Anthropic API key stored, and a revoked login (#87).

### sbx's stored Claude sign-in in an `opencode` sandbox

**It doesn't reach `claude` there, even when `claude` gets the `claude` kit's own setup.** Captured with sbx 0.55 on Windows (`claude` kit `sha256:19241760…`, `opencode` kit `sha256:93dcef58…`, `claude` 2.1.337), with the global `anthropic` secret `(oauth configured)` from `/login` in a `claude` sandbox and no Anthropic API key stored. A fresh `claude` sandbox starts with `authMethod: claude.ai`. Its setup was copied into an `opencode` sandbox with `claude` installed: its 3 `ANTHROPIC_*`/`CLAUDE_*` variables (through a wrapper that also unsets the kit's `ANTHROPIC_API_KEY` and `ANTHROPIC_AUTH_TOKEN`), `~/.claude/.credentials.json` (286 bytes), `~/.claude/settings.json` and `~/.claude.json`.

With the variables only, `claude` isn't signed in:

```
❯ sbx exec cc-oc2 bash -lc 'claude-kit auth status; claude-kit -p "Reply with the single word: pong"'
  "loggedIn": false,
  "authMethod": "none",
Not logged in · Please run /login
```

With the files as well, `claude` reports the sign-in, but a request fails:

```
❯ sbx exec cc-oc2 bash -lc 'claude-kit auth status; claude-kit -p "Reply with the single word: pong"'
  "loggedIn": true,
  "authMethod": "claude.ai",
  "subscriptionType": null,
  "storedClaudeAiLogin": true,
Failed to authenticate: OAuth session expired and could not be refreshed
```

Through `claude-agent` (connected with `OPENCODE_CLAUDE_PATH` set to that wrapper), a turn fails the same way:

```
{"type":"error","text":null,"cost":null,"error":{"type":"provider.unknown","message":"Claude Code is not logged in. Run `claude auth login` in a terminal."}}
```

What the `claude` kit's credentials file and variables hold wasn't captured (that step of the check failed). The small file and the failed refresh suggest it holds a stand-in that sbx's proxy swaps for the real token only in a `claude` sandbox. So in an `opencode` sandbox, `claude` needs its own `claude auth login` (see [Claude in an `opencode` sandbox](#claude-in-an-opencode-sandbox)).

## OpenCode in its kit (#103)

From host check #103: sbx 0.55.0 on Windows, OpenCode 2.4.5 (already the newest 2.x, so setup updated nothing), the wrapper at d875927, with the secrets below. A probe sandbox ran `sandbox/setup.sh` as the wrapper does, then one `opencode run` turn per check.

```
❯ sbx secret ls
SCOPE                                   TYPE      NAME        SECRET
(global)                                service   github      (stored)
claude-mikewashere-blog-c0a307ea-fry4   service   github      (stored)
(global)                                service   anthropic   (oauth configured)
(global)                                service   openai      (oauth configured)
```

The wrappers pass OpenCode's setup the global rows and the rows scoped to its sandbox, as `SBX_SECRETS=github,anthropic:oauth,openai:oauth`. That a `google`, `groq`, `openrouter` or `xai` secret is named after OpenCode's provider id isn't captured: none was stored.

### Providers: only a stored secret works

The kit sets a stand-in key for six providers, and OpenCode keeps OAuth of its own for two:

```
❯ opencode auth list
Anthropic       ANTHROPIC_API_KEY           environment
GitHub Copilot  OAuth                       stored
Google          GOOGLE_GENERATIVE_AI_API_KEYenvironment
Groq            GROQ_API_KEY                environment
OpenAI          OAuth                       stored
OpenAI          OPENAI_API_KEY              environment
OpenRouter      OPENROUTER_API_KEY          environment
xAI             XAI_API_KEY                 environment
```

With the subscription on, `Claude Agent  Claude Agent  stored` is listed too. `opencode models` listed 17 anthropic, 18 google, 7 groq, 20 openai, 12 opencode, 335 openrouter and 7 xai models (plus 1 ollama). One `opencode run -m <model> --format json "Reply with the single word: pong"` each:

| Provider | Model | Result |
|---|---|---|
| anthropic | `claude-fable-5-2-fast` | `provider.auth` 401 `invalid x-api-key` |
| google | `gemini-2.5-flash-lite` | 400 `API key not valid. Please pass a valid API key.` |
| groq | `allam-2-7b` | 401 `Invalid API Key` |
| openrouter | `aion-labs/aion-3.0-mini` | 401 `Missing Authentication header` |
| xai | `grok-4.20-0309-non-reasoning` | 400 `Incorrect API key provided.` |
| openai | `gpt-5.6-luna-fast` | `pong` in 2 s (the `openai` OAuth secret) |
| opencode | `deepseek-v4.1-flash-free` | `pong` in 1 s (free, no sign-in) |

So the proxy swaps in a real key only for a provider with a secret, and the `anthropic` `(oauth configured)` secret is no key outside a `claude` sandbox (see [sbx's stored Claude sign-in](#sbxs-stored-claude-sign-in-in-an-opencode-sandbox)). The kit's `opencode.json` sets no `model`. A plugin's `generate.text` with no model failed with `Missing Authentication header`, so OpenCode's own default was on one of the broken providers. Setup therefore writes `disabled_providers` for each stand-in provider without a usable secret, and sets a default model (README: "OpenCode's model and providers"). OpenCode's docs mark `disabled_providers` deprecated in favour of `policies` (`provider.use`); that it still hides a provider in 2.4.5 isn't captured. Neither are OpenCode's docs clear on where the TUI keeps the last model picked, so the wrappers carry none to the next sandbox.

The TUI takes no `-m`: `opencode -m <model>` fails with `Unrecognized flag: -m`. Only `opencode run` has it. Switching with `/models` in the TUI works.

### Sessions

`opencode session list --format json` gives `id`, `title` (missing until one is made), `updated` and `created` in milliseconds, `projectId` and `directory`, and lists only the sessions of the folder it runs in (`[]` in `/tmp`). `session export <id>` prints `{info, messages}`, with `info.time.updated` equal to the list's `updated`. `session import <file> --directory <dir>` puts the session in `<dir>` only, prints `Imported session: <id>`, and for a session already there prints `Session already exists` and exits 0, but sets its `updated` to the time of the import. A turn that used the task tool left no child session id in the parent's export.

Through the wrapper, `opencode run` saved one session file on exit, and the user saw save on exit and `opencode -c` resume work in the TUI by hand. A kept sandbox whose save failed (the TUI run in this check) is still being diagnosed.

### Plugins

A local `.ts` plugin in `~/.config/opencode/plugins/` loads under the kit, once per OpenCode instance: 9 loads in one check, each from `cwd` `/home/agent`. `ctx.location` is per instance: `{directory, workspaceID, project: {id, directory, canonical}}`, the project folder for most, but `/tmp` and `/tmp/oc-other` for instances that had served sessions there. So the rm guard reads the project from a file setup writes, `~/.config/opencode/agent-sandbox-project`, before `ctx.location.directory`.

- **rm guard:** `rm -rf victim-guard` (a repo at the project's top) was blocked. The thrown message is the tool's `error`, the model quoted its `! rm -rf <path>` advice, and the user saw the block and ran the advice with `!` in the TUI. Without `python3` a recursive rm was refused with the `python3 is missing` message. The check's "outside the project" turn ran `rm -rf /tmp/oc-free .`, the prompt's closing ` .` included; it was blocked for deleting `.`, the project folder, which is right.
- **Approval judge:** the `evaluate` hook fires under the kit. On `openai/gpt-5.6-luna-fast` it allowed an edit, asked for `git push` and a global git config change, and denied a force-push to `main` and deleting a remote branch, each in 5 to 8 s. The user saw its approval prompt in the TUI.
- **Plan usage:** events arrive as `{type, data}` (`session.created`, `session.step.started`, `session.step.ended`). An openai turn has no `data.native.rateLimit`. `integration.connection` for openai is `{type: "credential", method: "oauth"}` and resolves to `{type: "oauth", refresh, access, expires}` with no account id, and `wham/usage` with that stand-in answers HTTP 200. The user saw the footer in the TUI.

### Ollama

The provider setup writes is listed (`ollama/<model>` in `opencode models`). A model the server runs at 4096 tokens fails: OpenCode's compaction ran a `subagent` call to summarize and failed with `compaction.failed: Compaction summary did not match the required template`, and the turn never answered. Setup now warns about any model under 16384. A Windows `netsh interface portproxy` forward listening on IPv4 `127.0.0.1:11435` only is reached as `host.docker.internal:11435` (HTTP 200): the proxy falls back from `[::1]`.

## A host service through `host.docker.internal` (Ollama)

Captured with sbx 0.55 on Windows, Ollama 0.40.19 on the host at `localhost:11434` ([#91](https://github.com/mookeyj79/Agent-Sandbox/issues/91)). From every kit, with no policy change, `curl http://host.docker.internal:11434/api/tags` answers HTTP 200 in under 0.1 s with Ollama's `{"models":[{"name":"qwen3:8b",...}]}`.

**With the server stopped, the sbx proxy answers itself**, with HTTP 502, and curl exits 0:

```
sbx proxy: upstream request to localhost:11434 failed: dial tcp [::1]:11434: connectex: No connection could be made because the target machine actively refused it.
```

So `sandbox/setup.sh` treats anything but HTTP 200 as a dead server, and quotes the body in its warning.

## Not captured yet

The wrappers also call these. Their behaviour is known only from the wrappers working in practice, not from captured `--help` or error output:

- `sbx create` with mounts on `sbx` older than 0.51.0: the mounts fail, and the wrappers retry without them.
- `sbx cp <src> <dest>`: one side is `<sandbox>:<path>`. Files copied in arrive owned by root.
- `sbx exec [-it] <sandbox> <command...>`: used instead of `sbx run`, which always adds `--dangerously-skip-permissions`. On a stopped sandbox, see [above](#sbx-exec-on-a-stopped-sandbox).
- `sbx stop <sandbox>`.
- `sbx policy allow`, `deny` and the rest: see [`NETWORK-POLICY.md`](../NETWORK-POLICY.md).
- `sbx login` (interactive), as the install runs it when `sbx diagnose` doesn't say authenticated.

For the install, still to capture on a real machine:

- the `Authentication` and `Global network policy` lines of `sbx diagnose` when signed out, and on a fresh install with no policy;
- what `sbx policy init balanced` does when a policy already exists;
- how `sbx secret ls` shows a secret stored with `--command`;
- whether, on Windows, sbx finds `gh` on the `PATH` when it runs `gh auth token` from its temporary folder, right after a winget install of the GitHub CLI.
