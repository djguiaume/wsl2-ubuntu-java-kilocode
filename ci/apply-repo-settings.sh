#!/usr/bin/env bash
# Apply the repository settings required by the release controls (#53, audit H1).
# Run it once on the maintainer's own machine, with the GitHub CLI logged in as a repository
# admin (`gh auth login`; the token needs the `repo` scope, or a fine-grained token with
# Administration: write and Environments: write on this repository). CI never runs it.
#
# Usage: ci/apply-repo-settings.sh [--repo OWNER/REPO] [--reviewer LOGIN] [--approvals N] [--dry-run]
#   --repo       default: djguiaume/wsl2-ubuntu-java-kilocode
#   --reviewer   required reviewer of the `release` environment (default: djguiaume)
#   --approvals  approvals required on pull requests into main (default: 0 while there is a single
#                maintainer; use 1 once a second reviewer exists: this also turns on code owner
#                review and prevents self-approval of releases)
#   --dry-run    print the requests instead of sending them
#
# What it sets (see docs/release-process.md "Repository settings to apply"):
#   1. default branch -> main
#   2. branch ruleset "main protection" on the default branch: pull request required, stale
#      approvals dismissed, conversations resolved, required status checks, no force push, no deletion
#   3. tag ruleset "release tags" on refs/tags/v*: creation, update and deletion restricted;
#      bypass: repository admin role
#   4. environment "release": required reviewer, deployments only from tags matching v*
#   5. private vulnerability reporting (SECURITY.md)
# Rulesets are looked up by name first and updated in place, so the script can be re-run.
set -euo pipefail

repo="djguiaume/wsl2-ubuntu-java-kilocode"
reviewer="djguiaume"
approvals=0
dry=false

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) repo="${2:?--repo needs OWNER/REPO}"; shift 2 ;;
    --reviewer) reviewer="${2:?--reviewer needs a login}"; shift 2 ;;
    --approvals) approvals="${2:?--approvals needs a number}"; shift 2 ;;
    --dry-run) dry=true; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ "${repo}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "invalid --repo ${repo}" >&2; exit 2; }
[[ "${approvals}" =~ ^[0-9]$ ]] || { echo "--approvals must be 0-9" >&2; exit 2; }
command -v gh >/dev/null || { echo "the GitHub CLI (gh) is required" >&2; exit 1; }

# Check names exactly as GitHub shows them (job names of build.yml and lint.yml).
required_checks=(
  "Build, test, SBOM and scan"
  "Windows smoke test (WSL1 import)"
  "Installer Pester tests (pwsh)"
  "Installer Pester tests (powershell)"
  "PSScriptAnalyzer (installer)"
  "shellcheck"
  "actionlint"
  "Vulnerability allowlists"
  "gitleaks (repository history)"
)
github_actions_app_id=15368   # the checks must come from GitHub Actions
admin_role_id=5               # built-in repository role "admin" (bypass of the tag ruleset)

if [ "${approvals}" -ge 1 ]; then
  code_owner_review=true
  prevent_self_review=true
else
  code_owner_review=false
  prevent_self_review=false
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# api METHOD PATH [json-file]
api() {
  local method="$1" path="$2" input="${3:-}"
  if [ "${dry}" = true ] && [ "${method}" != GET ]; then
    {
      echo "DRY RUN: gh api -X ${method} ${path}"
      if [ -n "${input}" ]; then cat "${input}"; fi
    } >&2
    return 0
  fi
  if [ -n "${input}" ]; then
    gh api -X "${method}" -H 'Accept: application/vnd.github+json' "${path}" --input "${input}"
  else
    gh api -X "${method}" -H 'Accept: application/vnd.github+json' "${path}"
  fi
}

# json_string VALUE: VALUE as a JSON string literal (the inputs here are fixed, simple strings).
json_string() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '"%s"' "${s}"
}

# upsert_ruleset NAME JSON-FILE: create the ruleset, or update the one with the same name.
upsert_ruleset() {
  local name="$1" file="$2" id
  id="$(gh api "repos/${repo}/rulesets?includes_parents=false" --paginate \
        --jq ".[] | select(.name == $(json_string "${name}")) | .id" | head -n 1)"
  if [ -n "${id}" ]; then
    echo "Updating ruleset '${name}' (id ${id})"
    api PUT "repos/${repo}/rulesets/${id}" "${file}" >/dev/null
  else
    echo "Creating ruleset '${name}'"
    api POST "repos/${repo}/rulesets" "${file}" >/dev/null
  fi
}

echo "Repository: ${repo}"
gh api "repos/${repo}" --jq '"Current default branch: \(.default_branch)"'

