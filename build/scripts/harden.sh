#!/bin/bash
# CIS Level 1 style baseline applied at image build time (issue #31).
# Controls that do not apply to a WSL2 distro are listed with reasons in
# docs/hardening-exceptions.md. Each block below names the benchmark area it implements.
# Usage: harden.sh <hardening-files-dir>   (build/hardening)
set -euo pipefail
files=$1
log() { echo "harden: $*"; }

# --- Filesystem: disable unused filesystem kernel modules (modprobe policy) -------------------
install -D -m 0644 "$files/modprobe-cis.conf" /etc/modprobe.d/devbox-cis.conf
log "unused filesystems and usb-storage disabled in modprobe.d"

# --- Process hardening: core dumps, ASLR, ptrace, kernel pointers --------------------------
install -D -m 0644 "$files/sysctl-cis.conf" /etc/sysctl.d/60-devbox-cis.conf
install -d -m 0755 /etc/security/limits.d
printf '* hard core 0\n' > /etc/security/limits.d/60-devbox-cis.conf
chmod 0644 /etc/security/limits.d/60-devbox-cis.conf
install -d -m 0755 /etc/systemd/coredump.conf.d
printf '[Coredump]\nStorage=none\nProcessSizeMax=0\n' > /etc/systemd/coredump.conf.d/60-devbox-cis.conf
log "core dumps disabled, sysctl baseline installed"

# --- Services: no legacy clients/servers ----------------------------------------------------
for p in telnet rsh-client rsh-redone-client talk nis ftp tnftp inetutils-telnet ldap-utils \
    openssh-server avahi-daemon cups rpcbind xinetd; do
    if [[ $(dpkg-query -W -f='${Status}' "$p" 2>/dev/null) == *'ok installed'* ]]; then
        log "removing $p"
        apt-get purge -y -qq "$p" >/dev/null
    fi
done

# --- Warning banners --------------------------------------------------------------------
for f in /etc/issue /etc/issue.net; do
    install -m 0644 "$files/banner.txt" "$f"
done
install -m 0644 "$files/banner.txt" /etc/motd
rm -f /etc/update-motd.d/*-help-text /etc/update-motd.d/*-motd-news 2>/dev/null || true
log "login banners set"

# --- Password and account policy (login.defs, pwquality, faillock) ------------------------
sed -i -E \
    -e 's/^#?\s*PASS_MAX_DAYS\s+.*/PASS_MAX_DAYS\t365/' \
    -e 's/^#?\s*PASS_MIN_DAYS\s+.*/PASS_MIN_DAYS\t1/' \
    -e 's/^#?\s*PASS_WARN_AGE\s+.*/PASS_WARN_AGE\t7/' \
    -e 's/^#?\s*UMASK\s+.*/UMASK\t\t027/' \
    -e 's/^#?\s*ENCRYPT_METHOD\s+.*/ENCRYPT_METHOD YESCRYPT/' \
    /etc/login.defs
grep -q '^ENCRYPT_METHOD' /etc/login.defs || echo 'ENCRYPT_METHOD YESCRYPT' >> /etc/login.defs
install -d -m 0755 /etc/security/pwquality.conf.d
install -m 0644 "$files/pwquality-cis.conf" /etc/security/pwquality.conf.d/60-devbox-cis.conf
if [[ -f /etc/security/faillock.conf ]]; then
    sed -i -E -e 's/^#?\s*deny\s*=.*/deny = 5/' -e 's/^#?\s*unlock_time\s*=.*/unlock_time = 900/' /etc/security/faillock.conf
fi
# Inactive accounts locked after 30 days past password expiry.
useradd -D -f 30
log "password policy set (login.defs, pwquality, faillock, inactive=30)"

# --- Default umask for login shells -------------------------------------------------------
printf '# CIS: restrictive default umask\numask 027\n' > /etc/profile.d/60-devbox-umask.sh
chmod 0644 /etc/profile.d/60-devbox-umask.sh

