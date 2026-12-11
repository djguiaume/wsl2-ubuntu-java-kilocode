#!/usr/bin/env bash
# Add files (e.g. the cosign *.sigstore.json bundles) to the top folder of the
# install bundle zip and list them in its SHA256SUMS, as described in
# docs/architecture.md ("added by the release workflow").
#
# Usage: ci/bundle-add-files.sh <devbox-bundle-X.zip> <file>...
set -euo pipefail

zip="$(realpath "${1:?usage: $0 <bundle.zip> <file>...}")"; shift
[ "$#" -gt 0 ] || { echo "usage: $0 <bundle.zip> <file>..." >&2; exit 2; }

top="$(unzip -Z1 "${zip}" | awk -F/ 'NR == 1 { print $1 }')"
case "${top}" in
  devbox-bundle-*) ;;
  *) echo "error: unexpected top folder '${top}' in ${zip}" >&2; exit 1 ;;
esac

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir -p "${work}/${top}"

if grep -qx "${top}/SHA256SUMS" < <(unzip -Z1 "${zip}"); then
  unzip -q -o "${zip}" "${top}/SHA256SUMS" -d "${work}"
else
  : > "${work}/${top}/SHA256SUMS"
fi

entries=("${top}/SHA256SUMS")
for f in "$@"; do
  name="$(basename "${f}")"
  entries+=("${top}/${name}")
  cp "${f}" "${work}/${top}/${name}"
  # replace any previous line for that file, keep the sha256sum format
  grep -v -E "^[0-9a-f]{64}[[:space:]]+\*?(\./)?${name//./\\.}\$" "${work}/${top}/SHA256SUMS" > "${work}/sums" || true
  ( cd "${work}/${top}" && sha256sum "${name}" ) >> "${work}/sums"
  mv "${work}/sums" "${work}/${top}/SHA256SUMS"
done

( cd "${work}" && zip -q -X "${zip}" "${entries[@]}" )
unzip -l "${zip}" | tail -n 5
