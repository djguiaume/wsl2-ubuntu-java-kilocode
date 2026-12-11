#!/bin/bash
# Download pinned artifacts listed in build/versions.env and verify their SHA-256.
# Usage: fetch.sh <versions.env> <cache-dir> NAME...   (NAME e.g. TEMURIN21, MAVEN, KILO)
# Prints nothing on success except progress; exits non-zero on any download or checksum error.
# Honours https_proxy and an optional extra CA file in $BUILD_CA_FILE (build-time only).
set -euo pipefail

versions=$1 cache=$2
shift 2
mkdir -p "$cache"

curl_opts=(--fail --location --silent --show-error --retry 5 --retry-delay 3 --connect-timeout 30)
if [[ -n "${BUILD_CA_FILE:-}" && -s "${BUILD_CA_FILE}" ]]; then
    curl_opts+=(--cacert "$BUILD_CA_FILE")
fi

value() {
    local key=$1 line
    line=$(grep -E "^${key}=" "$versions" | tail -n1) || { echo "fetch: ${key} missing in ${versions}" >&2; return 1; }
    printf '%s\n' "${line#*=}"
}

for name in "$@"; do
    url=$(value "${name}_URL")
    sha=$(value "${name}_SHA256")
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { echo "fetch: ${name}_SHA256 is not a SHA-256" >&2; exit 1; }
    dest="$cache/${name}-${sha}"
    if [[ -f "$dest" ]] && echo "${sha}  ${dest}" | sha256sum --check --status; then
        echo "fetch: ${name} cached"
    else
        echo "fetch: ${name} <- ${url}"
        rm -f "$dest.part"
        curl "${curl_opts[@]}" --output "$dest.part" "$url"
        if ! echo "${sha}  ${dest}.part" | sha256sum --check --status; then
            echo "fetch: SHA-256 mismatch for ${name}: expected ${sha}, got $(sha256sum "$dest.part" | cut -d' ' -f1)" >&2
            rm -f "$dest.part"
            exit 1
        fi
        mv "$dest.part" "$dest"
    fi
    ln -sfn "$dest" "$cache/${name}"
done
