# shellcheck shell=bash
# Runs a coding agent inside a throwaway Docker Sandbox (sbx) instead of directly on the host.
# Works in Linux/macOS bash or zsh, and Git Bash on Windows.
#
# Install: add this line to ~/.bashrc (or ~/.zshrc):
#     source /path/to/agent-sandbox.sh
#
# Usage: agent-sandbox --agent <id> [args...]   runs agent <id> (any in the table below), passing
#        every later argument to it unchanged. Nothing may come before --agent: that place is
#        kept for wrapper flags.
#   <id> [args...]                     the same, for each chosen agent: the ids in
#                                      AGENT_SANDBOX_AGENTS (comma-separated; unset means claude)
#   So with Claude chosen, cd into a project and run `claude`, `claude --resume`, `claude "fix the bug"`, ...
#   - Every run gets a fresh sandbox that is deleted when the agent exits.
#   - Session history is saved on the host and restored into the next sandbox, so --resume works.
#   - Several windows (same or different folders) each get their own sandbox.
#   - On Windows, Git Bash and PowerShell share the same history store.
#
# Defaults: AGENT_SANDBOX_CLAUDE_MODEL, AGENT_SANDBOX_CLAUDE_EFFORT and
# AGENT_SANDBOX_CLAUDE_PERMISSION_MODE override the ones in sandbox/setup.sh; set one to "" or
# "unset" to keep the sandbox's own setting. Their old CLAUDE_SANDBOX_* names still work for now.
#   AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1   OpenCode uses your Claude subscription through
#                                    claude-agent (README: "Claude subscription in OpenCode")
#
# Earlier sessions from every project are mounted read-only so the agent can look things up in them.
#   AGENT_SANDBOX_SHARE_HISTORY=0   keep them out (this folder's own sessions are still restored)
#
# AGENT_SANDBOX_OPENCODE_PERMISSION_MODE: auto (default) has a model judge each of OpenCode's
# actions (allow, ask or deny); allow, "" or "unset" keeps the sandbox's allow-all.
#
# AGENT_SANDBOX_OPENCODE_MODEL=<provider>/<model> is OpenCode's default model; not set, setup picks
# one that works (README: "OpenCode's model and providers"); "" or "unset" keeps OpenCode's own.
#
# AGENT_SANDBOX_OLLAMA=<host>:<port> gives OpenCode an ollama provider for that Ollama server
# (localhost reaches this machine). sandbox/setup.sh warns and skips it when the server is down.
#
# Escape hatches:
#   <id>-local ...            run the agent on the host (defined only if it is installed there)
#   command claude ...        the same, even when claude-local isn't defined
#   AGENT_SANDBOX_NO_SANDBOX=1   make `<id>` use the host (its old name CLAUDE_NO_SANDBOX still works for now)
#
# Git Bash note: run it inside Windows Terminal (the old mintty window has no real console).

_AGENT_SANDBOX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# Prefix for the lines users paste back when something goes wrong. _agent_sandbox_main adds
# the wrapper's commit, so a stale checkout shows at a glance.
_AGENT_SANDBOX_TAG="agent-sandbox"

# Settings renamed from Claude-Sandbox, as OLD=NEW. The old name is read when the new one isn't
# set, with one warning per shell. Removed with the claude-sandbox.sh shim.
_AGENT_SANDBOX_RENAMED=(
    CLAUDE_SANDBOX_MODEL=AGENT_SANDBOX_CLAUDE_MODEL
    CLAUDE_SANDBOX_EFFORT=AGENT_SANDBOX_CLAUDE_EFFORT
    CLAUDE_SANDBOX_PERMISSION_MODE=AGENT_SANDBOX_CLAUDE_PERMISSION_MODE
    CLAUDE_SANDBOX_SHARE_HISTORY=AGENT_SANDBOX_SHARE_HISTORY
    CLAUDE_NO_SANDBOX=AGENT_SANDBOX_NO_SANDBOX
)

# For each old setting that is set while its new name isn't: with "warn", say so once per shell
# (call it in the user's shell, not a subshell, so the shell remembers); with "adopt", copy the
# value to the new name (call it in the subshell a launch runs in, so the user's shell is untouched).
# eval, not ${!name}, which zsh lacks; the names are the fixed ones above.
_agent_sandbox_renamed_settings() {
    local pair old new
    for pair in "${_AGENT_SANDBOX_RENAMED[@]}"; do
        old=${pair%%=*} new=${pair#*=}
        eval "[ -n \"\${$old+x}\" ] && [ -z \"\${$new+x}\" ]" || continue
        if [ "$1" = adopt ]; then
            eval "$new=\"\${$old}\""
            continue
        fi
        case " ${_AGENT_SANDBOX_WARNED-} " in *" $old "*) continue ;; esac
        _AGENT_SANDBOX_WARNED="${_AGENT_SANDBOX_WARNED-} $old"
        echo "$_AGENT_SANDBOX_TAG: WARNING: $old is now $new. The old name still works for now; to keep it working, rename it where you set it." >&2
    done
}

# ---- Agent table --------------------------------------------------------------------------
# Every agent the wrapper can run, by sbx agent id: its host binary (alternatives split by "|",
# the first installed one wins; one may carry arguments, as "docker agent"), whether it defines a
# plain `<id>` command (no for IDE launchers), how it gets skills (kit: sbx mounts them; copy:
# prepare copies them in), and the user settings passed to sandbox/setup.sh. tests/agents.tsv
# holds the same table, which the PowerShell wrapper must match too.
_agent_sandbox_agent_ids() { printf '%s' "claude opencode codex copilot cursor devin docker-agent droid kiro"; }   # table order

