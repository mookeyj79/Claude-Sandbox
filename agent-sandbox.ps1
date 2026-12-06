# Runs a coding agent inside a throwaway Docker Sandbox (sbx) instead of directly on Windows.
#
# Install: add this line to your PowerShell profile (open it with `notepad $PROFILE`):
#     . C:\path\to\Claude-Sandbox\agent-sandbox.ps1
#
# Usage: agent-sandbox --agent <id> [args...]   runs agent <id> (any in the table below), passing
#        every later argument to it unchanged. Nothing may come before --agent: that place is
#        kept for wrapper flags.
#   <id> [args...]                     the same, for each chosen agent: the ids in
#                                      $env:AGENT_SANDBOX_AGENTS (comma-separated; unset means claude)
#   So with Claude chosen, cd into a project and run `claude`, `claude --resume`, `claude "fix the bug"`, ...
#   - Every run gets a fresh sandbox that is deleted when the agent exits.
#   - Session history is saved on the host and restored into the next sandbox, so --resume works.
#   - Several windows (same or different folders) each get their own sandbox.
#
# Defaults: $env:AGENT_SANDBOX_CLAUDE_MODEL, $env:AGENT_SANDBOX_CLAUDE_EFFORT and
# $env:AGENT_SANDBOX_CLAUDE_PERMISSION_MODE override the ones in sandbox/setup.sh; set one to
# 'unset' to keep the sandbox's own setting. Their old CLAUDE_SANDBOX_* names still work for now.
#   $env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION = '1'   OpenCode uses your Claude subscription
#                                    through claude-agent (README: "Claude subscription in OpenCode")
#
# Earlier sessions from every project are mounted read-only so the agent can look things up in them.
#   $env:AGENT_SANDBOX_SHARE_HISTORY    = '0'        # keep them out (this folder's own sessions are still restored)
#
# $env:AGENT_SANDBOX_OPENCODE_PERMISSION_MODE: 'auto' (default) has a model judge each of
# OpenCode's actions (allow, ask or deny); 'allow' or 'unset' keeps the sandbox's allow-all.
#
# $env:AGENT_SANDBOX_OPENCODE_MODEL = '<provider>/<model>' is OpenCode's default model; not set,
# setup picks one that works (README: "OpenCode's model and providers"); 'unset' keeps OpenCode's own.
#
# $env:AGENT_SANDBOX_OLLAMA = '<host>:<port>' gives OpenCode an ollama provider for that Ollama
# server (localhost reaches this machine). sandbox/setup.sh warns and skips it when the server is down.
#
# Escape hatches:
#   <id>-local ...                  run the agent on the host (defined only if it is installed there)
#   claude.exe ...                  the same, even when claude-local isn't defined
#   $env:AGENT_SANDBOX_NO_SANDBOX = '1'   make `<id>` use the host for this shell session (its old
#                                         name CLAUDE_NO_SANDBOX still works for now)

$script:AgentSandboxDir   = $PSScriptRoot
# Prefix for the lines users paste back when something goes wrong. Each launch adds the
# wrapper's commit, so a stale checkout shows at a glance.
$script:AgentSandboxTag   = 'agent-sandbox'
# The history store: one folder per agent and project, history\<agent>\<key>.
$script:AgentSandboxStore = Join-Path $env:LOCALAPPDATA 'agent-sandbox' | Join-Path -ChildPath 'history'
# Where Claude-Sandbox kept it, as history\claude-<key>. Moved at each start while it exists.
$script:AgentSandboxOldStore = Join-Path $env:LOCALAPPDATA 'claude-sandbox' | Join-Path -ChildPath 'history'

$script:AgentSandboxStateDir      = $HOME   # skill-sync markers; tests point this elsewhere
$script:AgentSandboxSkillTimeoutSec = 120
# Skill repos every sandbox gets in full, besides this repo's own skills/. Each is installed
# once; after that the daily `sbx skills update` keeps it current.
$script:AgentSandboxSkillRepos = @('mattpocock/skills')

# The agent table: every agent the wrapper can run, by sbx agent id, in table order. Host: its
# host binaries (alternatives split by '|', the first installed one wins; one may carry
# arguments, as 'docker agent'). Defines: whether it gets a plain `<id>` command (no for IDE
# launchers). Skills: kit (sbx mounts them) or copy (prepare copies them in). Settings: the user
# settings passed to sandbox/setup.sh. tests/agents.tsv holds the same table, which the bash
# wrapper must match too.
$script:AgentSandboxAgents = [ordered]@{
    claude = @{ Host = 'claude'; Defines = $true; Skills = 'kit'
                Settings = @('AGENT_SANDBOX_CLAUDE_MODEL', 'AGENT_SANDBOX_CLAUDE_EFFORT', 'AGENT_SANDBOX_CLAUDE_PERMISSION_MODE') }
    opencode = @{ Host = 'opencode'; Defines = $true; Skills = 'kit'
                  Settings = @('AGENT_SANDBOX_OPENCODE_PERMISSION_MODE', 'AGENT_SANDBOX_OLLAMA', 'AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION',
                               'AGENT_SANDBOX_OPENCODE_MODEL') }
    codex    = @{ Host = 'codex';    Defines = $true; Skills = 'kit'; Settings = @('AGENT_SANDBOX_OLLAMA') }
    copilot  = @{ Host = 'copilot';  Defines = $true; Skills = 'kit'; Settings = @('AGENT_SANDBOX_OLLAMA') }
    cursor   = @{ Host = 'cursor-agent|agent'; Defines = $false; Skills = 'kit'; Settings = @() }
    devin    = @{ Host = 'devin';    Defines = $true; Skills = 'kit'; Settings = @() }
    'docker-agent' = @{ Host = 'docker-agent|docker agent'; Defines = $true; Skills = 'copy'; Settings = @('AGENT_SANDBOX_OLLAMA') }
    droid    = @{ Host = 'droid';    Defines = $true; Skills = 'kit'; Settings = @() }
    kiro     = @{ Host = 'kiro-cli'; Defines = $false; Skills = 'copy'; Settings = @() }
}