# --- sudo: pty and log file ------------------------------------------------------------------
if [[ -d /etc/sudoers.d ]]; then
    install -m 0440 "$files/sudoers-cis" /etc/sudoers.d/60-devbox-cis
    visudo -cq -f /etc/sudoers.d/60-devbox-cis
fi
# Only members of the sudo group may use su (pam_wheel).
if [[ -f /etc/pam.d/su ]] && ! grep -qE '^auth\s+required\s+pam_wheel.so' /etc/pam.d/su; then
    groupadd -f sugroup
    sed -i '/^# auth\s*required\s*pam_wheel.so$/a auth       required   pam_wheel.so use_uid group=sugroup' /etc/pam.d/su
    grep -qE '^auth\s+required\s+pam_wheel.so' /etc/pam.d/su ||
        echo 'auth       required   pam_wheel.so use_uid group=sugroup' >> /etc/pam.d/su
fi
log "sudo use_pty/logfile, su restricted to group sugroup (empty)"

# --- Logging: journald persistent and compressed ------------------------------------------
install -d -m 0755 /etc/systemd/journald.conf.d
printf '[Journal]\nStorage=persistent\nCompress=yes\nSystemMaxUse=200M\n' > /etc/systemd/journald.conf.d/60-devbox-cis.conf

# --- File permissions of account files and home directories --------------------------------
chown root:root /etc/passwd /etc/group /etc/passwd- /etc/group- 2>/dev/null || true
chmod 0644 /etc/passwd /etc/group
chmod 0600 /etc/passwd- /etc/group- 2>/dev/null || true
chown root:shadow /etc/shadow /etc/gshadow
chmod 0640 /etc/shadow /etc/gshadow
chmod 0600 /etc/shadow- /etc/gshadow- 2>/dev/null || true
chmod 0700 /root
sed -i -E 's/^#?\s*HOME_MODE\s+.*/HOME_MODE\t0750/' /etc/login.defs
grep -q '^HOME_MODE' /etc/login.defs || printf 'HOME_MODE\t0750\n' >> /etc/login.defs
log "account file permissions set, new homes 0750"

# --- Root account: password login locked, no empty passwords -----------------------------
passwd -l root >/dev/null
if [[ -n $(awk -F: '($2 == "") {print $1}' /etc/shadow) ]]; then
    echo "harden: accounts with empty passwords: $(awk -F: '($2 == "") {print $1}' /etc/shadow | tr '\n' ' ')" >&2
    exit 1
fi
if [[ -n $(awk -F: '($3 == 0 && $1 != "root") {print $1}' /etc/passwd) ]]; then
    echo "harden: UID 0 accounts other than root found" >&2
    exit 1
fi

# --- Audit: world-writable files without sticky bit, unowned files -----------------------
ww=$(find / -xdev \( -path /proc -o -path /sys -o -path /dev \) -prune -o \
    -type f -perm -0002 -print 2>/dev/null | head -n 20)
if [[ -n $ww ]]; then
    echo "harden: world-writable files found:" >&2
    echo "$ww" >&2
    exit 1
fi
wwd=$(find / -xdev \( -path /proc -o -path /sys -o -path /dev \) -prune -o \
    -type d -perm -0002 ! -perm -1000 -print 2>/dev/null | head -n 20)
if [[ -n $wwd ]]; then
    echo "harden: world-writable directories without sticky bit:" >&2
    echo "$wwd" >&2
    exit 1
fi
unowned=$(find / -xdev \( -path /proc -o -path /sys -o -path /dev \) -prune -o \
    \( -nouser -o -nogroup \) -print 2>/dev/null | head -n 20)
if [[ -n $unowned ]]; then
    echo "harden: unowned files found:" >&2
    echo "$unowned" >&2
    exit 1
fi
log "no world-writable or unowned files"
log "done"
