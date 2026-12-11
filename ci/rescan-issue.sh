#!/usr/bin/env bash
# Open or update the `security` issue of a release after a rescan.
#
# Usage: ci/rescan-issue.sh <release-tag> <trivy-report.json>...
#   The reports come from `trivy ... --ignore-unfixed --severity CRITICAL --format json`.
#
# One open issue per release, found by its exact title (no duplicates). The
# issue body keeps the list of known findings in a hidden marker; the issue is
# created when the first fixable CRITICAL finding appears, and its body is
# updated (plus a comment) only when findings not seen before appear.
# Requires gh with GH_TOKEN (issues: write) and GITHUB_REPOSITORY.
# DRY_RUN=true prints what would be done.
set -euo pipefail

tag="${1:?usage: $0 <release-tag> <trivy-report.json>...}"; shift
[ "$#" -gt 0 ] || { echo "usage: $0 <release-tag> <trivy-report.json>..." >&2; exit 2; }
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY not set}"
run_url="${GITHUB_SERVER_URL:-https://github.com}/${repo}/actions/runs/${GITHUB_RUN_ID:-}"
title="Security: fixable CRITICAL vulnerabilities in release ${tag}"
label="security"
dry="${DRY_RUN:-false}"

# Findings: one object per (id, package, installed version, target).
findings="$(jq -s '
  [ .[] | (.ArtifactName // "") as $artifact | .Results[]? as $r | $r.Vulnerabilities[]?
    | select(.Severity == "CRITICAL" and (.FixedVersion // "") != "")
    | {id: .VulnerabilityID, pkg: .PkgName, installed: .InstalledVersion,
       fixed: .FixedVersion, target: $artifact, title: (.Title // "")} ]
  | unique_by([.id, .pkg, .installed, .target])' "$@")"
mapfile -t current < <(jq -r '.[] | "\(.id) \(.pkg)"' <<<"${findings}" | sort -u)
echo "Fixable CRITICAL findings: ${#current[@]}"

existing="$(gh issue list --repo "${repo}" --state open --label "${label}" \
  --search "\"${title}\" in:title" --limit 100 --json number,title,body \
  | jq --arg t "${title}" 'map(select(.title == $t)) | sort_by(.number) | first // empty')"

known=()
number=""
if [ -n "${existing}" ]; then
  number="$(jq -r .number <<<"${existing}")"
  mapfile -t known < <(jq -r '.body' <<<"${existing}" \
    | sed -n 's/^<!-- rescan-finding: \(.*\) -->$/\1/p' | sort -u)
  echo "Existing issue #${number} with ${#known[@]} known finding(s)"
fi

new=()
if [ "${#current[@]}" -gt 0 ]; then
  mapfile -t new < <(comm -23 <(printf '%s\n' "${current[@]}") <(printf '%s\n' "${known[@]+"${known[@]}"}" | sed '/^$/d'))
fi
echo "New findings: ${#new[@]}"
if [ "${#new[@]}" -eq 0 ]; then
  echo "Nothing new to report."
  exit 0
fi

all=("${known[@]+"${known[@]}"}" "${current[@]}")
mapfile -t all < <(printf '%s\n' "${all[@]}" | sed '/^$/d' | sort -u)

body_file="$(mktemp)"
trap 'rm -f "${body_file}"' EXIT
{
  echo "The weekly rescan found fixable CRITICAL vulnerabilities in release \`${tag}\`"
  echo "(fresh vulnerability database, reviewed allowlist applied)."
  echo
  echo "Last update: $(date -u +%Y-%m-%d) by ${run_url}"
  echo
  echo "| Vulnerability | Package | Installed | Fixed | Target |"
  echo "|---------------|---------|-----------|-------|--------|"
  jq -r '.[] | "| \(.id) | \(.pkg) | \(.installed) | \(.fixed) | \(.target) |"' <<<"${findings}"
  echo
  echo "Next steps: rebuild with updated packages and publish a patch release, or review and"
  echo "add a time-limited allowlist entry (see security/README.md)."
  echo
  printf '<!-- rescan-finding: %s -->\n' "${all[@]}"
} > "${body_file}"

comment="New fixable CRITICAL findings in the rescan of ${run_url}:"$'\n'"$(printf -- '- %s\n' "${new[@]}")"

if [ "${dry}" = true ]; then
  echo "DRY RUN: issue ${number:-<new>}: ${title}"; cat "${body_file}"; echo "${comment}"
  exit 0
fi

gh label create "${label}" --repo "${repo}" --color B60205 \
  --description "Security finding or hardening" >/dev/null 2>&1 || true

if [ -z "${number}" ]; then
  gh issue create --repo "${repo}" --title "${title}" --label "${label}" --body-file "${body_file}"
else
  gh issue edit "${number}" --repo "${repo}" --body-file "${body_file}"
  gh issue comment "${number}" --repo "${repo}" --body "${comment}"
fi
