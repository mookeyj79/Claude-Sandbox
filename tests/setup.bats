#!/usr/bin/env bats
# sandbox/setup.sh, run as the wrappers run it: from a staged copy of sandbox/, with the
# project's history in history/ beside it.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    export HOME="$BATS_TEST_TMPDIR/home"
    unset XDG_CONFIG_HOME   # CI runners set it; git and setup must use the fake HOME
    # Earlier-session mounts appear under here; none unless a test makes them.
    export AGENT_SANDBOX_MOUNT_ROOT="$BATS_TEST_TMPDIR/mounts"
    stage="$BATS_TEST_TMPDIR/stage"
    cp -r "$REPO_ROOT/sandbox" "$stage"
    mkdir -p "$HOME/.claude" "$BATS_TEST_TMPDIR/bin" "$stage/history"
    # sbx cp leaves the staging folder owned by root: setup mustn't need to write there.
    chmod a-w "$stage"
    # Stand-in for `claude update`.
    printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/claude"
    chmod +x "$BATS_TEST_TMPDIR/bin/claude"
    # Chromium, ShellCheck, Python 3, PowerShell, prek and its pre-commit link already present, so the background install is skipped.
    for t in chromium shellcheck python3 pwsh prek pre-commit; do printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/$t"; chmod +x "$BATS_TEST_TMPDIR/bin/$t"; done
    # Stand-in for `gh api user`: id, login and name, as the --jq in setup prints them.
    printf '#!/bin/sh\nprintf "123\\tocto\\tOcto Cat\\n"\n' > "$BATS_TEST_TMPDIR/bin/gh"
    chmod +x "$BATS_TEST_TMPDIR/bin/gh"
    # The fake opencode CLI, logging to $FAKE_TOOLS_DIR/calls.
    export FAKE_TOOLS_DIR="$BATS_TEST_TMPDIR/tools"
    mkdir -p "$FAKE_TOOLS_DIR"
    ln -s "$REPO_ROOT/tests/fake-tools/opencode" "$BATS_TEST_TMPDIR/bin/opencode"
    # Stand-in for curl: serves $FAKE_TOOLS_DIR/web/<host>/<path> (none to start with, so every
    # fetch fails as if offline), and fails for a host listed in $FAKE_TOOLS_DIR/down.
    cat > "$BATS_TEST_TMPDIR/bin/curl" <<'SH'
#!/bin/sh
out="" url=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift ;;
        -H|--max-time) shift ;;
        http*) url=$1 ;;
    esac
    shift
done
echo "curl [$url]" >> "$FAKE_TOOLS_DIR/calls"
path="${url#*://}"
grep -qx "${path%%/*}" "$FAKE_TOOLS_DIR/down" 2>/dev/null && exit 6
[ -f "$FAKE_TOOLS_DIR/web/$path" ] || exit 22
if [ -n "$out" ]; then cp "$FAKE_TOOLS_DIR/web/$path" "$out"; else cat "$FAKE_TOOLS_DIR/web/$path"; fi
SH
    chmod +x "$BATS_TEST_TMPDIR/bin/curl"
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    echo '{"model":"keep-me","effortLevel":"high","permissions":{"defaultMode":"bypassPermissions"}}' > "$HOME/.claude/settings.json"
}

teardown() { chmod -R u+w "$stage"; }

setting() { jq -r "$1" "$HOME/.claude/settings.json"; }
# setup.sh --agent claude, with Claude's settings as the wrapper passes them, in the order
# <model> <effort> <permission mode>: each - (not set), = (set but empty) or =value.
run_setup() {
    bash "$stage/setup.sh" --agent claude "AGENT_SANDBOX_CLAUDE_MODEL$1" "AGENT_SANDBOX_CLAUDE_EFFORT$2" \
        "AGENT_SANDBOX_CLAUDE_PERMISSION_MODE$3"
}

@test "sets model, effort and permission mode" {
    run_setup =sonnet =low =plan 2>/dev/null
    [ "$(setting .model)" = sonnet ]
    [ "$(setting .effortLevel)" = low ]
    [ "$(setting .permissions.defaultMode)" = plan ]
}

@test "set-but-empty or 'unset' leaves a setting as the sandbox has it" {
    run_setup =unset = =unset 2>/dev/null
    [ "$(setting .model)" = keep-me ]
    [ "$(setting .effortLevel)" = high ]
    [ "$(setting .permissions.defaultMode)" = bypassPermissions ]
}

@test "'default' is a real permission mode, not 'leave as is'" {
    run_setup = = =default 2>/dev/null
    [ "$(setting .permissions.defaultMode)" = default ]
}

@test "drops the image's second copy of the shell-completions warning" {
    cat > "$HOME/.claude/CLAUDE.md" <<'MD'
<!-- sbx:guidance start -->
## Critical: Shell Completions Must NOT Be in the Persistent Environment File
first copy
## Environment Persistence
kept
### Shell Completions Must NOT Be in CLAUDE_ENV_FILE
second copy
#### WRONG - Will Break Bash
```bash
# DO NOT ADD THESE
```
dropped too
<!-- sbx:guidance end -->
MD
    run_setup = = = 2>/dev/null
    run cat "$HOME/.claude/CLAUDE.md"
    [[ "$output" == *"first copy"* ]]
    [[ "$output" == *"kept"* ]]
    [[ "$output" != *"second copy"* ]]
    [[ "$output" != *"dropped too"* ]]
    [[ "$output" == *"<!-- sbx:guidance end -->"* ]]
}

@test "moves rarely needed guidance sections to sbx-reference.md behind a pointer" {
    cat > "$HOME/.claude/CLAUDE.md" <<'MD'
<!-- sbx:guidance start -->
## Environment Persistence
first env
## Network access
net body
```bash
## not a heading
```
## Installing Packages
kept packages
## Environment Persistence
second env
<!-- sbx:guidance end -->
MD
    run_setup = = = 2>/dev/null
    run cat "$HOME/.claude/CLAUDE.md"
    [[ "$output" == *"first env"* ]]
    [[ "$output" == *"kept packages"* ]]
    [[ "$output" != *"net body"* ]]
    [[ "$output" != *"second env"* ]]
    [[ "$output" == *"- **Network access**: "* ]]
    [[ "$output" != *"Git Authentication"* ]]
    run cat "$HOME/.claude/sbx-reference.md"
    [[ "$output" == *"net body"* ]]
    [[ "$output" == *"## not a heading"* ]]
    [[ "$output" == *"second env"* ]]
    # A second run changes nothing.
    cp "$HOME/.claude/CLAUDE.md" "$BATS_TEST_TMPDIR/once"
    # Not sed -i, whose argument differs on macOS.
    sed '/^# Earlier Claude sessions$/,$d; /^# Working in this sandbox$/,$d' "$HOME/.claude/CLAUDE.md" > "$BATS_TEST_TMPDIR/md" &&
        mv "$BATS_TEST_TMPDIR/md" "$HOME/.claude/CLAUDE.md"
    run_setup = = = 2>/dev/null
    [ "$(grep -c '^## Sandbox reference$' "$HOME/.claude/CLAUDE.md")" = 1 ]
}

@test "keeps the CLAUDE_ENV_FILE warning when it's the only copy" {
    printf '%s\n' '### Shell Completions Must NOT Be in CLAUDE_ENV_FILE' 'only copy' > "$HOME/.claude/CLAUDE.md"
    run_setup = = = 2>/dev/null
    grep -q 'only copy' "$HOME/.claude/CLAUDE.md"
}

# Stands in for sudo (logging each command), apt-cache and curl; $1 is the step that fails, if any:
# chromium (the apt install of Chromium, ShellCheck and Python 3), powershell or prek (the release download).
stub_installer() {
    # setup.sh runs only inside the (Linux) sandbox.
    [ "$(uname -s)" = Linux ] || skip "Linux only"
    rm "$BATS_TEST_TMPDIR/bin/chromium" "$BATS_TEST_TMPDIR/bin/shellcheck" "$BATS_TEST_TMPDIR/bin/python3" "$BATS_TEST_TMPDIR/bin/pwsh" "$BATS_TEST_TMPDIR/bin/prek" "$BATS_TEST_TMPDIR/bin/pre-commit"
    # A PATH holding only what the script needs, so a real chromium, shellcheck, python3, pwsh, prek or pre-commit here is hidden.
    local sys="$BATS_TEST_TMPDIR/sys" cmd
    mkdir -p "$sys"
    for cmd in bash sh awk cat chmod cp dirname env grep jq mkdir mv rm sed seq sleep sort tail tee timeout uname; do
        ln -s "$(command -v "$cmd")" "$sys/$cmd"
    done
    PATH="$BATS_TEST_TMPDIR/bin:$sys"
    local fail="${1:-none}"
    cat > "$BATS_TEST_TMPDIR/bin/sudo" <<SH
#!/bin/sh
echo "\$*" >> "$BATS_TEST_TMPDIR/sudo.log"
case "\$*" in *"apt-get install"*" $fail"*) exit 1 ;; esac
exit 0
SH
    printf '#!/bin/sh\nprintf "libicu-dev\\nlibicu74\\nlibicu76\\n"\n' > "$BATS_TEST_TMPDIR/bin/apt-cache"
    cat > "$BATS_TEST_TMPDIR/bin/curl" <<SH
#!/bin/sh
echo "\$*" >> "$BATS_TEST_TMPDIR/curl.log"
case "\$*" in
    *-fsSI*) echo "location: https://github.com/PowerShell/PowerShell/releases/tag/v7.7.0" ;;
    *PowerShell*) [ "$fail" != powershell ] ;;
    *prek*) [ "$fail" != prek ] ;;
esac
SH
    chmod +x "$BATS_TEST_TMPDIR/bin/sudo" "$BATS_TEST_TMPDIR/bin/apt-cache" "$BATS_TEST_TMPDIR/bin/curl"
}

tools_result() { tail -n 1 "$HOME/.cache/agent-sandbox/tools.log"; }

