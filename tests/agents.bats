#!/usr/bin/env bats
# The agent table and the entry point: `agent-sandbox --agent <id> [args...]`, and the `<id>` /
# `<id>-local` commands for the chosen agents. tests/agents.Tests.ps1 checks the PowerShell
# wrapper against the same agents.tsv.

load helpers

setup() {
    setup_fake_sbx
}

# The ids in agents.tsv, in table order.
tsv_ids() { grep -v '^#' "$REPO_ROOT/tests/agents.tsv" | cut -f1; }

@test "the agent table matches the shared agents.tsv" {
    local id want bad=0
    while IFS= read -r want; do
        case "$want" in '#'*|'') continue ;; esac
        id=${want%%$'\t'*}
        got="$id"$'\t'"$(_agent_sandbox_agent "$id")"
        [ "$got" = "$want" ] || { echo "got:  $got"; echo "want: $want"; bad=1; }
    done < "$REPO_ROOT/tests/agents.tsv"
    [ "$bad" -eq 0 ]
    [ "$(_agent_sandbox_agent_ids)" = "$(tsv_ids | tr '\n' ' ' | sed 's/ $//')" ]
}

# The copies of the table's ids that sandbox/ keeps, as it runs before any wrapper table is there.
@test "sandbox/setup.sh's agent list matches agents.tsv" {
    [ "$(sed -n 's/^agents="\(.*\)"$/\1/p' "$REPO_ROOT/sandbox/setup.sh")" = "$(tsv_ids | paste -sd' ' -)" ]
}

@test "sandbox/launch.sh starts every agent in agents.tsv, and no other" {
    # The labels of launch.sh's case on the agent, one per line, in order.
    [ "$(sed -n '/^case "\$agent" in/,/^esac/s/^    \([a-z][a-z-]*\)).*/\1/p' "$REPO_ROOT/sandbox/launch.sh")" = "$(tsv_ids)" ]
}

@test "no --agent: fails, listing the table with the chosen agents marked" {
    AGENT_SANDBOX_AGENTS=claude run agent-sandbox
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: missing --agent"*"agent-sandbox --agent <id>"* ]]
    for id in $(tsv_ids); do [[ "$output" == *"$id"* ]]; done
    [[ "$output" == *"* claude"* ]]
    AGENT_SANDBOX_AGENTS= run agent-sandbox
    [[ "$output" != *"* claude"* ]]
    [[ "$output" == *"  claude"* ]]
    [ -z "$(sbx_calls)" ]
}

@test "an unknown agent id fails with the valid ids" {
    run agent-sandbox --agent claud --resume
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: unknown agent 'claud'"* ]]
    [[ "$output" == *"$(tsv_ids | tr '\n' ' ' | sed 's/ $//' | sed 's/ /, /g')"* ]]
    [ -z "$(sbx_calls)" ]
    run agent-sandbox --agent
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: unknown agent ''"* ]]
}

@test "anything before --agent is refused as reserved" {
    run agent-sandbox --name x --agent claude
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: '--name' before --agent is reserved"* ]]
    [ -z "$(sbx_calls)" ]
}

@test "usage errors exit 2" {
    local call
    for call in "" "--agent claud" "--agent" "--name x --agent claude"; do
        # shellcheck disable=SC2086  # split on purpose
        run agent-sandbox $call
        [ "$status" -eq 2 ]
    done
}

@test "a missing sbx fails with the tag, exit 127, and how to run the agent on the host" {
    # Not `run`: it warns about a 127 unless given a flag, which needs bats 1.5 or newer.
    local code=0
    PATH="$BATS_TEST_TMPDIR/empty" agent-sandbox --agent claude 2>"$BATS_TEST_TMPDIR/err" || code=$?
    [ "$code" -eq 127 ]
    [[ "$(cat "$BATS_TEST_TMPDIR/err")" == "agent-sandbox: ERROR: 'sbx' not found."*"claude-local"* ]]
}

@test "docker agent is a host command only when Docker's CLI has the agent plugin" {
    host_binary docker
    export DOCKER_CONFIG="$BATS_TEST_TMPDIR/docker"
    AGENT_SANDBOX_AGENTS=docker-agent
    source "$REPO_ROOT/agent-sandbox.sh"
    [ "$(type -t docker-agent-local)" != function ]
    docker_plugin agent
    source "$REPO_ROOT/agent-sandbox.sh"
    [ "$(type -t docker-agent-local)" = function ]
}

