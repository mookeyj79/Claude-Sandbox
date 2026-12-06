# =============================================================================
#  install.ps1: the install for Windows (see GLOSSARY.md).
#
#    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/mookeyj79/Agent-Sandbox/main/install.ps1)))
#
#  or from a clone: powershell -ExecutionPolicy Bypass -File install.ps1
#  Runs in Windows PowerShell 5.1 or PowerShell 7.
#
#  First it asks which agents to choose (-Agents a,b chooses them instead, and
#  skips the question), so the rest needs no input. Then:
#
#    1. Windows Hypervisor Platform must be on; when it isn't, says how and stops
#    2. tools with winget: PowerShell 7, Git, the GitHub CLI and sbx
#    3. the clone: the one this script runs from, else AGENT_SANDBOX_DIR
#       (default ~\Agent-Sandbox, or an existing ~\Claude-Sandbox), cloned when
#       absent, fast-forwarded when not
#    4. sign-ins: gh auth login and sbx login, each only when not signed in
#    5. sandbox settings: sbx policy init balanced when there is no global
#       policy yet, and the github secret as the command 'gh auth token'
#    6. the wrapper in new shells: a marked block, with the chosen agents as
#       AGENT_SANDBOX_AGENTS, in Nowhere's local override
#       (~\.config\nowhere\local.ps1, with a 'goto as' bookmark) when Nowhere is
#       bootstrapped, else in PowerShell 7's profile, even when run from 5.1
#       (docs/adr/0003-install-is-nowhere-aware-not-nowhere-dependent.md)
#
#  Safe to re-run: a step that is already done is skipped, and the block is
#  rewritten in place (a block from before the rename to Agent-Sandbox too), with
#  the agents it holds asked about again. Steps 4 and 5 never stop the install: what they couldn't
#  do is listed at the end, with the commands to run. Anything else that fails
#  stops it with an error, without closing the window.
#
#  AGENT_SANDBOX_REPO points it at another remote. The tests move the home
#  folder and PowerShell 7's profile with AGENT_SANDBOX_HOME and
#  AGENT_SANDBOX_PROFILE, and set AGENT_SANDBOX_TTY to 'none' for no terminal
#  to ask in (any other value: there is one). Keep this file ASCII: 5.1 reads it as ANSI.
# =============================================================================
[CmdletBinding()]
param(
    # The agents to choose, replacing the current set, without asking: -Agents claude,opencode
    [string[]]$Agents,
    # Answer "Use your Claude subscription in OpenCode?" without asking: yes, or no
    [switch]$OpenCodeClaudeSubscription,
    [switch]$NoOpenCodeClaudeSubscription
)

$ErrorActionPreference = 'Stop'

$Tag = 'agent-sandbox install'
# Settings renamed from Claude-Sandbox: the old CLAUDE_SANDBOX_<name> is read when
# AGENT_SANDBOX_<name> isn't set, with a warning. Removed with the claude-sandbox.ps1 shim.
$Warned = @{}
function Get-InstallSetting([string]$Name) {
    $new = [Environment]::GetEnvironmentVariable("AGENT_SANDBOX_$Name")
    if ($new) { return $new }
    $old = [Environment]::GetEnvironmentVariable("CLAUDE_SANDBOX_$Name")
    if ($old -and -not $Warned.ContainsKey($Name)) {
        $Warned[$Name] = $true
        Write-Host "${Tag}: WARNING: CLAUDE_SANDBOX_$Name is now AGENT_SANDBOX_$Name. The old name still works for now; to keep it working, rename it where you set it." -ForegroundColor Yellow
    }
    $old
}
$Repo = Get-InstallSetting REPO
if (-not $Repo) { $Repo = 'https://github.com/mookeyj79/Agent-Sandbox.git' }
$InstallHome = Get-InstallSetting HOME
if (-not $InstallHome) { $InstallHome = $HOME }
$BeginMark = '# >>> agent-sandbox >>>'
$EndMark = '# <<< agent-sandbox <<<'
$OldBeginMark = '# >>> claude-sandbox >>>'   # the block from before the rename, replaced
$OldEndMark = '# <<< claude-sandbox <<<'
$OldUrl = 'https://github.com/mookeyj79/Claude-Sandbox.git'   # a clone's origin moves off it
$NewUrl = 'https://github.com/mookeyj79/Agent-Sandbox.git'
# The agents, in table order: id = host binary (the first of the row's host binaries). The
# wrappers hold the full table; tests/agents.tsv keeps all three in step.
$AgentTable = [ordered]@{ claude = 'claude'; opencode = 'opencode'; codex = 'codex'; copilot = 'copilot'; cursor = 'cursor-agent'
    devin = 'devin'; 'docker-agent' = 'docker-agent'; droid = 'droid'; kiro = 'kiro-cli' }
