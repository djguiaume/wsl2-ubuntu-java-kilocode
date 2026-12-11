#!/usr/bin/env bash
# Vulnerability scan gate: Trivy on the OCI image and the .wsl root filesystem,
# Grype cross-check from the Syft SBOMs.
#
# Usage: ci/scan.sh <version> <image> <rootfs-dir>
#
# Gate: any fixable CRITICAL or HIGH finding not covered by the reviewed
# allowlists (security/.trivyignore.yaml, security/grype.yaml) fails the gate.
# Trivy gate run: --ignore-unfixed --severity CRITICAL,HIGH --exit-code 1.
#
# Outputs (dist/scan/):
#   trivy-{oci,wsl}.json    all CRITICAL/HIGH findings (fixed and unfixed)
#   trivy-{oci,wsl}.sarif   same, for GitHub code scanning
#   trivy-{oci,wsl}-gate.json  fixable CRITICAL/HIGH findings (the gate)
#   grype-{oci,wsl}.json    Grype report from the Syft SBOM
#   dist/scan-summary.md    summary table (also appended to $GITHUB_STEP_SUMMARY)
# Writes gate=pass|fail to $GITHUB_OUTPUT. Exits 0 when the scans ran (whatever
# the gate result) so the reports can be uploaded first; exits 2 when a scanner
# failed. Set SCAN_ENFORCE=true to exit 1 on a failed gate instead.
set -uo pipefail

version="${1:?usage: $0 <version> <image> <rootfs-dir>}"
image="${2:?usage: $0 <version> <image> <rootfs-dir>}"
rootfs="${3:?usage: $0 <version> <image> <rootfs-dir>}"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="dist/scan"
summary="dist/scan-summary.md"
sbom_dir="dist/sbom"
mkdir -p "${out}"

export TRIVY_NO_PROGRESS=true
export TRIVY_CACHE_DIR="${TRIVY_CACHE_DIR:-${RUNNER_TEMP:-/tmp}/trivy-cache}"
export GRYPE_CHECK_FOR_APP_UPDATE=false
trivy_ignore="security/.trivyignore.yaml"
grype_config="${RUNNER_TEMP:-/tmp}/grype-effective.yaml"

errors=0
gate=pass
rows=()

fail_error() { echo "::error::$*"; errors=$((errors + 1)); }

# Fresh vulnerability databases for this run.
trivy image --download-db-only || fail_error "Trivy DB download failed"
grype db update || fail_error "Grype DB update failed"
python3 -I "${here}/allowlist.py" grype-effective "${grype_config}" || fail_error "cannot prepare the Grype config"

