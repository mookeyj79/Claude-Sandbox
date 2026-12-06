# The agent table and the entry point: `agent-sandbox --agent <id> [args...]`, and the `<id>` /
# `<id>-local` commands for the chosen agents. tests/agents.bats checks the bash wrapper against
# the same agents.tsv.

BeforeDiscovery {
    $rows = @(Get-Content (Join-Path $PSScriptRoot 'agents.tsv') | Where-Object { $_ -and -not $_.StartsWith('#') } |
        ForEach-Object { $f = $_ -split "`t"; @{ Id = $f[0]; HostBinary = ($f[1] -split '\|')[0]; HostAlt = @($f[1] -split '\|')[1]; Defines = $f[2]; Line = $_ } })
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers.ps1')
    # Runs $Block with errors written, not thrown, whatever the caller's $ErrorActionPreference
    # (GitHub's pwsh shell sets Stop), so 2>&1 can collect them.
    function Invoke-NonStop([scriptblock]$Block) { $ErrorActionPreference = 'Continue'; & $Block }
    $tsvIds = @(Get-AgentRow | ForEach-Object { ($_ -split "`t")[0] })
}

Describe 'Agent table' {
    BeforeEach {
        $root = Initialize-FakeSbx
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
    }
    AfterEach { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }

    It 'holds the ids of agents.tsv, in table order' {
        @($script:AgentSandboxAgents.Keys) | Should -Be $tsvIds
    }

    It 'matches agents.tsv for <Id>' -ForEach $rows {
        $r = $script:AgentSandboxAgents[$Id]
        $got = @($Id, $r.Host, $(if ($r.Defines) { 'yes' } else { 'no' }), $r.Skills, ($r.Settings -join ' ')) -join "`t"
        $got | Should -BeExactly $Line
    }
}

