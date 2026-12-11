#!/bin/bash
# Build-time apt helper.
#   apt.sh setup <versions.env>   point apt at the pinned snapshot (keeps a copy of the stock sources)
#   apt.sh install PKG...          install packages without recommends, then remove caches and lists
#   apt.sh finalize                restore the stock Ubuntu sources and remove build-only apt config
# APT_BASE_URL (default http://snapshot.ubuntu.com/ubuntu) selects the snapshot host and scheme:
# apt verifies the signed Release files, so plain http is fine; https needs a CA bundle, which the
# base image does not have before ca-certificates is installed (use BUILD_CA_FILE for a proxy CA).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

sources=/etc/apt/sources.list.d/ubuntu.sources
stock=/usr/share/devbox-build/ubuntu.sources.stock

apt_opts=(-o Dpkg::Use-Pty=0 -o APT::Install-Recommends=false -o Acquire::Retries=5)
if [[ -n "${BUILD_CA_FILE:-}" && -s "${BUILD_CA_FILE}" ]]; then
    apt_opts+=(-o "Acquire::https::CaInfo=${BUILD_CA_FILE}")
fi
if [[ -n "${https_proxy:-}" ]]; then
    apt_opts+=(-o "Acquire::https::Proxy=${https_proxy}")
fi
if [[ -n "${http_proxy:-}" ]]; then
    apt_opts+=(-o "Acquire::http::Proxy=${http_proxy}")
fi

case "${1:-}" in
setup)
    versions=$2
    snapshot=$(grep -E '^APT_SNAPSHOT_VERSION=' "$versions" | cut -d= -f2)
    codename=$(grep -E '^UBUNTU_CODENAME=' "$versions" | cut -d= -f2)
    base=${APT_BASE_URL:-http://snapshot.ubuntu.com/ubuntu}
    mkdir -p "$(dirname "$stock")"
    [[ -f "$stock" ]] || cp "$sources" "$stock"
    # snapshot.ubuntu.com redirects to https, and the base image has no CA bundle yet.
    # Bootstrap ca-certificates from the stock (signed, plain http) archive first; the
    # package is reinstalled/upgraded from the pinned snapshot by later installs.
    if [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
        apt-get "${apt_opts[@]}" update -qq
        apt-get "${apt_opts[@]}" install -y -qq ca-certificates
        rm -rf /var/lib/apt/lists/*
    fi
    cat > "$sources" <<SRC
# Build-time sources: pinned Ubuntu snapshot ${snapshot} (restored to the stock file at the end)
Types: deb
URIs: ${base}/${snapshot}
Suites: ${codename} ${codename}-updates ${codename}-security
Components: main universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
SRC
    # apt refuses Release files older than Valid-Until; a snapshot is old by design.
    echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99devbox-build-snapshot
    ;;
install)
    shift
    apt-get "${apt_opts[@]}" update -qq
    apt-get "${apt_opts[@]}" install -y -qq "$@"
    apt-get clean
    rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin /var/log/apt/* /var/log/dpkg.log
    ;;
finalize)
    if [[ -f "$stock" ]]; then
        cp "$stock" "$sources"
        rm -rf /usr/share/devbox-build
    fi
    rm -f /etc/apt/apt.conf.d/99devbox-build-snapshot
    apt-get clean
    rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin /var/cache/debconf/*-old /var/log/apt/* \
        /var/log/dpkg.log /var/log/alternatives.log
    ;;
*)
    echo "usage: apt.sh setup <versions.env> | install PKG... | finalize" >&2
    exit 2
    ;;
esac
