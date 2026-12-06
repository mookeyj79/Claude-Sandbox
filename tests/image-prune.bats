#!/usr/bin/env bats
# Image cleanup: _agent_sandbox_prune_images

load helpers

setup() {
    setup_fake_sbx
    # Rows as `sbx df --verbose` shows them: one image can be listed tagged and untagged. Each
    # agent's newest image (claude 3h, opencode 5d, codex 6w) stays even when unused.
    cat > "$FAKE_SBX_DIR/images" <<'ROWS'
docker.io/library/sandbox-kit-assembled 3344a263200166f7 55dabccee96c 0 2w
docker.io/sbx/claude <none> 55dabccee96c 0 2w
docker.io/library/sandbox-kit-assembled 8c076eb8c89a6a0d 6925fc818508 1 3h
docker.io/sbx/claude <none> 6925fc818508 1 3h
docker.io/sbx/claude <none> 01b847e74f7a 0 1w
docker.io/sbx/claude <none> fa91ca160b08 2 2d
docker.io/library/sandbox-kit-assembled 1d2e3f4a5b6c7d8e aaaa11112222 0 5d
docker.io/sbx/opencode <none> aaaa11112222 0 5d
docker.io/sbx/opencode <none> bbbb33334444 0 3w
docker.io/sbx/codex <none> cccc55556666 0 6w
ROWS
}

removals() { sbx_calls | grep '^template rm' || true; }

@test "removes each unused image that isn't its repository's newest, once, and keeps the ones in use" {
    run _agent_sandbox_prune_images
    [ "$status" -eq 0 ]
    [[ "$output" == *"removing 3 unused sandbox images"* ]]
    [ "$(removals)" = $'template rm --force --no-input 55dabccee96c\ntemplate rm --force --no-input 01b847e74f7a\ntemplate rm --force --no-input bbbb33334444' ]
}

@test "keeps each agent's newest image even when no sandbox uses it, so another agent's start doesn't pull it again" {
    printf '%s\n' 'docker.io/sbx/opencode <none> aaaa11112222 0 3h' 'docker.io/sbx/opencode <none> bbbb33334444 0 2mo' \
        'docker.io/sbx/codex <none> cccc55556666 0 1y' 'docker.io/library/sandbox-kit-assembled 0123456789abcdef dddd77778888 0 4d' \
        'docker.io/library/sandbox-kit-assembled fedcba9876543210 eeee99990000 0 9d' > "$FAKE_SBX_DIR/images"
    run _agent_sandbox_prune_images
    [ "$(removals)" = $'template rm --force --no-input bbbb33334444\ntemplate rm --force --no-input eeee99990000' ]
}

@test "runs at most once a day" {
    _agent_sandbox_prune_images 2>/dev/null
    : > "$FAKE_SBX_DIR/calls"
    run _agent_sandbox_prune_images
    [ "$output" = "" ]
    [ "$(sbx_calls)" = "" ]

    touch -t 202001010000 "$HOME/.agent-sandbox-images-pruned"
    _agent_sandbox_prune_images 2>/dev/null
    [ -n "$(removals)" ]
}

@test "says nothing when every image is in use" {
    printf '%s\n' 'docker.io/sbx/claude <none> 6925fc818508 1' > "$FAKE_SBX_DIR/images"
    run _agent_sandbox_prune_images
    [ "$output" = "" ]
    [ "$(removals)" = "" ]
}

@test "a failed removal is reported with the command, and the rest still go" {
    echo fail > "$FAKE_SBX_DIR/image-55dabccee96c"
    run _agent_sandbox_prune_images
    [ "$status" -eq 0 ]
    [[ "$output" == *"couldn't remove image 55dabccee96c. To try now: sbx template rm 55dabccee96c"* ]]
    [[ "$(removals)" == *"01b847e74f7a"* ]]
}
