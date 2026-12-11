#Requires -Version 5.1
<#
.SYNOPSIS
    Installs, upgrades, reconfigures or removes the DevBox WSL2 developer toolbox. No admin rights needed.

.DESCRIPTION
    Reads the toolbox-wsl-<version>.wsl image, SHA256SUMS, schemas/ and config/ from its own folder
    (the install bundle), then:
      0. verifies the bundle seal (devbox-seal.psd1, Authenticode-signed by IT with
         Seal-DevBoxBundle.ps1) before reading any configuration: every file of the bundle,
         including config/ and ide/, must match it,
      1. validates config/ (JSON/JSONC against schemas/, Maven XML, PEM certificates),
      2. checks the computer (Windows build, WSL >= 2.4.4, WSL 2 default, virtualization, signature),
      3. verifies the image (SHA256SUMS and the mandatory cosign signature),
      4. installs it with "wsl --install --from-file" (fallback "wsl --import"), or upgrades side by
         side under a versioned name and migrates the home directory,
      5. merges the [wsl2] keys into %UserProfile%\.wslconfig (with a backup) only when IT opted in
         (wslconfig.manage: true; default false: .wslconfig is left untouched),
      6. creates the default user, streams config/ into the distro as a tar on stdin (no drive
         mounts), stores the LLM API key, restarts the distro,
      7. registers the per-user drift check scheduled task when driftCheck.enabled is true
         (removes it otherwise),
      8. runs the self-test and writes Install-DevBox-<timestamp>.log beside this script.

    The installer never elevates and never changes Windows features: when something needs an
    administrator it stops with a message for the IT team.

.PARAMETER WslFile
    Image to install. Default: the only toolbox-wsl-*.wsl file in the bundle folder.
.PARAMETER ConfigDir
    Config folder. Default: <bundle>\config.
.PARAMETER BundleDir
    Bundle folder. Default: the folder of this script.
.PARAMETER DistroName
    Overrides distro.name from devbox.json (used as is, without the version suffix).
.PARAMETER InstallDir
    Overrides distro.installDir from devbox.json (the distro goes into <InstallDir>\<name>).
.PARAMETER UserName
    Linux default user. Default: user.name from devbox.json, else the sanitised Windows user name.
.PARAMETER ApiKey
    LLM API key as a SecureString. Default: the environment variable named in devbox.json
    (llm.apiKeyEnvVar, DEVBOX_LLM_API_KEY), else an interactive hidden prompt.
.PARAMETER RequireSignature
    Kept for compatibility: signature verification is always required now.
.PARAMETER SkipSignatureCheck
    Do not fail when the bundle seal is missing or unsigned, or when the cosign signature of the
    image cannot be verified. Logged as a warning. Files that differ from a present seal, and
    SHA256SUMS mismatches, still stop the installation. For tests and break-glass use only.
.PARAMETER ConfigOnly
    Re-apply config/ and the API key to the installed distro; do not install anything.
.PARAMETER Uninstall
    Unregister the distro after confirmation (deletes every file inside it) and remove its drift
    check scheduled task.
.PARAMETER Migrate
    Copy home, Git config and ~/.m2/repository from -From into the current distro, then offer to
    unregister -From.
.PARAMETER From
    Old distribution for -Migrate.
.PARAMETER SkipMigration
    In upgrade mode, install side by side but do not copy data from the old distro.
.PARAMETER SkipSelfTest
    Do not run the self-test.
.PARAMETER NoWslConfig
    Do not touch %UserProfile%\.wslconfig.
.PARAMETER Force
    Do not ask for confirmation (uninstall, removal of the old distro after migration).

.EXAMPLE
    .\Install-DevBox.ps1 -WhatIf
.EXAMPLE
    .\Install-DevBox.ps1
.EXAMPLE
    .\Install-DevBox.ps1 -ConfigOnly
.EXAMPLE
    .\Install-DevBox.ps1 -Migrate -From DevBox-0.1.0
.EXAMPLE
    .\Install-DevBox.ps1 -Uninstall -DistroName DevBox-0.1.0
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium', DefaultParameterSetName = 'Install')]
param(
    [Parameter(ParameterSetName = 'Install')][string]$WslFile,
    [string]$ConfigDir,
    [string]$BundleDir = $PSScriptRoot,
    [string]$DistroName,
    [Parameter(ParameterSetName = 'Install')][string]$InstallDir,
    [Parameter(ParameterSetName = 'Install')][string]$UserName,
    [Parameter(ParameterSetName = 'Install')][Parameter(ParameterSetName = 'ConfigOnly')][securestring]$ApiKey,
    [Parameter(ParameterSetName = 'Install')][switch]$RequireSignature,
    [switch]$SkipSignatureCheck,
    [Parameter(ParameterSetName = 'ConfigOnly', Mandatory = $true)][switch]$ConfigOnly,
    [Parameter(ParameterSetName = 'Uninstall', Mandatory = $true)][switch]$Uninstall,
    [Parameter(ParameterSetName = 'Migrate', Mandatory = $true)][switch]$Migrate,
    [Parameter(ParameterSetName = 'Migrate', Mandatory = $true)][string]$From,
    [Parameter(ParameterSetName = 'Install')][switch]$SkipMigration,
    [Parameter(ParameterSetName = 'Install')][Parameter(ParameterSetName = 'ConfigOnly')][switch]$SkipSelfTest,
    [Parameter(ParameterSetName = 'Install')][Parameter(ParameterSetName = 'ConfigOnly')][switch]$NoWslConfig,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot 'DevBox.psm1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-Error "DevBox.psm1 must be in the same folder as Install-DevBox.ps1 ($PSScriptRoot)."
    exit 1
}
Import-Module $modulePath -Force

$arguments = @{}
foreach ($k in $PSBoundParameters.Keys) { $arguments[$k] = $PSBoundParameters[$k] }
$arguments['BundleDir'] = (Resolve-Path -LiteralPath $BundleDir).ProviderPath
$arguments['ScriptPath'] = $PSCommandPath
$arguments['LogDir'] = $PSScriptRoot

try {
    $code = Invoke-DevBoxInstaller @arguments
}
catch {
    Write-DevBoxLog -Message ('Unexpected error: ' + $_.Exception.Message) -Level Error
    Write-DevBoxLog -Message ('Log: ' + (Get-DevBoxLogPath)) -Level Info
    $code = 1
}
exit $code
