#!/usr/bin/env bash
# =============================================================================
#  install.sh: the install for Debian 13+ and Ubuntu 24.04+, and distros built on
#  them such as Linux Mint 22+ (see GLOSSARY.md).
#
#    curl -fsSL https://raw.githubusercontent.com/mookeyj79/Agent-Sandbox/main/install.sh | bash
#
#  or from a clone: bash install.sh
#
#  First it asks which agents to choose (--agents a,b chooses them instead, and
#  skips the question), so the rest needs no input. Then:
#
#    1. KVM: /dev/kvm must exist; adds you to the kvm group when you aren't in it
#    2. tools with apt: git, curl, gh (from GitHub's repository; the distro's is
#       too old), sbx (Docker's repository on Ubuntu, the release .deb on Debian)
#    3. the clone: the one this script runs from, else AGENT_SANDBOX_DIR
#       (default ~/Agent-Sandbox, or an existing ~/Claude-Sandbox), cloned when
#       absent, fast-forwarded when not
#    4. sign-ins: gh auth login and sbx login, each only when not signed in
#    5. sandbox settings: sbx policy init balanced when there is no global
#       policy yet, and the github secret as the command 'gh auth token'
#    6. the wrapper in new shells: a marked block, with the chosen agents as
#       AGENT_SANDBOX_AGENTS, in Nowhere's local override
#       (~/.config/nowhere/local.zsh, with a 'goto as' bookmark) when Nowhere is
#       bootstrapped, else in ~/.zshrc or ~/.bashrc, for your login shell
#       (docs/adr/0003-install-is-nowhere-aware-not-nowhere-dependent.md)
#
#  Safe to re-run: a step that is already done is skipped, and the block is
#  rewritten in place (a block from before the rename to Agent-Sandbox too), with
#  the agents it holds asked about again. Steps 4 and 5 never stop the install: what they couldn't
#  do is listed at the end, with the commands to run.
#
#  AGENT_SANDBOX_REPO points it at another remote. The tests move the system
#  paths it reads with AGENT_SANDBOX_OS_RELEASE (/etc/os-release),
#  AGENT_SANDBOX_KVM (/dev/kvm), AGENT_SANDBOX_APT_DIR (/etc/apt) and
#  AGENT_SANDBOX_TTY (/dev/tty).
# =============================================================================
set -euo pipefail

TAG="agent-sandbox install"
# Settings renamed from Claude-Sandbox: the old CLAUDE_SANDBOX_* name is read when the new one
# isn't set, with a warning. Removed with the claude-sandbox.sh shim.
for _name in DIR REPO OS_RELEASE KVM APT_DIR TTY; do
    _old=CLAUDE_SANDBOX_$_name _new=AGENT_SANDBOX_$_name
    if [ -z "${!_new:-}" ] && [ -n "${!_old:-}" ]; then
        printf -v "$_new" '%s' "${!_old}"
        echo "$TAG: WARNING: $_old is now $_new. The old name still works for now; to keep it working, rename it where you set it." >&2
    fi
