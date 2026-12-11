#Requires -Version 5.1
<#
.SYNOPSIS
    Helper module of Install-DevBox.ps1 (WSL2 developer toolbox installer).

.DESCRIPTION
    Every call to an external program (wsl.exe, cmd.exe, tar.exe, cosign) and every Windows-only
    query goes through a small wrapper function so that the logic can be unit tested with Pester
    on any platform. The module never performs an action that needs administrator rights.

    Compatible with Windows PowerShell 5.1 and PowerShell 7. Keep this file ASCII only.
#>

Set-StrictMode -Version 2.0

# ---------------------------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------------------------
$script:MinWslVersion = [version]'2.4.4'
$script:MinWindowsBuild = 19043          # Windows 10 21H1 + KB5020030 (Store/MSI WSL), see docs/poc
$script:MirroredNetworkingMinBuild = 22621  # Windows 11 22H2
$script:DistroNamePattern = '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
$script:LinuxUserPattern = '^[a-z_][a-z0-9_-]{0,31}$'
$script:LogFile = $null
$script:Summary = $null
# Signer of the official releases (#54): the release workflow of this repository on a v* tag. Used
# when devbox.json has no verification.certificateIdentityRegexp; never "any repository".
$script:DefaultCertificateIdentityRegexp = '^https://github\.com/djguiaume/wsl2-ubuntu-java-kilocode/\.github/workflows/release\.yml@refs/tags/v.+$'
$script:DefaultCertificateOidcIssuer = 'https://token.actions.githubusercontent.com'
# Bundle seal written by Seal-DevBoxBundle.ps1 (#54), Authenticode-signed by the organisation.
$script:SealFileName = 'devbox-seal.psd1'
$script:SealFormatVersion = 1
$script:FileHashCache = @{}
# Hyper-V firewall VM creator id of WSL (docs/host-policy.md section 3).
$script:WslVmCreatorId = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
# WSL host policy pack (docs/host-policy.md section 2): HKLM\Software\Policies\WSL value -> recommended.
$script:RecommendedWslPolicy = [ordered]@{
    AllowInboxWSL = 0
    AllowWSL1 = 0
    AllowKernelUserSetting = 0
    AllowKernelCommandLineUserSetting = 0
    AllowSystemDistroUserSetting = 0
    AllowDebugShell = 0
    AllowNestedVirtualization = 0
    AllowKernelDebugUserSetting = 0
    AllowNetworkingModeUserSetting = 0
    AllowFirewallUserSetting = 0
    AllowDiskMount = 0
    AllowWSLContainerPrivileged = 0
}

# ---------------------------------------------------------------------------------------------
# Logging and summary
# ---------------------------------------------------------------------------------------------
function Initialize-DevBoxLog {
    <#
    .SYNOPSIS
        Creates the log file beside the script, or in %TEMP% when that folder is read-only.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Directory,
        [string]$Timestamp = (Get-Date -Format 'yyyyMMdd-HHmmss')
    )
    $name = 'Install-DevBox-' + $Timestamp + '.log'
    $candidates = @($Directory, [System.IO.Path]::GetTempPath())
    $script:LogFile = $null
    foreach ($dir in $candidates) {
        if ([string]::IsNullOrEmpty($dir)) { continue }
        $path = Join-Path $dir $name
        try {
            $header = '# Install-DevBox log ' + (Get-Date -Format o) + [Environment]::NewLine
            [System.IO.File]::WriteAllText($path, $header, (New-Object System.Text.UTF8Encoding($false)))
            $script:LogFile = $path
            break
        }
        catch {
            Write-Verbose ('Cannot write log file in ' + $dir + ': ' + $_.Exception.Message)
        }
    }
    $script:Summary = New-Object System.Collections.Generic.List[object]
    return $script:LogFile
}

function Get-DevBoxLogPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return $script:LogFile
}

function Write-DevBoxLog {
    <#
    .SYNOPSIS
        Writes a message on screen and to the log file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)][AllowEmptyString()][string]$Message,
        [ValidateSet('Info', 'Ok', 'Warn', 'Error', 'Step', 'Detail')][string]$Level = 'Info'
    )
    $prefix = @{ Info = '   '; Ok = '[OK]'; Warn = '[WARN]'; Error = '[FAIL]'; Step = '==>'; Detail = '    ' }[$Level]
    $line = $prefix + ' ' + $Message
    switch ($Level) {
        'Ok' { Write-Host $line -ForegroundColor Green }
        'Warn' { Write-Host $line -ForegroundColor Yellow }
        'Error' { Write-Host $line -ForegroundColor Red }
        'Step' { Write-Host ''; Write-Host $line -ForegroundColor Cyan }
        default { Write-Host $line }
    }
    if ($script:LogFile) {
        try {
            $stamp = Get-Date -Format 'HH:mm:ss'
            [System.IO.File]::AppendAllText($script:LogFile, ($stamp + ' ' + $Level.ToUpperInvariant() + ' ' + $Message + [Environment]::NewLine))
        }
        catch {
            Write-Verbose ('Cannot append to log: ' + $_.Exception.Message)
        }
    }
}

function Add-DevBoxResult {
    <#
    .SYNOPSIS
        Records a check result for the final summary and logs it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Ok', 'Warn', 'Error')][string]$Status,
        [AllowEmptyString()][string]$Detail = ''
    )
    if ($null -eq $script:Summary) { $script:Summary = New-Object System.Collections.Generic.List[object] }
    $script:Summary.Add([pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail })
    $text = $Name
    if ($Detail) { $text = $Name + ': ' + $Detail }
    Write-DevBoxLog -Message $text -Level $Status
}

function Get-DevBoxResult {
    [CmdletBinding()]
    [OutputType([object[]])]
    param()
    if ($null -eq $script:Summary) { return @() }
    return $script:Summary.ToArray()
}

function Write-DevBoxSummary {
    <#
    .SYNOPSIS
        Prints the summary table and returns $true when there is no error.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Title = 'Summary')
    $results = @(Get-DevBoxResult)
    Write-DevBoxLog -Message $Title -Level Step
    foreach ($r in $results) {
        Write-DevBoxLog -Message ('{0,-6} {1} {2}' -f $r.Status.ToUpperInvariant(), $r.Name, $r.Detail) -Level Detail
    }
    $errors = @($results | Where-Object { $_.Status -eq 'Error' }).Count
    $warnings = @($results | Where-Object { $_.Status -eq 'Warn' }).Count
    Write-DevBoxLog -Message ('{0} check(s), {1} error(s), {2} warning(s). Log: {3}' -f $results.Count, $errors, $warnings, $script:LogFile) -Level Info
    return ($errors -eq 0)
}

# ---------------------------------------------------------------------------------------------
# External command wrappers (mocked in tests)
# ---------------------------------------------------------------------------------------------
function ConvertTo-CommandLineArgument {
    <#
    .SYNOPSIS
        Quotes one argument following the MSVCRT/CommandLineToArgvW rules.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Argument)
    if ($Argument.Length -gt 0 -and $Argument -notmatch '[\s"]') { return $Argument }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($c in $Argument.ToCharArray()) {
        if ($c -eq '\') { $backslashes++; continue }
        if ($c -eq '"') {
            [void]$sb.Append('\' * ($backslashes * 2 + 1))
            [void]$sb.Append('"')
        }
        else {
            if ($backslashes -gt 0) { [void]$sb.Append('\' * $backslashes) }
            [void]$sb.Append($c)
        }
        $backslashes = 0
    }
    if ($backslashes -gt 0) { [void]$sb.Append('\' * ($backslashes * 2)) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Join-CommandLine {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$ArgumentList)
    $quoted = foreach ($a in $ArgumentList) { ConvertTo-CommandLineArgument -Argument $a }
    return (@($quoted) -join ' ')
}

function Invoke-WslExe {
    <#
    .SYNOPSIS
        Runs wsl.exe and returns @{ ExitCode; Output } with UTF-8 decoding and NUL characters removed.
    .NOTES
        wsl.exe writes UTF-16LE unless WSL_UTF8=1. Output of Linux commands is UTF-8 anyway.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string[]]$ArgumentList)
    $ErrorActionPreference = 'Continue'
    $env:WSL_UTF8 = '1'
    $previous = $null
    try { $previous = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) }
    catch { $previous = $null; Write-Verbose 'Console encoding cannot be changed.' }
    Write-Verbose ('wsl.exe ' + ($ArgumentList -join ' '))
    try {
        $raw = & wsl.exe @ArgumentList 2>&1
        $code = $LASTEXITCODE
    }
    catch {
        $raw = @($_.Exception.Message)
        $code = 9009
    }
    finally {
        if ($null -ne $previous) {
            try { [Console]::OutputEncoding = $previous } catch { Write-Verbose 'Console encoding cannot be restored.' }
        }
    }
    $lines = @(foreach ($item in @($raw)) { ([string]$item).Replace([string][char]0, '').TrimEnd([char]13) })
    return [pscustomobject]@{ ExitCode = $code; Output = $lines }
}

function Invoke-WslWithInput {
    <#
    .SYNOPSIS
        Runs wsl.exe with a raw byte stream on stdin (a file or a byte array).
    .NOTES
        Windows PowerShell 5.1 re-encodes text piped to native commands, which corrupts binary data.
        System.Diagnostics.Process with the raw BaseStream is byte exact on 5.1 and 7.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][string[]]$ArgumentList,
        [string]$InputFile,
        [byte[]]$InputBytes
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'wsl.exe'
    $psi.Arguments = Join-CommandLine -ArgumentList $ArgumentList
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.EnvironmentVariables['WSL_UTF8'] = '1'
    Write-Verbose ('wsl.exe ' + $psi.Arguments + ' < (stdin)')
    $process = [System.Diagnostics.Process]::Start($psi)
    try {
        $stdin = $process.StandardInput.BaseStream
        if ($InputFile) {
            $fs = [System.IO.File]::OpenRead($InputFile)
            try { $fs.CopyTo($stdin) } finally { $fs.Dispose() }
        }
        elseif ($null -ne $InputBytes) {
            $stdin.Write($InputBytes, 0, $InputBytes.Length)
        }
        $stdin.Flush()
    }
    catch [System.IO.IOException] {
        Write-Verbose ('stdin closed early by the command: ' + $_.Exception.Message)
    }
    finally {
        try { $process.StandardInput.Close() } catch { Write-Verbose 'stdin already closed.' }
    }
    $process.WaitForExit()
    return $process.ExitCode
}

function Invoke-CmdExe {
    <#
    .SYNOPSIS
        Runs one command line through cmd.exe /d /s /c (used for byte-exact pipes between wsl.exe processes).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory = $true)][string]$CommandLine)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'cmd.exe'
    $psi.Arguments = '/d /s /c "' + $CommandLine + '"'
    $psi.UseShellExecute = $false
    $psi.EnvironmentVariables['WSL_UTF8'] = '1'
    Write-Verbose ('cmd.exe ' + $psi.Arguments)
    $process = [System.Diagnostics.Process]::Start($psi)
    $process.WaitForExit()
    return $process.ExitCode
}

function Invoke-TarExe {
    <#
    .SYNOPSIS
        Runs the Windows built-in tar.exe (bsdtar, present since Windows 10 1803).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory = $true)][string[]]$ArgumentList)
    $ErrorActionPreference = 'Continue'
    Write-Verbose ('tar.exe ' + ($ArgumentList -join ' '))
    $out = & tar.exe @ArgumentList 2>&1
    foreach ($l in @($out)) { Write-Verbose ([string]$l) }
    return $LASTEXITCODE
}

function Invoke-CosignExe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$ArgumentList
    )
    $ErrorActionPreference = 'Continue'
    $out = & $Path @ArgumentList 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{ ExitCode = $code; Output = @(foreach ($o in @($out)) { [string]$o }) }
}

