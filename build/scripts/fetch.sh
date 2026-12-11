#!/bin/bash
# Download pinned artifacts listed in build/versions.env and verify them:
#   1. SHA-256 against <NAME>_SHA256 (always);
#   2. publisher OpenPGP signature, when <NAME>_PGP_FINGERPRINT is set: the detached signature
#      <NAME>_PGP_SIGNATURE is downloaded, the public key is read from the repository
#      (build/keys/<FINGERPRINT>.asc, directory given by $PGP_KEYS_DIR, no keyserver), and the
#      build fails unless gpg reports a good signature made by exactly that primary key. Verification uses gpgv with a throw-away keyring (no user keyring, no trust db, no agent).
# Usage: fetch.sh <versions.env> <cache-dir> NAME...   (NAME e.g. TEMURIN21, MAVEN, KILO)
# Prints nothing on success except progress; exits non-zero on any download, checksum or
# signature error. Honours https_proxy and an optional extra CA file in $BUILD_CA_FILE
# (build-time only). Requires curl, sha256sum and, for signed artifacts, gpg.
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

# optional_value KEY: like value, but prints nothing (and succeeds) when KEY is absent.
optional_value() {
    local line
    line=$(grep -E "^$1=" "$versions" | tail -n1) || return 0
    printf '%s\n' "${line#*=}"
}

gnupg_home=""
cleanup() {
    if [[ -n "$gnupg_home" ]]; then
        rm -rf "$gnupg_home"
    fi
}
trap cleanup EXIT

# pgp_key FINGERPRINT: path of the public key committed in the repository. The file content is
# not trusted on its own: verify_signature checks the signer's primary key fingerprint.
pgp_key() {
    local fpr=$1 file
    file="${PGP_KEYS_DIR:-$(dirname "$versions")/keys}/${fpr}.asc"
    [[ -s "$file" ]] || { echo "fetch: OpenPGP key file ${file} is missing" >&2; return 1; }
    printf '%s\n' "$file"
}

# verify_signature NAME FILE: check the detached publisher signature of FILE when NAME has a
# pinned key fingerprint. Fails unless the signature is good and its primary key is the pinned one.
verify_signature() {
    local name=$1 file=$2 fpr sig_url sig key status signer
    fpr=$(optional_value "${name}_PGP_FINGERPRINT")
    if [[ -z "$fpr" ]]; then
        echo "fetch: ${name} has no publisher signature pinned (SHA-256 only)"
        return 0
    fi
    [[ "$fpr" =~ ^[0-9A-F]{40}$ ]] || { echo "fetch: ${name}_PGP_FINGERPRINT is not a 40-digit upper-case fingerprint" >&2; return 1; }
    sig_url=$(value "${name}_PGP_SIGNATURE")
    if ! command -v gpgv >/dev/null || ! command -v gpg >/dev/null; then
        echo "fetch: gpg and gpgv are required to verify ${name}" >&2
        return 1
    fi
    if [[ -z "$gnupg_home" ]]; then
        gnupg_home=$(mktemp -d)
        chmod 700 "$gnupg_home"
    fi
    sig="${file}.sig"
    curl "${curl_opts[@]}" --output "$sig.part" "$sig_url"
    mv "$sig.part" "$sig"
    key=$(pgp_key "$fpr")
    # gpgv checks against a plain keyring: no import, no trust database, no gpg-agent.
    gpg --batch --yes --dearmor --output "$gnupg_home/${fpr}.gpg" "$key" \
        || { echo "fetch: cannot read the OpenPGP key ${fpr} for ${name}" >&2; return 1; }
    status=$(gpgv --keyring "$gnupg_home/${fpr}.gpg" --status-fd 1 "$sig" "$file" 2>/dev/null) || true
    # [GNUPG:] VALIDSIG <signing key fpr> <date> <ts> <expire> <ver> <rsv> <algo> <hash> <class> <primary key fpr>
    signer=$(awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" { print $NF }' <<<"$status")
    if ! grep -q '^\[GNUPG:\] GOODSIG ' <<<"$status" || [[ "$signer" != "$fpr" ]] \
        || grep -qE '^\[GNUPG:\] (BADSIG|ERRSIG|EXPKEYSIG|REVKEYSIG|EXPSIG) ' <<<"$status"; then
        echo "fetch: OpenPGP signature check FAILED for ${name}: expected a good signature by ${fpr}, got signer '${signer:-none}'" >&2
        printf '%s\n' "$status" >&2
        return 1
    fi
    echo "fetch: ${name} signature OK (OpenPGP key ${fpr})"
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
    # The signature is checked on every run, also for a cached file (errexit stops the build).
    verify_signature "$name" "$dest"
    ln -sfn "$dest" "$cache/${name}"
done