done
unset _name _old _new
REPO=${AGENT_SANDBOX_REPO:-https://github.com/mookeyj79/Agent-Sandbox.git}
OS_RELEASE=${AGENT_SANDBOX_OS_RELEASE:-/etc/os-release}
KVM=${AGENT_SANDBOX_KVM:-/dev/kvm}
APT_DIR=${AGENT_SANDBOX_APT_DIR:-/etc/apt}
TTY=${AGENT_SANDBOX_TTY:-/dev/tty}
BEGIN_MARK="# >>> agent-sandbox >>>"
END_MARK="# <<< agent-sandbox <<<"
OLD_BEGIN_MARK="# >>> claude-sandbox >>>"   # the block from before the rename, replaced
OLD_END_MARK="# <<< claude-sandbox <<<"
OLD_URL=https://github.com/mookeyj79/Claude-Sandbox.git   # a clone's origin moves off it
NEW_URL=https://github.com/mookeyj79/Agent-Sandbox.git
SBX_MIN=0.51.0

# The agents, in table order, as "<id> <host binary>" (the first of the row's host binaries). The
# wrappers hold the full table; tests/agents.tsv keeps all three in step.
AGENT_TABLE=("claude claude" "opencode opencode" "codex codex" "copilot copilot" "cursor cursor-agent"
    "devin devin" "docker-agent docker-agent" "droid droid" "kiro kiro-cli")
# Agents whose row defines no plain <id> command: on the host that name is their IDE's launcher.
NO_PLAIN_COMMAND="cursor kiro"

step() { echo "==> $*"; }
warn() { echo "$TAG: $*" >&2; }
die() { warn "$*"; exit 1; }

agent_ids() { local r; for r in "${AGENT_TABLE[@]}"; do printf '%s\n' "${r%% *}"; done; }
agent_list() { local r out=""; for r in "${AGENT_TABLE[@]}"; do out="$out${out:+, }${r%% *}"; done; printf '%s' "$out"; }

# parse_agents ANSWER [ids]: the agents in ANSWER (ids, or with no second argument their numbers
# too, separated by commas or spaces) as PARSED, comma-separated in table order. Fails with the
# first unknown entry in BAD, or BAD empty when ANSWER names no agent.
parse_agents() {
    local item id out="" ids items
    local -A pick=()
    mapfile -t ids < <(agent_ids)
    IFS=', ' read -ra items <<<"$1"
    BAD=""
    for item in "${items[@]}"; do
        [ -n "$item" ] || continue
        if [ -z "${2:-}" ] && [[ "$item" =~ ^[0-9]+$ ]] && [ "$item" -ge 1 ] && [ "$item" -le ${#ids[@]} ]; then
            pick[${ids[item - 1]}]=1
        elif agent_ids | grep -qxF -- "$item"; then
            pick[$item]=1
        else
            BAD=$item
            return 1
        fi
    done
    for id in "${ids[@]}"; do [ -z "${pick[$id]:-}" ] || out="$out${out:+,}$id"; done
    [ -n "$out" ] || return 1
    PARSED=$out
}

usage="usage: install.sh [--agents id,id...] [--[no-]opencode-claude-subscription]   (the header of install.sh lists its steps)"
CHOSEN="" FROM_FLAG="" SUB="" SUB_FROM_FLAG=""
while [ $# -gt 0 ]; do
    case "$1" in
        -h | --help) echo "$usage"; exit 0 ;;
        --agents) [ $# -ge 2 ] || { echo "$usage" >&2; exit 2; }; CHOSEN=$2 FROM_FLAG=1; shift 2 ;;
        --agents=*) CHOSEN=${1#*=} FROM_FLAG=1; shift ;;
        --opencode-claude-subscription) SUB=1 SUB_FROM_FLAG=1; shift ;;
        --no-opencode-claude-subscription) SUB=0 SUB_FROM_FLAG=1; shift ;;
        *) echo "$usage" >&2; exit 2 ;;
    esac
done
# Checked before any step runs, so a typo leaves nothing half done
if [ -n "$FROM_FLAG" ]; then
    if parse_agents "$CHOSEN" ids; then
        CHOSEN=$PARSED
    elif [ -n "$BAD" ]; then
        die "unknown agent '$BAD' in --agents; the agents are: $(agent_list)"
    else
        die "--agents needs at least one agent; the agents are: $(agent_list)"
    fi
fi

LEFT=()   # commands the install couldn't run for you, printed at the end
left() { LEFT+=("$1"); }

as_root() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi; }

