# install.ps1 end to end, against fakes of winget, gh and Get-CimInstance (functions defined here)
# and sbx (tests/fake-sbx), with a throwaway home folder and profile. PATH holds only the fake
# sbx (once "installed"), git and python, so a real gh or sbx on this machine stays out of it.
# The bash side is tests/install.bats.

BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers.ps1')
    $script:InstallScript = Join-Path $RepoRoot 'install.ps1'
    $script:OnWindows = $env:OS -eq 'Windows_NT'
    $script:Git = (Get-Command git).Source
    $script:Python = if ($OnWindows) { (Get-Command python).Source } else { (Get-Command python3).Source }

    # The one-liner, as irm hands it over; -FromClone runs the file instead. -Params are its
    # parameters (@{ Agents = 'claude' }). Sets $Output (the lines it printed) and $Failure (the
    # error that stopped it, or $null).
    function Invoke-Install([switch]$FromClone, [hashtable]$Params = @{}) {
        $sb = if ($FromClone) { { param($p) & $InstallScript @p } } else { [scriptblock]::Create((Get-Content -Raw $InstallScript)) }
        $lines = New-Object System.Collections.Generic.List[string]
        $script:Failure = $null
        try {
            if ($FromClone) { & $sb $Params 6>&1 | ForEach-Object { $lines.Add("$_") } }
            else { & $sb @Params 6>&1 | ForEach-Object { $lines.Add("$_") } }
        } catch { $script:Failure = $_.Exception.Message }
        $script:Output = $lines -join "`n"
        Write-Host $script:Output   # shown when a test fails
    }

    function Enable-FakeGh {
        function global:gh {
            $global:FakeCalls.Add("gh $($args -join ' ')")
            $global:LASTEXITCODE = 0
            switch ("$($args[0]) $($args[1])") {
                'auth status' { if (-not $global:FakeState.GhSignedIn) { $global:LASTEXITCODE = 1 } }
                'auth login' { if ($global:FakeState.GhLoginFails) { $global:LASTEXITCODE = 1 } else { $global:FakeState.GhSignedIn = $true } }
                'auth token' { 'gho_fake' }
            }
        }
    }
    function Enable-FakeSbx {
        $fake = Join-Path $RepoRoot 'tests/fake-sbx'
        if ($OnWindows) {
            Copy-Item (Join-Path $fake 'sbx'), (Join-Path $fake 'sbx.cmd') $SbxBin
        } else {
            New-Item -ItemType SymbolicLink -Path (Join-Path $SbxBin 'sbx') -Target (Join-Path $fake 'sbx') | Out-Null
        }
    }
    function Get-ToolCall([string]$Like) { @($global:FakeCalls | Where-Object { $_ -like $Like }) }
    function Get-SbxCallLike([string]$Like) { @(Get-SbxCall | Where-Object { $_ -like $Like }) }
    function Get-BlockCount([string]$Path) { @(Get-Content $Path | Where-Object { $_ -eq '# >>> agent-sandbox >>>' }).Count }

    # The agent ids in tests/agents.tsv, in table order
    function Get-TsvId { @(Get-AgentRow | ForEach-Object { ($_ -split "`t")[0] }) }
    # The agent set recorded in a profile block
    function Get-RecordedAgent([string]$Path) {
        foreach ($l in (Get-Content $Path)) { if ($l -match "^\`$env:AGENT_SANDBOX_AGENTS = '(.*)'$") { return $Matches[1] } }
    }
    # A terminal, with these answers typed at it, one per question
    function Set-Answer {
        $env:AGENT_SANDBOX_TTY = 'console'
        $global:Answers = New-Object System.Collections.Generic.Queue[string]
        foreach ($a in $args) { $global:Answers.Enqueue($a) }
        function global:Read-Host { if ($global:Answers.Count) { $global:Answers.Dequeue() } else { '' } }
    }
    # A host binary for every agent in the table
    # (the first of the row's host binaries, which install looks for)
    function Set-HostBinary { foreach ($row in Get-AgentRow) { Set-Item "Function:global:$((($row -split "`t")[1] -split '\|')[0])" -Value {} } }
    # A profile block as the install before the rename wrote it
    function Get-OldBlock { @('# >>> claude-sandbox >>>', "# Written by Claude-Sandbox's install.ps1; re-running it rewrites this block.") + $args + @('# <<< claude-sandbox <<<') }
    # git sends both GitHub URLs of this repo, and a fork's, to the test remote
    function Set-GitHubToOrigin {
        $env:GIT_CONFIG_COUNT = '3'
        $i = 0
        foreach ($u in 'mookeyj79/Claude-Sandbox', 'mookeyj79/Agent-Sandbox', 'someone/Claude-Sandbox') {
            Set-Item "env:GIT_CONFIG_KEY_$i" "url.$Origin.insteadOf"
            Set-Item "env:GIT_CONFIG_VALUE_$i" "https://github.com/$u.git"
            $i++
        }
    }

    # Everything already done
    function Set-Ready {
        Enable-FakeGh
        Enable-FakeSbx
        $global:FakeState.GhSignedIn = $true
        New-Item -ItemType File (Join-Path $env:FAKE_SBX_DIR 'signed-in'), (Join-Path $env:FAKE_SBX_DIR 'policy-set') | Out-Null
    }

    # A bootstrapped Nowhere: its clone, its stub at the profile and its local override
    function Set-Nowhere {
        New-Item -ItemType Directory -Force (Join-Path $HomeDir 'Nowhere/bootstrap'), (Join-Path $HomeDir '.config/nowhere') | Out-Null
        New-Item -ItemType File (Join-Path $HomeDir 'Nowhere/bootstrap/bootstrap.ps1') | Out-Null
        New-Item -ItemType Directory -Force (Split-Path $ProfilePath) | Out-Null
        Set-Content $ProfilePath "`$env:NOWHERE_ROLE = 'devbox'`n. '$HomeDir/Nowhere/powershell/profile.ps1'"
        Set-Content $LocalPath "# my settings`n`$NowhereGotoBookmarks = @{ src = 'C:\src' }"
    }
}

Describe 'install.ps1' {
    BeforeEach {
        $savedPath = $env:PATH
        $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("agent-sandbox-install-" + [guid]::NewGuid())
        $script:HomeDir = Join-Path $Root 'home'
        $script:SbxBin = Join-Path $Root 'sbxbin'
        $sys = Join-Path $Root 'sys'
        $env:FAKE_SBX_DIR = Join-Path $Root 'sbx'
        New-Item -ItemType Directory -Force $HomeDir, $SbxBin, $sys, $env:FAKE_SBX_DIR | Out-Null
        New-Item -ItemType File (Join-Path $env:FAKE_SBX_DIR 'calls') | Out-Null
        if ($OnWindows) {
            $dirs = @((Split-Path $Git), (Split-Path $Python), (Join-Path $env:SystemRoot 'System32'))
        } else {
            New-Item -ItemType SymbolicLink -Path (Join-Path $sys 'git') -Target $Git | Out-Null
            New-Item -ItemType SymbolicLink -Path (Join-Path $sys 'python3') -Target $Python | Out-Null
            $dirs = @($sys)
        }
        $env:PATH = (@($SbxBin) + $dirs) -join [IO.Path]::PathSeparator

        # The remote: a repo with the wrapper in it
        $script:Origin = Join-Path $Root 'origin'
        New-Item -ItemType Directory $Origin | Out-Null
        Set-Content (Join-Path $Origin 'agent-sandbox.ps1') '# wrapper'
        git -C $Origin init -q
        git -C $Origin add agent-sandbox.ps1
        git -C $Origin -c user.name=t -c user.email=t@example.com commit -qm init

        $env:AGENT_SANDBOX_REPO = $Origin
        $env:AGENT_SANDBOX_HOME = $HomeDir
        $script:ProfilePath = Join-Path $HomeDir 'Documents/PowerShell/Microsoft.PowerShell_profile.ps1'
        $env:AGENT_SANDBOX_PROFILE = $ProfilePath
        $script:LocalPath = Join-Path $HomeDir '.config/nowhere/local.ps1'
        $script:Clone = Join-Path $HomeDir 'Agent-Sandbox'
        $script:OldClone = Join-Path $HomeDir 'Claude-Sandbox'
        foreach ($v in 'AGENT_SANDBOX_DIR', 'NOWHERE_ROLE', 'NOWHERE_DIR') { Remove-Item "env:$v" -ErrorAction SilentlyContinue }
        $env:AGENT_SANDBOX_TTY = 'none'   # no terminal, unless a test types answers (Set-Answer)

        $global:FakeCalls = New-Object System.Collections.Generic.List[string]
        $global:FakeState = @{ Hypervisor = 1; GhSignedIn = $false; GhLoginFails = $false; WingetFails = $false }
        function global:Get-CimInstance { [pscustomobject]@{ InstallState = $global:FakeState.Hypervisor } }
        function global:winget {
            $global:FakeCalls.Add("winget $($args -join ' ')")
            $global:LASTEXITCODE = 0
            if ($global:FakeState.WingetFails) { $global:LASTEXITCODE = 1; return }
            switch ($args[[array]::IndexOf($args, '--id') + 1]) {
                'GitHub.cli' { Enable-FakeGh }
                'Docker.sbx' { Enable-FakeSbx }
            }
        }
    }
    AfterEach {
        $env:PATH = $savedPath
        $fakes = @('gh', 'winget', 'Get-CimInstance', 'Read-Host') + @(Get-AgentRow | ForEach-Object { (($_ -split "`t")[1] -split '\|')[0] })
        foreach ($f in $fakes) { Remove-Item "Function:\$f" -ErrorAction SilentlyContinue }
        foreach ($v in 'AGENT_SANDBOX_REPO', 'AGENT_SANDBOX_HOME', 'AGENT_SANDBOX_PROFILE', 'AGENT_SANDBOX_DIR', 'NOWHERE_DIR', 'AGENT_SANDBOX_TTY', 'AGENT_SANDBOX_AGENTS',
                       'GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0', 'GIT_CONFIG_KEY_1', 'GIT_CONFIG_VALUE_1', 'GIT_CONFIG_KEY_2', 'GIT_CONFIG_VALUE_2') {
            Remove-Item "env:$v" -ErrorAction SilentlyContinue
        }
        Remove-Item $Root -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'fresh machine: installs the tools, signs in, sets up sbx and loads the wrapper' {
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        Get-ToolCall 'winget install --id GitHub.cli --exact *' | Should -HaveCount 1
        Get-ToolCall 'winget install --id Docker.sbx --exact *' | Should -HaveCount 1
        Get-ToolCall 'winget install --id Git.Git *' | Should -HaveCount 0   # already there
        Join-Path $Clone 'agent-sandbox.ps1' | Should -Exist
        Get-ToolCall 'gh auth login' | Should -HaveCount 1
        Get-SbxCallLike 'login' | Should -HaveCount 1
        Get-SbxCallLike 'policy init balanced --no-input' | Should -HaveCount 1
        Get-SbxCallLike 'secret set github --command gh auth token -f --no-input' | Should -HaveCount 1
        Get-Content (Join-Path $env:FAKE_SBX_DIR 'secret-github') | Should -Be 'gh auth token'
        Get-Content $ProfilePath | Should -Contain ". '$(Join-Path $Clone 'agent-sandbox.ps1')'"
        Get-BlockCount $ProfilePath | Should -Be 1
        Get-Content $ProfilePath -Raw | Should -Not -Match 'NowhereGotoBookmarks'
        $Output | Should -Not -Match 'Still to do'
    }

    It 'a re-run changes nothing' {
        Invoke-Install
        $first = Get-Content $ProfilePath -Raw
        $global:FakeCalls.Clear()
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'calls') -Value $null
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        Get-ToolCall 'winget *' | Should -HaveCount 0
        Get-ToolCall 'gh auth login' | Should -HaveCount 0
        Get-SbxCallLike 'login*' | Should -HaveCount 0
        Get-SbxCallLike 'policy*' | Should -HaveCount 0
        Get-Content $ProfilePath -Raw | Should -BeExactly $first
        $Output | Should -Match 'already up to date'
    }

    It 'keeps an existing network policy and sign-ins' {
        Set-Ready
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        Get-SbxCallLike 'login*' | Should -HaveCount 0
        Get-SbxCallLike 'policy*' | Should -HaveCount 0
        Get-ToolCall 'gh auth login' | Should -HaveCount 0
        $Output | Should -Match 'network policy: already set'
    }

    It 'keeps the rest of the file, its CRLF and its BOM, and appends the block after a blank line' {
        Set-Ready
        New-Item -ItemType Directory -Force (Split-Path $ProfilePath) | Out-Null
        [IO.File]::WriteAllText($ProfilePath, "Set-Alias ll Get-ChildItem`r`n# caf" + [char]0xE9, (New-Object Text.UTF8Encoding($true)))
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        $bytes = [IO.File]::ReadAllBytes($ProfilePath)
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        $text = [IO.File]::ReadAllText($ProfilePath)
        $text | Should -BeLike ("Set-Alias ll Get-ChildItem`r`n# caf" + [char]0xE9 + "`r`n`r`n# >>> agent-sandbox >>>`r`n*")
        $text | Should -Not -Match '[^\r]\n'
    }

    It 'a clone that moved: the block is rewritten, not added again' {
        Set-Ready
        $env:AGENT_SANDBOX_DIR = Join-Path $Root 'a'
        Invoke-Install
        $env:AGENT_SANDBOX_DIR = Join-Path $Root 'b'
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        Get-BlockCount $ProfilePath | Should -Be 1
        Get-Content $ProfilePath -Raw | Should -Match ([regex]::Escape((Join-Path $Root 'b')))
        Get-Content $ProfilePath -Raw | Should -Not -Match ([regex]::Escape((Join-Path $Root 'a')))
    }

    It 'an old CLAUDE_SANDBOX_DIR still picks the clone, with a warning naming AGENT_SANDBOX_DIR' {
        Set-Ready
        $env:CLAUDE_SANDBOX_DIR = Join-Path $Root 'old'
        try {
            Invoke-Install 6>$null; $out = $Output
            $Failure | Should -BeNullOrEmpty
            Get-Content $ProfilePath -Raw | Should -Match ([regex]::Escape((Join-Path $Root 'old')))
            ([regex]::Matches($out, 'CLAUDE_SANDBOX_DIR is now AGENT_SANDBOX_DIR')).Count | Should -Be 1
            $env:AGENT_SANDBOX_DIR = Join-Path $Root 'new'
            Invoke-Install 6>$null; $out = $Output
            Get-Content $ProfilePath -Raw | Should -Match ([regex]::Escape((Join-Path $Root 'new')))
            $out | Should -Not -Match 'CLAUDE_SANDBOX_DIR'
        } finally {
            Remove-Item env:CLAUDE_SANDBOX_DIR -ErrorAction SilentlyContinue
        }
    }

    It "Nowhere: the block goes in its local override, with a goto bookmark" {
        Set-Ready
        Set-Nowhere
        $stub = Get-Content $ProfilePath -Raw
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        $local = Get-Content $LocalPath
        $local[0..1] | Should -Be @('# my settings', '$NowhereGotoBookmarks = @{ src = ''C:\src'' }')
        $local | Should -Contain ". '$(Join-Path $Clone 'agent-sandbox.ps1')'"
        $local | Should -Contain "`$NowhereGotoBookmarks['as'] = '$Clone'"
        Get-Content $ProfilePath -Raw | Should -BeExactly $stub
    }

    It 'Nowhere: the bookmark adds to the ones already set' {
        Set-Ready
        Set-Nowhere
        Invoke-Install
        $bookmarks = & { $NowhereGotoBookmarks = $null; . $LocalPath; $NowhereGotoBookmarks }
        $bookmarks['src'] | Should -Be 'C:\src'
        $bookmarks['as'] | Should -Be $Clone
    }

    It 'Nowhere: found through NOWHERE_DIR too' {
        Set-Ready
        Set-Nowhere
        Move-Item (Join-Path $HomeDir 'Nowhere') (Join-Path $Root 'nw')
        $env:NOWHERE_DIR = Join-Path $Root 'nw'
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        Get-BlockCount $LocalPath | Should -Be 1
    }

    It "a Nowhere clone that was never bootstrapped doesn't count" {
        Set-Ready
        New-Item -ItemType Directory -Force (Join-Path $HomeDir 'Nowhere/bootstrap') | Out-Null
        New-Item -ItemType File (Join-Path $HomeDir 'Nowhere/bootstrap/bootstrap.ps1') | Out-Null
        Invoke-Install
        Get-BlockCount $ProfilePath | Should -Be 1
        $LocalPath | Should -Not -Exist
    }

    It 'a wrapper already loaded by hand from the same clone is left alone' {
        Set-Ready
        git clone -q $Origin $Clone
        New-Item -ItemType Directory -Force (Split-Path $ProfilePath) | Out-Null
        $line = ". $(Join-Path $Clone 'agent-sandbox.ps1')"
        Set-Content $ProfilePath 'Set-Alias ll Get-ChildItem', $line
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        $Output | Should -Match 'already loads the wrapper'
        # The line is kept as it is, and the block goes in just above it, so the agent set is read first
        $text = Get-Content $ProfilePath
        $text[0] | Should -Be 'Set-Alias ll Get-ChildItem'
        $text[1] | Should -Be '# >>> agent-sandbox >>>'
        $text[-1] | Should -Be $line
        Get-RecordedAgent $ProfilePath | Should -Be 'claude'
        @($text | Where-Object { $_ -like '*agent-sandbox.ps1*' }).Count | Should -Be 1
        $before = Get-Content $ProfilePath -Raw
        Invoke-Install
        Get-Content $ProfilePath -Raw | Should -BeExactly $before
    }

    It 'Nowhere: a hand-added line in its stub gets a warning, and the block goes in the override' {
        Set-Ready
        Set-Nowhere
        git clone -q $Origin $Clone
        Add-Content $ProfilePath ". ~/Agent-Sandbox/agent-sandbox.ps1"
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        $Output | Should -Match ([regex]::Escape("$ProfilePath also loads the wrapper (line 3)") + '.*remove that line')
        Get-Content $LocalPath | Should -Contain ". '$(Join-Path $Clone 'agent-sandbox.ps1')'"
    }

    It 'a wrapper loaded from another clone stops the install' {
        Set-Ready
        $other = Join-Path $Root 'other'
        git clone -q $Origin $other
        New-Item -ItemType Directory -Force (Split-Path $ProfilePath) | Out-Null
        Set-Content $ProfilePath ". '$(Join-Path $other 'agent-sandbox.ps1')'"
        $before = Get-Content $ProfilePath -Raw
        Invoke-Install
        $Failure | Should -BeLike "agent-sandbox install: $ProfilePath already loads a wrapper from another clone*AGENT_SANDBOX_DIR*"
        Get-Content $ProfilePath -Raw | Should -BeExactly $before
    }

    It 'failed sign-ins are listed at the end, and the install carries on' {
        Enable-FakeGh
        Enable-FakeSbx
        $global:FakeState.GhLoginFails = $true
        New-Item -ItemType File (Join-Path $env:FAKE_SBX_DIR 'login-fails') | Out-Null
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        Get-SbxCallLike 'policy*' | Should -HaveCount 0
        $Output | Should -Match "(?s)Still to do, in a terminal:.*gh auth login.*sbx login.*sbx policy init balanced.*sbx secret set github --command 'gh auth token' -f"
        Get-BlockCount $ProfilePath | Should -Be 1
    }

    It "a failed secret doesn't stop the install" {
        Set-Ready
        New-Item -ItemType File (Join-Path $env:FAKE_SBX_DIR 'secret-fails') | Out-Null
        Invoke-Install
        $Failure | Should -BeNullOrEmpty
        $Output | Should -Match "agent-sandbox install: couldn't store the github secret"
        $Output | Should -Match "(?s)Still to do.*sbx secret set github --command 'gh auth token' -f"
        Get-BlockCount $ProfilePath | Should -Be 1
    }

    It 'run from a clone, it uses that clone' {
        Set-Ready
        Invoke-Install -FromClone
        $Failure | Should -BeNullOrEmpty
        $Output | Should -Match ([regex]::Escape("using the clone at $RepoRoot"))
        $Clone | Should -Not -Exist
        Get-Content $ProfilePath | Should -Contain ". '$(Join-Path $RepoRoot 'agent-sandbox.ps1')'"
    }

    It "a folder in the clone's place that isn't a clone stops the install" {
        Set-Ready
        New-Item -ItemType Directory $Clone | Out-Null
        Invoke-Install
        $Failure | Should -BeLike "*$Clone exists and isn't a git clone*"
    }

    It 'Windows Hypervisor Platform off stops before installing anything' {
        $global:FakeState.Hypervisor = 2
        Invoke-Install
        $Failure | Should -BeLike '*Windows Hypervisor Platform is off*Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All*'
        Get-ToolCall 'winget *' | Should -HaveCount 0
    }

    It 'no winget stops before anything else' {
        Remove-Item Function:\winget
        Invoke-Install
        $Failure | Should -BeLike 'agent-sandbox install: winget not found*'
    }

    It 'a failed winget install stops the install' {
        $global:FakeState.WingetFails = $true
        Invoke-Install
        $Failure | Should -BeLike "*winget couldn't install GitHub.cli (exit 1)*"
    }

    It 'an sbx older than 0.51.0 gets a warning' {
        Set-Ready
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'version') 'v0.50.2 abc'
        Invoke-Install
        $Output | Should -Match 'sbx 0\.50\.2 is older than 0\.51\.0'
    }

    Context 'choosing agents' {
        It "the prompt lists the table's agents in order, and Enter takes the ticked ones" {
            Set-Ready
            Set-Answer ''
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $i = 0
            foreach ($id in Get-TsvId) { $i++; $Output | Should -Match ([regex]::Escape("$i) $id")) }
            $Output | Should -Match ([regex]::Escape('[x] 1) claude'))
            # The set goes in the block, just before the dot-source line
            $text = Get-Content $ProfilePath
            Get-RecordedAgent $ProfilePath | Should -Be 'claude'
            $at = [array]::IndexOf($text, "`$env:AGENT_SANDBOX_AGENTS = 'claude'")
            $text[$at + 1] | Should -Be ". '$(Join-Path $Clone 'agent-sandbox.ps1')'"
        }

        It 'with nothing recorded, the agents found on the host are pre-ticked' {
            Set-Ready
            Set-HostBinary
            Set-Answer ''
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match ([regex]::Escape('1) claude  (installed here)'))
            Get-RecordedAgent $ProfilePath | Should -Be ((Get-TsvId) -join ',')
        }

        It 'an unknown answer asks again; numbers and ids both count' {
            Set-Ready
            Set-Answer 'claud' '1, claude'
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match "unknown agent 'claud'"
            $global:Answers.Count | Should -Be 0
            Get-RecordedAgent $ProfilePath | Should -Be 'claude'
            Set-Answer ',' ''
            Invoke-Install
            $Output | Should -Match 'choose at least one agent'
        }

        It 'no terminal and no flag: the recorded set is kept, and install says so' {
            Set-Ready
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match 'agents: keeping claude \(no terminal to ask in.*-Agents'
            Get-RecordedAgent $ProfilePath | Should -Be 'claude'
            # A set changed by hand is read back from the block
            (Get-Content $ProfilePath) -replace "^\`$env:AGENT_SANDBOX_AGENTS = .*", "`$env:AGENT_SANDBOX_AGENTS = 'claude,later'" | Set-Content $ProfilePath
            Invoke-Install
            $Output | Should -Match 'agents: keeping claude,later'
            Get-RecordedAgent $ProfilePath | Should -Be 'claude,later'
            # and is what Enter keeps at a terminal
            Set-Answer ''
            Invoke-Install
            $Output | Should -Match 'Enter keeps claude,later'
            Get-RecordedAgent $ProfilePath | Should -Be 'claude,later'
        }

        It 'choosing cursor or kiro says it gets no plain command, and how to run it' {
            Set-Ready
            Invoke-Install -Params @{ Agents = 'claude,cursor,kiro' }
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match ([regex]::Escape("cursor has no plain 'cursor' command, which stays your IDE's; run it with: agent-sandbox --agent cursor (or cursor-local on this machine)"))
            $Output | Should -Match ([regex]::Escape("kiro has no plain 'kiro' command"))
            Invoke-Install -Params @{ Agents = 'claude,codex' }
            $Output | Should -Not -Match 'no plain'
        }

        It 'gives the no-plain-command note to exactly the agents.tsv rows that define no <id>' {
            Set-Ready
            Invoke-Install -Params @{ Agents = (Get-TsvId) -join ',' }
            $Failure | Should -BeNullOrEmpty
            $noted = @($Output -split "`r?`n" | ForEach-Object { if ($_ -match "^==> ([a-z-]+) has no plain ") { $Matches[1] } })
            $noted | Should -Be @(Get-AgentRow | Where-Object { ($_ -split "`t")[2] -eq 'no' } | ForEach-Object { ($_ -split "`t")[0] })
        }

        It "never says in its last line to run an IDE's own command" {
            Set-Ready
            Invoke-Install -Params @{ Agents = 'cursor,codex,kiro' }
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match ([regex]::Escape('cd into a project and run codex.'))
            Invoke-Install -Params @{ Agents = 'cursor,kiro' }
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match ([regex]::Escape('cd into a project and run agent-sandbox --agent cursor.'))
        }

        It '-Agents replaces the set and skips the prompt' {
            Set-Ready
            New-Item -ItemType Directory -Force (Split-Path $ProfilePath) | Out-Null
            Set-Content $ProfilePath '# >>> agent-sandbox >>>', "`$env:AGENT_SANDBOX_AGENTS = 'claude,later'", '# <<< agent-sandbox <<<'
            Set-Answer 'claud'
            Invoke-Install -Params @{ Agents = 'claude' }
            $Failure | Should -BeNullOrEmpty
            $global:Answers.Count | Should -Be 1
            Get-RecordedAgent $ProfilePath | Should -Be 'claude'
            Invoke-Install -Params @{ Agents = @('claude') }
            Get-RecordedAgent $ProfilePath | Should -Be 'claude'
        }

        It '-Agents is checked against the table before any step runs' {
            Invoke-Install -Params @{ Agents = 'claude,nope' }
            $Failure | Should -BeExactly "agent-sandbox install: unknown agent 'nope' in -Agents; the agents are: $((Get-TsvId) -join ', ')"
            Invoke-Install -Params @{ Agents = ',' }
            $Failure | Should -BeLike '*-Agents needs at least one agent*'
            Invoke-Install -Params @{ Agents = '1' }
            $Failure | Should -BeLike "*unknown agent '1'*"
            Get-ToolCall 'winget *' | Should -HaveCount 0
            $ProfilePath | Should -Not -Exist
        }
    }

    Context 'migrating an install from before the rename' {
        It 'an old claude-sandbox block is replaced by the agent-sandbox block, in its place' {
            Set-Ready
            git clone -q $Origin $Clone
            New-Item -ItemType Directory -Force (Split-Path $ProfilePath) | Out-Null
            Set-Content $ProfilePath (@('$a = 1', '') + (Get-OldBlock ". '$(Join-Path $OldClone 'claude-sandbox.ps1')'") + @('$b = 2'))
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $text = Get-Content $ProfilePath
            $text -join "`n" | Should -Not -Match 'claude-sandbox'
            Get-BlockCount $ProfilePath | Should -Be 1
            $text[2] | Should -Be '# >>> agent-sandbox >>>'
            $text[-1] | Should -Be '$b = 2'
            $text | Should -Contain ". '$(Join-Path $Clone 'agent-sandbox.ps1')'"
        }

        It 'a hand-written claude-sandbox.ps1 line is left alone, with a warning and its replacement' {
            Set-Ready
            git clone -q $Origin $Clone
            New-Item -ItemType Directory -Force (Split-Path $ProfilePath) | Out-Null
            Set-Content $ProfilePath '. ~/Agent-Sandbox/claude-sandbox.ps1  # mine'
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match ([regex]::Escape("agent-sandbox install: $ProfilePath line 1 loads the old claude-sandbox.ps1") + '.*' +
                                     [regex]::Escape("replace that line with: . '$(Join-Path $Clone 'agent-sandbox.ps1')'"))
            $text = Get-Content $ProfilePath
            $text[-1] | Should -Be '. ~/Agent-Sandbox/claude-sandbox.ps1  # mine'
            @($text | Where-Object { $_ -like ". '*" }).Count | Should -Be 0
            Get-RecordedAgent $ProfilePath | Should -Be 'claude'
        }

        It 'an existing ~\Claude-Sandbox clone is reused when ~\Agent-Sandbox is absent' {
            Set-Ready
            git clone -q $Origin $OldClone
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match ([regex]::Escape("reusing your clone at $OldClone"))
            Get-Content $ProfilePath | Should -Contain ". '$(Join-Path $OldClone 'agent-sandbox.ps1')'"
            $Clone | Should -Not -Exist
            # ~\Agent-Sandbox, once there, wins
            git clone -q $Origin $Clone
            Invoke-Install
            $Output | Should -Not -Match 'reusing'
            Get-Content $ProfilePath | Should -Contain ". '$(Join-Path $Clone 'agent-sandbox.ps1')'"
        }

        It "origin moves to the new URL only when it is exactly the old one; a fork's is untouched" {
            Set-Ready
            Set-GitHubToOrigin
            git clone -q https://github.com/mookeyj79/Claude-Sandbox.git $OldClone
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            git -C $OldClone config --get remote.origin.url | Should -Be 'https://github.com/mookeyj79/Agent-Sandbox.git'
            Remove-Item $OldClone -Recurse -Force
            git clone -q https://github.com/someone/Claude-Sandbox.git $OldClone
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            git -C $OldClone config --get remote.origin.url | Should -Be 'https://github.com/someone/Claude-Sandbox.git'
        }

        It 'Nowhere: the old cs bookmark becomes as, and other bookmarks are kept' {
            Set-Ready
            Set-Nowhere
            git clone -q $Origin $Clone
            Add-Content $LocalPath (Get-OldBlock ". '$(Join-Path $Clone 'claude-sandbox.ps1')'" 'if ($NowhereGotoBookmarks -isnot [hashtable]) { $NowhereGotoBookmarks = @{} }' "`$NowhereGotoBookmarks['cs'] = '$Clone'")
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            Get-Content $LocalPath -Raw | Should -Not -Match "\['cs'\]"
            $bookmarks = & { $NowhereGotoBookmarks = $null; . $LocalPath; $NowhereGotoBookmarks }
            $bookmarks['src'] | Should -Be 'C:\src'
            $bookmarks['as'] | Should -Be $Clone
            $bookmarks.ContainsKey('cs') | Should -BeFalse
        }
    }

    Context 'Claude subscription in OpenCode' {
        BeforeAll {
            function Get-Subscription([string]$Path) {
                foreach ($l in (Get-Content $Path)) { if ($l -match "^\`$env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION = '(.*)'$") { return $Matches[1] } }
            }
        }

        It 'is asked only when claude and opencode are both chosen' {
            Set-Ready
            Set-Answer 'claude'
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Not -Match 'Claude subscription'
            Set-Answer 'opencode'
            Invoke-Install
            $Output | Should -Not -Match 'Claude subscription'
            Set-Answer 'claude,opencode' 'y'
            Invoke-Install
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Match ([regex]::Escape('Use your Claude subscription in OpenCode? [y/N]'))
            Get-Subscription $ProfilePath | Should -Be '1'
            # Before the wrapper loads, like the agent set.
            $text = Get-Content $ProfilePath
            $at = [array]::IndexOf($text, "`$env:AGENT_SANDBOX_OPENCODE_CLAUDE_SUBSCRIPTION = '1'")
            $text[$at + 1] | Should -Be ". '$(Join-Path $Clone 'agent-sandbox.ps1')'"
            # The login steps.
            $Output | Should -Match 'claude auth login'
        }

        It 'defaults to No, and on a re-run to the current value' {
            Set-Ready
            Set-Answer 'claude,opencode' ''
            Invoke-Install
            Get-Subscription $ProfilePath | Should -BeNullOrEmpty
            $Output | Should -Not -Match 'claude auth login'
            Set-Answer '' 'yes'
            Invoke-Install
            Get-Subscription $ProfilePath | Should -Be '1'
            Set-Answer '' ''
            Invoke-Install
            $Output | Should -Match ([regex]::Escape('Use your Claude subscription in OpenCode? [Y/n]'))
            Get-Subscription $ProfilePath | Should -Be '1'
            Set-Answer '' 'n'
            Invoke-Install
            Get-Subscription $ProfilePath | Should -BeNullOrEmpty
        }

        It '-OpenCodeClaudeSubscription and -NoOpenCodeClaudeSubscription answer it unattended' {
            Set-Ready
            Invoke-Install -Params @{ Agents = 'claude,opencode'; OpenCodeClaudeSubscription = $true }
            $Failure | Should -BeNullOrEmpty
            $Output | Should -Not -Match ([regex]::Escape('[y/N]'))
            Get-Subscription $ProfilePath | Should -Be '1'
            $Output | Should -Match 'claude auth login'
            # No terminal and no flag: kept.
            Invoke-Install -Params @{ Agents = 'claude,opencode' }
            Get-Subscription $ProfilePath | Should -Be '1'
            Set-Answer 'y'
            Invoke-Install -Params @{ Agents = 'claude,opencode'; NoOpenCodeClaudeSubscription = $true }
            $global:Answers.Count | Should -Be 1
            Get-Subscription $ProfilePath | Should -BeNullOrEmpty
        }
    }
}
