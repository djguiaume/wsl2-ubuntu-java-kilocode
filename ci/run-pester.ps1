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

# Pester pinned by version and .nupkg SHA-256 (ci/tools.env), never the runner's preinstalled copy.
& (Join-Path $PSScriptRoot 'Install-PinnedModule.ps1') -Name Pester -Key PESTER

$config = New-PesterConfiguration
$config.Run.Path = $Path
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
$config.TestResult.Enabled = $true
$config.TestResult.OutputFormat = 'NUnitXml'
$config.TestResult.OutputPath = $ResultFile
Invoke-Pester -Configuration $config
