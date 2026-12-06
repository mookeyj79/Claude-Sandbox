# Setup

The [install](../README.md#install) does all of this for you on Windows, Ubuntu and Debian. This page has the same steps by hand, for other systems, and explains what each one does.

## By hand

The same steps the install runs, for systems it doesn't cover.

**Windows (PowerShell):**

```powershell
# 1. Tools. Then close ALL terminal windows and open a new one, so they're on your PATH.
winget install -h Docker.sbx
winget install -h Git.Git
winget install -h GitHub.cli

# 2. Sign in (each opens a browser)
gh auth login                                # GitHub, on your machine
sbx login                                    # Docker

# 3. Sandbox settings, shared by every sandbox
sbx policy init balanced                     # network policy
sbx secret set github --command 'gh auth token'  # lets sandboxes git push and use gh

# 4. Get the scripts and load the wrapper in every new terminal
git clone https://github.com/mookeyj79/Agent-Sandbox.git Agent-Sandbox
if (!(Test-Path $PROFILE)) { New-Item -ItemType File -Path $PROFILE -Force | Out-Null }
Add-Content $PROFILE "`n. $PWD\Agent-Sandbox\agent-sandbox.ps1"
```

**Linux:** step 1 depends on your package manager. The rest is the same everywhere.

*1a. `apt`: Ubuntu 24.04+ or Debian 13*

```bash
# Git, and the GitHub CLI from GitHub's own repository. The gh in Ubuntu's and Debian's
# repositories (2.45/2.46) no longer works with GitHub's API.
sudo apt update && sudo apt install -y git curl
sudo mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
  | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
  | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
sudo apt update && sudo apt install -y gh

# sbx on Ubuntu: from Docker's apt repository, so `apt upgrade` keeps it current
curl -fsSL https://get.docker.com | sudo REPO_ONLY=1 sh
sudo apt install -y docker-sbx

# sbx on Debian: Docker's repository has no sbx for Debian, so install the release package instead
deb=DockerSandboxes-linux-$(dpkg --print-architecture)-ubuntu2404.deb
curl -fLo "/tmp/$deb" "https://github.com/docker/sbx-releases/releases/latest/download/$deb"
sudo apt install -y "/tmp/$deb"
```

*1b. `dnf`: Fedora, or RHEL 9+ and its rebuilds (Rocky, Alma)*

```bash
# Git and the GitHub CLI. On Fedora, gh is in the distro's repositories:
sudo dnf install -y git gh
# On RHEL, Rocky or Alma, it isn't, so add GitHub's repository instead:
sudo dnf install -y git 'dnf-command(config-manager)'
sudo dnf config-manager --add-repo https://cli.github.com/packages/rpm/gh-cli.repo
sudo dnf install -y gh

# sbx: Docker publishes an .rpm but no dnf repository
sudo dnf install -y "https://github.com/docker/sbx-releases/releases/latest/download/DockerSandboxes-linux-$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')-rockylinux8.rpm"
```

*2–5. Every distro*

```bash
# 2. Let your user start VMs: sbx runs each sandbox as a KVM microVM
sudo usermod -aG kvm "$USER"                 # then log out and back in (or reboot)
sbx version                                  # 0.51.0 or newer

# 3. Sign in (each opens a browser)
gh auth login                                # GitHub, on your machine
sbx login                                    # Docker

# 4. Sandbox settings, shared by every sandbox
sbx policy init balanced                     # network policy
sbx secret set github --command 'gh auth token'  # lets sandboxes git push and use gh

# 5. Get the scripts and load the wrapper in every new terminal
git clone https://github.com/mookeyj79/Agent-Sandbox.git Agent-Sandbox
echo "source $PWD/Agent-Sandbox/agent-sandbox.sh" >> ~/.bashrc   # or ~/.zshrc
```

On a distro built on Ubuntu or Debian (Linux Mint, Pop!_OS, ...), follow the steps for the release it's built on. Other distros (Arch, openSUSE, Debian 12, ...): see [Install `sbx`](#2-install-sbx) for the tarball.

**macOS (Sonoma 14+, Apple silicon):** `brew trust docker/tap && brew install docker/tap/sbx git gh`, then steps 3–5 above.

This loads the wrapper with Claude as the only chosen agent. To choose others, such as OpenCode, set `AGENT_SANDBOX_AGENTS` before the line that loads it: see [Load the wrapper](#7-load-the-wrapper).

The sections below explain each step.

## 1. Requirements

**Windows 11** (Home is fine), 64-bit Intel/AMD, with **Windows Hypervisor Platform** enabled:

```powershell
(Get-CimInstance Win32_OptionalFeature -Filter "Name='HypervisorPlatform'").InstallState   # 1 = enabled
```

If it isn't, run this from an **elevated** PowerShell and reboot:

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All
```

**Linux**, 64-bit Intel/AMD or Arm, with **KVM**. Docker supports Ubuntu 24.04+ and publishes packages for Ubuntu and Rocky Linux 8. The steps below also cover Debian 13, Fedora and RHEL 9+ (and Rocky, Alma), which use those same packages. If Linux itself runs in a VM, that VM needs nested virtualization. Check KVM:

```bash
ls -l /dev/kvm          # must exist
lsmod | grep kvm        # kvm_intel, kvm_amd or kvm (Arm)
```

If `/dev/kvm` is missing, turn on virtualization (Intel VT-x / AMD-V, sometimes called SVM) in the BIOS/UEFI. Then add yourself to the `kvm` group, and log out and back in so it applies:

```bash
sudo usermod -aG kvm "$USER"
id -nG | grep -w kvm    # after logging back in: prints your groups, including kvm
```

**macOS:** Sonoma 14 or newer, on Apple silicon.

You don't need Docker Desktop or Docker Engine. You do need [Git](https://git-scm.com/), to clone the scripts, and the [GitHub CLI](https://cli.github.com/), signed in with `gh auth login`, for [GitHub access](#5-github-access). The [install](../README.md#install) puts both on for you; [By hand](#by-hand) has the commands for each OS. On Ubuntu and Debian, install `gh` from GitHub's repository as shown there: the `gh` in the distro's own repositories (2.45/2.46) no longer works with GitHub's API.

## 2. Install `sbx`

You need **0.51.0 or newer** for agents to read [earlier sessions](../README.md#earlier-sessions). Check with `sbx version` after installing.

**Windows:**

```powershell
winget install -h Docker.sbx
```

The install is per-user and needs no admin rights. **Close every terminal window** and open a new one so `sbx` is on your PATH.

**Ubuntu 24.04+ (`apt`):** from Docker's apt repository. The script only adds the repository; it doesn't install Docker Engine.

```bash
curl -fsSL https://get.docker.com | sudo REPO_ONLY=1 sh
sudo apt install -y docker-sbx
```

**Debian 13 (`apt`):** Docker's Debian repository doesn't carry `sbx`, but its Ubuntu 24.04 package installs on Debian 13. It needs glibc 2.39, so it doesn't work on Debian 12: use the tarball below there.

```bash
deb=DockerSandboxes-linux-$(dpkg --print-architecture)-ubuntu2404.deb
curl -fLo "/tmp/$deb" "https://github.com/docker/sbx-releases/releases/latest/download/$deb"
sudo apt install -y "/tmp/$deb"
```

**Fedora, RHEL 9+, Rocky, Alma (`dnf`):** Docker publishes an `.rpm` (built on Rocky Linux 8) but no dnf repository, so `dnf upgrade` won't update it. See [Updating](../README.md#updating).

```bash
sudo dnf install -y "https://github.com/docker/sbx-releases/releases/latest/download/DockerSandboxes-linux-$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')-rockylinux8.rpm"
```

**Any other Linux (tarball):** installs into `~/.docker/sbx` without root. Docker doesn't test these distros. The package needs `dbus-daemon`, so install it with your package manager if it isn't already there.

```bash
arch=$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
mkdir -p /tmp/sbx && curl -fL "https://github.com/docker/sbx-releases/releases/latest/download/DockerSandboxes-linux-$arch.tar.gz" | tar xz -C /tmp/sbx
/tmp/sbx/docker-sbx/install.sh
echo 'export PATH="$HOME/.docker/sbx/bin:$PATH"' >> ~/.bashrc   # or ~/.zshrc; then open a new terminal
```

**macOS:**

```bash
brew trust docker/tap
brew install docker/tap/sbx
```

## 3. Sign in to Docker

```
sbx login
```

## 4. Network policy

```
sbx policy init balanced
```

| Preset | Meaning |
|---|---|
| `balanced` (recommended) | Blocks everything except a standard list of AI APIs, package managers, code hosts and registries |
| `allow-all` | No restrictions |
| `deny-all` | Nothing until you allow it |

Allow a host with `sbx policy allow network example.com`. See blocked requests waiting for approval with `sbx policy approval ls`. Undo the preset with `sbx policy reset`.

Doing a lot of web research, or need an agent to reach a service on your machine? [NETWORK-POLICY.md](../NETWORK-POLICY.md) shows how to allow public websites and your machine's localhost while blocking the rest of your local network.

## 5. GitHub access

```
sbx secret set github --command 'gh auth token'
```

This tells `sbx` to get your GitHub token by running `gh auth token` on your machine, and its proxy then adds the token to Git and `gh` traffic from every sandbox. Without it, `git push` fails with `could not read Username for 'https://github.com'` or a rejected-token error. You need the [GitHub CLI](https://cli.github.com/) installed and signed in on the host (`gh auth login`).

**Run it once, not every time.** The secret is global, and every run of an agent creates a new sandbox, so each one picks it up. `gh auth status` inside the sandbox will still say "not logged in". That's expected, because the token is added at the network level.

**A new token needs nothing.** `sbx` runs `gh auth token` again when its cached copy is more than 55 minutes old, so a new `gh auth login` or a rotated token is picked up on its own. If you stored the token itself earlier (`sbx secret set github -t ...`), switch with `sbx secret set github --command 'gh auth token' -f`.

## 6. Get the scripts

Clone this repo anywhere you like. The next step points at that folder.

```
git clone https://github.com/mookeyj79/Agent-Sandbox.git Agent-Sandbox
```

## 7. Load the wrapper

Choose your agents with `AGENT_SANDBOX_AGENTS`: the ids of the agents whose commands you want, separated by commas (`claude`, `opencode`, `codex`, `copilot`, `devin`, `droid`). Unset means `claude`. See [Agents](../README.md#agents).

**PowerShell:** add these lines to your profile (`notepad $PROFILE`), using the folder you cloned into:

```powershell
$env:AGENT_SANDBOX_AGENTS = 'claude,opencode'
. C:\path\to\Agent-Sandbox\agent-sandbox.ps1
```

The leading `. ` (dot, space) is required. Without it the agent commands disappear as soon as the script ends. If your profile is split into include files (such as `conf.d\*.ps1`), the lines can go in one of those.

**bash / zsh / Git Bash:** add these to `~/.bashrc` or `~/.zshrc`:

```bash
export AGENT_SANDBOX_AGENTS=claude,opencode
source /path/to/Agent-Sandbox/agent-sandbox.sh
```

## 8. First run

```
cd D:\Dev\my-project
claude
```

- The first run downloads the sandbox image, about 430 MB. After that, a run starts in about 30 seconds, including the Claude Code update.
- Each agent signs in once, and `sbx` keeps the sign-in for later sandboxes. See [Signing in](../README.md#signing-in) for each agent.
- **Claude:** run `/login` inside Claude. `sbx` stores the login globally (`sbx secret ls` shows `anthropic (oauth configured)`), and later sandboxes start logged in. To use an API key instead: `sbx secret set anthropic`. The key stays in Windows Credential Manager or the OS keychain and is added by a proxy, so the sandbox never sees it.
- **OpenCode:** before the first `opencode` run, `sbx secret set openai --oauth` signs in with ChatGPT, or `sbx secret set openai` stores an OpenAI API key.

## Uninstall

1. Remove the wrapper line from your PowerShell profile or `~/.bashrc` / `~/.zshrc`. If the install added it, remove the block between `# >>> agent-sandbox >>>` and `# <<< agent-sandbox <<<` there (`claude-sandbox` in an install from before the rename), or in Nowhere's local override (`~/.config/nowhere/local.ps1` or `local.zsh`).
2. `sbx reset` deletes all sandboxes, secrets and the network policy. Then uninstall `sbx`:
   - Windows: `winget uninstall Docker.sbx`
   - `apt`: `sudo apt remove docker-sbx`
   - `dnf`: `sudo dnf remove docker-sbx`
   - Tarball: `rm -rf ~/.docker/sbx`, and remove the `PATH` line from `~/.bashrc`
   - macOS: `brew uninstall sbx`
3. Optionally delete the saved history (`%LOCALAPPDATA%\agent-sandbox\` on Windows, `~/.local/share/agent-sandbox/` on Linux/macOS), `~/.agent-sandbox-skills-updated`, `~/.agent-sandbox-skills-added`, `~/.agent-sandbox-images-pruned` and the folder you cloned.
