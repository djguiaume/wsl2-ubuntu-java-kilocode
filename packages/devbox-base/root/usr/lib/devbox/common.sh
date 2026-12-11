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

# --- writes into a user's home (audit M1, issue #58) -------------------------------------------
# Root never creates, writes or chowns files below a user's home: every such write runs as that
# user (as_user), so a symbolic link planted by the user (or by a process of the user, such as
# the AI assistant or a build plugin) cannot redirect it to a system file. In addition, every
# managed path is refused when one of its components below the home is a symbolic link, so that
# the problem is reported instead of being silently written through.
REFUSED=()

# as_user <user> <cmd...>: run a command as <user> with a clean environment, from /.
as_user() {
    local u=$1 h
    shift
    h=$(user_home "$u")
    (cd / && runuser -u "$u" -- env -i HOME="$h" USER="$u" LOGNAME="$u" \
        PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 "$@")
}

# refuse_path <path> <reason>: report a managed path that is not written.
refuse_path() {
    echo "devbox: error: refusing to write $1: $2" >&2
    REFUSED+=("$1")
}

# user_path_safe <user> <path>: 0 when <path> lies below the home of <user> and neither the
# home nor any existing component of <path> below it is a symbolic link; otherwise reports the
# path (refuse_path) and returns 1.
user_path_safe() {
    local user=$1 path=$2 home rel p part parts
    home=$(user_home "$user")
    if [[ -z $home || $home != /* || $home == / ]]; then
        refuse_path "$path" "user $user has no usable home directory"
        return 1
    fi
    if [[ $path != "$home"/* ]]; then
        refuse_path "$path" "not below the home directory $home of $user"
        return 1
    fi
    if [[ -L $home || ! -d $home ]]; then
        refuse_path "$path" "the home directory $home is a symbolic link or not a directory"
        return 1
    fi
    rel=${path#"$home"/}
    p=$home
    IFS=/ read -ra parts <<<"$rel"
    for part in "${parts[@]}"; do
        if [[ -z $part || $part == . || $part == .. ]]; then
            refuse_path "$path" "unexpected path component '$part'"
            return 1
        fi
        p=$p/$part
        if [[ -L $p ]]; then
            refuse_path "$path" "$p is a symbolic link (managed paths in the home directory must not be links; remove it and re-run apply-config)"
            return 1
        fi
        [[ -e $p ]] || break
    done
    return 0
}

# user_mkdir <user> <mode> <dir>...: create directories (and parents) as <user>.
user_mkdir() {
    local user=$1 mode=$2 d
    shift 2
    for d in "$@"; do
        user_path_safe "$user" "$d" || return 1
        if [[ ! -d $d ]]; then
            as_user "$user" mkdir -p "$d" || { refuse_path "$d" "mkdir as $user failed"; return 1; }
            as_user "$user" chmod "$mode" "$d" || return 1
        fi
    done
}

# user_read <user> <file>: print a file of the user, read with the user's rights.
user_read() {
    as_user "$1" cat -- "$2" 2>/dev/null
}

# user_install <user> <src> <dest> <mode>: atomic replace of <dest> as <user> (the content is
# streamed from <src>, which the user does not need to be able to read). Returns 0 when <dest>
# changed, 1 when it was already identical, 2 when the path was refused or the write failed.
user_install() {
    local user=$1 src=$2 dest=$3 mode=$4
    user_path_safe "$user" "$dest" || return 2
    user_mkdir "$user" 0755 "$(dirname "$dest")" || return 2
    if [[ -f $dest ]] && user_read "$user" "$dest" | cmp -s - "$src"; then
        as_user "$user" chmod "$mode" "$dest" || return 2
        return 1
    fi
    # shellcheck disable=SC2016  # expanded by the inner shell
    if ! as_user "$user" sh -c 'set -e; t=$(mktemp "$(dirname "$1")/.devbox.XXXXXX")
            cat > "$t"; chmod "$2" "$t"; mv -f "$t" "$1"' sh "$dest" "$mode" < "$src"; then
        refuse_path "$dest" "write as $user failed"
        return 2
    fi
    return 0
}

# install_file <src> <dest> <mode> [owner:group] -- atomic replace, only if content changed.
# For system paths only (root-owned parent directories); files in a user's home: user_install.
# Returns 0 when the destination changed, 1 when it was already identical.
install_file() {
    local src=$1 dest=$2 mode=$3 owner=${4:-root:root} tmp
    if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
        chmod "$mode" "$dest"
        chown -h "$owner" "$dest"
        return 1
    fi
    mkdir -p "$(dirname "$dest")"
    tmp=$(mktemp "$(dirname "$dest")/.devbox.XXXXXX")
    cat "$src" > "$tmp"
    chmod "$mode" "$tmp"
    chown -h "$owner" "$tmp"
    mv -f "$tmp" "$dest"
    return 0
}

# --- result collection for check / selftest ---------------------------------------------------
CHECK_JSON=()
CHECK_FAILED=0
CHECK_SCHEMA_VERSION=1

# add_check <name> <true|false|info> <detail>   (info: informational, never a failure)
add_check() {
    local name=$1 ok=$2 detail=$3 status
    case $ok in
        true) status=pass ;;
        info) ok=true; status=info ;;
        *) ok=false; status=fail; CHECK_FAILED=1 ;;
    esac
    CHECK_JSON+=("$(jq -cn --arg n "$name" --argjson ok "$ok" --arg s "$status" --arg d "$detail" \
        '{name: $n, ok: $ok, status: $s, detail: $d}')")
    if [[ ${CHECK_JSON_MODE:-0} != 1 ]]; then
        case $status in
            pass) printf '[ OK ] %-30s %s\n' "$name" "$detail" ;;
            info) printf '[INFO] %-30s %s\n' "$name" "$detail" ;;
            *) printf '[FAIL] %-30s %s\n' "$name" "$detail" ;;
        esac
    fi
}

# report_context_json: the machine-readable context of a check/selftest report (docs/drift-check.md)
report_context_json() {
    local release packages applied user
    release=$(jq -Rn '[inputs | capture("^(?<key>[A-Za-z0-9_]+)=(?<value>.*)$")?] | from_entries' \
        /etc/devbox-release 2>/dev/null) || release='{}'
    [[ -n $release ]] || release='{}'
    packages=$(dpkg-query -W -f='${Package}\t${Version}\n' 'devbox-*' 2>/dev/null |
        jq -Rn '[inputs | split("\t") | select(length == 2 and .[1] != "") | {key: .[0], value: .[1]}] | from_entries') ||
        packages='{}'
    [[ -n $packages ]] || packages='{}'
    applied=$(jq -Rn '[inputs | capture("^(?<key>[a-z0-9]+)=(?<value>.*)$")?] | from_entries' \
        "$DEVBOX_STATE/applied-config" 2>/dev/null) || applied='{}'
    [[ -n $applied ]] || applied='{}'
    user=$(default_user)
    jq -cn --arg host "$(uname -n)" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg distro "${WSL_DISTRO_NAME:-}" --arg kernel "$(uname -r)" --argjson wsl "$(in_wsl && echo true || echo false)" \
        --arg runas "$(id -un)" --arg defuser "$user" \
        --argjson rel "$release" --argjson pkgs "$packages" --argjson applied "$applied" '{
            hostname: $host,
            timestamp: $ts,
            distro: (if $distro == "" then null else $distro end),
            wsl: $wsl,
            kernel: $kernel,
            runAs: $runas,
            defaultUser: (if $defuser == "" then null else $defuser end),
            image: {
                version: ($rel.DEVBOX_VERSION // null),
                buildDate: ($rel.DEVBOX_BUILD_DATE // null),
                gitSha: ($rel.DEVBOX_GIT_SHA // null),
                ubuntuVersion: ($rel.UBUNTU_VERSION // null)
            },
            components: ($rel | with_entries(select(.key | test("_VERSION$") and (. != "DEVBOX_VERSION") and (. != "UBUNTU_VERSION")))),
            packages: $pkgs,
            appliedConfig: (if $applied == {} then null else $applied end)
        }'
}

# finish_checks -- prints the JSON report (json mode) or the summary line; returns 0 when all ok
finish_checks() {
    if [[ ${CHECK_JSON_MODE:-0} == 1 ]]; then
        printf '%s\n' "${CHECK_JSON[@]}" | jq -cs --argjson ctx "$(report_context_json)" \
            --arg cmd "${CHECK_COMMAND:-check}" --argjson sv "$CHECK_SCHEMA_VERSION" '
            {schemaVersion: $sv, command: $cmd} + $ctx
            + {ok: all(.[]; .ok), status: (if all(.[]; .ok) then "pass" else "fail" end), checks: .}'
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