@test "installs Chromium, ShellCheck, PowerShell and prek before returning" {
    stub_installer
    run run_setup = = =
    [ "$(tools_result)" = "exit status 0" ]
    [[ "$output" != *WARNING* ]]
    grep -q '^apt-get update$' "$BATS_TEST_TMPDIR/sudo.log"
    grep -q 'install -y --no-install-recommends -o DPkg::Lock::Timeout=300 chromium shellcheck python3 libicu76$' "$BATS_TEST_TMPDIR/sudo.log"
    grep -q 'releases/download/v7.7.0/powershell-7.7.0-linux-' "$BATS_TEST_TMPDIR/curl.log"
    grep -q '^ln -sf /opt/microsoft/powershell/7/pwsh /usr/bin/pwsh$' "$BATS_TEST_TMPDIR/sudo.log"
    grep -q 'j178/prek/releases/latest/download/prek-[a-z0-9_]*-unknown-linux-gnu.tar.gz$' "$BATS_TEST_TMPDIR/curl.log"
    grep -q '^tar -xzf .*/prek.tar.gz -C /usr/local/bin --strip-components=1 --no-same-owner prek-[a-z0-9_]*-unknown-linux-gnu/prek$' "$BATS_TEST_TMPDIR/sudo.log"
    grep -q '^ln -sf /usr/local/bin/prek /usr/local/bin/pre-commit$' "$BATS_TEST_TMPDIR/sudo.log"
}

@test "a failed prek download still installs the rest and warns" {
    stub_installer prek
    run run_setup = = =
    [[ "$output" == *"WARNING: failed to install: prek"* ]]
    grep -q 'chromium shellcheck python3 libicu76$' "$BATS_TEST_TMPDIR/sudo.log"
    grep -q '/usr/bin/pwsh$' "$BATS_TEST_TMPDIR/sudo.log"
}

@test "a failed PowerShell download still installs Chromium and warns how to retry" {
    stub_installer powershell
    run run_setup = = =
    [[ "$output" == *"WARNING: failed to install: powershell"*"To retry: bash $stage/setup.sh --install-tools"* ]]
    grep -q 'chromium shellcheck python3 libicu76$' "$BATS_TEST_TMPDIR/sudo.log"
}

@test "a failed Chromium install still installs PowerShell and warns" {
    stub_installer chromium
    run run_setup = = =
    [[ "$output" == *"WARNING: failed to install: chromium"* ]]
    grep -q '/usr/bin/pwsh$' "$BATS_TEST_TMPDIR/sudo.log"
}

@test "retries apt-get update while another apt holds the lock" {
    stub_installer
    # The first two updates fail, as when the sandbox's own startup apt-get holds the lock.
    printf '#!/bin/sh\nn=$(cat "%s/n" 2>/dev/null || echo 0); echo $((n+1)) > "%s/n"; [ "$n" -ge 2 ]\n' \
        "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/apt-get-real"
    sed -i 's|^exit 0$|case "$*" in "apt-get update") exec sh '"$BATS_TEST_TMPDIR"'/apt-get-real ;; esac; exit 0|' "$BATS_TEST_TMPDIR/bin/sudo"
    printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/sleep"; chmod +x "$BATS_TEST_TMPDIR/bin/sleep"
    run run_setup = = =
    [ "$(tools_result)" = "exit status 0" ]
    [ "$(grep -c '^apt-get update$' "$BATS_TEST_TMPDIR/sudo.log")" = 3 ]
}

@test "skips the install when all are already there" {
    run_setup = = = 2>/dev/null
    [ ! -e "$HOME/.cache/agent-sandbox/tools.log" ]
}

@test "not set: the defaults, opus, medium and auto" {
    run_setup - - - 2>/dev/null
    [ "$(setting .model)" = opus ]
    [ "$(setting .effortLevel)" = medium ]
    [ "$(setting .permissions.defaultMode)" = auto ]
}

@test "turns on Code Mode and keeps other env settings" {
    echo '{"env":{"KEEP":"x"}}' > "$HOME/.claude/settings.json"
    run_setup = = = 2>/dev/null
    [ "$(setting .env.CLAUDE_CODE_EXPERIMENTAL_CODE_MODE)" = 1 ]
    [ "$(setting .env.KEEP)" = x ]
}

@test "a setting in an unknown form fails setup instead of being guessed at" {
    run bash "$stage/setup.sh" --agent claude sonnet
    [ "$status" -ne 0 ]
    [[ "$output" == *"bad setting 'sonnet'"* ]]
    [ "$(setting .model)" = keep-me ]
}

@test "settings come by name, in any order; one not passed counts as not set" {
    bash "$stage/setup.sh" --agent claude AGENT_SANDBOX_CLAUDE_PERMISSION_MODE=plan AGENT_SANDBOX_CLAUDE_MODEL= 2>/dev/null
    [ "$(setting .model)" = keep-me ]
    [ "$(setting .effortLevel)" = medium ]
    [ "$(setting .permissions.defaultMode)" = plan ]
}

@test "without --agent, or with an unknown one, setup fails and prepares nothing" {
    run bash "$stage/setup.sh" =sonnet = =
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: bash setup.sh --agent <id>"* ]]
    run bash "$stage/setup.sh" --agent nobody
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown agent 'nobody'"* ]]
    [ "$(setting .model)" = keep-me ]
    [ ! -e "$HOME/.claude/CLAUDE.md" ]
}

# ---- Close: setup.sh --agent <id> --save writes the agent's history to the staging out/ ------

# sudo here can write anywhere, as root can in the sandbox: it unlocks the staging folder first.
fake_sudo() {
    printf '#!/bin/sh
chmod u+w "%s"
exec "$@"
' "$stage" > "$BATS_TEST_TMPDIR/bin/sudo"
    chmod +x "$BATS_TEST_TMPDIR/bin/sudo"
}

@test "--save writes Claude's sessions and prompt history to out/, without lost+found" {
    fake_sudo
    mkdir -p "$HOME/.claude/projects/p" "$HOME/.claude/projects/lost+found"
    echo s1 > "$HOME/.claude/projects/p/s1.jsonl"
    echo '{"display":"hi"}' > "$HOME/.claude/history.jsonl"
    # lost+found, from the volume behind projects/, is root's: the agent can't read it.
    chmod 000 "$HOME/.claude/projects/lost+found"
    run bash "$stage/setup.sh" --agent claude --save
    chmod 755 "$HOME/.claude/projects/lost+found"
    [ "$status" -eq 0 ]
    [ "$(cat "$stage/out/projects/p/s1.jsonl")" = s1 ]
    [ "$(cat "$stage/out/history.jsonl")" = '{"display":"hi"}' ]
    [ ! -e "$stage/out/projects/lost+found" ]
}

@test "--save before the first prompt: sessions only, no history.jsonl" {
    fake_sudo
    mkdir -p "$HOME/.claude/projects"
    bash "$stage/setup.sh" --agent claude --save
    [ -d "$stage/out/projects" ]
    [ ! -e "$stage/out/history.jsonl" ]
}

@test "--save fails when Claude has no projects folder, so the wrapper keeps the sandbox" {
    fake_sudo
    run bash "$stage/setup.sh" --agent claude --save
    [ "$status" -ne 0 ]
    [[ "$output" == *"couldn't save"* ]]
}

@test "--save run again starts from an empty out/" {
    fake_sudo
    mkdir -p "$HOME/.claude/projects/p"
    echo s1 > "$HOME/.claude/projects/p/s1.jsonl"
    bash "$stage/setup.sh" --agent claude --save
    rm "$HOME/.claude/projects/p/s1.jsonl"
    bash "$stage/setup.sh" --agent claude --save
    [ ! -e "$stage/out/projects/p/s1.jsonl" ]
}

# ---- Launch: launch.sh --agent <id> [args...] runs the agent ---------------------------------

@test "launch.sh runs claude with the user's arguments unchanged" {
    printf '#!/bin/sh
for a; do echo "[$a]"; done
' > "$BATS_TEST_TMPDIR/bin/claude"
    run bash "$stage/launch.sh" --agent claude --resume "two words" ''
    [ "$status" -eq 0 ]
    [ "$output" = $'[--resume]\n[two words]\n[]' ]
}

@test "launch.sh passes on the agent's exit status, and refuses an unknown agent" {
    printf '#!/bin/sh
exit 3
' > "$BATS_TEST_TMPDIR/bin/claude"
    run bash "$stage/launch.sh" --agent claude
    [ "$status" -eq 3 ]
    run bash "$stage/launch.sh" --agent nobody
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown agent 'nobody'"* ]]
}

@test "restores the project's sessions and prompt history" {
    mkdir -p "$stage/history/projects/p"
    echo s1 > "$stage/history/projects/p/s1.jsonl"
    echo '{"display":"hi"}' > "$stage/history/history.jsonl"
    run_setup = = = 2>/dev/null
    [ "$(cat "$HOME/.claude/projects/p/s1.jsonl")" = s1 ]
    [ "$(cat "$HOME/.claude/history.jsonl")" = '{"display":"hi"}' ]
}

@test "always creates projects/, even with no history yet" {
    chmod u+w "$stage"; rm -rf "$stage/history"; chmod a-w "$stage"
    run_setup = = = 2>/dev/null
    [ -d "$HOME/.claude/projects" ]
}

@test "fails if the history can't be restored" {
    mkdir -p "$stage/history/projects"
    echo s > "$stage/history/projects/s.jsonl"
    chmod 000 "$stage/history/projects/s.jsonl"
    [ "$(id -u)" != 0 ] || skip "root can read anything"
    run run_setup = = =
    chmod 644 "$stage/history/projects/s.jsonl"
    [ "$status" -ne 0 ]
    [[ "$output" == *"couldn't restore session history"* ]]
}

@test "installs the status line and points settings at it" {
    run_setup = = = 2>/dev/null
    cmp "$REPO_ROOT/sandbox/statusline.sh" "$HOME/.claude/statusline.sh"
    [ "$(setting .statusLine.command)" = "bash $HOME/.claude/statusline.sh" ]
}

