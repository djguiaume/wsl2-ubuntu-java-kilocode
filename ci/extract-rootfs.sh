#!/usr/bin/env bash
# Extract a .wsl file (gzip tar of the distro root filesystem) into a directory
# that the runner user can read, for Syft, Trivy and Grype.
#
# Usage: ci/extract-rootfs.sh <file.wsl> <target-dir>
#
# Runs tar as root so that every entry is restored, skips device nodes, then
# gives the files to the current user (ownership and setuid bits are not needed
# for scanning; the .wsl file itself is left untouched).
set -euo pipefail

wsl="${1:?usage: $0 <file.wsl> <target-dir>}"
dir="${2:?usage: $0 <file.wsl> <target-dir>}"

[ -f "${wsl}" ] || { echo "error: ${wsl} not found" >&2; exit 1; }
sudo rm -rf "${dir}"
mkdir -p "${dir}"
sudo tar -xzf "${wsl}" -C "${dir}" --numeric-owner \
  --anchored --exclude='./dev/*' --exclude='dev/*'
sudo chown -R "$(id -u):$(id -g)" "${dir}"
chmod -R u+rwX "${dir}"
echo "Extracted $(du -sh "${dir}" | cut -f1) to ${dir}"
if [ -r "${dir}/etc/devbox-release" ]; then
  cat "${dir}/etc/devbox-release"
fi