# jq programs counting Trivy and Grype findings: [critical, high, fixable critical, fixable high]
trivy_counts='
  [.Results[]?.Vulnerabilities[]?]
  | unique_by([.VulnerabilityID, .PkgName, .InstalledVersion, (.PkgPath // "")])
  | [ (map(select(.Severity == "CRITICAL")) | length),
      (map(select(.Severity == "HIGH")) | length),
      (map(select(.Severity == "CRITICAL" and (.FixedVersion // "") != "")) | length),
      (map(select(.Severity == "HIGH" and (.FixedVersion // "") != "")) | length) ]
  | @tsv'
grype_counts='
  [.matches[]?]
  | unique_by([.vulnerability.id, .artifact.name, .artifact.version])
  | [ (map(select(.vulnerability.severity == "Critical")) | length),
      (map(select(.vulnerability.severity == "High")) | length),
      (map(select(.vulnerability.severity == "Critical" and .vulnerability.fix.state == "fixed")) | length),
      (map(select(.vulnerability.severity == "High" and .vulnerability.fix.state == "fixed")) | length) ]
  | @tsv'

# trivy_target <name> <label> <trivy subcommand args...>
trivy_target() {
  local name="$1" label="$2"; shift 2
  local full="${out}/trivy-${name}.json" gate_json="${out}/trivy-${name}-gate.json" rc
  echo "::group::Trivy ${label}"
  # 1. Report: every CRITICAL/HIGH finding, fixed or not.
  if ! trivy "$@" --scanners vuln --skip-db-update --ignorefile "${trivy_ignore}" \
      --severity CRITICAL,HIGH --format json --output "${full}"; then
    fail_error "Trivy report on ${label} failed"; echo "::endgroup::"; return
  fi
  trivy convert --format sarif --output "${out}/trivy-${name}.sarif" "${full}" \
    || fail_error "Trivy SARIF conversion for ${label} failed"
  # 2. Gate: fixable CRITICAL/HIGH only, exit code 1 when any is found.
  trivy "$@" --scanners vuln --skip-db-update --ignorefile "${trivy_ignore}" \
    --ignore-unfixed --severity CRITICAL,HIGH --exit-code 1 \
    --format json --output "${gate_json}"
  rc=$?
  echo "::endgroup::"
  local c h fc fh found=0 result=pass
  read -r c h fc fh < <(jq -r "${trivy_counts}" "${full}")
  if [ -s "${gate_json}" ]; then
    found="$(jq '[.Results[]?.Vulnerabilities[]?] | length' "${gate_json}")"
  fi
  if [ "${rc}" -ne 0 ] && [ "${found}" -eq 0 ]; then
    fail_error "Trivy gate on ${label} exited ${rc} without findings (scanner error)"
    result=error
  elif [ "${found}" -gt 0 ]; then
    result=fail; gate=fail
  fi
  rows+=("| ${label} | Trivy | ${c} | ${h} | ${fc} | ${fh} | ${result} |")
}

# grype_target <name> <label> <syft json>
grype_target() {
  local name="$1" label="$2" sbom="$3"
  local json="${out}/grype-${name}.json"
  echo "::group::Grype ${label}"
  if [ ! -s "${sbom}" ]; then
    fail_error "SBOM ${sbom} missing for the Grype cross-check"; echo "::endgroup::"; return
  fi
  if ! grype "sbom:${sbom}" --config "${grype_config}" -o json --file "${json}"; then
    fail_error "Grype on ${label} failed"; echo "::endgroup::"; return
  fi
  echo "::endgroup::"
  local c h fc fh result=pass
  read -r c h fc fh < <(jq -r "${grype_counts}" "${json}")
  if [ $((fc + fh)) -gt 0 ]; then result=fail; gate=fail; fi
  rows+=("| ${label} | Grype (SBOM) | ${c} | ${h} | ${fc} | ${fh} | ${result} |")
}

trivy_target oci "toolbox-oci ${version}" image --image-src docker "${image}"
trivy_target wsl "toolbox-wsl ${version} rootfs" rootfs "${rootfs}"
grype_target oci "toolbox-oci ${version}" "${sbom_dir}/toolbox-oci-${version}.syft.json"
grype_target wsl "toolbox-wsl ${version} rootfs" "${sbom_dir}/toolbox-wsl-${version}.syft.json"

[ "${errors}" -gt 0 ] && gate=fail

{
  echo "## Vulnerability scan: ${version}"
  echo
  echo "Gate: **${gate}** (fails on fixable CRITICAL or HIGH findings not in the reviewed allowlist)."
  echo
  echo "| Target | Scanner | Critical | High | Fixable critical | Fixable high | Result |"
  echo "|--------|---------|---------:|-----:|-----------------:|-------------:|--------|"
  printf '%s\n' "${rows[@]}"
  echo
  echo "Scanners: trivy $(trivy --version 2>/dev/null | sed -n "s/^Version: //p" | head -n 1), grype $(grype version -o json 2>/dev/null | jq -r .version)."
  echo "Vulnerability databases downloaded at scan time ($(date -u +%Y-%m-%dT%H:%MZ))."
  fixable="$(jq -rs '
    [ .[] | .Results[]? as $r | $r.Vulnerabilities[]?
      | "| \(.VulnerabilityID) | \(.Severity) | \(.PkgName) | \(.InstalledVersion) | \(.FixedVersion) | \($r.Target) |" ]
    | unique | .[:50] | .[]' "${out}"/trivy-*-gate.json 2>/dev/null)"
  if [ -n "${fixable}" ]; then
    echo
    echo "<details><summary>Fixable CRITICAL/HIGH findings (Trivy, first 50)</summary>"
    echo
    echo "| ID | Severity | Package | Installed | Fixed | Target |"
    echo "|----|----------|---------|-----------|-------|--------|"
    echo "${fixable}"
    echo
    echo "</details>"
  fi
} > "${summary}"

cat "${summary}"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "${summary}" >> "${GITHUB_STEP_SUMMARY}"
[ -n "${GITHUB_OUTPUT:-}" ] && echo "gate=${gate}" >> "${GITHUB_OUTPUT}"

if [ "${errors}" -gt 0 ]; then exit 2; fi
if [ "${gate}" = fail ] && [ "${SCAN_ENFORCE:-false}" = true ]; then exit 1; fi
exit 0