# Agents whose row defines no plain <id> command: on the host that name is their IDE's launcher.
$NoPlainCommand = @('cursor', 'kiro')
$SbxMin = [version]'0.51.0'
$Left = New-Object System.Collections.Generic.List[string]   # commands left for you, listed at the end

function Write-Step([string]$Message) { Write-Host "==> $Message" }
function Write-InstallWarning([string]$Message) { Write-Host "${Tag}: $Message" -ForegroundColor Yellow }
function Exit-Install([string]$Message) { throw "${Tag}: $Message" }

function Invoke-Quiet {
    # Runs a command with its output and errors captured as text. Windows PowerShell turns
    # redirected stderr into errors, which would stop the script, so errors don't stop here.
    param([scriptblock]$Command)
    $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = 0
    $text = & $Command 2>&1 | ForEach-Object { "$_" } | Out-String
    [pscustomobject]@{ Output = $text; ExitCode = $global:LASTEXITCODE }
}

function ConvertTo-Literal([string]$s) { "'" + $s.Replace("'", "''") + "'" }
function Test-Tool([string]$Name) { [bool](Get-Command $Name -ErrorAction SilentlyContinue) }

function ConvertTo-AgentSet {
    # The agents in $Answer (ids, and unless -IdsOnly their numbers too, separated by commas or
    # spaces), comma-separated in table order. Fails with .Bad, the first unknown entry, or with
    # .Bad empty when it names no agent.
    param([string]$Answer, [switch]$IdsOnly)
    $ids = @($AgentTable.Keys)
    $pick = @{}
    foreach ($item in ($Answer -split '[,\s]+')) {
        if (-not $item) { continue }
        $n = 0
        if (-not $IdsOnly -and [int]::TryParse($item, [ref]$n) -and $n -ge 1 -and $n -le $ids.Count) { $pick[$ids[$n - 1]] = $true }
        elseif ($ids -ccontains $item) { $pick[$item] = $true }
        else { return [pscustomobject]@{ Set = $null; Bad = $item } }
    }
    $set = @($ids | Where-Object { $pick[$_] }) -join ','
    [pscustomobject]@{ Set = $(if ($set) { $set } else { $null }); Bad = '' }
}
$agentList = @($AgentTable.Keys) -join ', '
$fromFlag = $PSBoundParameters.ContainsKey('Agents')
$chosen = $null
# Checked before any step runs, so a typo leaves nothing half done
if ($fromFlag) {
    $r = ConvertTo-AgentSet ($Agents -join ',') -IdsOnly
    if ($r.Bad) { Exit-Install "unknown agent '$($r.Bad)' in -Agents; the agents are: $agentList" }
    if (-not $r.Set) { Exit-Install "-Agents needs at least one agent; the agents are: $agentList" }
    $chosen = $r.Set
}

function Add-RegistryPath {
    # winget puts new tools on the machine and user PATH; pick them up in this session too.
    $sep = [IO.Path]::PathSeparator
    foreach ($scope in 'Machine', 'User') {
        $value = [Environment]::GetEnvironmentVariable('Path', $scope)
        if (-not $value) { continue }
        foreach ($dir in ([Environment]::ExpandEnvironmentVariables($value) -split ';')) {
            if ($dir -and (($env:PATH -split $sep) -notcontains $dir)) { $env:PATH = $env:PATH + $sep + $dir }
        }
    }
}

