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
bad=$(grep -vE '^(#.*|[A-Z0-9_]+_(VERSION|URL|SHA256)=[^ "'"'"']+|[A-Z0-9_]+_PGP_SIGNATURE=https://[^ "'"'"']+|[A-Z0-9_]+_PGP_FINGERPRINT=[0-9A-F]{40}|UBUNTU_CODENAME=[a-z]+|)$' "$v")
check_eq "every line follows <NAME>_VERSION|_URL|_SHA256|_PGP_SIGNATURE|_PGP_FINGERPRINT=value" "" "$bad"
while read -r name; do
    check_match "$name has a signature URL next to its key fingerprint" "^${name}_PGP_SIGNATURE=https://.+" "$(grep "^${name}_PGP_SIGNATURE=" "$v")"
    fpr=$(sed -n "s/^${name}_PGP_FINGERPRINT=//p" "$v")
    check_eq "$name public key is committed in build/keys/" yes "$([[ -s "$repo/build/keys/${fpr}.asc" ]] && echo yes || echo no)"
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
if command -v python3 >/dev/null && python3 -c 'import jsonschema' 2>/dev/null; then
    check "config-templates/devbox.json valid against schemas/devbox.schema.json" python3 -I -c "
import json, jsonschema
s = json.load(open('$repo/schemas/devbox.schema.json'))
jsonschema.Draft202012Validator.check_schema(s)
jsonschema.validate(json.load(open('$repo/config-templates/devbox.json')), s)"
fi
check "config-templates/maven/settings.xml is well-formed" python3 -I -c "import xml.etree.ElementTree as E; E.parse('$repo/config-templates/maven/settings.xml')"
section "devbox command: writes in the home directory (#58)"
lib=$repo/packages/devbox-base/root/usr/lib/devbox
check_eq "every chown in the devbox command uses -h" "" "$(grep -rnE '(^|[^a-z_])chown ' "$lib" | grep -v '^[^:]*:[0-9]*: *#' | grep -v 'chown -h' || true)"
# shellcheck disable=SC2016  # literal $ in the pattern
check_eq "no install -o <user> (writes as root) in the devbox command" "" "$(grep -rnE 'install [^#]*-o "\$(user|name)"' "$lib" || true)"

section "generated files of apply-config (#56, #65)"
tmpd=$(mktemp -d)
pylib=(python3 -I "$lib/devboxlib.py")
printf '{"network":{"egressAllow":["10.20.30.40/16","192.168.1.10","fd00:1::/64","10.20.0.0/16"]}}\n' > "$tmpd/net.json"
out=$("${pylib[@]}" egress-dropin "$tmpd/net.json")
check_eq "egress drop-in: directives (normalised, de-duplicated, loopback allowed)" \
    "[Slice]|IPAddressDeny=any|IPAddressAllow=localhost|IPAddressAllow=10.20.0.0/16|IPAddressAllow=192.168.1.10/32|IPAddressAllow=fd00:1::/64" \
    "$(grep -v '^#' <<<"$out" | grep -v '^$' | paste -sd'|')"
check_match "egress drop-in: marked untested on WSL2" 'UNTESTED on the WSL2 kernel' "$out"
if command -v systemd-analyze >/dev/null 2>&1; then
    mkdir -p "$tmpd/unit/user-1000.slice.d"
    printf '%s\n' "$out" > "$tmpd/unit/user-1000.slice.d/50-devbox-egress.conf"
    printf '[Unit]\nDescription=test\n' > "$tmpd/unit/user-1000.slice"
    check "egress drop-in: systemd-analyze verify" bash -c "SYSTEMD_UNIT_PATH='$tmpd/unit:' systemd-analyze verify --man=no '$tmpd/unit/user-1000.slice' 2>&1 | { ! grep -iE 'unknown|invalid|failed to parse'; }"
fi
printf '{}\n' > "$tmpd/empty.json"
check_eq "egress drop-in: nothing when unset" "" "$("${pylib[@]}" egress-dropin "$tmpd/empty.json")"
printf '{"network":{"egressAllow":[]}}\n' > "$tmpd/off.json"
check_eq "egress drop-in: nothing when empty" "" "$("${pylib[@]}" egress-dropin "$tmpd/off.json")"
printf '{"network":{"egressAllow":["10.0.0.0/8; rm -rf /"]}}\n' > "$tmpd/bad.json"
check_fails "egress drop-in: invalid CIDR rejected" "${pylib[@]}" egress-dropin "$tmpd/bad.json"
check_eq "egress drop-in: template default is off" "" "$("${pylib[@]}" egress-dropin "$repo/config-templates/devbox.json")"

printf '{"apt":{"mirror":{"url":"https://nexus.example.internal/repository/ubuntu/","components":["main","universe"]}}}\n' > "$tmpd/apt.json"
out=$("${pylib[@]}" apt-mirror-sources "$tmpd/apt.json" resolute /usr/share/keyrings/ubuntu-archive-keyring.gpg)
check_eq "apt mirror: deb822 sources" \
    "Types: deb|URIs: https://nexus.example.internal/repository/ubuntu/|Suites: resolute resolute-updates resolute-security|Components: main universe|Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg" \
    "$(grep -v '^#' <<<"$out" | paste -sd'|')"
check_eq "apt mirror: nothing when unset" "" "$("${pylib[@]}" apt-mirror-sources "$repo/config-templates/devbox.json" resolute x)"
printf '{"apt":{"mirror":{"url":"https://m/","keyFile":"../../etc/x.gpg"}}}\n' > "$tmpd/bad.json"
check_fails "apt mirror: keyFile outside the config folder rejected" "${pylib[@]}" apt-mirror-keyfile "$tmpd/bad.json"
printf '{"apt":{"mirror":{"url":"https://m/ x"}}}\n' > "$tmpd/bad.json"
check_fails "apt mirror: URL with a space rejected" "${pylib[@]}" apt-mirror-sources "$tmpd/bad.json" resolute x
rm -rf "$tmpd"
summary "static"
