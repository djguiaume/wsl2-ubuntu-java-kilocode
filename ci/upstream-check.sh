#!/usr/bin/env bash
# Report new upstream releases of the versions pinned in build/versions.env and ci/tools.env
# (audit M7: pins are not updated automatically). Read-only: it never changes a pin.
#
# Usage: ci/upstream-check.sh [versions.env] [tools.env] > report.md
#   defaults: build/versions.env ci/tools.env
#
# Sources:
#   TEMURIN<N>         Adoptium API, latest GA release of feature version N (linux x64 hotspot JDK)
#   MAVEN              Maven Central metadata of org.apache.maven:apache-maven (newest 3.9.x,
#                      plus the newest version of any line for information)
#   KILO and every     latest GitHub release of the repository in <NAME>_URL
#   tool in tools.env  (github.com/<owner>/<repo>/releases/download/...), through `gh api`
#   PESTER, PSSCRIPTANALYZER  PowerShell Gallery, latest version
#   APT_SNAPSHOT       age of the pinned Ubuntu snapshot (refresh due after 30 days)
#
# Writes updates=<n> and errors=<n> to $GITHUB_OUTPUT when set. Exit status: 0 when the report was
# written (whatever it says), 1 on a usage error. Requires curl, jq and gh (GH_TOKEN in CI).
set -euo pipefail

versions="${1:-build/versions.env}"
tools="${2:-ci/tools.env}"
[ -r "${versions}" ] && [ -r "${tools}" ] || { echo "usage: $0 [versions.env] [tools.env]" >&2; exit 1; }
for cmd in curl jq gh; do
  command -v "${cmd}" >/dev/null || { echo "error: ${cmd} is required" >&2; exit 1; }
done

curl_opts=(--fail --location --silent --show-error --retry 3 --retry-delay 5 --connect-timeout 20 --max-time 60)
snapshot_max_age_days=30

rows=()
updates=0
errors=0

# get FILE KEY: value of KEY=value in FILE (empty when absent).
get() { sed -n "s/^$2=//p" "$1" | tail -n 1; }

# newer A B: true when version B sorts after version A.
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$2" ]; }

# row NAME PINNED LATEST [NOTE]
row() {
  local name="$1" pinned="$2" latest="$3" note="${4:-}" status
  if [ -z "${latest}" ]; then
    status="lookup failed"; errors=$((errors + 1))
  elif newer "${pinned}" "${latest}"; then
    status="**update available**"; updates=$((updates + 1))
  else
    status="up to date"
  fi
  rows+=("| ${name} | \`${pinned}\` | \`${latest:-?}\` | ${status} | ${note} |")
}

# github_latest URL: tag of the latest release of the GitHub repository in URL, without a leading v.
github_latest() {
  local repo tag
  repo="$(sed -n 's#^https://github\.com/\([^/]*/[^/]*\)/releases/download/.*#\1#p' <<<"$1")"
  [ -n "${repo}" ] || return 0
  tag="$(gh api "repos/${repo}/releases/latest" --jq .tag_name 2>/dev/null)" || { echo "warning: GitHub lookup failed for ${repo}" >&2; return 0; }
  printf '%s\n' "${tag#v}"
}

github_repo() { sed -n 's#^https://github\.com/\([^/]*/[^/]*\)/releases/download/.*#\1#p' <<<"$1"; }

# --- Temurin (Adoptium API) ---------------------------------------------------------------
mapfile -t keys < <(sed -n 's/^\(TEMURIN[0-9]*\)_VERSION=.*/\1/p' "${versions}")
for key in "${keys[@]}"; do
  feature="${key#TEMURIN}"
  pinned="$(get "${versions}" "${key}_VERSION")"
  latest="$(curl "${curl_opts[@]}" "https://api.adoptium.net/v3/assets/latest/${feature}/hotspot?architecture=x64&image_type=jdk&os=linux&vendor=eclipse" \
            | jq -r '.[0].release_name // empty' 2>/dev/null || true)"
  latest="${latest#jdk}"; latest="${latest#-}"   # jdk8u514-b01 -> 8u514-b01, jdk-21.0.5+11 -> 21.0.5+11
  row "Temurin ${feature} (\`${key}\`)" "${pinned}" "${latest}" "[Adoptium](https://adoptium.net/temurin/releases/?version=${feature})"
done

