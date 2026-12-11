# Signing, provenance and verification

Every release is signed in GitHub Actions by `.github/workflows/release.yml`, without any
long-lived key:

| Artifact | Signature | Provenance |
|----------|-----------|------------|
| `toolbox-wsl-<version>.wsl` | `toolbox-wsl-<version>.wsl.sigstore.json` (cosign keyless, also inside the bundle) | SLSA build provenance (GitHub attestation) |
| `devbox-bundle-<version>.zip` | `devbox-bundle-<version>.zip.sigstore.json` (cosign keyless) | SLSA build provenance (GitHub attestation) |
| `ghcr.io/<owner>/toolbox-oci:<version>` | cosign signature by digest, stored in the registry | SLSA build provenance, stored in the registry and on GitHub |
| All release assets | `SHA256SUMS` (and `SHA256SUMS` inside the bundle) | |

Keyless signing means the signing certificate is issued by Sigstore for the identity of the
workflow run (GitHub OIDC token) and the signature is recorded in the public Rekor transparency
log. What you verify is therefore **which workflow, in which repository, for which tag** produced
the file.

Below, replace `OWNER/REPO` with the repository (for example the value of `github.repository`)
and `1.2.3` with the version.

## Verify the downloaded files

Checksums:

```sh
sha256sum --check --ignore-missing SHA256SUMS
```

```powershell
# Windows PowerShell / pwsh
Get-Content SHA256SUMS | ForEach-Object {
  $hash, $name = $_ -split '\s+', 2
  if (Test-Path $name) {
    $ok = (Get-FileHash -Algorithm SHA256 $name).Hash -eq $hash.ToUpper()
    "{0}  {1}" -f ($(if ($ok) { 'OK  ' } else { 'FAIL' })), $name
  }
}
```

Cosign signature of the `.wsl` and of the bundle (cosign v2.4 or later):

```sh
VERSION=1.2.3
for f in toolbox-wsl-${VERSION}.wsl devbox-bundle-${VERSION}.zip; do
  cosign verify-blob "$f" \
    --bundle "$f.sigstore.json" \
    --certificate-identity-regexp '^https://github\.com/OWNER/REPO/\.github/workflows/release\.yml@refs/tags/v[0-9]+\.[0-9]+\.[0-9]+.*$' \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com
done
```

Use `--certificate-identity https://github.com/OWNER/REPO/.github/workflows/release.yml@refs/tags/v1.2.3`
instead of the regular expression to pin one exact release.

Build provenance (GitHub CLI 2.49 or later):

```sh
gh attestation verify toolbox-wsl-1.2.3.wsl --repo OWNER/REPO
gh attestation verify devbox-bundle-1.2.3.zip --repo OWNER/REPO
# stricter: only the release workflow, only from a tag
gh attestation verify devbox-bundle-1.2.3.zip --repo OWNER/REPO \
  --signer-workflow OWNER/REPO/.github/workflows/release.yml --source-ref refs/tags/v1.2.3
```

## Verify the OCI image

```sh
IMAGE=ghcr.io/owner/toolbox-oci   # owner in lowercase
cosign verify "$IMAGE:1.2.3" \
  --certificate-identity-regexp '^https://github\.com/OWNER/REPO/\.github/workflows/release\.yml@refs/tags/v[0-9]+\.[0-9]+\.[0-9]+.*$' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
gh attestation verify "oci://$IMAGE:1.2.3" --repo OWNER/REPO
```

Pull by digest (shown in the release notes) rather than by tag in automated systems.

## Offline verification

Machines in restricted enterprise environments often cannot reach Sigstore or GitHub. Two options:

- Verify once on a connected machine (or in the internal artifact-import pipeline) with the
  commands above, then rely on `SHA256SUMS` inside the bundle, which `Install-DevBox.ps1` checks
  before installing.
- Verify offline: on a connected machine, save the Sigstore trusted root
  (`gh attestation trusted-root > trusted_root.jsonl`) and the attestation
  (`gh attestation download devbox-bundle-1.2.3.zip --repo OWNER/REPO`, which writes
  `sha256:<digest>.jsonl`), copy them with the release files, then verify on the isolated machine
  with `gh attestation verify devbox-bundle-1.2.3.zip --repo OWNER/REPO --bundle sha256:<digest>.jsonl --custom-trusted-root trusted_root.jsonl`.

## Re-signing `Install-DevBox.ps1` with a company Authenticode certificate

The installer is shipped as a plain script so that each company can sign it with its own code
signing certificate. Where the execution policy is `AllSigned` (or `RemoteSigned` for downloaded
files), Windows only runs scripts signed by a publisher it trusts.