# One agent's row after its id, tab-separated; fails for an id not in the table.
_agent_sandbox_agent() {
    case "$1" in
        claude) printf '%s\t%s\t%s\t%s' claude yes kit \
                    "AGENT_SANDBOX_CLAUDE_MODEL AGENT_SANDBOX_CLAUDE_EFFORT AGENT_SANDBOX_CLAUDE_PERMISSION_MODE" ;;
        opencode) printf '%s\t%s\t%s\t%s' opencode yes kit \
                    "AGENT_SANDBOX_OPENCODE_PERMISSION_MODE AGENT_SANDBOX_OLLAMA AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION AGENT_SANDBOX_OPENCODE_MODEL" ;;
        codex) printf '%s\t%s\t%s\t%s' codex yes kit AGENT_SANDBOX_OLLAMA ;;
        copilot) printf '%s\t%s\t%s\t%s' copilot yes kit AGENT_SANDBOX_OLLAMA ;;
        cursor) printf '%s\t%s\t%s\t%s' "cursor-agent|agent" no kit "" ;;
        devin) printf '%s\t%s\t%s\t%s' devin yes kit "" ;;
        docker-agent) printf '%s\t%s\t%s\t%s' "docker-agent|docker agent" yes copy AGENT_SANDBOX_OLLAMA ;;
        droid) printf '%s\t%s\t%s\t%s' droid yes kit "" ;;
        kiro) printf '%s\t%s\t%s\t%s' kiro-cli no copy "" ;;
        *) return 1 ;;
    esac
}

# Whether Docker's CLI has plugin docker-$1, by a look in the folders it loads plugins from (not
# by running docker, which is slow and may start Docker Desktop).
_agent_sandbox_docker_plugin() {
    local d
    for d in "${DOCKER_CONFIG:-$HOME/.docker}/cli-plugins" /usr/local/lib/docker/cli-plugins \
             /usr/local/libexec/docker/cli-plugins /usr/lib/docker/cli-plugins /usr/libexec/docker/cli-plugins \
             /Applications/Docker.app/Contents/Resources/cli-plugins \
             "${PROGRAMFILES:-/nonexistent}/Docker/cli-plugins" "${PROGRAMDATA:-/nonexistent}/Docker/cli-plugins"; do
        [ -f "$d/docker-$1" ] || [ -f "$d/docker-$1.exe" ] && return 0
    done
    return 1
}

# The host command for an agent: the first of its row's host binaries that is installed, with any
# arguments that go with it (as "docker agent", which also needs that Docker CLI plugin); fails if
# none is. The subshell drops the wrapper's own functions, so `command -v` finds only a real binary.
_agent_sandbox_host_command() {
    local row alts alt
    row="$(_agent_sandbox_agent "$1")" || return 1
    alts=${row%%$'\t'*}
    while [ -n "$alts" ]; do
        alt=${alts%%|*}
        if (unset -f "$1" "${alt%% *}"; command -v "${alt%% *}") >/dev/null 2>&1 &&
           { [[ "$alt" != "docker "* ]] || _agent_sandbox_docker_plugin "${alt#docker }"; }; then
            printf '%s' "$alt"
            return 0
        fi
        [ "$alt" = "$alts" ] && break
        alts=${alts#*|}
    done
    return 1
}

_agent_sandbox_is_windows() {
    case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; *) return 1 ;; esac
}