@test "tells Claude about whichever earlier-session mounts exist" {
    mkdir -p "$AGENT_SANDBOX_MOUNT_ROOT/agent-sandbox-history"
    run_setup = = = 2>/dev/null
    grep -q '^# Earlier Claude sessions$' "$HOME/.claude/CLAUDE.md"
    # One folder per agent, then per project.
    grep -q "$AGENT_SANDBOX_MOUNT_ROOT/agent-sandbox-history/claude/<project>/projects/" "$HOME/.claude/CLAUDE.md"
    grep -q "$AGENT_SANDBOX_MOUNT_ROOT/agent-sandbox-history/<agent>/" "$HOME/.claude/CLAUDE.md"
    ! grep -q 'claude-history-host' "$HOME/.claude/CLAUDE.md"
}

@test "no earlier-session mounts: no note" {
    run_setup = = = 2>/dev/null
    ! grep -qs 'Earlier Claude sessions' "$HOME/.claude/CLAUDE.md"
}

@test "tells Claude the rules for working in the sandbox" {
    run_setup = = = 2>/dev/null
    grep -q '^# Working in this sandbox$' "$HOME/.claude/CLAUDE.md"
    grep -q 'never copy an author or email from `git log`' "$HOME/.claude/CLAUDE.md"
    grep -q 'Stop background tasks with TaskStop, or kill by PID' "$HOME/.claude/CLAUDE.md"
    grep -q '^- A hook blocks `rm -r` on the project folder' "$HOME/.claude/CLAUDE.md"
}

@test "commits as the GitHub account's noreply address" {
    run_setup = = = 2>/dev/null
    [ "$(git config --global user.name)" = "Octo Cat" ]
    [ "$(git config --global user.email)" = "123+octo@users.noreply.github.com" ]
}

@test "leaves a git identity that is already set" {
    git config --global user.name "Someone"
    git config --global user.email "someone@example.com"
    run_setup = = = 2>/dev/null
    [ "$(git config --global user.email)" = "someone@example.com" ]
}

@test "no GitHub account: setup still succeeds, and warns how to set the identity" {
    printf '#!/bin/sh\nexit 1\n' > "$BATS_TEST_TMPDIR/bin/gh"
    run run_setup = = =
    [ "$status" -eq 0 ]
    [[ "$output" == *"git has no identity"* ]]
    [ -z "$(git config --global user.email)" ]
}

@test "ignores sbx's shim-start.lock in every repo, after the image's own global ignores" {
    printf '# >>> sbx host ignore\n# <<< sbx host ignore\n.sbx' > "$HOME/.gitignore_template"
    git config --global core.excludesFile '~/.gitignore_template'
    run_setup = = = 2>/dev/null
    [ "$(cat "$HOME/.gitignore_template")" = $'# >>> sbx host ignore\n# <<< sbx host ignore\n.sbx\n/shim-start.lock' ]
    git init -q "$BATS_TEST_TMPDIR/repo"
    touch "$BATS_TEST_TMPDIR/repo/shim-start.lock"
    [ -z "$(git -C "$BATS_TEST_TMPDIR/repo" status --porcelain)" ]

    run_setup = = = 2>/dev/null
    [ "$(grep -c shim-start.lock "$HOME/.gitignore_template")" -eq 1 ]
}

@test "no global ignore file set: uses git's default one" {
    run_setup = = = 2>/dev/null
    [ "$(cat "$HOME/.config/git/ignore")" = /shim-start.lock ]
}

@test "installs the rm guard hook, after hooks already there, once on a rerun" {
    echo '{"hooks":{"PreToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"other"}]}]}}' > "$HOME/.claude/settings.json"
    run_setup = = = 2>/dev/null
    run_setup = = = 2>/dev/null
    [ -f "$HOME/.claude/guard-rm.py" ]
    [ "$(setting '.hooks.PreToolUse | length')" = 2 ]
    [ "$(setting '.hooks.PreToolUse[0].hooks[0].command')" = other ]
    [ "$(setting '.hooks.PreToolUse[1].matcher')" = Bash ]
    [ "$(setting '.hooks.PreToolUse[1].hooks[0].command')" = "python3 $HOME/.claude/guard-rm.py" ]
}

# ---- OpenCode -----------------------------------------------------------------------------

oc="$BATS_TEST_TMPDIR/home/.config/opencode"
# The kit's own ~/.config/opencode/AGENTS.md: sbx's guidance block, then an OpenCode note.
kit_agents_md() {
    mkdir -p "$oc"
    cat > "$oc/AGENTS.md" <<'MD'
<!-- sbx:guidance start -->
## Critical: Shell Completions Must NOT Be in the Persistent Environment File
first copy
## Environment Persistence
first env
## Network access
net body
### Shell Completions Must NOT Be in CLAUDE_ENV_FILE
second copy
## Environment Persistence
second env
<!-- sbx:guidance end -->
# OpenCode
kit note
MD
}
# The "# Working in this sandbox" section of a guidance file, to its end.
rules_of() { sed -n '/^# Working in this sandbox$/,$p' "$1"; }
# The same, without the lines that differ by agent: background tasks and the rm guard.
shared_rules_of() { rules_of "$1" | grep -v -e 'pkill -f' -e '`rm -r`'; }

@test "launch.sh runs opencode with the user's arguments unchanged" {
    run bash "$stage/launch.sh" --agent opencode -s "ses 1" ''
    [ "$status" -eq 0 ]
    [ "$(cat "$FAKE_TOOLS_DIR/calls")" = 'opencode [-s] [ses 1] []' ]
}

@test "OpenCode prepare runs the shared steps and leaves Claude's files alone" {
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [ "$(git config --global user.email)" = "123+octo@users.noreply.github.com" ]
    [ "$(cat "$HOME/.config/git/ignore")" = /shim-start.lock ]
    [ ! -e "$HOME/.claude/CLAUDE.md" ]
    [ "$(setting .model)" = keep-me ]
}

@test "OpenCode prepare installs Python where the kit lacks it" {
    stub_installer
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [ "$(tools_result)" = "exit status 0" ]
    grep -q 'chromium shellcheck python3 libicu76$' "$BATS_TEST_TMPDIR/sudo.log"
}

@test "OpenCode's guidance goes into its AGENTS.md, cut down like Claude's" {
    kit_agents_md
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    run cat "$oc/AGENTS.md"
    [[ "$output" == *"first copy"*"first env"* ]]
    [[ "$output" != *"second copy"* ]]
    [[ "$output" != *"net body"* ]]
    [[ "$output" != *"second env"* ]]
    [[ "$output" == *'Moved to `~/.config/opencode/sbx-reference.md`.'* ]]
    [[ "$output" == *"- **Network access**: "*"<!-- sbx:guidance end -->"*"kit note"*"# Working in this sandbox"* ]]
    run cat "$oc/sbx-reference.md"
    [[ "$output" == *"net body"*"second env"* ]]
    [ ! -e "$HOME/.claude/sbx-reference.md" ]
}

@test "OpenCode gets Claude's sandbox rules, with its own rm guard and no TaskStop" {
    kit_agents_md
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    run_setup = = = 2>/dev/null
    [ -n "$(shared_rules_of "$oc/AGENTS.md")" ]
    [ "$(shared_rules_of "$oc/AGENTS.md")" = "$(shared_rules_of "$HOME/.claude/CLAUDE.md")" ]
    rules_of "$oc/AGENTS.md" | grep -q '^- A plugin blocks `rm -r` on the project folder.*! rm -rf <path>'
    rules_of "$oc/AGENTS.md" | grep -q 'Kill background tasks by PID'
    [ -z "$(rules_of "$oc/AGENTS.md" | grep TaskStop)" ]
}

@test "OpenCode's guidance is written even when the kit has no AGENTS.md" {
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    grep -q '^# Working in this sandbox$' "$oc/AGENTS.md"
}

@test "tells OpenCode about the earlier-session mounts, both agents' layouts" {
    mkdir -p "$AGENT_SANDBOX_MOUNT_ROOT/agent-sandbox-history" "$AGENT_SANDBOX_MOUNT_ROOT/claude-history-host"
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    local h="$AGENT_SANDBOX_MOUNT_ROOT/agent-sandbox-history"
    grep -q '^# Earlier sessions$' "$oc/AGENTS.md"
    grep -qF "$h/opencode/<project>/<session-id>.json\`" "$oc/AGENTS.md"
    grep -qF "$h/claude/<project>/projects/<encoded-path>/<session-id>.jsonl" "$oc/AGENTS.md"
    grep -qF "$h/<agent>/" "$oc/AGENTS.md"
    grep -qF "$AGENT_SANDBOX_MOUNT_ROOT/claude-history-host/<encoded-path>/<session-id>.jsonl" "$oc/AGENTS.md"
    grep -qF 'opencode -s <id>' "$oc/AGENTS.md"
    ! grep -q 'claude --resume' "$oc/AGENTS.md"
}

@test "no earlier-session mounts: no note for OpenCode" {
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    ! grep -q 'Earlier sessions' "$oc/AGENTS.md"
}

@test "OpenCode prepare places the rm guard plugin, with guard-rm.py and the project folder it guards beside its folder" {
    mkdir -p "$BATS_TEST_TMPDIR/project"
    cd "$BATS_TEST_TMPDIR/project"
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    cmp "$REPO_ROOT/sandbox/guard-rm.ts" "$oc/plugins/guard-rm.ts"
    cmp "$REPO_ROOT/sandbox/guard-rm.py" "$oc/guard-rm.py"
    # sbx exec starts setup in the project's mount, as it starts OpenCode.
    [ "$(cat "$oc/agent-sandbox-project")" = "$BATS_TEST_TMPDIR/project" ]
}

@test "OpenCode's permission mode auto, or not set, places the approval plugin" {
    for mode in - =auto; do
        rm -rf "$oc/plugins"
        bash "$stage/setup.sh" --agent opencode "AGENT_SANDBOX_OPENCODE_PERMISSION_MODE$mode" 2>/dev/null
        cmp "$REPO_ROOT/sandbox/approval-judge.ts" "$oc/plugins/approval-judge.ts"
    done
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    cmp "$REPO_ROOT/sandbox/approval-judge.ts" "$oc/plugins/approval-judge.ts"
}

