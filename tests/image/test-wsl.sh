#!/bin/bash
# Checks of the exported and normalised .wsl file (issue #7) and devbox check in the imported
# rootfs (issues #29, #33).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/image/lib/assert.sh
. "$here/lib/assert.sh"
DOCKER=${DOCKER:-docker}
wsl=$WSL_FILE
epoch=${SOURCE_DATE_EPOCH:-0}

section "file and checksum"
if [[ ! -f $wsl ]]; then
    nok "$wsl exists (run make wsl)"
    summary "wsl"
    exit 1
fi
check "sha256 file matches" bash -c "cd '$(dirname "$wsl")' && sha256sum -c '$(basename "$wsl").sha256'"
check_match "gzip compressed" 'gzip compressed' "$(file -b "$wsl")"

section "normalised rootfs content"
report=$(python3 -I - "$wsl" "$epoch" <<'PY'
import sys, tarfile
path, epoch = sys.argv[1], int(sys.argv[2])
names, bad_mtime, named_owner = {}, [], []
with tarfile.open(path, "r:gz") as t:
    for m in t:
        n = m.name[2:] if m.name.startswith("./") else m.name
        names[n] = m
        if int(m.mtime) != epoch:
            bad_mtime.append(n)
        if m.uname or m.gname:
            named_owner.append(n)
def size(n):
    return names[n].size if n in names else -1
print("entries=%d" % len(names))
print("dockerenv=%s" % ("present" if ".dockerenv" in names else "absent"))
print("machine_id_size=%d" % size("etc/machine-id"))
print("ssh_host_keys=%d" % len([n for n in names if n.startswith("etc/ssh/ssh_host_")]))
print("resolv_conf=%s" % ("present" if "etc/resolv.conf" in names else "absent"))
print("bad_mtime=%d %s" % (len(bad_mtime), " ".join(bad_mtime[:3])))
print("named_owner=%d %s" % (len(named_owner), " ".join(named_owner[:3])))
print("root_owned_etc=%s" % ("yes" if names["etc/passwd"].uid == 0 and names["etc/passwd"].gid == 0 else "no"))
for f in ["etc/wsl.conf", "etc/wsl-distribution.conf", "usr/lib/wsl/devbox.ico", "usr/lib/wsl/devbox-oobe.sh",
          "etc/devbox-release", "usr/bin/devbox", "etc/kilo/kilo.jsonc", "usr/lib/systemd/systemd"]:
    print("has:%s=%s" % (f, "yes" if f in names else "no"))
print("firstboot_masked=%s" % (names.get("etc/systemd/system/systemd-firstboot.service") and names["etc/systemd/system/systemd-firstboot.service"].linkname or "no"))
print("tmp_entries=%d" % len([n for n in names if n.startswith("tmp/") and n != "tmp/"]))
PY
)
check_match "rootfs readable" '^entries=[0-9]{4,}' "$report"
check_match "no /.dockerenv" '^dockerenv=absent$' "$report"
check_match "empty /etc/machine-id" '^machine_id_size=0$' "$report"
check_match "no SSH host keys" '^ssh_host_keys=0$' "$report"
check_match "no container resolv.conf" '^resolv_conf=absent$' "$report"
check_match "every mtime is SOURCE_DATE_EPOCH" '^bad_mtime=0 ' "$report"
check_match "numeric owners only (tar --numeric-owner)" '^named_owner=0 ' "$report"
check_match "uid/gid 0 kept" '^root_owned_etc=yes$' "$report"
for f in etc/wsl.conf etc/wsl-distribution.conf usr/lib/wsl/devbox.ico usr/lib/wsl/devbox-oobe.sh \
    etc/devbox-release usr/bin/devbox etc/kilo/kilo.jsonc usr/lib/systemd/systemd; do
    check_match "rootfs has /$f" "^has:$f=yes$" "$report"
done
check_match "systemd-firstboot masked" '^firstboot_masked=/dev/null$' "$report"
check_match "/tmp is empty" '^tmp_entries=0$' "$report"

section "imported rootfs: wsl.conf baseline and devbox (#29, #33)"
img=img-toolbox-wsl-rootfs:${VERSION}
check "docker import of the .wsl" bash -c "$DOCKER import '$wsl' '$img' >/dev/null"
out=$($DOCKER run --rm --network none "$img" /bin/bash -c '
    set -e
    cat /etc/wsl.conf
    echo "--- check-before"
    devbox check --json || true
    echo "--- create-user"
    devbox create-user dev >/dev/null 2>&1
    echo "--- check-after"
    devbox check --json
    echo "--- release"
    devbox version
    echo "--- init"
    readlink -f /sbin/init
    echo "--- distconf"
    cat /etc/wsl-distribution.conf' 2>&1)
check_eq "imported rootfs commands succeed" 0 "$?"
conf=$(sed -n '1,/^--- check-before/p' <<<"$out")
for kv in boot:systemd=true automount:enabled=false automount:mountFsTab=false interop:enabled=false \
    interop:appendWindowsPath=false gpu:enabled=false; do
    sec=${kv%%:*}
    key=${kv#*:}
    check_match "wsl.conf [$sec] $key" "^${key}$" "$(awk -v s="[$sec]" '$0==s{f=1;next} /^\[/{f=0} f' <<<"$conf")"
done
before=$(sed -n '/^--- check-before/,/^--- create-user/p' <<<"$out" | grep '^{')
after=$(sed -n '/^--- check-after/,/^--- release/p' <<<"$out" | grep '^{')
check_eq "check before create-user: only user.default fails" '["wsl.conf:user.default"]' "$(jq -c '[.checks[] | select(.ok | not) | .name]' <<<"$before")"
check_eq "check after create-user: ok" true "$(jq -r .ok <<<"$after")"
check_eq "check after create-user: wsl.conf keys ok" 8 "$(jq '[.checks[] | select((.name | startswith("wsl.conf:")) and .ok)] | length' <<<"$after")"
check_match "release in the rootfs" "^DEVBOX_VERSION=${VERSION}$" "$out"
check_match "init is systemd" '/usr/lib/systemd/systemd' "$(sed -n '/^--- init/,/^--- distconf/p' <<<"$out")"
check_match "wsl-distribution.conf oobe command" '^command = /usr/lib/wsl/devbox-oobe.sh' "$out"
$DOCKER rmi "$img" >/dev/null 2>&1 || true

summary "wsl"
