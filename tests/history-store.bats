#!/usr/bin/env bats
# History store, close and sweep: _agent_sandbox_{project_key,new_name,store_of,prepare,
# save_history,close,sweep}. Agent-neutral cases run once per row of tests/agents.tsv.

load helpers

setup() {
    setup_fake_sbx
    key=proj-0123abcd
    store="$XDG_DATA_HOME/agent-sandbox/history/claude/$key"
    box=claude-$key-x1y2
}

@test "project key: lowercase leaf plus a hash of the full path" {
    run _agent_sandbox_project_key "/home/me/My Project!"
    [ "$output" = "my-project-$(printf '%s' '/home/me/My Project!' | sha256sum | cut -c1-8)" ]
}

@test "project key: a folder with no usable name is 'root'" {
    run _agent_sandbox_project_key "/"
    [[ "$output" == root-* ]]
}

@test "new names carry the agent and are unique per window, but trace back to the agent's store" {
    local id rest a b
    while IFS=$'\t' read -r id rest; do
        a=$(_agent_sandbox_new_name "$id" "$key"); b=$(_agent_sandbox_new_name "$id" "$key")
        [ "$a" != "$b" ]
        [[ "$a" =~ ^$id-$key-[a-z0-9]{4}$ ]]
        [ "$(_agent_sandbox_store_of "$a")" = "$XDG_DATA_HOME/agent-sandbox/history/$id/$key" ]
        [ "$(_agent_sandbox_agent_of "$a")" = "$id" ]
    done < <(agent_rows)
}

@test "store_of accepts names from older wrappers, rejects others" {
    # Before the project key lost its agent prefix, a sandbox was claude-<leaf>-<hash>[-<rand>]:
    # the same shape, so a leftover one still saves to history/claude/<key>.
    [ "$(_agent_sandbox_store_of "claude-$key")" = "$store" ]
    run _agent_sandbox_store_of "my-own-sandbox"
    [ "$status" -ne 0 ]
    run _agent_sandbox_store_of "nobody-$key-x1y2"
    [ "$status" -ne 0 ]
}

@test "prepare copies sandbox/ and the project's store into the sandbox" {
    mkdir -p "$store/projects/p"; echo s1 > "$store/projects/p/s1.jsonl"
    make_sandbox "$box" running
    _agent_sandbox_prepare "$box"
    [ "$(cat "$FAKE_SBX_DIR/sandboxes/$box/fs/tmp/agent-sandbox/history/projects/p/s1.jsonl")" = s1 ]
    [ -f "$FAKE_SBX_DIR/sandboxes/$box/fs/tmp/agent-sandbox/setup.sh" ]
    [ -f "$FAKE_SBX_DIR/sandboxes/$box/fs/tmp/agent-sandbox/launch.sh" ]
}

@test "prepare works for a project seen for the first time" {
    make_sandbox "$box" running
    _agent_sandbox_prepare "$box"
    [ -d "$store" ]
}

@test "close runs the save step, merges out/ into the agent's store, then deletes the sandbox" {
    local id rest b s
    while IFS=$'\t' read -r id rest; do
        b="$id-$key-x1y2" s="$XDG_DATA_HOME/agent-sandbox/history/$id/$key"
        mkdir -p "$s/projects/p"; echo old > "$s/projects/p/s0.jsonl"; echo old > "$s/history.jsonl"
        make_sandbox "$b" running
        mkdir -p "$FAKE_SBX_DIR/save/projects/p"
        echo new > "$FAKE_SBX_DIR/save/projects/p/s1.jsonl"; echo new > "$FAKE_SBX_DIR/save/history.jsonl"
        run _agent_sandbox_close "$b"
        [ "$status" -eq 0 ]
        [ -n "$(sbx_calls | grep -x "exec $b bash /tmp/agent-sandbox/setup.sh --agent $id --save")" ]
        [ "$(cat "$s/projects/p/s0.jsonl")" = old ]
        [ "$(cat "$s/projects/p/s1.jsonl")" = new ]
        [ "$(cat "$s/history.jsonl")" = new ]
        [ ! -d "$FAKE_SBX_DIR/sandboxes/$b" ]
    done < <(agent_rows)
}