# version_ge A B: A is B or newer
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" = "$2" ]; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# --- Platform -------------------------------------------------------------------------
unsupported="the install supports Debian 13+ and Ubuntu 24.04+, and distros built on them; on other systems follow Setup by hand in docs/setup.md"
command -v apt-get >/dev/null 2>&1 || die "apt-get not found: $unsupported"
[ -r "$OS_RELEASE" ] || die "can't read $OS_RELEASE: $unsupported"
# os_release KEY: a value from os-release (the system's, read in a subshell)
# shellcheck disable=SC1090
os_release() { (. "$OS_RELEASE" && printf '%s' "${!1:-}"); }
DISTRO=$(os_release ID)
DISTRO_VERSION=$(os_release VERSION_ID)
case "$DISTRO" in
    debian) version_ge "${DISTRO_VERSION:-0}" 13 || die "Debian $DISTRO_VERSION: $unsupported" ;;
    ubuntu) version_ge "${DISTRO_VERSION:-0}" 24.04 || die "Ubuntu $DISTRO_VERSION: $unsupported" ;;
    *)
        # A derivative (Linux Mint, Pop!_OS, LMDE, ...): its own version means nothing to sbx, so
        # judge the Ubuntu or Debian release it is built on, by codename. Old codenames are listed,
        # so a release newer than this script still passes.
        case " $(os_release ID_LIKE) " in
            *" ubuntu "*) base=ubuntu codename=$(os_release UBUNTU_CODENAME)
                old="trusty xenial bionic cosmic disco eoan focal groovy hirsute impish jammy kinetic lunar mantic" ;;
            *" debian "*) base=debian codename=$(os_release DEBIAN_CODENAME)
                old="jessie stretch buster bullseye bookworm" ;;
            *) die "${DISTRO:-this distro}: $unsupported" ;;
        esac
        what="${DISTRO:-this distro} ${DISTRO_VERSION} ($base ${codename:-release unknown})"
        case " $old " in *" ${codename:-?} "*) die "$what: $unsupported" ;; esac
        [ -n "$codename" ] || die "$what: $unsupported"
        step "$what: installing as $base"
        DISTRO=$base ;;
esac
ARCH=$(dpkg --print-architecture)
case "$ARCH" in amd64 | arm64) ;; *) die "sbx has no build for $ARCH" ;; esac

# --- Agents ---------------------------------------------------------------------------
# Where the block goes (step 6) decides where the current set is read from.
NOWHERE_LOCAL=$HOME/.config/nowhere/local.zsh
nowhere_present() {
    [ -f "$NOWHERE_LOCAL" ] || return 1
    [ -n "${NOWHERE_ROLE:-}" ] && return 0
    [ -n "${NOWHERE_DIR:-}" ] && [ -f "$NOWHERE_DIR/bootstrap/bootstrap.sh" ] && return 0
    [ -f "$HOME/Nowhere/bootstrap/bootstrap.sh" ]
}
NOWHERE=""
FILES=()
if nowhere_present; then
    NOWHERE=1
    TARGET=$NOWHERE_LOCAL
    FILES=("$TARGET" "$HOME/.zshrc")   # ~/.zshrc is Nowhere's stub, which bootstrap rewrites
    step "Nowhere found: loading the wrapper from its local override"
else
    case "$(basename "${SHELL:-bash}")" in
        zsh) TARGET=$HOME/.zshrc ;;
        *) TARGET=$HOME/.bashrc ;;
    esac
    FILES=("$TARGET")
fi

# Under curl | bash, stdin is the script, so questions and sign-ins read the terminal itself.
have_tty() { { : <"$TTY"; } 2>/dev/null; }