# Host path in the form sbx expects (Windows: C:/Users/...).
_agent_sandbox_hostpath() {
    if _agent_sandbox_is_windows; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

# ---- History store ------------------------------------------------------------------------
# Session history lives on the host, one folder per agent and project
# (<data>/agent-sandbox/history/<agent>/<key>), so --resume works across throwaway sandboxes.
# Callers only need: project_key, new_name, prepare, close.
# The sandbox name carries the agent and project key, so a leftover sandbox can be traced to its
# folder.

# Where the history store and the one before the rename live: %LOCALAPPDATA% on Windows (shared
# with the PowerShell wrapper), else the XDG data folder.
_agent_sandbox_data_home() {
    if _agent_sandbox_is_windows; then
        cygpath -u "$LOCALAPPDATA"
    else
        printf '%s' "${XDG_DATA_HOME:-$HOME/.local/share}"
    fi
}

_agent_sandbox_store_root() { printf '%s/agent-sandbox/history' "$(_agent_sandbox_data_home)"; }

# Project key for a folder: <leaf>-<hash>, with no agent in it. On Windows, pass the Windows form
# of the path (`pwd -W`); it is normalized like the PowerShell wrapper does, so both share a
# history folder (see tests/project-keys.tsv).
_agent_sandbox_project_key() {
    local norm="$1" hash leaf
    if _agent_sandbox_is_windows; then
        # shellcheck disable=SC1003  # '\\' is a literal backslash for tr, not an escaped quote
        # A-Z only (C locale), whatever tr would do with other capitals: the PowerShell wrapper matches.
        norm="$(printf '%s' "$norm" | tr '/' '\\' | LC_ALL=C tr '[:upper:]' '[:lower:]')"
        norm="${norm%\\}"
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        hash="$(printf '%s' "$norm" | sha256sum | cut -c1-8)"
    else
        hash="$(printf '%s' "$norm" | shasum -a 256 | cut -c1-8)"
    fi
    leaf="${norm##*[\\/]}"
    leaf="$(printf '%s' "$leaf" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9-]+/-/g; s/^-+//; s/-+$//' | cut -c1-24 | sed -E 's/-+$//')"
    [ -n "$leaf" ] || leaf=root
    printf '%s-%s' "$leaf" "$hash"
}

# A fresh sandbox name: <agent>-<key>-<4 random chars>, so several windows can share a folder.
_agent_sandbox_new_name() {
    # Bounded read: with SIGPIPE ignored, `tr </dev/urandom | head` never ends (BSD tr).
    printf '%s-%s-%s' "$1" "$2" "$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'a-z0-9' | head -c 4)"
}

# The agent a sandbox runs, from its name; fails if the sandbox isn't one of ours. Every id in the
# table is tried, longest first, so an id that starts another one can't take its sandboxes.
# Sandboxes from the wrappers before the rename were claude-<leaf>-<hash>[-<rand>]: the same
# shape, so a leftover one is claude's too. (Names without the random part come from older
# versions still.)
_agent_sandbox_agent_of() {
    local id
    for id in $(_agent_sandbox_agent_ids | tr ' ' '\n' | awk '{ print length, $0 }' | sort -rn | cut -d' ' -f2); do
        printf '%s' "$1" | grep -Eq "^$id-.+-[0-9a-f]{8}(-[a-z0-9]{4})?\$" || continue
        printf '%s' "$id"
        return 0
    done
    return 1
}

# The history store folder a sandbox saves to, history/<agent>/<key>; fails if the sandbox isn't
# one of ours.
_agent_sandbox_store_of() {
    local id key
    id="$(_agent_sandbox_agent_of "$1")" || return 1
    key="$(printf '%s' "${1#"$id"-}" | sed -E 's/^(.+-[0-9a-f]{8})(-[a-z0-9]{4})?$/\1/')"
    printf '%s/%s/%s' "$(_agent_sandbox_store_root)" "$id" "$key"
}

# ---- Moving Claude-Sandbox's data (removed with the claude-sandbox.sh shim) ---------------
# Before the rename the history store was <data>/claude-sandbox/history/claude-<key> and the
# state files were ~/.claude-sandbox-*. This runs at every start while any of them exist, since a
# window still on the old wrapper writes them again when it closes; every step is safe to repeat.
# A folder that can't be moved is reported with the command to move it by hand, kept, and tried
# again next start: a source is deleted only once everything in it is in place.
_agent_sandbox_migrate() {
    local old src key dst how
    old="$(_agent_sandbox_data_home)/claude-sandbox/history"
    if [ -d "$old" ]; then
        for src in "$old"/claude-*/; do
            [ -d "$src" ] || continue
            src=${src%/} key=${src##*/}
            dst="$(_agent_sandbox_store_root)/claude/${key#claude-}"
            if [ -e "$dst" ]; then how="cp -Rn \"$src/.\" \"$dst/\" && rm -rf \"$src\""; else how="mv \"$src\" \"$dst\""; fi
            _agent_sandbox_move_store "$src" "$dst" ||
                echo "$_AGENT_SANDBOX_TAG: WARNING: couldn't move saved history from $src to $dst; starting anyway, and the next start will retry. To move it by hand: $how" >&2
        done
        # Only once empty: whatever couldn't be moved stays where the next start finds it.
        rmdir "$old" 2>/dev/null && rmdir "${old%/history}" 2>/dev/null
    fi
    _agent_sandbox_migrate_state
}

# Move one old store folder to its new place, or merge it into what's there: files the target
# lacks are copied in, and the newer history.jsonl wins. Fails, leaving the source, if any of it
# didn't work.
_agent_sandbox_move_store() {
    local src="$1" dst="$2" f
    if [ ! -e "$dst" ]; then
        mkdir -p "${dst%/*}" 2>/dev/null && mv "$src" "$dst" 2>/dev/null
        return
    fi
    [ -d "$dst" ] || return 1
    (cd "$src" && find . -type f ! -path ./history.jsonl) | while IFS= read -r f; do
        [ -e "$dst/$f" ] && continue
        { mkdir -p "$(dirname "$dst/$f")" && cp -p "$src/$f" "$dst/$f"; } 2>/dev/null || exit 1
    done || return 1
    if [ -f "$src/history.jsonl" ] && { [ ! -e "$dst/history.jsonl" ] || [ "$src/history.jsonl" -nt "$dst/history.jsonl" ]; }; then
        cp -p "$src/history.jsonl" "$dst/history.jsonl" 2>/dev/null || return 1
    fi
    rm -rf "$src"
}

# Rename ~/.claude-sandbox-* to ~/.agent-sandbox-*, so skill sync and the image cleanup carry on
# where they were. If both exist, a window on the old wrapper wrote the old one since: the skills
# both list are kept, and the newer time stamp.
_agent_sandbox_migrate_state() {
    local name old new lines
    for name in skills-added skills-updated images-pruned; do
        old="$HOME/.claude-sandbox-$name" new="$HOME/.agent-sandbox-$name"
        [ -f "$old" ] || continue
        if [ ! -e "$new" ] || { [ "$name" != skills-added ] && [ "$old" -nt "$new" ]; }; then
            mv -f "$old" "$new"
        elif [ "$name" = skills-added ]; then
            lines=$(grep -vxF -f "$new" "$old")
            [ -z "$lines" ] || printf '%s\n' "$lines" >> "$new"
            rm -f "$old"
        else
            rm -f "$old"
        fi
    done
}

# Where a new sandbox gets this repo's sandbox/ folder, with the project's history in history/.
# sandbox/setup.sh finds everything relative to itself, so this is the one path both sides share.
_AGENT_SANDBOX_STAGE=/tmp/agent-sandbox

# One user setting for sandbox/setup.sh: "NAME-" if the variable isn't set, else "NAME=<value>"
# (so "set but empty" survives as "NAME="). Unexported shell variables count. eval, not ${!name},
# which zsh lacks; the names come from the agent table.
_agent_sandbox_setting() {
    if eval "[ -n \"\${$1+x}\" ]"; then eval "printf '%s=%s' \"\$1\" \"\${$1}\""; else printf '%s-' "$1"; fi
}

# Prepare a new sandbox: copy in sandbox/ and the project's history, then run setup once with
# the agent's settings. Fails, having said why, if any step did; the agent shouldn't start in a
# half-prepared sandbox.
_agent_sandbox_prepare() {
    local name="$1" id store row v
    id="$(_agent_sandbox_agent_of "$name")"
    store="$(_agent_sandbox_store_of "$name")"
    mkdir -p "$store"
    # sandbox/ first: copied to a path that doesn't exist yet, it lands as the folder itself.
    if ! sbx cp "$(_agent_sandbox_hostpath "$_AGENT_SANDBOX_DIR/sandbox")" "$name:$_AGENT_SANDBOX_STAGE" >/dev/null 2>&1 ||
       ! sbx cp "$(_agent_sandbox_hostpath "$store")" "$name:$_AGENT_SANDBOX_STAGE/history" >/dev/null 2>&1; then
        echo "$_AGENT_SANDBOX_TAG: ERROR: couldn't copy setup files and history into $name, so $id wasn't started. Run it again to retry." >&2
        return 1
    fi
    row="$(_agent_sandbox_agent "$id")"
    if [ "$(printf '%s' "$row" | cut -f3)" = copy ] && ! _agent_sandbox_copy_skills "$name"; then
        echo "$_AGENT_SANDBOX_TAG: ERROR: couldn't copy the host's skills into $name, so $id wasn't started. Run it again to retry; to see why, run: sbx skills ls" >&2
        return 1
    fi
    local settings=()
    # Split by $(...), not a bare ${...}, which zsh doesn't split.
    # shellcheck disable=SC2046
    for v in $(printf '%s' "${row##*$'\t'}"); do settings+=("$(_agent_sandbox_setting "$v")"); done
    if [ "$id" = opencode ] && v="$(_agent_sandbox_secrets "$name")"; then settings+=("SBX_SECRETS=$v"); fi
    _agent_sandbox_subscription_in "$name" "$id"
    # setup.sh reports progress on stderr; its stdout is for requests to the wrapper.
    local said rc
    said="$(sbx exec "$name" bash "$_AGENT_SANDBOX_STAGE/setup.sh" --agent "$id" ${settings[@]+"${settings[@]}"})"
    rc=$?
    _agent_sandbox_setup_said "$name" "$said"
    if [ "$rc" -ne 0 ]; then
        echo "$_AGENT_SANDBOX_TAG: ERROR: setting up $name failed (see above), so $id wasn't started. Run it again to retry." >&2
        return 1
    fi
}

# For an agent whose kit doesn't mount sbx's skills store: copy the store into the staging
# skills/, from where sandbox/setup.sh puts it in the agent's own skills folder. The store is the
# STORE column of `sbx skills ls` (docs/sbx-cli.md): each row is a skill name, which has no spaces,
# then the store path, which can. No skills installed means nothing to copy. Fails if sbx
# couldn't list the skills or the copy failed.
_agent_sandbox_copy_skills() {
    local list store
    list="$(sbx skills ls </dev/null 2>/dev/null)" || return 1
    store="$(printf '%s\n' "$list" | tr -d '\r' | awk '
        $1 == "SKILL" && $2 == "STORE" { on = 1; next }
        on && NF >= 2 { sub(/^[ \t]*[^ \t]+[ \t]+/, ""); sub(/[ \t]+$/, ""); print; exit }')"
    [ -n "$store" ] || return 0
    sbx cp "$store" "$1:$_AGENT_SANDBOX_STAGE/skills" >/dev/null 2>&1
}

# The host's sbx secrets that reach sandbox $1, for OpenCode's setup to tell which providers have a
# real key: the global rows of `sbx secret ls` and those scoped to $1 (docs/sbx-cli.md), as
# "<name>[:oauth],...", :oauth for "(oauth configured)". Fails if sbx couldn't list them.
_agent_sandbox_secrets() {
    local list
    list="$(sbx secret ls </dev/null 2>/dev/null)" || return 1
    printf '%s\n' "$list" | tr -d '\r' | awk -v box="$1" '
        $1 == "SCOPE" && $3 == "NAME" { on = 1; next }
        on && NF >= 4 && ($1 == "(global)" || $1 == box) {
            name = $3; sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+/, "")
            if ($0 ~ /^\(oauth configured\)/) name = name ":oauth"
            if (!(name in seen)) { seen[name] = 1; out = out (n++ ? "," : "") name }
        }
        END { printf "%s", out }'
}

# What sandbox/setup.sh printed on stdout while preparing sandbox $1: claude-login-needed asks for
# the login warning, which only the wrapper can give (it knows the sandbox's name). Anything else
# is passed on.
_agent_sandbox_setup_said() {
    local line
    [ -n "$2" ] || return 0
    while IFS= read -r line; do
        case "$line" in
            claude-login-needed)
                echo "$_AGENT_SANDBOX_TAG: WARNING: Claude isn't logged in in $1, so OpenCode's claude-agent models won't work until it is; OpenCode starts anyway. To log in, run this in a second terminal and finish in the browser: sbx exec -it $1 claude auth login" >&2 ;;
            *) printf '%s\n' "$line" ;;
        esac
    done <<EOF
$2
EOF
}