function Find-CosignExe {
    <#
    .SYNOPSIS
        Finds cosign: the path configured by IT (verification.cosignPath, for example a copy
        deployed by device management), else the bundle folder, else PATH. A configured path that
        does not exist returns $null: no fallback (#66).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$BundleDir, [string]$ConfiguredPath)
    if ($ConfiguredPath) {
        $p = [Environment]::ExpandEnvironmentVariables($ConfiguredPath)
        if (-not [System.IO.Path]::IsPathRooted($p)) { $p = Join-Path $BundleDir $p }
        if (Test-Path -LiteralPath $p -PathType Leaf) { return (Resolve-Path -LiteralPath $p).ProviderPath }
        return $null
    }
    foreach ($n in @('cosign.exe', 'cosign')) {
        $local = Join-Path $BundleDir $n
        if (Test-Path -LiteralPath $local -PathType Leaf) { return $local }
    }
    foreach ($n in @('cosign.exe', 'cosign')) {
        $cmd = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { return $cmd.Source }
    }
    return $null
}

function Test-DevBoxIsWindows {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

function Test-DevBoxWslExePresent {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return [bool](Get-Command wsl.exe -CommandType Application -ErrorAction SilentlyContinue)
}

function Test-DevBoxIsElevated {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $p = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch { return $false }
}

function Get-DevBoxWindowsBuild {
    [CmdletBinding()]
    [OutputType([int])]
    param()
    try {
        $v = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name CurrentBuildNumber -ErrorAction Stop
        return [int]$v.CurrentBuildNumber
    }
    catch {
        return [System.Environment]::OSVersion.Version.Build
    }
}

function Get-DevBoxHypervisorInfo {
    <#
    .SYNOPSIS
        Returns HypervisorPresent and VirtualizationFirmwareEnabled (both readable as a standard user).
    #>
    [CmdletBinding()]
    param()
    $info = [pscustomobject]@{ HypervisorPresent = $null; FirmwareEnabled = $null }
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $info.HypervisorPresent = [bool]$cs.HypervisorPresent
    }
    catch { Write-Verbose ('Win32_ComputerSystem unavailable: ' + $_.Exception.Message) }
    try {
        $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $info.FirmwareEnabled = [bool]$cpu.VirtualizationFirmwareEnabled
    }
    catch { Write-Verbose ('Win32_Processor unavailable: ' + $_.Exception.Message) }
    return $info
}

function Get-DevBoxWslPolicy {
    <#
    .SYNOPSIS
        Reads the WSL group policy values (HKLM\SOFTWARE\Policies\WSL), readable without elevation.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    $result = @{}
    try {
        $p = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\WSL' -ErrorAction Stop
        foreach ($prop in $p.PSObject.Properties) {
            if ($prop.Name -notlike 'PS*') { $result[$prop.Name] = $prop.Value }
        }
    }
    catch { Write-Verbose 'No WSL policy key.' }
    return $result
}

function Get-DevBoxHyperVFirewallState {
    <#
    .SYNOPSIS
        Reads the Hyper-V firewall settings of the WSL virtual machine (Windows 11 22H2+), without
        elevation. Available is $false where the NetSecurity cmdlets do not exist.
    .OUTPUTS
        @{ Available; Enabled; DefaultOutboundAction; Error }
    #>
    [CmdletBinding()]
    param()
    $state = [pscustomobject]@{ Available = $false; Enabled = ''; DefaultOutboundAction = ''; Error = '' }
    $vmCmd = Get-Command Get-NetFirewallHyperVVMSetting -ErrorAction SilentlyContinue
    if (-not $vmCmd) { return $state }
    $state.Available = $true
    try {
        $vm = @(& $vmCmd -PolicyStore ActiveStore -Name $script:WslVmCreatorId -ErrorAction Stop) | Select-Object -First 1
        if ($vm) {
            $state.Enabled = [string]$vm.Enabled
            $state.DefaultOutboundAction = [string]$vm.DefaultOutboundAction
        }
        if (-not $state.DefaultOutboundAction -or $state.DefaultOutboundAction -eq 'NotConfigured') {
            # Not set per VM: the per-profile defaults apply; default-deny only if every profile blocks.
            $profileCmd = Get-Command Get-NetFirewallHyperVProfile -ErrorAction SilentlyContinue
            if ($profileCmd) {
                $profiles = @(& $profileCmd -PolicyStore ActiveStore -ErrorAction Stop | Where-Object {
                        -not $_.PSObject.Properties['VMCreatorId'] -or [string]$_.VMCreatorId -eq $script:WslVmCreatorId
                    })
                if ($profiles.Count -gt 0) {
                    $blocking = @($profiles | Where-Object { [string]$_.DefaultOutboundAction -eq 'Block' })
                    if ($blocking.Count -eq $profiles.Count) { $state.DefaultOutboundAction = 'Block' }
                    else { $state.DefaultOutboundAction = 'Allow' }
                    $off = @($profiles | Where-Object { [string]$_.Enabled -eq 'False' })
                    if ($off.Count -gt 0 -and ($state.Enabled -eq '' -or $state.Enabled -eq 'NotConfigured')) { $state.Enabled = 'False' }
                }
            }
        }
    }
    catch { $state.Error = $_.Exception.Message }
    return $state
}

function Get-DevBoxLxssDefaultVersion {
    <#
    .SYNOPSIS
        Returns the per-user WSL default version (HKCU Lxss DefaultVersion), 2 when not set.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()
    try {
        $v = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -Name DefaultVersion -ErrorAction Stop
        return [int]$v.DefaultVersion
    }
    catch { return 2 }
}

function Get-DevBoxScriptSignature {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $status = 'Unknown'
    $signer = ''
    $cmd = Get-Command Get-AuthenticodeSignature -ErrorAction SilentlyContinue
    if ($cmd) {
        try {
            $sig = Get-AuthenticodeSignature -FilePath $Path -ErrorAction Stop
            $status = [string]$sig.Status
            if ($sig.SignerCertificate) { $signer = $sig.SignerCertificate.Subject }
        }
        catch { Write-Verbose $_.Exception.Message }
    }
    $policy = 'Unknown'
    try { $policy = [string](Get-ExecutionPolicy) } catch { Write-Verbose 'Get-ExecutionPolicy failed.' }
    return [pscustomobject]@{ Status = $status; Signer = $signer; ExecutionPolicy = $policy }
}

function Get-DevBoxAuthenticodeSignature {
    <#
    .SYNOPSIS
        Authenticode status of a file, its signer and whether the signer is a Trusted Publisher.
    .DESCRIPTION
        TrustedPublisher is $true when the signer certificate is in Cert:\LocalMachine\TrustedPublisher
        or Cert:\CurrentUser\TrustedPublisher (the store IT deploys its code signing certificate to,
        as for an AllSigned execution policy). Status is 'Unknown' where Authenticode is not
        available (PowerShell on Linux).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $r = [pscustomobject]@{ Status = 'Unknown'; Signer = ''; Thumbprint = ''; TrustedPublisher = $false }
    if (-not (Get-Command Get-AuthenticodeSignature -ErrorAction SilentlyContinue)) { return $r }
    try {
        $sig = Get-AuthenticodeSignature -FilePath $Path -ErrorAction Stop
        $r.Status = [string]$sig.Status
        if ($sig.SignerCertificate) {
            $r.Signer = [string]$sig.SignerCertificate.Subject
            $r.Thumbprint = [string]$sig.SignerCertificate.Thumbprint
            foreach ($store in @('Cert:\LocalMachine\TrustedPublisher', 'Cert:\CurrentUser\TrustedPublisher')) {
                try {
                    if (Test-Path -LiteralPath ($store + '\' + $r.Thumbprint)) { $r.TrustedPublisher = $true; break }
                }
                catch { Write-Verbose $_.Exception.Message }
            }
        }
    }
    catch { Write-Verbose $_.Exception.Message }
    return $r
}

function Set-DevBoxAuthenticodeSignature {
    <#
    .SYNOPSIS
        Signs a file with Set-AuthenticodeSignature (SHA-256, optional RFC 3161 timestamp).
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Certificate,
        [string]$TimestampServer
    )
    if (-not (Get-Command Set-AuthenticodeSignature -ErrorAction SilentlyContinue)) {
        throw 'Set-AuthenticodeSignature is not available: sign on Windows, or use -NoSign and signtool.'
    }
    if (-not $PSCmdlet.ShouldProcess($Path, 'Authenticode sign')) { return 'WhatIf' }
    $p = @{ FilePath = $Path; Certificate = $Certificate; HashAlgorithm = 'SHA256'; IncludeChain = 'NotRoot'; ErrorAction = 'Stop' }
    if ($TimestampServer) { $p['TimestampServer'] = $TimestampServer }
    $sig = Set-AuthenticodeSignature @p
    return [string]$sig.Status
}

function Get-DevBoxFileSha256 {
    <#
    .SYNOPSIS
        Lower-case SHA-256 of a file, cached by path, size and modification time (the image is
        hashed once even though SHA256SUMS and the seal both list it).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $key = $item.FullName + '|' + $item.Length + '|' + $item.LastWriteTimeUtc.Ticks
    if ($script:FileHashCache.ContainsKey($key)) { return $script:FileHashCache[$key] }
    $h = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $script:FileHashCache[$key] = $h
    return $h
}

function Get-DevBoxHomeDirectory {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    return $HOME
}

function Read-DevBoxSecret {
    [CmdletBinding()]
    [OutputType([securestring])]
    param([Parameter(Mandatory = $true)][string]$Prompt)
    return (Read-Host -Prompt $Prompt -AsSecureString)
}

function Test-DevBoxInteractive {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if (-not [Environment]::UserInteractive) { return $false }
    foreach ($a in [Environment]::GetCommandLineArgs()) {
        if ($a -match '^-NonI') { return $false }
    }
    return $true
}

# ---------------------------------------------------------------------------------------------
# Parsing helpers
# ---------------------------------------------------------------------------------------------
function ConvertFrom-WslVersionOutput {
    <#
    .SYNOPSIS
        Extracts the WSL version from `wsl --version` output, whatever the display language.
    .DESCRIPTION
        The first line of `wsl --version` is always the WSL version ("WSL version: 2.4.4.0",
        "Version de WSL : 2.4.4.0", "WSL-Version: 2.4.4.0", ...). Labels are localised, so only the
        first dotted number with at least three parts is used. NUL characters (UTF-16 output read
        as single bytes) and a BOM are removed first.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Text)
    $all = ($Text -join "`n").Replace([string][char]0, '').Replace([string][char]0xFEFF, '')
    foreach ($line in ($all -split "`r?`n")) {
        $m = [regex]::Match($line, '(?<![\d.])(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?(?![\d.])')
        if ($m.Success) {
            $rev = 0
            if ($m.Groups[4].Success) { $rev = [int]$m.Groups[4].Value }
            return New-Object System.Version([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value, $rev)
        }
    }
    return $null
}

function Test-VersionAtLeast {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][version]$Version, [Parameter(Mandatory = $true)][version]$Minimum)
    $norm = { param($v) New-Object System.Version($v.Major, [Math]::Max($v.Minor, 0), [Math]::Max($v.Build, 0), [Math]::Max($v.Revision, 0)) }
    return ((& $norm $Version) -ge (& $norm $Minimum))
}

function ConvertFrom-WslListOutput {
    <#
    .SYNOPSIS
        Parses `wsl --list --quiet` (names only) or `wsl --list --verbose` output.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Text,
        [switch]$Detailed
    )
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($raw in $Text) {
        $line = $raw.Replace([string][char]0, '').Replace([string][char]0xFEFF, '').Trim()
        if (-not $line) { continue }
        if ($Detailed) {
            $m = [regex]::Match($line, '^(?<def>\*)?\s*(?<name>\S+)\s+(?<state>\S.*?)\s+(?<ver>[12])$')
            if ($m.Success) {
                $items.Add([pscustomobject]@{
                        Name = $m.Groups['name'].Value
                        State = $m.Groups['state'].Value
                        Version = [int]$m.Groups['ver'].Value
                        IsDefault = $m.Groups['def'].Success
                    })
            }
        }
        else {
            if ($line -match $script:DistroNamePattern) { $items.Add($line) }
        }
    }
    return $items.ToArray()
}

function Get-WslDistribution {
    <#
    .SYNOPSIS
        Returns the registered distribution names (empty when none or on error).
    #>
    [CmdletBinding()]
    param()
    $r = Invoke-WslExe -ArgumentList @('--list', '--quiet')
    if ($r.ExitCode -ne 0) { return }
    return (ConvertFrom-WslListOutput -Text $r.Output)
}

function ConvertFrom-DevBoxRelease {
    <#
    .SYNOPSIS
        Parses /etc/devbox-release (KEY=value lines) into a hashtable.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Text)
    $h = @{}
    foreach ($line in @($Text)) {
        $m = [regex]::Match([string]$line, '^\s*([A-Z_][A-Z0-9_]*)=(.*)$')
        if ($m.Success) { $h[$m.Groups[1].Value] = $m.Groups[2].Value.Trim().Trim('"') }
    }
    return $h
}

function Get-DevBoxDistroVersion {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Name)
    $r = Invoke-WslExe -ArgumentList @('-d', $Name, '-u', 'root', '--', 'devbox', 'version')
    if ($r.ExitCode -ne 0) { return $null }
    $h = ConvertFrom-DevBoxRelease -Text $r.Output
    if ($h.ContainsKey('DEVBOX_VERSION')) { return $h['DEVBOX_VERSION'] }
    return $null
}

function Get-BundleVersionFromFileName {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$FileName)
    $leaf = @($FileName -split '[\\/]')[-1]
    $m = [regex]::Match($leaf, '^toolbox-wsl-(?<v>\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]+)?)\.wsl$')
    if ($m.Success) { return $m.Groups['v'].Value }
    return $null
}

function Test-DevBoxDistroName {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Name)
    return ($Name -match $script:DistroNamePattern)
}

function Get-VersionedDistroName {
    <#
    .SYNOPSIS
        Builds "<base>-<version>" with only characters valid in a WSL distribution name.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$BaseName,
        [Parameter(Mandatory = $true)][string]$Version
    )
    $v = ($Version -replace '[^A-Za-z0-9._-]', '-')
    $name = $BaseName + '-' + $v
    if ($name.Length -gt 64) { $name = $name.Substring(0, 64) }
    return $name
}

function ConvertTo-DevBoxUserName {
    <#
    .SYNOPSIS
        Turns a Windows user name into a valid Linux user name (lowercase, [a-z0-9_-], max 32).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Name)
    $n = $Name
    if ($n -match '\\') { $n = $n.Split('\')[-1] }
    if ($n -match '@') { $n = $n.Split('@')[0] }
    $n = $n.ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD)
    $n = [regex]::Replace($n, '\p{Mn}', '')
    $n = [regex]::Replace($n, '[^a-z0-9_-]', '-')
    $n = $n.Trim('-')
    if (-not $n) { $n = 'dev' }
    if ($n -notmatch '^[a-z_]') { $n = 'u' + $n }
    if ($n.Length -gt 32) { $n = $n.Substring(0, 32).TrimEnd('-') }
    if (@('root', 'daemon', 'bin', 'sys', 'nobody', 'admin', 'ubuntu') -contains $n) { $n = $n + '-dev' }
    return $n
}

# ---------------------------------------------------------------------------------------------
# JSON / JSONC / schema
# ---------------------------------------------------------------------------------------------
function ConvertTo-PlainJson {
    <#
    .SYNOPSIS
        Removes // and /* */ comments and trailing commas outside strings (JSONC to JSON).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $sb = New-Object System.Text.StringBuilder($Text.Length)
    $i = 0
    $n = $Text.Length
    $inString = $false
    while ($i -lt $n) {
        $c = $Text[$i]
        if ($inString) {
            [void]$sb.Append($c)
            if ($c -eq '\' -and ($i + 1) -lt $n) { [void]$sb.Append($Text[$i + 1]); $i += 2; continue }
            if ($c -eq '"') { $inString = $false }
            $i++
            continue
        }
        if ($c -eq '"') { $inString = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq '/' -and ($i + 1) -lt $n -and $Text[$i + 1] -eq '/') {
            while ($i -lt $n -and $Text[$i] -ne "`n") { $i++ }
            continue
        }
        if ($c -eq '/' -and ($i + 1) -lt $n -and $Text[$i + 1] -eq '*') {
            $end = $Text.IndexOf('*/', $i + 2)
            if ($end -lt 0) { throw 'Unterminated /* comment' }
            # keep line count for error messages
            $chunk = $Text.Substring($i, $end + 2 - $i)
            foreach ($ch in $chunk.ToCharArray()) { if ($ch -eq "`n") { [void]$sb.Append("`n") } }
            $i = $end + 2
            continue
        }
        [void]$sb.Append($c)
        $i++
    }
    # Trailing commas: a comma followed only by whitespace and then } or ], outside strings.
    $s = $sb.ToString()
    $out = New-Object System.Text.StringBuilder($s.Length)
    $inString = $false
    for ($j = 0; $j -lt $s.Length; $j++) {
        $c = $s[$j]
        if ($inString) {
            [void]$out.Append($c)
            if ($c -eq '\' -and ($j + 1) -lt $s.Length) { [void]$out.Append($s[$j + 1]); $j++; continue }
            if ($c -eq '"') { $inString = $false }
            continue
        }
        if ($c -eq '"') { $inString = $true; [void]$out.Append($c); continue }
        if ($c -eq ',') {
            $k = $j + 1
            while ($k -lt $s.Length -and [char]::IsWhiteSpace($s[$k])) { $k++ }
            if ($k -lt $s.Length -and ($s[$k] -eq '}' -or $s[$k] -eq ']')) { continue }
        }
        [void]$out.Append($c)
    }
    return $out.ToString()
}

function ConvertFrom-DevBoxJson {
    <#
    .SYNOPSIS
        Parses JSON or JSONC text into PSCustomObjects (dates stay strings on PowerShell 7.5+).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $clean = ConvertTo-PlainJson -Text $Text
    if (-not $clean.Trim()) { throw 'Empty JSON document' }
    $cmd = Get-Command ConvertFrom-Json
    if ($cmd.Parameters.ContainsKey('DateKind')) {
        return (ConvertFrom-Json -InputObject $clean -DateKind String)
    }
    return (ConvertFrom-Json -InputObject $clean)
}

function Read-DevBoxJsonFile {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $text = [System.IO.File]::ReadAllText($Path)
    return (ConvertFrom-DevBoxJson -Text $text)
}

function Test-JsonObject {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $false }
    return (($Value -is [System.Management.Automation.PSCustomObject]) -or ($Value -is [System.Collections.IDictionary]))
}

function Get-JsonPropertyName {
    [CmdletBinding()]
    [OutputType([string[]], [object[]])]
    param([AllowNull()]$Object)
    if ($null -eq $Object) { return }
    if ($Object -is [System.Collections.IDictionary]) { return @($Object.Keys | ForEach-Object { [string]$_ }) }
    return @($Object.PSObject.Properties | ForEach-Object { $_.Name })
}

function Get-JsonProperty {
    <#
    .SYNOPSIS
        Returns a property value, or $Default when the object or the property does not exist.
    #>
    [CmdletBinding()]
    [OutputType([object], [object[]])]
    param([AllowNull()]$Object, [Parameter(Mandatory = $true)][string]$Name, [AllowNull()]$Default = $null)
    if ($null -eq $Object) { return , $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return , $Object[$Name] }
        return , $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return , $Default }
    return , $p.Value
}

function Get-JsonTypeName {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { return 'boolean' }
    if ($Value -is [string] -or $Value -is [datetime] -or $Value -is [char]) { return 'string' }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [uint32] -or $Value -is [uint64] -or $Value -is [System.Numerics.BigInteger]) { return 'integer' }
    if ($Value -is [double] -or $Value -is [decimal] -or $Value -is [single]) {
        if ([Math]::Floor([double]$Value) -eq [double]$Value) { return 'integer' }
        return 'number'
    }
    if ($Value -is [System.Array] -or $Value -is [System.Collections.IList]) { return 'array' }
    if (Test-JsonObject -Value $Value) { return 'object' }
    return 'unknown'
}

function Test-JsonType {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()]$Value, [Parameter(Mandatory = $true)][string]$Type)
    $actual = Get-JsonTypeName -Value $Value
    if ($Type -eq $actual) { return $true }
    if ($Type -eq 'number' -and $actual -eq 'integer') { return $true }
    return $false
}

function Test-JsonValueEqual {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()]$A, [AllowNull()]$B)
    $ta = Get-JsonTypeName -Value $A
    $tb = Get-JsonTypeName -Value $B
    if ($ta -eq 'null' -or $tb -eq 'null') { return ($ta -eq $tb) }
    $num = @('integer', 'number')
    if (($num -contains $ta) -and ($num -contains $tb)) { return ([double]$A -eq [double]$B) }
    if ($ta -ne $tb) { return $false }
    if ($ta -eq 'string') { return ([string]$A -ceq [string]$B) }
    if ($ta -eq 'boolean') { return ([bool]$A -eq [bool]$B) }
    return ((ConvertTo-Json -InputObject $A -Compress -Depth 20) -ceq (ConvertTo-Json -InputObject $B -Compress -Depth 20))
}