# Settings renamed from Claude-Sandbox, new name = old name. The old name is read when the new
# one isn't set, with one warning per shell. Removed with the claude-sandbox.ps1 shim.
$script:AgentSandboxRenamed = [ordered]@{
    AGENT_SANDBOX_CLAUDE_MODEL           = 'CLAUDE_SANDBOX_MODEL'
    AGENT_SANDBOX_CLAUDE_EFFORT          = 'CLAUDE_SANDBOX_EFFORT'
    AGENT_SANDBOX_CLAUDE_PERMISSION_MODE = 'CLAUDE_SANDBOX_PERMISSION_MODE'
    AGENT_SANDBOX_SHARE_HISTORY          = 'CLAUDE_SANDBOX_SHARE_HISTORY'
    AGENT_SANDBOX_NO_SANDBOX             = 'CLAUDE_NO_SANDBOX'
}
# Old names already warned about in this shell. Kept when this file is loaded again.
if (-not $script:AgentSandboxWarned) { $script:AgentSandboxWarned = @{} }

function Get-AgentSandboxSetting {
    # A user setting's environment item, or $null if it isn't set: the new name, else its old
    # name (see $script:AgentSandboxRenamed).
    param([string]$Name)
    $item = Get-Item "env:$Name" -ErrorAction SilentlyContinue
    if ($null -eq $item -and $script:AgentSandboxRenamed.Contains($Name)) {
        $item = Get-Item "env:$($script:AgentSandboxRenamed[$Name])" -ErrorAction SilentlyContinue
    }
    $item
}

function Write-AgentSandboxRenamedWarning {
    # Once per shell, for each old setting that is set while its new name isn't.
    foreach ($new in $script:AgentSandboxRenamed.Keys) {
        $old = $script:AgentSandboxRenamed[$new]
        if ($script:AgentSandboxWarned.ContainsKey($old) -or (Test-Path "env:$new") -or -not (Test-Path "env:$old")) { continue }
        $script:AgentSandboxWarned[$old] = $true
        Write-Host "$($script:AgentSandboxTag): WARNING: $old is now $new. The old name still works for now; to keep it working, rename it where you set it." -ForegroundColor Yellow
    }
}

function Sync-AgentSandboxSkill {
    # Skill sync: make sure every skill in this repo's skills/, and every repo in
    # $script:AgentSandboxSkillRepos, is installed in sbx, and refresh installed skills at most
    # once a day. Never stops the agent from starting: a failed or stuck install prints how to
    # retry, and the next run tries again.
    # State in $script:AgentSandboxStateDir: .agent-sandbox-skills-added (installed skills and
    # skill repos, one per line) and .agent-sandbox-skills-updated (time of the last refresh).
    param([string]$RepoDir)
    $added = Join-Path $script:AgentSandboxStateDir '.agent-sandbox-skills-added'
    $stamp = Join-Path $script:AgentSandboxStateDir '.agent-sandbox-skills-updated'
    $sbx   = (Get-Command sbx -CommandType Application | Select-Object -First 1).Source

    # `sbx skills update` won't install new skills, only refresh installed ones, so a skill
    # added to the repo by `git pull` is installed here.
    $have = @(if (Test-Path $added) { Get-Content $added })
    $missing = @(Get-ChildItem -Directory (Join-Path $RepoDir 'skills') -ErrorAction SilentlyContinue |
        ForEach-Object Name | Where-Object { $have -notcontains $_ })
    foreach ($skill in $missing) {
        Add-AgentSandboxSkill $sbx $added $skill @('mookeyj79/Agent-Sandbox', '--skill', $skill)
    }
    foreach ($src in $script:AgentSandboxSkillRepos) {
        if ($have -notcontains $src) { Add-AgentSandboxSkill $sbx $added $src @($src) }
    }
    Invoke-AgentSandboxSkillPrune $sbx $RepoDir $added

    if (-not (Test-Path $stamp) -or (Get-Item $stamp -Force).LastWriteTime -lt (Get-Date).AddHours(-24)) {
        Set-Content -Path $stamp -Value (Get-Date -Format o)
        Start-Process $sbx -ArgumentList 'skills', 'update' -WindowStyle Hidden
    }
}

function Invoke-AgentSandboxSkillPrune {
    # Remove skills this repo installed that are no longer in its skills/ (deleted or renamed),
    # or every sandbox keeps loading them from sbx's store.
    # Only bare names in the added file are this repo's skills; owner/repo lines are skill repos.
    # The name is dropped from the added file whether or not `sbx skills rm` worked, so a skill
    # that was already removed by hand isn't retried on every run; a failure prints the command.
    # A skill that's already gone ("is not installed", docs/sbx-cli.md) counts as removed, quietly.
    param([string]$Sbx, [string]$RepoDir, [string]$Added)
    $skills = Join-Path $RepoDir 'skills'
    if (-not (Test-Path $skills -PathType Container) -or -not (Test-Path $Added)) { return }
    $stale = @(Get-Content $Added | Where-Object {
        $_ -and $_ -notmatch '/' -and -not (Test-Path (Join-Path $skills $_) -PathType Container) })
    foreach ($skill in $stale) {
        $out = (& $Sbx skills rm --force $skill --no-input 2>&1 | Out-String).TrimEnd()
        if ($LASTEXITCODE -ne 0 -and $out -notmatch 'is not installed') {
            if ($out) { Write-Host $out }
            Write-Host "$($script:AgentSandboxTag): couldn't remove skill $skill, which is no longer in this repo. To remove it: sbx skills rm $skill" -ForegroundColor Yellow
        }
        Set-Content -Path $Added -Value @(Get-Content $Added | Where-Object { $_ -ne $skill })
    }
}

function Invoke-AgentSandboxImagePrune {
    # Image cleanup: sbx keeps every image it has pulled, and never deletes one, so a new
    # sbx/claude image every few days adds up to tens of GB (docs/sbx-cli.md). Once a day, remove
    # each image no sandbox uses, running or stopped, unless it is its repository's newest: each
    # agent's kit (sbx/claude, sbx/opencode, ...) keeps its latest image, so starting another agent
    # never pulls it again. Called just after this window's sandbox is created, so the image it
    # runs on is in use and kept.
    # State in $script:AgentSandboxStateDir: .agent-sandbox-images-pruned (time of the last cleanup).
    $stamp = Join-Path $script:AgentSandboxStateDir '.agent-sandbox-images-pruned'
    if ((Test-Path $stamp) -and (Get-Item $stamp -Force).LastWriteTime -gt (Get-Date).AddHours(-24)) { return }
    Set-Content -Path $stamp -Value (Get-Date -Format o)
    $ids = @(Get-AgentSandboxUnusedImage)
    if (-not $ids) { return }
    Write-Host "$($script:AgentSandboxTag): removing $($ids.Count) unused sandbox images (checked once a day)" -ForegroundColor DarkGray
    foreach ($id in $ids) {
        & sbx template rm --force --no-input $id *> $null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "$($script:AgentSandboxTag): couldn't remove image $id. To try now: sbx template rm $id" -ForegroundColor Yellow
        }
    }
}

