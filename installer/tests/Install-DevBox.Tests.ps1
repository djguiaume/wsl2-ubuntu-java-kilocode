#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# End-to-end tests of Invoke-DevBoxInstaller (the body of Install-DevBox.ps1) against a fake wsl.exe.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mock bodies run in the module scope; a global records what the fake commands received.')]
param()

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:InstallerDir = Join-Path $repoRoot 'installer'
    Import-Module (Join-Path $InstallerDir 'DevBox.psm1') -Force
    $script:RepoRoot = $repoRoot

    function Initialize-TestBundle {
        param([string]$Version = '1.2.0')
        $b = Join-Path $TestDrive ('bundle-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $b | Out-Null
        Copy-Item -Recurse (Join-Path $RepoRoot 'schemas') (Join-Path $b 'schemas')
        Copy-Item -Recurse (Join-Path $RepoRoot 'config-templates') (Join-Path $b 'config')
        $wsl = Join-Path $b ('toolbox-wsl-' + $Version + '.wsl')
        [System.IO.File]::WriteAllBytes($wsl, [byte[]](0..255))
        $hash = (Get-FileHash -LiteralPath $wsl -Algorithm SHA256).Hash.ToLowerInvariant()
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value ($hash + '  toolbox-wsl-' + $Version + '.wsl')
        return $b
    }

    # Fake wsl.exe: a list of registered distros with their version and default user.
    function Initialize-FakeWsl {
        param([hashtable]$Distros = @{})
        $global:FakeWsl = @{ Distros = $Distros; Calls = New-Object System.Collections.Generic.List[string]; Stdin = New-Object System.Collections.Generic.List[string]; Cmd = New-Object System.Collections.Generic.List[string] }
    }
}

