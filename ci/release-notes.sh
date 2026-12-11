#!/usr/bin/env bash
# Write the GitHub release notes for a version to stdout.
#
# Usage: ci/release-notes.sh <version> <release-dir> <image-ref>
#   release-dir: folder with the release assets (SHA256SUMS, scan-summary.md)
#   image-ref:   ghcr.io/<owner>/toolbox-oci@sha256:... (signed digest)
# Optional environment: SCAN_REPORTS (folder with the Trivy JSON reports of ci/scan.sh),
# REPRO_CONCLUSION, REPRO_URL, REPRO_SHA, REPRO_DATE (latest run of
# reproducibility.yml), GITHUB_SHA (commit of the release).
set -euo pipefail

version="${1:?usage: $0 <version> <release-dir> <image-ref>}"
dir="${2:?usage: $0 <version> <release-dir> <image-ref>}"
image_ref="${3:?usage: $0 <version> <release-dir> <image-ref>}"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY not set}"
server="${GITHUB_SERVER_URL:-https://github.com}"
image_repo="${image_ref%@*}"

if [[ "${version}" == 0.* ]]; then
  cat <<MD
> **Pre-release.** Versions \`0.x\` are proof-of-concept and pilot builds, supported on a best-effort
> basis only ([support policy](${server}/${repo}/blob/v${version}/docs/support-policy.md)). The
> installer and the isolation settings have not yet been validated end to end on WSL2.

MD
elif [[ "${version}" == *-* ]]; then
  cat <<MD
> **Pre-release** (${version#*-}): for testing before the final ${version%%-*} release.

MD
fi

cat <<MD
Developer toolbox ${version}: WSL image (Ubuntu, Temurin JDK 8/17/21, Maven, Kilo Code) and its
installer bundle for restricted enterprise environments.

## Assets

| File | Content |
|------|---------|
| \`devbox-bundle-${version}.zip\` | Install bundle: \`Install-DevBox.ps1\`, the .wsl image, \`SHA256SUMS\`, signatures, schemas and \`config/\` templates |
| \`toolbox-wsl-${version}.wsl\` | WSL image alone (\`wsl --install --from-file\` / \`wsl --import\`) |
| \`*.sigstore.json\` | Sigstore (cosign keyless) bundles of the .wsl, of the zip and of \`SHA256SUMS\` |
| \`*.spdx.json\`, \`*.cdx.json\` | SBOMs (SPDX and CycloneDX) of the OCI image and the .wsl root filesystem; \`sbom-extra-${version}.cdx.json\` lists the binaries installed outside apt |
| \`scan-summary-${version}.md\` | Vulnerability scan summary (below) |
| \`SHA256SUMS\` | SHA-256 of every asset (SBOMs and scan summary included), signed: \`SHA256SUMS.sigstore.json\` |

The CycloneDX SBOMs are also published as signed attestations (GitHub attestations, and in the
registry for the image).

OCI image: \`${image_repo}:${version}\` (\`${image_ref}\`)

## Verify

\`\`\`sh
cosign verify-blob SHA256SUMS \\
  --bundle SHA256SUMS.sigstore.json \\
  --certificate-identity "${server}/${repo}/.github/workflows/release.yml@refs/tags/v${version}" \\
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
sha256sum --check --ignore-missing SHA256SUMS
cosign verify-blob devbox-bundle-${version}.zip \\
  --bundle devbox-bundle-${version}.zip.sigstore.json \\
  --certificate-identity "${server}/${repo}/.github/workflows/release.yml@refs/tags/v${version}" \\
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
gh attestation verify devbox-bundle-${version}.zip --repo ${repo}
gh attestation verify toolbox-wsl-${version}.wsl --repo ${repo} --predicate-type https://cyclonedx.org/bom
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

# Audit M7: publish the number of unfixed CRITICAL and HIGH findings (no upstream fix yet), from
# the Trivy reports of the build (trivy-oci.json, trivy-wsl.json in $SCAN_REPORTS).
echo
echo "## Unfixed critical and high vulnerabilities"
echo
reports=()
for f in "${SCAN_REPORTS:-}/trivy-oci.json" "${SCAN_REPORTS:-}/trivy-wsl.json"; do
  if [ -n "${SCAN_REPORTS:-}" ] && [ -s "${f}" ]; then reports+=("${f}"); fi
done
if [ "${#reports[@]}" -gt 0 ]; then
  unfixed="$(jq -s '
    [ .[] | .Results[]? as $r | $r.Vulnerabilities[]?
      | select((.Severity == "CRITICAL" or .Severity == "HIGH") and (.FixedVersion // "") == "") ]
    | unique_by([.VulnerabilityID, .PkgName, .InstalledVersion])' "${reports[@]}")"
  critical="$(jq '[.[] | select(.Severity == "CRITICAL")] | length' <<<"${unfixed}")"
  high="$(jq '[.[] | select(.Severity == "HIGH")] | length' <<<"${unfixed}")"
  echo "| Severity | Unfixed findings |"
  echo "|----------|-----------------:|"
  echo "| Critical | ${critical} |"
  echo "| High | ${high} |"
  echo
  echo "Trivy, OCI image and \`.wsl\` root filesystem together, counted once per vulnerability, package and"
  echo "version. These have no fixed version upstream yet. Fixable critical and high findings block the"
  echo "release unless accepted in the reviewed, expiring allowlist"
  echo "([security/.trivyignore.yaml](${server}/${repo}/blob/v${version}/security/.trivyignore.yaml))."
  if [ $((critical + high)) -gt 0 ]; then
    echo
    echo "<details><summary>Unfixed critical and high findings (first 100)</summary>"
    echo
    echo "| ID | Severity | Package | Installed |"
    echo "|----|----------|---------|-----------|"
    jq -r 'sort_by(.Severity, .VulnerabilityID) | .[:100][] | "| \(.VulnerabilityID) | \(.Severity) | \(.PkgName) | \(.InstalledVersion) |"' <<<"${unfixed}"
    echo
    echo "</details>"
  fi
else
  echo "_Scan reports not available: count not computed._"
fi

echo
echo "## Build reproducibility"
echo
# Set by release.yml from the latest completed run of reproducibility.yml (best effort).
if [ -n "${REPRO_URL:-}" ]; then
  case "${REPRO_CONCLUSION:-}" in
    success) result="reproducible (two builds without cache gave the same .wsl SHA-256)" ;;
    failure) result="**not reproducible** (the two builds differ; see the run for the differences)" ;;
    *) result="inconclusive (${REPRO_CONCLUSION:-unknown})" ;;
  esac
  if [ "${REPRO_SHA:-}" = "${GITHUB_SHA:-}" ]; then
    scope="on the commit of this release"
  else
    scope="on commit \`${REPRO_SHA:0:12}\`, not the commit of this release"
  fi
  echo "Latest reproducibility check (${REPRO_DATE:-unknown date}, ${scope}): ${result}."
  echo "Run: ${REPRO_URL}"
else
  echo "No reproducibility check has run yet (workflow \`reproducibility.yml\`)."
fi
echo "Release builds use no shared build cache."

echo
echo "## SHA-256"
echo
echo '```'
cat "${dir}/SHA256SUMS"
echo '```'
echo
echo "Built by ${server}/${repo}/actions/runs/${GITHUB_RUN_ID:-}"
