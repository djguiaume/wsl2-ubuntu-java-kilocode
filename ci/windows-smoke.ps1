<#
.SYNOPSIS
    Smoke test of a toolbox .wsl file on a GitHub-hosted Windows runner.

.DESCRIPTION
    Hosted Windows runners have no nested virtualization, so WSL2 cannot start.
    The .wsl root filesystem is imported as a WSL1 distribution instead
    (wsl --import ... --version 1) and the toolchain is checked:
    java -version for Temurin 8, 17 and 21, mvn -v and kilo --version.
    Any failure throws, which fails the job. The distribution is unregistered
    at the end. See docs/ci.md for what WSL1 does and does not cover.

.PARAMETER WslFile
    Path to toolbox-wsl-<version>.wsl. Its .sha256 file, if present next to it,
    is checked first.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $WslFile,
    [string] $Name = 'devbox-smoke',
    [string] $InstallDir = (Join-Path $env:RUNNER_TEMP 'devbox-smoke')
)

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'   # wsl.exe prints its own messages in UTF-8 instead of UTF-16

function Invoke-Wsl {
    param([Parameter(Mandatory)] [string[]] $Arguments, [switch] $AllowFailure)
    Write-Host "> wsl.exe $($Arguments -join ' ')"
    & wsl.exe @Arguments
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $AllowFailure) {
        throw "wsl.exe $($Arguments -join ' ') failed with exit code $code"
    }
    return
}

$WslFile = (Resolve-Path $WslFile).Path
$shaFile = "$WslFile.sha256"
if (Test-Path $shaFile) {
    $expected = ((Get-Content $shaFile -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
    $actual = (Get-FileHash -Algorithm SHA256 $WslFile).Hash.ToLowerInvariant()
    if ($expected -ne $actual) { throw "SHA-256 mismatch for $WslFile`: expected $expected, got $actual" }
    Write-Host "SHA-256 OK: $actual"
}

Invoke-Wsl -Arguments @('--version') -AllowFailure
Invoke-Wsl -Arguments @('--status') -AllowFailure

$failures = [System.Collections.Generic.List[string]]::new()
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
try {
    Invoke-Wsl -Arguments @('--import', $Name, $InstallDir, $WslFile, '--version', '1')
    Invoke-Wsl -Arguments @('--list', '--verbose') -AllowFailure

    $checks = [ordered]@{
        'release'  = 'cat /etc/devbox-release'
        'java 8'   = '/usr/lib/jvm/temurin-8/bin/java -version'
        'java 17'  = '/usr/lib/jvm/temurin-17/bin/java -version'
        'java 21'  = '/usr/lib/jvm/temurin-21/bin/java -version'
        'maven'    = 'mvn -v'
        'kilo'     = 'kilo --version'
    }
    foreach ($check in $checks.GetEnumerator()) {
        Write-Host "::group::$($check.Key)"
        # Login shell so /etc/profile.d (PATH for /opt/maven/bin, kilo) applies.
        & wsl.exe -d $Name -u root -- /bin/bash -lc "$($check.Value) 2>&1"
        $code = $LASTEXITCODE
        Write-Host '::endgroup::'
        if ($code -ne 0) {
            Write-Host "::error title=WSL smoke test::$($check.Key) failed (exit code $code): $($check.Value)"
            $failures.Add($check.Key)
        } else {
            Write-Host "OK: $($check.Key)"
        }
    }
} finally {
    Invoke-Wsl -Arguments @('--terminate', $Name) -AllowFailure
    Invoke-Wsl -Arguments @('--unregister', $Name) -AllowFailure
}

if ($failures.Count -gt 0) {
    throw "WSL1 smoke test failed: $($failures -join ', ')"
}
Write-Host 'WSL1 smoke test passed'