# 1. Default branch -> main (main must exist).
gh api "repos/${repo}/branches/main" --jq '"main is at \(.commit.sha)"' \
  || { echo "branch main does not exist in ${repo}: create it first" >&2; exit 1; }
printf '{"default_branch":"main"}\n' > "${work}/default-branch.json"
echo "Setting the default branch to main"
api PATCH "repos/${repo}" "${work}/default-branch.json" >/dev/null

# 2. Branch ruleset on main.
checks_json=""
for c in "${required_checks[@]}"; do
  checks_json+="${checks_json:+,}"$'\n'"        {\"context\": $(json_string "${c}"), \"integration_id\": ${github_actions_app_id}}"
done
cat > "${work}/ruleset-main.json" <<JSON
{
  "name": "main protection",
  "target": "branch",
  "enforcement": "active",
  "bypass_actors": [],
  "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}},
  "rules": [
    {"type": "deletion"},
    {"type": "non_fast_forward"},
    {"type": "pull_request", "parameters": {
      "required_approving_review_count": ${approvals},
      "dismiss_stale_reviews_on_push": true,
      "require_code_owner_review": ${code_owner_review},
      "require_last_push_approval": ${code_owner_review},
      "required_review_thread_resolution": true
    }},
    {"type": "required_status_checks", "parameters": {
      "strict_required_status_checks_policy": false,
      "do_not_enforce_on_create": false,
      "required_status_checks": [${checks_json}
      ]
    }}
  ]
}
JSON
upsert_ruleset "main protection" "${work}/ruleset-main.json"

# 3. Tag ruleset on v*: only the admin role may create, move or delete release tags.
cat > "${work}/ruleset-tags.json" <<JSON
{
  "name": "release tags",
  "target": "tag",
  "enforcement": "active",
  "bypass_actors": [{"actor_id": ${admin_role_id}, "actor_type": "RepositoryRole", "bypass_mode": "always"}],
  "conditions": {"ref_name": {"include": ["refs/tags/v*"], "exclude": []}},
  "rules": [
    {"type": "creation"},
    {"type": "update"},
    {"type": "deletion"}
  ]
}
JSON
upsert_ruleset "release tags" "${work}/ruleset-tags.json"

# 4. Environment "release": required reviewer, deployments from v* tags only.
reviewer_id="$(gh api "users/${reviewer}" --jq .id)"
cat > "${work}/environment.json" <<JSON
{
  "wait_timer": 0,
  "prevent_self_review": ${prevent_self_review},
  "can_admins_bypass": false,
  "reviewers": [{"type": "User", "id": ${reviewer_id}}],
  "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}
}
JSON
echo "Configuring environment 'release' (reviewer ${reviewer}, id ${reviewer_id})"
api PUT "repos/${repo}/environments/release" "${work}/environment.json" >/dev/null

# Empty when the environment does not exist yet (dry run) or has no such policy.
existing_policy="$(gh api "repos/${repo}/environments/release/deployment-branch-policies" \
  --jq '.branch_policies[] | select(.name == "v*" and .type == "tag") | .id' 2>/dev/null || true)"
if [ -n "${existing_policy}" ]; then
  echo "Deployment policy 'v*' (tag) already present (id ${existing_policy})"
else
  printf '{"name":"v*","type":"tag"}\n' > "${work}/deployment-policy.json"
  echo "Adding deployment policy: tags matching v*"
  api POST "repos/${repo}/environments/release/deployment-branch-policies" "${work}/deployment-policy.json" >/dev/null
fi

# 5. Private vulnerability reporting (SECURITY.md).
echo "Enabling private vulnerability reporting"
if [ "${dry}" = true ]; then
  echo "DRY RUN: gh api -X PUT repos/${repo}/private-vulnerability-reporting"
else
  gh api -X PUT "repos/${repo}/private-vulnerability-reporting" >/dev/null
fi

# Summary as GitHub now reports it.
if [ "${dry}" != true ]; then
  echo
  gh api "repos/${repo}" --jq '"Default branch: \(.default_branch)"'
  gh api "repos/${repo}/rulesets?includes_parents=false" --jq '.[] | "Ruleset: \(.name) (\(.target), \(.enforcement))"'
  gh api "repos/${repo}/environments/release" \
    --jq '"Environment release: " + ([.protection_rules[]?.type] | join(", "))'
  gh api "repos/${repo}/environments/release/deployment-branch-policies" \
    --jq '.branch_policies[] | "  deploys from \(.type) \(.name)"'
fi
echo "Done. Check the result in https://github.com/${repo}/settings/rules and /settings/environments."
