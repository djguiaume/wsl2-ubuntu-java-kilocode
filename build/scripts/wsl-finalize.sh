#!/bin/bash
# WSL stage: isolation baseline, distribution settings, systemd tuning (issues #7, #29).
# Usage: wsl-finalize.sh <build/wsl dir>
set -euo pipefail
src=$1

# /etc/wsl.conf from the devbox-base baseline (the [user] default is set at install time).
install -m 0644 -o root -g root /usr/share/devbox/wsl.conf /etc/wsl.conf
install -m 0644 "$src/wsl-distribution.conf" /etc/wsl-distribution.conf
install -d -m 0755 /usr/lib/wsl
install -m 0755 "$src/devbox-oobe.sh" /usr/lib/wsl/devbox-oobe.sh
python3 -I "$src/make-icon.py" /usr/lib/wsl/devbox.ico
chmod 0644 /usr/lib/wsl/devbox.ico

# systemd units that make no sense (or block) in WSL.
for unit in systemd-firstboot.service console-getty.service getty@tty1.service \
    serial-getty@ttyS0.service systemd-networkd-wait-online.service \
    systemd-timesyncd.service systemd-time-wait-sync.service; do
    ln -sfn /dev/null "/etc/systemd/system/$unit"
done
systemctl set-default multi-user.target >/dev/null 2>&1 || true

# Identity of the build container must not leak into every installed distro.
: > /etc/machine-id
chmod 0444 /etc/machine-id
if [[ -f /var/lib/dbus/machine-id && ! -L /var/lib/dbus/machine-id ]]; then
    rm -f /var/lib/dbus/machine-id
fi
rm -f /etc/ssh/ssh_host_*
rm -f /var/lib/systemd/random-seed /var/lib/systemd/credential.secret
echo "wsl-finalize: done"
