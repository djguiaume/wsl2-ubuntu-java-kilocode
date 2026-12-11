#!/usr/bin/env bash
# Turn build/versions.env into a CycloneDX SBOM listing the binaries installed
# outside apt (JDKs, Maven, Kilo, ...), which Syft may not identify reliably.
#
# Usage: ci/sbom-extra.sh [versions.env] [output.json]
#        defaults: build/versions.env  dist/sbom-extra.json
#
# Every <NAME>_URL or <NAME>_SHA256 line becomes one component, with the
# matching <NAME>_VERSION. Other lines (base image digest, apt snapshot, ...)
# are recorded as metadata properties. The file is parsed, never sourced:
# only ${VAR} / $VAR references to keys of the same file are expanded.
#
# Optional env: DEVBOX_VERSION (default: content of VERSION),
#               SOURCE_DATE_EPOCH (timestamp, default: now).
set -euo pipefail

in="${1:-build/versions.env}"
out="${2:-dist/sbom-extra.json}"

[ -r "${in}" ] || { echo "error: cannot read ${in}" >&2; exit 1; }
command -v jq >/dev/null || { echo "error: jq is required" >&2; exit 1; }

declare -A kv=()
order=()
lineno=0
while IFS= read -r line || [ -n "${line}" ]; do
  lineno=$((lineno + 1))
  line="${line%$'\r'}"
  # strip leading blanks and an optional "export "
  line="${line#"${line%%[![:space:]]*}"}"
  [ -z "${line}" ] && continue
  [[ "${line}" == \#* ]] && continue
  line="${line#export }"
  if [[ ! "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
    echo "warning: ${in}:${lineno}: ignoring unparsable line" >&2
    continue
  fi
  key="${BASH_REMATCH[1]}"
  val="${BASH_REMATCH[2]}"
  # drop a trailing comment on unquoted values
  if [[ "${val}" != \"* && "${val}" != \'* ]]; then
    val="${val%%[[:space:]]#*}"
    val="${val%"${val##*[![:space:]]}"}"
  fi
  # strip matching surrounding quotes
  if [[ "${val}" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ ]] || [[ "${val}" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
    val="${BASH_REMATCH[1]}"
  fi
  [ -n "${kv[${key}]+x}" ] || order+=("${key}")
  kv["${key}"]="${val}"
done < "${in}"

# Expand references to other keys of the file (a few passes for nesting).
for _ in 1 2 3 4 5; do
  changed=0
  for key in "${order[@]}"; do
    val="${kv[${key}]}"
    new="${val}"
    while [[ "${new}" =~ \$\{([A-Za-z_][A-Za-z0-9_]*)\} ]] || [[ "${new}" =~ \$([A-Za-z_][A-Za-z0-9_]*) ]]; do
      ref="${BASH_REMATCH[1]}"
      whole="${BASH_REMATCH[0]}"
      if [ -z "${kv[${ref}]+x}" ]; then
        echo "warning: ${key} references unknown variable ${ref}; left as is" >&2
        break
      fi
      new="${new//"${whole}"/${kv[${ref}]}}"
    done
    if [ "${new}" != "${val}" ]; then kv["${key}"]="${new}"; changed=1; fi
  done
  [ "${changed}" -eq 0 ] && break
done

# Component names: prefixes of *_URL / *_SHA256 keys, in file order.
names=()
declare -A seen=()
for key in "${order[@]}"; do
  case "${key}" in
    *_URL) n="${key%_URL}" ;;
    *_SHA256) n="${key%_SHA256}" ;;
    *) continue ;;
  esac
  [ -n "${seen[${n}]+x}" ] && continue
  seen["${n}"]=1
  names+=("${n}")
done

components='[]'
for n in "${names[@]}"; do
  version="${kv[${n}_VERSION]:-}"
  url="${kv[${n}_URL]:-}"
  sha="${kv[${n}_SHA256]:-}"
  sha="${sha#sha256:}"
  if [ -n "${sha}" ] && [[ ! "${sha}" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "error: ${n}_SHA256 is not a SHA-256 hex digest" >&2
    exit 1
  fi
  if [ -z "${sha}" ]; then
    echo "warning: ${n} has no ${n}_SHA256" >&2
  fi
  components="$(jq -c \
    --arg key "${n}" --arg version "${version}" --arg url "${url}" --arg sha "${sha}" '
    ($key | ascii_downcase | gsub("_"; "-")) as $name
    | . + [{
        type: "application",
        "bom-ref": ("extra:" + $name),
        name: $name,
        description: ("Installed outside apt from build/versions.env (" + $key + ")")
      }
      + (if $version != "" then {version: $version} else {} end)
      + (if $sha != "" then {hashes: [{alg: "SHA-256", content: ($sha | ascii_downcase)}]} else {} end)
      + (if $url != "" then {externalReferences: [{type: "distribution", url: $url}]} else {} end)
      + {purl: ("pkg:generic/" + $name
          + (if $version != "" then "@" + ($version | @uri) else "" end)
          + ([ (if $url != "" then "download_url=" + ($url | @uri) else empty end),
               (if $sha != "" then "checksum=sha256:" + ($sha | ascii_downcase) else empty end) ]
             | if length > 0 then "?" + join("&") else "" end))}
      ]' <<<"${components}")"
done

# Remaining keys (not part of a component) as metadata properties.
props='[]'
for key in "${order[@]}"; do
  case "${key}" in *_URL|*_SHA256) continue ;; esac
  if [[ "${key}" == *_VERSION ]] && [ -n "${seen[${key%_VERSION}]+x}" ]; then continue; fi
  props="$(jq -c --arg k "${key}" --arg v "${kv[${key}]}" '. + [{name: ("devbox:versions-env:" + $k), value: $v}]' <<<"${props}")"
done

devbox_version="${DEVBOX_VERSION:-}"
if [ -z "${devbox_version}" ] && [ -r VERSION ]; then
  devbox_version="$(tr -d '[:space:]' < VERSION)"
fi
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
  timestamp="$(date -u -d "@${SOURCE_DATE_EPOCH}" +%Y-%m-%dT%H:%M:%SZ)"
else
  timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
fi

mkdir -p "$(dirname "${out}")"
jq -n \
  --argjson components "${components}" --argjson props "${props}" \
  --arg version "${devbox_version}" --arg ts "${timestamp}" '
  {
    bomFormat: "CycloneDX",
    specVersion: "1.6",
    version: 1,
    metadata: {
      timestamp: $ts,
      tools: {components: [{type: "application", name: "ci/sbom-extra.sh"}]},
      component: ({type: "operating-system", "bom-ref": "toolbox", name: "toolbox"}
                  + (if $version != "" then {version: $version} else {} end)),
      properties: $props
    },
    components: $components,
    dependencies: [{ref: "toolbox", dependsOn: [$components[]."bom-ref"]}]
  }' > "${out}"

echo "Wrote ${out} ($(jq '.components | length' "${out}") components)"
