# shellcheck shell=bash
# devbox set-secret <name> [--user U]: store a secret read on stdin (issue #24).
# The file /etc/kilo/secrets/<name> is readable only by the default user (and root). Reference it
# from kilo.jsonc as "{file:/etc/kilo/secrets/<name>}".

main_set_secret() {
    local name="" user=""
    while [[ $# -gt 0 ]]; do
        case $1 in
            --user) [[ $# -ge 2 ]] || die 2 "--user needs a value"; user=$2; shift ;;
            -*) die 2 "set-secret: unknown option $1" ;;
            *) [[ -z $name ]] || die 2 "set-secret: only one secret name expected"; name=$1 ;;
        esac
        shift
    done
    need_root set-secret
    [[ -n $name ]] || die 2 "usage: printf %s \"\$value\" | devbox set-secret <name> [--user U]"
    [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] ||
        die 2 "invalid secret name '$name': letters, digits, '.', '_' or '-' only"
    [[ -n $user ]] || user=$(default_user)
    [[ -n $user ]] || die 1 "no default user: run 'devbox create-user <name>' first or pass --user"
    getent passwd "$user" >/dev/null || die 1 "user $user does not exist"
    [[ ! -t 0 ]] || die 2 "the secret is read from stdin; pipe it in (it is never taken from arguments)"

    local group dir=$KILO_ETC/secrets tmp
    group=$(user_group "$user")
    install -d -o root -g "$group" -m 0750 "$dir"
    tmp=$(mktemp "$dir/.secret.XXXXXX")
    # shellcheck disable=SC2064
    trap "rm -f '$tmp'" EXIT
    chmod 0600 "$tmp"
    # Read everything, drop one trailing newline (CRLF too) added by Windows pipes.
    local value
    value=$(cat; printf x)
    value=${value%x}
    value=${value%$'\n'}
    value=${value%$'\r'}
    [[ -n $value ]] || die 2 "empty secret on stdin"
    [[ $value != *$'\n'* ]] || die 2 "the secret must be a single line"
    printf '%s' "$value" > "$tmp"
    chown -h "$user:$group" "$tmp"
    chmod 0400 "$tmp"
    mv -f "$tmp" "$dir/$name"
    trap - EXIT
    info "secret $name stored in $dir/$name (owner $user, mode 0400)"
}
