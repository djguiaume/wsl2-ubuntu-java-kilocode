#!/bin/bash
# Normalise a `docker export` stream of the toolbox-wsl container into a reproducible .wsl file
# (issue #7). Runs inside a throw-away container as root (needs no privileges on the host).
# Usage: docker export <cid> | normalise-rootfs.sh <out.wsl>
# Env:   SOURCE_DATE_EPOCH  fixed mtime of every entry (default 0)
#        OUT_UID / OUT_GID   owner of the output files on the host bind mount
set -euo pipefail
out=$1
epoch=${SOURCE_DATE_EPOCH:-0}
rootfs=$(mktemp -d /var/tmp/rootfs.XXXXXX)

tar -x -p --numeric-owner --xattrs --xattrs-include='security.capability' -f - -C "$rootfs"
cd "$rootfs"

# Container artefacts.
rm -f .dockerenv .containerenv
rm -f etc/resolv.conf etc/hostname
printf '127.0.0.1\tlocalhost\n::1\tlocalhost ip6-localhost ip6-loopback\n' > etc/hosts
chmod 0644 etc/hosts
# Machine identity and host keys.
: > etc/machine-id
rm -f etc/ssh/ssh_host_* var/lib/systemd/random-seed
# Logs, caches, temporary files, shell history.
rm -rf tmp/* var/tmp/* var/cache/apt/*.bin var/lib/apt/lists/* root/.bash_history root/.cache \
    root/.local root/.config root/.wget-hsts
find var/log -type f -exec truncate -s 0 {} +
for d in dev proc sys run; do
    mkdir -p "$d"
    find "$d" -mindepth 1 -delete 2>/dev/null || true
done
chmod 1777 tmp var/tmp

[[ ! -e .dockerenv ]] || { echo "normalise: /.dockerenv still present" >&2; exit 1; }
[[ ! -s etc/machine-id ]] || { echo "normalise: machine-id not empty" >&2; exit 1; }

tmpout=$(mktemp "$(dirname "$out")/.wsl.XXXXXX")
tar --numeric-owner --sort=name --mtime="@${epoch}" --format=pax \
    --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
    --xattrs --xattrs-include='security.capability' \
    -cf - . | gzip -n -6 > "$tmpout"
chmod 0644 "$tmpout"
mv -f "$tmpout" "$out"
(cd "$(dirname "$out")" && sha256sum "$(basename "$out")" > "$(basename "$out").sha256")
if [[ -n ${OUT_UID:-} ]]; then
    chown "${OUT_UID}:${OUT_GID:-$OUT_UID}" "$out" "$out.sha256"
fi
cd /
rm -rf "$rootfs"
echo "normalise: $out $(du -h "$out" | cut -f1)"