function Test-JsonSchema {
    <#
    .SYNOPSIS
        Validates a parsed JSON value against a JSON Schema subset and returns the list of errors.
    .DESCRIPTION
        Supported keywords: type (string or array), enum, const, required, properties,
        additionalProperties (boolean or schema), items (schema), pattern, minLength, maxLength,
        minimum, maximum, minItems, maxItems. Other keywords are ignored (reported with -Verbose).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()]$Instance,
        [AllowNull()]$Schema,
        [string]$Path = '$'
    )
    $errors = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Schema -or $Schema -is [bool]) {
        if ($Schema -is [bool] -and -not $Schema) { $errors.Add($Path + ': no value allowed here') }
        return $errors.ToArray()
    }
    $keys = @(Get-JsonPropertyName -Object $Schema)
    $known = @('$schema', '$id', 'title', 'description', 'default', 'examples', '$comment', 'type', 'enum', 'const', 'required', 'properties', 'additionalProperties', 'items', 'pattern', 'minLength', 'maxLength', 'minimum', 'maximum', 'minItems', 'maxItems', 'format')
    foreach ($k in $keys) { if ($known -notcontains $k) { Write-Verbose ('Schema keyword not supported, ignored: ' + $k + ' at ' + $Path) } }

    $type = Get-JsonProperty -Object $Schema -Name 'type'
    if ($null -ne $type) {
        $types = @($type)
        $match = $false
        foreach ($t in $types) { if (Test-JsonType -Value $Instance -Type ([string]$t)) { $match = $true; break } }
        if (-not $match) {
            $errors.Add(('{0}: expected {1}, found {2}' -f $Path, ($types -join ' or '), (Get-JsonTypeName -Value $Instance)))
            return $errors.ToArray()
        }
    }
    $enum = Get-JsonProperty -Object $Schema -Name 'enum'
    if ($null -ne $enum) {
        $found = $false
        foreach ($e in @($enum)) { if (Test-JsonValueEqual -A $Instance -B $e) { $found = $true; break } }
        if (-not $found) {
            $shown = @(foreach ($e in @($enum)) { ConvertTo-Json -InputObject $e -Compress }) -join ', '
            $errors.Add(('{0}: value {1} is not one of [{2}]' -f $Path, (ConvertTo-Json -InputObject $Instance -Compress -Depth 5), $shown))
        }
    }
    if (@($keys) -contains 'const') {
        $c = Get-JsonProperty -Object $Schema -Name 'const'
        if (-not (Test-JsonValueEqual -A $Instance -B $c)) {
            $errors.Add(('{0}: value must be {1}' -f $Path, (ConvertTo-Json -InputObject $c -Compress)))
        }
    }
    $kind = Get-JsonTypeName -Value $Instance
    if ($kind -eq 'string') {
        $s = [string]$Instance
        $pattern = Get-JsonProperty -Object $Schema -Name 'pattern'
        if ($null -ne $pattern -and -not [regex]::IsMatch($s, [string]$pattern)) {
            $errors.Add(('{0}: "{1}" does not match pattern {2}' -f $Path, $s, $pattern))
        }
        $minL = Get-JsonProperty -Object $Schema -Name 'minLength'
        if ($null -ne $minL -and $s.Length -lt [int]$minL) { $errors.Add(('{0}: shorter than {1} characters' -f $Path, $minL)) }
        $maxL = Get-JsonProperty -Object $Schema -Name 'maxLength'
        if ($null -ne $maxL -and $s.Length -gt [int]$maxL) { $errors.Add(('{0}: longer than {1} characters' -f $Path, $maxL)) }
    }
    if ($kind -eq 'integer' -or $kind -eq 'number') {
        $min = Get-JsonProperty -Object $Schema -Name 'minimum'
        if ($null -ne $min -and [double]$Instance -lt [double]$min) { $errors.Add(('{0}: {1} is below minimum {2}' -f $Path, $Instance, $min)) }
        $max = Get-JsonProperty -Object $Schema -Name 'maximum'
        if ($null -ne $max -and [double]$Instance -gt [double]$max) { $errors.Add(('{0}: {1} is above maximum {2}' -f $Path, $Instance, $max)) }
    }
    if ($kind -eq 'object') {
        $present = @(Get-JsonPropertyName -Object $Instance)
        $required = Get-JsonProperty -Object $Schema -Name 'required' -Default @()
        foreach ($r in @($required)) {
            if ($present -notcontains [string]$r) { $errors.Add(('{0}: missing required property "{1}"' -f $Path, $r)) }
        }
        $props = Get-JsonProperty -Object $Schema -Name 'properties'
        $declared = @(Get-JsonPropertyName -Object $props)
        foreach ($name in $present) {
            $value = Get-JsonProperty -Object $Instance -Name $name
            $childPath = $Path + '.' + $name
            if ($declared -contains $name) {
                foreach ($e in (Test-JsonSchema -Instance $value -Schema (Get-JsonProperty -Object $props -Name $name) -Path $childPath)) { $errors.Add($e) }
            }
            else {
                $ap = Get-JsonProperty -Object $Schema -Name 'additionalProperties'
                if ($ap -is [bool]) {
                    if (-not $ap) { $errors.Add(('{0}: unknown property "{1}"' -f $Path, $name)) }
                }
                elseif ($null -ne $ap) {
                    foreach ($e in (Test-JsonSchema -Instance $value -Schema $ap -Path $childPath)) { $errors.Add($e) }
                }
            }
        }
    }
    if ($kind -eq 'array') {
        $arr = @($Instance)
        $minI = Get-JsonProperty -Object $Schema -Name 'minItems'
        if ($null -ne $minI -and $arr.Count -lt [int]$minI) { $errors.Add(('{0}: fewer than {1} items' -f $Path, $minI)) }
        $maxI = Get-JsonProperty -Object $Schema -Name 'maxItems'
        if ($null -ne $maxI -and $arr.Count -gt [int]$maxI) { $errors.Add(('{0}: more than {1} items' -f $Path, $maxI)) }
        $items = Get-JsonProperty -Object $Schema -Name 'items'
        if (Test-JsonObject -Value $items) {
            for ($i = 0; $i -lt $arr.Count; $i++) {
                foreach ($e in (Test-JsonSchema -Instance $arr[$i] -Schema $items -Path ($Path + '[' + $i + ']'))) { $errors.Add($e) }
            }
        }
    }
    return $errors.ToArray()
}

function Test-XmlWellFormed {
    <#
    .SYNOPSIS
        Returns $null when the XML file is well-formed, else the error message. DTDs are refused.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Path, [string]$ExpectedRoot)
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = $null
    try {
        $reader = [System.Xml.XmlReader]::Create($Path, $settings)
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.Load($reader)
        if ($ExpectedRoot -and $doc.DocumentElement.LocalName -ne $ExpectedRoot) {
            return ('root element is <' + $doc.DocumentElement.LocalName + '>, expected <' + $ExpectedRoot + '>')
        }
        return $null
    }
    catch {
        return $_.Exception.Message
    }
    finally {
        if ($reader) { $reader.Dispose() }
    }
}

function Test-DevBoxConfigFolder {
    <#
    .SYNOPSIS
        Validates the config folder: JSON/JSONC files against schemas, XML well-formedness, PEM certs.
    .OUTPUTS
        Objects @{ File; Status (Ok|Warn|Error); Detail }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ConfigDir,
        [Parameter(Mandatory = $true)][string]$SchemaDir
    )
    $results = New-Object System.Collections.Generic.List[object]
    $ConfigDir = (Resolve-Path -LiteralPath $ConfigDir).ProviderPath.TrimEnd('\', '/')
    $map = [ordered]@{
        'devbox.json'    = 'devbox.schema.json'
        'kilo/kilo.jsonc' = 'kilo.schema.json'
    }
    $required = @('devbox.json')
    foreach ($rel in $map.Keys) {
        $file = Join-Path $ConfigDir $rel
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            if ($required -contains $rel) { $results.Add([pscustomobject]@{ File = $rel; Status = 'Error'; Detail = 'file is missing' }) }
            else { $results.Add([pscustomobject]@{ File = $rel; Status = 'Warn'; Detail = 'file not present, skipped' }) }
            continue
        }
        try { $doc = Read-DevBoxJsonFile -Path $file }
        catch {
            $results.Add([pscustomobject]@{ File = $rel; Status = 'Error'; Detail = ('invalid JSON: ' + $_.Exception.Message) })
            continue
        }
        $schemaPath = Join-Path $SchemaDir $map[$rel]
        if (-not (Test-Path -LiteralPath $schemaPath -PathType Leaf)) {
            $results.Add([pscustomobject]@{ File = $rel; Status = 'Warn'; Detail = ('schema ' + $map[$rel] + ' not found, only the syntax was checked') })
            continue
        }
        try { $schema = Read-DevBoxJsonFile -Path $schemaPath }
        catch {
            $results.Add([pscustomobject]@{ File = $rel; Status = 'Error'; Detail = ('schema ' + $map[$rel] + ' is not valid JSON: ' + $_.Exception.Message) })
            continue
        }
        $errs = @(Test-JsonSchema -Instance $doc -Schema $schema)
        if ($errs.Count -gt 0) {
            $results.Add([pscustomobject]@{ File = $rel; Status = 'Error'; Detail = ($errs -join '; ') })
        }
        else {
            $results.Add([pscustomobject]@{ File = $rel; Status = 'Ok'; Detail = ('valid against ' + $map[$rel]) })
        }
    }
    # Any other JSON/JSONC file: syntax only.
    $mapped = @($map.Keys | ForEach-Object { [System.IO.Path]::GetFullPath((Join-Path $ConfigDir $_)) })
    $others = @(Get-ChildItem -LiteralPath $ConfigDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.json' -or $_.Extension -eq '.jsonc' })
    foreach ($f in $others) {
        if ($mapped -contains [System.IO.Path]::GetFullPath($f.FullName)) { continue }
        $rel = $f.FullName.Substring($ConfigDir.TrimEnd('\', '/').Length + 1)
        try {
            $null = Read-DevBoxJsonFile -Path $f.FullName
            $results.Add([pscustomobject]@{ File = $rel; Status = 'Ok'; Detail = 'JSON syntax valid (no schema)' })
        }
        catch {
            $results.Add([pscustomobject]@{ File = $rel; Status = 'Error'; Detail = ('invalid JSON: ' + $_.Exception.Message) })
        }
    }
    # XML files (Maven settings must have a <settings> root).
    $xmls = @(Get-ChildItem -LiteralPath $ConfigDir -Recurse -File -Filter '*.xml' -ErrorAction SilentlyContinue)
    foreach ($f in $xmls) {
        $rel = $f.FullName.Substring($ConfigDir.TrimEnd('\', '/').Length + 1)
        $root = $null
        if ($f.Name -eq 'settings.xml') { $root = 'settings' }
        if ($f.Name -eq 'toolchains.xml') { $root = 'toolchains' }
        $err = Test-XmlWellFormed -Path $f.FullName -ExpectedRoot $root
        if ($err) { $results.Add([pscustomobject]@{ File = $rel; Status = 'Error'; Detail = ('invalid XML: ' + $err) }) }
        else { $results.Add([pscustomobject]@{ File = $rel; Status = 'Ok'; Detail = 'XML well-formed' }) }
    }
    # Certificates (PEM).
    $certDir = Join-Path $ConfigDir 'certs'
    if (Test-Path -LiteralPath $certDir -PathType Container) {
        foreach ($f in @(Get-ChildItem -LiteralPath $certDir -File -Filter '*.crt' -ErrorAction SilentlyContinue)) {
            $text = [System.IO.File]::ReadAllText($f.FullName)
            if ($text -match '-----BEGIN CERTIFICATE-----' -and $text -match '-----END CERTIFICATE-----') {
                $results.Add([pscustomobject]@{ File = ('certs/' + $f.Name); Status = 'Ok'; Detail = 'PEM certificate' })
            }
            else {
                $results.Add([pscustomobject]@{ File = ('certs/' + $f.Name); Status = 'Error'; Detail = 'not a PEM certificate (export as Base-64 encoded X.509)' })
            }
        }
    }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------
# Bundle verification
# ---------------------------------------------------------------------------------------------
function ConvertFrom-Sha256Sum {
    <#
    .SYNOPSIS
        Parses a SHA256SUMS file ("<hex>  <name>" or "<hex> *<name>") into a hashtable name -> hash.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Text)
    $h = @{}
    foreach ($line in $Text) {
        $m = [regex]::Match($line, '^\s*([0-9A-Fa-f]{64})\s+\*?(.+?)\s*$')
        if (-not $m.Success) { continue }
        $name = $m.Groups[2].Value.Replace('\', '/')
        if ($name.StartsWith('./')) { $name = $name.Substring(2) }
        $h[$name] = $m.Groups[1].Value.ToLowerInvariant()
    }
    return $h
}

function Test-BundleHash {
    <#
    .SYNOPSIS
        Checks files of the bundle against SHA256SUMS (the release checksums).
    .DESCRIPTION
        The .wsl image must be listed and match (fatal). Other listed files are checked too, except
        config/ (filled in by IT, covered by the seal instead). A PowerShell file whose hash differs
        is accepted only when it carries a valid Authenticode signature (IT re-signed it); otherwise
        the mismatch is fatal (#54).
    .OUTPUTS
        Objects @{ File; Status; Detail }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BundleDir,
        [Parameter(Mandatory = $true)][string]$WslFile
    )
    $results = New-Object System.Collections.Generic.List[object]
    $sumsPath = Join-Path $BundleDir 'SHA256SUMS'
    $wslName = [System.IO.Path]::GetFileName($WslFile)
    if (-not (Test-Path -LiteralPath $sumsPath -PathType Leaf)) {
        $results.Add([pscustomobject]@{ File = 'SHA256SUMS'; Status = 'Error'; Detail = 'SHA256SUMS is missing from the bundle' })
        return $results.ToArray()
    }
    $sums = ConvertFrom-Sha256Sum -Text ([System.IO.File]::ReadAllLines($sumsPath))
    if (-not $sums.ContainsKey($wslName)) {
        $results.Add([pscustomobject]@{ File = $wslName; Status = 'Error'; Detail = 'not listed in SHA256SUMS' })
    }
    foreach ($name in @($sums.Keys | Sort-Object)) {
        if ($name -like 'config/*') { continue }
        $path = $WslFile
        if ($name -ne $wslName) { $path = Join-Path $BundleDir $name }
        $isScript = ($name -like '*.ps1' -or $name -like '*.psm1' -or $name -like '*.psd1')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            if ($name -eq $wslName) { $results.Add([pscustomobject]@{ File = $name; Status = 'Error'; Detail = 'file not found' }) }
            else { $results.Add([pscustomobject]@{ File = $name; Status = 'Warn'; Detail = 'listed but not present' }) }
            continue
        }
        $actual = Get-DevBoxFileSha256 -Path $path
        if ($actual -eq $sums[$name]) {
            $results.Add([pscustomobject]@{ File = $name; Status = 'Ok'; Detail = 'SHA-256 matches' })
        }
        elseif ($isScript) {
            $sig = Get-DevBoxAuthenticodeSignature -Path $path
            if ($sig.Status -eq 'Valid') {
                $results.Add([pscustomobject]@{ File = $name; Status = 'Ok'; Detail = ('SHA-256 differs from the release, valid Authenticode signature by ' + $sig.Signer + ' (re-signed by IT)') })
            }
            else {
                $results.Add([pscustomobject]@{ File = $name; Status = 'Error'; Detail = ('SHA-256 mismatch and no valid Authenticode signature (status ' + $sig.Status + '): the script was modified after the release. Get a fresh copy of the bundle, or have IT sign it.') })
            }
        }
        else {
            $results.Add([pscustomobject]@{ File = $name; Status = 'Error'; Detail = ('SHA-256 mismatch: expected ' + $sums[$name] + ', got ' + $actual) })
        }
    }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------
# Bundle seal (#54): a manifest of every file of the bundle, Authenticode-signed by the organisation
# ---------------------------------------------------------------------------------------------
function Test-DevBoxSealExcluded {
    <#
    .SYNOPSIS
        Files never listed in the seal: the seal itself, the installer logs written beside the
        script, and the Explorer metadata files desktop.ini and Thumbs.db.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$RelativePath)
    if ($RelativePath -ieq $script:SealFileName) { return $true }
    if ($RelativePath -notmatch '/' -and $RelativePath -like 'Install-DevBox-*.log') { return $true }
    $leaf = ($RelativePath -split '/')[-1]
    return ($leaf -ieq 'desktop.ini' -or $leaf -ieq 'Thumbs.db')
}

function Get-DevBoxFullPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (Test-Path -LiteralPath $Path) { return (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\', '/') }
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Get-DevBoxBundleFile {
    <#
    .SYNOPSIS
        Every file covered by the seal, as a case-insensitive dictionary
        "relative/path" (forward slashes) -> full path. Hidden files are included.
    .PARAMETER ConfigDir
        Config folder actually used, when it is not <bundle>\config: its files stand for config/.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$BundleDir,
        [string]$ConfigDir
    )
    $root = Get-DevBoxFullPath -Path $BundleDir
    $files = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $override = $null
    if ($ConfigDir) {
        $c = Get-DevBoxFullPath -Path $ConfigDir
        if ($c -ine (Join-Path $root 'config')) { $override = $c }
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($root.Length + 1).Replace('\', '/')
        if ($override -and $rel -like 'config/*') { continue }
        if (Test-DevBoxSealExcluded -RelativePath $rel) { continue }
        $files[$rel] = $f.FullName
    }
    if ($override -and (Test-Path -LiteralPath $override -PathType Container)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $override -Recurse -File -Force -ErrorAction SilentlyContinue)) {
            $rel = 'config/' + $f.FullName.Substring($override.Length + 1).Replace('\', '/')
            if (Test-DevBoxSealExcluded -RelativePath $rel) { continue }
            $files[$rel] = $f.FullName
        }
    }
    return , $files
}

function Get-DevBoxQuoteCharacter {
    # ASCII and typographic single quotes: PowerShell treats all of them as string delimiters.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return ("'" + [char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B)
}

function ConvertTo-DevBoxSealContent {
    <#
    .SYNOPSIS
        Text of devbox-seal.psd1: a PowerShell data file (so that Set-AuthenticodeSignature can sign
        it) listing "<sha256>  <relative path>" for every file of the bundle.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Hashes,
        [Parameter(Mandatory = $true)][string]$Created
    )
    $quotes = Get-DevBoxQuoteCharacter
    [string[]]$names = @($Hashes.Keys | ForEach-Object { [string]$_ })
    [Array]::Sort($names, [System.StringComparer]::Ordinal)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# DevBox bundle seal (docs/signing.md). Written by Seal-DevBoxBundle.ps1, verified by')
    $lines.Add('# Install-DevBox.ps1 before it reads config/. A changed, missing or added file, or any edit')
    $lines.Add('# of this file, makes the installation fail. Sign this file with Authenticode.')
    $lines.Add('@{')
    $lines.Add('    FormatVersion = ' + $script:SealFormatVersion)
    $lines.Add("    Created = '" + $Created.Replace("'", "''") + "'")
    $lines.Add('    Files = @(')
    foreach ($n in $names) {
        $escaped = New-Object System.Text.StringBuilder
        foreach ($ch in $n.ToCharArray()) {
            [void]$escaped.Append($ch)
            if ($quotes.IndexOf($ch) -ge 0) { [void]$escaped.Append($ch) }
        }
        $lines.Add("        '" + ([string]$Hashes[$n]).ToLowerInvariant() + '  ' + $escaped.ToString() + "'")
    }
    $lines.Add('    )')
    $lines.Add('}')
    return (($lines.ToArray() -join "`r`n") + "`r`n")
}

function ConvertFrom-DevBoxSealContent {
    <#
    .SYNOPSIS
        Parses devbox-seal.psd1 without executing it. Returns @{ FormatVersion; Created; Files }
        where Files is a case-insensitive dictionary relative path -> sha256. Throws when invalid.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $body = $Text
    $cut = $body.IndexOf('# SIG # Begin signature block')
    if ($cut -ge 0) { $body = $body.Substring(0, $cut) }
    $quotes = Get-DevBoxQuoteCharacter
    $version = $null
    $created = ''
    $files = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($line in ($body -split "`r?`n")) {
        $m = [regex]::Match($line, '^\s*FormatVersion\s*=\s*(\d+)\s*$')
        if ($m.Success) { $version = [int]$m.Groups[1].Value; continue }
        $m = [regex]::Match($line, "^\s*Created\s*=\s*'(.*)'\s*$")
        if ($m.Success) { $created = $m.Groups[1].Value.Replace("''", "'"); continue }
        $m = [regex]::Match($line, "^\s*'([0-9a-fA-F]{64})  (.+)'\s*,?\s*$")
        if (-not $m.Success) { continue }
        $raw = $m.Groups[2].Value
        $name = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt $raw.Length; $i++) {
            [void]$name.Append($raw[$i])
            if ($quotes.IndexOf($raw[$i]) -ge 0 -and ($i + 1) -lt $raw.Length -and $raw[$i + 1] -eq $raw[$i]) { $i++ }
        }
        $files[$name.ToString()] = $m.Groups[1].Value.ToLowerInvariant()
    }
    if ($version -ne $script:SealFormatVersion) { throw ('unsupported or missing FormatVersion (expected ' + $script:SealFormatVersion + ')') }
    if ($files.Count -eq 0) { throw 'no file listed' }
    return [pscustomobject]@{ FormatVersion = $version; Created = $created; Files = $files }
}

function New-DevBoxSealManifest {
    <#
    .SYNOPSIS
        Writes <bundle>\devbox-seal.psd1 with the SHA-256 of every file of the bundle (image,
        scripts, schemas, SHA256SUMS, signatures, cosign.exe, every file under config/ and ide/).
        Sign it afterwards (Seal-DevBoxBundle.ps1 does both).
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$BundleDir,
        [string]$Created = ((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))
    )
    $root = Get-DevBoxFullPath -Path $BundleDir
    if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $root 'config') 'devbox.json') -PathType Leaf)) {
        throw "config\devbox.json not found in $root : fill in config/ before sealing the bundle."
    }
    $files = Get-DevBoxBundleFile -BundleDir $root
    $hashes = @{}
    foreach ($k in @($files.Keys)) { $hashes[$k] = Get-DevBoxFileSha256 -Path $files[$k] }
    $content = ConvertTo-DevBoxSealContent -Hashes $hashes -Created $Created
    $path = Join-Path $root $script:SealFileName
    if (-not $PSCmdlet.ShouldProcess($path, ('Write the seal manifest (' + $hashes.Count + ' files)'))) { return $null }
    [System.IO.File]::WriteAllText($path, $content, (New-Object System.Text.UTF8Encoding($true)))
    return $path
}