1. **Verify the bundle first** (checksums and cosign, above). Sign only what you verified.
2. Extract the bundle, for example to `C:\devbox\devbox-bundle-1.2.3`.
3. Sign the installer and every PowerShell file it loads, with a certificate that has the Code
   Signing EKU, and a timestamp so that signatures stay valid after the certificate expires:

   ```powershell
   $cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert |
           Where-Object Subject -like '*CN=Your Code Signing*' | Select-Object -First 1
   $files = Get-ChildItem C:\devbox\devbox-bundle-1.2.3 -Recurse -Include *.ps1, *.psm1, *.psd1
   foreach ($f in $files) {
     Set-AuthenticodeSignature -FilePath $f.FullName -Certificate $cert `
       -HashAlgorithm SHA256 -TimestampServer 'http://timestamp.example.invalid' -IncludeChain NotRoot
   }
   ```

   Use the timestamp server of your certificate authority. With a certificate on a hardware
   token or in a cloud key vault, use the vendor tooling instead (for example
   `signtool sign /fd SHA256 /tr <timestamp-url> /td SHA256 /sha1 <thumbprint> Install-DevBox.ps1`).
4. Check the signatures:

   ```powershell
   Get-ChildItem C:\devbox\devbox-bundle-1.2.3 -Recurse -Include *.ps1, *.psm1, *.psd1 |
     Get-AuthenticodeSignature | Format-Table Status, SignerCertificate, Path -AutoSize
   ```

   Every `Status` must be `Valid`.
5. Update `SHA256SUMS` inside the bundle folder, since the signed files changed:

   ```powershell
   Set-Location C:\devbox\devbox-bundle-1.2.3
   Get-ChildItem -File -Recurse | Where-Object Name -ne 'SHA256SUMS' | ForEach-Object {
     $rel = (Resolve-Path -Relative $_.FullName).Substring(2) -replace '\\', '/'
     '{0}  {1}' -f (Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLower(), $rel
   } | Set-Content -Encoding ascii SHA256SUMS
   ```

6. Fill in `config/` (see the admin guide), zip the folder again and distribute it through your
   usual software distribution channel. Keep the original release files and their cosign bundles
   as evidence of origin; the `.wsl` itself is not modified, so its cosign signature and
   provenance remain valid.
7. Distribute the code signing certificate (or its issuing CA) to the `Trusted Publishers`
   store of the target machines through your device management, so that `AllSigned` accepts it.

Notes:

- Any change to a signed script invalidates its signature: sign after the last edit.
- The `.ps1` files must keep their encoding (UTF-8 with BOM is recommended for Windows
  PowerShell 5.1) when edited before signing.

## Signed checksums and SBOM attestations (release workflow, #66)

Audit finding L2. Besides the `.wsl`, the bundle zip and the image, `release.yml` signs the list of
checksums and attests the SBOMs, so that the SBOMs and the scan summary are covered by a
signature and not only by an unsigned `SHA256SUMS`:

| Release file | Signature or attestation |
|--------------|--------------------------|
| `SHA256SUMS` (SHA-256 of every asset, SBOMs and `scan-summary-<version>.md` included) | `SHA256SUMS.sigstore.json` (cosign keyless, same identity as the other blobs) |
| `toolbox-wsl-<version>.cdx.json` | SBOM attestation (predicate `https://cyclonedx.org/bom`) for `toolbox-wsl-<version>.wsl` and `devbox-bundle-<version>.zip` |
| `sbom-extra-<version>.cdx.json` (binaries installed outside apt) | SBOM attestation for the same two files |
| `toolbox-oci-<version>.cdx.json` | SBOM attestation for `ghcr.io/<owner>/toolbox-oci@<digest>`, also pushed to the registry |

The attestations are made by `actions/attest` with the GitHub OIDC identity of the `publish` job of
`release.yml`, which runs in the protected `release` environment
([release-process.md](release-process.md)).

Verify the signed checksums, then every file against them:

```sh
VERSION=1.2.3
cosign verify-blob SHA256SUMS \
  --bundle SHA256SUMS.sigstore.json \
  --certificate-identity "https://github.com/OWNER/REPO/.github/workflows/release.yml@refs/tags/v${VERSION}" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
sha256sum --check --ignore-missing SHA256SUMS
```

Verify the SBOM attestations and look at the attested SBOM (GitHub CLI 2.49 or later):

```sh
gh attestation verify toolbox-wsl-${VERSION}.wsl --repo OWNER/REPO \
  --predicate-type https://cyclonedx.org/bom \
  --signer-workflow OWNER/REPO/.github/workflows/release.yml --source-ref refs/tags/v${VERSION}
gh attestation verify devbox-bundle-${VERSION}.zip --repo OWNER/REPO --predicate-type https://cyclonedx.org/bom
gh attestation verify "oci://ghcr.io/owner/toolbox-oci:${VERSION}" --repo OWNER/REPO \
  --predicate-type https://cyclonedx.org/bom
# save the attested SBOMs of the .wsl (two: Syft SBOM and sbom-extra), one JSON document each
gh attestation verify toolbox-wsl-${VERSION}.wsl --repo OWNER/REPO \
  --predicate-type https://cyclonedx.org/bom --format json \
  --jq '.[].verificationResult.statement.predicate' > attested-sboms.json
```

Offline: download the attestation bundles with
`gh attestation download toolbox-wsl-${VERSION}.wsl --repo OWNER/REPO --predicate-type https://cyclonedx.org/bom`
and verify them as described in [Offline verification](#offline-verification).