Describe 'agent-sandbox' {
    BeforeEach {
        $savedPath = $env:PATH
        $savedAgents = $env:AGENT_SANDBOX_AGENTS
        $root = Initialize-FakeSbx
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        $script:AgentSandboxStateDir = Join-Path $root 'home'
    }
    AfterEach {
        $env:PATH = $savedPath
        $env:AGENT_SANDBOX_AGENTS = $savedAgents
        Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'fails without --agent, listing the table with the chosen agents marked' {
        $env:AGENT_SANDBOX_AGENTS = 'claude'
        $out = (Invoke-NonStop { agent-sandbox 2>&1 6>&1 }) -join "`n"
        $out | Should -Match 'ERROR: missing --agent.*agent-sandbox --agent <id>'
        foreach ($id in $tsvIds) { $out | Should -Match ([regex]::Escape($id)) }
        $out | Should -Match '\* claude'
        $env:AGENT_SANDBOX_AGENTS = 'other'
        $out = (Invoke-NonStop { agent-sandbox 2>&1 6>&1 }) -join "`n"
        $out | Should -Not -Match '\* claude'
        $out | Should -Match '  claude'
        Get-SbxCall | Should -BeNullOrEmpty
    }

    It 'fails on an unknown agent id with the valid ids' {
        $out = (Invoke-NonStop { agent-sandbox --agent claud --resume 2>&1 6>&1 }) -join "`n"
        $out | Should -Match "ERROR: unknown agent 'claud'"
        $out | Should -Match ([regex]::Escape($tsvIds -join ', '))
        Get-SbxCall | Should -BeNullOrEmpty
        (Invoke-NonStop { agent-sandbox --agent 2>&1 6>&1 }) -join "`n" | Should -Match "ERROR: unknown agent ''"
    }

    It 'refuses anything before --agent as reserved' {
        $out = (Invoke-NonStop { agent-sandbox --name x --agent claude 2>&1 6>&1 }) -join "`n"
        $out | Should -Match "ERROR: '--name' before --agent is reserved"
        Get-SbxCall | Should -BeNullOrEmpty
    }

    It 'reports a usage error so scripts can tell: an error record and LASTEXITCODE 2' {
        foreach ($call in @(@(), @('--agent', 'claud'), @('--agent'), @('--name', 'x', '--agent', 'claude'))) {
            $global:LASTEXITCODE = 0
            $out = @(Invoke-NonStop { agent-sandbox @call 2>&1 6>$null })
            $global:LASTEXITCODE | Should -Be 2 -Because "agent-sandbox $call"
            $err = @($out | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
            $err | Should -HaveCount 1 -Because "agent-sandbox $call"
            "$($err[0])" | Should -Match '^agent-sandbox: ERROR: '
        }
        Get-SbxCall | Should -BeNullOrEmpty
    }

    It "throws a usage error under ErrorActionPreference Stop, with LASTEXITCODE 2 already set" {
        $global:LASTEXITCODE = 0
        { & { $ErrorActionPreference = 'Stop'; agent-sandbox --agent claud 6>$null } } | Should -Throw "agent-sandbox: ERROR: unknown agent 'claud'*"
        $global:LASTEXITCODE | Should -Be 2
    }

    It 'fails with the tag, an error record and LASTEXITCODE 127 when sbx is missing' {
        $env:PATH = Join-Path $root 'empty'
        $global:LASTEXITCODE = 0
        $out = @(Invoke-NonStop { agent-sandbox --agent claude 2>&1 6>$null })
        $env:PATH = $savedPath
        $global:LASTEXITCODE | Should -Be 127
        "$($out | Where-Object { $_ -is [Management.Automation.ErrorRecord] })" | Should -Match "^agent-sandbox: ERROR: 'sbx' not found.*claude-local"
    }
}

Describe '<id> and <id>-local' {
    BeforeAll {
        # A host binary in folder $Dir that says what it was given.
        function Set-HostBin([string]$Dir, [string]$Name) {
            New-Item -ItemType Directory -Force $Dir | Out-Null
            if ([IO.Path]::DirectorySeparatorChar -eq '\') {
                Set-Content (Join-Path $Dir "$Name.cmd") "@echo host $Name %*"
            } else {
                Set-Content (Join-Path $Dir $Name) "#!/bin/sh`necho host $Name `"`$*`""
                chmod +x (Join-Path $Dir $Name)
            }
        }
        # A Docker CLI plugin, docker-<Name>, in the plugin folder of a Docker config folder of its own.
        function Set-DockerPlugin([string]$Name) {
            $env:DOCKER_CONFIG = Join-Path $root 'docker'
            Set-FakeFile (Join-Path $env:DOCKER_CONFIG 'cli-plugins' | Join-Path -ChildPath "docker-$Name") ''
        }
    }
    BeforeEach {
        $savedPath = $env:PATH
        $savedAgents = $env:AGENT_SANDBOX_AGENTS
        $root = Initialize-FakeSbx
        $script:AgentSandboxStateDir = Join-Path $root 'home'
        # A host binary for each agent in the table that says what it was given, on PATH.
        $bin = Join-Path $root 'hostbin'
        New-Item -ItemType Directory -Force $bin | Out-Null
        # The first of each row's host binaries.
        foreach ($line in Get-AgentRow) {
            # Not $hostBinary: PowerShell names ignore case, so it would overwrite -ForEach's $HostBinary.
            Set-HostBin $bin ((($line -split "`t")[1] -split '\|')[0])
        }
        $env:PATH = $bin + [IO.Path]::PathSeparator + $env:PATH
        $project = Join-Path $root 'proj'
        New-Item -ItemType Directory -Force $project | Out-Null
        Push-Location $project
    }
    AfterEach {
        Pop-Location
        $env:PATH = $savedPath
        $env:AGENT_SANDBOX_AGENTS = $savedAgents
        Remove-Item env:DOCKER_CONFIG -ErrorAction SilentlyContinue
        Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'defines <Id> (when its row says so) and <Id>-local for a chosen agent' -ForEach $rows {
        $env:AGENT_SANDBOX_AGENTS = "other,$Id"
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        if ($Defines -eq 'yes') {
            & $Id --version 6>$null
            (Get-SbxCall | Where-Object { $_ -like 'create *' }) | Should -BeLike "create --no-input --name $Id-* $Id *"
        } else {
            Get-Command $Id -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }
        & "$Id-local" -p hi | Should -Be "host $HostBinary -p hi"
    }

    It 'defines claude and claude-local when AGENT_SANDBOX_AGENTS is unset' {
        Remove-Item env:AGENT_SANDBOX_AGENTS -ErrorAction SilentlyContinue
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        Get-Command claude -CommandType Function | Should -Not -BeNullOrEmpty
        Get-Command claude-local -CommandType Function | Should -Not -BeNullOrEmpty
    }

    It "leaves an agent that isn't chosen to its host binary, with no <Id>-local" -ForEach $rows {
        $env:AGENT_SANDBOX_AGENTS = 'other'
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        Get-Command $Id -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Get-Command "$Id-local" -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        if ($Id -eq $HostBinary) { & $Id -p hi | Should -Be "host $HostBinary -p hi" }
        Get-SbxCall | Should -BeNullOrEmpty
    }

    It "<Id>-local falls back to the row's next host binary, which may carry arguments" -ForEach @($rows | Where-Object { $_.HostAlt }) {
        $env:PATH = $savedPath
        $alt = Join-Path $root 'altbin'
        Set-HostBin $alt ($HostAlt -split ' ')[0]
        if ($HostAlt -like 'docker *') { Set-DockerPlugin ($HostAlt -split ' ')[1] }
        $env:PATH = $alt + [IO.Path]::PathSeparator + $env:PATH
        $env:AGENT_SANDBOX_AGENTS = $Id
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        & "$Id-local" -p hi | Should -Be "host $HostAlt -p hi"
    }

    It 'defines no <id>-local when none of the host binaries is installed' {
        $env:PATH = $savedPath
        $env:AGENT_SANDBOX_AGENTS = 'cursor'
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        Get-Command cursor-local -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'AGENT_SANDBOX_NO_SANDBOX runs the first host binary found' {
        $env:PATH = $savedPath
        $alt = Join-Path $root 'altbin'
        Set-HostBin $alt 'docker'
        Set-DockerPlugin 'agent'
        $env:PATH = $alt + [IO.Path]::PathSeparator + $env:PATH
        $env:AGENT_SANDBOX_AGENTS = 'docker-agent'
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        $env:AGENT_SANDBOX_NO_SANDBOX = '1'
        try { & docker-agent run x | Should -Be 'host docker agent run x' } finally { Remove-Item env:AGENT_SANDBOX_NO_SANDBOX }
        Get-SbxCall | Should -BeNullOrEmpty
    }

    It "treats docker agent as a host command only when Docker's CLI has the agent plugin" {
        $env:PATH = $savedPath
        $alt = Join-Path $root 'altbin'
        Set-HostBin $alt 'docker'
        $env:PATH = $alt + [IO.Path]::PathSeparator + $env:PATH
        $env:DOCKER_CONFIG = Join-Path $root 'docker'
        $env:AGENT_SANDBOX_AGENTS = 'docker-agent'
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        Get-Command docker-agent-local -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Set-DockerPlugin 'agent'
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        Get-Command docker-agent-local -CommandType Function -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
    }
}