function Test-DevBoxSeal {
    <#
    .SYNOPSIS
        Verifies devbox-seal.psd1 before any configuration is read (#54).
    .DESCRIPTION
        Fails closed: the seal must exist, carry a valid Authenticode signature from a Trusted
        Publisher, and list exactly the files present (same SHA-256, nothing missing, nothing added).
        With -SkipSignatureCheck a missing or unsigned seal is only a warning; files that differ
        from a present seal are still fatal.
    .PARAMETER WslFile
        Image actually installed (-WslFile): it stands for the seal entry with the same file name.
    .PARAMETER AllowMissingImage
        Modes that do not install (-ConfigOnly, -Migrate, -Uninstall) accept a bundle without the
        .wsl image.
    .OUTPUTS
        Objects @{ Name; Status; Detail }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BundleDir,
        [string]$ConfigDir,
        [string]$WslFile,
        [switch]$AllowMissingImage,
        [switch]$SkipSignatureCheck
    )
    $results = New-Object System.Collections.Generic.List[object]
    $root = Get-DevBoxFullPath -Path $BundleDir
    $sealPath = Join-Path $root $script:SealFileName
    if (-not (Test-Path -LiteralPath $sealPath -PathType Leaf)) {
        if ($SkipSignatureCheck) {
            $results.Add([pscustomobject]@{ Name = 'Seal'; Status = 'Warn'; Detail = ($script:SealFileName + ' not found: config/, ide/ and the scripts are NOT verified (-SkipSignatureCheck)') })
        }
        else {
            $results.Add([pscustomobject]@{ Name = 'Seal'; Status = 'Error'; Detail = ($script:SealFileName + ' not found: the bundle was not sealed by IT (Seal-DevBoxBundle.ps1), so config/ and ide/ cannot be trusted') })
        }
        return $results.ToArray()
    }
    $sig = Get-DevBoxAuthenticodeSignature -Path $sealPath
    if ($sig.Status -eq 'Valid' -and $sig.TrustedPublisher) {
        $results.Add([pscustomobject]@{ Name = 'Seal'; Status = 'Ok'; Detail = ('signed by ' + $sig.Signer + ' (' + $sig.Thumbprint + ')') })
    }
    else {
        if ($sig.Status -eq 'Valid') {
            $detail = 'signed by ' + $sig.Signer + ' (' + $sig.Thumbprint + '), but this certificate is not in Trusted Publishers (LocalMachine or CurrentUser)'
        }
        elseif ($sig.Status -eq 'HashMismatch') { $detail = 'the seal was modified after it was signed' }
        elseif ($sig.Status -eq 'NotSigned') { $detail = 'the seal is not signed (Seal-DevBoxBundle.ps1 signs it with the organisation certificate)' }
        else { $detail = 'Authenticode signature status ' + $sig.Status }
        if ($SkipSignatureCheck) { $results.Add([pscustomobject]@{ Name = 'Seal'; Status = 'Warn'; Detail = ($detail + '; ignored (-SkipSignatureCheck)') }) }
        else { $results.Add([pscustomobject]@{ Name = 'Seal'; Status = 'Error'; Detail = $detail }) }
    }
    try { $seal = ConvertFrom-DevBoxSealContent -Text ([System.IO.File]::ReadAllText($sealPath)) }
    catch {
        $results.Add([pscustomobject]@{ Name = 'Seal'; Status = 'Error'; Detail = ($script:SealFileName + ' is not a valid seal: ' + $_.Exception.Message) })
        return $results.ToArray()
    }
    $override = $null
    if ($ConfigDir) {
        $c = Get-DevBoxFullPath -Path $ConfigDir
        if ($c -ine (Join-Path $root 'config')) { $override = $c }
    }
    $wslLeaf = $null
    if ($WslFile) { $wslLeaf = [System.IO.Path]::GetFileName($WslFile) }
    $problems = New-Object System.Collections.Generic.List[string]
    $checked = 0
    foreach ($rel in @($seal.Files.Keys)) {
        if ($rel -match '(^|/)\.\.?(/|$)' -or $rel -match '^/' -or $rel -match '^[A-Za-z]:' -or $rel.Contains('\')) {
            $problems.Add($rel + ': invalid path in the seal')
            continue
        }
        if ($wslLeaf -and $rel -ieq $wslLeaf) { $actual = $WslFile }
        elseif ($override -and $rel -like 'config/*') { $actual = Join-Path $override $rel.Substring(7) }
        else { $actual = Join-Path $root $rel }
        if (-not (Test-Path -LiteralPath $actual -PathType Leaf)) {
            if ($AllowMissingImage -and $rel -like '*.wsl' -and $rel -notmatch '/') { continue }
            $problems.Add($rel + ': listed in the seal but missing')
            continue
        }
        try { $actualHash = Get-DevBoxFileSha256 -Path $actual }
        catch {
            $problems.Add($rel + ': cannot be read (' + $_.Exception.Message + ')')
            continue
        }
        if ($actualHash -ne $seal.Files[$rel]) { $problems.Add($rel + ': modified after sealing (SHA-256 differs)') }
        else { $checked++ }
    }
    $present = Get-DevBoxBundleFile -BundleDir $root -ConfigDir $ConfigDir
    foreach ($rel in @($present.Keys | Sort-Object)) {
        if (-not $seal.Files.ContainsKey($rel)) { $problems.Add($rel + ': not covered by the seal (added after sealing)') }
    }
    if ($problems.Count -eq 0) {
        $results.Add([pscustomobject]@{ Name = 'Seal files'; Status = 'Ok'; Detail = ([string]$checked + ' file(s) match the seal (image, scripts, schemas, config/, ide/)') })
    }
    else {
        $max = 20
        foreach ($p in @($problems | Select-Object -First $max)) { $results.Add([pscustomobject]@{ Name = 'Seal files'; Status = 'Error'; Detail = $p }) }
        if ($problems.Count -gt $max) {
            $results.Add([pscustomobject]@{ Name = 'Seal files'; Status = 'Error'; Detail = ('and ' + ($problems.Count - $max) + ' more difference(s)') })
        }
    }
    return $results.ToArray()
}

function Invoke-DevBoxSeal {
    <#
    .SYNOPSIS
        Body of Seal-DevBoxBundle.ps1: optionally signs the PowerShell files, writes
        devbox-seal.psd1 and signs it. Returns the exit code (0 success, 1 failure).
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][string]$BundleDir,
        [AllowNull()]$Certificate,
        [string]$TimestampServer,
        [switch]$SignScripts,
        [switch]$NoSign
    )
    $script:Summary = New-Object System.Collections.Generic.List[object]
    $root = Get-DevBoxFullPath -Path $BundleDir
    if (-not $NoSign -and $null -eq $Certificate) {
        Add-DevBoxResult -Name 'Seal' -Status Error -Detail 'a code signing certificate is required (-CertificateThumbprint), or -NoSign to sign devbox-seal.psd1 with another tool'
        return 1
    }
    if ($SignScripts) {
        if ($NoSign) {
            Add-DevBoxResult -Name 'Seal' -Status Error -Detail '-SignScripts needs a certificate; it cannot be combined with -NoSign'
            return 1
        }
        $scripts = @(Get-ChildItem -LiteralPath $root -Recurse -File -Force | Where-Object { @('.ps1', '.psm1', '.psd1') -contains $_.Extension.ToLowerInvariant() -and $_.Name -ine $script:SealFileName })
        foreach ($f in $scripts) {
            $status = Set-DevBoxAuthenticodeSignature -Path $f.FullName -Certificate $Certificate -TimestampServer $TimestampServer
            if ($status -ne 'Valid' -and $status -ne 'WhatIf') {
                Add-DevBoxResult -Name ('Sign ' + $f.Name) -Status Error -Detail ('Set-AuthenticodeSignature returned ' + $status)
                return 1
            }
            Add-DevBoxResult -Name ('Sign ' + $f.Name) -Status Ok -Detail $status
        }
    }
    try { $path = New-DevBoxSealManifest -BundleDir $root }
    catch {
        Add-DevBoxResult -Name 'Seal' -Status Error -Detail $_.Exception.Message
        return 1
    }
    if (-not $path) { return 0 }
    $count = (ConvertFrom-DevBoxSealContent -Text ([System.IO.File]::ReadAllText($path))).Files.Count
    Add-DevBoxResult -Name 'Seal' -Status Ok -Detail ('wrote ' + $path + ' (' + $count + ' files)')
    if ($NoSign) {
        Add-DevBoxResult -Name 'Seal signature' -Status Warn -Detail ('not signed: sign ' + $script:SealFileName + ' now (for example signtool sign /fd SHA256 /tr <timestamp-url> /td SHA256 /sha1 <thumbprint> ' + $script:SealFileName + '); the installer refuses an unsigned seal')
        return 0
    }
    $status = Set-DevBoxAuthenticodeSignature -Path $path -Certificate $Certificate -TimestampServer $TimestampServer
    if ($status -ne 'Valid') {
        Add-DevBoxResult -Name 'Seal signature' -Status Error -Detail ('Set-AuthenticodeSignature returned ' + $status)
        return 1
    }
    $sig = Get-DevBoxAuthenticodeSignature -Path $path
    Add-DevBoxResult -Name 'Seal signature' -Status Ok -Detail ('signed by ' + $sig.Signer + ' (' + $sig.Thumbprint + ')')
    if (-not $sig.TrustedPublisher) {
        Add-DevBoxResult -Name 'Trusted Publishers' -Status Warn -Detail 'this certificate is not in Trusted Publishers on this computer; deploy it to Cert:\LocalMachine\TrustedPublisher on every developer computer, or the installer refuses the seal'
    }
    Write-DevBoxLog -Message 'Do not change any file of the bundle after sealing; to change config/, edit it and seal again.' -Level Info
    return 0
}

function Find-SigstoreBundle {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$BundleDir, [Parameter(Mandatory = $true)][string]$WslFile)
    $wslName = [System.IO.Path]::GetFileName($WslFile)
    foreach ($candidate in @(($wslName + '.sigstore.json'), ([System.IO.Path]::GetFileNameWithoutExtension($wslName) + '.sigstore.json'))) {
        $p = Join-Path $BundleDir $candidate
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    return $null
}

function ConvertFrom-CosignVersionOutput {
    <#
    .SYNOPSIS
        Reads the version from "cosign version" (GitVersion: v2.4.1) or its JSON form.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Text)
    $m = [regex]::Match((@($Text) -join "`n"), '(?i)"?gitVersion"?\s*[:=]\s*"?v?([0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.+-]*)')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Test-DevBoxCosignPin {
    <#
    .SYNOPSIS
        Checks cosign against verification.cosignSha256 and verification.cosignVersion (#66).
    .DESCRIPTION
        With a pin, a different SHA-256 or version is an error (the binary is not run when its hash
        does not match). Without a pin, the path, SHA-256 and version found are logged as a warning.
    .OUTPUTS
        @{ Status = Ok|Warn|Error; Detail }
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, [AllowNull()]$Verification)
    $pinHash = ([string](Get-JsonProperty -Object $Verification -Name 'cosignSha256' -Default '')).Trim().ToLowerInvariant()
    $pinVersion = ([string](Get-JsonProperty -Object $Verification -Name 'cosignVersion' -Default '')).Trim()
    if ($pinVersion.StartsWith('v')) { $pinVersion = $pinVersion.Substring(1) }
    try { $hash = Get-DevBoxFileSha256 -Path $Path }
    catch { return [pscustomobject]@{ Status = 'Error'; Detail = ('cannot read ' + $Path + ': ' + $_.Exception.Message) } }
    if ($pinHash -and $hash -ne $pinHash) {
        return [pscustomobject]@{ Status = 'Error'; Detail = ('refusing ' + $Path + ': SHA-256 ' + $hash + ' does not match the pinned verification.cosignSha256 ' + $pinHash) }
    }
    $r = Invoke-CosignExe -Path $Path -ArgumentList @('version')
    $version = ConvertFrom-CosignVersionOutput -Text $r.Output
    $shown = $version
    if (-not $shown) { $shown = 'unknown' }
    if ($pinVersion -and $version -ne $pinVersion) {
        return [pscustomobject]@{ Status = 'Error'; Detail = ('refusing ' + $Path + ': version ' + $shown + ' is not the pinned verification.cosignVersion ' + $pinVersion) }
    }
    $found = $Path + ', version ' + $shown + ', SHA-256 ' + $hash
    if (-not $pinHash) {
        return [pscustomobject]@{ Status = 'Warn'; Detail = ($found + '; not pinned: set verification.cosignSha256 (and cosignVersion) in devbox.json') }
    }
    return [pscustomobject]@{ Status = 'Ok'; Detail = ($found + ' (pinned)') }
}

