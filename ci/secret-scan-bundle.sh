#!/usr/bin/env bash
# Secret scan of the install bundle content with gitleaks.
#
# Usage: ci/secret-scan-bundle.sh <bundle.zip> [report.sarif]
#
# Extracts the zip and scans every file (config templates, schemas, scripts,
# docs, IDE payload metadata). Files over 50 MB (the .wsl image) are skipped:
# the image content is covered by the image build rules and the rootfs scans.
# Exit 1 when a secret is found (values are redacted in the logs).
set -euo pipefail

zip="${1:?usage: $0 <bundle.zip> [report.sarif]}"
report="${2:-dist/scan/gitleaks-bundle.sarif}"
config="security/gitleaks.toml"

[ -f "${zip}" ] || { echo "error: ${zip} not found" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir -p "$(dirname "${report}")"

unzip -q "${zip}" -d "${work}"
echo "Bundle content:"
( cd "${work}" && find . -type f -printf '%10s  %p\n' | sort -k2 )

gitleaks dir "${work}" \
  --config "${config}" \
  --redact \
  --no-banner \
  --max-target-megabytes 50 \
  --report-format sarif \
  --report-path "${report}" \
  --exit-code 1
