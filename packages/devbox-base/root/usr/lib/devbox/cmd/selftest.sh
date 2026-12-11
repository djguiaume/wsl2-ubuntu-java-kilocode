# shellcheck shell=bash
# shellcheck disable=SC2034  # CHECK_JSON_MODE is read by add_check/finish_checks (common.sh)
# devbox selftest [--json]: devbox check + toolchain, Maven mirror, npm registry, Kilo and LLM endpoint checks.
# shellcheck source=packages/devbox-base/root/usr/lib/devbox/cmd/check.sh
. "$DEVBOX_LIB/cmd/check.sh"

# http_reachable <url> -> prints the HTTP status; returns 0 when any HTTP answer was received
http_reachable() {
    local code
    code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 15 "$1" 2>/dev/null) || true
    printf '%s\n' "${code:-000}"
    [[ -n $code && $code != 000 ]]
}

run_toolchain_checks() {
    local v home out expect
    for v in 8 17 21; do
        home=/usr/lib/jvm/temurin-$v
        case $v in 8) expect='"1.8.0_' ;; *) expect="\"$v." ;; esac
        if out=$("$home/bin/java" -version 2>&1) && grep -q "version $expect" <<<"$out"; then
            add_check "java:$v" true "$(head -n1 <<<"$out")"
        else
            add_check "java:$v" false "$home/bin/java -version failed: $(head -n1 <<<"$out")"
        fi
    done
    if out=$(java -version 2>&1); then
        add_check "java:default" true "$(head -n1 <<<"$out") ($(readlink -f "$(command -v java)"))"
    else
        add_check "java:default" false "java not in PATH"
    fi
    for v in 8 17 21; do
        if out=$(JAVA_HOME=/usr/lib/jvm/temurin-$v mvn -v 2>&1) && grep -q '^Apache Maven 3\.9\.' <<<"$out"; then
            add_check "maven:jdk$v" true "$(head -n1 <<<"$out" | cut -d'(' -f1)with $(grep '^Java version' <<<"$out" | cut -d, -f1)"
        else
            add_check "maven:jdk$v" false "mvn -v failed with JDK $v: $(tail -n1 <<<"$out")"
        fi
    done

    local settings=/etc/maven/settings.xml mirror code
    if [[ ! -f $settings ]]; then
        add_check "maven:mirror" false "$settings is missing"
    elif ! mirror=$("${PYLIB[@]}" maven-mirror "$settings" 2>/dev/null); then
        add_check "maven:mirror" false "no <mirror> in $settings"
    elif code=$(http_reachable "$mirror"); then
        add_check "maven:mirror" true "$mirror reachable (HTTP $code)"
    else
        add_check "maven:mirror" false "$mirror not reachable"
    fi

    if command -v node >/dev/null 2>&1 || [[ -e /opt/node ]]; then
        if out=$(node --version 2>&1) && [[ $out == v* ]]; then
            add_check "node:version" true "node $out ($(readlink -f "$(command -v node)"))"
        else
            add_check "node:version" false "node --version failed: $out"
        fi
        if out=$(cd / && npm --version 2>&1); then
            add_check "npm:version" true "npm $out"
        else
            add_check "npm:version" false "npm --version failed: $(tail -n1 <<<"$out")"
        fi
        local registry
        registry=$(cd / && npm config get registry 2>/dev/null) || registry=""
        if [[ -z $registry ]]; then
            add_check "npm:registry" false "npm config get registry failed (check /etc/npmrc)"
        elif code=$(http_reachable "${registry%/}/-/ping"); then
            add_check "npm:registry" true "$registry reachable (HTTP $code)"
        else
            add_check "npm:registry" false "$registry not reachable"
        fi
    fi

    if out=$(kilo --version 2>&1); then
        add_check "kilo:version" true "kilo $out"
    else
        add_check "kilo:version" false "kilo --version failed: $out"
    fi

    local eff managed extra model provider base
    if ! eff=$(cd / && timeout 120 kilo debug config 2>&1) || ! jq -e . >/dev/null 2>&1 <<<"$eff"; then
        add_check "kilo:managed-config-loaded" false "kilo debug config failed: $(tail -n3 <<<"$eff" | tr '\n' ' ')"
        add_check "llm:endpoint" false "skipped: Kilo configuration does not load"
        return
    fi
    managed=$("${PYLIB[@]}" jsonc-to-json "$KILO_ETC/kilo.jsonc")
    if jq -e --argjson m "$managed" '.share == "disabled" and .autoupdate == false
            and ((.enabled_providers // []) == ($m.enabled_providers // []))
            and ((.model // "") == ($m.model // ""))' >/dev/null <<<"$eff"; then
        add_check "kilo:managed-config-loaded" true "share=disabled autoupdate=false providers=$(jq -c '.enabled_providers' <<<"$eff") model=$(jq -r '.model // "-"' <<<"$eff")"
    else
        add_check "kilo:managed-config-loaded" false "effective config differs from $KILO_ETC/kilo.jsonc"
    fi
    extra=$(jq -r --argjson m "$managed" '((.mcp // {}) | keys) - (($m.mcp // {}) | keys) | join(" ")' <<<"$eff")
    if [[ -z $extra ]]; then
        add_check "kilo:mcp-managed-only" true "MCP servers: $(jq -r '(.mcp // {}) | keys | join(" ") | if . == "" then "none" else . end' <<<"$eff")"
    else
        add_check "kilo:mcp-managed-only" false "MCP servers defined outside $KILO_ETC: $extra"
    fi

    model=$(jq -r '.model // ""' <<<"$eff")
    provider=${model%%/*}
    base=$(jq -r --arg p "$provider" '.provider[$p].options.baseURL // ""' <<<"$eff")
    if [[ -z $model || -z $base ]]; then
        add_check "llm:endpoint" false "no default model with a provider baseURL in the managed config"
    elif code=$(http_reachable "${base%/}/models"); then
        add_check "llm:endpoint" true "${base%/}/models reachable (HTTP $code)"
    else
        add_check "llm:endpoint" false "${base%/}/models not reachable"
    fi
}

main_selftest() {
    CHECK_JSON_MODE=0
    while [[ $# -gt 0 ]]; do
        case $1 in
            --json) CHECK_JSON_MODE=1 ;;
            *) die 2 "selftest: unknown option $1" ;;
        esac
        shift
    done
    # Login-shell environment (JAVA_HOME, telemetry) even when started through `wsl -- devbox`.
    if [[ -r /etc/profile.d/devbox-java.sh ]]; then
        # shellcheck source=/dev/null
        . /etc/profile.d/devbox-java.sh
    fi
    if [[ -r /etc/profile.d/devbox-node.sh ]]; then
        # shellcheck source=packages/devbox-node/root/etc/profile.d/devbox-node.sh
        . /etc/profile.d/devbox-node.sh
    fi
    if [[ -r /etc/profile.d/devbox-kilo.sh ]]; then
        # shellcheck source=packages/devbox-kilo/root/etc/profile.d/devbox-kilo.sh
        . /etc/profile.d/devbox-kilo.sh
    fi
    export KILO_TELEMETRY_LEVEL=off
    run_isolation_checks
    run_toolchain_checks
    finish_checks
}
