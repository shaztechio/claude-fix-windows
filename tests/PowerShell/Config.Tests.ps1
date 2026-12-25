# Copyright (c) 2026 Shazron Abdullah (shaztechio)
# SPDX-License-Identifier: MIT

BeforeAll {
    $script:ConfigModule = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\PowerShell\Config.psm1')).Path
    Import-Module $script:ConfigModule -Force
}

Describe 'Profile slug and color validation (SEC-W3)' {
    It 'Converts display names into safe lowercase slugs' {
        ConvertTo-ProfileSlug -Name 'Work' | Should -Be 'work'
        ConvertTo-ProfileSlug -Name 'Client Acme (Prod)' | Should -Be 'client-acme-prod'
        ConvertTo-ProfileSlug -Name '  My_Profile 01  ' | Should -Be 'my-profile-01'
    }

    It 'Rejects names that cannot produce a valid slug' {
        { ConvertTo-ProfileSlug -Name '   ' } | Should -Throw
        { ConvertTo-ProfileSlug -Name '!!!***' } | Should -Throw
    }

    It 'Validates strict slug and hex color formats' {
        Test-ValidProfileSlug -Slug 'work-1' | Should -BeTrue
        Test-ValidProfileSlug -Slug 'Work' | Should -BeFalse
        Test-ValidProfileSlug -Slug '-leading' | Should -BeFalse
        Test-ValidProfileSlug -Slug 'a;calc' | Should -BeFalse
        Test-ValidProfileSlug -Slug 'fix' | Should -BeFalse
        Test-ValidProfileSlug -Slug 'router' | Should -BeFalse
        Test-ValidProfileSlug -Slug 'tray' | Should -BeFalse
        Test-ValidProfileSlug -Slug 'desktop' | Should -BeFalse
        { ConvertTo-ProfileSlug -Name 'Fix' } | Should -Throw

        Test-ValidHexColor -Color '#D97757' | Should -BeTrue
        Test-ValidHexColor -Color '#4a90d9' | Should -BeTrue
        Test-ValidHexColor -Color 'D97757' | Should -BeFalse
        Test-ValidHexColor -Color '#GGGGGG' | Should -BeFalse
    }
}

Describe 'Config and State CRUD' {
    BeforeEach {
        $script:WorkRoot = Join-Path $TestDrive ('cfg-' + [guid]::NewGuid().ToString('N'))
        $script:InstallRoot = Join-Path $script:WorkRoot '.claude-fix'
        $script:ProfilesRoot = Join-Path $script:WorkRoot 'Claude-Profiles'
        $script:Paths = Get-ClaudeFixPath -InstallRoot $script:InstallRoot -ProfilesRoot $script:ProfilesRoot
    }

    It 'Returns a default schema v1 config when config.json does not exist' {
        $cfg = Get-ClaudeFixConfig -ConfigPath $script:Paths.ConfigPath -ProfilesRoot $script:Paths.ProfilesRoot
        $cfg.schemaVersion | Should -Be 1
        $cfg.claudeExePath | Should -BeNullOrEmpty
        $cfg.profilesRoot | Should -Be $script:Paths.ProfilesRoot
        @($cfg.profiles).Count | Should -Be 0
    }

    It 'Adds, persists, reloads, updates config-dir, and removes profiles while preserving array semantics' {
        $cfg = Get-ClaudeFixConfig -ConfigPath $script:Paths.ConfigPath -ProfilesRoot $script:Paths.ProfilesRoot

        $work = Add-ClaudeFixProfile -Config $cfg -Name 'Work' -Color '#4a90d9' -InstallRoot $script:InstallRoot
        $work.slug | Should -Be 'work'
        $work.color | Should -Be '#4A90D9'
        $work.isolateLocalAppData | Should -BeFalse
        $work.localAppDataDir | Should -BeNullOrEmpty
        $work.userDataDir | Should -Be (Join-Path $script:ProfilesRoot 'work')

        Save-ClaudeFixConfig -Config $cfg -ConfigPath $script:Paths.ConfigPath
        Test-Path -LiteralPath $script:Paths.ConfigPath | Should -BeTrue

        # Reload single profile (verifies PS 5.1 single-element array preservation)
        $reloaded = Get-ClaudeFixConfig -ConfigPath $script:Paths.ConfigPath -ProfilesRoot $script:Paths.ProfilesRoot
        @($reloaded.profiles).Count | Should -Be 1
        (Get-ClaudeFixProfile -Config $reloaded -NameOrSlug 'WORK').slug | Should -Be 'work'

        # Reject duplicate profile name/slug
        { Add-ClaudeFixProfile -Config $reloaded -Name 'work!' -InstallRoot $script:InstallRoot } | Should -Throw

        # Add profile with opt-in LOCALAPPDATA isolation
        $client = Add-ClaudeFixProfile -Config $reloaded -Name 'Client Beta' -IsolateLocalAppData -InstallRoot $script:InstallRoot
        $client.slug | Should -Be 'client-beta'
        $client.isolateLocalAppData | Should -BeTrue
        $client.localAppDataDir | Should -Be (Join-Path (Join-Path $script:ProfilesRoot 'client-beta') 'LocalAppData')

        # Pair and unpair CLAUDE_CONFIG_DIR
        $customCliCfg = Join-Path $script:WorkRoot 'claude-code-work'
        $updated = Set-ClaudeFixProfileConfigDir -Config $reloaded -NameOrSlug 'work' -ClaudeConfigDir $customCliCfg
        $updated.claudeConfigDir | Should -Be $customCliCfg

        $cleared = Set-ClaudeFixProfileConfigDir -Config $reloaded -NameOrSlug 'work' -ClaudeConfigDir 'default'
        $cleared.claudeConfigDir | Should -BeNullOrEmpty

        # Remove one profile and persist
        $removed = Remove-ClaudeFixProfile -Config $reloaded -NameOrSlug 'work'
        $removed.slug | Should -Be 'work'
        Save-ClaudeFixConfig -Config $reloaded -ConfigPath $script:Paths.ConfigPath

        $finalCfg = Get-ClaudeFixConfig -ConfigPath $script:Paths.ConfigPath -ProfilesRoot $script:Paths.ProfilesRoot
        @($finalCfg.profiles).Count | Should -Be 1
        $finalCfg.profiles[0].slug | Should -Be 'client-beta'
    }

    It 'Persists and reads last-used profile state' {
        $initial = Get-ClaudeFixState -StatePath $script:Paths.StatePath
        $initial.lastUsedProfile | Should -BeNullOrEmpty

        $updated = Update-ClaudeFixLastUsedProfile -Slug 'work' -StatePath $script:Paths.StatePath
        $updated.lastUsedProfile | Should -Be 'work'
        $updated.lastUpdatedAt | Should -Not -BeNullOrEmpty

        $reloaded = Get-ClaudeFixState -StatePath $script:Paths.StatePath
        $reloaded.lastUsedProfile | Should -Be 'work'
    }
}

