#!/bin/bash
# Image tests (make test). Needs Docker; no Windows.
#   1. static checks of the repository (pins, Containerfile)
#   2. toolbox-oci offline (--network none): JDKs, Maven, Kilo, devbox commands, IDE staging;
#      symbolic links planted in the home directory before apply-config (fresh container)
#   3. toolbox-oci with network: toolchains sample projects (Maven downloads plugins)
#   4. the exported .wsl rootfs: normalisation, wsl.conf, devbox check in the imported rootfs
# Env (set by the Makefile): VERSION OCI_IMAGE WSL_FILE BASE_IMAGE SOURCE_DATE_EPOCH
#   TEST_CA (PEM of a TLS-intercepting proxy), TEST_PROXY, TEST_NETWORK, SKIP_NETWORK_TESTS=1
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
DOCKER=${DOCKER:-docker}
export VERSION=${VERSION:-$(cat "$repo/VERSION")}
export OCI_IMAGE=${OCI_IMAGE:-toolbox-oci:$VERSION}
export WSL_FILE=${WSL_FILE:-dist/toolbox-wsl-$VERSION.wsl}
[[ $WSL_FILE == /* ]] || WSL_FILE=$repo/$WSL_FILE
export REPO=$repo DOCKER
rc=0

pin() { sed -n "s/^$1=//p" "$repo/build/versions.env"; }

echo "### static checks"
"$here/test-static.sh" || rc=1

echo "### toolbox-oci offline: $OCI_IMAGE"
if $DOCKER image inspect "$OCI_IMAGE" >/dev/null 2>&1; then
    $DOCKER run --rm --network none \
        -e EXPECT_VERSION="$VERSION" -e EXPECT_KILO_VERSION="$(pin KILO_VERSION)" \
        -e EXPECT_MAVEN_VERSION="$(pin MAVEN_VERSION)" \
        -v "$here:/tests:ro" -v "$repo/config-templates:/config-templates:ro" \
        "$OCI_IMAGE" /tests/in-container/oci-offline.sh || rc=1
    echo "### toolbox-oci offline: symbolic links in the home directory (#58)"
    $DOCKER run --rm --network none \
        -v "$here:/tests:ro" -v "$repo/config-templates:/config-templates:ro" \
        "$OCI_IMAGE" /tests/in-container/home-symlinks.sh || rc=1
else
    echo "FAIL: image $OCI_IMAGE not found (run make oci)"
    rc=1
fi

if [[ ${SKIP_NETWORK_TESTS:-0} != 1 ]]; then
    echo "### toolbox-oci with network: Maven toolchains samples"
    net_args=()
    [[ -n ${TEST_NETWORK:-} ]] && net_args+=(--network "$TEST_NETWORK")
    [[ -n ${TEST_CA:-} ]] && net_args+=(-v "$TEST_CA:/test-ca.crt:ro")
    [[ -n ${TEST_PROXY:-} ]] && net_args+=(-e TEST_PROXY="$TEST_PROXY")
    [[ -n ${TEST_MIRROR:-} ]] && net_args+=(-e TEST_MIRROR="$TEST_MIRROR")
    $DOCKER run --rm "${net_args[@]}" \
        -v "$here:/tests:ro" -v "$repo/config-templates:/config-templates:ro" \
        "$OCI_IMAGE" /tests/in-container/maven-toolchains.sh || rc=1
fi

echo "### toolbox-wsl rootfs: $WSL_FILE"
"$here/test-wsl.sh" || rc=1

if [[ $rc -eq 0 ]]; then echo "### ALL IMAGE TESTS PASSED"; else echo "### IMAGE TESTS FAILED"; fi
exit $rc