function Get-AgentSandboxImageAge {
    # Seconds in a CREATED age of `sbx df --verbose`, such as 3h or 2w; 0 (new) if unreadable.
    param([string]$Created)
    if ($Created -notmatch '^([0-9]+)(s|m|h|d|w|mo|y)$') { return [long]0 }
    $unit = @{ s = 1; m = 60; h = 3600; d = 86400; w = 604800; mo = 2592000; y = 31536000 }[$Matches[2]]
    [long]$Matches[1] * $unit
}

function Get-AgentSandboxUnusedImage {
    # Image IDs to remove, from the Images table of `sbx df --verbose`:
    # REPOSITORY TAG IMAGE-ID CREATED SIZE SHARED-SIZE UNIQUE-SIZE CONTAINERS. One image can show
    # on several rows (a tag and an untagged one, as sandbox-kit-assembled and the kit's
    # sbx/<agent>); it's in use if any of them has containers. An image counts in each of its
    # repositories but sandbox-kit-assembled, which every agent's kit shares, unless that is its
    # only one. It is kept if in use, or if no image in one of its repositories is newer by
    # CREATED. Read the way the bash wrapper reads it.
    $on = $false
    $used = @{}
    $age = @{}
    $repos = @{}
    $kit = @{}
    $order = [Collections.Generic.List[string]]::new()
    foreach ($line in @(& sbx df --verbose 2>$null)) {
        if ($line -match 'Images space usage') { $on = $true; continue }
        if ($line -match 'space usage') { $on = $false; continue }
        $f = -split $line
        if (-not $on -or $f.Count -lt 8 -or $f[2] -notmatch '^[0-9a-f]+$' -or $f[-1] -notmatch '^[0-9]+$') { continue }
        $id = $f[2]
        if (-not $age.ContainsKey($id)) { $order.Add($id); $age[$id] = Get-AgentSandboxImageAge $f[3]; $repos[$id] = @() }
        if ([int]$f[-1] -gt 0) { $used[$id] = $true }
        if ($f[0] -match 'sandbox-kit-assembled$') { $kit[$id] = $f[0] } else { $repos[$id] += $f[0] }
    }
    $newest = @{}
    foreach ($id in $order) {
        if (-not $repos[$id]) { $repos[$id] = @($kit[$id]) }
        foreach ($r in $repos[$id]) {
            if (-not $newest.ContainsKey($r) -or $age[$id] -lt $newest[$r]) { $newest[$r] = $age[$id] }
        }
    }
    foreach ($id in $order) {
        if ($used.ContainsKey($id)) { continue }
        if (-not @($repos[$id] | Where-Object { $age[$id] -eq $newest[$_] })) { $id }
    }
}