# A Docker CLI plugin, docker-<name>, in the plugin folder of a Docker config folder of its own.
docker_plugin() {
    export DOCKER_CONFIG="$BATS_TEST_TMPDIR/docker"
    mkdir -p "$DOCKER_CONFIG/cli-plugins"
    : > "$DOCKER_CONFIG/cli-plugins/docker-$1"
}

# A host binary that says what it was given, on PATH: host_binary <name>
host_binary() {
    mkdir -p "$BATS_TEST_TMPDIR/hostbin"
    printf '#!/bin/sh\necho "host %s $*"\n' "$1" > "$BATS_TEST_TMPDIR/hostbin/$1"
    chmod +x "$BATS_TEST_TMPDIR/hostbin/$1"
    case ":$PATH:" in *":$BATS_TEST_TMPDIR/hostbin:"*) ;; *) PATH="$BATS_TEST_TMPDIR/hostbin:$PATH" ;; esac
}

# The first host binary of each agent in the table, on PATH.
host_binaries() {
    local id host rest
    while IFS=$'\t' read -r id host rest; do
        case "$id" in '#'*|'') continue ;; esac
        host_binary "${host%%|*}"
    done < "$REPO_ROOT/tests/agents.tsv"
}

@test "chosen agents get <id> (when their row defines it) and <id>-local; unset means claude" {
    host_binaries
    local id host defines rest
    while IFS=$'\t' read -r id host defines rest; do
        case "$id" in '#'*|'') continue ;; esac
        AGENT_SANDBOX_AGENTS="other,$id"
        source "$REPO_ROOT/agent-sandbox.sh"
        if [ "$defines" = yes ]; then
            : > "$FAKE_SBX_DIR/calls"
            run "$id" --version
            [ "$status" -eq 0 ]
            [[ "$(sbx_calls | grep '^create ')" == "create --no-input --name $id-"*" $id "* ]]
        else
            [ "$(type -t "$id")" != function ]
        fi
        run "$id-local" -p hi
        [ "$output" = "host ${host%%|*} -p hi" ]
    done < "$REPO_ROOT/tests/agents.tsv"
    unset AGENT_SANDBOX_AGENTS
    source "$REPO_ROOT/agent-sandbox.sh"
    [ "$(type -t claude)" = function ]
    [ "$(type -t claude-local)" = function ]
}

@test "an agent that isn't chosen keeps its plain command as the host binary, and has no <id>-local" {
    host_binaries
    AGENT_SANDBOX_AGENTS=
    source "$REPO_ROOT/agent-sandbox.sh"
    local id host rest
    while IFS=$'\t' read -r id host rest; do
        case "$id" in '#'*|'') continue ;; esac
        [ "$(type -t "$id")" != function ]
        [ "$(type -t "$id-local")" != function ]
    done < "$REPO_ROOT/tests/agents.tsv"
    run claude -p hi
    [ "$output" = "host claude -p hi" ]
    [ -z "$(sbx_calls)" ]
}

@test "<id>-local falls back to the row's next host binary, which may carry arguments" {
    local id host defines rest alt
    while IFS=$'\t' read -r id host defines rest; do
        case "$id" in '#'*|'') continue ;; esac
        [[ "$host" == *'|'* ]] || continue
        alt=${host#*|}
        rm -rf "$BATS_TEST_TMPDIR/hostbin"
        host_binary "${alt%% *}"
        [[ "$alt" != "docker "* ]] || docker_plugin "${alt#docker }"
        AGENT_SANDBOX_AGENTS="$id"
        source "$REPO_ROOT/agent-sandbox.sh"
        run "$id-local" -p hi
        [ "$output" = "host $alt -p hi" ]
    done < "$REPO_ROOT/tests/agents.tsv"
    # None installed: no <id>-local.
    rm -rf "$BATS_TEST_TMPDIR/hostbin"
    AGENT_SANDBOX_AGENTS=cursor
    source "$REPO_ROOT/agent-sandbox.sh"
    [ "$(type -t cursor-local)" != function ]
}

@test "AGENT_SANDBOX_NO_SANDBOX runs the first host binary found" {
    host_binary docker
    docker_plugin agent
    AGENT_SANDBOX_AGENTS=docker-agent
    source "$REPO_ROOT/agent-sandbox.sh"
    AGENT_SANDBOX_NO_SANDBOX=1 run docker-agent run x
    [ "$output" = "host docker agent run x" ]
    [ -z "$(sbx_calls)" ]
}