@test "a second window's close on the same project merges into the store, not over it" {
    local id rest s
    while IFS=$'\t' read -r id rest; do
        s="$XDG_DATA_HOME/agent-sandbox/history/$id/$key"
        make_sandbox "$id-$key-aaaa" running; make_sandbox "$id-$key-bbbb" running
        rm -rf "$FAKE_SBX_DIR/save"; mkdir -p "$FAKE_SBX_DIR/save"
        echo a > "$FAKE_SBX_DIR/save/ses_a.json"; echo first > "$FAKE_SBX_DIR/save/ses_s.json"
        _agent_sandbox_close "$id-$key-aaaa"
        rm -rf "$FAKE_SBX_DIR/save"; mkdir -p "$FAKE_SBX_DIR/save"
        echo b > "$FAKE_SBX_DIR/save/ses_b.json"; echo second > "$FAKE_SBX_DIR/save/ses_s.json"
        _agent_sandbox_close "$id-$key-bbbb"
        [ "$(cat "$s/ses_a.json")" = a ]
        [ "$(cat "$s/ses_b.json")" = b ]
        [ "$(cat "$s/ses_s.json")" = second ]
    done < <(agent_rows)
}

@test "close keeps the sandbox, stopped, when the save step fails" {
    local id rest b
    while IFS=$'\t' read -r id rest; do
        b="$id-$key-x1y2"
        make_sandbox "$b" running
        touch "$FAKE_SBX_DIR/sandboxes/$b/fail-save"
        run _agent_sandbox_close "$b"
        [ "$status" -ne 0 ]
        [[ "$output" == *"couldn't save history from $b, so the sandbox was kept"* ]]
        [ "$(cat "$FAKE_SBX_DIR/sandboxes/$b/status")" = stopped ]
    done < <(agent_rows)
}

@test "close keeps the sandbox, stopped, when out/ can't be copied" {
    make_sandbox "$box" running
    touch "$FAKE_SBX_DIR/sandboxes/$box/fail-cp"
    run _agent_sandbox_close "$box"
    [ "$status" -ne 0 ]
    [[ "$output" == *"couldn't save history from $box, so the sandbox was kept"* ]]
    [ "$(cat "$FAKE_SBX_DIR/sandboxes/$box/status")" = stopped ]
}

@test "sweep closes every agent's stopped sandboxes and leaves everything else" {
    local id rest
    while IFS=$'\t' read -r id rest; do
        make_sandbox "$id-$key-x1y2" stopped
        make_sandbox "$id-$key-busy" running
    done < <(agent_rows)
    make_sandbox "someone-elses" stopped
    make_sandbox "nobody-$key-x1y2" stopped
    run _agent_sandbox_sweep
    while IFS=$'\t' read -r id rest; do
        [[ "$output" == *"cleaning up leftover sandbox $id-$key-x1y2"* ]]
        [ -n "$(sbx_calls | grep -x "exec $id-$key-x1y2 bash /tmp/agent-sandbox/setup.sh --agent $id --save")" ]
        [ ! -d "$FAKE_SBX_DIR/sandboxes/$id-$key-x1y2" ]
        [ -d "$FAKE_SBX_DIR/sandboxes/$id-$key-busy" ]
    done < <(agent_rows)
    [ -d "$FAKE_SBX_DIR/sandboxes/someone-elses" ]
    [ -d "$FAKE_SBX_DIR/sandboxes/nobody-$key-x1y2" ]
}

@test "sweep reads the sbx ls table with or without the status dot" {
    make_sandbox "$box" stopped
    make_sandbox "claude-$key-busy" running
    touch "$FAKE_SBX_DIR/ls-plain"
    _agent_sandbox_sweep 2>/dev/null
    [ ! -d "$FAKE_SBX_DIR/sandboxes/$box" ]
    [ -d "$FAKE_SBX_DIR/sandboxes/claude-$key-busy" ]
}

@test "sweep retries a sandbox whose save failed last time" {
    make_sandbox "$box" stopped
    touch "$FAKE_SBX_DIR/sandboxes/$box/fail-save"
    _agent_sandbox_sweep 2>/dev/null
    [ -d "$FAKE_SBX_DIR/sandboxes/$box" ]
    rm "$FAKE_SBX_DIR/sandboxes/$box/fail-save"
    _agent_sandbox_sweep 2>/dev/null
    [ ! -d "$FAKE_SBX_DIR/sandboxes/$box" ]
}
