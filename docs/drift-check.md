# Isolation drift check (`devbox check`)

Issue #33. `devbox check` compares the running distro with the isolation baseline of
[architecture.md](architecture.md#isolation-baseline-etcwslconf) and reports any drift, for
example a user (or root inside the distro) re-enabling Windows drive mounts or interop.
`devbox selftest` runs the same checks plus the toolchain checks (#26).

## Checks

| Name | Passes when |
|---|---|
| `wsl.conf:file` | `/etc/wsl.conf` exists, `root:root`, not group/other writable |
| `wsl.conf:boot.systemd` | `true` |
| `wsl.conf:automount.enabled`, `automount.mountFsTab` | `false` |
| `wsl.conf:interop.enabled`, `interop.appendWindowsPath` | `false` |
| `wsl.conf:gpu.enabled` | `false` |
| `wsl.conf:user.default` | set, exists, not root / UID 0 |
| `runtime:windows-mounts` | no `drvfs`/`9p`/`virtiofs` mount under `/mnt/<letter>` and `/mnt/c` not a mount point |
| `runtime:interop` | `WSLInterop` binfmt entries not enabled and `cmd.exe` not in `PATH` |
| `runtime:windows-path` | no `/mnt/<letter>/`, `Windows` or `System32` entry in `PATH` |
| `runtime:environment` | informational: WSL or not (the runtime checks prove the settings are in effect only under WSL, because `wsl.conf` is read at distro start) |
| `root:password-locked` | root password locked (only when run as root, needs `/etc/shadow`) |
| `kilo:managed-config` | `/etc/kilo/kilo.jsonc` root-owned, not writable by others, valid, `autoupdate=false`, `share=disabled` |
| `kilo:offline-env` | `KILO_TELEMETRY_LEVEL=off`, `KILO_DISABLE_MODELS_FETCH=1`, `KILO_DISABLE_AUTOUPDATE=1` in `/etc/environment` and `/etc/profile.d/devbox-kilo.sh` |
| `kilo:no-override-env` | neither `KILO_PERMISSION` nor `KILO_CONFIG_CONTENT` set (environment, `/etc/environment`, `/etc/profile.d`) |

Exit code: 0 when every check passes, 1 otherwise (2 for a usage error).

## Output

Human readable (default):

```
[ OK ] wsl.conf:automount.enabled      false
[FAIL] wsl.conf:interop.enabled        expected false, found true
...
Result: FAILED
```

Machine readable (`--json`), one line:

```json
{"ok":false,"checks":[{"name":"wsl.conf:interop.enabled","ok":false,"detail":"expected false, found true"}, ...]}
```

## Running it from management tooling

The check runs inside the distro; management tooling on Windows starts it through `wsl.exe`
in the user's context (WSL distros are per user, so the tool must run as the signed-in user,
for example an Intune remediation script or a scheduled task "run only when user is logged on").

```powershell
# Detection script (Intune proactive remediation / scheduled task), PowerShell
$distros = (wsl.exe --list --quiet) -replace "`0", '' | Where-Object { $_ -like 'DevBox*' }
$failed = $false
foreach ($d in $distros) {
    $out = wsl.exe -d $d -u root -- devbox check --json
    $r = $out | ConvertFrom-Json
    if (-not $r.ok) {
        $failed = $true
        $bad = ($r.checks | Where-Object { -not $_.ok } | ForEach-Object { $_.name }) -join ', '
        Write-Output "$d drift: $bad"
    }
}
if ($failed) { exit 1 } else { Write-Output 'no drift'; exit 0 }
```

Notes:

- `wsl.exe -d <distro> -u root -- devbox check --json` starts the distro if it is stopped
  (a few seconds) and adds the `root:password-locked` check. Without `-u root` it runs as the
  default user.
- A stopped distro has not applied a modified `wsl.conf` yet: the `wsl.conf:*` checks catch the
  change before it takes effect, the `runtime:*` checks catch it after a restart.
- Remediation: re-run the installer (`Install-DevBox.ps1`, reconfigure mode) or restore
  `/etc/wsl.conf` from `/usr/share/devbox/wsl.conf` keeping the `[user] default=` line, then
  `wsl --terminate <distro>`.
- The Windows-side controls (WSL policies for automount/interop, `.wslconfig`) are described in
  [host-policy.md](host-policy.md); a host policy that disables interop is the stronger control
  because a root user in the distro can edit `/etc/wsl.conf`.
