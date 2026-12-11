# shellcheck shell=bash
# devbox create-user <name> [--sudo]: create the non-root default user (issue #25). Idempotent.

main_create_user() {
    local name="" sudo=0
    while [[ $# -gt 0 ]]; do
        case $1 in
            --sudo) sudo=1 ;;
            -*) die 2 "create-user: unknown option $1" ;;
            *) [[ -z $name ]] || die 2 "create-user: only one user name expected"; name=$1 ;;
        esac
        shift
    done
    need_root create-user
    [[ -n $name ]] || die 2 "usage: devbox create-user <name> [--sudo]"
    [[ $name =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] ||
        die 2 "invalid user name '$name': use lowercase letters, digits, '_' or '-', starting with a letter or '_', at most 32 characters"
    [[ $name != root ]] || die 2 "the default user must not be root"

    if getent passwd "$name" >/dev/null; then
        [[ $(id -u "$name") -ne 0 ]] || die 2 "user $name has UID 0"
        info "user $name already exists"
    else
        useradd --create-home --shell /bin/bash --user-group --comment "DevBox user" "$name" ||
            die 1 "useradd $name failed"
        # The password stays locked: wsl.exe logs the default user in without a password.
        info "created user $name (uid $(id -u "$name"))"
    fi
    if [[ $sudo == 1 ]]; then
        usermod -aG sudo "$name"
        info "$name added to the sudo group (sudo needs a password: wsl -u root -- passwd $name)"
    fi

    # Default user in /etc/wsl.conf (keeps every other line).
    [[ -f /etc/wsl.conf ]] || install -m 0644 "$DEVBOX_SHARE/wsl.conf" /etc/wsl.conf
    "${PYLIB[@]}" ini-set /etc/wsl.conf user default "$name"
    chown -h root:root /etc/wsl.conf
    chmod 0644 /etc/wsl.conf

    # Lock password login for root (wsl.exe -u root still works: it does not use passwords).
    passwd -l root >/dev/null

    local home group
    home=$(user_home "$name")
    group=$(user_group "$name")
    # Maven user settings: copy the managed global settings when the user has none yet. Written
    # as the user and never through a symbolic link (audit M1, issue #58).
    if [[ -f /etc/maven/settings.xml ]] && user_path_safe "$name" "$home/.m2/settings.xml" &&
        [[ ! -e $home/.m2/settings.xml ]]; then
        if user_mkdir "$name" 0700 "$home/.m2" &&
            { user_install "$name" /etc/maven/settings.xml "$home/.m2/settings.xml" 0600 || [[ $? == 1 ]]; }; then
            mkdir -p "$DEVBOX_STATE"
            sha256sum < /etc/maven/settings.xml | cut -d' ' -f1 > "$DEVBOX_STATE/m2-settings.sha256"
        fi
    fi
    # Secrets belong to the default user.
    if [[ -d $KILO_ETC/secrets && ! -L $KILO_ETC/secrets ]]; then
        chown -h root:"$group" "$KILO_ETC/secrets"
        chmod 0750 "$KILO_ETC/secrets"
        find "$KILO_ETC/secrets" -maxdepth 1 -type f -exec chown -h "$name:$group" {} + -exec chmod 0400 {} +
    fi
    mkdir -p "$DEVBOX_STATE"
    printf '%s\n' "$name" > "$DEVBOX_STATE/default-user"
    [[ ${#REFUSED[@]} -eq 0 ]] || die 1 "create-user: refused to write ${REFUSED[*]} (symbolic link in the home directory)"
    info "default user: $name (restart the distro for wsl.conf to take effect: wsl --terminate <distro>)"
}
