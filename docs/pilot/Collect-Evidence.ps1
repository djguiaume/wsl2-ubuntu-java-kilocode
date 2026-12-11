#Requires -Version 5.1
<#
.SYNOPSIS
    Collects DevBox pilot evidence into a zip file. Read-only: changes nothing on the machine.

.DESCRIPTION
    Run in the logged-on user's context (not as administrator, not as SYSTEM), because WSL
    distributions are registered per user. Collects:
      - wsl --version and wsl -l -v,
      - for each DevBox distribution: devbox version and devbox check --json
        (this starts the distribution if it is stopped),
      - the installer logs Install-DevBox-*.log from the bundle folder and from %TEMP%,
      - the SHA-256 hash and timestamp of %UserProfile%\.wslconfig (not its content),
      - the WSL host policies (HKLM\Software\Policies\WSL) and the Hyper-V firewall settings
        for the WSL virtual machine, when readable,
      - any file given with -ExtraFile (for example the drift check task output),
    and writes them to DevBox-evidence-<computer>-<timestamp>.zip.

    Review the zip before sharing it: installer logs contain user and distribution names.
    No secret is collected: the API key file and .wslconfig content are not read.

.PARAMETER DistroName
    Distributions to check. Default: every registered distribution whose name starts with DevBox.
.PARAMETER BundleDir
    Folder of the install bundle, searched for installer logs. Default: none (only %TEMP%).
.PARAMETER ExtraFile
    Other files to add to the zip, for example the latest result written by the scheduled drift
    check task. Missing files are reported in the summary.
.PARAMETER OutputDir
    Folder for the zip file. Default: the current folder.

.EXAMPLE
    .\Collect-Evidence.ps1 -BundleDir C:\Users\jdoe\Downloads\devbox-bundle-0.1.0
#>
[CmdletBinding()]
param(
    [string[]]$DistroName,
    [string]$BundleDir,
    [string[]]$ExtraFile,
    [string]$OutputDir = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$name = 'DevBox-evidence-' + $env:COMPUTERNAME + '-' + $stamp
$work = Join-Path ([System.IO.Path]::GetTempPath()) $name
$null = New-Item -ItemType Directory -Path $work -Force
$summary = New-Object System.Collections.Generic.List[string]

function Write-Evidence {
    param([string]$FileName, [string]$Text)
    $path = Join-Path $work $FileName
    [System.IO.File]::WriteAllText($path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-Native {
    # Runs a native command and returns its exit code and combined output as text.
    param([string]$FilePath, [string[]]$ArgumentList)
    $oldEncoding = [Console]::OutputEncoding
    $oldPreference = $ErrorActionPreference
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        $out = & $FilePath @ArgumentList 2>&1 | ForEach-Object { "$_" } | Out-String
        $code = $global:LASTEXITCODE
    }
    catch {
        $out = 'ERROR: ' + $_.Exception.Message
        $code = -1
    }
    finally {
        [Console]::OutputEncoding = $oldEncoding
        $ErrorActionPreference = $oldPreference
    }
    # Remove NUL characters left when a tool writes UTF-16 despite WSL_UTF8.
    $out = $out -replace "`0", ''
    return New-Object psobject -Property @{ ExitCode = $code; Output = $out }
}

if (-not (Get-Command -Name 'wsl.exe' -ErrorAction SilentlyContinue)) {
    throw 'wsl.exe not found: WSL is not installed for this user.'
}
$env:WSL_UTF8 = '1'

# Host information
$os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
$hostInfo = @(
    'Collected: ' + (Get-Date -Format o)
    'Computer: ' + $env:COMPUTERNAME
    'User: ' + $env:USERNAME
    'Windows: ' + $(if ($os) { $os.Caption + ' ' + $os.Version + ' build ' + $os.BuildNumber } else { 'unknown' })
    'PowerShell: ' + $PSVersionTable.PSVersion.ToString()
) -join [Environment]::NewLine
Write-Evidence -FileName 'host.txt' -Text $hostInfo

# WSL version and distributions
$r = Invoke-Native -FilePath 'wsl.exe' -ArgumentList @('--version')
Write-Evidence -FileName 'wsl-version.txt' -Text ('exit code: ' + $r.ExitCode + [Environment]::NewLine + $r.Output)
$summary.Add('wsl --version: exit ' + $r.ExitCode)

$r = Invoke-Native -FilePath 'wsl.exe' -ArgumentList @('-l', '-v')
Write-Evidence -FileName 'wsl-list.txt' -Text ('exit code: ' + $r.ExitCode + [Environment]::NewLine + $r.Output)
$summary.Add('wsl -l -v: exit ' + $r.ExitCode)

if (-not $DistroName) {
    $q = Invoke-Native -FilePath 'wsl.exe' -ArgumentList @('--list', '--quiet')
    $DistroName = @($q.Output -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^DevBox' })
}

# devbox check per distribution
foreach ($d in $DistroName) {
    $safe = $d -replace '[^A-Za-z0-9._-]', '-'
    $v = Invoke-Native -FilePath 'wsl.exe' -ArgumentList @('-d', $d, '--', 'devbox', 'version')
    Write-Evidence -FileName ('devbox-version-' + $safe + '.txt') -Text ('exit code: ' + $v.ExitCode + [Environment]::NewLine + $v.Output)
    $c = Invoke-Native -FilePath 'wsl.exe' -ArgumentList @('-d', $d, '--', 'devbox', 'check', '--json')
    Write-Evidence -FileName ('devbox-check-' + $safe + '.json') -Text $c.Output
    $summary.Add('devbox check --json in ' + $d + ': exit ' + $c.ExitCode + $(if ($c.ExitCode -eq 0) { ' (ok)' } else { ' (FAILED or drift)' }))
}
if (-not $DistroName) { $summary.Add('no DevBox distribution found') }

# Installer logs
$logDir = Join-Path $work 'installer-logs'
$null = New-Item -ItemType Directory -Path $logDir -Force
$searchDirs = @([System.IO.Path]::GetTempPath())
if ($BundleDir) { $searchDirs = @($BundleDir) + $searchDirs }
$logCount = 0
foreach ($dir in $searchDirs) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter 'Install-DevBox-*.log' -File -ErrorAction SilentlyContinue)) {
        Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $logDir $f.Name) -Force
        $logCount++
    }
}
$summary.Add('installer logs collected: ' + $logCount)