# The set recorded in our block in $1, as written there; empty when there is none
recorded_agents() {
    [ -f "$1" ] || return 0
    awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
        $0 == b { s = 1; next }
        s && $0 == e { s = 0; next }
        s && sub(/^export AGENT_SANDBOX_AGENTS=/, "") { gsub(/["\047]/, ""); print; exit }' "$1"
}
RECORDED=$(recorded_agents "$TARGET")

# Ask at the terminal. Ticked: the recorded set, else claude and the agents found on the host.
choose_agents() {
    local ticked=$RECORDED r id host i=0 mark note answer
    if [ -z "$ticked" ]; then
        ticked=claude
        for r in "${AGENT_TABLE[@]}"; do
            ! command -v "${r#* }" >/dev/null 2>&1 || ticked="$ticked,${r%% *}"
        done
        parse_agents "$ticked" && ticked=$PARSED
    fi
    echo "Which agents do you want? Each one gets a command that runs it in a sandbox."
    for r in "${AGENT_TABLE[@]}"; do
        id=${r%% *} host=${r#* } i=$((i + 1)) mark=" " note=""
        case ",$ticked," in *",$id,"*) mark=x ;; esac
        ! command -v "$host" >/dev/null 2>&1 || note="  (installed here)"
        printf '  [%s] %d) %s%s\n' "$mark" "$i" "$id" "$note"
    done
    exec 3<"$TTY"
    while :; do
        printf 'Numbers or ids, separated by commas (Enter keeps %s): ' "$ticked"
        IFS= read -r answer <&3 || { answer=""; echo; }   # no more input: as Enter
        if [ -z "${answer//[[:space:]]/}" ]; then
            CHOSEN=$ticked
            break
        elif parse_agents "$answer"; then
            CHOSEN=$PARSED
            break
        elif [ -n "$BAD" ]; then
            echo "unknown agent '$BAD'; the agents are: $(agent_list)"
        else
            echo "choose at least one agent"
        fi
    done
    # fd 3 stays open: the Claude-subscription question below reads on from where this stopped.
}
if [ -n "$FROM_FLAG" ]; then
    step "agents: $CHOSEN (from --agents)"
elif have_tty; then
    choose_agents
    step "agents: $CHOSEN"
else
    CHOSEN=${RECORDED:-claude}
    step "agents: keeping $CHOSEN (no terminal to ask in; choose them with --agents id,id...)"
fi

# Say which chosen agents get no plain <id> command, and how to run them instead.
note_no_plain_command() {
    local id
    for id in $NO_PLAIN_COMMAND; do
        case ",$CHOSEN," in *",$id,"*) ;; *) continue ;; esac
        step "$id has no plain '$id' command, which stays your IDE's; run it with: agent-sandbox --agent $id (or $id-local on this machine)"
    done
}
note_no_plain_command

# Claude subscription in OpenCode: asked once when both claude and opencode are chosen (the
# flags answer it instead); the current value is the default. Without a terminal or a flag, or
# with only one of them chosen, the current value is kept.
recorded_subscription() {
    [ -f "$1" ] || return 0
    awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
        $0 == b { s = 1; next }
        s && $0 == e { s = 0; next }
        s && sub(/^export AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=/, "") { gsub(/["\047]/, ""); print; exit }' "$1"
}
ask_subscription() {
    local answer hint="y/N"
    [ "$SUB" = 1 ] && hint="Y/n"
    # The agent question's fd 3, if it was asked, so a typed-ahead answer isn't read twice.
    { : <&3; } 2>/dev/null || exec 3<"$TTY"
    while :; do
        printf 'Use your Claude subscription in OpenCode? [%s] ' "$hint"
        IFS= read -r answer <&3 || { answer=""; echo; }   # no more input: as Enter
        case "$answer" in
            "") break ;;
            [yY] | [yY][eE][sS]) SUB=1; break ;;
            [nN] | [nN][oO]) SUB=0; break ;;
            *) echo "answer y or n" ;;
        esac
    done
    exec 3<&-
}
if [ -z "$SUB_FROM_FLAG" ]; then
    SUB=0
    [ "$(recorded_subscription "$TARGET")" != 1 ] || SUB=1
    if [[ ",$CHOSEN," == *,claude,* && ",$CHOSEN," == *,opencode,* ]] && have_tty; then ask_subscription; fi
fi