function Test-BundleSignature {
    <#
    .SYNOPSIS
        Verifies the cosign keyless bundle of the .wsl image. Mandatory (#54): a missing
        .sigstore.json, a missing cosign or a failed verification is an error unless
        -SkipSignatureCheck is given.
    .DESCRIPTION
        The expected signer is verification.certificateIdentityRegexp, else the release workflow of
        this repository on a v* tag (never "any repository").
    .OUTPUTS
        @{ Status = Ok|Warn|Error; Detail }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BundleDir,
        [Parameter(Mandatory = $true)][string]$WslFile,
        [AllowNull()]$Verification,
        [switch]$SkipSignatureCheck
    )
    if ($SkipSignatureCheck) {
        return [pscustomobject]@{ Status = 'Warn'; Detail = 'image signature NOT verified: skipped with -SkipSignatureCheck (SHA-256 only)' }
    }
    $sigBundle = Find-SigstoreBundle -BundleDir $BundleDir -WslFile $WslFile
    if (-not $sigBundle) {
        return [pscustomobject]@{ Status = 'Error'; Detail = 'no .sigstore.json bundle found for the image: signature cannot be verified' }
    }
    $configuredCosign = [string](Get-JsonProperty -Object $Verification -Name 'cosignPath' -Default '')
    $cosign = Find-CosignExe -BundleDir $BundleDir -ConfiguredPath $configuredCosign
    if (-not $cosign) {
        if ($configuredCosign) {
            return [pscustomobject]@{ Status = 'Error'; Detail = ('cosign not found at verification.cosignPath ' + $configuredCosign + ' (no fallback to the bundle folder or PATH): signature cannot be verified') }
        }
        return [pscustomobject]@{ Status = 'Error'; Detail = 'cosign.exe not found in the bundle folder or PATH: signature cannot be verified. Ask IT to ship cosign.exe.' }
    }
    $pin = Test-DevBoxCosignPin -Path $cosign -Verification $Verification
    Add-DevBoxResult -Name 'cosign' -Status $pin.Status -Detail $pin.Detail
    if ($pin.Status -eq 'Error') {
        return [pscustomobject]@{ Status = 'Error'; Detail = 'not verified: cosign does not match its pin (see above)' }
    }
    $identity = [string](Get-JsonProperty -Object $Verification -Name 'certificateIdentityRegexp' -Default '')
    if (-not $identity) { $identity = $script:DefaultCertificateIdentityRegexp }
    $issuer = [string](Get-JsonProperty -Object $Verification -Name 'certificateOidcIssuer' -Default '')
    if (-not $issuer) { $issuer = $script:DefaultCertificateOidcIssuer }
    $cosignArgs = @('verify-blob', '--bundle', $sigBundle, '--certificate-identity-regexp', $identity, '--certificate-oidc-issuer', $issuer)
    $trustedRoot = Get-JsonProperty -Object $Verification -Name 'trustedRoot' -Default ''
    if ($trustedRoot) {
        $tr = $trustedRoot
        if (-not [System.IO.Path]::IsPathRooted($tr)) { $tr = Join-Path $BundleDir $tr }
        $cosignArgs += @('--trusted-root', $tr)
    }
    if ([bool](Get-JsonProperty -Object $Verification -Name 'offline' -Default $false)) { $cosignArgs += '--offline' }
    $cosignArgs += $WslFile
    $r = Invoke-CosignExe -Path $cosign -ArgumentList $cosignArgs
    if ($r.ExitCode -eq 0) {
        return [pscustomobject]@{ Status = 'Ok'; Detail = ('cosign verified ' + [System.IO.Path]::GetFileName($sigBundle) + ' (signer ' + $identity + ')') }
    }
    return [pscustomobject]@{ Status = 'Error'; Detail = ('cosign verification FAILED: ' + (($r.Output | Select-Object -Last 3) -join ' ')) }
}

# ---------------------------------------------------------------------------------------------
# Pre-checks (#21)
# ---------------------------------------------------------------------------------------------
function Test-DevBoxPrerequisite {
    <#
    .SYNOPSIS
        Runs the pre-checks and records results. Returns $true when installation can continue.
    .DESCRIPTION
        Never tries to fix anything that needs administrator rights: every failure ends with a
        message for the IT team.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [string]$ScriptPath,
        [string]$NetworkingMode
    )
    $ok = $true
    $it = 'Ask your IT support to'
    if (-not (Test-DevBoxIsWindows)) {
        Add-DevBoxResult -Name 'Operating system' -Status Error -Detail 'this installer must run on Windows 10/11'
        return $false
    }
    $build = Get-DevBoxWindowsBuild
    if ($build -lt $script:MinWindowsBuild) {
        Add-DevBoxResult -Name 'Windows build' -Status Error -Detail ("build $build is too old; WSL 2.4.4+ needs Windows 10 build $($script:MinWindowsBuild) (21H1, with KB5020030) or Windows 11. $it update Windows.")
        $ok = $false
    }
    else {
        Add-DevBoxResult -Name 'Windows build' -Status Ok -Detail ([string]$build)
        if ($NetworkingMode -eq 'mirrored' -and $build -lt $script:MirroredNetworkingMinBuild) {
            Add-DevBoxResult -Name 'Networking mode' -Status Warn -Detail ("networkingMode=mirrored needs Windows 11 22H2 (build $($script:MirroredNetworkingMinBuild)); WSL will fall back to NAT")
        }
    }
    if (Test-DevBoxIsElevated) {
        Add-DevBoxResult -Name 'Elevation' -Status Warn -Detail 'running as administrator is not needed; WSL distributions are registered per user, run this from a normal PowerShell window'
    }
    $policy = Get-DevBoxWslPolicy
    if ($policy.ContainsKey('AllowWSL') -and [int]$policy['AllowWSL'] -eq 0) {
        Add-DevBoxResult -Name 'WSL policy' -Status Error -Detail "WSL is disabled by group policy (HKLM\SOFTWARE\Policies\WSL AllowWSL=0). $it allow WSL for your account."
        return $false
    }
    if ($policy.ContainsKey('AllowInboxWSL') -and [int]$policy['AllowInboxWSL'] -eq 0) {
        Add-DevBoxResult -Name 'WSL policy' -Status Ok -Detail 'inbox WSL is disabled by policy (recommended); the WSL package (Store or MSI) is required'
    }
    if (-not (Test-DevBoxWslExePresent)) {
        Add-DevBoxResult -Name 'WSL' -Status Error -Detail "wsl.exe not found. $it install WSL $($script:MinWslVersion) or later (Microsoft Store package or the MSI from github.com/microsoft/WSL/releases) and enable the Virtual Machine Platform feature."
        return $false
    }
    $r = Invoke-WslExe -ArgumentList @('--version')
    $ver = $null
    if ($r.ExitCode -eq 0) { $ver = ConvertFrom-WslVersionOutput -Text $r.Output }
    if ($null -eq $ver) {
        Add-DevBoxResult -Name 'WSL version' -Status Error -Detail "only the legacy inbox WSL is present (wsl --version is not supported). $it deploy the WSL package $($script:MinWslVersion) or later."
        return $false
    }
    if (-not (Test-VersionAtLeast -Version $ver -Minimum $script:MinWslVersion)) {
        Add-DevBoxResult -Name 'WSL version' -Status Error -Detail ("WSL $ver is older than $($script:MinWslVersion) (needed for .wsl images and wsl --install --from-file). Run 'wsl --update' if allowed, or $it deploy a newer WSL package.")
        $ok = $false
    }
    else {
        Add-DevBoxResult -Name 'WSL version' -Status Ok -Detail ([string]$ver)
    }
    $default = Get-DevBoxLxssDefaultVersion
    if ($default -ne 2) {
        Add-DevBoxResult -Name 'WSL default version' -Status Error -Detail "the default WSL version is $default. Run 'wsl --set-default-version 2' (no admin needed), then start the installer again."
        $ok = $false
    }
    else {
        Add-DevBoxResult -Name 'WSL default version' -Status Ok -Detail '2'
    }
    $hv = Get-DevBoxHypervisorInfo
    if ($hv.HypervisorPresent -eq $true) {
        Add-DevBoxResult -Name 'Virtualization' -Status Ok -Detail 'hypervisor running'
    }
    elseif ($hv.FirmwareEnabled -eq $false) {
        Add-DevBoxResult -Name 'Virtualization' -Status Error -Detail "hardware virtualization is disabled in the firmware. $it enable Intel VT-x / AMD-V in the BIOS/UEFI settings."
        $ok = $false
    }
    elseif ($hv.FirmwareEnabled -eq $true) {
        Add-DevBoxResult -Name 'Virtualization' -Status Error -Detail "no hypervisor is running. $it enable the Windows optional feature 'Virtual Machine Platform' (VirtualMachinePlatform) and reboot."
        $ok = $false
    }
    else {
        Add-DevBoxResult -Name 'Virtualization' -Status Warn -Detail 'could not be determined (WMI not readable); continuing'
    }
    if ($ScriptPath) {
        $sig = Get-DevBoxScriptSignature -Path $ScriptPath
        $detail = ('signature ' + $sig.Status + ', execution policy ' + $sig.ExecutionPolicy)
        if ($sig.Signer) { $detail += ', signed by ' + $sig.Signer }
        if ($sig.Status -eq 'Valid') {
            Add-DevBoxResult -Name 'Script signature' -Status Ok -Detail $detail
        }
        elseif ($sig.Status -eq 'HashMismatch' -or $sig.Status -eq 'NotTrusted') {
            Add-DevBoxResult -Name 'Script signature' -Status Error -Detail ($detail + '. The script was modified after signing or the signer is not trusted; get a fresh copy of the bundle.')
            $ok = $false
        }
        else {
            Add-DevBoxResult -Name 'Script signature' -Status Warn -Detail ($detail + '. Under an AllSigned policy IT must sign Install-DevBox.ps1 and DevBox.psm1 (see docs/poc/install-without-admin.md).')
        }
    }
    return $ok
}

function Test-DevBoxHostHardening {
    <#
    .SYNOPSIS
        Checks the Windows host controls that restricted environments need (#55): the WSL host
        policy pack (HKLM\Software\Policies\WSL) and a default-deny Hyper-V firewall for WSL.
        Never blocks: missing controls are reported as warnings for the IT team.
    .OUTPUTS
        Number of warnings recorded.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()
    $warnings = 0
    $ref = 'see docs/host-policy.md'
    $policy = Get-DevBoxWslPolicy
    $off = New-Object System.Collections.Generic.List[string]
    foreach ($k in $script:RecommendedWslPolicy.Keys) {
        if (-not $policy.ContainsKey($k)) { $off.Add($k + ' not set') }
        elseif ([string]$policy[$k] -ne [string]$script:RecommendedWslPolicy[$k]) { $off.Add($k + '=' + $policy[$k]) }
    }
    if ($policy.Count -eq 0) {
        Add-DevBoxResult -Name 'Host policy' -Status Warn -Detail ("the WSL host policy pack is not applied (no value under HKLM\Software\Policies\WSL). Restricted environments need it; $ref")
        $warnings++
    }
    elseif ($off.Count -gt 0) {
        Add-DevBoxResult -Name 'Host policy' -Status Warn -Detail ('WSL host policy pack incomplete: ' + ($off -join ', ') + " (recommended: 0); $ref")
        $warnings++
    }
    else {
        Add-DevBoxResult -Name 'Host policy' -Status Ok -Detail 'WSL host policy pack applied'
    }
    $fw = Get-DevBoxHyperVFirewallState
    if (-not $fw.Available) {
        Add-DevBoxResult -Name 'Hyper-V firewall' -Status Warn -Detail ("not available on this Windows version (needs Windows 11 22H2+): network egress of the WSL VM is not filtered by the host; $ref")
        $warnings++
    }
    elseif ($fw.Error) {
        Add-DevBoxResult -Name 'Hyper-V firewall' -Status Warn -Detail ('could not be read (' + $fw.Error + "): default-deny egress for WSL not confirmed; $ref")
        $warnings++
    }
    elseif ($fw.Enabled -eq 'False') {
        Add-DevBoxResult -Name 'Hyper-V firewall' -Status Warn -Detail ("disabled for WSL: network egress of the WSL VM is not filtered; $ref")
        $warnings++
    }
    elseif ($fw.DefaultOutboundAction -ne 'Block') {
        $action = $fw.DefaultOutboundAction
        if (-not $action) { $action = 'not configured' }
        Add-DevBoxResult -Name 'Hyper-V firewall' -Status Warn -Detail ('default outbound action for WSL is ' + $action + ", not Block: egress is not default-deny; $ref")
        $warnings++
    }
    else {
        Add-DevBoxResult -Name 'Hyper-V firewall' -Status Ok -Detail 'default-deny outbound for the WSL VM'
    }
    return $warnings
}

# ---------------------------------------------------------------------------------------------
# .wslconfig merge (#30)
# ---------------------------------------------------------------------------------------------
function ConvertTo-WslConfigValue {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][AllowNull()]$Value)
    if ($Value -is [bool]) {
        if ($Value) { return 'true' }
        return 'false'
    }
    return [string]$Value
}

function Merge-WslConfigContent {
    <#
    .SYNOPSIS
        Merges keys into one section of a .wslconfig text, keeping every other line untouched.
    .OUTPUTS
        @{ Content = <new text>; Changes = @(@{ Key; OldValue; NewValue; Action = Added|Changed|Unchanged }) }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Settings,
        [string]$Section = 'wsl2'
    )
    $nl = "`r`n"
    if ($Content -notmatch "`r`n" -and $Content -match "`n") { $nl = "`n" }
    $lines = New-Object System.Collections.Generic.List[string]
    if ($Content.Length -gt 0) { foreach ($l in ($Content -split "`r?`n")) { $lines.Add($l) } }
    $endsWithNewline = ($Content.Length -gt 0 -and $Content.EndsWith("`n"))
    if ($endsWithNewline) { $lines.RemoveAt($lines.Count - 1) }

    $values = [ordered]@{}
    foreach ($k in $Settings.Keys) { $values[[string]$k] = ConvertTo-WslConfigValue -Value $Settings[$k] }
    $changes = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $current = $null
    $sectionStart = -1
    $sectionLastContent = -1
    $inFirst = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        $sm = [regex]::Match($line, '^\s*\[\s*([^\]]+?)\s*\]')
        if ($sm.Success) {
            $current = $sm.Groups[1].Value
            $inFirst = $false
            if ($current -ieq $Section -and $sectionStart -lt 0) { $sectionStart = $i; $sectionLastContent = $i; $inFirst = $true }
            continue
        }
        if ($null -eq $current -or $current -ine $Section) { continue }
        # Missing keys are inserted after the last non-blank line of the first matching section.
        if ($inFirst -and $line.Trim().Length -gt 0) { $sectionLastContent = $i }
        $km = [regex]::Match($line, '^(?<indent>\s*)(?<key>[A-Za-z0-9_.]+)(?<sep>\s*=\s*)(?<value>.*?)(?<comment>\s+[#;].*)?$')
        if (-not $km.Success) { continue }
        $key = $km.Groups['key'].Value
        $target = $null
        foreach ($k in $values.Keys) { if ($k -ieq $key) { $target = $k; break } }
        if ($null -eq $target) { continue }
        $old = $km.Groups['value'].Value.Trim()
        $new = $values[$target]
        if ($old -ieq $new) {
            if (-not $seen.ContainsKey($target)) { $changes.Add([pscustomobject]@{ Key = $target; OldValue = $old; NewValue = $new; Action = 'Unchanged' }) }
        }
        else {
            $lines[$i] = $km.Groups['indent'].Value + $key + $km.Groups['sep'].Value + $new + $km.Groups['comment'].Value
            $changes.Add([pscustomobject]@{ Key = $target; OldValue = $old; NewValue = $new; Action = 'Changed' })
        }
        $seen[$target] = $true
    }
    $missing = @($values.Keys | Where-Object { -not $seen.ContainsKey($_) })
    if ($missing.Count -gt 0) {
        $newLines = @(foreach ($k in $missing) { $k + '=' + $values[$k] })
        if ($sectionStart -ge 0) {
            $lines.InsertRange($sectionLastContent + 1, [string[]]$newLines)
        }
        else {
            if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim().Length -gt 0) { $lines.Add('') }
            $lines.Add('[' + $Section + ']')
            $lines.AddRange([string[]]$newLines)
            $endsWithNewline = $true
        }
        foreach ($k in $missing) { $changes.Add([pscustomobject]@{ Key = $k; OldValue = $null; NewValue = $values[$k]; Action = 'Added' }) }
    }
    $text = ($lines.ToArray() -join $nl)
    if ($endsWithNewline -or $Content.Length -eq 0) { $text += $nl }
    return [pscustomobject]@{ Content = $text; Changes = $changes.ToArray() }
}

