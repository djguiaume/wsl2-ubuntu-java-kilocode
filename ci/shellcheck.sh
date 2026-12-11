#!/usr/bin/env bash
# Run shellcheck on every shell script under build/, packages/, tests/ and ci/:
# files ending in .sh/.bash and files whose shebang is sh, bash or dash
# (e.g. Debian maintainer scripts such as postinst).
#
# Usage: ci/shellcheck.sh [dir...]
set -euo pipefail

dirs=("$@")
[ "${#dirs[@]}" -gt 0 ] || dirs=(build packages tests ci)

files=()
for d in "${dirs[@]}"; do
  [ -d "${d}" ] || continue
  while IFS= read -r -d '' f; do
    case "${f}" in
      *.sh|*.bash) files+=("${f}"); continue ;;
    esac
    first=""
    IFS= read -r first < "${f}" 2>/dev/null || true
    if [[ "${first}" =~ ^\#!.*[/\ ](ba|da)?sh([[:space:]]|$) ]]; then
      files+=("${f}")
    fi
  done < <(find "${d}" -type f ! -path '*/.git/*' -print0 | sort -z)
done

if [ "${#files[@]}" -eq 0 ]; then
  echo "No shell scripts found in: ${dirs[*]}"
  exit 0
fi
printf 'shellcheck: %s\n' "${files[@]}"
# -x follows `source` of files given with a source= directive; severity style and up.
shellcheck --external-sources --severity=style --format=gcc "${files[@]}"