@test "OpenCode's permission mode allow, empty or unset leaves the kit's allow-all" {
    for mode in =allow = =unset; do
        mkdir -p "$oc/plugins"
        cp "$REPO_ROOT/sandbox/approval-judge.ts" "$oc/plugins/approval-judge.ts"
        bash "$stage/setup.sh" --agent opencode "AGENT_SANDBOX_OPENCODE_PERMISSION_MODE$mode" 2>/dev/null
        [ ! -e "$oc/plugins/approval-judge.ts" ]
        [ -f "$oc/plugins/guard-rm.ts" ]
    done
}

@test "an unknown OpenCode permission mode warns and keeps the approval plugin" {
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OPENCODE_PERMISSION_MODE=ask
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: AGENT_SANDBOX_OPENCODE_PERMISSION_MODE=ask"*"auto"*"allow"* ]]
    cmp "$REPO_ROOT/sandbox/approval-judge.ts" "$oc/plugins/approval-judge.ts"
}

@test "OpenCode prepare places the plan-usage plugin as a folder of its own" {
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    diff -r "$REPO_ROOT/sandbox/plan-usage" "$oc/plugins/plan-usage"
}

@test "Claude prepare places no OpenCode plugin" {
    run_setup = = = 2>/dev/null
    [ ! -e "$oc/plugins" ]
    [ ! -e "$oc/guard-rm.py" ]
}

# A stored OpenCode session $1 (an exported session file in the staged history), last updated at $2.
stored_session() {
    chmod u+w "$stage/history"
    printf '{"info":{"id":"%s","time":{"updated":%s}},"messages":[]}\n' "$1" "$2" > "$stage/history/$1.json"
}
# The sessions `opencode session list` reports: pairs of id and updated.
sessions() {
    local json="" sep=""
    while [ $# -gt 0 ]; do json="$json$sep{\"id\":\"$1\",\"updated\":$2}"; sep=,; shift 2; done
    echo "[$json]" > "$FAKE_TOOLS_DIR/sessions.json"
}
calls_of() { grep -F "opencode [session] [$1]" "$FAKE_TOOLS_DIR/calls" 2>/dev/null || true; }

@test "OpenCode prepare imports the stored sessions into the project, oldest first" {
    stored_session ses_b 300; stored_session ses_a 100; stored_session ses_c 200
    mkdir -p "$BATS_TEST_TMPDIR/project"; cd "$BATS_TEST_TMPDIR/project"
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    local p="$BATS_TEST_TMPDIR/project"
    [ "$(calls_of import)" = "opencode [session] [import] [$stage/history/ses_a.json] [--directory] [$p]
opencode [session] [import] [$stage/history/ses_c.json] [--directory] [$p]
opencode [session] [import] [$stage/history/ses_b.json] [--directory] [$p]" ]
}

@test "OpenCode prepare with an empty store imports nothing" {
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [ -z "$(calls_of import)" ]
}

@test "OpenCode prepare fails if a session can't be imported" {
    stored_session ses_a 100
    echo 1 > "$FAKE_TOOLS_DIR/opencode-exit"
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -ne 0 ]
    [[ "$output" == *"couldn't restore"* ]]
}

@test "--save for OpenCode with no sessions writes nothing and succeeds, so close deletes the sandbox" {
    fake_sudo
    run bash "$stage/setup.sh" --agent opencode --save
    [ "$status" -eq 0 ]
    [ -d "$stage/out" ]
    [ -z "$(ls -A "$stage/out")" ]
}

# ---- OpenCode providers and default model ---------------------------------------------------

# `opencode auth list` in the kit, as host check #103 printed it: env stand-ins for six
# providers, and OAuth OpenCode stores itself for OpenAI and GitHub Copilot.
kit_auth_list() {
    cat > "$FAKE_TOOLS_DIR/auth-list" <<'TXT'
Anthropic       ANTHROPIC_API_KEY           environment
GitHub Copilot  OAuth                       stored
Google          GOOGLE_GENERATIVE_AI_API_KEYenvironment
Groq            GROQ_API_KEY                environment
OpenAI          OAuth                       stored
OpenAI          OPENAI_API_KEY              environment
OpenRouter      OPENROUTER_API_KEY          environment
xAI             XAI_API_KEY                 environment
TXT
}
# What `opencode models` lists: $@, one per line.
models() { printf '%s\n' "$@" > "$FAKE_TOOLS_DIR/models"; }
disabled() { jq -r '.disabled_providers // [] | sort | join(" ")' "$oc/opencode.json"; }
model() { jq -r '.model // "none"' "$oc/opencode.json"; }
# setup.sh --agent opencode in a project folder, with the wrapper's SBX_SECRETS as $1 (- for not
# passed: sbx secret ls failed), then any other arguments.
run_providers() {
    local secrets="$1"; shift
    mkdir -p "$BATS_TEST_TMPDIR/project"
    cd "$BATS_TEST_TMPDIR/project"
    if [ "$secrets" = - ]; then
        bash "$stage/setup.sh" --agent opencode "$@"
    else
        bash "$stage/setup.sh" --agent opencode "SBX_SECRETS=$secrets" "$@"
    fi
}

@test "OpenCode: providers whose only key is the kit's stand-in are disabled; an Anthropic OAuth secret doesn't count" {
    kit_opencode_json
    kit_auth_list
    # The host's secrets in host check #103.
    run run_providers github,anthropic:oauth,openai:oauth
    [ "$status" -eq 0 ]
    [ "$(disabled)" = "anthropic google groq openrouter xai" ]
    # The kit's own settings stay.
    [ "$(jq -r .provider.kit.name "$oc/opencode.json")" = Kit ]
}

@test "OpenCode: a provider with a stored key stays, and so does one OpenCode holds its own login for" {
    kit_auth_list
    run run_providers anthropic,groq
    [ "$status" -eq 0 ]
    # openai has no secret, but OpenCode stores an OAuth login for it.
    [ "$(disabled)" = "google openrouter xai" ]
}

@test "OpenCode: providers the user's own config uses are never disabled, and its disabled list is kept" {
    kit_auth_list
    mkdir -p "$oc" "$BATS_TEST_TMPDIR/project/.opencode"
    echo '{"disabled_providers":["mistral"]}' > "$oc/opencode.json"
    echo '{"provider":{"xai":{"options":{}}},"small_model":"groq/allam-2-7b"}' > "$BATS_TEST_TMPDIR/project/opencode.json"
    echo '{"model":"google/gemini-2.5-flash"}' > "$BATS_TEST_TMPDIR/project/.opencode/opencode.json"
    run run_providers ""
    [ "$status" -eq 0 ]
    [ "$(disabled)" = "anthropic mistral openrouter" ]
    [ "$(model)" = none ]
}

@test "OpenCode: when sbx couldn't list the secrets, no provider is disabled" {
    kit_opencode_json
    kit_auth_list
    run run_providers -
    [ "$status" -eq 0 ]
    [ "$(disabled)" = "" ]
}

@test "OpenCode: AGENT_SANDBOX_OPENCODE_MODEL is the default model; set but empty or 'unset' leaves the sandbox's" {
    kit_opencode_json
    models opencode/deepseek-v4.1-flash-free
    run_providers "" AGENT_SANDBOX_OPENCODE_MODEL=xai/grok-4 2>/dev/null
    [ "$(model)" = xai/grok-4 ]
    for s in = =unset; do
        kit_opencode_json
        run_providers "" "AGENT_SANDBOX_OPENCODE_MODEL$s" 2>/dev/null
        [ "$(model)" = none ]
    done
}

@test "OpenCode: not set, the default model is an OpenAI one when openai has a secret, else a free opencode one" {
    kit_auth_list
    models anthropic/claude-sonnet-5-5 openai/gpt-5.6-luna-fast openai/gpt-5.6-luna opencode/big-pickle opencode/deepseek-v4.1-flash-free
    run_providers openai:oauth AGENT_SANDBOX_OPENCODE_MODEL- 2>/dev/null
    [ "$(model)" = openai/gpt-5.6-luna ]
    # Without that one listed, the first OpenAI model.
    models openai/gpt-5.6-luna-fast opencode/deepseek-v4.1-flash-free
    run_providers openai 2>/dev/null
    [ "$(model)" = openai/gpt-5.6-luna-fast ]
    # No openai secret: a free model, which needs no sign-in.
    rm "$oc/opencode.json"
    models openai/gpt-5.6-luna opencode/big-pickle opencode/deepseek-v4.1-flash-free
    run_providers anthropic:oauth 2>/dev/null
    [ "$(model)" = opencode/deepseek-v4.1-flash-free ]
}

@test "OpenCode: with no model it can pick, the default is left as it was" {
    kit_opencode_json
    models anthropic/claude-sonnet-5-5
    run_providers "" 2>/dev/null
    [ "$(model)" = none ]
}

# --- Claude subscription in OpenCode --------------------------------------------------------

sub_bin="$BATS_TEST_TMPDIR/usr-local-bin"
# A fake claude, as the cached binary: `auth status` says claude.ai only with a saved login and no
# API key in its environment (the kit sets one, which wins, as docs/sbx-cli.md shows); `update`
# logs itself. $1 is what --version prints.
cached_claude() {
    chmod u+w "$stage"
    mkdir -p "$stage/claude-subscription"
    cat > "$stage/claude-subscription/claude" <<SH
#!/bin/sh
case "\$1 \${2:-}" in
    "auth status")
        if [ -n "\${ANTHROPIC_API_KEY:-}" ]; then m=api_key
        elif [ -f "\$HOME/.claude/.credentials.json" ]; then m=claude.ai
        else m=none; fi
        printf '{\n  "loggedIn": true,\n  "authMethod": "%s"\n}\n' "\$m" ;;
    "update "*) echo "claude update" >> "\$FAKE_TOOLS_DIR/calls" ;;
    "--version "*) echo "${1:-2.1.337} (Claude Code)" ;;
