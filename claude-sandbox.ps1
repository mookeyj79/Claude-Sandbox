# Claude-Sandbox is now Agent-Sandbox, and this file is now agent-sandbox.ps1. This shim loads it,
# so a PowerShell profile that still dot-sources claude-sandbox.ps1 keeps working, and says so
# once per shell. It goes away with the old CLAUDE_SANDBOX_* settings, after stage 3 of the rename.

. (Join-Path $PSScriptRoot 'agent-sandbox.ps1')

if (-not $script:AgentSandboxShimNotice) {
    $script:AgentSandboxShimNotice = $true
    Write-Host "agent-sandbox: claude-sandbox.ps1 is now agent-sandbox.ps1; in your PowerShell profile, change the line that loads it to: . '$(Join-Path $PSScriptRoot 'agent-sandbox.ps1')'" -ForegroundColor Yellow
}