# --- Maven (Maven Central metadata) -------------------------------------------------------
pinned="$(get "${versions}" MAVEN_VERSION)"
if [ -n "${pinned}" ]; then
  meta="$(curl "${curl_opts[@]}" https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/maven-metadata.xml || true)"
  all="$(sed -n 's#.*<version>\([^<]*\)</version>.*#\1#p' <<<"${meta}")"
  line="${pinned%.*}"   # 3.9
  latest="$(grep -E "^${line//./\\.}\.[0-9]+$" <<<"${all}" | sort -V | tail -n 1 || true)"
  newest="$(grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' <<<"${all}" | sort -V | tail -n 1 || true)"
  note="newest ${line}.x on Maven Central"
  if [ -n "${newest}" ] && [ "${newest}" != "${latest}" ]; then
    note="${note}; newest release of any line: \`${newest}\` (a new line needs a MINOR or MAJOR toolbox release)"
  fi
  row "Maven (\`MAVEN\`)" "${pinned}" "${latest}" "${note}"
fi

# --- Kilo CLI and other GitHub-released binaries of versions.env --------------------------
mapfile -t keys < <(sed -n 's/^\([A-Z0-9_]*\)_URL=https:\/\/github\.com\/.*/\1/p' "${versions}")
for key in "${keys[@]}"; do
  case "${key}" in TEMURIN*) continue ;; esac
  url="$(get "${versions}" "${key}_URL")"
  row "\`${key}\` ($(github_repo "${url}"))" "$(get "${versions}" "${key}_VERSION")" "$(github_latest "${url}")" \
    "[releases](https://github.com/$(github_repo "${url}")/releases)"
done

# --- CI tools (GitHub releases) -----------------------------------------------------------
mapfile -t keys < <(sed -n 's/^\([A-Z0-9_]*\)_URL=https:\/\/github\.com\/.*/\1/p' "${tools}")
for key in "${keys[@]}"; do
  url="$(get "${tools}" "${key}_URL")"
  row "\`${key}\` ($(github_repo "${url}"), CI tool)" "$(get "${tools}" "${key}_VERSION")" "$(github_latest "${url}")" \
    "[releases](https://github.com/$(github_repo "${url}")/releases)"
done

# --- PowerShell modules (PowerShell Gallery) ----------------------------------------------
for pair in PESTER:Pester PSSCRIPTANALYZER:PSScriptAnalyzer; do
  key="${pair%%:*}"; module="${pair#*:}"
  pinned="$(get "${tools}" "${key}_VERSION")"
  [ -n "${pinned}" ] || continue
  latest="$(curl "${curl_opts[@]}" "https://www.powershellgallery.com/api/v2/Packages()?\$filter=Id%20eq%20'${module}'%20and%20IsLatestVersion%20eq%20true" \
            | sed -n 's#.*<d:Version>\([^<]*\)</d:Version>.*#\1#p' | head -n 1 || true)"
  row "${module} (\`${key}\`, CI)" "${pinned}" "${latest}" "[PowerShell Gallery](https://www.powershellgallery.com/packages/${module})"
done

# --- Ubuntu apt snapshot age --------------------------------------------------------------
snapshot="$(get "${versions}" APT_SNAPSHOT_VERSION)"
if [[ "${snapshot}" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})T ]]; then
  snap_epoch="$(date -u -d "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}" +%s)"
  age=$(( ($(date -u +%s) - snap_epoch) / 86400 ))
  if [ "${age}" -gt "${snapshot_max_age_days}" ]; then
    status="**refresh due** (${age} days old)"; updates=$((updates + 1))
  else
    status="up to date (${age} days old)"
  fi
  rows+=("| Ubuntu apt snapshot (\`APT_SNAPSHOT\`) | \`${snapshot}\` | today's snapshot | ${status} | security updates reach the image only through a newer snapshot |")
fi

cat <<MD
## Upstream releases of the pinned versions

Checked $(date -u +%Y-%m-%dT%H:%MZ) against \`build/versions.env\` and \`ci/tools.env\`.
Updates available: **${updates}**. Lookups failed: ${errors}.

| Component | Pinned | Latest upstream | Status | Notes |
|-----------|--------|-----------------|--------|-------|
MD
printf '%s\n' "${rows[@]}"
cat <<'MD'

To update a pin, open a pull request that changes the version, URL and SHA-256 together (and the
publisher key fingerprint when the signer changed), with the evidence asked for in the pull request
template, and bump `VERSION`. GitHub Actions are updated by Dependabot. The base image digest is
not checked here: refresh it together with the apt snapshot.
MD

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  { echo "updates=${updates}"; echo "errors=${errors}"; } >> "${GITHUB_OUTPUT}"
fi
exit 0
