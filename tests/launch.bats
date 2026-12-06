#!/usr/bin/env bats
# The whole `claude` function, end to end against the fake sbx.

load helpers

setup() {
    setup_fake_sbx
    # Skill sync is covered in skill-sync.bats; keep it quiet here.
    { for s in "$REPO_ROOT"/skills/*/; do basename "$s"; done
      printf '%s\n' "${_AGENT_SANDBOX_SKILL_REPOS[@]}"; } > "$HOME/.agent-sandbox-skills-added"
    date > "$HOME/.agent-sandbox-skills-updated"
    project="$BATS_TEST_TMPDIR/My Project"
    mkdir -p "$project"
    cd "$project"
    key=$(_agent_sandbox_project_key "$project")
    store="$XDG_DATA_HOME/agent-sandbox/history/claude/$key"
}

calls_matching() { sbx_calls | grep -E "$1" || true; }

# A host claude that says what it was given, on PATH.
host_claude() {
    mkdir -p "$BATS_TEST_TMPDIR/hostbin"
    printf '#!/bin/sh\necho "host claude $*"\n' > "$BATS_TEST_TMPDIR/hostbin/claude"
    chmod +x "$BATS_TEST_TMPDIR/hostbin/claude"
    PATH="$BATS_TEST_TMPDIR/hostbin:$PATH"
}

@test "runs each agent in a new sandbox, then saves its history and deletes it" {
    local id host defines skills settings box
    while IFS=$'\t' read -r id host defines skills settings; do
        : > "$FAKE_SBX_DIR/calls"
        local s="$XDG_DATA_HOME/agent-sandbox/history/$id/$key"
        mkdir -p "$s"; echo kept > "$s/old"
        # What the agent's save step writes to out/.
        mkdir -p "$FAKE_SBX_DIR/save/sub"; echo new > "$FAKE_SBX_DIR/save/sub/new"
        run agent-sandbox --agent "$id" --resume "two words"
        [ "$status" -eq 0 ]
        [[ "$(calls_matching '^create ')" == "create --no-input --name $id-$key-"*" $id $project "* ]]
        box=$(calls_matching '^create ' | cut -d' ' -f4)
        [[ "$box" =~ ^$id-$key-[a-z0-9]{4}$ ]]
        [ -n "$(calls_matching "^cp .*/sandbox $box:/tmp/agent-sandbox\$")" ]
        [ -n "$(calls_matching "^cp .*/$id/$key $box:/tmp/agent-sandbox/history\$")" ]
        [ -n "$(calls_matching "^exec $box bash /tmp/agent-sandbox/setup.sh --agent $id ")" ]
        [ -n "$(calls_matching "^exec -i $box bash /tmp/agent-sandbox/launch.sh --agent $id --resume two words\$")" ]
        [ -n "$(calls_matching "^exec $box bash /tmp/agent-sandbox/setup.sh --agent $id --save\$")" ]
        [ -n "$(calls_matching "^cp $box:/tmp/agent-sandbox/out ")" ]
        [ -n "$(calls_matching "^rm --force $box\$")" ]
        [ "$(cat "$s/old")" = kept ]
        [ "$(cat "$s/sub/new")" = new ]
        [ -z "$(ls "$FAKE_SBX_DIR/sandboxes")" ]
    done < <(agent_rows)
}

@test "claude runs Claude Code as before: agent-sandbox --agent claude" {
    run claude --resume
    [ "$status" -eq 0 ]
    [[ "$(calls_matching '^create ')" == "create --no-input --name claude-$key-"*" claude $project "* ]]
    [[ "$(calls_matching '^exec ')" == *"bash /tmp/agent-sandbox/launch.sh --agent claude --resume"* ]]
}