esac
SH
    chmod 755 "$stage/claude-subscription/claude"
    chmod a-w "$stage"
}
# A credentials file whose tokens expire $1 seconds from now (negative: already expired), with
# $2 as the access token.
credentials() {
    local t=$(( ($(date +%s) + $1) * 1000 ))
    printf '{"claudeAiOauth":{"accessToken":"%s","refreshToken":"r","expiresAt":%s,"refreshTokenExpiresAt":%s,"scopes":[]}}\n' "$2" "$t" "$t"
}
saved_login() {
    chmod u+w "$stage"
    mkdir -p "$stage/claude-subscription"
    credentials "$1" "$2" > "$stage/claude-subscription/.credentials.json"
    chmod a-w "$stage"
}
# setup.sh --agent opencode with the subscription setting as given (- for not set).
run_opencode() {
    AGENT_SANDBOX_BIN_DIR="$sub_bin" ANTHROPIC_API_KEY=kit-key \
        bash "$stage/setup.sh" --agent opencode "AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION$1"
}

@test "Claude subscription off: OpenCode is left as the kit ships it" {
    cached_claude
    run run_opencode -
    [ "$status" -eq 0 ]
    [ ! -e "$sub_bin/claude" ]
    ! grep -q 'service\|auth' "$FAKE_TOOLS_DIR/calls"
    [ ! -e "$oc/opencode.json" ] || [ "$(jq -r '.model // empty' "$oc/opencode.json")" = "" ]
    run run_opencode =0
    [ ! -e "$sub_bin/claude" ]
}

@test "Claude subscription on: claude is copied in, the key-stripping wrapper is OpenCode's claude, and claude-agent is connected" {
    mkdir -p "$oc"
    echo '{"theme":"keep-me"}' > "$oc/opencode.json"
    cached_claude
    run_opencode =1 > "$BATS_TEST_TMPDIR/stdout" 2>/dev/null
    # Installed as the native installer does, so `claude update` can replace it: a link in
    # ~/.local/bin to the version under ~/.local/share/claude/versions.
    [ "$(readlink "$HOME/.local/bin/claude")" = "$HOME/.local/share/claude/versions/2.1.337" ]
    cmp "$stage/claude-subscription/claude" "$HOME/.local/share/claude/versions/2.1.337"
    [ "$("$sub_bin/claude" --version)" = "2.1.337 (Claude Code)" ]
    # The wrapper drops the kit's key, so claude runs on the login, not the key.
    grep -q 'env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN' "$sub_bin/claude-subscription"
    grep -qF "opencode [service] [set] [env] [OPENCODE_CLAUDE_PATH] [$sub_bin/claude-subscription]" "$FAKE_TOOLS_DIR/calls"
    grep -qx 'opencode \[auth\] \[login\] \[claude-agent\]' "$FAKE_TOOLS_DIR/calls"
    # The service is restarted after its environment changes, and before connecting.
    [ "$(grep -n 'opencode \[service\] \[set\]' "$FAKE_TOOLS_DIR/calls" | cut -d: -f1)" -lt "$(grep -n 'opencode \[service\] \[restart\]' "$FAKE_TOOLS_DIR/calls" | cut -d: -f1)" ]
    [ "$(grep -n 'opencode \[service\] \[restart\]' "$FAKE_TOOLS_DIR/calls" | cut -d: -f1)" -lt "$(grep -n 'opencode \[auth\]' "$FAKE_TOOLS_DIR/calls" | cut -d: -f1)" ]
    # Not logged in, so claude-agent isn't the default model.
    [ "$(jq -r '.model // "none"' "$oc/opencode.json")" = none ]
    [ "$(jq -r .theme "$oc/opencode.json")" = keep-me ]
    grep -qx 'claude update' "$FAKE_TOOLS_DIR/calls"
}

@test "Claude subscription: the saved login is restored, so nothing asks for one, and claude-agent is the default model" {
    cached_claude
    saved_login 3600 tok1
    models openai/gpt-5.6-luna opencode/deepseek-v4.1-flash-free
    run_opencode =1 > "$BATS_TEST_TMPDIR/stdout" 2>/dev/null
    [ "$(jq -r .model "$oc/opencode.json")" = claude-agent/sonnet ]
    [ "$(jq -r .claudeAiOauth.accessToken "$HOME/.claude/.credentials.json")" = tok1 ]
    [ "$(stat -c %a "$HOME/.claude/.credentials.json" 2>/dev/null || stat -f %Lp "$HOME/.claude/.credentials.json")" = 600 ]
    ! grep -q claude-login-needed "$BATS_TEST_TMPDIR/stdout"
}

@test "Claude subscription: with no login (or only an expired one) it tells the wrapper, and OpenCode starts anyway" {
    cached_claude
    run_opencode =1 > "$BATS_TEST_TMPDIR/stdout" 2>/dev/null
    grep -qx claude-login-needed "$BATS_TEST_TMPDIR/stdout"
    saved_login -60 old
    rm -f "$HOME/.claude/.credentials.json"
    run_opencode =1 > "$BATS_TEST_TMPDIR/stdout" 2>/dev/null
    [ ! -e "$HOME/.claude/.credentials.json" ]
    grep -qx claude-login-needed "$BATS_TEST_TMPDIR/stdout"
}

@test "Claude subscription: with nothing cached, claude comes from its installer" {
    # The installer as `curl -fsSL https://claude.ai/install.sh | bash` gets it: a script that
    # installs claude to ~/.local/bin.
    cat > "$BATS_TEST_TMPDIR/bin/curl" <<'SH'
#!/bin/sh
echo "curl $*" >> "$FAKE_TOOLS_DIR/calls"
printf 'mkdir -p "$HOME/.local/bin"; printf "#!/bin/sh\\necho installed\\n" > "$HOME/.local/bin/claude"; chmod +x "$HOME/.local/bin/claude"\n'
SH
    chmod +x "$BATS_TEST_TMPDIR/bin/curl"
    run_opencode =1 >/dev/null 2>&1
    grep -q 'curl .*https://claude.ai/install.sh' "$FAKE_TOOLS_DIR/calls"
    [ "$("$sub_bin/claude")" = installed ]
}

@test "--save keeps a live Claude login and a changed claude for the wrapper, outside out/" {
    fake_sudo
    cached_claude
    run_opencode =1 >/dev/null 2>&1
    credentials 3600 fresh > "$HOME/.claude/.credentials.json"
    run bash "$stage/setup.sh" --agent opencode --save
    [ "$status" -eq 0 ]
    [ "$(jq -r .claudeAiOauth.accessToken "$stage/claude-subscription-out/.credentials.json")" = fresh ]
    [ ! -e "$stage/out/.credentials.json" ]
    # The same claude as the cache isn't copied out again; an updated one is.
    [ ! -e "$stage/claude-subscription-out/claude" ]
    # As `claude update` leaves it: a new version, and the link moved to it.
    printf '#!/bin/sh\necho updated\n' > "$HOME/.local/share/claude/versions/2.1.400"
    chmod 755 "$HOME/.local/share/claude/versions/2.1.400"
    ln -sf "$HOME/.local/share/claude/versions/2.1.400" "$HOME/.local/bin/claude"
    bash "$stage/setup.sh" --agent opencode --save
    [ "$("$stage/claude-subscription-out/claude")" = updated ]
}

@test "--save leaves an expired Claude login behind, and saves nothing with the subscription off" {
    fake_sudo
    cached_claude
    run_opencode =1 >/dev/null 2>&1
    credentials -60 stale > "$HOME/.claude/.credentials.json"
    bash "$stage/setup.sh" --agent opencode --save
    [ ! -e "$stage/claude-subscription-out/.credentials.json" ]
    rm -rf "$HOME/.cache/agent-sandbox"
    credentials 3600 fresh > "$HOME/.claude/.credentials.json"
    bash "$stage/setup.sh" --agent opencode --save
    [ -z "$(ls -A "$stage/claude-subscription-out")" ]
}

# ---- OpenCode update: the newest 2.x from the npm registry -----------------------------------

reg="registry.npmjs.org"
# The npm registry's @opencode/cli, with these versions ($@), each naming its Linux binaries.
npm_versions() {
    local v vs=""
    for v; do
        vs="$vs${vs:+,}\"$v\": {\"optionalDependencies\": {\"@opencode/cli-linux-x64\": \"$v\", \"@opencode/cli-linux-x64-musl\": \"$v\", \"@opencode/cli-linux-arm64\": \"$v\"}}"
    done
    mkdir -p "$FAKE_TOOLS_DIR/web/$reg/@opencode"
    echo "{\"versions\": {$vs}}" > "$FAKE_TOOLS_DIR/web/$reg/@opencode/cli"
}
# opencode.ai answers, so `opencode upgrade` is used.
installer_up() { mkdir -p "$FAKE_TOOLS_DIR/web/opencode.ai"; echo installer > "$FAKE_TOOLS_DIR/web/opencode.ai/install"; }
upgrades() { grep '^opencode \[upgrade\]' "$FAKE_TOOLS_DIR/calls" || true; }

@test "updates OpenCode to the newest 2.x, never to 3.x or a prerelease" {
    installer_up
    npm_versions 2.4.4 2.9.9 2.10.0 2.11.0-beta.1 3.0.0
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [ "$(upgrades)" = 'opencode [upgrade] [2.10.0]' ]
}

@test "leaves OpenCode alone when it is already the newest 2.x" {
    installer_up
    npm_versions 2.4.4 3.0.0
    echo "opencode v2.4.4" > "$FAKE_TOOLS_DIR/opencode-version"
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [ -z "$(upgrades)" ]
}

@test "a failed or timed-out OpenCode update only warns, keeping the kit's version" {
    installer_up
    npm_versions 2.4.4 2.5.0
    local code
    for code in 1 124; do
        echo "$code" > "$FAKE_TOOLS_DIR/opencode-exit"
        echo "opencode v2.4.4" > "$FAKE_TOOLS_DIR/opencode-version"
        run bash "$stage/setup.sh" --agent opencode
        [ "$status" -eq 0 ]
        [[ "$output" == *"WARNING: couldn't update OpenCode to 2.5.0, continuing with 2.4.4. To retry: opencode upgrade 2.5.0"* ]]
    done
}

@test "an unreachable npm registry only warns, and nothing is upgraded" {
    installer_up
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: couldn't find OpenCode 2.x on the npm registry"* ]]
    [ -z "$(upgrades)" ]
}

