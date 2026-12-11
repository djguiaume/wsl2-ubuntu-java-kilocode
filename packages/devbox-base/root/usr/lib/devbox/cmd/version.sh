# shellcheck shell=bash
main_version() {
    [[ -r /etc/devbox-release ]] || die 1 "/etc/devbox-release is missing"
    cat /etc/devbox-release
}
