# shellcheck shell=bash
# Claude-Sandbox is now Agent-Sandbox, and this file is now agent-sandbox.sh. This shim loads it,
# so a shell profile that still sources claude-sandbox.sh keeps working, and says so once per
# shell. It goes away with the old CLAUDE_SANDBOX_* settings, after stage 3 of the rename.

# shellcheck source=agent-sandbox.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/agent-sandbox.sh"

if [ -z "${_AGENT_SANDBOX_SHIM_NOTICE:-}" ]; then
    _AGENT_SANDBOX_SHIM_NOTICE=1
    echo "agent-sandbox: claude-sandbox.sh is now agent-sandbox.sh; in your shell profile, change the line that loads it to: source '$_AGENT_SANDBOX_DIR/agent-sandbox.sh'" >&2
fi
