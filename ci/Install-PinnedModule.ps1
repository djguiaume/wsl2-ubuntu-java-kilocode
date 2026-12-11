<#
.SYNOPSIS
    Install a PowerShell module pinned in ci/tools.env by exact version AND SHA-256 of its
    .nupkg, then import it. Returns nothing; throws on any download or checksum error.

.DESCRIPTION
    Install-Module checks neither a hash nor (for Pester on Windows PowerShell) the publisher,
    so CI downloads the package itself from the PowerShell Gallery
    (https://www.powershellgallery.com/api/v2/package/<Name>/<Version>), compares its SHA-256 with
    <KEY>_SHA256 in ci/tools.env, extracts it into a private module folder under RUNNER_TEMP (or
    the temp folder), puts that folder first in PSModulePath and imports the module from it.
    Modules already installed on the runner image are never used.

    Update a module: change <KEY>_VERSION and <KEY>_SHA256 together. The SHA-256 of the .nupkg can
    be cross-checked with the SHA-512 the Gallery publishes (PackageHash in
    https://www.powershellgallery.com/api/v2/Packages(Id='<Name>',Version='<Version>')).

.EXAMPLE
    & ./ci/Install-PinnedModule.ps1 -Name Pester -Key PESTER
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Name,
    # Prefix of the keys in ci/tools.env: <Key>_VERSION and <Key>_SHA256.
    [Parameter(Mandatory)] [string] $Key
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$getValue = Join-Path $PSScriptRoot 'Get-ToolVersion.ps1'
$version = & $getValue -Key "${Key}_VERSION"
$expected = (& $getValue -Key "${Key}_SHA256").ToLowerInvariant()
if ($expected -notmatch '^[0-9a-f]{64}$') { throw "${Key}_SHA256 in ci/tools.env is not a SHA-256" }

if ($PSVersionTable.PSVersion.Major -lt 6) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}

$base = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
$root = Join-Path $base 'pinned-psmodules'
$target = Join-Path (Join-Path $root $Name) $version
$package = Join-Path $base "$Name.$version.nupkg.zip"   # .zip: Expand-Archive on 5.1 insists on it

if (-not (Test-Path (Join-Path $target "$Name.psd1"))) {
    $url = "https://www.powershellgallery.com/api/v2/package/$Name/$version"
    Write-Host "Downloading $Name $version from $url"
    Invoke-WebRequest -Uri $url -OutFile $package -UseBasicParsing
    $actual = (Get-FileHash -Algorithm SHA256 -Path $package).Hash.ToLowerInvariant()
    if ($actual -ne $expected) {
        Remove-Item -Force $package
        throw "SHA-256 mismatch for $Name $version`: expected $expected, got $actual"
    }
    Write-Host "$Name $version SHA-256 OK ($actual)"
    if (Test-Path $target) { Remove-Item -Recurse -Force $target }
    New-Item -ItemType Directory -Force -Path $target | Out-Null
    Expand-Archive -Path $package -DestinationPath $target -Force
    Remove-Item -Force $package
    # NuGet packaging files are not part of the module.
    foreach ($extra in @('_rels', 'package', '[Content_Types].xml', "$Name.nuspec")) {
        $p = Join-Path $target $extra
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
}

$sep = [IO.Path]::PathSeparator
if (-not (($env:PSModulePath -split [regex]::Escape($sep)) -contains $root)) {
    $env:PSModulePath = $root + $sep + $env:PSModulePath
}
Import-Module (Join-Path $target "$Name.psd1") -Force -Global
$loaded = Get-Module -Name $Name | Where-Object { $_.ModuleBase -eq (Get-Item $target).FullName }
if (-not $loaded -or $loaded.Version -ne [version]$version) {
    throw "$Name $version was not imported from $target"
}
Write-Host "Imported $Name $($loaded.Version) from $($loaded.ModuleBase)"
