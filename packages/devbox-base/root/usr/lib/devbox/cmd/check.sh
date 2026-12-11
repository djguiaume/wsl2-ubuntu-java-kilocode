# shellcheck shell=bash
# shellcheck disable=SC2034  # CHECK_JSON_MODE, CHECK_COMMAND are read by add_check/finish_checks (common.sh)
# devbox check [--json]: isolation drift check against the baseline (issue #33).

# section key expected
WSL_BASELINE=(
    "boot systemd true"
    "automount enabled false"
    "automount mountFsTab false"
    "interop enabled false"
    "interop appendWindowsPath false"
    "gpu enabled false"
)

run_isolation_checks() {
    local conf=/etc/wsl.conf line section key expected value

    if [[ -f $conf ]]; then
        local perm owner
        perm=$(stat -c '%a' "$conf")
        owner=$(stat -c '%U:%G' "$conf")
        if [[ $owner == root:root && $(( 8#$perm & 8#022 )) -eq 0 ]]; then
            add_check "wsl.conf:file" true "$conf $owner $perm"
        else
            add_check "wsl.conf:file" false "$conf must be root:root and not group/other writable (is $owner $perm)"
        fi
    else
        add_check "wsl.conf:file" false "$conf is missing"
    fi

    for line in "${WSL_BASELINE[@]}"; do
        read -r section key expected <<<"$line"
        value=$("${PYLIB[@]}" ini-get "$conf" "$section" "$key" 2>/dev/null) || value="<unset>"
        if [[ ${value,,} == "$expected" ]]; then
            add_check "wsl.conf:$section.$key" true "$value"
        else
            add_check "wsl.conf:$section.$key" false "expected $expected, found $value"
        fi
    done

    value=$("${PYLIB[@]}" ini-get "$conf" user default 2>/dev/null) || value=""
    if [[ -z $value ]]; then
        add_check "wsl.conf:user.default" false "no default user (run: devbox create-user <name>)"
    elif [[ $value == root ]] || [[ $(id -u "$value" 2>/dev/null || echo x) == 0 ]]; then
        add_check "wsl.conf:user.default" false "default user must not be root"
    elif ! getent passwd "$value" >/dev/null; then
        add_check "wsl.conf:user.default" false "default user $value does not exist"
    else
        add_check "wsl.conf:user.default" true "$value"
    fi

    # Runtime state. These hold in any Linux environment; under WSL they prove the settings
    # are actually in effect (wsl.conf is only read when the distro starts).
    local mounts
    mounts=$(awk '$3 ~ /^(drvfs|9p|virtiofs)$/ && $2 ~ /^\/mnt\/[a-zA-Z]($|\/)/ {print $2" ("$3")"}' /proc/mounts | sort -u | tr '\n' ' ')
    if [[ -z $mounts ]] && ! mountpoint -q /mnt/c 2>/dev/null; then
        add_check "runtime:windows-mounts" true "no Windows drive mounted"
    else
        add_check "runtime:windows-mounts" false "Windows drives mounted: ${mounts:-/mnt/c}"
    fi

    local interop=""
    for f in /proc/sys/fs/binfmt_misc/WSLInterop /proc/sys/fs/binfmt_misc/WSLInterop-late; do
        if [[ -r $f ]] && head -n1 "$f" | grep -qx enabled; then interop+="$f "; fi
    done
    if [[ -z $interop ]] && ! command -v cmd.exe >/dev/null 2>&1; then
        add_check "runtime:interop" true "Windows interop disabled, cmd.exe not runnable"
    else
        add_check "runtime:interop" false "Windows interop active: ${interop:-cmd.exe found in PATH}"
    fi

    local winpath
    winpath=$(tr ':' '\n' <<<"${PATH:-}" | grep -iE '^/mnt/[a-z]/|/Windows/|System32' | tr '\n' ' ' || true)
    if [[ -z $winpath ]]; then
        add_check "runtime:windows-path" true "no Windows entries in PATH"
    else
        add_check "runtime:windows-path" false "Windows entries in PATH: $winpath"
    fi

    if in_wsl; then
        add_check "runtime:environment" true "WSL ${WSL_DISTRO_NAME:-} kernel $(uname -r)"
    else
        add_check "runtime:environment" true "not running under WSL: runtime checks reflect this environment only"
    fi

    # Root password login is locked (needs root to read /etc/shadow).
    if [[ $(id -u) -eq 0 ]]; then
        local hash
        hash=$(getent shadow root | cut -d: -f2)
        if [[ $hash == '!'* || $hash == '*'* ]]; then
            add_check "root:password-locked" true "root password login locked"
        else
            add_check "root:password-locked" false "root has a usable password (run: passwd -l root)"
        fi
    fi

    # Managed Kilo configuration: root-owned, not writable by users, locked keys in place.
    local kc=$KILO_ETC/kilo.jsonc json
    if [[ -f $kc ]]; then
        local kperm kowner
        kperm=$(stat -c '%a' "$kc")
        kowner=$(stat -c '%U:%G' "$kc")
        if [[ $kowner != root:root || $(( 8#$kperm & 8#022 )) -ne 0 ]]; then
            add_check "kilo:managed-config" false "$kc must be root:root 0644 (is $kowner $kperm)"
        elif ! json=$("${PYLIB[@]}" jsonc-to-json "$kc" 2>&1); then
            add_check "kilo:managed-config" false "$kc is not valid JSONC: $json"
        elif ! jq -e '.autoupdate == false and .share == "disabled"' >/dev/null <<<"$json"; then
            add_check "kilo:managed-config" false "$kc must set autoupdate=false and share=disabled"
        else
            add_check "kilo:managed-config" true "$kc ($kowner $kperm, autoupdate=false, share=disabled)"
        fi
    else
        add_check "kilo:managed-config" false "$kc is missing"
    fi

    local kv missing=""
    for kv in KILO_TELEMETRY_LEVEL=off KILO_DISABLE_MODELS_FETCH=1 KILO_DISABLE_AUTOUPDATE=1; do
        grep -qx "$kv" /etc/environment 2>/dev/null || missing+="$kv(/etc/environment) "
        grep -qx "$kv" /etc/profile.d/devbox-kilo.sh 2>/dev/null || missing+="$kv(profile.d) "
    done
    if [[ -z $missing ]]; then
        add_check "kilo:offline-env" true "telemetry, models fetch and autoupdate off in /etc/environment and /etc/profile.d"
    else
        add_check "kilo:offline-env" false "missing: $missing"
    fi
    if [[ -n ${KILO_PERMISSION:-} || -n ${KILO_CONFIG_CONTENT:-} ]] ||
        grep -qE '^(export +)?KILO_(PERMISSION|CONFIG_CONTENT)=' /etc/environment /etc/profile.d/*.sh 2>/dev/null; then
        add_check "kilo:no-override-env" false "KILO_PERMISSION or KILO_CONFIG_CONTENT is set (overrides the managed permissions)"
    else
        add_check "kilo:no-override-env" true "KILO_PERMISSION and KILO_CONFIG_CONTENT unset"
    fi

    # Project configuration (kilo.json[c], .kilo/ of a cloned repository) must be ignored, so that
    # a repository cannot define MCP servers (commands Kilo starts) or permissions (audit M2).
    local pc_missing="" f
    for f in /etc/environment /etc/profile.d/devbox-kilo.sh; do
        grep -qx 'KILO_DISABLE_PROJECT_CONFIG=1' "$f" 2>/dev/null || pc_missing+="$f "
    done
    if [[ ${CALLER_DPC_SET:-} == set && ${CALLER_DPC,,} != 1 && ${CALLER_DPC,,} != true ]]; then
        add_check "kilo:project-config-disabled" false "project configuration ENABLED: KILO_DISABLE_PROJECT_CONFIG='$CALLER_DPC' in this environment"
    elif [[ -n $pc_missing ]]; then
        add_check "kilo:project-config-disabled" false "project configuration ENABLED: KILO_DISABLE_PROJECT_CONFIG=1 missing in $pc_missing"
    else
        add_check "kilo:project-config-disabled" true "KILO_DISABLE_PROJECT_CONFIG=1 (repositories cannot add MCP servers or permissions)"
    fi

    # MCP servers in the user's global Kilo configuration that the managed file does not define.
    local u extra cfgs=()
    if [[ $(id -u) -eq 0 ]]; then u=$(default_user); else u=$(id -un); fi
    if [[ -z $u ]]; then
        add_check "kilo:mcp-unmanaged" info "no default user: user configuration not checked"
    elif [[ ! -f $kc ]]; then
        add_check "kilo:mcp-unmanaged" false "$kc is missing"
    else
        local h
        h=$(user_home "$u")
        for f in config.json kilo.json kilo.jsonc opencode.json opencode.jsonc; do cfgs+=("$h/.config/kilo/$f"); done
        [[ -n ${KILO_CONFIG:-} ]] && cfgs+=("$KILO_CONFIG")
        if [[ $(id -u) -eq 0 ]]; then
            # Read the user's files with the user's rights (they may be links to anything).
            extra=$(as_user "$u" "${PYLIB[@]}" mcp-unmanaged "$kc" "${cfgs[@]}" 2>/dev/null | tr '\n' ' ') || true
        else
            extra=$("${PYLIB[@]}" mcp-unmanaged "$kc" "${cfgs[@]}" 2>/dev/null | tr '\n' ' ') || true
        fi
        if [[ -n ${extra// /} ]]; then
            add_check "kilo:mcp-unmanaged" false "MCP servers defined outside $KILO_ETC in $h/.config/kilo: ${extra% }"
        else
            add_check "kilo:mcp-unmanaged" true "no MCP server outside $KILO_ETC in $h/.config/kilo"
        fi
    fi

    run_egress_check
}

# Optional per-distro egress restriction written by apply-config (audit H3, issue #56).
run_egress_check() {
    local dropin=/etc/systemd/system/user-.slice.d/50-devbox-egress.conf n u uid slice deny state
    if [[ ! -f $dropin ]]; then
        add_check "network:egress-restriction" info "not configured (devbox.json network.egressAllow unset): egress control relies on the host firewall and proxy"
        return
    fi
    n=$(grep -c '^IPAddressAllow=' "$dropin" || true)
    if [[ ! -d /run/systemd/system ]]; then
        add_check "network:egress-restriction" false "configured in $dropin but NOT active: systemd is not running"
        return
    fi
    if [[ $(stat -fc %T /sys/fs/cgroup 2>/dev/null) != cgroup2fs ]]; then
        add_check "network:egress-restriction" false "configured in $dropin but NOT active: no unified cgroup v2 hierarchy"
        return
    fi
    if [[ $(id -u) -eq 0 ]]; then u=$(default_user); else u=$(id -un); fi
    uid=$(id -u "${u:-root}" 2>/dev/null || echo 0)
    slice=user-$uid.slice
    deny=$(systemctl show -P IPAddressDeny "$slice" 2>/dev/null || true)
    state=$(systemctl show -P ActiveState "$slice" 2>/dev/null || true)
    if [[ -z $deny ]]; then
        add_check "network:egress-restriction" false "configured in $dropin but NOT loaded for $slice (run: systemctl daemon-reload, or restart the distro)"
    elif [[ $state == active ]]; then
        add_check "network:egress-restriction" true "active on $slice: deny $deny, $n allowed networks (incl. loopback)"
    else
        add_check "network:egress-restriction" true "loaded for $slice ($state, applies to the next session): deny $deny, $n allowed networks (incl. loopback)"
    fi
}

# Values of the caller's environment, before selftest sources /etc/profile.d.
capture_caller_env() {
    CALLER_DPC_SET=${KILO_DISABLE_PROJECT_CONFIG+set}
    CALLER_DPC=${KILO_DISABLE_PROJECT_CONFIG-}
}

main_check() {
    CHECK_JSON_MODE=0
    CHECK_COMMAND=check
    capture_caller_env
    while [[ $# -gt 0 ]]; do
        case $1 in
            --json) CHECK_JSON_MODE=1 ;;
            *) die 2 "check: unknown option $1" ;;
        esac
        shift
    done
    run_isolation_checks
    finish_checks
}