function Get-DevBoxWslConfigSetting {
    <#
    .SYNOPSIS
        Builds the ordered [wsl2] keys to merge from the "wslconfig" object of devbox.json.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([AllowNull()]$WslConfig)
    $s = [ordered]@{}
    $s['networkingMode'] = [string](Get-JsonProperty -Object $WslConfig -Name 'networkingMode' -Default 'mirrored')
    $s['dnsTunneling'] = [bool](Get-JsonProperty -Object $WslConfig -Name 'dnsTunneling' -Default $true)
    $s['autoProxy'] = [bool](Get-JsonProperty -Object $WslConfig -Name 'autoProxy' -Default $true)
    $s['guiApplications'] = [bool](Get-JsonProperty -Object $WslConfig -Name 'guiApplications' -Default $false)
    return $s
}

function Set-WslConfig {
    <#
    .SYNOPSIS
        Merges keys into %UserProfile%\.wslconfig with a timestamped backup and a warning per changed value.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Settings,
        [string]$Timestamp = (Get-Date -Format 'yyyyMMdd-HHmmss')
    )
    $exists = Test-Path -LiteralPath $Path -PathType Leaf
    $content = ''
    if ($exists) { $content = [System.IO.File]::ReadAllText($Path) }
    $merge = Merge-WslConfigContent -Content $content -Settings $Settings
    $todo = @($merge.Changes | Where-Object { $_.Action -ne 'Unchanged' })
    if ($todo.Count -eq 0) {
        Add-DevBoxResult -Name '.wslconfig' -Status Ok -Detail 'already up to date'
        return $false
    }
    foreach ($c in $todo) {
        if ($c.Action -eq 'Changed') {
            Add-DevBoxResult -Name '.wslconfig' -Status Warn -Detail ('[wsl2] ' + $c.Key + ' changed from ' + $c.OldValue + ' to ' + $c.NewValue + ' (applies to all your WSL distributions)')
        }
        else {
            Write-DevBoxLog -Message ('.wslconfig: [wsl2] ' + $c.Key + '=' + $c.NewValue + ' added') -Level Info
        }
    }
    if (-not $PSCmdlet.ShouldProcess($Path, 'Merge [wsl2] keys ' + (($todo | ForEach-Object { $_.Key }) -join ', '))) { return $false }
    if ($exists) {
        $backup = $Path + '.devbox-' + $Timestamp + '.bak'
        Copy-Item -LiteralPath $Path -Destination $backup -Force
        Write-DevBoxLog -Message ('.wslconfig backup: ' + $backup) -Level Info
    }
    [System.IO.File]::WriteAllText($Path, $merge.Content, (New-Object System.Text.UTF8Encoding($false)))
    Add-DevBoxResult -Name '.wslconfig' -Status Ok -Detail ('merged into ' + $Path + '; takes effect after "wsl --shutdown" (stops all distributions)')
    return $true
}

# ---------------------------------------------------------------------------------------------
# Config file (devbox.json) helpers
# ---------------------------------------------------------------------------------------------
function Resolve-DevBoxSetting {
    <#
    .SYNOPSIS
        Combines devbox.json with the command-line overrides into one settings object.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]$Config,
        [string]$DistroName,
        [string]$InstallDir,
        [string]$UserName,
        [string]$BundleVersion
    )
    $distro = Get-JsonProperty -Object $Config -Name 'distro'
    $base = $DistroName
    $versioned = [bool](Get-JsonProperty -Object $distro -Name 'versionedName' -Default $true)
    if (-not $base) { $base = [string](Get-JsonProperty -Object $distro -Name 'name' -Default 'DevBox') }
    else { $versioned = $false }
    $name = $base
    if ($versioned -and $BundleVersion) { $name = Get-VersionedDistroName -BaseName $base -Version $BundleVersion }
    $dir = $InstallDir
    if (-not $dir) { $dir = [string](Get-JsonProperty -Object $distro -Name 'installDir' -Default '%LOCALAPPDATA%\DevBox') }
    $dir = [Environment]::ExpandEnvironmentVariables($dir)
    $user = $UserName
    if (-not $user) { $user = [string](Get-JsonProperty -Object (Get-JsonProperty -Object $Config -Name 'user') -Name 'name' -Default '') }
    $llm = Get-JsonProperty -Object $Config -Name 'llm'
    return [pscustomobject]@{
        BaseName = $base
        Versioned = $versioned
        Name = $name
        InstallRoot = $dir
        Location = (Join-Path $dir $name)
        UserName = $user
        WslConfigManaged = [bool](Get-JsonProperty -Object (Get-JsonProperty -Object $Config -Name 'wslconfig') -Name 'manage' -Default $false)
        WslConfig = (Get-DevBoxWslConfigSetting -WslConfig (Get-JsonProperty -Object $Config -Name 'wslconfig'))
        SecretName = [string](Get-JsonProperty -Object $llm -Name 'apiKeySecretName' -Default 'llm-api-key')
        ApiKeyEnvVar = [string](Get-JsonProperty -Object $llm -Name 'apiKeyEnvVar' -Default 'DEVBOX_LLM_API_KEY')
        PromptForApiKey = [bool](Get-JsonProperty -Object $llm -Name 'promptForApiKey' -Default $true)
        Verification = (Get-JsonProperty -Object $Config -Name 'verification')
        SelfTest = [bool](Get-JsonProperty -Object (Get-JsonProperty -Object $Config -Name 'selftest') -Name 'enabled' -Default $true)
        DriftCheck = (Get-DevBoxDriftCheckSetting -DriftCheck (Get-JsonProperty -Object $Config -Name 'driftCheck'))
    }
}

# ---------------------------------------------------------------------------------------------
# Install / upgrade decision and install (#23, #41)
# ---------------------------------------------------------------------------------------------
function Get-DevBoxInstallPlan {
    <#
    .SYNOPSIS
        Decides between Install, Upgrade and Reconfigure.
    .DESCRIPTION
        - Target name not registered and no other "<base>" or "<base>-<version>" distro: Install.
        - Target name not registered but older "<base>[-x.y.z]" distros exist: Upgrade (side by
          side under the versioned target name, migrate from the newest one).
        - Target name registered with the same image version: Reconfigure (config only).
        - Target name registered with another version (non-versioned naming): Upgrade to
          "<base>-<version>" side by side, migrate from the existing one.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Settings,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$Existing,
        [Parameter(Mandatory = $true)][string]$BundleVersion,
        [scriptblock]$GetVersion = { param($n) Get-DevBoxDistroVersion -Name $n }
    )
    $target = $Settings.Name
    $base = $Settings.BaseName
    $pattern = '^' + [regex]::Escape($base) + '(-\d+\.\d+\.\d+.*)?$'
    if ($Existing -contains $target) {
        $installed = & $GetVersion $target
        if ($installed -eq $BundleVersion -or -not $installed) {
            return [pscustomobject]@{ Mode = 'Reconfigure'; Name = $target; From = $null; InstalledVersion = $installed }
        }
        $newName = Get-VersionedDistroName -BaseName $base -Version $BundleVersion
        if ($Existing -contains $newName) {
            return [pscustomobject]@{ Mode = 'Reconfigure'; Name = $newName; From = $null; InstalledVersion = $BundleVersion }
        }
        return [pscustomobject]@{ Mode = 'Upgrade'; Name = $newName; From = $target; InstalledVersion = $installed }
    }
    $older = @($Existing | Where-Object { $_ -match $pattern -and $_ -ne $target })
    if ($older.Count -gt 0) {
        $sorted = @($older | Sort-Object -Property @{ Expression = {
                    $m = [regex]::Match($_, '-(\d+)\.(\d+)\.(\d+)')
                    if ($m.Success) { New-Object System.Version([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value) }
                    else { New-Object System.Version(0, 0, 0) }
                }
            })
        $from = $sorted[$sorted.Count - 1]
        return [pscustomobject]@{ Mode = 'Upgrade'; Name = $target; From = $from; InstalledVersion = $null }
    }
    return [pscustomobject]@{ Mode = 'Install'; Name = $target; From = $null; InstalledVersion = $null }
}

function Install-DevBoxDistro {
    <#
    .SYNOPSIS
        Registers the distro with wsl --install --from-file, falling back to wsl --import.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Location,
        [Parameter(Mandatory = $true)][string]$WslFile
    )
    if (-not (Test-DevBoxDistroName -Name $Name)) { throw "Invalid distribution name '$Name' (allowed: letters, digits, '.', '_', '-')." }
    if (-not $PSCmdlet.ShouldProcess($Name, "Install WSL distribution from $WslFile into $Location")) { return $false }
    if (Test-Path -LiteralPath $Location) {
        $content = @(Get-ChildItem -LiteralPath $Location -Force -ErrorAction SilentlyContinue)
        if ($content.Count -gt 0) { throw "Install folder $Location is not empty. Choose another installDir or remove the folder." }
    }
    else {
        $null = New-Item -ItemType Directory -Path $Location -Force
    }
    $r = Invoke-WslExe -ArgumentList @('--install', '--from-file', $WslFile, '--name', $Name, '--location', $Location, '--no-launch')
    if ($r.ExitCode -eq 0) {
        Add-DevBoxResult -Name 'Install' -Status Ok -Detail ("wsl --install --from-file registered $Name in $Location")
        return $true
    }
    Write-DevBoxLog -Message ('wsl --install --from-file failed (exit ' + $r.ExitCode + '): ' + (($r.Output | Where-Object { $_ }) -join ' ')) -Level Warn
    Write-DevBoxLog -Message 'Falling back to wsl --import' -Level Info
    $r2 = Invoke-WslExe -ArgumentList @('--import', $Name, $Location, $WslFile, '--version', '2')
    if ($r2.ExitCode -eq 0) {
        Add-DevBoxResult -Name 'Install' -Status Ok -Detail ("wsl --import registered $Name in $Location")
        return $true
    }
    Add-DevBoxResult -Name 'Install' -Status Error -Detail ('wsl --import failed (exit ' + $r2.ExitCode + '): ' + (($r2.Output | Where-Object { $_ }) -join ' '))
    return $false
}

# ---------------------------------------------------------------------------------------------
# Config, secret, user (#24, #25)
# ---------------------------------------------------------------------------------------------
function New-DevBoxConfigArchive {
    <#
    .SYNOPSIS
        Writes a temporary tar with top-level config/ (and ide/ when present) using tar.exe.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$ConfigDir,
        [string]$IdeDir
    )
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('devbox-config-' + [guid]::NewGuid().ToString('N') + '.tar')
    if (-not $PSCmdlet.ShouldProcess($tmp, 'Create config archive')) { return $null }
    $configFull = (Resolve-Path -LiteralPath $ConfigDir).ProviderPath.TrimEnd('\', '/')
    $parent = Split-Path -Parent $configFull
    $leaf = Split-Path -Leaf $configFull
    $tarArgs = @('-c', '-f', $tmp, '--format', 'ustar')
    if ($leaf -ne 'config') { $tarArgs += @('-s', ('#^' + $leaf + '#config#')) }
    $tarArgs += @('-C', $parent, $leaf)
    if ($IdeDir -and (Test-Path -LiteralPath $IdeDir -PathType Container)) {
        $ideFull = (Resolve-Path -LiteralPath $IdeDir).ProviderPath.TrimEnd('\', '/')
        $ideLeaf = Split-Path -Leaf $ideFull
        if ($ideLeaf -ne 'ide') { $tarArgs += @('-s', ('#^' + $ideLeaf + '#ide#')) }
        $tarArgs += @('-C', (Split-Path -Parent $ideFull), $ideLeaf)
    }
    $code = Invoke-TarExe -ArgumentList $tarArgs
    if ($code -ne 0) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw "tar.exe failed with exit code $code while packing $ConfigDir"
    }
    return $tmp
}

function Invoke-DevBoxApplyConfig {
    <#
    .SYNOPSIS
        Streams config/ (and ide/) as a tar to "devbox apply-config" running as root. No mounts.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$ConfigDir,
        [string]$IdeDir
    )
    if (-not $PSCmdlet.ShouldProcess($Name, 'Apply config from ' + $ConfigDir + ' (devbox apply-config)')) { return $false }
    $tar = New-DevBoxConfigArchive -ConfigDir $ConfigDir -IdeDir $IdeDir
    try {
        $code = Invoke-WslWithInput -ArgumentList @('-d', $Name, '-u', 'root', '--', 'devbox', 'apply-config') -InputFile $tar
    }
    finally {
        if ($tar) { Remove-Item -LiteralPath $tar -Force -ErrorAction SilentlyContinue }
    }
    if ($code -eq 0) {
        Add-DevBoxResult -Name 'Apply config' -Status Ok -Detail 'certificates, Maven and Kilo configuration applied'
        return $true
    }
    Add-DevBoxResult -Name 'Apply config' -Status Error -Detail ("devbox apply-config failed with exit code $code")
    return $false
}

function ConvertFrom-DevBoxSecureString {
    <#
    .SYNOPSIS
        Returns the UTF-8 bytes of a SecureString (the caller must clear the array).
    #>
    [CmdletBinding()]
    [OutputType([byte[]], [object[]])]
    param([Parameter(Mandatory = $true)][securestring]$Secure)
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        return , ([System.Text.Encoding]::UTF8.GetBytes($plain))
    }
    finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Set-DevBoxSecret {
    <#
    .SYNOPSIS
        Stores a secret with "devbox set-secret <name>", the value going through stdin only.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$SecretName,
        [Parameter(Mandatory = $true)][securestring]$Value
    )
    if ($SecretName -notmatch '^[A-Za-z0-9._-]+$') { throw "Invalid secret name '$SecretName'." }
    if (-not $PSCmdlet.ShouldProcess($Name, "Store secret '$SecretName' (devbox set-secret)")) { return $false }
    $bytes = ConvertFrom-DevBoxSecureString -Secure $Value
    try {
        $code = Invoke-WslWithInput -ArgumentList @('-d', $Name, '-u', 'root', '--', 'devbox', 'set-secret', $SecretName) -InputBytes $bytes
    }
    finally {
        if ($bytes) { [Array]::Clear($bytes, 0, $bytes.Length) }
    }
    if ($code -eq 0) {
        Add-DevBoxResult -Name 'Secret' -Status Ok -Detail ("'$SecretName' stored for the default user only")
        return $true
    }
    Add-DevBoxResult -Name 'Secret' -Status Error -Detail ("devbox set-secret $SecretName failed with exit code $code")
    return $false
}

function Get-DevBoxApiKey {
    <#
    .SYNOPSIS
        Returns the API key from -ApiKey, the environment variable, or an interactive prompt.
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param(
        [securestring]$ApiKey,
        [string]$EnvVar,
        [bool]$Prompt = $true
    )
    if ($null -ne $ApiKey -and $ApiKey.Length -gt 0) { return $ApiKey }
    if ($EnvVar) {
        $v = [Environment]::GetEnvironmentVariable($EnvVar)
        if ($v) {
            $s = New-Object System.Security.SecureString
            foreach ($ch in $v.ToCharArray()) { $s.AppendChar($ch) }
            $s.MakeReadOnly()
            return $s
        }
    }
    if ($Prompt -and (Test-DevBoxInteractive)) {
        $s = Read-DevBoxSecret -Prompt 'LLM API key (input hidden, leave empty to skip)'
        if ($null -ne $s -and $s.Length -gt 0) { return $s }
    }
    return $null
}

function Invoke-DevBoxCreateUser {
    <#
    .SYNOPSIS
        Creates the default non-root user (devbox create-user) and terminates the distro so wsl.conf applies.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$UserName
    )
    if ($UserName -notmatch $script:LinuxUserPattern) { throw "Invalid Linux user name '$UserName'." }
    if (-not $PSCmdlet.ShouldProcess($Name, "Create default user '$UserName' (devbox create-user)")) { return $false }
    $r = Invoke-WslExe -ArgumentList @('-d', $Name, '-u', 'root', '--', 'devbox', 'create-user', $UserName)
    if ($r.ExitCode -ne 0) {
        Add-DevBoxResult -Name 'Default user' -Status Error -Detail ("devbox create-user $UserName failed (exit $($r.ExitCode)): " + (($r.Output | Select-Object -Last 3) -join ' '))
        return $false
    }
    Add-DevBoxResult -Name 'Default user' -Status Ok -Detail ("$UserName created, root login locked")
    return $true
}

function Stop-DevBoxDistro {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Name)
    if (-not $PSCmdlet.ShouldProcess($Name, 'wsl --terminate')) { return }
    $null = Invoke-WslExe -ArgumentList @('--terminate', $Name)
}

