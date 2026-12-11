#!/usr/bin/env bash
# Write the GitHub release notes for a version to stdout.
#
# Usage: ci/release-notes.sh <version> <release-dir> <image-ref>
#   release-dir: folder with the release assets (SHA256SUMS, scan-summary.md)
#   image-ref:   ghcr.io/<owner>/toolbox-oci@sha256:... (signed digest)
set -euo pipefail

version="${1:?usage: $0 <version> <release-dir> <image-ref>}"
dir="${2:?usage: $0 <version> <release-dir> <image-ref>}"
image_ref="${3:?usage: $0 <version> <release-dir> <image-ref>}"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY not set}"
server="${GITHUB_SERVER_URL:-https://github.com}"
image_repo="${image_ref%@*}"

cat <<MD
Developer toolbox ${version}: WSL image (Ubuntu, Temurin JDK 8/17/21, Maven, Kilo Code) and its
installer bundle for restricted enterprise environments.

## Assets

| File | Content |
|------|---------|
| \`devbox-bundle-${version}.zip\` | Install bundle: \`Install-DevBox.ps1\`, the .wsl image, \`SHA256SUMS\`, signatures, schemas and \`config/\` templates |
| \`toolbox-wsl-${version}.wsl\` | WSL image alone (\`wsl --install --from-file\` / \`wsl --import\`) |
| \`*.sigstore.json\` | Sigstore (cosign keyless) bundles of the .wsl and of the zip |
| \`*.spdx.json\`, \`*.cdx.json\` | SBOMs (SPDX and CycloneDX) of the OCI image and the .wsl root filesystem; \`sbom-extra-${version}.cdx.json\` lists the binaries installed outside apt |
| \`scan-summary-${version}.md\` | Vulnerability scan summary (below) |
| \`SHA256SUMS\` | SHA-256 of every asset |

OCI image: \`${image_repo}:${version}\` (\`${image_ref}\`)

## Verify

\`\`\`sh
sha256sum --check --ignore-missing SHA256SUMS
cosign verify-blob devbox-bundle-${version}.zip \\
  --bundle devbox-bundle-${version}.zip.sigstore.json \\
  --certificate-identity "${server}/${repo}/.github/workflows/release.yml@refs/tags/v${version}" \\
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
gh attestation verify devbox-bundle-${version}.zip --repo ${repo}
cosign verify ${image_ref} \\
  --certificate-identity "${server}/${repo}/.github/workflows/release.yml@refs/tags/v${version}" \\
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
\`\`\`

See [docs/signing.md](${server}/${repo}/blob/v${version}/docs/signing.md) for details and for
re-signing \`Install-DevBox.ps1\` with a company Authenticode certificate.

MD

if [ -f "${dir}/scan-summary-${version}.md" ]; then
  cat "${dir}/scan-summary-${version}.md"
else
  echo "_Scan summary not available._"
fi

echo
echo "## SHA-256"
echo
echo '```'
cat "${dir}/SHA256SUMS"
echo '```'
echo
echo "Built by ${server}/${repo}/actions/runs/${GITHUB_RUN_ID:-}"
