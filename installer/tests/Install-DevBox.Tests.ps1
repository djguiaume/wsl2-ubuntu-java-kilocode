#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# End-to-end tests of Invoke-DevBoxInstaller (the body of Install-DevBox.ps1) against a fake wsl.exe.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mock bodies run in the module scope; a global records what the fake commands received.')]
param()

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:InstallerDir = Join-Path $repoRoot 'installer'
    Import-Module (Join-Path $InstallerDir 'DevBox.psm1') -Force
    $script:RepoRoot = $repoRoot
    $script:CreatedStubs = @(. (Join-Path $PSScriptRoot 'ScheduledTaskStubs.ps1'))

    # A release bundle prepared by IT: image, SHA256SUMS, .sigstore.json, cosign.exe, config/ and
    # ide/, sealed with devbox-seal.psd1 (the Authenticode signature itself is mocked).
    function Initialize-TestBundle {
        param([string]$Version = '1.2.0', [scriptblock]$Prepare, [switch]$NoSeal, [switch]$NoCosign)
        $b = Join-Path $TestDrive ('bundle-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $b | Out-Null
        Copy-Item -Recurse (Join-Path $RepoRoot 'schemas') (Join-Path $b 'schemas')
        Copy-Item -Recurse (Join-Path $RepoRoot 'config-templates') (Join-Path $b 'config')
        New-Item -ItemType Directory -Path (Join-Path $b 'ide/vscode') -Force | Out-Null
        Set-Content -Path (Join-Path $b 'ide/vscode/vscode-server.tar.gz') -Value 'payload'
        $wsl = Join-Path $b ('toolbox-wsl-' + $Version + '.wsl')
        [System.IO.File]::WriteAllBytes($wsl, [byte[]](0..255))
        Set-Content -Path ($wsl + '.sigstore.json') -Value '{}'
        if (-not $NoCosign) { Set-Content -Path (Join-Path $b 'cosign.exe') -Value 'fake cosign' }
        $hash = (Get-FileHash -LiteralPath $wsl -Algorithm SHA256).Hash.ToLowerInvariant()
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value ($hash + '  toolbox-wsl-' + $Version + '.wsl')
        if ($Prepare) { & $Prepare $b }
        if (-not $NoSeal) { $null = New-DevBoxSealManifest -BundleDir $b }
        return $b
    }

    function Edit-TestJsonFile {
        param([string]$Path, [scriptblock]$Change)
        $j = Get-Content -Raw -Path $Path | ConvertFrom-Json
        & $Change $j
        Set-Content -Path $Path -Value ($j | ConvertTo-Json -Depth 10)
    }

    # Fake wsl.exe: a list of registered distros with their version and default user.
    function Initialize-FakeWsl {
        param([hashtable]$Distros = @{})
        $global:FakeWsl = @{ Distros = $Distros; Calls = New-Object System.Collections.Generic.List[string]; Stdin = New-Object System.Collections.Generic.List[string]; Cmd = New-Object System.Collections.Generic.List[string] }
    }
}

AfterAll {
    foreach ($n in $script:CreatedStubs) { Remove-Item -Path ('function:global:' + $n) }
}

