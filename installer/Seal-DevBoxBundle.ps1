#Requires -Version 5.1
<#
.SYNOPSIS
    Seals a prepared DevBox install bundle: writes devbox-seal.psd1 (SHA-256 of every file) and
    signs it with the organisation's Authenticode code signing certificate.

.DESCRIPTION
    Run by IT once config/ (and ide/) are filled in, on the final bundle folder. The seal lists
    every file of the bundle: the .wsl image, the scripts, schemas/, SHA256SUMS, the signatures,
    cosign.exe and every file under config/ and ide/. Install-DevBox.ps1 verifies the seal before
    it reads any configuration and refuses a missing, unsigned or broken seal, a changed or
    missing file and any file added after sealing (unless -SkipSignatureCheck is given).

    Works offline on Windows: the signature is an Authenticode signature (SHA-256, optional RFC
    3161 timestamp) embedded in devbox-seal.psd1. Developer computers must trust the signer: put
    the certificate in Trusted Publishers (Cert:\LocalMachine\TrustedPublisher) with your device
    management, as for an AllSigned execution policy. See docs/signing.md.

.PARAMETER BundleDir
    Bundle folder. Default: the folder of this script.
.PARAMETER CertificateThumbprint
    Thumbprint of the code signing certificate in Cert:\CurrentUser\My (or LocalMachine\My).
    Default: the only code signing certificate of Cert:\CurrentUser\My.
.PARAMETER TimestampServer
    RFC 3161 timestamp server of your certificate authority (recommended: the signature then
    stays valid after the certificate expires).
.PARAMETER SignScripts
    Also sign every .ps1/.psm1/.psd1 file of the bundle first (Install-DevBox.ps1, DevBox.psm1,
    this script), so that the seal records the signed files.
.PARAMETER NoSign
    Only write devbox-seal.psd1; sign it afterwards with another tool (for example signtool with
    a certificate on a hardware token). The installer refuses the seal until it is signed.

.EXAMPLE
    .\Seal-DevBoxBundle.ps1 -SignScripts -TimestampServer http://timestamp.example.invalid
.EXAMPLE
    .\Seal-DevBoxBundle.ps1 -NoSign; signtool sign /fd SHA256 /tr <url> /td SHA256 /sha1 <thumbprint> devbox-seal.psd1
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$BundleDir = $PSScriptRoot,
    [string]$CertificateThumbprint,
    [string]$TimestampServer,
    [switch]$SignScripts,
    [switch]$NoSign
)

$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot 'DevBox.psm1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-Error "DevBox.psm1 must be in the same folder as Seal-DevBoxBundle.ps1 ($PSScriptRoot)."
    exit 1
}
Import-Module $modulePath -Force

$cert = $null
if (-not $NoSign) {
    if ($CertificateThumbprint) {
        foreach ($store in @('Cert:\CurrentUser\My', 'Cert:\LocalMachine\My')) {
            $p = $store + '\' + ($CertificateThumbprint -replace '\s', '')
            if (Test-Path -LiteralPath $p) { $cert = Get-Item -LiteralPath $p; break }
        }
        if (-not $cert) {
            Write-Error "Certificate $CertificateThumbprint not found in Cert:\CurrentUser\My or Cert:\LocalMachine\My."
            exit 1
        }
    }
    else {
        $found = @(Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Where-Object { $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) })
        if ($found.Count -ne 1) {
            Write-Error ("Found $($found.Count) usable code signing certificates in Cert:\CurrentUser\My; pass -CertificateThumbprint. " + (($found | ForEach-Object { $_.Thumbprint + ' ' + $_.Subject }) -join '; '))
            exit 1
        }
        $cert = $found[0]
    }
}

$code = Invoke-DevBoxSeal -BundleDir (Resolve-Path -LiteralPath $BundleDir).ProviderPath -Certificate $cert -TimestampServer $TimestampServer -SignScripts:$SignScripts -NoSign:$NoSign
exit $code