# The Linux binary package for version $1 on the npm registry, its bin/opencode printing $2.
npm_binary() {
    local arch p="$BATS_TEST_TMPDIR/pkg"
    case "$(uname -m)" in aarch64|arm64) arch=arm64 ;; *) arch=x64 ;; esac
    mkdir -p "$p/package/bin" "$FAKE_TOOLS_DIR/web/$reg/@opencode/cli-linux-$arch" "$FAKE_TOOLS_DIR/web/$reg/tarballs"
    printf '#!/bin/sh\necho %s\n' "$2" > "$p/package/bin/opencode"
    tar -czf "$FAKE_TOOLS_DIR/web/$reg/tarballs/oc.tgz" -C "$p" package
    echo "{\"dist\": {\"tarball\": \"https://$reg/tarballs/oc.tgz\"}}" > "$FAKE_TOOLS_DIR/web/$reg/@opencode/cli-linux-$arch/$1"
}

@test "takes OpenCode's binary from the npm registry when opencode.ai is unreachable" {
    # A copy, not the link to the shared fake, since the update replaces it.
    rm "$BATS_TEST_TMPDIR/bin/opencode"
    cp "$REPO_ROOT/tests/fake-tools/opencode" "$BATS_TEST_TMPDIR/bin/opencode"
    echo opencode.ai > "$FAKE_TOOLS_DIR/down"
    npm_versions 2.4.4 2.5.0 3.0.0
    npm_binary 2.5.0 "new opencode 2.5.0"
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [[ "$output" != *WARNING* ]]
    [ -z "$(upgrades)" ]
    [ "$("$BATS_TEST_TMPDIR/bin/opencode")" = "new opencode 2.5.0" ]
}

@test "a failed npm fallback only warns, keeping the kit's OpenCode" {
    echo opencode.ai > "$FAKE_TOOLS_DIR/down"
    npm_versions 2.4.4 2.5.0
    echo "opencode v2.4.4" > "$FAKE_TOOLS_DIR/opencode-version"
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: couldn't update OpenCode to 2.5.0, continuing with 2.4.4"* ]]
    [ "$(readlink "$BATS_TEST_TMPDIR/bin/opencode")" = "$REPO_ROOT/tests/fake-tools/opencode" ]
}

@test "--save for OpenCode exports only the sessions changed since they were imported" {
    fake_sudo
    stored_session ses_a 100; stored_session ses_b 200
    # An import sets updated to the time of the import.
    sessions ses_a 1000 ses_b 1001
    bash "$stage/setup.sh" --agent opencode 2>/dev/null
    # ses_b continued, ses_c new, ses_a untouched.
    sessions ses_a 1000 ses_b 1500 ses_c 1600
    run bash "$stage/setup.sh" --agent opencode --save
    [ "$status" -eq 0 ]
    [ "$(ls "$stage/out")" = "ses_b.json
ses_c.json" ]
    [ "$(jq -r .info.time.updated "$stage/out/ses_b.json")" = 1500 ]
    [ "$(jq -r .info.id "$stage/out/ses_c.json")" = ses_c ]
    [ -z "$(calls_of export | grep ses_a)" ]
}

@test "--save for OpenCode skips a session no newer than its stored copy" {
    fake_sudo
    stored_session ses_a 500
    sessions ses_a 500 ses_b 600
    run bash "$stage/setup.sh" --agent opencode --save
    [ "$status" -eq 0 ]
    [ "$(ls "$stage/out")" = ses_b.json ]
}

@test "--save for OpenCode fails when a session can't be exported, so the wrapper keeps the sandbox" {
    fake_sudo
    sessions ses_a 100
    touch "$FAKE_TOOLS_DIR/export-fails"
    run bash "$stage/setup.sh" --agent opencode --save
    [ "$status" -ne 0 ]
    [[ "$output" == *"couldn't save opencode's history"* ]]
}

@test "--save for OpenCode fails when the sessions can't be listed" {
    fake_sudo
    echo 1 > "$FAKE_TOOLS_DIR/opencode-exit"
    run bash "$stage/setup.sh" --agent opencode --save
    [ "$status" -ne 0 ]
}

# ---- Ollama -------------------------------------------------------------------------------
# A stand-in Ollama server behind curl. With a status, curl gets that HTTP status and body (the
# sbx proxy answers a dead server with 502); without one, nothing answers (curl exits 7). Each
# Ollama URL asked for is logged to $FAKE_TOOLS_DIR/curl-urls. Any other URL goes to setup()'s
# web stand-in, where OpenCode is already the newest 2.x, so the update stays quiet.
fake_ollama() {
    [ $# -gt 0 ] && printf '%s' "$1" > "$FAKE_TOOLS_DIR/ollama-status"
    [ $# -gt 1 ] && printf '%s' "$2" > "$FAKE_TOOLS_DIR/ollama-body"
    npm_versions 2.4.4
    echo "opencode v2.4.4" > "$FAKE_TOOLS_DIR/opencode-version"
    mv "$BATS_TEST_TMPDIR/bin/curl" "$BATS_TEST_TMPDIR/bin/curl-web"
    cat > "$BATS_TEST_TMPDIR/bin/curl" <<'SH'
#!/usr/bin/env bash
out=/dev/stdout fmt="" url="" data="" args=("$@")
while [ $# -gt 0 ]; do
    case "$1" in -o) out=$2; shift 2 ;; -w) fmt=$2; shift 2 ;; -d|--data) data=$2; shift 2 ;; -H|--max-time) shift 2 ;; -*) shift ;; *) url=$1; shift ;; esac
done
case "$url" in
    */api/tags) ;;
    # /api/show (POST {"model": <name>}) and /api/ps answer from files; none is HTTP 404 (exit 22, as with -f).
    */api/show|*/api/ps)
        echo "$url${data:+ $data}" >> "$FAKE_TOOLS_DIR/curl-urls"
        f="$FAKE_TOOLS_DIR/ollama-ps"
        [[ "$url" == */api/ps ]] || f="$FAKE_TOOLS_DIR/ollama-show/$(jq -r .model <<< "$data")"
        [ -f "$f" ] || exit 22
        cat "$f" > "$out"
        exit 0 ;;
    *) exec "$(dirname "$0")/curl-web" "${args[@]}" ;;
esac
echo "$url" >> "$FAKE_TOOLS_DIR/curl-urls"
if [ ! -f "$FAKE_TOOLS_DIR/ollama-status" ]; then
    [ -n "$fmt" ] && printf '000'
    echo "curl: (7) Failed to connect" >&2
    exit 7
fi
cat "$FAKE_TOOLS_DIR/ollama-body" > "$out" 2>/dev/null
[ -n "$fmt" ] && cat "$FAKE_TOOLS_DIR/ollama-status"
exit 0
SH
    chmod +x "$BATS_TEST_TMPDIR/bin/curl"
}
tags='{"models":[{"name":"qwen3:8b","model":"qwen3:8b"},{"name":"gpt-oss:20b","model":"gpt-oss:20b"}]}'
# What /api/show says about model $1: its maximum context $2 (in model_info) and, if given,
# the num_ctx its Modelfile sets, $3.
ollama_show() {
    mkdir -p "$FAKE_TOOLS_DIR/ollama-show"
    jq -n --argjson max "$2" --arg ctx "${3:-}" '{
        parameters: ("stop                           \"<|im_end|>\"" + (if $ctx != "" then "\nnum_ctx                        " + $ctx else "" end)),
        model_info: {"general.architecture": "qwen3", "qwen3.context_length": $max}
    }' > "$FAKE_TOOLS_DIR/ollama-show/$1"
}
# What /api/ps says: loaded model $1 runs with context $2.
ollama_ps() { jq -n --arg m "$1" --argjson c "$2" '{models: [{name: $m, model: $m, context_length: $c}]}' > "$FAKE_TOOLS_DIR/ollama-ps"; }
# OpenCode's limit for ollama model $1, as "context output", or "none".
opencode_limit() { jq -r --arg m "$1" '.provider.ollama.models[$m].limit // "none" | if type == "object" then "\(.context) \(.output)" else . end' "$oc/opencode.json"; }
kit_opencode_json() {
    mkdir -p "$oc"
    echo '{"$schema":"https://opencode.ai/config.json","provider":{"kit":{"name":"Kit"}},"share":"disabled"}' > "$oc/opencode.json"
}