# ---------------------------------------------------------------------------------------------
# Migration (#41)
# ---------------------------------------------------------------------------------------------
function Get-DevBoxDefaultUser {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Name)
    $r = Invoke-WslExe -ArgumentList @('-d', $Name, '--', 'id', '-un')
    if ($r.ExitCode -ne 0) { return $null }
    $u = @($r.Output | Where-Object { $_ -and $_.Trim() }) | Select-Object -Last 1
    if ($u) { return $u.Trim() }
    return $null
}

function Get-DevBoxMigrationCommand {
    <#
    .SYNOPSIS
        Builds the cmd.exe pipeline copying the old home into the new one (byte exact, no mounts).
    .DESCRIPTION
        The home directory holds the Git configuration (~/.gitconfig, ~/.config/git) and the Maven
        cache (~/.m2/repository). ~/.m2/settings.xml is excluded: the new managed one wins.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$From,
        [Parameter(Mandatory = $true)][string]$To,
        [Parameter(Mandatory = $true)][string]$FromUser,
        [Parameter(Mandatory = $true)][string]$ToUser
    )
    foreach ($n in @($From, $To)) { if (-not (Test-DevBoxDistroName -Name $n)) { throw "Invalid distribution name '$n'." } }
    foreach ($u in @($FromUser, $ToUser)) { if ($u -notmatch $script:LinuxUserPattern) { throw "Invalid user name '$u'." } }
    $src = 'wsl.exe -d ' + $From + ' -u root -- tar -C /home/' + $FromUser + ' --anchored --exclude=./.m2/settings.xml --exclude=./.cache --exclude=./.vscode-server/bin --numeric-owner -cpf - .'
    # Extract as the target user, never as root: the archive is user-controlled content (audit M1).
    $dst = 'wsl.exe -d ' + $To + ' -u ' + $ToUser + ' -- tar -C /home/' + $ToUser + ' --no-same-owner -xpf -'
    return ($src + ' | ' + $dst)
}

function Invoke-DevBoxMigration {
    <#
    .SYNOPSIS
        Copies home, Git config and ~/.m2/repository from the old distro to the new one, then offers
        to unregister the old distro after confirmation.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$From,
        [Parameter(Mandatory = $true)][string]$To,
        [switch]$RemoveOld,
        [switch]$Force
    )
    $existing = @(Get-WslDistribution)
    foreach ($n in @($From, $To)) {
        if ($existing -notcontains $n) {
            Add-DevBoxResult -Name 'Migrate' -Status Error -Detail ("distribution '$n' is not registered")
            return $false
        }
    }
    if ($From -eq $To) { throw 'Source and target distributions are the same.' }
    $fromUser = Get-DevBoxDefaultUser -Name $From
    $toUser = Get-DevBoxDefaultUser -Name $To
    if (-not $fromUser -or $fromUser -eq 'root' -or -not $toUser -or $toUser -eq 'root') {
        Add-DevBoxResult -Name 'Migrate' -Status Error -Detail ("cannot find the non-root default users (old: '$fromUser', new: '$toUser')")
        return $false
    }
    $cmd = Get-DevBoxMigrationCommand -From $From -To $To -FromUser $fromUser -ToUser $toUser
    if (-not $PSCmdlet.ShouldProcess($To, "Copy /home/$fromUser of $From into /home/$toUser")) { return $false }
    Write-DevBoxLog -Message ('Copying home from ' + $From + ' to ' + $To + ' (Git config, Maven repository, projects)...') -Level Info
    $code = Invoke-CmdExe -CommandLine $cmd
    if ($code -ne 0) {
        Add-DevBoxResult -Name 'Migrate' -Status Error -Detail ("copy pipeline failed with exit code $code; the old distribution is untouched")
        return $false
    }
    $r = Invoke-WslExe -ArgumentList @('-d', $To, '-u', 'root', '--', 'chown', '-R', '-h', ($toUser + ':'), ('/home/' + $toUser))
    if ($r.ExitCode -ne 0) {
        Add-DevBoxResult -Name 'Migrate' -Status Warn -Detail ("files copied but chown failed (exit $($r.ExitCode))")
    }
    else {
        Add-DevBoxResult -Name 'Migrate' -Status Ok -Detail ("home of $fromUser in $From copied to $toUser in $To")
    }
    if ($RemoveOld) {
        $null = Uninstall-DevBoxDistro -Name $From -Force:$Force
    }
    else {
        Write-DevBoxLog -Message ("The old distribution '$From' was kept. Remove it later with: .\Install-DevBox.ps1 -Uninstall -DistroName $From") -Level Info
    }
    return $true
}

function Uninstall-DevBoxDistro {
    <#
    .SYNOPSIS
        Unregisters a distribution after confirmation (all its data is deleted).
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [switch]$Force
    )
    $existing = @(Get-WslDistribution)
    if ($existing -notcontains $Name) {
        Add-DevBoxResult -Name 'Uninstall' -Status Warn -Detail ("distribution '$Name' is not registered")
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess($Name, 'wsl --unregister (deletes the distribution and ALL its files)')) { return $false }
    if (-not $Force -and -not $PSCmdlet.ShouldContinue("Unregister '$Name'? Every file inside it (home, projects, Maven cache) is deleted permanently.", 'Confirm removal')) {
        Write-DevBoxLog -Message ("Kept '$Name'.") -Level Info
        return $false
    }
    $r = Invoke-WslExe -ArgumentList @('--unregister', $Name)
    if ($r.ExitCode -eq 0) {
        Add-DevBoxResult -Name 'Uninstall' -Status Ok -Detail ("$Name unregistered")
        return $true
    }
    Add-DevBoxResult -Name 'Uninstall' -Status Error -Detail ("wsl --unregister $Name failed (exit $($r.ExitCode))")
    return $false
}

# ---------------------------------------------------------------------------------------------
# Scheduled drift check (#61)
# ---------------------------------------------------------------------------------------------
function Get-DevBoxDriftCheckSetting {
    <#
    .SYNOPSIS
        Reads the "driftCheck" object of devbox.json (opt-in, disabled by default).
    #>
    [CmdletBinding()]
    param([AllowNull()]$DriftCheck)
    $dir = [string](Get-JsonProperty -Object $DriftCheck -Name 'outputDir' -Default '%LOCALAPPDATA%\DevBox\drift')
    return [pscustomobject]@{
        Enabled = [bool](Get-JsonProperty -Object $DriftCheck -Name 'enabled' -Default $false)
        OutputDir = [Environment]::ExpandEnvironmentVariables($dir)
        Schedule = [string](Get-JsonProperty -Object $DriftCheck -Name 'schedule' -Default 'daily')
        Time = [string](Get-JsonProperty -Object $DriftCheck -Name 'time' -Default '10:00')
    }
}

function Get-DevBoxDriftTaskName {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$BaseName)
    return ('DevBox-DriftCheck-' + $BaseName)
}

function Get-DevBoxCurrentUserId {
    <#
    .SYNOPSIS
        DOMAIN\user of the current Windows user (principal of the per-user scheduled task).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    try { return [System.Security.Principal.WindowsIdentity]::GetCurrent().Name }
    catch { return ([Environment]::UserDomainName + '\' + [Environment]::UserName) }
}

function Get-DevBoxDriftTaskCommand {
    <#
    .SYNOPSIS
        Program and arguments of the drift check task: cmd.exe redirects the output of
        "wsl.exe -d <distro> -u <user> -- devbox check --json" byte for byte to the output file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$UserName,
        [Parameter(Mandatory = $true)][string]$OutputFile,
        [Parameter(Mandatory = $true)][string]$ErrorFile
    )
    if (-not (Test-DevBoxDistroName -Name $Name)) { throw "Invalid distribution name '$Name'." }
    if ($UserName -notmatch $script:LinuxUserPattern) { throw "Invalid user name '$UserName'." }
    foreach ($f in @($OutputFile, $ErrorFile)) {
        if ($f -match '["%!^&|<>\r\n]') { throw "The drift check output path '$f' contains a character that cmd.exe would interpret." }
    }
    $line = 'wsl.exe -d ' + $Name + ' -u ' + $UserName + ' -- devbox check --json > "' + $OutputFile + '" 2> "' + $ErrorFile + '"'
    return [pscustomobject]@{ Execute = 'cmd.exe'; Argument = ('/d /s /c "' + $line + '"') }
}

function Register-DevBoxDriftCheckTask {
    <#
    .SYNOPSIS
        Registers (or replaces) the per-user scheduled task that runs "devbox check --json" in the
        distro and writes the result to <outputDir>\devbox-check-<base name>.json, where the
        device management agent collects it. Runs as the logged-on user, no elevation.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCmdlets', '', Justification = 'ScheduledTasks is a Windows module available to Windows PowerShell 5.1 and PowerShell 7 on Windows; the core-6.1.0 compatibility profile does not list it.')]
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$BaseName,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$UserName,
        [Parameter(Mandatory = $true)][string]$OutputDir,
        [ValidateSet('daily', 'logon')][string]$Schedule = 'daily',
        [string]$Time = '10:00'
    )
    $taskName = Get-DevBoxDriftTaskName -BaseName $BaseName
    if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
        Add-DevBoxResult -Name 'Drift check task' -Status Warn -Detail 'the ScheduledTasks module is not available: task not registered'
        return $false
    }
    $outFile = Join-Path $OutputDir ('devbox-check-' + $BaseName + '.json')
    $errFile = Join-Path $OutputDir ('devbox-check-' + $BaseName + '.err')
    try {
        $cmd = Get-DevBoxDriftTaskCommand -Name $Name -UserName $UserName -OutputFile $outFile -ErrorFile $errFile
        $at = [datetime]::ParseExact($Time, 'HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        Add-DevBoxResult -Name 'Drift check task' -Status Warn -Detail ('not registered: ' + $_.Exception.Message)
        return $false
    }
    $when = 'at logon'
    if ($Schedule -eq 'daily') { $when = 'daily at ' + $Time }
    if (-not $PSCmdlet.ShouldProcess($taskName, ('Register the scheduled task running devbox check --json in ' + $Name + ' ' + $when + ', output ' + $outFile))) { return $false }
    try {
        if (-not (Test-Path -LiteralPath $OutputDir -PathType Container)) { $null = New-Item -ItemType Directory -Path $OutputDir -Force }
        $userId = Get-DevBoxCurrentUserId
        $action = New-ScheduledTaskAction -Execute $cmd.Execute -Argument $cmd.Argument
        if ($Schedule -eq 'logon') { $trigger = New-ScheduledTaskTrigger -AtLogOn -User $userId }
        else { $trigger = New-ScheduledTaskTrigger -Daily -At $at }
        $principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
        $taskSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -MultipleInstances IgnoreNew
        $null = Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $action -Trigger $trigger -Principal $principal -Settings $taskSettings -Description ('DevBox isolation drift check (devbox check --json in ' + $Name + '), written to ' + $outFile) -Force -ErrorAction Stop
    }
    catch {
        Add-DevBoxResult -Name 'Drift check task' -Status Warn -Detail ('could not be registered: ' + $_.Exception.Message)
        return $false
    }
    Add-DevBoxResult -Name 'Drift check task' -Status Ok -Detail ($taskName + ': devbox check --json in ' + $Name + ' as ' + $UserName + ', ' + $when + ', output ' + $outFile)
    return $true
}

function Unregister-DevBoxDriftCheckTask {
    <#
    .SYNOPSIS
        Removes the drift check task of a base name. With -Name, only when the task targets that
        distribution (an uninstalled old version does not remove the task of the current one).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCmdlets', '', Justification = 'ScheduledTasks is a Windows module available to Windows PowerShell 5.1 and PowerShell 7 on Windows; the core-6.1.0 compatibility profile does not list it.')]
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$BaseName,
        [string]$Name
    )
    if (-not (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)) { return $false }
    $taskName = Get-DevBoxDriftTaskName -BaseName $BaseName
    $task = @(Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue) | Select-Object -First 1
    if (-not $task) { return $false }
    if ($Name) {
        $arguments = @(foreach ($a in @($task.Actions)) { [string]$a.Arguments }) -join ' '
        if ($arguments -notlike ('* -d ' + $Name + ' *')) { return $false }
    }
    if (-not $PSCmdlet.ShouldProcess($taskName, 'Unregister the drift check scheduled task')) { return $false }
    try { Unregister-ScheduledTask -TaskName $taskName -TaskPath '\' -Confirm:$false -ErrorAction Stop }
    catch {
        Add-DevBoxResult -Name 'Drift check task' -Status Warn -Detail ('could not be removed: ' + $_.Exception.Message)
        return $false
    }
    Add-DevBoxResult -Name 'Drift check task' -Status Ok -Detail ($taskName + ' removed')
    return $true
}

# ---------------------------------------------------------------------------------------------
# Self-test (#26)
# ---------------------------------------------------------------------------------------------
function ConvertFrom-DevBoxSelfTestOutput {
    <#
    .SYNOPSIS
        Parses the JSON printed by "devbox selftest --json" ({"ok": bool, "checks": [...]}).
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Text)
    $joined = (@($Text) -join "`n")
    $start = $joined.IndexOf('{')
    $end = $joined.LastIndexOf('}')
    if ($start -lt 0 -or $end -le $start) { return $null }
    try { return (ConvertFrom-Json -InputObject $joined.Substring($start, $end - $start + 1)) }
    catch { return $null }
}

function Invoke-DevBoxSelfTest {
    <#
    .SYNOPSIS
        Windows-side checks plus "devbox selftest --json" in the distro. Results go to the summary.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$ExpectedVersion,
        [System.Collections.IDictionary]$WslConfigSettings,
        [string]$WslConfigPath
    )
    $ok = $true
    $list = Invoke-WslExe -ArgumentList @('--list', '--verbose')
    $row = @(ConvertFrom-WslListOutput -Text $list.Output -Detailed | Where-Object { $_.Name -eq $Name }) | Select-Object -First 1
    if (-not $row) {
        Add-DevBoxResult -Name 'Self-test: registered' -Status Error -Detail ("$Name not found in wsl --list")
        return $false
    }
    if ($row.Version -ne 2) {
        Add-DevBoxResult -Name 'Self-test: WSL 2' -Status Error -Detail ("$Name runs as WSL $($row.Version)")
        $ok = $false
    }
    else { Add-DevBoxResult -Name 'Self-test: WSL 2' -Status Ok -Detail $Name }
    $idr = Invoke-WslExe -ArgumentList @('-d', $Name, '--', 'id', '-u')
    $uid = (@($idr.Output | Where-Object { $_ -match '^\s*\d+\s*$' }) | Select-Object -First 1)
    if ($idr.ExitCode -ne 0 -or -not $uid -or [int]$uid -eq 0) {
        Add-DevBoxResult -Name 'Self-test: default user' -Status Error -Detail 'default user is root or unknown'
        $ok = $false
    }
    else { Add-DevBoxResult -Name 'Self-test: default user' -Status Ok -Detail ('uid ' + $uid.Trim()) }
    if ($ExpectedVersion) {
        $v = Get-DevBoxDistroVersion -Name $Name
        if ($v -eq $ExpectedVersion) { Add-DevBoxResult -Name 'Self-test: image version' -Status Ok -Detail $v }
        else { Add-DevBoxResult -Name 'Self-test: image version' -Status Warn -Detail ("expected $ExpectedVersion, found '$v'") }
    }
    if ($WslConfigSettings -and $WslConfigPath) {
        $content = ''
        if (Test-Path -LiteralPath $WslConfigPath -PathType Leaf) { $content = [System.IO.File]::ReadAllText($WslConfigPath) }
        $m = Merge-WslConfigContent -Content $content -Settings $WslConfigSettings
        $diff = @($m.Changes | Where-Object { $_.Action -ne 'Unchanged' })
        if ($diff.Count -eq 0) { Add-DevBoxResult -Name 'Self-test: .wslconfig' -Status Ok -Detail 'expected [wsl2] keys present' }
        else { Add-DevBoxResult -Name 'Self-test: .wslconfig' -Status Warn -Detail ('differs for: ' + (($diff | ForEach-Object { $_.Key }) -join ', ')) }
    }
    $st = Invoke-WslExe -ArgumentList @('-d', $Name, '--', 'devbox', 'selftest', '--json')
    $json = ConvertFrom-DevBoxSelfTestOutput -Text $st.Output
    if ($null -eq $json) {
        Add-DevBoxResult -Name 'Self-test: devbox selftest' -Status Error -Detail ("no JSON result (exit $($st.ExitCode))")
        return $false
    }
    $checks = Get-JsonProperty -Object $json -Name 'checks' -Default @()
    foreach ($c in @($checks)) {
        $status = 'Error'
        if ([bool](Get-JsonProperty -Object $c -Name 'ok' -Default $false)) { $status = 'Ok' }
        Add-DevBoxResult -Name ('Self-test: ' + [string](Get-JsonProperty -Object $c -Name 'name' -Default '?')) -Status $status -Detail ([string](Get-JsonProperty -Object $c -Name 'detail' -Default ''))
    }
    if (-not [bool](Get-JsonProperty -Object $json -Name 'ok' -Default $false) -or $st.ExitCode -ne 0) { $ok = $false }
    return $ok
}