function Install-WingetTool([string]$Command, [string]$Id) {
    if (Test-Tool $Command) { return }
    Write-Step "installing $Id with winget"
    $global:LASTEXITCODE = 0
    winget install --id $Id --exact --silent --accept-package-agreements --accept-source-agreements | Out-Host
    if ($LASTEXITCODE -ne 0) {
        Exit-Install "winget couldn't install $Id (exit $LASTEXITCODE); run: winget install --id $Id --exact, then re-run"
    }
    Add-RegistryPath
    if (-not (Test-Tool $Command)) { Exit-Install "$Id is installed, but $Command isn't on PATH yet; open a new terminal and re-run" }
}

# --- Platform -------------------------------------------------------------------------
if (-not (Test-Tool winget)) {
    Exit-Install "winget not found. Install App Installer from the Microsoft Store, or follow Setup by hand in docs/setup.md."
}

# --- Agents ---------------------------------------------------------------------------
# Where the block goes (step 6) decides where the current set is read from.
$nowhereLocal = Join-Path $InstallHome '.config/nowhere/local.ps1'
$pwshProfile = Get-InstallSetting PROFILE
if (-not $pwshProfile) {
    $pwshProfile = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell\Microsoft.PowerShell_profile.ps1'
}
function Test-Nowhere {
    if (-not (Test-Path -LiteralPath $nowhereLocal)) { return $false }
    if ($env:NOWHERE_ROLE) { return $true }
    if ($env:NOWHERE_DIR -and (Test-Path -LiteralPath (Join-Path $env:NOWHERE_DIR 'bootstrap/bootstrap.ps1'))) { return $true }
    Test-Path -LiteralPath (Join-Path $InstallHome 'Nowhere/bootstrap/bootstrap.ps1')
}
$nowhere = Test-Nowhere
if ($nowhere) {
    $target = $nowhereLocal
    $files = @($nowhereLocal, $pwshProfile)   # the profile is Nowhere's stub, which bootstrap rewrites
    Write-Step 'Nowhere found: loading the wrapper from its local override'
} else {
    $target = $pwshProfile
    $files = @($pwshProfile)
}

function Read-TextFile([string]$Path) {
    # The text, its lines (the last one without its newline), its newline and its encoding, so
    # a rewrite keeps a BOM, UTF-16 or CRLF the file already had.
    $text = ''
    $encoding = New-Object Text.UTF8Encoding($false)
    if (Test-Path -LiteralPath $Path) {
        $reader = New-Object IO.StreamReader($Path, $encoding, $true)
        try { $text = $reader.ReadToEnd(); $encoding = $reader.CurrentEncoding } finally { $reader.Dispose() }
    }
    $newline = if ($text -match '\r\n') { "`r`n" } elseif ($text -match '\n') { "`n" } else { [Environment]::NewLine }
    $lines = New-Object System.Collections.Generic.List[string]
    if ($text) {
        $lines.AddRange([string[]]($text -split '\r?\n'))
        if ($lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }
    }
    [pscustomobject]@{ Text = $text; Lines = $lines; Newline = $newline; Encoding = $encoding }
}

function Get-OutsideBlock($Lines) {
    # Each line outside our block and the old one, with its line number. A block's first line
    # comes back too, marked .Block, so a rewrite can put the new block where it was.
    $end = $null
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($end) { if ($Lines[$i] -eq $end) { $end = $null }; continue }
        if ($Lines[$i] -eq $BeginMark) { $end = $EndMark }
        elseif ($Lines[$i] -eq $OldBeginMark) { $end = $OldEndMark }
        [pscustomobject]@{ Number = $i + 1; Text = $Lines[$i]; Block = [bool]$end }
    }
}

