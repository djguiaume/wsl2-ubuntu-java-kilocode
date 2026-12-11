# Hardening baseline and exceptions

Issue #31. `build/scripts/harden.sh` applies a CIS Level 1 style baseline (Ubuntu Linux
benchmark areas) at image build time, with the files of `build/hardening/`. The build fails if
the audit part finds world-writable files, world-writable directories without the sticky bit,
unowned files, empty passwords or a second UID 0 account. The WSL-specific isolation settings
(`/etc/wsl.conf`) are a separate baseline, checked by `devbox check` ([drift-check.md](drift-check.md)).

## Applied

| Area | What | File |
|---|---|---|
| Filesystem modules | `cramfs`, `freevxfs`, `hfs`, `hfsplus`, `jffs2`, `squashfs`, `udf`, `usb-storage` disabled | `/etc/modprobe.d/devbox-cis.conf` |
| Process hardening | ASLR (`randomize_va_space=2`), `fs.suid_dumpable=0`, `ptrace_scope=1`, `kptr_restrict=1`, `dmesg_restrict=1`, protected hard/symlinks. These are kernel-wide settings: on WSL2 they apply to the shared VM kernel, see [below](#kernel-parameters-on-the-shared-wsl2-kernel) | `/etc/sysctl.d/60-devbox-cis.conf` |
| Core dumps | `* hard core 0`, systemd-coredump `Storage=none` | `limits.d`, `coredump.conf.d` |
| Services | legacy clients/servers purged if present (telnet, rsh, talk, nis, ftp, ldap-utils, openssh-server, avahi, cups, rpcbind, xinetd) | |
| Banners | `/etc/issue`, `/etc/issue.net`, `/etc/motd`; Ubuntu news/help motd removed | `banner.txt` |
| Passwords | `PASS_MAX_DAYS 365`, `PASS_MIN_DAYS 1`, `PASS_WARN_AGE 7`, `ENCRYPT_METHOD YESCRYPT`, pwquality `minlen 14`, `minclass 4`, faillock `deny 5` / `unlock_time 900`, inactive accounts locked after 30 days | `login.defs`, `pwquality.conf.d`, `faillock.conf` |
| umask | `027` in `login.defs` and `/etc/profile.d/60-devbox-umask.sh` | |
| sudo | `use_pty`, `logfile=/var/log/sudo.log`, `timestamp_timeout=15` | `/etc/sudoers.d/60-devbox-cis` |
| su | restricted to the (empty) group `sugroup` through `pam_wheel` | `/etc/pam.d/su` |
| Logging | journald persistent, compressed, 200 MB max | `journald.conf.d` |
| Account files | `/etc/passwd`, `/etc/group` 0644; `/etc/shadow`, `/etc/gshadow` 0640 root:shadow; backups 0600; `/root` 0700; new homes 0750 (`HOME_MODE`) | |
| Root | password login locked (`passwd -l root`); `devbox create-user` locks it again | |
| Audit at build | no world-writable files, no world-writable directory without sticky bit, no unowned files, no empty password, no extra UID 0 | |

## Exceptions (do not apply to a WSL2 distro, or deliberately changed)

| Benchmark area | Status | Reason |
|---|---|---|
| Separate partitions for `/tmp`, `/var`, `/var/log`, `/home` with `nodev`/`nosuid`/`noexec` | Not applicable | A WSL2 distro is one ext4 virtual disk (`ext4.vhdx`) mounted by the WSL VM; the distro cannot define partitions |
| Bootloader password, boot settings, kernel command line | Not applicable | WSL2 boots a Microsoft-provided kernel without a bootloader; kernel parameters belong to `.wslconfig` on the Windows side |
| AppArmor / SELinux enforcing | Not applicable | The WSL2 kernel does not enable an LSM for distros; isolation is provided by the Hyper-V VM and `/etc/wsl.conf` |
| auditd and audit rules | Not applied | The WSL2 kernel has no audit subsystem for distros; activity logging belongs to the Windows host (EDR) and the network proxy |
| Network kernel parameters (`net.ipv4.*`: redirects, source routing, rp_filter, SYN cookies, IPv6 RA) | Not applied | All WSL2 distros share one kernel and network stack: setting them would change every distro of the user. In mirrored networking mode the Windows firewall applies |
| Host firewall (ufw / nftables) | Not applied | Same shared network stack; filtering is done by the Hyper-V firewall and the enterprise proxy ([host-policy.md](host-policy.md)) |
| Kernel module blacklists | Applied, no effect today | The shared WSL2 kernel does not load modules from the distro; kept for the future Linux (`toolbox-oci`) use |
| Time synchronisation (chrony / timesyncd) | Disabled | WSL2 synchronises the clock from the host; `systemd-timesyncd` is masked |
| GDM / desktop settings | Not applicable | No desktop; `[gpu] enabled=false`, WSLg off (`guiApplications=false`) |
| SSH server settings | Not applicable | No SSH server installed (purged); IDEs connect through `wsl.exe` |
| AIDE (file integrity) | Not applied | The image is immutable and replaced on upgrade; integrity is given by the signed `.wsl` and `devbox check` for the isolation files |
| Password expiry for the default user | Applied, low impact | The default user logs in through `wsl.exe` without a password; expiry only matters for `sudo` (the user has no sudo by default) |
| Root account locked | Deliberate deviation in effect | `wsl.exe -u root` does not use passwords: the Windows user can always become root in their own distro. The distro is a per-user workspace, the trust boundary is the Windows account, not root inside the distro |
| cron / at restrictions | Not applied | Neither `cron` nor `at` is installed |
| Login banner on SSH | Not applicable | No SSH server |

## Kernel parameters on the shared WSL2 kernel

All WSL2 distros of a user run on one Linux kernel in one virtual machine. A sysctl is not scoped
to a distro: writing it changes the value for every distro running in that VM, until the VM stops
or another distro writes a different value. DevBox therefore avoids shared-kernel settings that
could change how other distros work (network parameters), and keeps only settings that make the
kernel stricter.

`build/hardening/sysctl-cis.conf` is installed as `/etc/sysctl.d/60-devbox-cis.conf` and applied
by `systemd-sysctl` each time the DevBox distro starts. It sets exactly these keys, and no
`net.*` key:

| Key | Value | Effect on WSL2 |
|-----|-------|----------------|
| `kernel.randomize_va_space` | `2` | Applies to the whole VM. Usually already `2` (kernel default), so no change. |
| `fs.suid_dumpable` | `0` | Applies to the whole VM. Usually already `0` (kernel default), so no change. |
| `kernel.yama.ptrace_scope` | `1` | Applies to the whole VM if the WSL kernel is built with Yama; otherwise the key does not exist and the line is a no-op (`systemd-sysctl` logs a warning). |
| `kernel.kptr_restrict` | `1` | Applies to the whole VM. |
| `kernel.dmesg_restrict` | `1` | Applies to the whole VM. |
| `fs.protected_hardlinks` | `1` | Applies to the whole VM. Usually already `1` (set by systemd defaults). |
| `fs.protected_symlinks` | `1` | Applies to the whole VM. Usually already `1` (set by systemd defaults). |

Why they are kept: every value only makes the kernel stricter, and stock Ubuntu releases set the
same values through their own `sysctl.d` files, so another Ubuntu distro of the user normally runs
with them anyway. They can make a non-Ubuntu distro of the same user stricter while DevBox is
running (for example a tool that needs `ptrace` of non-child processes or reads `dmesg` as a
normal user). Which keys exist and their defaults depend on the Microsoft WSL kernel version;
check with `sysctl kernel.yama.ptrace_scope kernel.kptr_restrict kernel.dmesg_restrict` on a pilot
machine ([pilot/findings.md](pilot/findings.md)).

Network parameters (`net.*`) stay out of the file because they would change the network behaviour
of every distro, and in mirrored mode the Windows network stack decides anyway.

## Changing the baseline

Edit `build/scripts/harden.sh` or `build/hardening/*`, rebuild (`make oci`) and run `make test`.
Add any new exception to the table above with the reason.
