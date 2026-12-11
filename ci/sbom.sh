#!/usr/bin/env bash
# Generate the SBOMs of the OCI image and of the .wsl root filesystem with Syft
# (SPDX JSON, CycloneDX JSON, and Syft JSON for the Grype cross-check), plus
# dist/sbom-extra.json for the binaries installed outside apt.
#
# Usage: ci/sbom.sh <version> <image> <rootfs-dir>
# Output: dist/sbom/toolbox-{oci,wsl}-<version>.{spdx,cdx,syft}.json
#         dist/sbom-extra.json (copied to dist/sbom/)
set -euo pipefail

version="${1:?usage: $0 <version> <image> <rootfs-dir>}"
image="${2:?usage: $0 <version> <image> <rootfs-dir>}"
rootfs="${3:?usage: $0 <version> <image> <rootfs-dir>}"
out="dist/sbom"
mkdir -p "${out}"

export SYFT_CHECK_FOR_APP_UPDATE=false

syft scan "docker:${image}" \
  --source-name toolbox-oci --source-version "${version}" \
  -o "spdx-json=${out}/toolbox-oci-${version}.spdx.json" \
  -o "cyclonedx-json=${out}/toolbox-oci-${version}.cdx.json" \
  -o "syft-json=${out}/toolbox-oci-${version}.syft.json"

syft scan "dir:${rootfs}" \
  --source-name toolbox-wsl --source-version "${version}" \
  -o "spdx-json=${out}/toolbox-wsl-${version}.spdx.json" \
  -o "cyclonedx-json=${out}/toolbox-wsl-${version}.cdx.json" \
  -o "syft-json=${out}/toolbox-wsl-${version}.syft.json"

DEVBOX_VERSION="${version}" "$(dirname "${BASH_SOURCE[0]}")/sbom-extra.sh" build/versions.env dist/sbom-extra.json
cp dist/sbom-extra.json "${out}/sbom-extra-${version}.cdx.json"

# Make sure the binaries installed outside apt are visible: report what Syft
# found for them (informational; the authoritative list is sbom-extra.json).
for f in "${out}"/toolbox-*-"${version}".syft.json; do
  echo "== ${f}: $(jq '.artifacts | length' "${f}") packages"
  jq -r '.artifacts[] | select(.type != "deb") | select(.name | test("(?i)temurin|jdk|openjdk|maven|kilo")) | "  \(.type) \(.name) \(.version)"' "${f}" | sort -u | head -n 40
done
ls -l "${out}"
