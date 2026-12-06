# Troubleshooting

| Problem | Fix |
|---|---|
| `sbx: command not found` after installing | Close **all** terminal windows and open a new one. With the Linux tarball, check that `~/.docker/sbx/bin` is on your `PATH`. |
| Linux: sandbox won't start, with an error about `/dev/kvm` or permission denied | Check [KVM](setup.md#1-requirements): `/dev/kvm` must exist, and `id -nG` must list `kvm`. After `usermod -aG kvm`, log out and back in. |
| Ubuntu/Debian: `gh` fails with API errors | It's the distro's `gh` 2.45/2.46. Install it from GitHub's repository, as in [By hand](setup.md#by-hand); the install does this for you. |
| A fix you pulled doesn't seem to apply | The wrapper's messages show its commit, as in `agent-sandbox (3fd4520): starting ...`. Compare it with `git -C <cloned folder> log -1 --format=%h`. If they differ, open a new terminal so the wrapper reloads. If they match and the commit is old, run `git pull` in that folder. |
| `claude` or `opencode` starts the agent on your machine | The wrapper isn't loaded, or that agent isn't chosen: `Get-Command <id>` shows `Application`, or `type <id>` shows a file path. Check the profile line, including the leading `. ` (PowerShell), or the `source` line in `~/.bashrc` / `~/.zshrc`, and that `AGENT_SANDBOX_AGENTS` lists the agent (unset means `claude` only). Then open a new terminal. `agent-sandbox --agent <id>` runs any agent in a sandbox, chosen or not. |
| `claude-local` or `opencode-local` isn't recognized | The wrapper only defines `<id>-local` for a chosen agent that is installed on the host and on your `PATH` when the terminal opens. Check with `Get-Command <id> -All` (PowerShell) or `type -a <id>` (bash): there should be an `Application` row or a file path besides the function. If not, install the agent on the host (Claude Code on Windows: `winget install Anthropic.ClaudeCode`), then open a new terminal. |
| `error: not signed in to Docker` | `sbx login` |
| OpenCode starts signed out | On the host, run `sbx secret set openai --oauth` (ChatGPT) or `sbx secret set openai` (API key), then start `opencode` again. See [Signing in](../README.md#signing-in). |
| `git push` fails: `could not read Username`, or the GitHub token is rejected | On the host, check `gh auth status` (run `gh auth login` if it's signed out), then `sbx secret set github --command 'gh auth token' -f`. Exit the agent and start it again. |
| Requests to a site fail or hang | `sbx policy approval ls`, or `sbx policy allow network <host>` |
| "not a tty" errors in Git Bash | Use Git Bash inside Windows Terminal, not the old mintty window. |
| `couldn't mount earlier sessions` on startup | `sbx` rejected the read-only mounts, so the agent started without them and the rest works as normal. The message includes the reason. These mounts need `sbx` 0.51.0 or newer, so check `sbx version` first and [upgrade](../README.md#updating) if it's older. |
| `couldn't save history from <name>` | The sandbox was kept so its sessions aren't lost, and each run of an agent retries the save. If it keeps failing and you don't need those sessions, run `sbx rm --force <name>`. |
| `couldn't remove skill <name>` or `couldn't remove image <id>` | The agent still starts. Run the command printed in the message; `sbx skills ls` and `sbx df --verbose` show what's installed. |
| `sbx` uses a lot of disk space | Look in `%LOCALAPPDATA%\DockerSandboxes\sandboxes\state\sandboxd` (Windows). The wrapper deletes unused images once a day, keeping each agent's newest one. `sbx df --verbose` lists images, and `sbx template rm <image id>` deletes one that has 0 containers. Each sandbox's disk files show as 30 GB but are sparse: check "Size on disk" or WizTree's Allocated column. |
| `couldn't install skill <name>, will retry next run` | The agent still starts without that skill, and the next run tries again. To install it now, run the `sbx skills add ...` command printed in the message. If it keeps failing, check `sbx login` and that GitHub is reachable. |
| `--resume` (or `opencode -c`) shows no sessions | Check that the history store has a folder for this project (`claude/<folder>-<hash>/`, or `opencode/<folder>-<hash>/`) and that the `sandbox/` folder is next to the wrapper. |
| `setting up <name> failed` or `couldn't copy setup files` | The agent wasn't started, because the sandbox wasn't fully prepared. The lines above the message say what failed. Run it again; if it keeps failing, check that `sandbox/` is next to the wrapper (`git pull` brings it back). |
| Anything else | `sbx diagnose`. As a last resort, `sbx reset` deletes all sandboxes **and your stored login**. Saved history isn't affected. |

## Managing sandboxes

Normally there's nothing to manage. If something gets stuck:

```
sbx ls                       # list sandboxes (normally only the ones open right now)
sbx exec -it <name> bash     # shell into a running sandbox
sbx stop <name>              # stop it; the next run of any agent saves its history and removes it
sbx rm --force <name>        # delete immediately (history is NOT saved)
```

The cleanup step leaves **running** sandboxes alone, since they may belong to another open window. A sandbox can stay running after its window closes if an agent's background session is still alive in it. Stop it with `sbx stop <name>`.