Describe 'New-ProtectedDirectory ACL hardening (SEC-W2)' {
    It 'Restricts NTFS ACLs when creating a directory outside USERPROFILE' {
        $fakeHome = Join-Path $TestDrive ('fake-home-' + [guid]::NewGuid().ToString('N'))
        $outsideDir = Join-Path $TestDrive ('outside-profile-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $fakeHome -Force | Out-Null

        Test-PathInsideUserProfile -Path (Join-Path $fakeHome 'sub') -UserProfile $fakeHome | Should -BeTrue
        Test-PathInsideUserProfile -Path $outsideDir -UserProfile $fakeHome | Should -BeFalse

        $res = New-ProtectedDirectory -Path $outsideDir -UserProfile $fakeHome
        $res.Created | Should -BeTrue
        $res.OutsideUserProfile | Should -BeTrue
        $res.AclRestricted | Should -BeTrue
        $res.Warning | Should -BeNullOrEmpty

        $acl = Get-Acl -LiteralPath $outsideDir
        $acl.AreAccessRulesProtected | Should -BeTrue
        $identities = @($acl.Access | ForEach-Object { $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value })
        $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $identities | Should -Contain $currentSid
        $identities | Should -Not -Contain 'S-1-5-11' # Authenticated Users
    }

    It 'Escapes Win32 command-line arguments and enforces directory containment helpers (SEC-11, SEC-12)' {
        ConvertTo-Win32CommandLineArgument -Argument 'C:\Users\Jane Doe\.claude-fix' -AlwaysQuote | Should -Be '"C:\Users\Jane Doe\.claude-fix"'
        ConvertTo-Win32CommandLineArgument -Argument 'C:\Trail\' -AlwaysQuote | Should -Be '"C:\Trail\\"'
        { ConvertTo-Win32CommandLineArgument -Argument "bad`narg" -AlwaysQuote } | Should -Throw

        $base = Join-Path $TestDrive ('contain-' + [guid]::NewGuid().ToString('N'))
        Test-PathWithinDirectory -Path (Join-Path $base 'claude-work.exe') -BaseDirectory $base | Should -BeTrue
        Test-PathWithinDirectory -Path (Join-Path $base '..\outside.exe') -BaseDirectory $base | Should -BeFalse
        Test-PathWithinDirectory -Path ($base + '-sibling\claude-work.exe') -BaseDirectory $base | Should -BeFalse
    }
}
