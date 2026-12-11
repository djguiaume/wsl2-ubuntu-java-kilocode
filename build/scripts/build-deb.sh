#!/bin/bash
# Build one devbox-* Debian package with dpkg-deb only (issue #39).
# Usage: build-deb.sh <package-src-dir> <out-dir> <version> <versions.env> [extra-tree-dir...]
#   package-src-dir  packages/<name> with DEBIAN/ (control, maintainer scripts) and root/
#   extra-tree-dir   additional trees merged into the package root (e.g. staged JDKs)
# Files under etc/ become conffiles. Timestamps are clamped to SOURCE_DATE_EPOCH.
set -euo pipefail

src=$1 out=$2 version=$3 versions=$4
# Semver pre-release "1.3.0-rc.1" -> Debian "1.3.0~rc.1" so that it sorts before "1.3.0".
version=${version/-/\~}
shift 4
name=$(basename "$src")
epoch=${SOURCE_DATE_EPOCH:-0}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$work/$name

mkdir -p "$root/DEBIAN" "$out"
cp -a "$src/root/." "$root/"
for extra in "$@"; do
    cp -a "$extra/." "$root/"
done

# control: @VERSION@ and @<NAME>_VERSION@ from versions.env
sed_args=(-e "s|@VERSION@|${version}|g")
while IFS='=' read -r k v; do
    [[ $k =~ ^[A-Z0-9_]+_VERSION$ ]] && sed_args+=(-e "s|@${k}@|${v}|g")
done < <(grep -E '^[A-Z0-9_]+=' "$versions")
sed "${sed_args[@]}" "$src/DEBIAN/control" > "$root/DEBIAN/control"
if grep -q '@[A-Z0-9_]*@' "$root/DEBIAN/control"; then
    echo "build-deb: unresolved placeholder in $name control" >&2
    exit 1
fi
echo "Installed-Size: $(du -sk --exclude=DEBIAN "$root" | cut -f1)" >> "$root/DEBIAN/control"
for s in preinst postinst prerm postrm; do
    if [[ -f $src/DEBIAN/$s ]]; then
        install -m 0755 "$src/DEBIAN/$s" "$root/DEBIAN/$s"
    fi
done
if [[ -d $root/etc ]]; then
    (cd "$root" && find etc -type f | sort | sed 's|^|/|') > "$root/DEBIAN/conffiles"
    [[ -s $root/DEBIAN/conffiles ]] || rm -f "$root/DEBIAN/conffiles"
fi
(cd "$root" && find . -path ./DEBIAN -prune -o -type f -print0 | sort -z | xargs -0 -r md5sum |
    sed 's|  \./|  |') > "$root/DEBIAN/md5sums"

# Normalise permissions and timestamps.
find "$root" -type d -exec chmod 0755 {} +
find "$root" -type f -perm /111 -exec chmod 0755 {} +
find "$root" -type f ! -perm /111 -exec chmod 0644 {} +
find "$root" -exec touch -h -d "@${epoch}" {} +

arch=$(sed -n 's/^Architecture: //p' "$root/DEBIAN/control")
deb="$out/${name}_${version}_${arch}.deb"
SOURCE_DATE_EPOCH=$epoch dpkg-deb --root-owner-group -Zzstd -z9 --build "$root" "$deb" >/dev/null
echo "build-deb: $deb ($(du -h "$deb" | cut -f1))"
