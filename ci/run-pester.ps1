<#
.SYNOPSIS
    Run the installer Pester 5 tests (installer/tests) under the current host,
    Windows PowerShell 5.1 or PowerShell 7. Fails when a test fails.
#>
[CmdletBinding()]
param(
    [string] $Path = 'installer/tests',
    [string] $ResultFile = 'pester-results.xml'
)

$ErrorActionPreference = 'Stop'
Write-Host "PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"

if (-not (Test-Path $Path)) {
    throw "Pester test folder '$Path' not found"
}

$version = & (Join-Path $PSScriptRoot 'Get-ToolVersion.ps1') -Key 'PESTER_VERSION'
if ($PSVersionTable.PSVersion.Major -lt 6) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if (-not (Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue |
              Where-Object { $_.Version -ge [version]'2.8.5.201' })) {
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null
    }
}
if (-not (Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version -eq [version]$version })) {
    # Windows PowerShell ships Pester 3.4 signed by another publisher: -SkipPublisherCheck is required.
    Install-Module -Name Pester -RequiredVersion $version -Repository PSGallery -Scope CurrentUser `
        -Force -SkipPublisherCheck -AllowClobber
}
Import-Module Pester -RequiredVersion $version -Force

$config = New-PesterConfiguration
$config.Run.Path = $Path
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
$config.TestResult.Enabled = $true
$config.TestResult.OutputFormat = 'NUnitXml'
$config.TestResult.OutputPath = $ResultFile
Invoke-Pester -Configuration $config