# ---- Claude subscription (OpenCode) -------------------------------------------------------
# With AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1, OpenCode runs on the user's Claude
# subscription through its claude-agent provider, which runs claude inside the sandbox. Its
# login and a cached claude binary for the sandbox live in a per-user folder beside the history
# store, never in it: prepare copies them in, close keeps what the sandbox's save step wrote. The
# host's own Claude login is never copied in.
_agent_sandbox_subscription_dir() { printf '%s/agent-sandbox/claude-subscription' "$(_agent_sandbox_data_home)"; }

_agent_sandbox_subscription_on() { [ "$1" = opencode ] && [ "${AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION:-}" = 1 ]; }

# Copy the saved login and claude into new sandbox $1 running agent $2, if there are any. A failed
# copy only warns: setup then installs claude and asks for a login.
_agent_sandbox_subscription_in() {
    local dir
    _agent_sandbox_subscription_on "$2" || return 0
    dir="$(_agent_sandbox_subscription_dir)"
    [ -d "$dir" ] && [ -n "$(ls -A "$dir" 2>/dev/null)" ] || return 0
    sbx cp "$(_agent_sandbox_hostpath "$dir")" "$1:$_AGENT_SANDBOX_STAGE/claude-subscription" >/dev/null 2>&1 ||
        echo "$_AGENT_SANDBOX_TAG: WARNING: couldn't copy the saved Claude login into $1; starting anyway, and OpenCode's claude-agent may need a new login (the next start retries)." >&2
}