@test "each agent's settings are passed on by name, as set, set-but-empty, or not set" {
    local id host defines skills settings n want
    while IFS=$'\t' read -r id host defines skills settings; do
        : > "$FAKE_SBX_DIR/calls"
        # The first setting set, the second set but empty, the rest not set.
        want="" n=0
        for v in $settings; do
            n=$((n + 1))
            case $n in
                1) eval "$v=x1"; want="$want $v=x1" ;;
                2) eval "$v="; want="$want $v=" ;;
                *) unset "$v"; want="$want $v-" ;;
            esac
        done
        run agent-sandbox --agent "$id"
        for v in $settings; do unset "$v"; done
        # The wrapper's own SBX_SECRETS (opencode only) comes after the user's settings.
        [[ "$(calls_matching '^exec ' | sed 's/ SBX_SECRETS=[^ ]*$//')" == *"setup.sh --agent $id$want"$'\n'* ]]
    done < <(agent_rows)
}

@test "doesn't start an agent in a sandbox whose setup failed" {
    local id rest
    touch "$FAKE_SBX_DIR/setup-fails"
    while IFS=$'\t' read -r id rest; do
        run agent-sandbox --agent "$id"
        [ "$status" -ne 0 ]
        [[ "$output" == *"ERROR: setting up $id-$key-"*"failed (see above), so $id wasn't started"* ]]
        [ -z "$(calls_matching 'launch\.sh')" ]
    done < <(agent_rows)
}

@test "doesn't start Claude if the setup files can't be copied in" {
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    printf '#!/bin/sh\n[ "$1" = cp ] && exit 1\nexec "%s" "$@"\n' "$REPO_ROOT/tests/fake-sbx/sbx" > "$BATS_TEST_TMPDIR/bin/sbx"
    chmod +x "$BATS_TEST_TMPDIR/bin/sbx"
    run claude
    [[ "$output" == *"ERROR: couldn't copy setup files and history into claude-$key-"*"so claude wasn't started"* ]]
    [ -z "$(calls_matching 'setup\.sh --agent claude AGENT')" ]
    [ -z "$(calls_matching 'launch\.sh')" ]
}

@test "copy rows get the host skills store copied in; kit rows don't" {
    local id host defines skills rest box
    mkdir -p "$FAKE_SBX_DIR/skills-store/land" "$FAKE_SBX_DIR/skills-store/tdd"
    echo hi > "$FAKE_SBX_DIR/skills-store/land/SKILL.md"
    while IFS=$'\t' read -r id host defines skills rest; do
        : > "$FAKE_SBX_DIR/calls"
        run agent-sandbox --agent "$id"
        [ "$status" -eq 0 ]
        box=$(calls_matching '^create ' | cut -d' ' -f4)
        if [ "$skills" = copy ]; then
            [ -n "$(calls_matching "^cp $FAKE_SBX_DIR/skills-store $box:/tmp/agent-sandbox/skills\$")" ]
            # Before setup, which puts them in the agent's own skills folder.
            [ "$(sbx_calls | grep -n 'skills-store' | cut -d: -f1)" -lt "$(sbx_calls | grep -n "setup.sh --agent $id" | head -1 | cut -d: -f1)" ]
        else
            [ -z "$(calls_matching 'skills')" ]
        fi
    done < <(agent_rows)
}

@test "copy rows with no skills installed start without a copy" {
    local id host defines skills rest
    while IFS=$'\t' read -r id host defines skills rest; do
        [ "$skills" = copy ] || continue
        : > "$FAKE_SBX_DIR/calls"
        run agent-sandbox --agent "$id"
        [ "$status" -eq 0 ]
        [ -n "$(calls_matching '^skills ls')" ]
        [ -z "$(calls_matching '^cp .*/tmp/agent-sandbox/skills')" ]
        [ -n "$(calls_matching 'launch\.sh')" ]
    done < <(agent_rows)
}

@test "a copy row whose skills can't be copied in isn't started" {
    local id host defines skills rest
    mkdir -p "$FAKE_SBX_DIR/skills-store/land"
    touch "$FAKE_SBX_DIR/skills-cp-fails"
    while IFS=$'\t' read -r id host defines skills rest; do
        [ "$skills" = copy ] || continue
        : > "$FAKE_SBX_DIR/calls"
        run agent-sandbox --agent "$id"
        [ "$status" -ne 0 ]
        [[ "$output" == *"ERROR: couldn't copy the host's skills into $id-$key-"*"so $id wasn't started"* ]]
        [ -z "$(calls_matching "setup\.sh --agent $id( [A-Z]|\$)")" ]   # no prepare
        [ -z "$(calls_matching 'launch\.sh')" ]
    done < <(agent_rows)
    # sbx skills ls failing counts the same.
    rm "$FAKE_SBX_DIR/skills-cp-fails"
    touch "$FAKE_SBX_DIR/skills-ls-fails"
    run agent-sandbox --agent kiro
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: couldn't copy the host's skills into kiro-$key-"* ]]
    [ -z "$(calls_matching 'launch\.sh')" ]
}

