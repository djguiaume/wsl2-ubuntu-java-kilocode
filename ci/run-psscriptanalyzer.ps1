<#
.SYNOPSIS
    Run PSScriptAnalyzer on installer/ with installer/PSScriptAnalyzerSettings.psd1
    when present. Fails on any Error or Warning finding.
#>
[CmdletBinding()]
param([string] $Path = 'installer')

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Path)) {
    Write-Host "::warning::$Path not found, nothing to analyse"
    return
}

$version = & (Join-Path $PSScriptRoot 'Get-ToolVersion.ps1') -Key 'PSSCRIPTANALYZER_VERSION'
if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer | Where-Object { $_.Version -eq [version]$version })) {
    Install-Module -Name PSScriptAnalyzer -RequiredVersion $version -Repository PSGallery -Scope CurrentUser -Force
}
Import-Module PSScriptAnalyzer -RequiredVersion $version -Force

$params = @{ Path = $Path; Recurse = $true; Severity = @('Error', 'Warning') }
$settings = Join-Path $Path 'PSScriptAnalyzerSettings.psd1'
if (Test-Path $settings) {
    Write-Host "Using settings $settings"
    $params.Settings = $settings
}
$results = @(Invoke-ScriptAnalyzer @params)

foreach ($r in $results) {
    $file = Resolve-Path -Relative $r.ScriptPath
    $level = if ($r.Severity -eq 'Error') { 'error' } else { 'warning' }
    Write-Host "::$level file=$file,line=$($r.Line),col=$($r.Column),title=$($r.RuleName)::$($r.Message)"
}
$results | Format-Table -AutoSize RuleName, Severity, ScriptName, Line, Message | Out-String -Width 200 | Write-Host

if ($results.Count -gt 0) {
    throw "PSScriptAnalyzer: $($results.Count) finding(s)"
}
Write-Host 'PSScriptAnalyzer: no findings'
