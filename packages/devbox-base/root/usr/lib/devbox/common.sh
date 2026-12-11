# shellcheck shell=bash
# Shared helpers of the devbox command (sourced).
# shellcheck disable=SC2034  # variables used by the sourced cmd/*.sh files

DEVBOX_STATE=/var/lib/devbox
DEVBOX_SHARE=/usr/share/devbox
KILO_ETC=/etc/kilo
PYLIB=(python3 -I /usr/lib/devbox/devboxlib.py)

# die <exit-code> <message>
die() {
    local rc=$1
    shift
    echo "devbox: error: $*" >&2
    exit "$rc"
}
warn() { echo "devbox: warning: $*" >&2; }
info() { echo "devbox: $*" >&2; }

need_root() {
    [[ $(id -u) -eq 0 ]] || die 77 "this command must run as root (from Windows: wsl -d <distro> -u root -- devbox $*)"
}

# Name of the default user: [user] default= in /etc/wsl.conf (empty if unset or missing).
default_user() {
    local u
    u=$("${PYLIB[@]}" ini-get /etc/wsl.conf user default 2>/dev/null) || true
    if [[ -n "$u" ]] && getent passwd "$u" >/dev/null; then
        printf '%s\n' "$u"
    fi
}

user_home() { getent passwd "$1" | cut -d: -f6; }
user_group() { id -gn "$1"; }

# install_file <src> <dest> <mode> [owner:group] -- atomic replace, only if content changed.
# Returns 0 when the destination changed, 1 when it was already identical.
install_file() {
    local src=$1 dest=$2 mode=$3 owner=${4:-root:root} tmp
    if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
        chmod "$mode" "$dest"
        chown "$owner" "$dest"
        return 1
    fi
    mkdir -p "$(dirname "$dest")"
    tmp=$(mktemp "$(dirname "$dest")/.devbox.XXXXXX")
    cat "$src" > "$tmp"
    chmod "$mode" "$tmp"
    chown "$owner" "$tmp"
    mv -f "$tmp" "$dest"
    return 0
}

# --- result collection for check / selftest ---------------------------------------------------
CHECK_JSON=()
CHECK_FAILED=0

# add_check <name> <true|false> <detail>
add_check() {
    local name=$1 ok=$2 detail=$3
    [[ $ok == true ]] || { ok=false; CHECK_FAILED=1; }
    CHECK_JSON+=("$(jq -cn --arg n "$name" --argjson ok "$ok" --arg d "$detail" '{name: $n, ok: $ok, detail: $d}')")
    if [[ ${CHECK_JSON_MODE:-0} != 1 ]]; then
        if [[ $ok == true ]]; then
            printf '[ OK ] %-30s %s\n' "$name" "$detail"
        else
            printf '[FAIL] %-30s %s\n' "$name" "$detail"
        fi
    fi
}

# finish_checks -- prints the JSON object (json mode) or the summary line; returns 0 when all ok
finish_checks() {
    if [[ ${CHECK_JSON_MODE:-0} == 1 ]]; then
        printf '%s\n' "${CHECK_JSON[@]}" | jq -cs '{ok: all(.[]; .ok), checks: .}'
    elif [[ $CHECK_FAILED == 0 ]]; then
        echo "Result: OK"
    else
        echo "Result: FAILED"
    fi
    [[ $CHECK_FAILED == 0 ]]
}

# True when running inside WSL (as opposed to a plain container or VM).
in_wsl() {
    [[ -n "${WSL_DISTRO_NAME:-}" ]] && return 0
    grep -qiE 'microsoft|wsl' /proc/sys/kernel/osrelease 2>/dev/null
}