# When the access token in Claude credentials file $1 expires (0 if unknown), which says which of
# two saved logins is newer: a refresh moves expiresAt forward but leaves refreshTokenExpiresAt
# where login set it (docs/sbx-cli.md), and rotates the refresh token, so the older file's no
# longer works. grep, not jq, which isn't on stock macOS or Git Bash.
_agent_sandbox_expires_at() {
    local t
    t="$(grep -o '"expiresAt"[[:space:]]*:[[:space:]]*[0-9]*' "$1" 2>/dev/null | head -n 1 | grep -o '[0-9]*$')"
    printf '%s' "${t:-0}"
}

# Keep what sandbox $1's save step wrote to claude-subscription-out/: its claude, and its login
# unless the one kept already expires later (another window may have saved a newer one).
_agent_sandbox_subscription_out() {
    local id dir tmp keep
    id="$(_agent_sandbox_agent_of "$1")" || return 0
    _agent_sandbox_subscription_on "$id" || return 0
    dir="$(_agent_sandbox_subscription_dir)"
    tmp="$(mktemp -d)" || return 0
    keep="$tmp/keep"
    if sbx cp "$1:$_AGENT_SANDBOX_STAGE/claude-subscription-out" "$(_agent_sandbox_hostpath "$tmp")/keep" >/dev/null 2>&1 && [ -d "$keep" ] &&
       mkdir -p "$dir" &&
       { [ ! -f "$keep/claude" ] || { cp "$keep/claude" "$dir/claude.tmp" && mv -f "$dir/claude.tmp" "$dir/claude"; }; } &&
       { [ ! -f "$keep/.credentials.json" ] ||
         { [ -f "$dir/.credentials.json" ] &&
           [ "$(_agent_sandbox_expires_at "$keep/.credentials.json")" -le "$(_agent_sandbox_expires_at "$dir/.credentials.json")" ]; } ||
         { cp "$keep/.credentials.json" "$dir/.credentials.tmp" && mv -f "$dir/.credentials.tmp" "$dir/.credentials.json"; }; }; then
        :
    else
        echo "$_AGENT_SANDBOX_TAG: WARNING: couldn't keep the Claude login from $1, so the next OpenCode sandbox may ask for a new one (sbx exec -it <sandbox> claude auth login)." >&2
    fi
    rm -rf "$tmp"
}

# Save a sandbox's history into the store for its project: the agent's save step writes it to the
# staging out/ (sandbox/setup.sh --save), which is then merged into the store. Fails if the save
# step or the copy did.
_agent_sandbox_save_history() {
    local sandbox="$1" id store tmp failed=0
    id="$(_agent_sandbox_agent_of "$sandbox")" || return 1
    store="$(_agent_sandbox_store_of "$sandbox")"
    sbx exec "$sandbox" bash "$_AGENT_SANDBOX_STAGE/setup.sh" --agent "$id" --save </dev/null >/dev/null 2>&1 || return 1
    tmp="$(mktemp -d)" || return 1
    if sbx cp "$sandbox:$_AGENT_SANDBOX_STAGE/out" "$(_agent_sandbox_hostpath "$tmp")/out" >/dev/null 2>&1 && [ -d "$tmp/out" ]; then
        mkdir -p "$store" && cp -R "$tmp/out/." "$store/" || failed=1
    else
        failed=1
    fi
    rm -rf "$tmp"
    return "$failed"
}

# Close a sandbox: save its history, then delete it. If the save fails the sandbox is kept,
# stopped, so the next run's sweep retries it; nothing is lost.
_agent_sandbox_close() {
    if _agent_sandbox_save_history "$1"; then
        _agent_sandbox_subscription_out "$1"
        sbx rm --force "$1" >/dev/null 2>&1
    else
        sbx stop "$1" >/dev/null 2>&1
        echo "$_AGENT_SANDBOX_TAG: WARNING: couldn't save history from $1, so the sandbox was kept. The next launch will retry. To give up on it and delete it: sbx rm --force $1" >&2
        return 1
    fi
}

# Sweep: close sandboxes left behind (window closed, crash).
# Only *stopped* ones are touched; a running one may belong to another open window.
_agent_sandbox_sweep() {
    local name
    # `sbx ls` prints a table: SANDBOX AGENT STATUS PORTS WORKSPACE CREATED, where STATUS may
    # carry a dot first ("● running"). Name and status never contain spaces; the workspace can,
    # but it comes later. So the status is the 3rd or 4th word. (No --json here: that needs jq,
    # which isn't on stock macOS or Git Bash.)
    sbx ls 2>/dev/null | awk '$3 == "stopped" || $4 == "stopped" { print $1 }' | while read -r name; do
        _agent_sandbox_agent_of "$name" >/dev/null || continue
        echo "agent-sandbox: cleaning up leftover sandbox $name" >&2
        _agent_sandbox_close "$name" || :   # kept and reported; retried next run
    done
}

