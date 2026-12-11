#!/bin/bash
# Extract the verified downloads into package trees.
# Usage: stage.sh <download-cache> <staging-dir>
#   <staging>/java  -> usr/lib/jvm/temurin-{8,17,21}, opt/maven, usr/bin/mvn
#   <staging>/kilo  -> opt/kilo, usr/bin/kilo
#   <staging>/node  -> opt/node, usr/bin/{node,npm,npx}, opt/node/etc/npmrc -> /etc/npmrc
set -euo pipefail
dl=$1 st=$2
rm -rf "$st"
mkdir -p "$st/java/usr/lib/jvm" "$st/java/opt/maven" "$st/java/usr/bin" "$st/kilo/opt/kilo" "$st/kilo/usr/bin"

for v in 8 17 21; do
    dest=$st/java/usr/lib/jvm/temurin-$v
    mkdir -p "$dest"
    tar -xzf "$dl/TEMURIN$v" -C "$dest" --strip-components=1 --no-same-owner
    "$dest/bin/java" -version 2>&1 | head -n1
done

tar -xzf "$dl/MAVEN" -C "$st/java/opt/maven" --strip-components=1 --no-same-owner
# Global settings and toolchains live in /etc/maven (managed by devbox apply-config / devbox-java).
mv "$st/java/opt/maven/conf/settings.xml" "$st/java/opt/maven/conf/settings.xml.dist"
if [[ -e $st/java/opt/maven/conf/toolchains.xml ]]; then
    mv "$st/java/opt/maven/conf/toolchains.xml" "$st/java/opt/maven/conf/toolchains.xml.dist"
fi
ln -s /etc/maven/settings.xml "$st/java/opt/maven/conf/settings.xml"
ln -s /etc/maven/toolchains.xml "$st/java/opt/maven/conf/toolchains.xml"
ln -s /opt/maven/bin/mvn "$st/java/usr/bin/mvn"
ln -s /opt/maven/bin/mvnDebug "$st/java/usr/bin/mvnDebug"
# No Gradle anywhere (architecture rule).
if [[ -n $(find "$st" -iname 'gradle*' -print -quit) ]]; then
    echo "stage: Gradle found in the staged tree" >&2
    exit 1
fi

tar -xzf "$dl/KILO" -C "$st/kilo/opt/kilo" --no-same-owner
[[ -x $st/kilo/opt/kilo/kilo ]] || { echo "stage: kilo binary missing from the release archive" >&2; exit 1; }
ln -s /opt/kilo/kilo "$st/kilo/usr/bin/kilo"
ln -s /opt/kilo/kilo "$st/kilo/usr/bin/kilocode"
echo "stage: kilo $("$st/kilo/opt/kilo/kilo" --version)"

mkdir -p "$st/node/opt/node" "$st/node/usr/bin"
tar -xzf "$dl/NODE" -C "$st/node/opt/node" --strip-components=1 --no-same-owner
[[ -x $st/node/opt/node/bin/node ]] || { echo "stage: node binary missing from the release archive" >&2; exit 1; }
# Headers, man pages and docs are not needed at run time; corepack (if any) would download
# package managers at run time, which the toolbox never does.
rm -rf "$st/node/opt/node/include" "$st/node/opt/node/share/doc" "$st/node/opt/node/lib/node_modules/corepack" \
    "$st/node/opt/node/bin/corepack"
# npm reads its global config from <prefix>/etc/npmrc: managed as /etc/npmrc by devbox apply-config.
mkdir -p "$st/node/opt/node/etc"
ln -s /etc/npmrc "$st/node/opt/node/etc/npmrc"
for c in node npm npx; do
    ln -s "/opt/node/bin/$c" "$st/node/usr/bin/$c"
done
# (node itself needs libstdc++, which the fetch stage does not have: checked by the image tests)
echo "stage: node staged in $st/node/opt/node"