# --- 1. KVM ---------------------------------------------------------------------------
step "checking KVM"
[ -e "$KVM" ] || die "$KVM is missing, and sbx runs each sandbox as a KVM microVM. Turn on virtualization (Intel VT-x / AMD-V) in the BIOS/UEFI, or nested virtualization if this machine is a VM, then re-run."
RELOGIN=""
ME=$(id -un)
in_kvm() { id -nG "$@" | tr ' ' '\n' | grep -qx kvm; }
if [ "$(id -u)" -ne 0 ]; then
    if ! in_kvm "$ME"; then
        step "adding $ME to the kvm group"
        as_root usermod -aG kvm "$ME" || die "couldn't add you to the kvm group; run: sudo usermod -aG kvm $ME, then re-run"
        RELOGIN=1
    elif ! in_kvm; then
        RELOGIN=1   # added earlier, but this login session predates it
    fi
fi

# --- 2. Tools -------------------------------------------------------------------------
APT_UPDATED=""
apt_install() {
    local pkg missing=()
    for pkg in "$@"; do dpkg -s "$pkg" >/dev/null 2>&1 || missing+=("$pkg"); done
    [ ${#missing[@]} -gt 0 ] || return 0
    if [ -z "$APT_UPDATED" ]; then
        step "apt-get update"
        as_root apt-get update || die "apt-get update failed; fix the error above and re-run"
        APT_UPDATED=1
    fi
    step "installing ${missing[*]}"
    as_root apt-get install -y "${missing[@]}" || die "apt-get couldn't install ${missing[*]}; fix the error above and re-run"
}
apt_install git curl ca-certificates

# gh: GitHub's own repository. The distro's gh (2.45/2.46) no longer works with GitHub's API,
# so a gh from dpkg without that repository is replaced; a gh installed some other way is kept.
GH_LIST=$APT_DIR/sources.list.d/github-cli.list
GH_KEY=$APT_DIR/keyrings/githubcli-archive-keyring.gpg
GH_URI=https://cli.github.com/packages
# gh_listed_elsewhere: another sources file (Nowhere's nowhere-gh.sources, a hand-made one) lists
# GitHub's repository; it's kept, since apt refuses two entries for one URI with different keys
GH_OTHER=""
gh_listed_elsewhere() {
    local f
    for f in "$APT_DIR"/sources.list "$APT_DIR"/sources.list.d/*; do
        { [ -f "$f" ] && [ "$f" != "$GH_LIST" ]; } || continue
        grep -qF -- "$GH_URI" "$f" && GH_OTHER=$f && return 0
    done
    return 1
}
if command -v gh >/dev/null 2>&1 && ! dpkg -s gh >/dev/null 2>&1; then
    step "gh: installed outside apt; keeping it"
elif gh_listed_elsewhere; then
    [ ! -f "$GH_LIST" ] || die "$GH_LIST and $GH_OTHER both list GitHub's gh repository, so apt refuses to run. Remove this install's copy: sudo rm -f $GH_LIST $GH_KEY, then re-run"
    step "gh: GitHub's apt repository is already listed in $GH_OTHER; keeping it"
    apt_install gh
elif [ -f "$GH_LIST" ]; then
    apt_install gh
else
    step "adding GitHub's apt repository for gh"
    as_root mkdir -p -m 755 "$APT_DIR/keyrings" "$APT_DIR/sources.list.d"
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | as_root tee "$GH_KEY" >/dev/null ||
        die "couldn't download GitHub's apt key; check the network and re-run"
    as_root chmod go+r "$GH_KEY"
    echo "deb [arch=$ARCH signed-by=$GH_KEY] https://cli.github.com/packages stable main" | as_root tee "$GH_LIST" >/dev/null
    APT_UPDATED=""
    if dpkg -s gh >/dev/null 2>&1; then
        step "replacing the distro's gh"
        as_root apt-get remove -y gh || die "apt-get couldn't remove the distro's gh; fix the error above and re-run"
    fi
    apt_install gh
fi

if ! command -v sbx >/dev/null 2>&1; then
    if [ "$DISTRO" = ubuntu ]; then
        # Docker's apt repository, so apt upgrade keeps sbx current
        step "adding Docker's apt repository"
        curl -fsSL -o "$TMP/get-docker.sh" https://get.docker.com || die "couldn't download https://get.docker.com; check the network and re-run"
        as_root env REPO_ONLY=1 sh "$TMP/get-docker.sh" || die "Docker's repository script failed; fix the error above and re-run"
        APT_UPDATED=""
        apt_install docker-sbx
    else
        # Docker's repository has no sbx for Debian: the release package instead
        deb=DockerSandboxes-linux-$ARCH-ubuntu2404.deb
        step "downloading $deb"
        curl -fsSL -o "$TMP/$deb" "https://github.com/docker/sbx-releases/releases/latest/download/$deb" ||
            die "couldn't download $deb; check the network and re-run"
        as_root apt-get install -y "$TMP/$deb" || die "apt-get couldn't install $deb; fix the error above and re-run"
    fi
    command -v sbx >/dev/null 2>&1 || die "sbx installed, but it isn't on PATH; open a new terminal and re-run"
fi
SBX_VERSION=$(sbx version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)
if [ -n "$SBX_VERSION" ] && ! version_ge "$SBX_VERSION" "$SBX_MIN"; then
    warn "sbx $SBX_VERSION is older than $SBX_MIN, which the wrappers need; update it (README: Updating)"
fi

# --- 3. The clone ---------------------------------------------------------------------
SELF=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    [ -f "$SELF/agent-sandbox.sh" ] || SELF=""
fi
if [ -n "$SELF" ]; then
    DIR=$SELF
    step "using the clone at $DIR"
else
    DIR=${AGENT_SANDBOX_DIR:-}
    if [ -z "$DIR" ]; then
        DIR=$HOME/Agent-Sandbox
        old=$HOME/Claude-Sandbox   # the clone from before the rename, kept where it is
        if [ ! -e "$DIR" ] && [ -d "$old/.git" ] && { [ -f "$old/agent-sandbox.sh" ] || [ -f "$old/claude-sandbox.sh" ]; }; then
            DIR=$old
            step "reusing your clone at $DIR (from before the rename to Agent-Sandbox)"
        fi
    fi
    if [ -d "$DIR/.git" ]; then
        # Only the exact old URL moves: a fork or a mirror is left alone
        if [ "$(git -C "$DIR" config --get remote.origin.url || true)" = "$OLD_URL" ]; then
            step "pointing $DIR's origin at $NEW_URL, the repo's new name"
            git -C "$DIR" remote set-url origin "$NEW_URL" || die "couldn't change $DIR's origin; run: git -C $DIR remote set-url origin $NEW_URL, then re-run"
        fi
        step "updating $DIR"
        git -C "$DIR" pull --ff-only || die "couldn't fast-forward $DIR; sort it out by hand, then re-run"
    elif [ -e "$DIR" ]; then
        die "$DIR exists and isn't a git clone; move it or set AGENT_SANDBOX_DIR, then re-run"
    else
        step "cloning Agent-Sandbox into $DIR"
        git clone "$REPO" "$DIR" || die "git clone failed; fix the error above and re-run"
    fi
    DIR=$(cd "$DIR" && pwd)
fi
case "$DIR" in *"'"*) die "the clone's path must not contain a single quote: $DIR" ;; esac
[ -f "$DIR/agent-sandbox.sh" ] || die "$DIR has no agent-sandbox.sh; is it an Agent-Sandbox clone?"

# --- 4. Sign-ins ----------------------------------------------------------------------

if gh auth status >/dev/null 2>&1; then
    step "GitHub: signed in"
elif have_tty; then
    step "signing in to GitHub (gh auth login)"
    gh auth login <"$TTY" || warn "gh auth login didn't finish"
fi
GH_OK=""
if gh auth status >/dev/null 2>&1; then GH_OK=1; else left "gh auth login"; fi

# sbx has no status command; sbx diagnose reports both the sign-in and the global policy.
DIAG=""
diagnose() { DIAG=$(sbx diagnose 2>&1 || true); }
sbx_signed_in() { grep -Eq 'Authentication[[:space:]]+[^[:space:]]+[[:space:]]+authenticated[[:space:]]*$' <<<"$DIAG"; }
sbx_policy_set() { grep -Eq 'Global network policy[[:space:]]+[^[:space:]]+[[:space:]]+initialized[[:space:]]*$' <<<"$DIAG"; }

step "checking sbx (sbx diagnose)"
diagnose
if sbx_signed_in; then
    step "Docker: signed in"
elif have_tty; then
    step "signing in to Docker (sbx login)"
    if sbx login <"$TTY"; then diagnose; else warn "sbx login didn't finish"; fi
fi

# --- 5. Sandbox settings --------------------------------------------------------------
SECRET_CMD="sbx secret set github --command 'gh auth token' -f"
if ! sbx_signed_in; then
    left "sbx login"
    left "sbx policy init balanced   # skip it if sbx diagnose says the global network policy is initialized"
    left "$SECRET_CMD"
else
    if sbx_policy_set; then
        step "network policy: already set"
    else
        step "setting the network policy (sbx policy init balanced)"
        sbx policy init balanced --no-input || { warn "sbx policy init failed"; left "sbx policy init balanced"; }
    fi
    if [ -n "$GH_OK" ]; then
        # Stored as a command, so sbx reads the current token itself and a new token needs nothing.
        step "giving sandboxes GitHub access (the github secret, as 'gh auth token')"
        sbx secret set github --command 'gh auth token' -f --no-input ||
            { warn "couldn't store the github secret"; left "$SECRET_CMD"; }
    else
        left "$SECRET_CMD   # after gh auth login"
    fi
fi

# --- 6. The wrapper in new shells -----------------------------------------------------
# Lines outside our blocks (and the old ones) that already source agent-sandbox.sh (or the old
# claude-sandbox.sh), as "<line number><tab><path>"
hand_loads() {
    [ -f "$1" ] || return 0
    awk -v b="$BEGIN_MARK" -v e="$END_MARK" -v ob="$OLD_BEGIN_MARK" -v oe="$OLD_END_MARK" '
        !skip && $0 == b { skip = e; next }
        !skip && $0 == ob { skip = oe; next }
        skip { if ($0 == skip) skip = ""; next }
        /^[[:space:]]*(source|\.)[[:space:]]+/ && /(agent|claude)-sandbox\.sh/ {
            p = $0
            sub(/^[[:space:]]*(source|\.)[[:space:]]+/, "", p)
            sub(/[[:space:]]+#.*$/, "", p)
            sub(/[[:space:]]+$/, "", p)
            gsub(/["\047]/, "", p)
            print FNR "\t" p
        }' "$1"
}
same_clone() {
    local p=$1 d
    # shellcheck disable=SC2088,SC2016  # a literal ~ or $HOME, as a hand-written line has them
    case "$p" in
        "~/"*) p=$HOME/${p#"~/"} ;;
        '$HOME/'*) p=$HOME/${p#'$HOME/'} ;;
        '${HOME}/'*) p=$HOME/${p#'${HOME}/'} ;;
    esac
    d=$(cd "$(dirname "$p")" 2>/dev/null && pwd -P) || return 1
    [ "$d" = "$(cd "$DIR" && pwd -P)" ]
}
LOADED="" LOADED_AT=""
for f in "${FILES[@]}"; do
    while IFS=$'\t' read -r line path; do
        [ -n "$line" ] || continue
        if ! same_clone "$path"; then
            die "$f already loads a wrapper from another clone ($path, line $line). Remove that line, or re-run with AGENT_SANDBOX_DIR set to that clone."
        fi
        if [ "$f" = "$TARGET" ]; then
            LOADED=1
            [ -n "$LOADED_AT" ] || LOADED_AT=$line
            case "$path" in
                *claude-sandbox.sh) warn "$f line $line loads the old claude-sandbox.sh, which still works for now but goes away in a later release. Edit it by hand: replace that line with: source '$DIR/agent-sandbox.sh'" ;;
            esac
        else
            warn "$f also loads the wrapper (line $line). Nowhere's bootstrap rewrites that file, so the line will be lost then; the local override loads it now, so remove that line."
        fi
    done < <(hand_loads "$f")
done

BLOCK=""
add() { BLOCK="$BLOCK$1"$'\n'; }
add "export AGENT_SANDBOX_AGENTS='$CHOSEN'"   # read by the wrapper as it loads, so before it
[ "$SUB" != 1 ] || add "export AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1"
if [ -n "$LOADED" ]; then
    step "$TARGET already loads the wrapper; leaving that line as it is"
else
    add "source '$DIR/agent-sandbox.sh'"
fi
[ -z "$NOWHERE" ] || add "typeset -gA NowhereGotoBookmarks; NowhereGotoBookmarks[as]='$DIR'"
BLOCK="$BEGIN_MARK"$'\n'"# Written by Agent-Sandbox's install.sh; re-running it rewrites this block."$'\n'"$BLOCK$END_MARK"

# Replace our block in $1 (or the old claude-sandbox one) with $BLOCK, where the first one was.
# When the wrapper is loaded by a line of your own, the block goes just above that line instead,
# so the agent set is read first; with neither, it goes at the end. The rest of the file is kept
# as it is, and so are its permissions (the local override is owner-only).
write_block() {
    local file=$1 new=$TMP/block blockfile=$TMP/block.text
    mkdir -p "$(dirname "$file")"
    [ -e "$file" ] || : >"$file"
    printf '%s\n' "$BLOCK" >"$blockfile"
    awk -v b="$BEGIN_MARK" -v e="$END_MARK" -v ob="$OLD_BEGIN_MARK" -v oe="$OLD_END_MARK" \
        -v at="$LOADED_AT" -v bf="$blockfile" '
        function emit(   l) { if (!done) { while ((getline l < bf) > 0) print l; done = 1 } }
        !skip && ($0 == b || $0 == ob) { skip = ($0 == b) ? e : oe; if (!at) emit(); next }
        skip { if ($0 == skip) skip = ""; next }
        FNR == at { emit() }
        { print }' "$file" >"$new"
    if ! grep -qxF -- "$BEGIN_MARK" "$new"; then
        local sep=""   # end the last line, then one blank line before the block
        if [ -s "$new" ]; then
            [ -z "$(tail -c 1 "$new")" ] || sep=$'\n'
            [ -z "$(tail -n 1 "$new")" ] || sep="$sep"$'\n'
        fi
        printf '%s%s\n' "$sep" "$BLOCK" >>"$new"
    fi
    if cmp -s "$new" "$file"; then
        step "$file: already up to date"
    else
        cat "$new" >"$file"
        step "$file: wrapper block written"
    fi
}
write_block "$TARGET"

# --- Done -----------------------------------------------------------------------------
echo
step "Agent-Sandbox installed in $DIR"
if [ ${#LEFT[@]} -gt 0 ]; then
    echo "Still to do, in a terminal:"
    printf '    %s\n' "${LEFT[@]}"
fi
# What to run first: the first chosen agent with a plain <id> command; for IDE launchers alone,
# the entry point, as their plain name opens the IDE.
first="agent-sandbox --agent ${CHOSEN%%,*}"
for id in ${CHOSEN//,/ }; do
    case " $NO_PLAIN_COMMAND " in *" $id "*) continue ;; esac
    first=$id
    break
done
login=""
case ",$CHOSEN," in *,claude,*) login=" Inside Claude, run /login once." ;; esac
if [ -n "$RELOGIN" ]; then
    echo "Log out and back in (or reboot) so the kvm group applies, then cd into a project and run $first."
else
    echo "Open a new terminal, cd into a project and run $first.$login"
fi
if [ "$SUB" = 1 ]; then
    echo "OpenCode will use your Claude subscription. To log in: start opencode in a project, run the"
    echo "'sbx exec -it <sandbox> claude auth login' command it prints in a second terminal, and finish"
    echo "in the browser. Later OpenCode sandboxes reuse that login."
fi
