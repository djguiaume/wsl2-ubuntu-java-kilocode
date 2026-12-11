# shellcheck shell=sh
# `jdk` shell function (sourced by /etc/profile.d/devbox-java.sh and /etc/bash.bashrc).
#   jdk use <8|17|21>   switch JAVA_HOME and PATH of the current shell
#   jdk list            list the installed JDKs; other sub-commands run /usr/bin/jdk
jdk() {
    if [ "${1:-}" = use ]; then
        case "${2:-}" in
            8 | 17 | 21) ;;
            *) echo "usage: jdk use <8|17|21>" >&2; return 2 ;;
        esac
        if [ ! -x "/usr/lib/jvm/temurin-$2/bin/java" ]; then
            echo "jdk: Temurin $2 is not installed" >&2
            return 1
        fi
        JAVA_HOME=/usr/lib/jvm/temurin-$2
        export JAVA_HOME
        PATH=$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '^/usr/lib/jvm/' | paste -sd: -)
        PATH="$JAVA_HOME/bin${PATH:+:$PATH}"
        export PATH
        command jdk current
        return 0
    fi
    command jdk "$@"
}
