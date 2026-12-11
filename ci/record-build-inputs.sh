#!/usr/bin/env bash
# Record everything that went into a build in dist/build-inputs/ (uploaded as the
# `build-inputs` artifact): pinned versions, base image digest, git revision,
# buildx metadata, tool versions and the digests of the outputs.
#
# Usage: ci/record-build-inputs.sh <version>
# Env:   OUT_DIR (default dist/build-inputs), IMAGE (default toolbox-oci:<version>)
set -euo pipefail

version="${1:?usage: $0 <version>}"
out="${OUT_DIR:-dist/build-inputs}"
image="${IMAGE:-toolbox-oci:${version}}"
mkdir -p "${out}"

cp VERSION "${out}/VERSION"
if [ -f build/versions.env ]; then
  cp build/versions.env "${out}/versions.env"
else
  echo "warning: build/versions.env not found" >&2
fi

# Base image digest(s): pinned FROM lines and any digest in versions.env.
{
  if [ -f build/Containerfile ]; then
    grep -nE '^[[:space:]]*(FROM|ARG)[[:space:]].*' build/Containerfile | grep -E 'FROM|BASE|@sha256:' || true
  fi
  if [ -f build/versions.env ]; then
    grep -nE '@sha256:|_DIGEST=|^BASE' build/versions.env || true
  fi
} > "${out}/base-image.txt"

{
  echo "git_sha=${GITHUB_SHA:-$(git rev-parse HEAD)}"
  echo "git_ref=${GITHUB_REF:-$(git symbolic-ref -q HEAD || true)}"
  echo "git_commit_time=$(git log -1 --format=%cI)"
  echo "source_date_epoch=${SOURCE_DATE_EPOCH:-}"
  echo "repository=${GITHUB_REPOSITORY:-}"
  echo "workflow=${GITHUB_WORKFLOW_REF:-}"
  echo "run_id=${GITHUB_RUN_ID:-}"
  echo "run_attempt=${GITHUB_RUN_ATTEMPT:-}"
  echo "run_url=${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}"
  echo "runner=${RUNNER_OS:-} ${RUNNER_ARCH:-} ${ImageOS:-} ${ImageVersion:-}"
} > "${out}/git.txt"

{
  docker version --format 'docker client {{.Client.Version}} server {{.Server.Version}}' 2>/dev/null || true
  docker buildx version 2>/dev/null || true
  docker buildx inspect 2>/dev/null | grep -E '^(Name|Driver|BuildKit version):' || true
  make --version 2>/dev/null | head -n 1 || true
} > "${out}/tools.txt"

docker image inspect "${image}" \
  --format '{"id":"{{.Id}}","created":"{{.Created}}","size":{{.Size}},"repoDigests":{{json .RepoDigests}},"labels":{{json .Config.Labels}}}' \
  > "${out}/image.json" 2>/dev/null || echo "warning: image ${image} not found" >&2

( cd dist && find . -maxdepth 2 -type f \( -name '*.wsl' -o -name '*.zip' -o -name '*.deb' \) -print0 \
    | sort -z | xargs -0 -r sha256sum ) > "${out}/outputs.sha256"

ls -l "${out}"