# ---------------------------------------------------------------------------------------------
# Orchestration (#27)
# ---------------------------------------------------------------------------------------------
function Find-DevBoxImage {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$BundleDir, [string]$WslFile)
    if ($WslFile) {
        if (-not (Test-Path -LiteralPath $WslFile -PathType Leaf)) { throw "Image file not found: $WslFile" }
        return (Resolve-Path -LiteralPath $WslFile).ProviderPath
    }
    $found = @(Get-ChildItem -LiteralPath $BundleDir -File -Filter 'toolbox-wsl-*.wsl' -ErrorAction SilentlyContinue)
    if ($found.Count -eq 0) { throw "No toolbox-wsl-<version>.wsl image found in $BundleDir." }
    if ($found.Count -gt 1) { throw ("Several images found in " + $BundleDir + ": " + (($found | ForEach-Object { $_.Name }) -join ', ') + '. Use -WslFile.') }
    return $found[0].FullName
}

function Resolve-DevBoxExistingName {
    <#
    .SYNOPSIS
        Finds the registered distro to act on for -ConfigOnly / -Uninstall: the exact name, else the
        newest "<base>-<version>" one.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$BaseName,
        [string]$ExactName,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$Existing
    )
    if ($ExactName) {
        if ($Existing -contains $ExactName) { return $ExactName }
        return $null
    }
    if ($Existing -contains $BaseName) { return $BaseName }
    $plan = Get-DevBoxInstallPlan -Settings ([pscustomobject]@{ Name = ($BaseName + '-0.0.0-none'); BaseName = $BaseName }) -Existing $Existing -BundleVersion '0.0.0' -GetVersion { param($n) $null = $n; $null }
    return $plan.From
}

function Invoke-DevBoxInstaller {
    <#
    .SYNOPSIS
        Entry point used by Install-DevBox.ps1. Returns the process exit code
        (0 success, 1 failure, 2 pre-check or validation failure).
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][string]$BundleDir,
        [string]$ScriptPath,
        [string]$LogDir,
        [string]$WslFile,
        [string]$ConfigDir,
        [string]$DistroName,
        [string]$InstallDir,
        [string]$UserName,
        [securestring]$ApiKey,
        [switch]$RequireSignature,
        [switch]$SkipSignatureCheck,
        [switch]$ConfigOnly,
        [switch]$Uninstall,
        [switch]$Migrate,
        [string]$From,
        [switch]$SkipMigration,
        [switch]$SkipSelfTest,
        [switch]$NoWslConfig,
        [switch]$Force
    )
    if (-not $LogDir) { $LogDir = $BundleDir }
    $null = Initialize-DevBoxLog -Directory $LogDir
    $whatIf = [bool]$WhatIfPreference
    $mode = 'Install'
    if ($Uninstall) { $mode = 'Uninstall' } elseif ($Migrate) { $mode = 'Migrate' } elseif ($ConfigOnly) { $mode = 'ConfigOnly' }
    Write-DevBoxLog -Message ("Install-DevBox: mode $mode, bundle $BundleDir" + $(if ($whatIf) { ' (WhatIf: no change is made)' } else { '' })) -Level Step
    if (-not $ConfigDir) { $ConfigDir = Join-Path $BundleDir 'config' }
    $schemaDir = Join-Path $BundleDir 'schemas'
    $devboxJson = Join-Path $ConfigDir 'devbox.json'

    # Bundle seal (#54) first: nothing under config/ is read before the seal is verified.
    if ($SkipSignatureCheck) {
        if ($RequireSignature) {
            Add-DevBoxResult -Name 'Signature check' -Status Error -Detail '-RequireSignature and -SkipSignatureCheck cannot be used together'
            $null = Write-DevBoxSummary
            return 2
        }
        Add-DevBoxResult -Name 'Signature check' -Status Warn -Detail ('SKIPPED with -SkipSignatureCheck by ' + [Environment]::UserDomainName + '\' + [Environment]::UserName + ': the seal signature and the image signature are not verified')
    }
    Write-DevBoxLog -Message 'Verifying the bundle seal' -Level Step
    $sealWsl = $null
    if ($WslFile -and (Test-Path -LiteralPath $WslFile -PathType Leaf)) { $sealWsl = (Resolve-Path -LiteralPath $WslFile).ProviderPath }
    $sealOk = $true
    foreach ($r in (Test-DevBoxSeal -BundleDir $BundleDir -ConfigDir $ConfigDir -WslFile $sealWsl -AllowMissingImage:($mode -ne 'Install') -SkipSignatureCheck:$SkipSignatureCheck)) {
        Add-DevBoxResult -Name $r.Name -Status $r.Status -Detail $r.Detail
        if ($r.Status -eq 'Error') { $sealOk = $false }
    }
    if (-not $sealOk) {
        $null = Write-DevBoxSummary -Title 'Bundle seal verification failed: config/ was not read, nothing was changed'
        return 2
    }

    $config = $null
    if (Test-Path -LiteralPath $devboxJson -PathType Leaf) {
        try { $config = Read-DevBoxJsonFile -Path $devboxJson }
        catch { Add-DevBoxResult -Name 'devbox.json' -Status Error -Detail $_.Exception.Message }
    }
    $verification = Get-JsonProperty -Object $config -Name 'verification'
    if ($null -ne (Get-JsonProperty -Object $verification -Name 'requireSignature')) {
        Write-DevBoxLog -Message 'devbox.json: verification.requireSignature is deprecated and ignored; signatures are always verified (only -SkipSignatureCheck skips them)' -Level Info
    }

    if ($Uninstall) {
        $settings = Resolve-DevBoxSetting -Config $config
        $existing = @(Get-WslDistribution)
        $name = Resolve-DevBoxExistingName -BaseName $settings.BaseName -ExactName $DistroName -Existing $existing
        if (-not $name) {
            Add-DevBoxResult -Name 'Uninstall' -Status Error -Detail ('no matching distribution found; registered: ' + ($existing -join ', ') + '. Use -DistroName.')
            $null = Write-DevBoxSummary
            return 1
        }
        $done = Uninstall-DevBoxDistro -Name $name -Force:$Force
        if ($done) { $null = Unregister-DevBoxDriftCheckTask -BaseName $settings.BaseName -Name $name }
        $null = Write-DevBoxSummary
        if ($done -or $whatIf) { return 0 }
        return 1
    }

    # Config validation (#22) first: a bad config stops everything before any change.
    Write-DevBoxLog -Message 'Validating the config folder' -Level Step
    if (-not (Test-Path -LiteralPath $ConfigDir -PathType Container)) {
        Add-DevBoxResult -Name 'Config folder' -Status Error -Detail ("not found: $ConfigDir")
        $null = Write-DevBoxSummary
        return 2
    }
    $configOk = $true
    foreach ($r in (Test-DevBoxConfigFolder -ConfigDir $ConfigDir -SchemaDir $schemaDir)) {
        Add-DevBoxResult -Name ('config/' + $r.File) -Status $r.Status -Detail $r.Detail
        if ($r.Status -eq 'Error') { $configOk = $false }
    }
    if (-not $configOk) {
        $null = Write-DevBoxSummary -Title 'Config validation failed: fix the files above, nothing was changed'
        return 2
    }

    $wsl = $null
    $bundleVersion = $null
    if (-not $ConfigOnly -and -not $Migrate) {
        try { $wsl = Find-DevBoxImage -BundleDir $BundleDir -WslFile $WslFile }
        catch {
            Add-DevBoxResult -Name 'Image' -Status Error -Detail $_.Exception.Message
            $null = Write-DevBoxSummary
            return 2
        }
        $bundleVersion = Get-BundleVersionFromFileName -FileName $wsl
        if (-not $bundleVersion) {
            Add-DevBoxResult -Name 'Image' -Status Error -Detail ('cannot read the version from the file name ' + [System.IO.Path]::GetFileName($wsl) + ' (expected toolbox-wsl-<version>.wsl)')
            $null = Write-DevBoxSummary
            return 2
        }
    }
    $settings = Resolve-DevBoxSetting -Config $config -DistroName $DistroName -InstallDir $InstallDir -UserName $UserName -BundleVersion $bundleVersion
    if (-not (Test-DevBoxDistroName -Name $settings.BaseName)) {
        Add-DevBoxResult -Name 'Distro name' -Status Error -Detail ("'" + $settings.BaseName + "' is not a valid distribution name")
        $null = Write-DevBoxSummary
        return 2
    }

    # .wslconfig is shared by every distro of the user: only touched when IT opts in (#55).
    $manageWslConfig = ($settings.WslConfigManaged -and -not $NoWslConfig)

    # Pre-checks (#21).
    Write-DevBoxLog -Message 'Checking this computer' -Level Step
    $networkingMode = ''
    if ($manageWslConfig) { $networkingMode = [string]$settings.WslConfig['networkingMode'] }
    $preOk = Test-DevBoxPrerequisite -ScriptPath $ScriptPath -NetworkingMode $networkingMode
    if (-not $preOk) {
        $null = Write-DevBoxSummary -Title 'Pre-checks failed: nothing was changed'
        return 2
    }
    if (-not $Migrate) {
        # Host controls for restricted environments (#55): warnings only, never blocking.
        $null = Test-DevBoxHostHardening
    }

    $existing = @(Get-WslDistribution)

    if ($Migrate) {
        if (-not $From) { throw '-Migrate needs -From <old distribution name>.' }
        $to = Resolve-DevBoxExistingName -BaseName $settings.BaseName -ExactName $DistroName -Existing @($existing | Where-Object { $_ -ne $From })
        if (-not $to) {
            Add-DevBoxResult -Name 'Migrate' -Status Error -Detail 'target distribution not found; use -DistroName <new name>'
            $null = Write-DevBoxSummary
            return 1
        }
        $migrated = Invoke-DevBoxMigration -From $From -To $to -RemoveOld -Force:$Force
        $null = Write-DevBoxSummary
        if ($migrated -or $whatIf) { return 0 }
        return 1
    }

    $isNew = $false
    $oldUser = $null
    if ($ConfigOnly) {
        $name = Resolve-DevBoxExistingName -BaseName $settings.BaseName -ExactName $DistroName -Existing $existing
        if (-not $name) {
            Add-DevBoxResult -Name 'ConfigOnly' -Status Error -Detail ('no installed distribution found for ' + $settings.BaseName + '; install it first')
            $null = Write-DevBoxSummary
            return 1
        }
        $plan = [pscustomobject]@{ Mode = 'Reconfigure'; Name = $name; From = $null; InstalledVersion = $null }
    }
    else {
        # Bundle verification (#22).
        Write-DevBoxLog -Message 'Verifying the bundle' -Level Step
        $bundleOk = $true
        foreach ($r in (Test-BundleHash -BundleDir $BundleDir -WslFile $wsl)) {
            Add-DevBoxResult -Name ('SHA-256 ' + $r.File) -Status $r.Status -Detail $r.Detail
            if ($r.Status -eq 'Error') { $bundleOk = $false }
        }
        $sig = Test-BundleSignature -BundleDir $BundleDir -WslFile $wsl -Verification $settings.Verification -SkipSignatureCheck:$SkipSignatureCheck
        Add-DevBoxResult -Name 'Signature' -Status $sig.Status -Detail $sig.Detail
        if ($sig.Status -eq 'Error') { $bundleOk = $false }
        if (-not $bundleOk) {
            $null = Write-DevBoxSummary -Title 'Bundle verification failed: nothing was installed'
            return 2
        }

        $plan = Get-DevBoxInstallPlan -Settings $settings -Existing $existing -BundleVersion $bundleVersion
        Write-DevBoxLog -Message ('Plan: ' + $plan.Mode + ' ' + $plan.Name + $(if ($plan.From) { ' (from ' + $plan.From + ')' } else { '' })) -Level Step
        if ($plan.Mode -ne 'Reconfigure') {
            if ($plan.From) { $oldUser = Get-DevBoxDefaultUser -Name $plan.From }
            $location = Join-Path $settings.InstallRoot $plan.Name
            $installed = Install-DevBoxDistro -Name $plan.Name -Location $location -WslFile $wsl
            if (-not $installed -and -not $whatIf) {
                $null = Write-DevBoxSummary -Title 'Installation failed'
                return 1
            }
            $isNew = $true
        }
    }
    $name = $plan.Name

    # .wslconfig (#30).
    $wslConfigPath = Join-Path (Get-DevBoxHomeDirectory) '.wslconfig'
    if ($manageWslConfig) {
        $null = Set-WslConfig -Path $wslConfigPath -Settings $settings.WslConfig
    }
    else {
        Write-DevBoxLog -Message ('.wslconfig left untouched (wslconfig.manage is false or -NoWslConfig): ' + $wslConfigPath) -Level Info
    }

    # Default user (#25) before the config so that ~/.m2 of that user is populated.
    $defaultUser = $null
    if ($isNew) {
        $user = $settings.UserName
        if (-not $user -and $oldUser -and $oldUser -ne 'root') { $user = $oldUser }
        if (-not $user) { $user = ConvertTo-DevBoxUserName -Name ([string]$env:USERNAME) }
        Write-DevBoxLog -Message ('Creating the default user ' + $user) -Level Step
        $created = Invoke-DevBoxCreateUser -Name $name -UserName $user
        $defaultUser = $user
        if (-not $created -and -not $whatIf) {
            $null = Write-DevBoxSummary -Title 'User creation failed'
            return 1
        }
    }

    # Config and secret (#24).
    Write-DevBoxLog -Message 'Applying the configuration (no Windows drive is mounted)' -Level Step
    $ideDir = Join-Path $BundleDir 'ide'
    $applied = Invoke-DevBoxApplyConfig -Name $name -ConfigDir $ConfigDir -IdeDir $ideDir
    if (-not $applied -and -not $whatIf) {
        $null = Write-DevBoxSummary -Title 'Configuration failed'
        return 1
    }
    if (-not $whatIf) {
        $key = Get-DevBoxApiKey -ApiKey $ApiKey -EnvVar $settings.ApiKeyEnvVar -Prompt $settings.PromptForApiKey
        if ($null -ne $key) {
            $null = Set-DevBoxSecret -Name $name -SecretName $settings.SecretName -Value $key
        }
        else {
            Add-DevBoxResult -Name 'Secret' -Status Warn -Detail ('no LLM API key given; Kilo cannot reach the LLM. Set ' + $settings.ApiKeyEnvVar + ' or use -ApiKey, then run with -ConfigOnly')
        }
    }
    else {
        Write-DevBoxLog -Message ('What if: store the LLM API key with devbox set-secret ' + $settings.SecretName + ' (asked interactively if not given)') -Level Info
    }

    # Scheduled drift check (#61): opt-in; turning it off removes the task.
    if ($settings.DriftCheck.Enabled) {
        if (-not $defaultUser) { $defaultUser = Get-DevBoxDefaultUser -Name $name }
        if (-not $defaultUser -or $defaultUser -eq 'root') {
            Add-DevBoxResult -Name 'Drift check task' -Status Warn -Detail ('not registered: the default user of ' + $name + ' is unknown or root')
        }
        else {
            $null = Register-DevBoxDriftCheckTask -BaseName $settings.BaseName -Name $name -UserName $defaultUser -OutputDir $settings.DriftCheck.OutputDir -Schedule $settings.DriftCheck.Schedule -Time $settings.DriftCheck.Time
        }
    }
    else {
        $null = Unregister-DevBoxDriftCheckTask -BaseName $settings.BaseName
    }
    Stop-DevBoxDistro -Name $name

    # Upgrade migration (#41).
    if ($plan.Mode -eq 'Upgrade' -and $plan.From -and -not $SkipMigration) {
        Write-DevBoxLog -Message ('Migrating data from ' + $plan.From) -Level Step
        if ($whatIf) {
            Write-DevBoxLog -Message ('What if: copy the home of ' + $plan.From + ' (Git config, ~/.m2/repository) into ' + $name + ', then offer to unregister ' + $plan.From) -Level Info
        }
        else {
            $null = Invoke-DevBoxMigration -From $plan.From -To $name -RemoveOld -Force:$Force
        }
    }

    # Self-test (#26).
    $testOk = $true
    if (-not $SkipSelfTest -and $settings.SelfTest -and -not $whatIf) {
        Write-DevBoxLog -Message 'Self-test' -Level Step
        $wslSettings = $null
        if ($manageWslConfig) { $wslSettings = $settings.WslConfig }
        $testOk = Invoke-DevBoxSelfTest -Name $name -ExpectedVersion $bundleVersion -WslConfigSettings $wslSettings -WslConfigPath $wslConfigPath
    }
    $allOk = Write-DevBoxSummary
    if ($allOk -and $testOk) {
        Write-DevBoxLog -Message ("Done. Start it with: wsl -d $name") -Level Ok
        return 0
    }
    return 1
}

Export-ModuleMember -Function *-*