@test "Ollama: localhost becomes host.docker.internal, and on 200 OpenCode gets an ollama provider listing its models" {
    fake_ollama 200 "$tags"
    kit_opencode_json
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [ "$(grep /api/tags "$FAKE_TOOLS_DIR/curl-urls")" = http://host.docker.internal:11434/api/tags ]
    [ "$(jq -r .provider.ollama.npm "$oc/opencode.json")" = @ai-sdk/openai-compatible ]
    [ "$(jq -r .provider.ollama.options.baseURL "$oc/opencode.json")" = http://host.docker.internal:11434/v1 ]
    [ "$(jq -r '.provider.ollama.models | keys_unsorted | join(" ")' "$oc/opencode.json")" = "qwen3:8b gpt-oss:20b" ]
    # Beside the kit's own providers and settings; no default model set.
    [ "$(jq -r .provider.kit.name "$oc/opencode.json")" = Kit ]
    [ "$(jq -r .share "$oc/opencode.json")" = disabled ]
    [ "$(jq -r '.model // "none"' "$oc/opencode.json")" = none ]
    [[ "$output" != *WARNING* ]]
}

@test "Ollama: OpenCode gets each model's context limit from the num_ctx its Modelfile sets, capped at the model's maximum" {
    fake_ollama 200 "$tags"
    ollama_show qwen3:8b 131072 65536
    ollama_show gpt-oss:20b 131072 262144
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [ "$(opencode_limit qwen3:8b)" = "65536 16384" ]
    [ "$(opencode_limit gpt-oss:20b)" = "131072 32768" ]
    grep -qxF 'http://host.docker.internal:11434/api/show {"model":"qwen3:8b"}' "$FAKE_TOOLS_DIR/curl-urls"
}

@test "Ollama: without num_ctx, OpenCode's limit is the context a loaded model runs with, and never the maximum alone" {
    fake_ollama 200 "$tags"
    ollama_show qwen3:8b 131072
    ollama_show gpt-oss:20b 131072
    ollama_ps qwen3:8b 8192
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [ "$(opencode_limit qwen3:8b)" = "8192 2048" ]
    [ "$(opencode_limit gpt-oss:20b)" = none ]
    # A server that tells nothing (no /api/show or /api/ps): no limits, no warning.
    rm -rf "$FAKE_TOOLS_DIR/ollama-show" "$FAKE_TOOLS_DIR/ollama-ps"
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [ "$(opencode_limit qwen3:8b)" = none ]
    [[ "$output" != *WARNING* ]]
}

@test "Ollama: a model whose context is under 16k gets one warning naming it, with the server setting that fixes it" {
    fake_ollama 200 "$tags"
    ollama_show qwen3:8b 131072 4096
    ollama_show gpt-oss:20b 131072 65536
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    # OpenCode's compaction fails at 4096 tokens (host check #103).
    [ "$(grep -c WARNING <<< "$output")" = 1 ]
    [[ "$output" == *"WARNING: "*"qwen3:8b"*"4096"*"OLLAMA_CONTEXT_LENGTH"*"32768"*"restart"* ]]
    [[ "$output" != *"gpt-oss:20b"* ]]
    # The provider is written all the same.
    [ "$(opencode_limit qwen3:8b)" = "4096 1024" ]
}

@test "Ollama: 127.0.0.1 is rewritten too, and any other address is used as is" {
    fake_ollama 200 "$tags"
    bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=127.0.0.1:11500 2>/dev/null
    bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=192.168.1.20:11434 2>/dev/null
    [ "$(grep /api/tags "$FAKE_TOOLS_DIR/curl-urls")" = "http://host.docker.internal:11500/api/tags
http://192.168.1.20:11434/api/tags" ]
    [ "$(jq -r .provider.ollama.options.baseURL "$oc/opencode.json")" = http://192.168.1.20:11434/v1 ]
}

@test "Ollama: unset, set but empty, or 'unset' does nothing" {
    fake_ollama 200 "$tags"
    kit_opencode_json
    cp "$oc/opencode.json" "$BATS_TEST_TMPDIR/before.json"
    for s in AGENT_SANDBOX_OLLAMA- AGENT_SANDBOX_OLLAMA= AGENT_SANDBOX_OLLAMA=unset; do
        run bash "$stage/setup.sh" --agent opencode "$s"
        [ "$status" -eq 0 ]
        [[ "$output" != *Ollama* ]]
    done
    run bash "$stage/setup.sh" --agent opencode
    [ "$status" -eq 0 ]
    [ ! -e "$FAKE_TOOLS_DIR/curl-urls" ]
    cmp "$oc/opencode.json" "$BATS_TEST_TMPDIR/before.json"
}

@test "Ollama: a dead server (502 from the sbx proxy) warns once, adds no provider and OpenCode starts anyway" {
    fake_ollama 502 'sbx proxy: upstream request to localhost:11434 failed: dial tcp [::1]:11434: connect: connection refused'
    kit_opencode_json
    cp "$oc/opencode.json" "$BATS_TEST_TMPDIR/before.json"
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [ "$(grep -c WARNING <<< "$output")" = 1 ]
    [[ "$output" == *"agent-sandbox: WARNING: "*"http://host.docker.internal:11434"*"HTTP 502"*"connection refused"*"OpenCode starts without"* ]]
    cmp "$oc/opencode.json" "$BATS_TEST_TMPDIR/before.json"
}

@test "Ollama: no answer at all warns once, adds no provider and OpenCode starts anyway" {
    fake_ollama
    run bash "$stage/setup.sh" --agent opencode AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [ "$(grep -c WARNING <<< "$output")" = 1 ]
    [[ "$output" == *"agent-sandbox: WARNING: "*"no answer from the Ollama server at http://host.docker.internal:11434"* ]]
    [ "$(jq -r '.provider.ollama // "none"' "$oc/opencode.json" 2>/dev/null || echo none)" = none ]
}

# The other agents with Ollama support: each one's config, as its prepare writes it.
kit_codex_toml() {
    mkdir -p "$HOME/.codex"
    printf '%s\n' 'approval_policy = "never"' 'model_provider = "sandboxd"' '' '[model_providers.sandboxd]' \
        'name = "Sandbox Proxy"' 'base_url = "https://chatgpt.com/backend-api/codex"' > "$HOME/.codex/config.toml"
}
# The value of key $2 in TOML table [$1] of Codex's config.
codex_value() {
    awk -v t="[$1]" -v k="$2" '/^\[/ { in_t = ($0 == t) } in_t && $1 == k { sub(/^[^=]*= */, ""); print }' "$HOME/.codex/config.toml"
}
ollama_agent_file="$BATS_TEST_TMPDIR/home/.agents/ollama.yaml"

@test "Ollama for Codex: on 200 its config gets an agent-sandbox-ollama provider (ollama is reserved), and its own provider stays the default" {
    fake_ollama 200 "$tags"
    kit_codex_toml
    run bash "$stage/setup.sh" --agent codex AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [[ "$output" != *WARNING* ]]
    [ "$(cat "$FAKE_TOOLS_DIR/curl-urls")" = http://host.docker.internal:11434/api/tags ]
    [ "$(codex_value model_providers.agent-sandbox-ollama base_url)" = '"http://host.docker.internal:11434/v1"' ]
    [ "$(codex_value model_providers.agent-sandbox-ollama wire_api)" = '"responses"' ]
    [ -z "$(codex_value model_providers.ollama base_url)" ]
    grep -qF 'qwen3:8b, gpt-oss:20b' "$HOME/.codex/config.toml"
    [ "$(sed -n 2p "$HOME/.codex/config.toml")" = 'model_provider = "sandboxd"' ]
    [ "$(codex_value model_providers.sandboxd name)" = '"Sandbox Proxy"' ]
    # A second prepare in the same home replaces the provider rather than adding another.
    bash "$stage/setup.sh" --agent codex AGENT_SANDBOX_OLLAMA=192.168.1.20:11434 2>/dev/null
    [ "$(grep -c '^\[model_providers.agent-sandbox-ollama\]$' "$HOME/.codex/config.toml")" = 1 ]
    [ "$(codex_value model_providers.agent-sandbox-ollama base_url)" = '"http://192.168.1.20:11434/v1"' ]
    [ "$(codex_value model_providers.sandboxd name)" = '"Sandbox Proxy"' ]
}

@test "Ollama for Copilot: on 200 providers.json gets an ollama provider on completions, listing its models, beside the user's own" {
    fake_ollama 200 "$tags"
    mkdir -p "$HOME/.copilot"
    echo '{"providers":[{"name":"mine","type":"openai","baseUrl":"https://example.test/v1"}],"models":[{"id":"m1","provider":"mine"}]}' > "$HOME/.copilot/providers.json"
    run bash "$stage/setup.sh" --agent copilot AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [[ "$output" != *WARNING* ]]
    local p="$HOME/.copilot/providers.json"
    [ "$(jq -c '.providers[] | select(.name == "ollama")' "$p")" = '{"name":"ollama","type":"openai","baseUrl":"http://host.docker.internal:11434/v1","wireApi":"completions"}' ]
    [ "$(jq -r '[.models[] | select(.provider == "ollama") | .id] | join(" ")' "$p")" = "qwen3:8b gpt-oss:20b" ]
    [ "$(jq -r '.providers[0].name, .models[0].id' "$p")" = "mine
m1" ]
    # A second prepare replaces the ollama entries rather than adding more.
    bash "$stage/setup.sh" --agent copilot AGENT_SANDBOX_OLLAMA=localhost:11434 2>/dev/null
    [ "$(jq '[.providers[] | select(.name == "ollama")] | length' "$p")" = 1 ]
    [ "$(jq '[.models[] | select(.provider == "ollama")] | length' "$p")" = 2 ]
}

@test "Ollama for Docker Agent: on 200 an agent file lists the models, its agent on the first one" {
    fake_ollama 200 "$tags"
    run bash "$stage/setup.sh" --agent docker-agent AGENT_SANDBOX_OLLAMA=localhost:11434
    [ "$status" -eq 0 ]
    [[ "$output" != *WARNING* ]]
    # Written as JSON, which is YAML too.
    local f="$ollama_agent_file"
    [ "$(jq -r '[.models[] | .provider] | unique | join(" ")' "$f")" = ollama ]
    [ "$(jq -r '[.models[] | .model] | join(" ")' "$f")" = "qwen3:8b gpt-oss:20b" ]
    [ "$(jq -r '[.models[] | .base_url] | unique | join(" ")' "$f")" = http://host.docker.internal:11434/v1 ]
    [ "$(jq -r '.models[.agents.root.model].model' "$f")" = qwen3:8b ]
    [ "$(jq -r '[.agents.root.toolsets[].type] | index("shell") != null' "$f")" = true ]
}

@test "Ollama for Codex, Copilot and Docker Agent: a dead server warns once, naming the agent, and writes nothing" {
    fake_ollama 502 'sbx proxy: upstream request to localhost:11434 failed: connection refused'
    local id name file
    while IFS=$'\t' read -r id name file; do
        run bash "$stage/setup.sh" --agent "$id" AGENT_SANDBOX_OLLAMA=localhost:11434
        [ "$status" -eq 0 ]
        [ "$(grep -c WARNING <<< "$output")" = 1 ]
        [[ "$output" == *"agent-sandbox: WARNING: "*"HTTP 502"*"$name starts without"* ]]
        ! grep -qs -i ollama "$HOME/$file"
    done <<'ROWS'
codex	Codex	.codex/config.toml
copilot	Copilot	.copilot/providers.json
docker-agent	Docker Agent	.agents/ollama.yaml
ROWS
}

@test "Ollama for Codex, Copilot and Docker Agent: unset, empty or 'unset' asks no server and writes nothing" {
    fake_ollama 200 "$tags"
    local id s
    for id in codex copilot docker-agent; do
        for s in AGENT_SANDBOX_OLLAMA- AGENT_SANDBOX_OLLAMA= AGENT_SANDBOX_OLLAMA=unset; do
            run bash "$stage/setup.sh" --agent "$id" "$s"
            [ "$status" -eq 0 ]
            [[ "$output" != *Ollama* ]]
        done
    done
    [ ! -e "$FAKE_TOOLS_DIR/curl-urls" ]
    ! grep -rqs -i ollama "$HOME/.codex" "$HOME/.copilot" "$HOME/.agents"
}

@test "launch.sh keeps Docker Agent's default agent even when prepare wrote the Ollama one" {
    fake_basic_agents
    mkdir -p "$(dirname "$ollama_agent_file")" && echo '{}' > "$ollama_agent_file"
    run bash "$stage/launch.sh" --agent docker-agent -p x
    [ "$status" -eq 0 ]
    [ "$(cat "$FAKE_TOOLS_DIR/calls")" = "docker-agent [run] [--yolo] [-p] [x]" ]
    # Asked for by its path, as the README says, it is run.
    : > "$FAKE_TOOLS_DIR/calls"
    run bash "$stage/launch.sh" --agent docker-agent "$ollama_agent_file"
    [ "$(cat "$FAKE_TOOLS_DIR/calls")" = "docker-agent [run] [--yolo] [$ollama_agent_file]" ]
}

# ---- Basic agents: codex, copilot, cursor, devin, docker-agent, droid, kiro ----------------

# Each basic agent with a guidance file, and that file under the fake HOME. (cursor has none.)
basic_agents() {
    printf '%s\t%s\n' \
        codex .codex/AGENTS.md \
        copilot .copilot/copilot-instructions.md \
        devin .config/devin/AGENTS.md \
        docker-agent AGENTS.md \
        droid .factory/AGENTS.md \
        kiro .kiro/steering/AGENTS.md
}
# Fake CLIs for the basic agents, by the names launch.sh runs, logging to $FAKE_TOOLS_DIR/calls
# like the fake opencode.
fake_basic_agents() {
    local bin
    for bin in codex copilot cursor-agent devin docker-agent droid kiro-cli; do
        ln -s "$REPO_ROOT/tests/fake-tools/opencode" "$BATS_TEST_TMPDIR/bin/$bin"
    done
}

@test "launch.sh starts each basic agent with its no-prompt flag, then the user's arguments" {
    fake_basic_agents
    local id want
    while IFS=$'\t' read -r id want; do
        : > "$FAKE_TOOLS_DIR/calls"
        run bash "$stage/launch.sh" --agent "$id" -p "two words" ''
        [ "$status" -eq 0 ]
        [ "$(cat "$FAKE_TOOLS_DIR/calls")" = "$want [-p] [two words] []" ]
    done <<'ROWS'
codex	codex
copilot	copilot [--yolo]
devin	devin [--permission-mode] [dangerous] [--respect-workspace-trust=false]
droid	droid [--auto] [high]
cursor	cursor-agent [--yolo]
docker-agent	docker-agent [run] [--yolo]
kiro	kiro-cli [chat] [--trust-all-tools]
ROWS
}

@test "each basic agent's prepare runs the shared steps and leaves Claude's files alone" {
    local id rest
    while IFS=$'\t' read -r id rest; do
        rm -rf "$HOME/.gitconfig" "$HOME/.config/git"
        run bash "$stage/setup.sh" --agent "$id"
        [ "$status" -eq 0 ]
        [ "$(git config --global user.email)" = "123+octo@users.noreply.github.com" ]
        [ "$(cat "$HOME/.config/git/ignore")" = /shim-start.lock ]
        [ ! -e "$HOME/.claude/CLAUDE.md" ]
        [ "$(setting .model)" = keep-me ]
        [ ! -e "$HOME/.claude/guard-rm.py" ]
    done < <(basic_agents)
}

@test "each basic agent's prepare installs Python where the kit lacks it" {
    stub_installer
    local id rest
    while IFS=$'\t' read -r id rest; do
        : > "$BATS_TEST_TMPDIR/sudo.log"
        run bash "$stage/setup.sh" --agent "$id"
        [ "$status" -eq 0 ]
        [ "$(tools_result)" = "exit status 0" ]
        grep -q 'chromium shellcheck python3 libicu76$' "$BATS_TEST_TMPDIR/sudo.log"
    done < <(basic_agents)
}

@test "each basic agent gets Claude's sandbox rules in its own guidance file, without its TaskStop and rm guard" {
    run_setup = = = 2>/dev/null
    local id file
    while IFS=$'\t' read -r id file; do
        bash "$stage/setup.sh" --agent "$id" 2>/dev/null
        [ -n "$(shared_rules_of "$HOME/$file")" ]
        [ "$(shared_rules_of "$HOME/$file")" = "$(shared_rules_of "$HOME/.claude/CLAUDE.md")" ]
        rules_of "$HOME/$file" | grep -q 'Kill background tasks by PID'
        [ -z "$(rules_of "$HOME/$file" | grep -e TaskStop -e '`rm -r`')" ]
    done < <(basic_agents)
}

@test "a kit's guidance in a basic agent's file is cut down like Claude's, and kept" {
    local id file
    while IFS=$'\t' read -r id file; do
        oc="$(dirname "$HOME/$file")"
        kit_agents_md
        [ "$oc/AGENTS.md" = "$HOME/$file" ] || mv "$oc/AGENTS.md" "$HOME/$file"
        bash "$stage/setup.sh" --agent "$id" 2>/dev/null
        run cat "$HOME/$file"
        [[ "$output" == *"first copy"*"first env"* ]]
        [[ "$output" != *"second copy"* ]]
        [[ "$output" != *"net body"* ]]
        d=$(dirname "$file"); [ "$d" != . ] || d=""
        [[ "$output" == *"Moved to \`~/${d:+$d/}sbx-reference.md\`."* ]]
        [[ "$output" == *"<!-- sbx:guidance end -->"*"kit note"*"# Working in this sandbox"* ]]
    done < <(basic_agents)
}

@test "tells each basic agent about the earlier-session mounts, with no resume line of its own" {
    mkdir -p "$AGENT_SANDBOX_MOUNT_ROOT/agent-sandbox-history" "$AGENT_SANDBOX_MOUNT_ROOT/claude-history-host"
    local h="$AGENT_SANDBOX_MOUNT_ROOT/agent-sandbox-history" id file
    while IFS=$'\t' read -r id file; do
        bash "$stage/setup.sh" --agent "$id" 2>/dev/null
        grep -q '^# Earlier sessions$' "$HOME/$file"
        grep -qF "$h/claude/<project>/projects/<encoded-path>/<session-id>.jsonl" "$HOME/$file"
        grep -qF "$h/opencode/<project>/<session-id>.json\`" "$HOME/$file"
        grep -qF "$AGENT_SANDBOX_MOUNT_ROOT/claude-history-host/<encoded-path>/<session-id>.jsonl" "$HOME/$file"
        grep -qF "Check these when the user refers to an earlier chat" "$HOME/$file"
        ! grep -q 'claude --resume' "$HOME/$file"
        ! grep -q 'opencode -s' "$HOME/$file"
    done < <(basic_agents)
}

@test "no earlier-session mounts: no note for a basic agent" {
    local id file
    while IFS=$'\t' read -r id file; do
        bash "$stage/setup.sh" --agent "$id" 2>/dev/null
        ! grep -q 'Earlier sessions' "$HOME/$file"
    done < <(basic_agents)
}

@test "--save for a basic agent writes nothing and succeeds, so close deletes the sandbox" {
    fake_sudo
    local id rest
    while IFS=$'\t' read -r id rest; do
        run bash "$stage/setup.sh" --agent "$id" --save
        [ "$status" -eq 0 ]
        [ -d "$stage/out" ]
        [ -z "$(ls -A "$stage/out")" ]
    done < <(basic_agents)
}

@test "--save for cursor writes nothing and succeeds" {
    fake_sudo
    run bash "$stage/setup.sh" --agent cursor --save
    [ "$status" -eq 0 ]
    [ -z "$(ls -A "$stage/out")" ]
}

@test "cursor's prepare runs the shared steps and writes no guidance anywhere" {
    run bash "$stage/setup.sh" --agent cursor
    [ "$status" -eq 0 ]
    [ "$(git config --global user.email)" = "123+octo@users.noreply.github.com" ]
    [ -z "$(grep -rl 'Working in this sandbox' "$HOME" 2>/dev/null)" ]
}

# Skills the wrapper copied into the staging skills/, as for a `copy` row.
staged_skills() {
    chmod u+w "$stage"
    mkdir -p "$stage/skills/land" "$stage/skills/tdd"
    echo land > "$stage/skills/land/SKILL.md"
    echo tdd > "$stage/skills/tdd/SKILL.md"
    chmod a-w "$stage"
}

@test "docker-agent and kiro get the staged skills in their own skills folder" {
    staged_skills
    local id dir
    while IFS=$'\t' read -r id dir; do
        run bash "$stage/setup.sh" --agent "$id"
        [ "$status" -eq 0 ]
        [ "$(cat "$HOME/$dir/land/SKILL.md")" = land ]
        [ "$(cat "$HOME/$dir/tdd/SKILL.md")" = tdd ]
    done <<'ROWS'
docker-agent	.agents/skills
kiro	.kiro/skills
ROWS
}

@test "docker-agent and kiro start without a skills folder when none were staged" {
    local id
    for id in docker-agent kiro; do
        run bash "$stage/setup.sh" --agent "$id"
        [ "$status" -eq 0 ]
    done
    [ ! -e "$HOME/.agents/skills" ]
    [ ! -e "$HOME/.kiro/skills" ]
}

@test "a skills copy that fails stops the prepare" {
    staged_skills
    mkdir -p "$HOME/.kiro"
    touch "$HOME/.kiro/skills"   # a file where the folder goes
    run bash "$stage/setup.sh" --agent kiro
    [ "$status" -ne 0 ]
    [[ "$output" == *"couldn't copy the skills to $HOME/.kiro/skills"* ]]
}
