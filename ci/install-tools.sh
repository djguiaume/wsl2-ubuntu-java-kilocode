#!/usr/bin/env bash
# Install pinned CI tools after verifying their SHA-256.
#
# Usage: ci/install-tools.sh <tool>...   (trivy syft grype gitleaks shellcheck actionlint)
#
# Versions, URLs and checksums come from ci/tools.env. Binaries go to $TOOLS_BIN
# (default: $RUNNER_TEMP/bin, or ~/.local/bin outside GitHub Actions), which is
# added to $GITHUB_PATH when running in GitHub Actions.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci/tools.env
. "${here}/tools.env"

bin_dir="${TOOLS_BIN:-${RUNNER_TEMP:-${HOME}/.local}/bin}"
mkdir -p "${bin_dir}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

[ "$#" -gt 0 ] || { echo "usage: $0 <tool>..." >&2; exit 2; }

for tool in "$@"; do
  key="$(printf '%s' "${tool}" | tr '[:lower:]' '[:upper:]')"
  url_var="${key}_URL"; sha_var="${key}_SHA256"; ver_var="${key}_VERSION"
  url="${!url_var:-}"; sha="${!sha_var:-}"; ver="${!ver_var:-}"
  if [ -z "${url}" ] || [ -z "${sha}" ]; then
    echo "error: ${tool} is not pinned in ci/tools.env" >&2
    exit 1
  fi
  archive="${work}/${url##*/}"
  echo "Installing ${tool} ${ver}"
  curl -fsSL --retry 5 --retry-delay 3 -o "${archive}" "${url}"
  echo "${sha}  ${archive}" | sha256sum --check --strict --quiet
  mkdir -p "${work}/${tool}"
  case "${archive}" in
    *.tar.gz) tar -xzf "${archive}" -C "${work}/${tool}" ;;
    *.tar.xz) tar -xJf "${archive}" -C "${work}/${tool}" ;;
    *) echo "error: unknown archive type ${archive}" >&2; exit 1 ;;
  esac
  found="$(find "${work}/${tool}" -type f -name "${tool}" -print -quit)"
  [ -n "${found}" ] || { echo "error: ${tool} binary not found in archive" >&2; exit 1; }
  install -m 0755 "${found}" "${bin_dir}/${tool}"
done

if [ -n "${GITHUB_PATH:-}" ]; then
  echo "${bin_dir}" >> "${GITHUB_PATH}"
fi
echo "Tools installed in ${bin_dir}"