function Add-AgentSandboxSkill {
    # One `sbx skills add`, recorded in the added file if it worked. $What is the name recorded
    # and reported; $SbxArgs go after `sbx skills add`.
    # Empty stdin and a time limit, so a stuck install can't keep the agent from starting.
    # Runs with --no-input. If the skill is already installed (say, by an earlier manual
    # `sbx skills add`), sbx would ask before overwriting it; --no-input makes it fail with
    # "prompts are disabled by --no-input" instead. That's the only question it asks, so the
    # skill is there and counts as installed.
    param([string]$Sbx, [string]$Added, [string]$What, [string[]]$SbxArgs)
    $in  = New-TemporaryFile
    $log = New-TemporaryFile
    $err = New-TemporaryFile
    try {
        $p = Start-Process $Sbx -ArgumentList (@('skills', 'add') + $SbxArgs + '--no-input') -NoNewWindow -PassThru `
            -RedirectStandardInput $in -RedirectStandardOutput $log -RedirectStandardError $err
        $null = $p.Handle   # without this, ExitCode can come back empty
        if (-not $p.WaitForExit($script:AgentSandboxSkillTimeoutSec * 1000)) {
            # Whole tree: sbx (or a .cmd shim) may have started children that hold the logs open.
            try { $p.Kill($true) } catch { $p | Stop-Process -Force -ErrorAction SilentlyContinue }
            $null = $p.WaitForExit(5000)
            Write-Host "$($script:AgentSandboxTag): installing skill $What took over $($script:AgentSandboxSkillTimeoutSec)s, skipped." -ForegroundColor Yellow
            $timedOut = $true
        } else {
            $timedOut = $false
        }
        $out = (Get-Content $log, $err -Raw -ErrorAction SilentlyContinue) -join ''
        if (-not $timedOut -and ($p.ExitCode -eq 0 -or $out -match 'prompts are disabled by --no-input')) {
            Add-Content -Path $Added -Value $What
        } else {
            if ($out) { Write-Host $out.TrimEnd() }
            Write-Host "$($script:AgentSandboxTag): couldn't install skill $What, will retry next run. To try now: sbx skills add $($SbxArgs -join ' ')" -ForegroundColor Yellow
        }
    } finally {
        Remove-Item $in, $log, $err -ErrorAction SilentlyContinue
    }
}

# ---- History store ------------------------------------------------------------------------
# Session history lives on the host, one folder per agent and project, so --resume works across
# throwaway sandboxes. Callers only need: Get-AgentSandboxProjectKey, Get-AgentSandboxNewName,
# Initialize-AgentSandbox, Close-AgentSandbox (and Move-AgentSandboxLegacyHistory and
# Invoke-AgentSandboxMigration, for now). The sandbox name carries the agent and project key, so a
# leftover sandbox can be traced to its folder.

function Get-AgentSandboxProjectKey {
    # Project key for a folder: <leaf>-<hash>, with no agent in it. Must match the bash wrapper
    # exactly, since Git Bash and PowerShell share the history store (see tests/project-keys.tsv).
    param([string]$Path, [switch]$Legacy)
    $norm = ($Path -replace '/', '\').TrimEnd('\')
    # Lowercase A-Z only, as Git Bash's `tr` does. Before this matched, PowerShell lowercased
    # every letter (-Legacy), so a path with non-ASCII capitals got a different key.
    $norm = if ($Legacy) { $norm.ToLowerInvariant() }
            else { [regex]::Replace($norm, '[A-Z]', { param($m) $m.Value.ToLowerInvariant() }) }
    $sha  = [System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes($norm))
    $hash = (-join ($sha[0..3] | ForEach-Object { '{0:x2}' -f $_ }))
    $leaf = $norm.Substring($norm.LastIndexOfAny([char[]]'\/') + 1) -replace '[^a-z0-9-]+', '-'
    $leaf = $leaf.Trim('-')
    if ($leaf.Length -gt 24) { $leaf = $leaf.Substring(0, 24).TrimEnd('-') }
    if (-not $leaf) { $leaf = 'root' }
    "$leaf-$hash"
}

function Move-AgentSandboxLegacyHistory {
    # One-time move of a project's history saved under its -Legacy key (see
    # Get-AgentSandboxProjectKey), so --resume still finds it. Only when the new folder doesn't
    # exist yet; otherwise both are left alone.
    param([string]$Path)
    $claude = Join-Path $script:AgentSandboxStore 'claude'
    $new = Join-Path $claude (Get-AgentSandboxProjectKey $Path)
    $old = Join-Path $claude (Get-AgentSandboxProjectKey $Path -Legacy)
    if ($old -ne $new -and (Test-Path $old) -and -not (Test-Path $new)) {
        Move-Item $old $new -ErrorAction SilentlyContinue
    }
}

function Get-AgentSandboxNewName {
    # A fresh sandbox name: <agent>-<key>-<4 random chars>, so several windows can share a folder.
    param([string]$Agent, [string]$Key)
    "$Agent-$Key-" + (-join ((48..57) + (97..122) | Get-Random -Count 4 | ForEach-Object { [char]$_ }))
}

function Get-AgentSandboxAgent {
    # The agent a sandbox runs, from its name, or $null if the sandbox isn't one of ours. Every id
    # in the table is tried, longest first, so an id that starts another one can't take its
    # sandboxes. Sandboxes from the wrappers before the rename were claude-<leaf>-<hash>[-<rand>]:
    # the same shape, so a leftover one is claude's too. (Names without the random part come from
    # older versions still.)
    param([string]$Sandbox)
    foreach ($id in @($script:AgentSandboxAgents.Keys | Sort-Object { $_.Length } -Descending)) {
        if ($Sandbox -cmatch "^$([regex]::Escape($id))-(.+-[0-9a-f]{8})(-[a-z0-9]{4})?$") { return $id }
    }
    $null
}

function Get-AgentSandboxStore {
    # The history store folder a sandbox saves to, history\<agent>\<key>, or $null if the sandbox
    # isn't one of ours.
    param([string]$Sandbox)
    $id = Get-AgentSandboxAgent $Sandbox
    if (-not $id) { return $null }
    $null = $Sandbox.Substring($id.Length + 1) -cmatch '^(.+-[0-9a-f]{8})(-[a-z0-9]{4})?$'
    Join-Path $script:AgentSandboxStore $id | Join-Path -ChildPath $Matches[1]
}

# ---- Moving Claude-Sandbox's data (removed with the claude-sandbox.ps1 shim) -------------

function Invoke-AgentSandboxMigration {
    # Before the rename the history store was claude-sandbox\history\claude-<key> and the state
    # files were .claude-sandbox-*. This runs at every start while any of them exist, since a
    # window still on the old wrapper writes them again when it closes; every step is safe to
    # repeat. A folder that can't be moved is reported with the command to move it by hand, kept,
    # and tried again next start: a source is deleted only once everything in it is in place.
    $old = $script:AgentSandboxOldStore
    if (Test-Path -LiteralPath $old -PathType Container) {
        foreach ($src in @(Get-ChildItem -LiteralPath $old -Directory -Filter 'claude-*')) {
            $from = $src.FullName
            $to = Join-Path $script:AgentSandboxStore 'claude' | Join-Path -ChildPath $src.Name.Substring(7)
            $how = if (Test-Path -LiteralPath $to) {
                "robocopy `"$from`" `"$to`" /E /XC /XN /XO; Remove-Item -Recurse -Force `"$from`""
            } else { "Move-Item `"$from`" `"$to`"" }
            if (-not (Move-AgentSandboxStore $from $to)) {
                Write-Host "$($script:AgentSandboxTag): WARNING: couldn't move saved history from $from to $to; starting anyway, and the next start will retry. To move it by hand: $how" -ForegroundColor Yellow
            }
        }
        # Only once empty: whatever couldn't be moved stays where the next start finds it.
        foreach ($dir in $old, (Split-Path $old)) {
            if (@(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue).Count -gt 0) { break }
            Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
        }
    }
    Move-AgentSandboxStateFile
}

