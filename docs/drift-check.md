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
| `kilo:project-config-disabled` | `KILO_DISABLE_PROJECT_CONFIG=1` in `/etc/environment` and `/etc/profile.d/devbox-kilo.sh`, and not overridden with another value in the caller's environment: a cloned repository cannot define MCP servers or permissions (audit M2) |
| `kilo:mcp-unmanaged` | no MCP server in the user's global Kilo configuration (`~/.config/kilo/{config,kilo,opencode}.json[c]`, `KILO_CONFIG`) that `/etc/kilo/kilo.jsonc` does not define (entries that only set `"enabled": false` are ignored). As root: the default user's files, read with that user's rights |
| `network:egress-restriction` | `info` when `devbox.json` `network.egressAllow` is not set; otherwise the drop-in is loaded by systemd for the default user's slice (cgroup v2, systemd running). See [host-policy.md](host-policy.md#per-distro-egress-restriction-devboxjson-networkegressallow) |

`devbox selftest` adds `kilo:mcp-managed-only` (effective configuration from `kilo debug config`)
and `kilo:project-config-ignored` (a `kilo.json` with a probe MCP server in a temporary working
directory must not be loaded).

Exit code: 0 when every check passes, 1 otherwise (2 for a usage error).

## Output

Human readable (default):

```
[ OK ] wsl.conf:automount.enabled      false
[FAIL] wsl.conf:interop.enabled        expected false, found true
...
Result: FAILED
```

Informational results are printed as `[INFO]` and never fail the check.

## Machine-readable report (`check --json`)

`devbox check --json` (and `devbox selftest --json`) prints one JSON object on one line, for
management tooling (issue #61, audit M4). The format is stable: fields are only added, never
renamed or removed, within one `schemaVersion`.

```json
{
  "schemaVersion": 1,
  "command": "check",
  "hostname": "LAPTOP-1234",
  "timestamp": "2026-12-11T09:30:00Z",
  "distro": "DevBox-0.1.0",
  "wsl": true,
  "kernel": "6.6.87.2-microsoft-standard-WSL2",
  "runAs": "root",
  "defaultUser": "john-doe",
  "image": { "version": "0.1.0", "buildDate": "2026-12-10T00:00:00Z", "gitSha": "9a2595e1c0de", "ubuntuVersion": "26.04" },
  "components": { "TEMURIN8_VERSION": "8u514-b01", "KILO_VERSION": "7.8.40", "...": "..." },
  "packages": { "devbox-base": "0.1.0", "devbox-java": "0.1.0", "devbox-kilo": "0.1.0", "devbox-org-config": "0.1.0" },
  "appliedConfig": { "source": "stdin", "date": "2026-12-11T09:00:00Z", "sha256": "..." },
  "ok": false,
  "status": "fail",
  "checks": [
    { "name": "wsl.conf:interop.enabled", "ok": false, "status": "fail", "detail": "expected false, found true" },
    { "name": "network:egress-restriction", "ok": true, "status": "info", "detail": "not configured ..." }
  ]
}
```

| Field | Meaning |
|-------|---------|
| `schemaVersion` | `1`. Incremented only for an incompatible change |
| `command` | `check` or `selftest` |
| `hostname`, `timestamp` | `uname -n` inside the distro (with mirrored networking: the Windows host name), UTC time of the run |
| `distro`, `wsl`, `kernel` | `WSL_DISTRO_NAME` (`null` outside WSL), whether it runs under WSL, kernel release |
| `runAs`, `defaultUser` | user that ran the check, `[user] default=` of `/etc/wsl.conf` (`null` if unset) |
| `image` | from `/etc/devbox-release` (`devbox version`): image version, build date, git commit, Ubuntu version |
| `components` | the other `*_VERSION` lines of `/etc/devbox-release` (JDKs, Maven, Kilo, apt snapshot) |
| `packages` | installed `devbox-*` package versions (differ from `image.version` after an in-place package update) |
| `appliedConfig` | last `devbox apply-config`: source, date, SHA-256 of the applied files (`null` if never applied) |
| `ok`, `status` | `true`/`pass` when every check passes, `false`/`fail` otherwise |
| `checks[]` | `name`, `ok`, `status` (`pass`, `fail` or `info`; `info` counts as ok) and `detail` |

`ok` and `checks[].ok`/`name`/`detail` are the fields of the earlier format and keep their
meaning. A Windows scheduled task that runs this command and stores the result for the device
management agent is provided by the installer.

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