function Get-RecordedAgent([string]$Path) {
    # The set recorded in our block in the file, as written there; $null when there is none
    $inBlock = $false
    foreach ($l in (Read-TextFile $Path).Lines) {
        if ($l -eq $BeginMark) { $inBlock = $true; continue }
        if ($inBlock -and $l -eq $EndMark) { $inBlock = $false; continue }
        if ($inBlock -and $l -match '^\$env:AGENT_SANDBOX_AGENTS\s*=\s*(.*)$') { return $Matches[1].Trim().Trim("'", '"') }
    }
}
$recorded = Get-RecordedAgent $target

$tty = Get-InstallSetting TTY
$haveTerminal = if ($tty) { $tty -ne 'none' } else { [Environment]::UserInteractive -and -not [Console]::IsInputRedirected }
if ($fromFlag) {
    Write-Step "agents: $chosen (from -Agents)"
} elseif ($haveTerminal) {
    # Ticked: the recorded set, else claude and the agents found on the host
    $ticked = $recorded
    if (-not $ticked) {
        $found = @('claude') + @($AgentTable.Keys | Where-Object { Test-Tool $AgentTable[$_] })
        $ticked = (ConvertTo-AgentSet ($found -join ',')).Set
    }
    Write-Host 'Which agents do you want? Each one gets a command that runs it in a sandbox.'
    $i = 0
    foreach ($id in $AgentTable.Keys) {
        $i++
        $mark = if ((",$ticked," -split ',') -ccontains $id) { 'x' } else { ' ' }
        $note = if (Test-Tool $AgentTable[$id]) { '  (installed here)' } else { '' }
        Write-Host "  [$mark] $i) $id$note"
    }
    while (-not $chosen) {
        Write-Host "Numbers or ids, separated by commas (Enter keeps $ticked): " -NoNewline
        $answer = Read-Host
        if (-not "$answer".Trim()) { $chosen = $ticked; break }
        $r = ConvertTo-AgentSet $answer
        if ($r.Set) { $chosen = $r.Set }
        elseif ($r.Bad) { Write-Host "unknown agent '$($r.Bad)'; the agents are: $agentList" }
        else { Write-Host 'choose at least one agent' }
    }
    Write-Step "agents: $chosen"
} else {
    $chosen = if ($recorded) { $recorded } else { 'claude' }
    Write-Step "agents: keeping $chosen (no terminal to ask in; choose them with -Agents id,id...)"
}

function Write-NoPlainCommand {
    # Say which chosen agents get no plain <id> command, and how to run them instead.
    foreach ($id in $NoPlainCommand) {
        if ((",$chosen," -split ',') -ccontains $id) {
            Write-Step "$id has no plain '$id' command, which stays your IDE's; run it with: agent-sandbox --agent $id (or $id-local on this machine)"
        }
    }
}
Write-NoPlainCommand

# Claude subscription in OpenCode: asked once when both claude and opencode are chosen (the
# switches answer it instead); the current value is the default. Without a terminal or a switch,
# or with only one of them chosen, the current value is kept.
function Get-RecordedSubscription([string]$Path) {
    $inBlock = $false
    foreach ($l in (Read-TextFile $Path).Lines) {
        if ($l -eq $BeginMark) { $inBlock = $true; continue }
        if ($inBlock -and $l -eq $EndMark) { $inBlock = $false; continue }
        if ($inBlock -and $l -match '^\$env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION\s*=\s*(.*)$') { return $Matches[1].Trim().Trim("'", '"') }
    }
}
if ($OpenCodeClaudeSubscription) { $subscription = $true }
elseif ($NoOpenCodeClaudeSubscription) { $subscription = $false }
else {
    $subscription = (Get-RecordedSubscription $target) -eq '1'
    $both = (($chosen -split ',') -ccontains 'claude') -and (($chosen -split ',') -ccontains 'opencode')
    if ($both -and $haveTerminal) {
        $hint = if ($subscription) { 'Y/n' } else { 'y/N' }
        while ($true) {
            Write-Host "Use your Claude subscription in OpenCode? [$hint] " -NoNewline
            $answer = "$(Read-Host)".Trim()
            if (-not $answer) { break }
            if ($answer -match '^(y|yes)$') { $subscription = $true; break }
            if ($answer -match '^(n|no)$') { $subscription = $false; break }
            Write-Host 'answer y or n'
        }
    }
}