function Move-AgentSandboxStore {
    # Move one old store folder to its new place, or merge it into what's there: files the target
    # lacks are copied in, and the newer history.jsonl wins. Returns $false, leaving the source,
    # if any of it didn't work.
    param([string]$Source, [string]$Target)
    try {
        if (-not (Test-Path -LiteralPath $Target)) {
            New-Item -ItemType Directory -Force -Path (Split-Path $Target) -ErrorAction Stop | Out-Null
            Move-Item -LiteralPath $Source -Destination $Target -ErrorAction Stop
            return $true
        }
        if (-not (Test-Path -LiteralPath $Target -PathType Container)) { return $false }
        $root = (Get-Item -LiteralPath $Source -Force).FullName
        foreach ($f in @(Get-ChildItem -LiteralPath $Source -Recurse -File -Force)) {
            $rel = $f.FullName.Substring($root.Length).TrimStart('\', '/')
            $dst = Join-Path $Target $rel
            if (Test-Path -LiteralPath $dst) {
                if ($rel -ne 'history.jsonl' -or (Get-Item -LiteralPath $dst -Force).LastWriteTime -ge $f.LastWriteTime) { continue }
            }
            New-Item -ItemType Directory -Force -Path (Split-Path $dst) -ErrorAction Stop | Out-Null
            Copy-Item -LiteralPath $f.FullName -Destination $dst -Force -ErrorAction Stop
        }
        Remove-Item -LiteralPath $Source -Recurse -Force -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Move-AgentSandboxStateFile {
    # Rename .claude-sandbox-* to .agent-sandbox-*, so skill sync and the image cleanup carry on
    # where they were. If both exist, a window on the old wrapper wrote the old one since: the
    # skills both list are kept, and the newer time stamp.
    foreach ($name in 'skills-added', 'skills-updated', 'images-pruned') {
        $old = Join-Path $script:AgentSandboxStateDir ".claude-sandbox-$name"
        $new = Join-Path $script:AgentSandboxStateDir ".agent-sandbox-$name"
        if (-not (Test-Path -LiteralPath $old -PathType Leaf)) { continue }
        if (-not (Test-Path -LiteralPath $new) -or
            ($name -ne 'skills-added' -and (Get-Item -LiteralPath $old -Force).LastWriteTime -gt (Get-Item -LiteralPath $new -Force).LastWriteTime)) {
            Move-Item -LiteralPath $old -Destination $new -Force -ErrorAction SilentlyContinue
            continue
        }
        if ($name -eq 'skills-added') {
            $have = @(Get-Content -LiteralPath $new)
            $extra = @(Get-Content -LiteralPath $old | Where-Object { $_ -and $have -notcontains $_ })
            if ($extra) { Add-Content -LiteralPath $new -Value $extra }
        }
        Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
    }
}

# Where a new sandbox gets this repo's sandbox/ folder, with the project's history in history/.
# sandbox/setup.sh finds everything relative to itself, so this is the one path both sides share.
$script:AgentSandboxStage = '/tmp/agent-sandbox'

function ConvertTo-AgentSandboxSetting {
    # One user setting for sandbox/setup.sh: 'NAME-' if the variable isn't set, else
    # 'NAME=<value>' (so "set but empty", possible from PowerShell 7.5, survives as 'NAME=').
    param([string]$Name)
    $item = Get-AgentSandboxSetting $Name
    if ($null -ne $item) { "$Name=$($item.Value)" } else { "$Name-" }
}

function Initialize-AgentSandbox {
    # Prepare a new sandbox: copy in sandbox/ and the project's history, then run setup once with
    # the agent's settings. Returns $false, having said why, if any step failed; the agent
    # shouldn't start in a half-prepared sandbox.
    param([string]$Sandbox)
    $id = Get-AgentSandboxAgent $Sandbox
    $store = Get-AgentSandboxStore $Sandbox
    New-Item -ItemType Directory -Force -Path $store | Out-Null
    # sandbox/ first: copied to a path that doesn't exist yet, it lands as the folder itself.
    & sbx cp (Join-Path $script:AgentSandboxDir 'sandbox') "${Sandbox}:$($script:AgentSandboxStage)" *> $null
    $ok = $LASTEXITCODE -eq 0
    if ($ok) {
        & sbx cp $store "${Sandbox}:$($script:AgentSandboxStage)/history" *> $null
        $ok = $LASTEXITCODE -eq 0
    }
    if (-not $ok) {
        Write-Host "$($script:AgentSandboxTag): ERROR: couldn't copy setup files and history into $Sandbox, so $id wasn't started. Run it again to retry." -ForegroundColor Red
        return $false
    }
    if ($script:AgentSandboxAgents[$id].Skills -eq 'copy' -and -not (Copy-AgentSandboxSkill $Sandbox)) {
        Write-Host "$($script:AgentSandboxTag): ERROR: couldn't copy the host's skills into $Sandbox, so $id wasn't started. Run it again to retry; to see why, run: sbx skills ls" -ForegroundColor Red
        return $false
    }
    $settings = @(foreach ($v in $script:AgentSandboxAgents[$id].Settings) { ConvertTo-AgentSandboxSetting $v })
    if ($id -eq 'opencode') {
        $secrets = Get-AgentSandboxSecret $Sandbox
        if ($null -ne $secrets) { $settings += "SBX_SECRETS=$secrets" }
    }
    Copy-AgentSandboxSubscriptionIn $Sandbox $id
    # setup.sh reports progress on stderr; its stdout is for requests to the wrapper.
    $said = @(& sbx exec $Sandbox bash "$($script:AgentSandboxStage)/setup.sh" --agent $id @settings)
    $rc = $LASTEXITCODE
    Write-AgentSandboxSetupSaid $Sandbox $said
    if ($rc -ne 0) {
        Write-Host "$($script:AgentSandboxTag): ERROR: setting up $Sandbox failed (see above), so $id wasn't started. Run it again to retry." -ForegroundColor Red
        return $false
    }
    return $true
}

function Get-AgentSandboxSecret {
    # The host's sbx secrets that reach $Sandbox, for OpenCode's setup to tell which providers have
    # a real key: the global rows of `sbx secret ls` and those scoped to $Sandbox
    # (docs/sbx-cli.md), as '<name>[:oauth],...', :oauth for '(oauth configured)'. $null if sbx
    # couldn't list them.
    param([string]$Sandbox)
    $list = @(& sbx secret ls 2>$null)
    if ($LASTEXITCODE -ne 0) { return $null }
    $names = [Collections.Generic.List[string]]::new()
    $on = $false
    foreach ($line in $list) {
        $words = @("$line".Trim() -split '\s+', 4)
        if (-not $on) { $on = $words[0] -eq 'SCOPE' -and $words.Count -ge 3 -and $words[2] -eq 'NAME'; continue }
        if ($words.Count -lt 4 -or ($words[0] -ne '(global)' -and $words[0] -ne $Sandbox)) { continue }
        $name = if ($words[3].StartsWith('(oauth configured)')) { "$($words[2]):oauth" } else { $words[2] }
        if (-not $names.Contains($name)) { $names.Add($name) }
    }
    $names -join ','
}

function Copy-AgentSandboxSkill {
    # For an agent whose kit doesn't mount sbx's skills store: copy the store into the staging
    # skills/, from where sandbox/setup.sh puts it in the agent's own skills folder. The store is
    # the STORE column of `sbx skills ls` (docs/sbx-cli.md): each row is a skill name, which has no
    # spaces, then the store path, which can. No skills installed means nothing to copy. Returns
    # $false if sbx couldn't list the skills or the copy failed.
    param([string]$Sandbox)
    $list = @(& sbx skills ls 2>$null)
    if ($LASTEXITCODE -ne 0) { return $false }
    $store = $null
    $on = $false
    foreach ($line in $list) {
        $words = @("$line".Trim() -split '\s+', 2)
        if (-not $on) { $on = $words[0] -eq 'SKILL' -and $words.Count -eq 2 -and $words[1] -eq 'STORE'; continue }
        if ($words.Count -eq 2 -and $words[1]) { $store = $words[1].Trim(); break }
    }
    if (-not $store) { return $true }
    & sbx cp $store "${Sandbox}:$($script:AgentSandboxStage)/skills" *> $null
    return $LASTEXITCODE -eq 0
}

function Write-AgentSandboxSetupSaid {
    # What sandbox/setup.sh printed on stdout while preparing $Sandbox: claude-login-needed asks
    # for the login warning, which only the wrapper can give (it knows the sandbox's name).
    # Anything else is passed on.
    param([string]$Sandbox, [object[]]$Lines)
    foreach ($line in $Lines) {
        if ($line -ceq 'claude-login-needed') {
            Write-Host "$($script:AgentSandboxTag): WARNING: Claude isn't logged in in $Sandbox, so OpenCode's claude-agent models won't work until it is; OpenCode starts anyway. To log in, run this in a second terminal and finish in the browser: sbx exec -it $Sandbox claude auth login" -ForegroundColor Yellow
        } else {
            Write-Output $line | Out-Host
        }
    }
}

# Claude subscription (OpenCode). With $env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION = '1',
# OpenCode runs on the user's Claude subscription through its claude-agent provider, which runs
# claude inside the sandbox. Its login and a cached claude binary for the sandbox live in a
# per-user folder beside the history store, never in it: prepare copies them in, close keeps what
# the sandbox's save step wrote. The host's own Claude login is never copied in.
function Get-AgentSandboxSubscriptionDir {
    Join-Path $env:LOCALAPPDATA 'agent-sandbox' | Join-Path -ChildPath 'claude-subscription'
}

function Test-AgentSandboxSubscriptionOn {
    param([string]$Agent)
    $Agent -eq 'opencode' -and $env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION -eq '1'
}

function Copy-AgentSandboxSubscriptionIn {
    # Copy the saved login and claude into new sandbox $Sandbox running $Agent, if there are any.
    # A failed copy only warns: setup then installs claude and asks for a login.
    param([string]$Sandbox, [string]$Agent)
    if (-not (Test-AgentSandboxSubscriptionOn $Agent)) { return }
    $dir = Get-AgentSandboxSubscriptionDir
    if (-not (Test-Path $dir -PathType Container) -or -not (Get-ChildItem -Force $dir)) { return }
    & sbx cp $dir "${Sandbox}:$($script:AgentSandboxStage)/claude-subscription" *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "$($script:AgentSandboxTag): WARNING: couldn't copy the saved Claude login into $Sandbox; starting anyway, and OpenCode's claude-agent may need a new login (the next start retries)." -ForegroundColor Yellow
    }
}

function Get-AgentSandboxExpiresAt {
    # When the access token in Claude credentials file $Path expires (0 if unknown), which says
    # which of two saved logins is newer: a refresh moves expiresAt forward but leaves
    # refreshTokenExpiresAt where login set it (docs/sbx-cli.md), and rotates the refresh token,
    # so the older file's no longer works. Read the way the bash wrapper reads it.
    param([string]$Path)
    if (-not (Test-Path $Path)) { return [long]0 }
    $m = [regex]::Match((Get-Content -Raw $Path), '"expiresAt"\s*:\s*(\d+)')
    if ($m.Success) { return [long]$m.Groups[1].Value }
    [long]0
}

function Save-AgentSandboxSubscription {
    # Keep what $Sandbox's save step wrote to claude-subscription-out/: its claude, and its login
    # unless the one kept already expires later (another window may have saved a newer one).
    param([string]$Sandbox)
    if (-not (Test-AgentSandboxSubscriptionOn (Get-AgentSandboxAgent $Sandbox))) { return }
    $dir = Get-AgentSandboxSubscriptionDir
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "agent-sandbox-sub-$Sandbox"
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $keep = Join-Path $tmp 'keep'
    & sbx cp "${Sandbox}:$($script:AgentSandboxStage)/claude-subscription-out" $keep *> $null
    $ok = $LASTEXITCODE -eq 0 -and (Test-Path $keep -PathType Container)
    if ($ok) {
        try {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            $claude = Join-Path $keep 'claude'
            if (Test-Path $claude) { Copy-Item -Force $claude (Join-Path $dir 'claude') -ErrorAction Stop }
            $new = Join-Path $keep '.credentials.json'
            $kept = Join-Path $dir '.credentials.json'
            if ((Test-Path $new) -and (-not (Test-Path $kept) -or (Get-AgentSandboxExpiresAt $new) -gt (Get-AgentSandboxExpiresAt $kept))) {
                Copy-Item -Force $new $kept -ErrorAction Stop
            }
        } catch { $ok = $false }
    }
    if (-not $ok) {
        Write-Host "$($script:AgentSandboxTag): WARNING: couldn't keep the Claude login from $Sandbox, so the next OpenCode sandbox may ask for a new one (sbx exec -it <sandbox> claude auth login)." -ForegroundColor Yellow
    }
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

function Save-AgentSandboxHistory {
    # Save a sandbox's history into the store for its project: the agent's save step writes it to
    # the staging out/ (sandbox/setup.sh --save), which is then merged into the store. Returns
    # $false if the save step or the copy failed.
    param([string]$Sandbox)
    $id = Get-AgentSandboxAgent $Sandbox
    if (-not $id) { return $false }
    $store = Get-AgentSandboxStore $Sandbox
    & sbx exec $Sandbox bash "$($script:AgentSandboxStage)/setup.sh" --agent $id --save *> $null
    if ($LASTEXITCODE -ne 0) { return $false }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "agent-sandbox-$Sandbox"
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $tmp, $store | Out-Null
    $out = Join-Path $tmp 'out'
    & sbx cp "${Sandbox}:$($script:AgentSandboxStage)/out" $out *> $null
    $ok = $LASTEXITCODE -eq 0 -and (Test-Path $out -PathType Container)
    if ($ok) {
        # Merge (session files have unique names, so concurrent windows don't clobber each other)
        robocopy $out $store /E /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { $ok = $false }   # robocopy: 0-7 mean success, 8 and up mean failure
        $global:LASTEXITCODE = 0
    }
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    return $ok
}

function Close-AgentSandbox {
    # Close a sandbox: save its history, then delete it. If the save fails the sandbox is kept,
    # stopped, so the next run's sweep retries it; nothing is lost. Returns $true if deleted.
    param([string]$Sandbox)
    if (Save-AgentSandboxHistory $Sandbox) {
        Save-AgentSandboxSubscription $Sandbox
        & sbx rm --force $Sandbox *> $null
        return $true
    }
    & sbx stop $Sandbox *> $null
    Write-Host "$($script:AgentSandboxTag): WARNING: couldn't save history from $Sandbox, so the sandbox was kept. The next launch will retry. To give up on it and delete it: sbx rm --force $Sandbox" -ForegroundColor Yellow
    return $false
}

function Invoke-AgentSandboxSweep {
    # Sweep: close sandboxes left behind (window closed with X, crash).
    # Only *stopped* ones are touched; a running one may belong to another open window.
    $list = & sbx ls --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
    foreach ($s in @($list)) {
        if ($s.status -ne 'stopped' -or -not (Get-AgentSandboxAgent $s.name)) { continue }
        Write-Host "agent-sandbox: cleaning up leftover sandbox $($s.name)" -ForegroundColor DarkGray
        $null = Close-AgentSandbox $s.name
    }
}

function Test-AgentSandboxChosen {
    # Whether an agent is chosen: in $env:AGENT_SANDBOX_AGENTS (ids separated by commas or
    # spaces), which install writes. Unset means claude only.
    param([string]$Id)
    $chosen = if (Test-Path env:AGENT_SANDBOX_AGENTS) { $env:AGENT_SANDBOX_AGENTS } else { 'claude' }
    @($chosen -split '[,\s]+') -contains $Id
}

function Write-AgentSandboxUsageError {
    # One of agent-sandbox's usage errors: an error record with the tag, and $LASTEXITCODE 2.
    param([string]$Message)
    $global:LASTEXITCODE = 2
    Write-Error -Message "$($script:AgentSandboxTag): ERROR: $Message" -Category InvalidArgument
}

function agent-sandbox {
    # The entry point: agent-sandbox --agent <id> [args...]. Every argument after the id goes to
    # the agent unchanged. Nothing may come before --agent yet: that place is kept for wrapper flags.
    # A usage error is an error record plus $LASTEXITCODE 2, as close to bash's exit 2 as a function
    # gets without closing the user's shell, so a script can tell. The caller's
    # $ErrorActionPreference decides whether the error is thrown; $LASTEXITCODE is set first.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '')]
    param()
    $ids = @($script:AgentSandboxAgents.Keys)
    if ($args.Count -eq 0 -or $args[0] -cne '--agent') {
        if ($args -ccontains '--agent') {
            Write-AgentSandboxUsageError "'$($args[0])' before --agent is reserved for wrapper flags, and none exist yet. Put --agent first: agent-sandbox --agent <id> [args...]"
            return
        }
        # The list first: with $ErrorActionPreference = 'Stop' the error ends the function.
        Write-Host 'Agents (* = chosen, with their own <id> command):'
        foreach ($id in $ids) {
            if (Test-AgentSandboxChosen $id) { Write-Host "  * $id" } else { Write-Host "    $id" }
        }
        Write-AgentSandboxUsageError 'missing --agent. Run: agent-sandbox --agent <id> [args...]'
        return
    }
    $id = if ($args.Count -gt 1) { "$($args[1])" } else { '' }
    if (-not $id -or -not $script:AgentSandboxAgents.Contains($id)) {
        Write-AgentSandboxUsageError "unknown agent '$id'. Valid ids: $($ids -join ', ')"
        return
    }
    $rest = @(if ($args.Count -gt 2) { $args[2..($args.Count - 1)] })
    Invoke-AgentSandbox $id $rest
}

function Invoke-AgentSandbox {
    # One launch: agent $Agent in a fresh sandbox for the current folder, with $AgentArgs.
    param([string]$Agent, [object[]]$AgentArgs)
    if (-not (Get-Command sbx -CommandType Application -ErrorAction SilentlyContinue)) {
        $global:LASTEXITCODE = 127
        Write-Error "$($script:AgentSandboxTag): ERROR: 'sbx' not found. Install with: winget install -h Docker.sbx  (or use $Agent-local)"
        return
    }
    Write-AgentSandboxRenamedWarning

    $rev = $null
    if (Get-Command git -CommandType Application -ErrorAction SilentlyContinue) {
        $rev = & git -C $script:AgentSandboxDir rev-parse --short HEAD 2>$null
    }
    if (-not $rev) { $rev = 'unknown' }
    $script:AgentSandboxTag = "agent-sandbox ($rev)"

    Invoke-AgentSandboxMigration
    Sync-AgentSandboxSkill $script:AgentSandboxDir
    Invoke-AgentSandboxSweep

    $path = (Get-Location).ProviderPath
    Move-AgentSandboxLegacyHistory $path
    $name = Get-AgentSandboxNewName $Agent (Get-AgentSandboxProjectKey $path)

    # Read-only views of earlier sessions. sandbox/setup.sh tells the agent where they are.
    $mounts = @()
    if ((Get-AgentSandboxSetting AGENT_SANDBOX_SHARE_HISTORY).Value -ne '0') {
        # sbx asks before creating a missing mount folder, and with --no-input fails instead.
        New-Item -ItemType Directory -Force -Path $script:AgentSandboxStore | Out-Null
        $mounts += "${script:AgentSandboxStore}:/agent-sandbox-history:ro"
        $hostSessions = Join-Path $HOME '.claude\projects'
        if (Test-Path $hostSessions) { $mounts += "${hostSessions}:/claude-history-host:ro" }
    }

    Write-Host "$($script:AgentSandboxTag): starting $name" -ForegroundColor DarkGray
    $out = & sbx create --no-input --name $name $Agent $path @mounts 2>&1
    # sbx refuses a workspace that holds its own state: the home folder or anything above it.
    if ($LASTEXITCODE -ne 0 -and ($out | Out-String) -match 'overlaps Sandboxes configuration') {
        Write-Host "$($script:AgentSandboxTag): ERROR: $path can't be a sandbox workspace: it holds sbx's own settings and credentials (your home folder, or a folder above it). Run $Agent from a project folder, or $Agent-local to run it on the host." -ForegroundColor Red
        return
    }
    if ($LASTEXITCODE -ne 0 -and $mounts.Count -gt 0) {
        # Earlier sessions are a convenience: a bad mount shouldn't stop the agent from starting.
        Write-Host "$($script:AgentSandboxTag): couldn't mount earlier sessions, starting without them: $out" -ForegroundColor Yellow
        Write-Host "$($script:AgentSandboxTag): WARNING: these mounts need sbx 0.51.0 or newer. Check with: sbx version. Upgrade with: winget upgrade Docker.sbx" -ForegroundColor Yellow
        & sbx rm --force $name *> $null
        $out = & sbx create --no-input --name $name $Agent $path 2>&1
    }
    if ($LASTEXITCODE -ne 0) { $out | Write-Host; return }

    try {
        Invoke-AgentSandboxImagePrune
        if (-not (Initialize-AgentSandbox $name)) { return }

        # `sbx exec`, not `sbx run`: run always adds --dangerously-skip-permissions, which overrides
        # the permission mode set in settings.json. exec runs exactly the command we give it.
        $tty = if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { '-i' } else { '-it' }
        & sbx exec $tty $name bash "$($script:AgentSandboxStage)/launch.sh" --agent $Agent @AgentArgs
    }
    finally {
        Write-Host "agent-sandbox: saving history and removing $name" -ForegroundColor DarkGray
        $null = Close-AgentSandbox $name
    }
}

function Test-AgentSandboxDockerPlugin {
    # Whether Docker's CLI has plugin docker-$Name, by a look in the folders it loads plugins from
    # (not by running docker, which is slow and may start Docker Desktop).
    param([string]$Name)
    $config = if ($env:DOCKER_CONFIG) { $env:DOCKER_CONFIG } else { Join-Path $HOME '.docker' }
    $dirs = @((Join-Path $config 'cli-plugins'))
    foreach ($base in @($env:ProgramData, $env:ProgramFiles) | Where-Object { $_ }) { $dirs += Join-Path $base 'Docker' | Join-Path -ChildPath 'cli-plugins' }
    $dirs += '/usr/local/lib/docker/cli-plugins', '/usr/local/libexec/docker/cli-plugins', '/usr/lib/docker/cli-plugins',
             '/usr/libexec/docker/cli-plugins', '/Applications/Docker.app/Contents/Resources/cli-plugins'
    foreach ($d in $dirs) {
        foreach ($f in "docker-$Name.exe", "docker-$Name") {
            if (Test-Path -PathType Leaf (Join-Path $d $f)) { return $true }
        }
    }
    $false
}

function Get-AgentSandboxHostCommand {
    # The host command for an agent: the first of its row's host binaries that is installed, as
    # the binary's path followed by any arguments that go with it (as 'docker agent', which also
    # needs that Docker CLI plugin); $null if none is.
    param([string]$Agent)
    foreach ($alt in ($script:AgentSandboxAgents[$Agent].Host -split '\|')) {
        $words = @($alt -split ' ')
        if ($words[0] -eq 'docker' -and $words.Count -gt 1 -and -not (Test-AgentSandboxDockerPlugin $words[1])) { continue }
        $real = Get-Command $words[0] -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($real) { return , (@($real.Source) + @($words | Select-Object -Skip 1)) }
    }
    return $null
}

function Invoke-AgentSandboxHost {
    # Run an agent's host command with the given arguments; fails like a missing command if none
    # of its host binaries is installed.
    param([string]$Agent, [object[]]$AgentArgs)
    $cmd = Get-AgentSandboxHostCommand $Agent
    if (-not $cmd) {
        $first = ($script:AgentSandboxAgents[$Agent].Host -split '\|')[0]
        Get-Command $first -CommandType Application -ErrorAction Stop | Out-Null
    }
    $rest = @($cmd | Select-Object -Skip 1) + @($AgentArgs)
    & $cmd[0] @rest
}

function Invoke-AgentSandboxCommand {
    # What `<id>` runs: the same as agent-sandbox --agent <id>, or with
    # $env:AGENT_SANDBOX_NO_SANDBOX = '1' (or its old name CLAUDE_NO_SANDBOX) the host binary.
    param([string]$Agent, [object[]]$AgentArgs)
    Write-AgentSandboxRenamedWarning
    if ((Get-AgentSandboxSetting AGENT_SANDBOX_NO_SANDBOX).Value -eq '1') {
        Invoke-AgentSandboxHost $Agent $AgentArgs
        return
    }
    Invoke-AgentSandbox $Agent $AgentArgs
}

# `<id>` for each chosen agent whose row defines it: the same as agent-sandbox --agent <id>.
# `<id>-local` for each chosen agent: its host binary with the same arguments, defined only if one
# is installed, checked when this file is loaded, so open a new terminal after installing it.
# An agent that isn't chosen keeps its plain command as the host binary. Defined here, not in a
# function, so they land in the scope that loads this file.
foreach ($agentSandboxId in $script:AgentSandboxAgents.Keys) {
    $agentSandboxRow = $script:AgentSandboxAgents[$agentSandboxId]
    Remove-Item "function:$agentSandboxId-local" -ErrorAction SilentlyContinue
    if (-not (Test-AgentSandboxChosen $agentSandboxId)) {
        Remove-Item "function:$agentSandboxId" -ErrorAction SilentlyContinue
        continue
    }
    if ($agentSandboxRow.Defines) {
        Set-Item "function:$agentSandboxId" ([scriptblock]::Create("Invoke-AgentSandboxCommand '$agentSandboxId' `$args"))
    }
    if (Get-AgentSandboxHostCommand $agentSandboxId) {
        Set-Item "function:$agentSandboxId-local" ([scriptblock]::Create("Invoke-AgentSandboxHost '$agentSandboxId' `$args"))
    }
}
Remove-Variable agentSandboxId, agentSandboxRow -ErrorAction SilentlyContinue
