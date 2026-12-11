#!/usr/bin/env bash
# Open, update or close the issue that lists new upstream releases of pinned versions.
#
# Usage: ci/upstream-issue.sh <report.md> <updates>
#   report.md: output of ci/upstream-check.sh; updates: its `updates` count.
#
# One open issue, found by exact title among the open `dependencies` issues (no duplicates).
# updates > 0: create the issue, or replace its body; add a comment only when the list of
# available updates changed since the last run. updates = 0: close the open issue, if any.
# Requires gh with GH_TOKEN (issues: write) and GITHUB_REPOSITORY. DRY_RUN=true prints only.
set -euo pipefail

report="${1:?usage: $0 <report.md> <updates>}"
updates="${2:?usage: $0 <report.md> <updates>}"
[ -r "${report}" ] || { echo "cannot read ${report}" >&2; exit 2; }
[[ "${updates}" =~ ^[0-9]+$ ]] || { echo "updates must be a number" >&2; exit 2; }
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY not set}"
run_url="${GITHUB_SERVER_URL:-https://github.com}/${repo}/actions/runs/${GITHUB_RUN_ID:-}"
title="Upstream updates available for pinned versions"
label="dependencies"
dry="${DRY_RUN:-false}"

existing="$(gh issue list --repo "${repo}" --state open --label "${label}" \
  --search "\"${title}\" in:title" --limit 100 --json number,title,body \
  | jq --arg t "${title}" 'map(select(.title == $t)) | sort_by(.number) | first // empty')"
number=""
old_key=""
if [ -n "${existing}" ]; then
  number="$(jq -r .number <<<"${existing}")"
  old_key="$(jq -r .body <<<"${existing}" | sed -n 's/^<!-- upstream-updates: \(.*\) -->$/\1/p' | head -n 1)"
fi

if [ "${updates}" -eq 0 ]; then
  if [ -n "${number}" ]; then
    echo "No update available: closing #${number}"
    if [ "${dry}" != true ]; then
      gh issue close "${number}" --repo "${repo}" --comment "All pinned versions are up to date (${run_url})."
    fi
  else
    echo "No update available, no open issue."
  fi
  exit 0
fi

# Key of the current list: the rows whose status says an update or refresh is due.
key="$(grep -E '^\| .*\*\*(update available|refresh due)' "${report}" | cut -d'|' -f2-4 \
       | tr -s ' ' | tr '\n' ';' | sha256sum | cut -c1-16)"

body_file="$(mktemp)"
trap 'rm -f "${body_file}"' EXIT
{
  cat "${report}"
  echo
  echo "Last check: ${run_url}. This issue is updated by \`upstream-watch.yml\` and closed when"
  echo "every pin is up to date."
  echo
  echo "<!-- upstream-updates: ${key} -->"
} > "${body_file}"

if [ "${dry}" = true ]; then
  echo "DRY RUN: issue ${number:-<new>}: ${title} (key ${key}, previous ${old_key:-none})"
  cat "${body_file}"
  exit 0
fi

gh label create "${label}" --repo "${repo}" --color 0366D6 \
  --description "Updates of pinned dependencies" >/dev/null 2>&1 || true

if [ -z "${number}" ]; then
  gh issue create --repo "${repo}" --title "${title}" --label "${label}" --body-file "${body_file}"
else
  gh issue edit "${number}" --repo "${repo}" --body-file "${body_file}"
  if [ "${key}" != "${old_key}" ]; then
    gh issue comment "${number}" --repo "${repo}" --body "The list of available upstream updates changed (${run_url})."
  fi
fi