# --- 1. Windows Hypervisor Platform ---------------------------------------------------
Write-Step 'checking Windows Hypervisor Platform'
$feature = Get-CimInstance -ClassName Win32_OptionalFeature -Filter "Name='HypervisorPlatform'"
if (-not $feature -or $feature.InstallState -ne 1) {
    Exit-Install "Windows Hypervisor Platform is off, and sbx needs it. From an elevated PowerShell run: Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All ; then reboot and re-run."
}

# --- 2. Tools -------------------------------------------------------------------------
if ($PSVersionTable.PSVersion.Major -lt 7) { Install-WingetTool pwsh Microsoft.PowerShell }
Install-WingetTool git Git.Git
Install-WingetTool gh GitHub.cli
Install-WingetTool sbx Docker.sbx
$sbxVersion = (Invoke-Quiet { sbx version }).Output
if ($sbxVersion -match '(\d+\.\d+\.\d+)' -and [version]$Matches[1] -lt $SbxMin) {
    Write-InstallWarning "sbx $($Matches[1]) is older than $SbxMin, which the wrappers need; update it (README: Updating)"
}

# --- 3. The clone ---------------------------------------------------------------------
$self = $null
if ($PSCommandPath) {
    $here = Split-Path -Parent $PSCommandPath
    if (Test-Path -LiteralPath (Join-Path $here 'agent-sandbox.ps1')) { $self = $here }
}
if ($self) {
    $Dir = $self
    Write-Step "using the clone at $Dir"
} else {
    $Dir = Get-InstallSetting DIR
    if (-not $Dir) {
        $Dir = Join-Path $InstallHome 'Agent-Sandbox'
        $old = Join-Path $InstallHome 'Claude-Sandbox'   # the clone from before the rename, kept where it is
        if (-not (Test-Path -LiteralPath $Dir) -and (Test-Path -LiteralPath (Join-Path $old '.git')) -and
            ((Test-Path -LiteralPath (Join-Path $old 'agent-sandbox.ps1')) -or (Test-Path -LiteralPath (Join-Path $old 'claude-sandbox.ps1')))) {
            $Dir = $old
            Write-Step "reusing your clone at $Dir (from before the rename to Agent-Sandbox)"
        }
    }
    if (Test-Path -LiteralPath (Join-Path $Dir '.git')) {
        # Only the exact old URL moves: a fork or a mirror is left alone
        if ((Invoke-Quiet { git -C $Dir config --get remote.origin.url }).Output.Trim() -ceq $OldUrl) {
            Write-Step "pointing $Dir's origin at $NewUrl, the repo's new name"
            $r = Invoke-Quiet { git -C $Dir remote set-url origin $NewUrl }
            if ($r.ExitCode -ne 0) { Write-Host $r.Output; Exit-Install "couldn't change $Dir's origin; run: git -C $Dir remote set-url origin $NewUrl, then re-run" }
        }
        Write-Step "updating $Dir"
        $r = Invoke-Quiet { git -C $Dir pull --ff-only }
        if ($r.ExitCode -ne 0) { Write-Host $r.Output; Exit-Install "couldn't fast-forward $Dir; sort it out by hand, then re-run" }
    } elseif (Test-Path -LiteralPath $Dir) {
        Exit-Install "$Dir exists and isn't a git clone; move it or set AGENT_SANDBOX_DIR, then re-run"
    } else {
        Write-Step "cloning Agent-Sandbox into $Dir"
        $r = Invoke-Quiet { git clone $Repo $Dir }
        if ($r.ExitCode -ne 0) { Write-Host $r.Output; Exit-Install 'git clone failed; fix the error above and re-run' }
    }
    $Dir = (Resolve-Path -LiteralPath $Dir).ProviderPath
}
$Wrapper = Join-Path $Dir 'agent-sandbox.ps1'
if (-not (Test-Path -LiteralPath $Wrapper)) { Exit-Install "$Dir has no agent-sandbox.ps1; is it an Agent-Sandbox clone?" }

