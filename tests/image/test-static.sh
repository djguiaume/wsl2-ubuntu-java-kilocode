#!/bin/bash
# Static checks of the build inputs (no Docker needed).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=${REPO:-$(cd "$here/../.." && pwd)}
# shellcheck source=tests/image/lib/assert.sh
. "$here/lib/assert.sh"
v=$repo/build/versions.env

section "build/versions.env pins (#6, #8, #34)"
digest=$(sed -n 's/^BASE_IMAGE_SHA256=//p' "$v")
check_match "base image digest is a SHA-256" '^[0-9a-f]{64}$' "$digest"
check "Containerfile FROM ubuntu:26.04 pinned by the same digest" \
    grep -qx "FROM ubuntu:26.04@sha256:$digest AS base" "$repo/build/Containerfile"
check_eq "only one FROM with a registry image" 1 "$(grep -cE '^FROM [a-z].*@sha256:' "$repo/build/Containerfile")"
bad=$(grep -vE '^(#.*|[A-Z0-9_]+_(VERSION|URL|SHA256)=[^ "'"'"']+|[A-Z0-9_]+_PGP_SIGNATURE=https://[^ "'"'"']+|[A-Z0-9_]+_PGP_FINGERPRINT=[0-9A-F]{40}|PGP_KEYSERVER=https://[^ "'"'"']+|UBUNTU_CODENAME=[a-z]+|)$' "$v")
check_eq "every line follows <NAME>_VERSION|_URL|_SHA256|_PGP_SIGNATURE|_PGP_FINGERPRINT=value" "" "$bad"
while read -r name; do
    check_match "$name has a signature URL next to its key fingerprint" "^${name}_PGP_SIGNATURE=https://.+" "$(grep "^${name}_PGP_SIGNATURE=" "$v")"
done < <(sed -n 's/^\([A-Z0-9_]*\)_PGP_FINGERPRINT=.*/\1/p' "$v")
for name in TEMURIN8 TEMURIN17 TEMURIN21 MAVEN; do
    check_match "$name publisher signature is verified (#62)" "^${name}_PGP_FINGERPRINT=[0-9A-F]{40}$" "$(grep "^${name}_PGP_FINGERPRINT=" "$v")"
done
while read -r name; do
    [[ $name == APT_SNAPSHOT ]] && continue
    check_match "$name has a VERSION" "^${name}_VERSION=.+" "$(grep "^${name}_VERSION=" "$v")"
    check_match "$name has a SHA-256" "^${name}_SHA256=[0-9a-f]{64}$" "$(grep "^${name}_SHA256=" "$v")"
done < <(sed -n 's/^\([A-Z0-9_]*\)_URL=.*/\1/p' "$v")
check_match "Maven is 3.9.x" '^MAVEN_VERSION=3\.9\.[0-9]+$' "$(grep ^MAVEN_VERSION= "$v")"
check_eq "VERSION is semver" 1 "$(grep -cE '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' "$repo/VERSION")"
check_eq "no Gradle in build inputs" "" "$(grep -ril --exclude='*.md' gradle "$repo/build" "$repo/packages" 2>/dev/null | grep -v stage.sh)"

section "baselines"
check "devbox wsl.conf baseline has the contract keys" bash -c "
    f='$repo/packages/devbox-base/root/usr/share/devbox/wsl.conf'
    for kv in systemd=true enabled=false mountFsTab=false appendWindowsPath=false; do grep -qx \"\$kv\" \"\$f\" || exit 1; done
    for s in boot automount interop gpu user; do grep -qx \"\\[\$s\\]\" \"\$f\" || exit 1; done"
if command -v python3 >/dev/null && python3 -c 'import jsonschema' 2>/dev/null; then
    check "config-templates/kilo/kilo.jsonc valid against schemas/kilo.schema.json" python3 -I -c "
import json, sys, jsonschema
sys.path.insert(0, '$repo/packages/devbox-base/root/usr/lib/devbox')
import devboxlib
s = json.load(open('$repo/schemas/kilo.schema.json'))
jsonschema.Draft202012Validator.check_schema(s)
jsonschema.validate(devboxlib.load_jsonc('$repo/config-templates/kilo/kilo.jsonc'), s)"
fi
check "config-templates/maven/settings.xml is well-formed" python3 -I -c "import xml.etree.ElementTree as E; E.parse('$repo/config-templates/maven/settings.xml')"
summary "static"
