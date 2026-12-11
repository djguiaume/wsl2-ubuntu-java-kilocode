#!/bin/bash
# First-run (OOBE) script of the toolbox distro, run by WSL as root on the first interactive launch.
# The companion installer normally creates the default user beforehand with `devbox create-user`;
# in that case there is nothing to do.
set -uo pipefail

current=$(python3 -I /usr/lib/devbox/devboxlib.py ini-get /etc/wsl.conf user default 2>/dev/null || true)
if [[ -n $current ]] && getent passwd "$current" >/dev/null; then
    exit 0
fi

echo "DevBox first start: create your Linux user (no password is needed to log in)."
for _ in 1 2 3 4 5; do
    read -r -p "Linux user name (lowercase, e.g. ${USERNAME:-dev}): " name || exit 1
    name=${name,,}
    if devbox create-user "$name"; then
        echo "User $name created. It becomes the default user at the next start of the distro."
        exit 0
    fi
done
echo "No user created. Run 'devbox create-user <name>' as root." >&2
exit 1