# --- 4. Sign-ins ----------------------------------------------------------------------
if ((Invoke-Quiet { gh auth status }).ExitCode -eq 0) {
    Write-Step 'GitHub: signed in'
} else {
    Write-Step 'signing in to GitHub (gh auth login)'
    $global:LASTEXITCODE = 0
    gh auth login
    if ($LASTEXITCODE -ne 0) { Write-InstallWarning "gh auth login didn't finish" }
}
$ghOk = (Invoke-Quiet { gh auth status }).ExitCode -eq 0
if (-not $ghOk) { $Left.Add('gh auth login') }

# sbx has no status command; sbx diagnose reports both the sign-in and the global policy.
function Get-SbxDiagnosis { (Invoke-Quiet { sbx diagnose }).Output }
$authPattern = '(?m)Authentication\s+\S+\s+authenticated\s*$'
$policyPattern = '(?m)Global network policy\s+\S+\s+initialized\s*$'

Write-Step 'checking sbx (sbx diagnose)'
$diagnosis = Get-SbxDiagnosis
if ($diagnosis -match $authPattern) {
    Write-Step 'Docker: signed in'
} else {
    Write-Step 'signing in to Docker (sbx login)'
    $global:LASTEXITCODE = 0
    sbx login
    if ($LASTEXITCODE -eq 0) { $diagnosis = Get-SbxDiagnosis } else { Write-InstallWarning "sbx login didn't finish" }
}

# --- 5. Sandbox settings --------------------------------------------------------------
$secretCmd = "sbx secret set github --command 'gh auth token' -f"
if ($diagnosis -notmatch $authPattern) {
    $Left.Add('sbx login')
    $Left.Add('sbx policy init balanced   # skip it if sbx diagnose says the global network policy is initialized')
    $Left.Add($secretCmd)
} else {
    if ($diagnosis -match $policyPattern) {
        Write-Step 'network policy: already set'
    } else {
        Write-Step 'setting the network policy (sbx policy init balanced)'
        $r = Invoke-Quiet { sbx policy init balanced --no-input }
        if ($r.ExitCode -ne 0) { Write-Host $r.Output; Write-InstallWarning 'sbx policy init failed'; $Left.Add('sbx policy init balanced') }
    }
    if ($ghOk) {
        # Stored as a command, so sbx reads the current token itself and a new token needs nothing.
        Write-Step "giving sandboxes GitHub access (the github secret, as 'gh auth token')"
        $r = Invoke-Quiet { sbx secret set github --command 'gh auth token' -f --no-input }
        if ($r.ExitCode -ne 0) { Write-Host $r.Output; Write-InstallWarning "couldn't store the github secret"; $Left.Add($secretCmd) }
    } else {
        $Left.Add("$secretCmd   # after gh auth login")
    }
}