@test "earlier sessions are mounted read-only unless turned off" {
    mkdir -p "$HOME/.claude/projects"
    run claude
    [[ "$(calls_matching '^create ')" == *":/agent-sandbox-history:ro "*":/claude-history-host:ro" ]]
    : > "$FAKE_SBX_DIR/calls"
    AGENT_SANDBOX_SHARE_HISTORY=0 run claude
    [[ "$(calls_matching '^create ')" != *"history:ro"* ]]
}

@test "creates the history folder before mounting it, so sbx has nothing to ask" {
    rm -rf "$XDG_DATA_HOME/agent-sandbox"
    run claude
    [ "$status" -eq 0 ]
    [ -d "$XDG_DATA_HOME/agent-sandbox/history" ]
    [ "$(calls_matching '^create ' | wc -l)" -eq 1 ]
    [[ "$output" != *"couldn't mount earlier sessions"* ]]
}

@test "starts without the mounts if sbx rejects them" {
    touch "$FAKE_SBX_DIR/create-fails-with-mounts"
    run claude
    [ "$status" -eq 0 ]
    [[ "$output" == *"couldn't mount earlier sessions, starting without them"* ]]
    # Both lines carry the tag with the wrapper's commit.
    [[ "$output" == *"agent-sandbox ("*"): WARNING: these mounts need sbx 0.51.0 or newer"* ]]
    [ "$(calls_matching '^create ' | wc -l)" -eq 2 ]
    [ -n "$(calls_matching 'launch\.sh --agent claude$')" ]
}

@test "stops at once with a plain message when the folder can't be a workspace" {
    touch "$FAKE_SBX_DIR/workspace-sensitive"
    run claude
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: "*"can't be a sandbox workspace"* ]]
    [[ "$output" != *"couldn't mount earlier sessions"* ]]
    [[ "$output" != *"sbx version"* ]]
    [ "$(calls_matching '^create ' | wc -l)" -eq 1 ]
    [ -z "$(calls_matching '^exec ')" ]
}

@test "keeps each agent's sandbox, stopped, when its history can't be saved" {
    local id rest name
    touch "$FAKE_SBX_DIR/save-fails"
    while IFS=$'\t' read -r id rest; do
        run agent-sandbox --agent "$id"
        [[ "$output" == *"WARNING: couldn't save history from $id-$key-"*", so the sandbox was kept"* ]]
        name=$(ls "$FAKE_SBX_DIR/sandboxes" | grep "^$id-")
        [ "$(cat "$FAKE_SBX_DIR/sandboxes/$name/status")" = stopped ]
        [ -z "$(calls_matching "^rm --force $name")" ]
    done < <(agent_rows)
}

@test "keeps the sandbox when its history can't be copied out" {
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    printf '#!/bin/sh\ncase "$1 $2" in "cp "*:/tmp/agent-sandbox/out) exit 1 ;; esac\nexec "%s" "$@"\n' "$REPO_ROOT/tests/fake-sbx/sbx" > "$BATS_TEST_TMPDIR/bin/sbx"
    chmod +x "$BATS_TEST_TMPDIR/bin/sbx"
    run claude
    [[ "$output" == *"so the sandbox was kept"* ]]
    name=$(ls "$FAKE_SBX_DIR/sandboxes")
    [ "$(cat "$FAKE_SBX_DIR/sandboxes/$name/status")" = stopped ]
}

