<#
.SYNOPSIS
    Read a pinned version (e.g. PESTER_VERSION) from ci/tools.env.
#>
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $Key)
$file = Join-Path $PSScriptRoot 'tools.env'
$line = Get-Content $file | Where-Object { $_ -match "^\s*$([regex]::Escape($Key))=" } | Select-Object -First 1
if (-not $line) { throw "$Key not found in $file" }
($line -split '=', 2)[1].Trim().Trim('"', "'")