# --- 6. The wrapper in new shells -----------------------------------------------------
function Test-SameClone([string]$Path) {
    $p = $Path
    foreach ($prefix in '~', '$HOME', '${HOME}', '$env:USERPROFILE', '$env:HOME') {
        if ($p.StartsWith($prefix + '\') -or $p.StartsWith($prefix + '/')) { $p = $InstallHome + $p.Substring($prefix.Length); break }
    }
    $d = Split-Path -Parent $p
    if (-not $d -or -not (Test-Path -LiteralPath $d)) { return $false }
    $full = { param($x) [IO.Path]::GetFullPath($x).TrimEnd('\', '/') }
    (& $full (Resolve-Path -LiteralPath $d).ProviderPath) -eq (& $full $Dir)
}

$loaded = $false
$loadedAt = 0
foreach ($f in $files) {
    foreach ($line in (Get-OutsideBlock (Read-TextFile $f).Lines)) {
        if ($line.Block -or $line.Text -notmatch '^\s*\.\s+(.*(agent|claude)-sandbox\.ps1)\S*\s*(#.*)?$') { continue }
        $path = $Matches[1].Trim().Trim("'", '"')
        if (-not (Test-SameClone $path)) {
            Exit-Install "$f already loads a wrapper from another clone ($path, line $($line.Number)). Remove that line, or re-run with AGENT_SANDBOX_DIR set to that clone."
        }
        if ($f -eq $target) {
            $loaded = $true
            if (-not $loadedAt) { $loadedAt = $line.Number }
            if ($path -like '*claude-sandbox.ps1') {
                Write-InstallWarning "$f line $($line.Number) loads the old claude-sandbox.ps1, which still works for now but goes away in a later release. Edit it by hand: replace that line with: . $(ConvertTo-Literal $Wrapper)"
            }
        } else {
            Write-InstallWarning "$f also loads the wrapper (line $($line.Number)). Nowhere's bootstrap rewrites that file, so the line will be lost then; the local override loads it now, so remove that line."
        }
    }
}

$body = New-Object System.Collections.Generic.List[string]
$body.Add('$env:AGENT_SANDBOX_AGENTS = ' + (ConvertTo-Literal $chosen))   # read by the wrapper as it loads, so before it
if ($subscription) { $body.Add('$env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION = ''1''') }
if ($loaded) {
    Write-Step "$target already loads the wrapper; leaving that line as it is"
} else {
    $body.Add('. ' + (ConvertTo-Literal $Wrapper))
}
if ($nowhere) {
    $body.Add('if ($NowhereGotoBookmarks -isnot [hashtable]) { $NowhereGotoBookmarks = @{} }')
    $body.Add('$NowhereGotoBookmarks[''as''] = ' + (ConvertTo-Literal $Dir))
}
$block = [string[]](@($BeginMark, "# Written by Agent-Sandbox's install.ps1; re-running it rewrites this block.") + $body + @($EndMark))

# Replace our block in the file (or the old claude-sandbox one) with $block, where the first one
# was. When the wrapper is loaded by a line of your own, the block goes just above that line
# instead, so the agent set is read first; with neither, it goes at the end after a blank line.
$file = Read-TextFile $target
$kept = New-Object System.Collections.Generic.List[string]
$placed = $false
foreach ($line in (Get-OutsideBlock $file.Lines)) {
    if (-not $placed -and (($line.Block -and -not $loadedAt) -or $line.Number -eq $loadedAt)) { $kept.AddRange($block); $placed = $true }
    if (-not $line.Block) { $kept.Add($line.Text) }
}
if (-not $placed) {
    if ($kept.Count -and $kept[$kept.Count - 1] -ne '') { $kept.Add('') }
    $kept.AddRange($block)
}
$new = if ($kept.Count) { ($kept -join $file.Newline) + $file.Newline } else { '' }
if ($new -ceq $file.Text) {
    Write-Step "${target}: already up to date"
} else {
    $parent = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    [IO.File]::WriteAllText($target, $new, $file.Encoding)
    Write-Step "${target}: wrapper block written"
}

# --- Done -----------------------------------------------------------------------------
Write-Host ''
Write-Step "Agent-Sandbox installed in $Dir"
if ($Left.Count) {
    Write-Host 'Still to do, in a terminal:'
    foreach ($c in $Left) { Write-Host "    $c" }
}
$login = if (($chosen -split ',') -ccontains 'claude') { ' Inside Claude, run /login once.' } else { '' }
# What to run first: the first chosen agent with a plain <id> command; for IDE launchers alone,
# the entry point, as their plain name opens the IDE.
$first = @($chosen -split ',' | Where-Object { $NoPlainCommand -notcontains $_ })[0]
if (-not $first) { $first = "agent-sandbox --agent $(($chosen -split ',')[0])" }
Write-Host "Open a new PowerShell 7 window (pwsh), cd into a project and run $first.$login"
if ($subscription) {
    Write-Host "OpenCode will use your Claude subscription. To log in: start opencode in a project, run the"
    Write-Host "'sbx exec -it <sandbox> claude auth login' command it prints in a second terminal, and finish"
    Write-Host "in the browser. Later OpenCode sandboxes reuse that login."
}
