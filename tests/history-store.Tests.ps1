# History store, close and sweep. Agent-neutral cases run once per row of tests/agents.tsv.

BeforeDiscovery {
    $rows = @(Get-Content (Join-Path $PSScriptRoot 'agents.tsv') | Where-Object { $_ -and -not $_.StartsWith('#') } |
        ForEach-Object { @{ Id = ($_ -split "`t")[0] } })
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers.ps1')
}

Describe 'History store' {
    BeforeEach {
        $root = Initialize-FakeSbx
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        $script:AgentSandboxStateDir = Join-Path $root 'home'
        $key = 'proj-0123abcd'
        $agentStore = Join-Path $env:LOCALAPPDATA 'agent-sandbox' | Join-Path -ChildPath 'history' | Join-Path -ChildPath 'claude'
        $store = Join-Path $agentStore $key
        $box = "claude-$key-x1y2"
        $boxes = Join-Path $env:FAKE_SBX_DIR 'sandboxes'
    }
    AfterEach { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }

    It 'moves history saved under the old (full Unicode lowercase) key to the new one' {
        $path = "C:\Users\$([char]0xD6)laf\Projekt"   # O-umlaut; non-ASCII kept out of this file for PowerShell 5.1
        $old = Join-Path $agentStore (Get-AgentSandboxProjectKey $path -Legacy)
        $new = Join-Path $agentStore (Get-AgentSandboxProjectKey $path)
        $old | Should -Not -Be $new
        New-Item -ItemType Directory -Force (Join-Path $old 'projects') | Out-Null
        Move-AgentSandboxLegacyHistory $path
        Join-Path $new 'projects' | Should -Exist
        $old | Should -Not -Exist
    }

    It 'leaves both folders alone when the new key already has history' {
        $path = "C:\Users\$([char]0xD6)laf\Projekt"   # O-umlaut; non-ASCII kept out of this file for PowerShell 5.1
        $old = Join-Path $agentStore (Get-AgentSandboxProjectKey $path -Legacy)
        $new = Join-Path $agentStore (Get-AgentSandboxProjectKey $path)
        New-Item -ItemType Directory -Force $old, $new | Out-Null
        Move-AgentSandboxLegacyHistory $path
        $old | Should -Exist
        $new | Should -Exist
    }

    It "gives <Id> new names that are unique per window, but trace back to its store" -ForEach $rows {
        $a = Get-AgentSandboxNewName $Id $key
        $b = Get-AgentSandboxNewName $Id $key
        $a | Should -Not -Be $b
        $a | Should -Match "^$Id-$key-[a-z0-9]{4}$"
        Get-AgentSandboxStore $a | Should -Be (Join-Path $env:LOCALAPPDATA 'agent-sandbox' | Join-Path -ChildPath 'history' |
            Join-Path -ChildPath $Id | Join-Path -ChildPath $key)
        Get-AgentSandboxAgent $a | Should -Be $Id
    }

    It 'accepts names from older wrappers and rejects others' {
        # Before the project key lost its agent prefix, a sandbox was claude-<leaf>-<hash>[-<rand>]:
        # the same shape, so a leftover one still saves to history/claude/<key>.
        Get-AgentSandboxStore "claude-$key" | Should -Be $store
        Get-AgentSandboxStore 'my-own-sandbox' | Should -BeNullOrEmpty
        Get-AgentSandboxStore "nobody-$key-x1y2" | Should -BeNullOrEmpty
    }

    It "copies sandbox/ and the project's store into the sandbox on prepare" {
        New-Item -ItemType Directory -Force (Join-Path $store "projects/p") | Out-Null
        Set-Content -NoNewline -Path (Join-Path $store "projects/p/s1.jsonl") -Value 's1'
        New-FakeSandbox $box running
        Initialize-AgentSandbox $box 6>$null | Should -BeTrue
        Get-Content -Raw (Join-Path $boxes "$box/fs/tmp/agent-sandbox/history/projects/p/s1.jsonl") | Should -Be 's1'
        Join-Path $boxes "$box/fs/tmp/agent-sandbox/setup.sh" | Should -Exist
        Join-Path $boxes "$box/fs/tmp/agent-sandbox/launch.sh" | Should -Exist
    }

    It "closes <Id>'s sandbox: runs the save step, merges out/ into its store, then deletes it" -ForEach $rows {
        $b = "$Id-$key-x1y2"
        $s = Join-Path $env:LOCALAPPDATA 'agent-sandbox' | Join-Path -ChildPath 'history' | Join-Path -ChildPath $Id |
            Join-Path -ChildPath $key
        Set-FakeFile (Join-Path $s 'projects/p/s0.jsonl') 'old'
        Set-FakeFile (Join-Path $s 'history.jsonl') 'old'
        New-FakeSandbox $b running
        Set-FakeFile (Join-Path $env:FAKE_SBX_DIR 'save/projects/p/s1.jsonl') 'new'
        Set-FakeFile (Join-Path $env:FAKE_SBX_DIR 'save/history.jsonl') 'new'
        Close-AgentSandbox $b | Should -BeTrue
        Get-SbxCall | Where-Object { $_ -ceq "exec $b bash /tmp/agent-sandbox/setup.sh --agent $Id --save" } | Should -Not -BeNullOrEmpty
        Get-Content -Raw (Join-Path $s 'projects/p/s0.jsonl') | Should -Be 'old'
        Get-Content -Raw (Join-Path $s 'projects/p/s1.jsonl') | Should -Be 'new'
        Get-Content -Raw (Join-Path $s 'history.jsonl') | Should -Be 'new'
        Join-Path $boxes $b | Should -Not -Exist
    }

    It "merges a second <Id> window's close on the same project into the store, not over it" -ForEach $rows {
        $s = Join-Path $env:LOCALAPPDATA 'agent-sandbox' | Join-Path -ChildPath 'history' | Join-Path -ChildPath $Id |
            Join-Path -ChildPath $key
        $save = Join-Path $env:FAKE_SBX_DIR 'save'
        New-FakeSandbox "$Id-$key-aaaa" running
        New-FakeSandbox "$Id-$key-bbbb" running
        Set-FakeFile (Join-Path $save 'ses_a.json') 'a'
        Set-FakeFile (Join-Path $save 'ses_s.json') 'first'
        Close-AgentSandbox "$Id-$key-aaaa" | Should -BeTrue
        Remove-Item $save -Recurse -Force
        Set-FakeFile (Join-Path $save 'ses_b.json') 'b'
        Set-FakeFile (Join-Path $save 'ses_s.json') 'second'
        Close-AgentSandbox "$Id-$key-bbbb" | Should -BeTrue
        Get-Content -Raw (Join-Path $s 'ses_a.json') | Should -Be 'a'
        Get-Content -Raw (Join-Path $s 'ses_b.json') | Should -Be 'b'
        Get-Content -Raw (Join-Path $s 'ses_s.json') | Should -Be 'second'
    }

    It "keeps <Id>'s sandbox, stopped, when the save step fails" -ForEach $rows {
        $b = "$Id-$key-x1y2"
        New-FakeSandbox $b running
        New-Item -ItemType File (Join-Path $boxes "$b/fail-save") | Out-Null
        $out = Close-AgentSandbox $b 6>&1
        $out | Where-Object { $_ -is [bool] } | Should -BeFalse
        ($out -join "`n") | Should -Match "couldn't save history from $b, so the sandbox was kept"
        Get-Content -Raw (Join-Path $boxes "$b/status") | Should -Be 'stopped'
    }

    It "keeps the sandbox, stopped, when out/ can't be copied" {
        New-FakeSandbox $box running
        New-Item -ItemType File (Join-Path $boxes "$box/fail-cp") | Out-Null
        $out = Close-AgentSandbox $box 6>&1
        $out | Where-Object { $_ -is [bool] } | Should -BeFalse
        Get-Content -Raw (Join-Path $boxes "$box/status") | Should -Be 'stopped'
    }

    It "sweeps every agent's stopped sandboxes and leaves everything else" {
        $ids = @(Get-AgentRow | ForEach-Object { ($_ -split "`t")[0] })
        foreach ($id in $ids) {
            New-FakeSandbox "$id-$key-x1y2" stopped
            New-FakeSandbox "$id-$key-busy" running
        }
        New-FakeSandbox 'someone-elses' stopped
        New-FakeSandbox "nobody-$key-x1y2" stopped
        $out = (Invoke-AgentSandboxSweep 6>&1) -join "`n"
        foreach ($id in $ids) {
            $out | Should -Match "cleaning up leftover sandbox $id-$key-x1y2"
            Get-SbxCall | Where-Object { $_ -ceq "exec $id-$key-x1y2 bash /tmp/agent-sandbox/setup.sh --agent $id --save" } |
                Should -Not -BeNullOrEmpty
            Join-Path $boxes "$id-$key-x1y2" | Should -Not -Exist
            Join-Path $boxes "$id-$key-busy" | Should -Exist
        }
        Join-Path $boxes 'someone-elses' | Should -Exist
        Join-Path $boxes "nobody-$key-x1y2" | Should -Exist
    }

    It 'retries a sandbox whose save failed last time' {
        New-FakeSandbox $box stopped
        New-Item -ItemType File (Join-Path $boxes "$box/fail-save") | Out-Null
        Invoke-AgentSandboxSweep 6>$null
        Join-Path $boxes $box | Should -Exist
        Remove-Item (Join-Path $boxes "$box/fail-save")
        Invoke-AgentSandboxSweep 6>$null
        Join-Path $boxes $box | Should -Not -Exist
    }
}
