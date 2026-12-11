#!/usr/bin/env bash
# Free disk space on a GitHub-hosted Ubuntu runner before building the image
# (the toolbox image, its export and the scans need several GB).
# Removes preinstalled SDKs this repository never uses. Never fails the job.
set -uo pipefail

echo "Disk before:"; df -h / /mnt 2>/dev/null || df -h /
sudo rm -rf \
  /usr/share/dotnet \
  /usr/local/lib/android \
  /opt/ghc /usr/local/.ghcup \
  /opt/hostedtoolcache/CodeQL \
  /usr/local/share/boost \
  /usr/share/swift \
  /usr/local/julia* \
  /opt/microsoft/msedge /opt/google/chrome \
  /usr/local/share/chromium \
  || true
sudo docker image prune --all --force >/dev/null 2>&1 || true
sudo apt-get clean >/dev/null 2>&1 || true
echo "Disk after:"; df -h / /mnt 2>/dev/null || df -h /