@test "a leftover sandbox goes to the longest id its name starts with" {
    # A test-only row, docker, ahead of docker-agent: no real id starts another one yet.
    eval "_real$(declare -f _agent_sandbox_agent)"
    _agent_sandbox_agent_ids() { printf '%s' "claude docker docker-agent"; }
    _agent_sandbox_agent() { if [ "$1" = docker ]; then printf '%s\t%s\t%s\t%s' docker yes kit ""; else _real_agent_sandbox_agent "$@"; fi; }
    make_sandbox "docker-agent-$key-old1" stopped
    mkdir -p "$FAKE_SBX_DIR/save"; echo saved > "$FAKE_SBX_DIR/save/from-old1"
    run claude
    [ -n "$(calls_matching "^exec docker-agent-$key-old1 bash /tmp/agent-sandbox/setup.sh --agent docker-agent --save\$")" ]
    [ "$(cat "$XDG_DATA_HOME/agent-sandbox/history/docker-agent/$key/from-old1")" = saved ]
    [ ! -e "$XDG_DATA_HOME/agent-sandbox/history/docker" ]
}

@test "cleans up each agent's leftover sandbox from an earlier window before starting" {
    local id rest
    while IFS=$'\t' read -r id rest; do
        make_sandbox "$id-$key-old1" stopped
        mkdir -p "$FAKE_SBX_DIR/save"; echo "$id" > "$FAKE_SBX_DIR/save/from-old1"
        run claude
        [[ "$output" == *"cleaning up leftover sandbox $id-$key-old1"* ]]
        [ -n "$(calls_matching "^exec $id-$key-old1 bash /tmp/agent-sandbox/setup.sh --agent $id --save\$")" ]
        [ "$(cat "$XDG_DATA_HOME/agent-sandbox/history/$id/$key/from-old1")" = "$id" ]
        [ ! -d "$FAKE_SBX_DIR/sandboxes/$id-$key-old1" ]
    done < <(agent_rows)
}

@test "AGENT_SANDBOX_NO_SANDBOX runs the host claude" {
    host_claude
    AGENT_SANDBOX_NO_SANDBOX=1 run claude -p hi
    [ "$output" = "host claude -p hi" ]
    [ -z "$(sbx_calls)" ]
}

