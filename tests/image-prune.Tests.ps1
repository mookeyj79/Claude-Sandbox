# Image cleanup: Invoke-AgentSandboxImagePrune

BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers.ps1')
}

Describe 'Invoke-AgentSandboxImagePrune' {
    BeforeEach {
        $root = Initialize-FakeSbx
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        $script:AgentSandboxStateDir = Join-Path $root 'home'
        $stamp = Join-Path $script:AgentSandboxStateDir '.agent-sandbox-images-pruned'
        # Rows as `sbx df --verbose` shows them: one image can be listed tagged and untagged. Each
        # agent's newest image (claude 3h, opencode 5d, codex 6w) stays even when unused.
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'images') @(
            'docker.io/library/sandbox-kit-assembled 3344a263200166f7 55dabccee96c 0 2w',
            'docker.io/sbx/claude <none> 55dabccee96c 0 2w',
            'docker.io/library/sandbox-kit-assembled 8c076eb8c89a6a0d 6925fc818508 1 3h',
            'docker.io/sbx/claude <none> 6925fc818508 1 3h',
            'docker.io/sbx/claude <none> 01b847e74f7a 0 1w',
            'docker.io/sbx/claude <none> fa91ca160b08 2 2d',
            'docker.io/library/sandbox-kit-assembled 1d2e3f4a5b6c7d8e aaaa11112222 0 5d',
            'docker.io/sbx/opencode <none> aaaa11112222 0 5d',
            'docker.io/sbx/opencode <none> bbbb33334444 0 3w',
            'docker.io/sbx/codex <none> cccc55556666 0 6w')
        function Get-Removal { @(Get-SbxCall | Where-Object { $_ -like 'template rm*' }) }
    }
    AfterEach { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }

    It "removes each unused image that isn't its repository's newest, once, and keeps the ones in use" {
        $out = (Invoke-AgentSandboxImagePrune 6>&1) -join "`n"
        $out | Should -Match 'removing 3 unused sandbox images'
        Get-Removal | Should -Be @(
            'template rm --force --no-input 55dabccee96c',
            'template rm --force --no-input 01b847e74f7a',
            'template rm --force --no-input bbbb33334444')
    }

    It "keeps each agent's newest image even when no sandbox uses it, so another agent's start doesn't pull it again" {
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'images') @(
            'docker.io/sbx/opencode <none> aaaa11112222 0 3h',
            'docker.io/sbx/opencode <none> bbbb33334444 0 2mo',
            'docker.io/sbx/codex <none> cccc55556666 0 1y',
            'docker.io/library/sandbox-kit-assembled 0123456789abcdef dddd77778888 0 4d',
            'docker.io/library/sandbox-kit-assembled fedcba9876543210 eeee99990000 0 9d')
        Invoke-AgentSandboxImagePrune 6>&1 | Out-Null
        Get-Removal | Should -Be @(
            'template rm --force --no-input bbbb33334444',
            'template rm --force --no-input eeee99990000')
    }

    It 'runs at most once a day' {
        Invoke-AgentSandboxImagePrune 6>&1 | Out-Null
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'calls') -Value $null
        Invoke-AgentSandboxImagePrune 6>&1 | Should -BeNullOrEmpty
        Get-SbxCall | Should -BeNullOrEmpty

        (Get-Item $stamp -Force).LastWriteTime = (Get-Date).AddDays(-2)
        Invoke-AgentSandboxImagePrune 6>&1 | Out-Null
        Get-Removal | Should -Not -BeNullOrEmpty
    }

    It 'says nothing when every image is in use' {
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'images') 'docker.io/sbx/claude <none> 6925fc818508 1'
        Invoke-AgentSandboxImagePrune 6>&1 | Should -BeNullOrEmpty
        Get-Removal | Should -BeNullOrEmpty
    }

    It 'reports a failed removal with the command, and the rest still go' {
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'image-55dabccee96c') 'fail'
        $out = (Invoke-AgentSandboxImagePrune 6>&1) -join "`n"
        $out | Should -Match "couldn't remove image 55dabccee96c. To try now: sbx template rm 55dabccee96c"
        Get-Removal | Should -Contain 'template rm --force --no-input 01b847e74f7a'
    }
}