Describe 'Invoke-DevBoxInstaller' {
    BeforeEach {
        Mock -ModuleName DevBox Get-DevBoxCurrentUserId { 'CORP\jdoe' }
        Mock -ModuleName DevBox Register-ScheduledTask { }
        Mock -ModuleName DevBox Get-ScheduledTask { }
        Mock -ModuleName DevBox Unregister-ScheduledTask { }
        Mock -ModuleName DevBox Write-Host { }
        Mock -ModuleName DevBox Test-DevBoxIsWindows { $true }
        Mock -ModuleName DevBox Test-DevBoxIsElevated { $false }
        Mock -ModuleName DevBox Get-DevBoxWindowsBuild { 22631 }
        Mock -ModuleName DevBox Get-DevBoxWslPolicy { @{} }
        Mock -ModuleName DevBox Get-DevBoxHyperVFirewallState { [pscustomobject]@{ Available = $true; Enabled = 'True'; DefaultOutboundAction = 'Allow'; Error = '' } }
        Mock -ModuleName DevBox Test-DevBoxWslExePresent { $true }
        Mock -ModuleName DevBox Get-DevBoxLxssDefaultVersion { 2 }
        Mock -ModuleName DevBox Get-DevBoxHypervisorInfo { [pscustomobject]@{ HypervisorPresent = $true; FirmwareEnabled = $false } }
        Mock -ModuleName DevBox Get-DevBoxScriptSignature { [pscustomobject]@{ Status = 'NotSigned'; Signer = ''; ExecutionPolicy = 'RemoteSigned' } }
        Mock -ModuleName DevBox Get-DevBoxAuthenticodeSignature { [pscustomobject]@{ Status = 'Valid'; Signer = 'CN=Example IT'; Thumbprint = 'AB12'; TrustedPublisher = $true } }
        Mock -ModuleName DevBox Invoke-CosignExe {
            if ($ArgumentList[0] -eq 'version') { return [pscustomobject]@{ ExitCode = 0; Output = @('GitVersion:    v2.4.1') } }
            [pscustomobject]@{ ExitCode = 0; Output = @('Verified OK') }
        }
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

    It 'installs a new distro: install, user, config, terminate, self-test' {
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
        Test-Path (Join-Path $HomeDir '.wslconfig') | Should -BeFalse
        @($FakeWsl.Cmd).Count | Should -Be 0
        @(Get-ChildItem -Path $b -Filter 'Install-DevBox-*.log').Count | Should -Be 1
    }

    Context '.wslconfig (#55)' {
        It 'leaves an existing .wslconfig untouched by default: no merge, no backup, not read' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle
            $path = Join-Path $HomeDir '.wslconfig'
            [System.IO.File]::WriteAllText($path, "[wsl2]`r`nnetworkingMode=nat`r`nmemory=4GB`r`n")
            Mock -ModuleName DevBox Merge-WslConfigContent { throw '.wslconfig must not be merged' }
            Mock -ModuleName DevBox Set-WslConfig { throw '.wslconfig must not be written' }
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'nowslconfig') | Should -Be 0
            [System.IO.File]::ReadAllText($path) | Should -Be "[wsl2]`r`nnetworkingMode=nat`r`nmemory=4GB`r`n"
            @(Get-ChildItem -Path $HomeDir -Filter '.wslconfig.devbox-*' -Force).Count | Should -Be 0
            Should -Invoke -ModuleName DevBox Merge-WslConfigContent -Times 0
            Should -Invoke -ModuleName DevBox Set-WslConfig -Times 0
            @(Get-DevBoxResult | Where-Object Name -Like '*wslconfig*').Count | Should -Be 0
        }
        It 'merges the [wsl2] keys and checks them in the self-test only when wslconfig.manage is true' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle -Prepare { param($d) Edit-TestJsonFile -Path (Join-Path $d 'config/devbox.json') -Change { param($j) $j.wslconfig.manage = $true } }
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'wslconfig') | Should -Be 0
            Get-Content (Join-Path $HomeDir '.wslconfig') -Raw | Should -BeLike '*networkingMode=mirrored*guiApplications=false*'
            @(Get-DevBoxResult | Where-Object Name -EQ 'Self-test: .wslconfig').Status | Should -Be 'Ok'
        }
        It '-NoWslConfig wins over wslconfig.manage=true' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle -Prepare { param($d) Edit-TestJsonFile -Path (Join-Path $d 'config/devbox.json') -Change { param($j) $j.wslconfig.manage = $true } }
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'nowsl') -NoWslConfig | Should -Be 0
            Test-Path (Join-Path $HomeDir '.wslconfig') | Should -BeFalse
        }
    }

    Context 'host controls (#55)' {
        It 'warns, without blocking, when the host policy pack and the default-deny Hyper-V firewall are absent' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'hh') | Should -Be 0
            (@(Get-DevBoxResult | Where-Object Name -EQ 'Host policy')).Status | Should -Be 'Warn'
            (@(Get-DevBoxResult | Where-Object Name -EQ 'Hyper-V firewall')).Status | Should -Be 'Warn'
            @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 1
        }
        It 'reports both controls as Ok when they are in place' {
            Initialize-FakeWsl
            Mock -ModuleName DevBox Get-DevBoxWslPolicy { $h = @{ AllowWSL = 1 }; foreach ($k in @('AllowInboxWSL', 'AllowWSL1', 'AllowKernelUserSetting', 'AllowKernelCommandLineUserSetting', 'AllowSystemDistroUserSetting', 'AllowDebugShell', 'AllowNestedVirtualization', 'AllowKernelDebugUserSetting', 'AllowNetworkingModeUserSetting', 'AllowFirewallUserSetting', 'AllowDiskMount', 'AllowWSLContainerPrivileged')) { $h[$k] = 0 }; $h }
            Mock -ModuleName DevBox Get-DevBoxHyperVFirewallState { [pscustomobject]@{ Available = $true; Enabled = 'True'; DefaultOutboundAction = 'Block'; Error = '' } }
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'hh-ok') | Should -Be 0
            (@(Get-DevBoxResult | Where-Object Name -EQ 'Host policy')).Status | Should -Be 'Ok'
            (@(Get-DevBoxResult | Where-Object Name -EQ 'Hyper-V firewall')).Status | Should -Be 'Ok'
        }
    }

    Context 'scheduled drift check (#61)' {
        BeforeEach {
            $script:DriftDir = Join-Path $TestDrive ('drift-' + [guid]::NewGuid().ToString('N'))
            $script:EnableDrift = { param($d) Edit-TestJsonFile -Path (Join-Path $d 'config/devbox.json') -Change { param($j) $j.driftCheck.enabled = $true; $j.driftCheck.outputDir = $script:DriftDir; $j.user.name = 'jdoe' } }
        }
        It 'registers no task by default' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'nodrift') | Should -Be 0
            Should -Invoke -ModuleName DevBox Register-ScheduledTask -Times 0
        }
        It 'registers the task for the new distro and its default user when driftCheck.enabled is true' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle -Prepare $EnableDrift
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'drift') | Should -Be 0
            Should -Invoke -ModuleName DevBox Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
                $TaskName -eq 'DevBox-DriftCheck-DevBox' -and @($Action)[0].Arguments -like ('/d /s /c "wsl.exe -d DevBox-1.2.0 -u jdoe -- devbox check --json > "' + $script:DriftDir + '*devbox-check-DevBox.json" 2> *')
            }
            Test-Path $DriftDir | Should -BeTrue
        }
        It 'registers it on -ConfigOnly with the existing default user' {
            Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'olduser' } }
            $b = Initialize-TestBundle -Prepare $EnableDrift
            Invoke-DevBoxInstaller -BundleDir $b -ConfigOnly -SkipSelfTest | Should -Be 0
            Should -Invoke -ModuleName DevBox Register-ScheduledTask -Times 1 -Exactly -ParameterFilter { @($Action)[0].Arguments -like '*wsl.exe -d DevBox-1.0.0 -u olduser -- devbox check --json*' }
        }
        It 'removes an existing task when driftCheck is turned off' {
            Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'jdoe' } }
            Mock -ModuleName DevBox Get-ScheduledTask { [pscustomobject]@{ TaskName = 'DevBox-DriftCheck-DevBox'; Actions = @([pscustomobject]@{ Arguments = '/d /s /c "wsl.exe -d DevBox-1.0.0 -u jdoe -- devbox check --json > "x" 2> "y""' }) } }
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b -ConfigOnly -SkipSelfTest | Should -Be 0
            Should -Invoke -ModuleName DevBox Unregister-ScheduledTask -Times 1 -Exactly
        }
        It '-Uninstall removes the task of the removed distribution' {
            Initialize-FakeWsl -Distros @{ 'DevBox-1.2.0' = @{ Version = '1.2.0'; User = 'jdoe' } }
            Mock -ModuleName DevBox Get-ScheduledTask { [pscustomobject]@{ TaskName = 'DevBox-DriftCheck-DevBox'; Actions = @([pscustomobject]@{ Arguments = '/d /s /c "wsl.exe -d DevBox-1.2.0 -u jdoe -- devbox check --json > "x" 2> "y""' }) } }
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b -Uninstall -Force -Confirm:$false | Should -Be 0
            Should -Invoke -ModuleName DevBox Unregister-ScheduledTask -Times 1 -Exactly -ParameterFilter { $TaskName -eq 'DevBox-DriftCheck-DevBox' }
        }
        It '-Uninstall -WhatIf keeps the task' {
            Initialize-FakeWsl -Distros @{ 'DevBox-1.2.0' = @{ Version = '1.2.0'; User = 'jdoe' } }
            Mock -ModuleName DevBox Get-ScheduledTask { [pscustomobject]@{ TaskName = 'DevBox-DriftCheck-DevBox'; Actions = @([pscustomobject]@{ Arguments = 'wsl.exe -d DevBox-1.2.0 -u jdoe x' }) } }
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b -Uninstall -WhatIf | Should -Be 0
            Should -Invoke -ModuleName DevBox Unregister-ScheduledTask -Times 0
        }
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
        $FakeWsl.Cmd[0] | Should -BeLike 'wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/jdoe *-cpf - . | wsl.exe -d DevBox-1.2.0 -u jdoe -- tar -C /home/jdoe --no-same-owner -xpf -'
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
        $FakeWsl.Cmd[0] | Should -BeLike 'wsl.exe -d DevBox-1.0.0 -u root -- tar -C /home/old * | wsl.exe -d DevBox-1.2.0 -u new -- tar -C /home/new *'
        $FakeWsl.Calls | Should -Contain '-d DevBox-1.2.0 -u root -- chown -R -h new: /home/new'
    }

    It 'stops before any change when the config is invalid' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle
        Set-Content -Path (Join-Path $b 'config/devbox.json') -Value '{"distro": {"name": "bad name"}}'
        Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
        @($FakeWsl.Calls).Count | Should -Be 0
    }

    It 'stops before any change when the image hash does not match' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle
        Set-Content -Path (Join-Path $b 'SHA256SUMS') -Value (('0' * 64) + '  toolbox-wsl-1.2.0.wsl')
        Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
        @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 0
    }

    It 'verifies the image with cosign and the release identity of this repository by default' {
        Initialize-FakeWsl
        $b = Initialize-TestBundle -Prepare { param($d) Edit-TestJsonFile -Path (Join-Path $d 'config/devbox.json') -Change { param($j) $j.verification.PSObject.Properties.Remove('certificateIdentityRegexp') } }
        Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'id') | Should -Be 0
        Should -Invoke -ModuleName DevBox Invoke-CosignExe -Times 1 -ParameterFilter {
            ($ArgumentList -join ' ') -like '*--certificate-identity-regexp ^https://github\.com/djguiaume/wsl2-ubuntu-java-kilocode/\.github/workflows/release\.yml@refs/tags/v.+$ *'
        }
    }

    Context 'fail closed (#54)' {
        It 'stops before reading config/ when the bundle is not sealed' {
            Initialize-FakeWsl
            Mock -ModuleName DevBox Read-DevBoxJsonFile { throw 'config must not be read' }
            $b = Initialize-TestBundle -NoSeal
            Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
            @($FakeWsl.Calls).Count | Should -Be 0
            Should -Invoke -ModuleName DevBox Read-DevBoxJsonFile -Times 0
            @(Get-DevBoxResult | Where-Object { $_.Status -eq 'Error' -and $_.Detail -like '*not sealed*' }).Count | Should -Be 1
        }
        It 'stops when the seal is <Case>' -ForEach @(
            @{ Case = 'not signed'; Sig = @{ Status = 'NotSigned'; Signer = ''; Thumbprint = ''; TrustedPublisher = $false }; Expect = '*not signed*' }
            @{ Case = 'edited after signing'; Sig = @{ Status = 'HashMismatch'; Signer = 'CN=Example IT'; Thumbprint = 'AB12'; TrustedPublisher = $true }; Expect = '*modified after it was signed*' }
            @{ Case = 'signed by an untrusted publisher'; Sig = @{ Status = 'Valid'; Signer = 'CN=Someone'; Thumbprint = 'CD34'; TrustedPublisher = $false }; Expect = '*not in Trusted Publishers*' }
            @{ Case = 'unverifiable (no Authenticode)'; Sig = @{ Status = 'Unknown'; Signer = ''; Thumbprint = ''; TrustedPublisher = $false }; Expect = '*status Unknown*' }
        ) {
            Initialize-FakeWsl
            $script:TestSig = [pscustomobject]$Sig
            Mock -ModuleName DevBox Get-DevBoxAuthenticodeSignature { $script:TestSig }
            Mock -ModuleName DevBox Read-DevBoxJsonFile { throw 'config must not be read' }
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
            @($FakeWsl.Calls).Count | Should -Be 0
            Should -Invoke -ModuleName DevBox Read-DevBoxJsonFile -Times 0
            (@(Get-DevBoxResult | Where-Object Status -EQ 'Error') | ForEach-Object { $_.Detail }) -join "`n" | Should -BeLike $Expect
        }
        It 'stops before reading config/ when <Case> after sealing' -ForEach @(
            @{ Case = 'a config file was changed'; Change = { param($d) Add-Content -Path (Join-Path $d 'config/devbox.json') -Value ' ' }; Expect = 'config/devbox.json: modified after sealing*' }
            @{ Case = 'a CA certificate was added'; Change = { param($d) Set-Content -Path (Join-Path $d 'config/certs/rogue.crt') -Value 'x' }; Expect = 'config/certs/rogue.crt: not covered by the seal*' }
            @{ Case = 'an IDE payload was replaced'; Change = { param($d) Set-Content -Path (Join-Path $d 'ide/vscode/vscode-server.tar.gz') -Value 'evil' }; Expect = 'ide/vscode/vscode-server.tar.gz: modified after sealing*' }
            @{ Case = 'an IDE payload was removed'; Change = { param($d) Remove-Item -Path (Join-Path $d 'ide/vscode/vscode-server.tar.gz') }; Expect = 'ide/vscode/vscode-server.tar.gz: listed in the seal but missing' }
            @{ Case = 'the image was replaced'; Change = { param($d) [System.IO.File]::WriteAllBytes((Join-Path $d 'toolbox-wsl-1.2.0.wsl'), [byte[]](9..99)) }; Expect = 'toolbox-wsl-1.2.0.wsl: modified after sealing*' }
            @{ Case = 'cosign.exe was replaced'; Change = { param($d) Set-Content -Path (Join-Path $d 'cosign.exe') -Value 'always exit 0' }; Expect = 'cosign.exe: modified after sealing*' }
        ) {
            Initialize-FakeWsl
            $b = Initialize-TestBundle
            & $Change $b
            Mock -ModuleName DevBox Read-DevBoxJsonFile { throw 'config must not be read' }
            Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
            @($FakeWsl.Calls).Count | Should -Be 0
            Should -Invoke -ModuleName DevBox Read-DevBoxJsonFile -Times 0
            @(Get-DevBoxResult | Where-Object { $_.Status -eq 'Error' -and $_.Detail -like $Expect }).Count | Should -Be 1
        }
        It 'still refuses a changed file with -SkipSignatureCheck when a seal is present' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle
            Add-Content -Path (Join-Path $b 'config/devbox.json') -Value ' '
            Invoke-DevBoxInstaller -BundleDir $b -SkipSignatureCheck | Should -Be 2
            @($FakeWsl.Calls).Count | Should -Be 0
        }
        It 'refuses -ConfigOnly from an unsealed bundle' {
            Initialize-FakeWsl -Distros @{ 'DevBox-1.0.0' = @{ Version = '1.0.0'; User = 'jdoe' } }
            $b = Initialize-TestBundle -NoSeal
            Invoke-DevBoxInstaller -BundleDir $b -ConfigOnly -SkipSelfTest | Should -Be 2
            @($FakeWsl.Stdin).Count | Should -Be 0
        }
        It 'stops before any change when cosign is missing, even with verification.requireSignature=false' {
            Initialize-FakeWsl
            Mock -ModuleName DevBox Find-CosignExe { $null }
            $b = Initialize-TestBundle -NoCosign -Prepare { param($d) Edit-TestJsonFile -Path (Join-Path $d 'config/devbox.json') -Change { param($j) $j.verification | Add-Member -NotePropertyName requireSignature -NotePropertyValue $false -Force } }
            Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
            @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 0
            @(Get-DevBoxResult | Where-Object { $_.Name -eq 'Signature' -and $_.Status -eq 'Error' }).Count | Should -Be 1
        }
        It 'stops before any change when the .sigstore.json bundle is missing' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle -Prepare { param($d) Remove-Item -Path (Join-Path $d 'toolbox-wsl-1.2.0.wsl.sigstore.json') }
            Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
            @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 0
        }
        It 'stops before any change when cosign rejects the image' {
            Initialize-FakeWsl
            Mock -ModuleName DevBox Invoke-CosignExe { [pscustomobject]@{ ExitCode = 1; Output = @('error: none of the expected identities matched') } } -ParameterFilter { $ArgumentList[0] -eq 'verify-blob' }
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
            @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 0
        }
        It 'installs an unsealed bundle without cosign only with -SkipSignatureCheck, and logs it' {
            Initialize-FakeWsl
            Mock -ModuleName DevBox Find-CosignExe { $null }
            $b = Initialize-TestBundle -NoSeal -NoCosign
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'skip-sig') -SkipSignatureCheck | Should -Be 0
            @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 1
            @(Get-DevBoxResult | Where-Object { $_.Status -eq 'Warn' -and $_.Detail -like 'SKIPPED with -SkipSignatureCheck*' }).Count | Should -Be 1
            Get-Content -Raw (Get-DevBoxLogPath) | Should -BeLike '*SKIPPED with -SkipSignatureCheck*'
        }
        It 'refuses a cosign.exe that does not match verification.cosignSha256 (#66)' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle -Prepare { param($d) Edit-TestJsonFile -Path (Join-Path $d 'config/devbox.json') -Change { param($j) $j.verification.cosignSha256 = ('0' * 64) } }
            Invoke-DevBoxInstaller -BundleDir $b | Should -Be 2
            @($FakeWsl.Calls | Where-Object { $_ -like '--install*' }).Count | Should -Be 0
            @(Get-DevBoxResult | Where-Object { $_.Name -eq 'cosign' -and $_.Status -eq 'Error' }).Count | Should -Be 1
        }
        It 'uses the pinned cosign deployed by device management (verification.cosignPath)' {
            Initialize-FakeWsl
            $deployed = Join-Path $TestDrive ('ProgramFiles-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $deployed | Out-Null
            Set-Content -Path (Join-Path $deployed 'cosign.exe') -Value 'deployed cosign'
            $deployedHash = (Get-FileHash -LiteralPath (Join-Path $deployed 'cosign.exe') -Algorithm SHA256).Hash.ToLowerInvariant()
            $b = Initialize-TestBundle -NoCosign -Prepare { param($d) Edit-TestJsonFile -Path (Join-Path $d 'config/devbox.json') -Change { param($j) $j.verification.cosignPath = (Join-Path $deployed 'cosign.exe'); $j.verification.cosignSha256 = $deployedHash; $j.verification.cosignVersion = '2.4.1' } }
            Invoke-DevBoxInstaller -BundleDir $b -InstallDir (Join-Path $TestDrive 'dm') | Should -Be 0
            Should -Invoke -ModuleName DevBox Invoke-CosignExe -ParameterFilter { $Path -eq (Join-Path $deployed 'cosign.exe') -and $ArgumentList[0] -eq 'verify-blob' } -Times 1 -Exactly
            (@(Get-DevBoxResult | Where-Object Name -EQ 'cosign')).Status | Should -Be 'Ok'
        }
        It 'refuses -RequireSignature together with -SkipSignatureCheck' {
            Initialize-FakeWsl
            $b = Initialize-TestBundle
            Invoke-DevBoxInstaller -BundleDir $b -RequireSignature -SkipSignatureCheck | Should -Be 2
            @($FakeWsl.Calls).Count | Should -Be 0
        }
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
        foreach ($p in @('WhatIf', 'Confirm', 'ConfigOnly', 'Uninstall', 'Migrate', 'From', 'ApiKey', 'RequireSignature', 'SkipSignatureCheck', 'DistroName', 'SkipMigration', 'Force')) {
            $cmd.Parameters.ContainsKey($p) | Should -BeTrue -Because $p
        }
        $cmd.Parameters['ApiKey'].ParameterType | Should -Be ([securestring])
        foreach ($set in @('Install', 'ConfigOnly', 'Uninstall', 'Migrate')) {
            @($cmd.ParameterSets | Where-Object Name -EQ $set).Parameters.Name | Should -Contain 'SkipSignatureCheck' -Because $set
        }
    }
    It 'Seal-DevBoxBundle.ps1 exposes the documented parameters' {
        $cmd = Get-Command (Join-Path $InstallerDir 'Seal-DevBoxBundle.ps1')
        foreach ($p in @('BundleDir', 'CertificateThumbprint', 'TimestampServer', 'SignScripts', 'NoSign', 'WhatIf')) {
            $cmd.Parameters.ContainsKey($p) | Should -BeTrue -Because $p
        }
    }
    It 'contains only ASCII characters (Windows PowerShell 5.1 reads BOM-less files as ANSI)' {
        foreach ($f in @(Get-ChildItem -Path $InstallerDir -Recurse -Include '*.ps1', '*.psm1', '*.psd1')) {
            $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
            @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0 -Because $f.Name
        }
    }
}