@test "an old CLAUDE_NO_SANDBOX still runs the host, with one warning per shell naming the new one" {
    host_claude
    CLAUDE_NO_SANDBOX=1
    { claude -p hi; claude -p again; } >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err"
    [ "$(cat "$BATS_TEST_TMPDIR/out")" = "host claude -p hi
host claude -p again" ]
    [ "$(grep -c 'CLAUDE_NO_SANDBOX is now AGENT_SANDBOX_NO_SANDBOX' "$BATS_TEST_TMPDIR/err")" -eq 1 ]
    [ -z "$(sbx_calls)" ]
}

@test "AGENT_SANDBOX_NO_SANDBOX wins over its old name, silently" {
    CLAUDE_NO_SANDBOX=1 AGENT_SANDBOX_NO_SANDBOX=0 run claude
    [ -n "$(calls_matching '^create ')" ]
    [[ "$output" != *"CLAUDE_NO_SANDBOX"* ]]
}

@test "claude-local runs the host claude, if there is one" {
    host_claude
    source "$REPO_ROOT/agent-sandbox.sh"
    run claude-local -p "hi there"
    [ "$output" = "host claude -p hi there" ]
    [ -z "$(sbx_calls)" ]
}

@test "claude-local isn't defined when there's no host claude" {
    # Only what sourcing the wrapper needs, so a real claude on this machine isn't found.
    mkdir -p "$BATS_TEST_TMPDIR/nobin"
    ln -s "$(command -v dirname)" "$BATS_TEST_TMPDIR/nobin/dirname"
    claude-local() { :; }   # left over from an earlier source
    local saved="$PATH"
    PATH="$BATS_TEST_TMPDIR/nobin"
    source "$REPO_ROOT/agent-sandbox.sh"
    PATH="$saved"
    ! type claude-local >/dev/null 2>&1
}

@test "says which commit of the wrapper is running" {
    run claude
    [[ "$output" == *"agent-sandbox ($(git -C "$REPO_ROOT" rev-parse --short HEAD)): starting claude-$key-"* ]]
}

@test "removes unused images only after its own sandbox exists, so its image is kept" {
    run claude
    [ "$status" -eq 0 ]
    order=$(sbx_calls | grep -nE '^(create|df) ' | cut -d: -f2 | cut -d' ' -f1 | tr '\n' ' ')
    [ "$order" = "create df " ]
}

# ---- The rename from Claude-Sandbox (removed with the shims, after stage 3) ----------------

@test "the old claude-sandbox.sh loads the wrapper and says it was renamed, once per shell" {
    unset -f claude _agent_sandbox_main
    { source "$REPO_ROOT/claude-sandbox.sh"; source "$REPO_ROOT/claude-sandbox.sh"; } 2>"$BATS_TEST_TMPDIR/err"
    declare -F claude _agent_sandbox_main >/dev/null
    [ "$(grep -c 'claude-sandbox.sh is now agent-sandbox.sh' "$BATS_TEST_TMPDIR/err")" -eq 1 ]
    [ "$(wc -l < "$BATS_TEST_TMPDIR/err")" -eq 1 ]
}

@test "an old CLAUDE_SANDBOX_ setting still works, with one warning per shell naming the new one" {
    CLAUDE_SANDBOX_MODEL=opus
    CLAUDE_SANDBOX_PERMISSION_MODE=auto
    { claude; claude; } >/dev/null 2>"$BATS_TEST_TMPDIR/err"
    [ "$(grep -c 'CLAUDE_SANDBOX_MODEL.*AGENT_SANDBOX_CLAUDE_MODEL' "$BATS_TEST_TMPDIR/err")" -eq 1 ]
    [ "$(grep -c 'CLAUDE_SANDBOX_PERMISSION_MODE.*AGENT_SANDBOX_CLAUDE_PERMISSION_MODE' "$BATS_TEST_TMPDIR/err")" -eq 1 ]
    [ "$(calls_matching 'setup\.sh --agent claude AGENT_SANDBOX_CLAUDE_MODEL=opus AGENT_SANDBOX_CLAUDE_EFFORT- AGENT_SANDBOX_CLAUDE_PERMISSION_MODE=auto$' | wc -l)" -eq 2 ]
}

@test "an old CLAUDE_SANDBOX_SHARE_HISTORY=0 still keeps earlier sessions out" {
    CLAUDE_SANDBOX_SHARE_HISTORY=0 run claude
    [[ "$(calls_matching '^create ')" != *"history:ro"* ]]
    [[ "$output" == *"AGENT_SANDBOX_SHARE_HISTORY"* ]]
}

@test "a new setting wins over its old name, silently" {
    CLAUDE_SANDBOX_MODEL=opus AGENT_SANDBOX_CLAUDE_MODEL=sonnet run claude
    [[ "$(calls_matching '^exec ')" == *"setup.sh --agent claude AGENT_SANDBOX_CLAUDE_MODEL=sonnet AGENT_SANDBOX_CLAUDE_EFFORT- "* ]]
    [[ "$output" != *"CLAUDE_SANDBOX_MODEL"* ]]
}

# ---- Moving Claude-Sandbox's history store and state files (removed with the shims) ---------

old_root() { printf '%s' "$XDG_DATA_HOME/claude-sandbox/history"; }

@test "moves each old store folder to history/claude/<key> and removes the old root" {
    mkdir -p "$(old_root)/claude-$key/projects/p" "$(old_root)/claude-other-89abcdef/projects/q"
    echo s0 > "$(old_root)/claude-$key/projects/p/s0.jsonl"
    echo prompts > "$(old_root)/claude-$key/history.jsonl"
    echo s9 > "$(old_root)/claude-other-89abcdef/projects/q/s9.jsonl"
    run claude
    [ "$status" -eq 0 ]
    [ "$(cat "$store/projects/p/s0.jsonl")" = s0 ]
    [ "$(cat "$store/history.jsonl")" = prompts ]
    [ "$(cat "$XDG_DATA_HOME/agent-sandbox/history/claude/other-89abcdef/projects/q/s9.jsonl")" = s9 ]
    [ ! -e "$XDG_DATA_HOME/claude-sandbox" ]
    # This project's moved sessions were restored into its sandbox.
    [ -n "$(calls_matching "^cp .*/claude/$key claude-$key-[a-z0-9]{4}:/tmp/agent-sandbox/history\$")" ]
    [[ "$output" != *WARNING* ]]
}

@test "merges an old store folder into an existing one: missing files copied, newer history.jsonl wins" {
    mkdir -p "$(old_root)/claude-$key/projects/p" "$store/projects/p"
    echo old-s0 > "$(old_root)/claude-$key/projects/p/s0.jsonl"
    echo s1 > "$(old_root)/claude-$key/projects/p/s1.jsonl"
    echo new-s0 > "$store/projects/p/s0.jsonl"
    echo older > "$store/history.jsonl"
    echo newer > "$(old_root)/claude-$key/history.jsonl"
    touch -t 202601010000 "$store/history.jsonl"
    run claude
    [ "$status" -eq 0 ]
    [ "$(cat "$store/projects/p/s0.jsonl")" = new-s0 ]
    [ "$(cat "$store/projects/p/s1.jsonl")" = s1 ]
    [ "$(cat "$store/history.jsonl")" = newer ]
    [ ! -e "$XDG_DATA_HOME/claude-sandbox" ]
}

@test "keeps the newer history.jsonl already in the new store" {
    mkdir -p "$(old_root)/claude-$key" "$store"
    echo older > "$(old_root)/claude-$key/history.jsonl"
    echo newer > "$store/history.jsonl"
    touch -t 202601010000 "$(old_root)/claude-$key/history.jsonl"
    run claude
    [ "$(cat "$store/history.jsonl")" = newer ]
    [ ! -e "$XDG_DATA_HOME/claude-sandbox" ]
}

@test "a failed move warns with the command, starts Claude anyway, keeps the source and retries next start" {
    mkdir -p "$(old_root)/claude-other-89abcdef/projects/q" "$XDG_DATA_HOME/agent-sandbox/history/claude"
    echo s9 > "$(old_root)/claude-other-89abcdef/projects/q/s9.jsonl"
    # Something in the way of the target, so the move can't happen.
    echo x > "$XDG_DATA_HOME/agent-sandbox/history/claude/other-89abcdef"
    run claude
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: couldn't move saved history from $(old_root)/claude-other-89abcdef to $XDG_DATA_HOME/agent-sandbox/history/claude/other-89abcdef"* ]]
    [[ "$output" == *"next start will retry"* ]]
    [ -n "$(calls_matching 'launch\.sh --agent claude$')" ]
    [ "$(cat "$(old_root)/claude-other-89abcdef/projects/q/s9.jsonl")" = s9 ]
    rm "$XDG_DATA_HOME/agent-sandbox/history/claude/other-89abcdef"
    run claude
    [[ "$output" != *WARNING* ]]
    [ "$(cat "$XDG_DATA_HOME/agent-sandbox/history/claude/other-89abcdef/projects/q/s9.jsonl")" = s9 ]
    [ ! -e "$XDG_DATA_HOME/claude-sandbox" ]
}

@test "moves history again when a window still on the old wrapper recreates the old root" {
    mkdir -p "$(old_root)/claude-$key/projects/p"
    echo s0 > "$(old_root)/claude-$key/projects/p/s0.jsonl"
    run claude
    [ ! -e "$XDG_DATA_HOME/claude-sandbox" ]
    # The old wrapper closes its sandbox, saving to the old place.
    mkdir -p "$(old_root)/claude-$key/projects/p"
    echo s1 > "$(old_root)/claude-$key/projects/p/s1.jsonl"
    echo later > "$(old_root)/claude-$key/history.jsonl"
    run claude
    [ "$(cat "$store/projects/p/s0.jsonl")" = s0 ]
    [ "$(cat "$store/projects/p/s1.jsonl")" = s1 ]
    [ "$(cat "$store/history.jsonl")" = later ]
    [ ! -e "$XDG_DATA_HOME/claude-sandbox" ]
}

@test "renames the old state files, so no skill is reinstalled and no daily job runs twice" {
    rm "$HOME/.agent-sandbox-skills-added" "$HOME/.agent-sandbox-skills-updated"
    { for s in "$REPO_ROOT"/skills/*/; do basename "$s"; done
      printf '%s\n' "${_AGENT_SANDBOX_SKILL_REPOS[@]}"; } > "$HOME/.claude-sandbox-skills-added"
    date > "$HOME/.claude-sandbox-skills-updated"
    date > "$HOME/.claude-sandbox-images-pruned"
    run claude
    [ "$status" -eq 0 ]
    [ -z "$(calls_matching '^skills ')" ]
    [ -z "$(calls_matching '^df ')" ]
    [ ! -e "$HOME/.claude-sandbox-skills-added" ]
    [ ! -e "$HOME/.claude-sandbox-skills-updated" ]
    [ ! -e "$HOME/.claude-sandbox-images-pruned" ]
    [ -f "$HOME/.agent-sandbox-images-pruned" ]
}

@test "an old state file written after the rename is folded into the new one" {
    # A window still on the old wrapper installed a skill and recorded it the old way.
    echo someone/extra-skills > "$HOME/.claude-sandbox-skills-added"
    date > "$HOME/.claude-sandbox-skills-updated"
    run claude
    grep -qxF someone/extra-skills "$HOME/.agent-sandbox-skills-added"
    grep -qxF "${_AGENT_SANDBOX_SKILL_REPOS[0]}" "$HOME/.agent-sandbox-skills-added"
    [ ! -e "$HOME/.claude-sandbox-skills-added" ]
    [ ! -e "$HOME/.claude-sandbox-skills-updated" ]
    [ -z "$(calls_matching '^skills add')" ]
}

# --- The host's sbx secrets, for OpenCode's providers -----------------------------------------

@test "OpenCode's setup gets the host's sbx secrets: the global ones and this sandbox's, OAuth ones marked" {
    cat > "$FAKE_SBX_DIR/secrets" <<'TXT'
(global)                                service   github      (stored)
claude-other-c0a307ea-fry4              service   groq        (stored)
(global)                                service   anthropic   (oauth configured)
{sandbox}                               service   mistral     (stored)
(global)                                service   openai      (oauth configured)
TXT
    run agent-sandbox --agent opencode
    [ "$status" -eq 0 ]
    [[ "$(calls_matching '^exec .*setup\.sh --agent opencode AGENT')" == *" SBX_SECRETS=github,anthropic:oauth,mistral,openai:oauth" ]]
    # Only OpenCode uses them.
    : > "$FAKE_SBX_DIR/calls"
    run agent-sandbox --agent claude
    [ -z "$(calls_matching 'SBX_SECRETS')" ]
}

@test "OpenCode's setup gets an empty SBX_SECRETS with no secrets, and none when sbx can't list them" {
    run agent-sandbox --agent opencode
    [[ "$(calls_matching '^exec .*setup\.sh --agent opencode AGENT')" == *" SBX_SECRETS=" ]]
    : > "$FAKE_SBX_DIR/calls"
    touch "$FAKE_SBX_DIR/secret-ls-fails"
    run agent-sandbox --agent opencode
    [ "$status" -eq 0 ]
    [ -z "$(calls_matching 'SBX_SECRETS')" ]
}

# --- Claude subscription in OpenCode --------------------------------------------------------

# A Claude login file whose access token expires at $2 (ms), with access token $1, and its
# refresh token at $3 if given.
login_file() {
    printf '{"claudeAiOauth":{"accessToken":"%s","refreshToken":"r","expiresAt":%s%s}}\n' "$1" "$2" "${3:+,\"refreshTokenExpiresAt\":$3}"
}
token_in() { sed -n 's/.*"accessToken":"\([^"]*\)".*/\1/p' "$1"; }

@test "OpenCode on the Claude subscription: the saved login and claude go in, and close keeps them outside the history store" {
    export AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1
    local sub="$XDG_DATA_HOME/agent-sandbox/claude-subscription" box ostore="$XDG_DATA_HOME/agent-sandbox/history/opencode/$key"
    mkdir -p "$sub" "$HOME/.claude"
    echo old-claude > "$sub/claude"
    login_file saved 100 > "$sub/.credentials.json"
    login_file host-login 999 > "$HOME/.claude/.credentials.json"
    mkdir -p "$FAKE_SBX_DIR/save-subscription"
    login_file refreshed 200 > "$FAKE_SBX_DIR/save-subscription/.credentials.json"
    echo new-claude > "$FAKE_SBX_DIR/save-subscription/claude"
    run agent-sandbox --agent opencode
    [ "$status" -eq 0 ]
    box=$(calls_matching '^create ' | cut -d' ' -f4)
    [ -n "$(calls_matching "^cp $sub $box:/tmp/agent-sandbox/claude-subscription\$")" ]
    # The host's own login never goes in.
    [ -z "$(calls_matching '\.claude/\.credentials\.json|\.claude ')" ]
    [ -n "$(calls_matching "^cp $box:/tmp/agent-sandbox/claude-subscription-out ")" ]
    [ "$(token_in "$sub/.credentials.json")" = refreshed ]
    [ "$(cat "$sub/claude")" = new-claude ]
    [ -z "$(find "$ostore" -name '.credentials.json' -o -name claude)" ]
    [ "$(token_in "$HOME/.claude/.credentials.json")" = host-login ]
}

@test "Claude subscription: the newest saved login wins" {
    export AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1
    local sub="$XDG_DATA_HOME/agent-sandbox/claude-subscription"
    mkdir -p "$sub" "$FAKE_SBX_DIR/save-subscription"
    # Another window saved a newer login meanwhile.
    login_file newer 300 > "$sub/.credentials.json"
    login_file older 200 > "$FAKE_SBX_DIR/save-subscription/.credentials.json"
    run agent-sandbox --agent opencode
    [ "$(token_in "$sub/.credentials.json")" = newer ]
    # With nothing saved yet, the sandbox's login is kept.
    rm "$sub/.credentials.json"
    run agent-sandbox --agent opencode
    [ "$(token_in "$sub/.credentials.json")" = older ]
}

@test "Claude subscription: newest is judged by the access token's expiry, which a refresh moves forward" {
    export AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1
    local sub="$XDG_DATA_HOME/agent-sandbox/claude-subscription"
    mkdir -p "$sub" "$FAKE_SBX_DIR/save-subscription"
    # As a real refresh left it (docs/sbx-cli.md): expiresAt later, refreshTokenExpiresAt a second
    # earlier. The kept file's refresh token was rotated away, so the sandbox's login must win.
    login_file kept 500 900 > "$sub/.credentials.json"
    login_file sandbox 600 899 > "$FAKE_SBX_DIR/save-subscription/.credentials.json"
    run agent-sandbox --agent opencode
    [ "$(token_in "$sub/.credentials.json")" = sandbox ]
    # A kept login whose access token expires later stays.
    login_file kept 700 100 > "$sub/.credentials.json"
    run agent-sandbox --agent opencode
    [ "$(token_in "$sub/.credentials.json")" = kept ]
}

@test "Claude subscription: a sandbox not logged in gets one warning with the login command for that sandbox, and OpenCode starts" {
    export AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION=1
    echo claude-login-needed > "$FAKE_SBX_DIR/prepare-says"
    run agent-sandbox --agent opencode
    [ "$status" -eq 0 ]
    box=$(calls_matching '^create ' | cut -d' ' -f4)
    [ "$(grep -c 'claude auth login' <<<"$output")" -eq 1 ]
    [[ "$output" == *"WARNING: "*"sbx exec -it $box claude auth login"* ]]
    [[ "$output" != *"claude-login-needed"* ]]
    [ -n "$(calls_matching 'launch\.sh --agent opencode')" ]
}

@test "Claude subscription off: nothing of it is copied in or out" {
    mkdir -p "$XDG_DATA_HOME/agent-sandbox/claude-subscription"
    echo c > "$XDG_DATA_HOME/agent-sandbox/claude-subscription/claude"
    run agent-sandbox --agent opencode
    [ "$status" -eq 0 ]
    [ -z "$(calls_matching 'claude-subscription')" ]
}
