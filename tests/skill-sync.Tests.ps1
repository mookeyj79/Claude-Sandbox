# Skill sync: Sync-AgentSandboxSkill <repo-dir>

BeforeAll {
    . (Join-Path $PSScriptRoot 'Helpers.ps1')
}

Describe 'Sync-AgentSandboxSkill' {
    BeforeEach {
        $root  = Initialize-FakeSbx
        . (Join-Path $RepoRoot 'agent-sandbox.ps1')
        $script:AgentSandboxStateDir = Join-Path $root 'home'
        $repo  = Join-Path $root 'repo'
        New-Item -ItemType Directory -Force -Path (Join-Path $repo 'skills/alpha'), (Join-Path $repo 'skills/beta') | Out-Null
        $added = Join-Path $script:AgentSandboxStateDir '.agent-sandbox-skills-added'
        $stamp = Join-Path $script:AgentSandboxStateDir '.agent-sandbox-skills-updated'
        # Most tests aren't about the daily refresh: make it look recent.
        Set-Content $stamp (Get-Date -Format o)
    }
    AfterEach { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }

    It 'installs every repo skill and records it' {
        Sync-AgentSandboxSkill $repo 6>&1 | Should -BeNullOrEmpty
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills')
        Get-SbxCall | Should -Be @(
            'skills add mookeyj79/Agent-Sandbox --skill alpha --no-input',
            'skills add mookeyj79/Agent-Sandbox --skill beta --no-input',
            'skills add mattpocock/skills --no-input')
    }

    It 'skips skills already recorded' {
        Set-Content $added 'alpha', 'mattpocock/skills'
        Sync-AgentSandboxSkill $repo
        Get-SbxCall | Should -Be @('skills add mookeyj79/Agent-Sandbox --skill beta --no-input')
        Get-Content $added | Should -Be @('alpha', 'mattpocock/skills', 'beta')
    }

    It "counts a skill that is already installed as installed" {
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'skill-alpha') 'exists'
        Sync-AgentSandboxSkill $repo 6>&1 | Should -BeNullOrEmpty
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills')
    }

    It 'reports a failed install, does not record it, and retries next run' {
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'skill-alpha') 'fail'
        $out = (Sync-AgentSandboxSkill $repo 6>&1) -join "`n"
        $out | Should -Match 'network error'
        $out | Should -Match "couldn't install skill alpha, will retry next run"
        Get-Content $added | Should -Be @('beta', 'mattpocock/skills')

        Remove-Item (Join-Path $env:FAKE_SBX_DIR 'skill-alpha')
        Sync-AgentSandboxSkill $repo
        Get-Content $added | Should -Be @('beta', 'mattpocock/skills', 'alpha')
    }

    It 'cuts off a stuck install at the time limit' {
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'skill-alpha') 'hang'
        $script:AgentSandboxSkillTimeoutSec = 2
        $t = [Diagnostics.Stopwatch]::StartNew()
        $out = (Sync-AgentSandboxSkill $repo 6>&1) -join "`n"
        $t.Elapsed.TotalSeconds | Should -BeLessThan 15
        $out | Should -Match 'installing skill alpha took over 2s, skipped\.'
        $out | Should -Match "couldn't install skill alpha"
        Get-Content $added | Should -Be @('beta', 'mattpocock/skills')
    }

    It 'installs only the skill repos when the repo has no skills' {
        Remove-Item (Join-Path $repo 'skills/*') -Recurse
        Sync-AgentSandboxSkill $repo 6>&1 | Should -BeNullOrEmpty
        Get-SbxCall | Should -Be @('skills add mattpocock/skills --no-input')
    }

    It 'installs mattpocock/skills once, whole' {
        Set-Content $added 'alpha', 'beta'
        Sync-AgentSandboxSkill $repo
        Get-SbxCall | Should -Be @('skills add mattpocock/skills --no-input')
        Sync-AgentSandboxSkill $repo
        Get-SbxCall | Should -Be @('skills add mattpocock/skills --no-input')
    }

    It 'counts mattpocock/skills added by hand as installed' {
        Set-Content $added 'alpha', 'beta'
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'skill-mattpocock__skills') 'exists'
        Sync-AgentSandboxSkill $repo 6>&1 | Should -BeNullOrEmpty
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills')
    }

    It 'reports a failed mattpocock/skills install with the retry command' {
        Set-Content $added 'alpha', 'beta'
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'skill-mattpocock__skills') 'fail'
        $out = (Sync-AgentSandboxSkill $repo 6>&1) -join "`n"
        $out | Should -Match "couldn't install skill mattpocock/skills, will retry next run\. To try now: sbx skills add mattpocock/skills"
        Get-Content $added | Should -Be @('alpha', 'beta')
    }

    It 'refreshes installed skills when the last refresh is over a day old' {
        Set-Content $added 'alpha', 'beta', 'mattpocock/skills'
        (Get-Item $stamp -Force).LastWriteTime = (Get-Date).AddDays(-2)
        Sync-AgentSandboxSkill $repo
        foreach ($i in 1..25) { if (Get-SbxCall) { break }; Start-Sleep -Milliseconds 200 }
        Get-SbxCall | Should -Be @('skills update')
        (Get-Item $stamp -Force).LastWriteTime | Should -BeGreaterThan (Get-Date).AddMinutes(-1)
    }

    It "doesn't refresh twice in a day" {
        Set-Content $added 'alpha', 'beta', 'mattpocock/skills'
        Sync-AgentSandboxSkill $repo
        Start-Sleep -Milliseconds 500
        Get-SbxCall | Should -BeNullOrEmpty
    }

    It 'removes a skill that is no longer in the repo, and forgets it' {
        Set-Content $added 'alpha', 'beta', 'ship', 'mattpocock/skills'
        Sync-AgentSandboxSkill $repo 6>&1 | Should -BeNullOrEmpty
        Get-SbxCall | Should -Be @('skills rm --force ship --no-input')
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills')
    }

    It 'never removes skill repos' {
        Set-Content $added 'alpha', 'beta', 'mattpocock/skills', 'other/repo'
        Sync-AgentSandboxSkill $repo
        Get-SbxCall | Should -BeNullOrEmpty
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills', 'other/repo')
    }

    It 'reports a failed removal once, with the command, and does not retry it' {
        Set-Content $added 'alpha', 'beta', 'ship', 'mattpocock/skills'
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'skill-ship') 'fail'
        $out = (Sync-AgentSandboxSkill $repo 6>&1) -join "`n"
        $out | Should -Match 'not found'
        $out | Should -Match "couldn't remove skill ship, which is no longer in this repo. To remove it: sbx skills rm ship"
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills')
    }

    It 'drops a skill already removed by hand quietly' {
        Set-Content $added 'alpha', 'beta', 'ship', 'mattpocock/skills'
        Set-Content (Join-Path $env:FAKE_SBX_DIR 'skill-ship') 'missing'
        $out = (Sync-AgentSandboxSkill $repo 6>&1) -join "`n"
        $out | Should -BeNullOrEmpty
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills')
    }

    It 'removes nothing if the repo has no skills folder' {
        Set-Content $added 'alpha', 'beta', 'mattpocock/skills'
        Remove-Item (Join-Path $repo 'skills') -Recurse -Force
        Sync-AgentSandboxSkill $repo
        Get-SbxCall | Should -BeNullOrEmpty
        Get-Content $added | Should -Be @('alpha', 'beta', 'mattpocock/skills')
    }
}