Describe 'Invoke-DevBoxInstaller' {
    BeforeEach {
        Mock -ModuleName DevBox Write-Host { }
        Mock -ModuleName DevBox Test-DevBoxIsWindows { $true }
        Mock -ModuleName DevBox Test-DevBoxIsElevated { $false }
        Mock -ModuleName DevBox Get-DevBoxWindowsBuild { 22631 }
        Mock -ModuleName DevBox Get-DevBoxWslPolicy { @{} }
        Mock -ModuleName DevBox Test-DevBoxWslExePresent { $true }
        Mock -ModuleName DevBox Get-DevBoxLxssDefaultVersion { 2 }
        Mock -ModuleName DevBox Get-DevBoxHypervisorInfo { [pscustomobject]@{ HypervisorPresent = $true; FirmwareEnabled = $false } }
        Mock -ModuleName DevBox Get-DevBoxScriptSignature { [pscustomobject]@{ Status = 'NotSigned'; Signer = ''; ExecutionPolicy = 'RemoteSigned' } }
        Mock -ModuleName DevBox Find-CosignExe { $null }
        Mock -ModuleName DevBox Test-DevBoxInteractive { $false }
        $script:HomeDir = Join-Path $TestDrive ('home-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $HomeDir | Out-Null
        Mock -ModuleName DevBox Get-DevBoxHomeDirectory { $script:HomeDir }
        Mock -ModuleName DevBox Invoke-TarExe { 0 }
        Mock -ModuleName DevBox Invoke-WslWithInput { $global:FakeWsl.Stdin.Add($ArgumentList -join ' '); 0 }
        Mock -ModuleName DevBox Invoke-CmdExe { $global:FakeWsl.Cmd.Add($CommandLine); 0 }
        Mock -ModuleName DevBox Invoke-WslExe {
            $a = @($ArgumentList)
            $line = $a -join ' '
            $global:FakeWsl.Calls.Add($line)
            $d = $global:FakeWsl.Distros
            $ok = { param($o) [pscustomobject]@{ ExitCode = 0; Output = @($o) } }
            switch -Regex ($line) {
                '^--version$' { return (& $ok @('WSL version: 2.4.4.0', 'Kernel version: 6.6.36.6-1')) }
                '^--list --quiet$' {
                    if ($d.Count -eq 0) { return [pscustomobject]@{ ExitCode = -1; Output = @('no distributions') } }
                    return (& $ok @($d.Keys))
                }
                '^--list --verbose$' { return (& $ok (@('  NAME STATE VERSION') + @($d.Keys | ForEach-Object { '  ' + $_ + ' Stopped 2' }))) }
                '^--install --from-file (\S+) --name (\S+) ' {
                    $v = [regex]::Match($Matches[1], 'toolbox-wsl-(.+)\.wsl').Groups[1].Value
                    $d[$Matches[2]] = @{ Version = $v; User = 'root' }
                    return (& $ok @())
                }
                '^--terminate ' { return (& $ok @()) }
                '^--unregister (\S+)$' { $d.Remove($Matches[1]); return (& $ok @()) }
                '^-d (\S+) -u root -- devbox version$' { return (& $ok @('DEVBOX_VERSION=' + $d[$Matches[1]].Version)) }
                '^-d (\S+) -u root -- devbox create-user (\S+)$' { $d[$Matches[1]].User = $Matches[2]; return (& $ok @()) }
                '^-d (\S+) -- id -un$' { return (& $ok @($d[$Matches[1]].User)) }
                '^-d (\S+) -- id -u$' { if ($d[$Matches[1]].User -eq 'root') { return (& $ok @('0')) }; return (& $ok @('1000')) }
                '^-d (\S+) -- devbox selftest --json$' { return (& $ok @('{"ok": true, "checks": [{"name": "no /mnt/c", "ok": true, "detail": ""}]}')) }
                '^-d (\S+) -u root -- chown ' { return (& $ok @()) }
                default { throw ('unexpected wsl.exe call: ' + $line) }
            }
        }
    }

    It 'installs a new distro: install, .wslconfig, user, config, terminate, self-test' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'distros') | Should -Be 0
        $calls = @($FakeWsl.Calls)
        $install = @($calls | Where-Object { $_ -like '--install --from-file *' })
        $install.Count | Should -Be 1
        $install[0] | Should -BeLike ('--install --from-file *toolbox-wsl-1.2.0.wsl --name DevBox-1.2.0 --location *DevBox-1.2.0 --no-launch')
        $userCall = @($calls | Where-Object { $_ -like '-d DevBox-1.2.0 -u root -- devbox create-user *' })
        $userCall.Count | Should -Be 1
        $iUser = [array]::IndexOf($calls, $userCall[0])
        $iTerm = [array]::IndexOf($calls, '--terminate DevBox-1.2.0')
        $iUser | Should -BeGreaterOrEqual 0
        $iTerm | Should -BeGreaterThan $iUser
        @($FakeWsl.Stdin) | Should -Be @('-d DevBox-1.2.0 -u root -- devbox apply-config')
        $calls | Should -Contain '-d DevBox-1.2.0 -- devbox selftest --json'
        Get-Content (Join-Path $HomeDir '.wslconfig') -Raw | Should -BeLike '*networkingMode=mirrored*guiApplications=false*'
        @($FakeWsl.Cmd).Count | Should -Be 0
        @(Get-ChildItem -Path $b -Filter 'Install-DevBox-*.log').Count | Should -Be 1
    }

    It '-WhatIf makes no change' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'jdoe' } }
        $b = Initialize-TestBundle
        Set-Content -Path (Join-Path $HomeDir '.wslconfig') -Value "[wsl2]`r`nnetworkingMode=nat"
        $before = Get-Content (Join-Path $HomeDir '.wslconfig') -Raw
        $target = Join-Path $TestDrive 'whatif-distros'
        Invoke-DevBoxInstaller -BundleDir $b -InstallDir $target -WhatIf | Should -Be 0
        $readOnly = '^(--version|--list --quiet|--list --verbose|-d \S+ -u root -- devbox version|-d \S+ -- id -un)$'
        @($FakeWsl.Calls | Where-Object { $_ -notmatch $readOnly }) | Should -BeNullOrEmpty
        @($FakeWsl.Stdin).Count | Should -Be 0
        @($FakeWsl.Cmd).Count | Should -Be 0
        Should -Invoke -ModuleName DevBox Invoke-TarExe -Times 0
        Test-Path $target | Should -BeFalse
        Get-Content (Join-Path $HomeDir '.wslconfig') -Raw | Should -Be $before
        @(Get-ChildItem -Path $HomeDir -Filter '.wslconfig.devbox-*' -Force).Count | Should -Be 0
        $FakeWsl.Distros.Keys | Should -Be @('DevBox-1.0.0')
    }

    It 'upgrades side by side and migrates from the previous version' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'jdoe' }; 'Ubuntu' = @{ Version = ''; User = 'me' } }
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'up') -Force -Confirm:$false | Should -Be 0
        $FakeWsl.Calls | Should -Contain '-d DevBox-1.2.0 -u root -- devbox create-user jdoe'
        @($FakeWsl.Cmd).Count | Should -Be 1
        $FakeWsl.Cmd[0] | Should -BeLike 'wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/jdoe *-cpf - . | wsl.exe -d DevBox-1.2.0 -u root -- tar -C /home/jdoe --numeric-owner -xpf -'
        $FakeWsl.Calls | Should -Contain '--unregister DevBox-1.0.0'
        $FakeWsl.Calls | Should -Not -Contain '--unregister Ubuntu'
        $FakeWsl.Distros.ContainsKey('DevBox-1.2.0') | Should -BeTrue
    }

    It 'skips the migration with -SkipMigration' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'jdoe' } }
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'skip') -SkipMigration | Should -Be 0
        @($FakeWsl.Cmd).Count | Should -Be 0
        $FakeWsl.Distros.ContainsKey('DevBox-1.0.0') | Should -BeTrue
    }

    It 'only reconfigures when the same version is already installed' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.2.0' = @{ Version = '1.2.0'; User = 'jdoe' } }
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b | Should -Be 0
        @($FakeWsl.Calls | Where-Object { $_ -like '--install*' -or $_ -like '*create-user*' }).Count | Should -Be 0
        @($FakeWsl.Stdin).Count | Should -Be 1
    }

    It '-ConfigOnly reapplies the config to the installed distro without installing' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'jdoe' } }
        $b = Initialize-TestBundle
        Remove-Item (Join-Path $b '*.wsl')
        Invoke-DevBoxInstaller -BundleDir $b -ConfigOnly -SkipSelfTest | Should -Be 0
        @($FakeWsl.Calls | Where-Object { $_ -like '--install*' -or $_ -like '--import*' -or $_ -like '*create-user*' }).Count | Should -Be 0
        @($FakeWsl.Stdin) | Should -Be @('-d DevBox-1.0.0 -u root -- devbox apply-config')
        $FakeWsl.Calls | Should -Contain '--terminate DevBox-1.0.0'
    }

    It '-Uninstall -Force unregisters the distro' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.2.0' = @{ Version = '1.2.0'; User = 'jdoe' } }
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b -Uninstall -Force -Confirm:$false | Should -Be 0
        $FakeWsl.Distros.Count | Should -Be 0
    }

    It '-Uninstall -WhatIf removes nothing' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.2.0' = @{ Version = '1.2.0'; User = 'jdoe' } }
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b -Uninstall -WhatIf | Should -Be 0
        $FakeWsl.Distros.Count | Should -Be 1
    }

    It '-Migrate -From copies into the newest other DevBox distro' {
        Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'old' }; 'DevBox-1.2.0' = @{ Version = '1.2.0'; User = 'new' } }
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b -Migrate -From 'DevBox-1.0.0' -Force -Confirm:$false | Should -Be 0
        $FakeWsl.Cmd[0] | Should -BeLike 'wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/old * | wsl.exe -d DevBox-1.2.0 -u root -- tar -C /home/new *'
        $FakeWsl.Calls | Should -Contain '-d DevBox-1.2.0 -u root -- chown -R new: /home/new'
    }

    It 'stops before any change when the config is invalid' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle
        Set-Content -Path (Join-Path $b 'config/devbox.json') -Value '{"distro": {"name": "bad name"}}'
        Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
        @($FakeWsl.Calls).Count | Should -Be 0
    }

    It 'stops before any change when config/npm/npmrc holds a literal token' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle
        New-Item -ItemType Directory -Path (Join-Path $b 'config/npm') -Force | Out-Null
        Set-Content -Path (Join-Path $b 'config/npm/npmrc') -Value @('registry=https://npm.example.internal/', '//npm.example.internal/:_authToken=abc123')
        Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
        @($FakeWsl.Calls).Count | Should -Be 0
        $r = @(Get-DevBoxResult | Where-Object Name -EQ 'config/npm/npmrc')
        $r[0].Status | Should -Be 'Error'
        $r[0].Detail | Should -BeLike '*literal secret in npm/npmrc line 2*'
        $r[0].Detail | Should -Not -BeLike '*abc123*'
    }

    It 'stops before any change when the image hash does not match' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value (('0' * 64) + '  toolbox-wsl-1.2.0.wsl')
        Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
        @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 0
    }

    It 'stops before any change with -RequireSignature and no cosign' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b -RequireSignature | Should -Be 2
        @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 0
    }

    It 'stops when the pre-checks fail' {
        Initialize-FakeWsl
        Mock -ModuleName DevBox Get-DevBoxLxssDefaultVersion { 1 }
        $b = Initialize-TestBundle
        Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
        @($FakeWsl.Calls | Where-Object { $_ -ne '--version' }).Count | Should -Be 0
    }
}

Describe 'Install-DevBox.ps1' {
    It 'exposes the documented parameters' {
        $cmd = Get-Command (Join-Path $InstallerDir 'Install-DevBox.ps1')
        foreach ($p in @('WhatIf', 'Confirm', 'ConfigOnly', 'Uninstall', 'Migrate', 'From', 'ApiKey', 'RequireSignature', 'DistroName', 'SkipMigration', 'Force')) {
            $cmd.Parameters.ContainsKey($p) | Should -BeTrue -Because $p
        }
        $cmd.Parameters['ApiKey'].ParameterType | Should -Be ([securestring])
    }
    It 'contains only ASCII characters (Windows PowerShell 5.1 reads BOM-less files as ANSI)' {
        foreach ($f in @(Get-ChildItem -Path $InstallerDir -Recurse -Include '*.ps1', '*.psm1', '*.psd1')) {
            $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
            @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0 -Because $f.Name
        }
    }
}