# Extra files (for example the drift check task output)
if ($ExtraFile) {
    $extraDir = Join-Path $work 'extra'
    $null = New-Item -ItemType Directory -Path $extraDir -Force
    foreach ($f in $ExtraFile) {
        if (Test-Path -LiteralPath $f -PathType Leaf) {
            Copy-Item -LiteralPath $f -Destination $extraDir -Force
            $summary.Add('extra file collected: ' + $f)
        }
        else { $summary.Add('extra file missing: ' + $f) }
    }
}

# .wslconfig hash (content is not collected)
$wslconfig = Join-Path $env:USERPROFILE '.wslconfig'
if (Test-Path -LiteralPath $wslconfig -PathType Leaf) {
    $h = Get-FileHash -LiteralPath $wslconfig -Algorithm SHA256
    $item = Get-Item -LiteralPath $wslconfig -Force
    $text = 'path: ' + $wslconfig + [Environment]::NewLine +
        'sha256: ' + $h.Hash + [Environment]::NewLine +
        'last write (UTC): ' + $item.LastWriteTimeUtc.ToString('o')
    $backups = @(Get-ChildItem -LiteralPath $env:USERPROFILE -Filter '.wslconfig.devbox-*.bak' -File -Force -ErrorAction SilentlyContinue)
    $text += [Environment]::NewLine + 'DevBox backups: ' + $backups.Count
    $summary.Add('.wslconfig sha256: ' + $h.Hash)
}
else {
    $text = 'path: ' + $wslconfig + [Environment]::NewLine + 'absent'
    $summary.Add('.wslconfig: absent')
}
Write-Evidence -FileName 'wslconfig-hash.txt' -Text $text

# Host policies and Hyper-V firewall (read-only, best effort)
$policyText = 'HKLM\Software\Policies\WSL: '
try {
    $p = Get-ItemProperty -LiteralPath 'HKLM:\Software\Policies\WSL' -ErrorAction Stop
    $policyText += 'present' + [Environment]::NewLine
    $policyText += ($p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } |
        ForEach-Object { $_.Name + ' = ' + $_.Value }) -join [Environment]::NewLine
    $summary.Add('WSL host policies: present')
}
catch {
    $policyText += 'absent or not readable'
    $summary.Add('WSL host policies: absent or not readable')
}
Write-Evidence -FileName 'wsl-host-policies.txt' -Text $policyText

$fwText = ''
if (Get-Command -Name 'Get-NetFirewallHyperVVMSetting' -ErrorAction SilentlyContinue) {
    try {
        $fwText = Get-NetFirewallHyperVVMSetting -Name '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -ErrorAction Stop |
            Format-List * | Out-String
    }
    catch { $fwText = 'not readable: ' + $_.Exception.Message }
}
else { $fwText = 'Get-NetFirewallHyperVVMSetting not available on this Windows version' }
Write-Evidence -FileName 'hyperv-firewall.txt' -Text $fwText

# Summary and zip
Write-Evidence -FileName 'summary.txt' -Text ($summary -join [Environment]::NewLine)
if (-not (Test-Path -LiteralPath $OutputDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $OutputDir -Force
}
$zip = Join-Path (Resolve-Path -LiteralPath $OutputDir).ProviderPath ($name + '.zip')
Compress-Archive -Path (Join-Path $work '*') -DestinationPath $zip -Force
Remove-Item -LiteralPath $work -Recurse -Force

$summary | ForEach-Object { Write-Output $_ }
Write-Output ('Evidence written to ' + $zip + '. Review it before sharing.')