# Run a command with a time limit in seconds, killing it if it overruns. Exit status is the
# command's (or the signal's, if killed). Portable: stock macOS has no `timeout`.
_agent_sandbox_with_limit() {
    local secs="$1" pid watcher rc
    shift
    "$@" &
    pid=$!
    # The watcher takes its sleep down with it, so nothing lingers once the command is done.
    # shellcheck disable=SC2016  # $s expands in the subshell, when the trap runs
    (
        trap 'kill "$s" 2>/dev/null; exit 0' TERM
        sleep "$secs" & s=$!
        wait "$s" && kill "$pid"
    ) >/dev/null 2>&1 &
    watcher=$!
    wait "$pid"
    rc=$?
    kill "$watcher" 2>/dev/null
    wait "$watcher" 2>/dev/null
    return "$rc"
}

# Skill repos every sandbox gets in full, besides this repo's own skills/. Each is installed
# once; after that the daily `sbx skills update` keeps it current.
_AGENT_SANDBOX_SKILL_REPOS=(mattpocock/skills)

# Skill sync: make sure every skill in this repo's skills/, and every repo in
# _AGENT_SANDBOX_SKILL_REPOS, is installed in sbx, and refresh installed skills at most once a
# day. Never stops the agent from starting: a failed or stuck install prints how to retry, and the
# next run tries again.
#   $1  folder holding skills/ (this repo)
# State in $HOME: .agent-sandbox-skills-added (installed skills and skill repos, one per line)
# and .agent-sandbox-skills-updated (time of the last refresh).
_agent_sandbox_sync_skills() {
    local repo="$1" added="$HOME/.agent-sandbox-skills-added" stamp="$HOME/.agent-sandbox-skills-updated"
    local skill src

    # `sbx skills update` won't install new skills, only refresh installed ones, so a skill
    # added to the repo by `git pull` is installed here.
    for skill in "$repo"/skills/*/; do
        skill=$(basename "$skill")
        [ "$skill" = "*" ] && continue
        grep -qxF "$skill" "$added" 2>/dev/null && continue
        _agent_sandbox_add_skill "$added" "$skill" mookeyj79/Agent-Sandbox --skill "$skill"
    done
    for src in "${_AGENT_SANDBOX_SKILL_REPOS[@]}"; do
        grep -qxF "$src" "$added" 2>/dev/null && continue
        _agent_sandbox_add_skill "$added" "$src" "$src"
    done
    _agent_sandbox_remove_stale_skills "$repo" "$added"

    if [ -z "$(find "$stamp" -mmin -1440 2>/dev/null)" ]; then
        date > "$stamp"
        (sbx skills update </dev/null >/dev/null 2>&1 &)
    fi
}

# One `sbx skills add`, recorded in the added file if it worked.
#   $1  added file   $2  name to record and report   $3...  arguments after `sbx skills add`
# Runs with --no-input. If the skill is already installed (say, by an earlier manual
# `sbx skills add`), sbx would ask before overwriting it; --no-input makes it fail with
# "prompts are disabled by --no-input" instead. That's the only question it asks, so the skill
# is there and counts as installed.
_agent_sandbox_add_skill() {
    local added="$1" what="$2" limit="${_AGENT_SANDBOX_SKILL_TIMEOUT:-120}" out rc
    shift 2
    out=$(_agent_sandbox_with_limit "$limit" sbx skills add "$@" --no-input </dev/null 2>&1)
    rc=$?
    if [ "$rc" -eq 0 ] || [[ "$out" == *"prompts are disabled by --no-input"* ]]; then
        echo "$what" >> "$added"
    else
        [ "$rc" -eq 143 ] && echo "$_AGENT_SANDBOX_TAG: installing skill $what took over ${limit}s, skipped." >&2
        [ -n "$out" ] && echo "$out" >&2
        echo "$_AGENT_SANDBOX_TAG: couldn't install skill $what, will retry next run. To try now: sbx skills add $*" >&2
    fi
}

# Remove skills this repo installed that are no longer in its skills/ (deleted or renamed), or
# every sandbox keeps loading them from sbx's store.
#   $1  folder holding skills/ (this repo)   $2  added file
# Only bare names in the added file are this repo's skills; owner/repo lines are skill repos.
# The name is dropped from the added file whether or not `sbx skills rm` worked, so a skill that
# was already removed by hand isn't retried on every run; a failure prints the command instead.
# A skill that's already gone ("is not installed", docs/sbx-cli.md) counts as removed, quietly.
_agent_sandbox_remove_stale_skills() {
    local repo="$1" added="$2" skill out list
    [ -d "$repo/skills" ] && [ -f "$added" ] || return 0
    # Read the list first: the loop rewrites the file.
    list=$(grep -v / "$added")
    while IFS= read -r skill; do
        [ -z "$skill" ] || [ -d "$repo/skills/$skill" ] && continue
        if ! out=$(sbx skills rm --force "$skill" --no-input </dev/null 2>&1) &&
            [[ "$out" != *"is not installed"* ]]; then
            [ -n "$out" ] && echo "$out" >&2
            echo "$_AGENT_SANDBOX_TAG: couldn't remove skill $skill, which is no longer in this repo. To remove it: sbx skills rm $skill" >&2
        fi
        grep -vxF "$skill" "$added" > "$added.tmp"
        mv "$added.tmp" "$added"
    done <<EOF
$list
EOF
}

# Image cleanup: sbx keeps every image it has pulled, and never deletes one, so a new sbx/claude
# image every few days adds up to tens of GB (docs/sbx-cli.md). Once a day, remove each image
# no sandbox uses, running or stopped, unless it is its repository's newest: each agent's kit
# (sbx/claude, sbx/opencode, ...) keeps its latest image, so starting another agent never pulls
# it again. Called just after this window's sandbox is created, so the image it runs on is in use
# and kept.
# State in $HOME: .agent-sandbox-images-pruned (time of the last cleanup).
_agent_sandbox_prune_images() {
    local stamp="$HOME/.agent-sandbox-images-pruned" ids id n
    [ -n "$(find "$stamp" -mmin -1440 2>/dev/null)" ] && return 0
    date > "$stamp"
    ids=$(_agent_sandbox_unused_images)
    [ -n "$ids" ] || return 0
    n=$(printf '%s\n' "$ids" | wc -l | tr -d ' ')
    echo "$_AGENT_SANDBOX_TAG: removing $n unused sandbox images (checked once a day)" >&2
    while IFS= read -r id; do
        sbx template rm --force --no-input "$id" </dev/null >/dev/null 2>&1 ||
            echo "$_AGENT_SANDBOX_TAG: couldn't remove image $id. To try now: sbx template rm $id" >&2
    done <<EOF
$ids
EOF
}

# Image IDs to remove, one per line, from the Images table of `sbx df --verbose`:
# REPOSITORY TAG IMAGE-ID CREATED SIZE SHARED-SIZE UNIQUE-SIZE CONTAINERS. One image can show on
# several rows (a tag and an untagged one, as sandbox-kit-assembled and the kit's sbx/<agent>);
# it's in use if any of them has containers. An image counts in each of its repositories but
# sandbox-kit-assembled, which every agent's kit shares, unless that is its only one. It is kept
# if in use, or if no image in one of its repositories is newer by CREATED (an age such as 3h or
# 2w; one that can't be read counts as new).
_agent_sandbox_unused_images() {
    sbx df --verbose </dev/null 2>/dev/null | awk '
        function age(t,   n, u) {
            if (!match(t, /^[0-9]+/)) return 0
            n = substr(t, 1, RLENGTH); u = substr(t, RLENGTH + 1)
            if (u == "s") return n
            if (u == "m") return n * 60
            if (u == "h") return n * 3600
            if (u == "d") return n * 86400
            if (u == "w") return n * 604800
            if (u == "mo") return n * 2592000
            if (u == "y") return n * 31536000
            return 0
        }
        /Images space usage/ { on = 1; next }
        /space usage/        { on = 0 }
        on && NF >= 8 && $3 ~ /^[0-9a-f]+$/ && $NF ~ /^[0-9]+$/ {
            id = $3
            if (!(id in old)) { order[++n] = id; old[id] = age($4) }
            if ($NF > 0) used[id] = 1
            if ($1 ~ /sandbox-kit-assembled$/) kit[id] = $1
            else repos[id] = repos[id] SUBSEP $1
        }
        END {
            for (i = 1; i <= n; i++) {
                id = order[i]
                if (!(id in repos)) repos[id] = SUBSEP kit[id]
                k = split(substr(repos[id], 2), r, SUBSEP)
                for (j = 1; j <= k; j++) if (!(r[j] in newest) || old[id] < newest[r[j]]) newest[r[j]] = old[id]
            }
            for (i = 1; i <= n; i++) {
                id = order[i]
                if (id in used) continue
                keep = 0
                k = split(substr(repos[id], 2), r, SUBSEP)
                for (j = 1; j <= k; j++) if (old[id] == newest[r[j]]) keep = 1
                if (!keep) print id
            }
        }'
}

_agent_sandbox_main() {
    export MSYS_NO_PATHCONV=1   # Git Bash: don't rewrite "name:/tmp/..." arguments
    _AGENT_SANDBOX_TAG="agent-sandbox ($(git -C "$_AGENT_SANDBOX_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown))"
    local id="$1"
    shift

    _agent_sandbox_migrate
    _agent_sandbox_sync_skills "$_AGENT_SANDBOX_DIR"
    _agent_sandbox_sweep

    local here name out
    if _agent_sandbox_is_windows; then here="$(pwd -W)"; else here="$PWD"; fi
    name="$(_agent_sandbox_new_name "$id" "$(_agent_sandbox_project_key "$here")")"

    # Read-only views of earlier sessions. sandbox/setup.sh tells the agent where they are.
    local mounts=()
    if [ "${AGENT_SANDBOX_SHARE_HISTORY:-1}" != "0" ]; then
        # sbx asks before creating a missing mount folder, and with --no-input fails instead.
        mkdir -p "$(_agent_sandbox_store_root)"
        mounts+=("$(_agent_sandbox_hostpath "$(_agent_sandbox_store_root)"):/agent-sandbox-history:ro")
        [ -d "$HOME/.claude/projects" ] &&
            mounts+=("$(_agent_sandbox_hostpath "$HOME/.claude/projects"):/claude-history-host:ro")
    fi

    echo "$_AGENT_SANDBOX_TAG: starting $name" >&2
    if ! out="$(sbx create --no-input --name "$name" "$id" "$(_agent_sandbox_hostpath "$PWD")" "${mounts[@]}" 2>&1)"; then
        # sbx refuses a workspace that holds its own state: the home folder or anything above it.
        if [[ "$out" == *"overlaps Sandboxes configuration"* ]]; then
            echo "$_AGENT_SANDBOX_TAG: ERROR: $here can't be a sandbox workspace: it holds sbx's own settings and credentials (your home folder, or a folder above it). Run $id from a project folder, or $id-local to run it on the host." >&2
            return 1
        fi
        # Earlier sessions are a convenience: a bad mount shouldn't stop the agent from starting.
        [ "${#mounts[@]}" -gt 0 ] || { echo "$out" >&2; return 1; }
        echo "$_AGENT_SANDBOX_TAG: couldn't mount earlier sessions, starting without them: $out" >&2
        echo "$_AGENT_SANDBOX_TAG: WARNING: these mounts need sbx 0.51.0 or newer. Check with: sbx version" >&2
        sbx rm --force "$name" >/dev/null 2>&1
        if ! out="$(sbx create --no-input --name "$name" "$id" "$(_agent_sandbox_hostpath "$PWD")" 2>&1)"; then
            echo "$out" >&2
            return 1
        fi
    fi

    # shellcheck disable=SC2064  # expand $name now: it's local and gone by the time the trap runs
    trap "echo 'agent-sandbox: saving history and removing $name' >&2; _agent_sandbox_close '$name'" EXIT
    trap 'exit 130' INT TERM HUP

    _agent_sandbox_prune_images
    _agent_sandbox_prepare "$name" || return 1

    # `sbx exec`, not `sbx run`: run always adds --dangerously-skip-permissions, which overrides
    # the permission mode set in settings.json. exec runs exactly the command we give it.
    local tty=-i
    [ -t 0 ] && [ -t 1 ] && tty=-it
    sbx exec "$tty" "$name" bash "$_AGENT_SANDBOX_STAGE/launch.sh" --agent "$id" "$@"
}

# Whether an agent is chosen: in AGENT_SANDBOX_AGENTS (ids separated by commas or spaces), which
# install writes. Unset means claude only.
_agent_sandbox_chosen() {
    local chosen="${AGENT_SANDBOX_AGENTS-claude}"
    case " ${chosen//,/ } " in *" $1 "*) return 0 ;; esac
    return 1
}

# The entry point: agent-sandbox --agent <id> [args...]. Every argument after the id goes to the
# agent unchanged. Nothing may come before --agent yet: that place is kept for wrapper flags.
agent-sandbox() {
    local a id ids=""
    for id in $(_agent_sandbox_agent_ids); do ids="${ids:+$ids, }$id"; done
    if [ "${1-}" != --agent ]; then
        for a in "$@"; do
            [ "$a" = --agent ] || continue
            echo "$_AGENT_SANDBOX_TAG: ERROR: '$1' before --agent is reserved for wrapper flags, and none exist yet. Put --agent first: agent-sandbox --agent <id> [args...]" >&2
            return 2
        done
        {
            echo "$_AGENT_SANDBOX_TAG: ERROR: missing --agent. Run: agent-sandbox --agent <id> [args...]"
            echo "Agents (* = chosen, with their own <id> command):"
            for id in $(_agent_sandbox_agent_ids); do
                if _agent_sandbox_chosen "$id"; then echo "  * $id"; else echo "    $id"; fi
            done
        } >&2
        return 2
    fi
    id="${2-}"
    if [ -z "$id" ] || ! _agent_sandbox_agent "$id" >/dev/null; then
        echo "$_AGENT_SANDBOX_TAG: ERROR: unknown agent '$id'. Valid ids: $ids" >&2
        return 2
    fi
    shift 2
    if ! command -v sbx >/dev/null 2>&1; then
        echo "$_AGENT_SANDBOX_TAG: ERROR: 'sbx' not found. See https://docs.docker.com/ai/sandboxes/install/ (or use: $id-local)" >&2
        return 127
    fi
    _agent_sandbox_renamed_settings warn
    # Subshell so the cleanup trap fires on exit / Ctrl+C without touching your shell.
    ( _agent_sandbox_renamed_settings adopt; _agent_sandbox_main "$id" "$@" )
}

# Whether AGENT_SANDBOX_NO_SANDBOX=1 (or its old name CLAUDE_NO_SANDBOX=1) sends `<id>` to the
# host. Runs in the user's shell, so an old name is warned about once per shell.
_agent_sandbox_no_sandbox() {
    _agent_sandbox_renamed_settings warn
    [ "${AGENT_SANDBOX_NO_SANDBOX-${CLAUDE_NO_SANDBOX-}}" = 1 ]
}

# `<id>` for each chosen agent whose row defines it: the same as agent-sandbox --agent <id>.
# `<id>-local` for each chosen agent: its host binary with the same arguments, defined only if one
# is installed, checked when this file is sourced, so open a new terminal after installing it.
# An agent that isn't chosen keeps its plain command as the host binary. eval, as the names come
# from the table.
_agent_sandbox_define_commands() {
    local id row defines host
    for id in $(_agent_sandbox_agent_ids); do
        row="$(_agent_sandbox_agent "$id")"
        defines=${row#*$'\t'} defines=${defines%%$'\t'*}
        unset -f "$id-local" 2>/dev/null
        if ! _agent_sandbox_chosen "$id"; then
            unset -f "$id" 2>/dev/null
            continue
        fi
        if [ "$defines" = yes ]; then
            # AGENT_SANDBOX_NO_SANDBOX=1: the host binary instead. Split by $(...), as the host
            # command may carry arguments.
            eval "$id() {
                if _agent_sandbox_no_sandbox; then
                    command \$(_agent_sandbox_host_command $id || echo $id) \"\$@\"
                    return
                fi
                agent-sandbox --agent $id \"\$@\"
            }"
        fi
        host="$(_agent_sandbox_host_command "$id")" &&
            eval "$id-local() { command $host \"\$@\"; }"
    done
}
_agent_sandbox_define_commands
