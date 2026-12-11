# Pilot findings

> **The pilot has not been run yet.** This file is a template: fill in every section at the end of
> the pilot (week 6 of the [pilot plan](plan.md)). Replace each _TODO_ and remove this note.

## Summary

- Dates: _TODO_ (start) to _TODO_ (end)
- DevBox versions used: _TODO_ (installed), _TODO_ (upgraded to)
- Participants: _TODO_ developers (_TODO_ VS Code, _TODO_ IntelliJ), IT administrator, security contact
- Decision: _TODO_ Go / No-go, with conditions
- Three most important learnings: _TODO_

## Results against the success criteria

| # | Criterion | Target | Result | Met? | Notes |
|---|-----------|--------|--------|------|-------|
| 1 | Install without help | ≥ 90 % | _TODO_ | | |
| 2 | Install time (median) | ≤ 15 min | _TODO_ | | |
| 3 | `devbox selftest` green after install and upgrade | 100 % | _TODO_ | | |
| 4 | Unexplained isolation drift | 0 | _TODO_ | | |
| 5 | Outbound connections outside the allow list | 0 | _TODO_ | | |
| 6 | Existing Maven builds pass | 100 % | _TODO_ | | |
| 7 | Build duration vs current environment | ≤ 120 % | _TODO_ | | |
| 8 | VS Code Remote WSL with Kilo working | ≥ 90 % | _TODO_ | | |
| 9 | IntelliJ users productive | ≥ 90 % | _TODO_ | | |
| 10 | Kilo sessions reaching the LLM | ≥ 95 % | _TODO_ | | |
| 11 | Upgrade without data loss | 100 % | _TODO_ | | |
| 12 | Blocking issues open at the end | 0 | _TODO_ | | |
| 13 | Keep using / satisfaction | ≥ 70 %, ≥ 3.5 / 5 | _TODO_ | | |

## Real-machine validations

| Item (from the PoC) | Result | Evidence / notes | Follow-up |
|---------------------|--------|------------------|-----------|
| Install as standard user (`--install --from-file`) | _TODO_ | | |
| `wsl --import` fallback | _TODO_ | | |
| Pre-check messages (old WSL, inbox WSL, non-English) | _TODO_ | | |
| `AllSigned` with the re-signed bundle | _TODO_ | | |
| VS Code script-less start-up, offline, interop/automount off | _TODO_ | | |
| IntelliJ Remote Development into WSL, offline | _TODO_ | | |
| IntelliJ fallback: Kilo CLI in a WSL terminal | _TODO_ | | |
| Host policies effective | _TODO_ | | |
| Hyper-V firewall egress rules | _TODO_ | | |
| Defender for Endpoint plug-in for WSL | _TODO_ | | |

## Security validations (audit finding H4)

Run on at least one Windows 11 machine and one managed machine with the host policies applied.
Collect the evidence with [Collect-Evidence.ps1](Collect-Evidence.ps1) before and after each
test, and attach the zip names in the Evidence column.

| Item | How to test | Expected | Result | Evidence |
|------|-------------|----------|--------|----------|
| Signature check fails closed | Change one byte of the `.wsl` image, then separately one file in `config/` and one in `ide/`, and run `.\Install-DevBox.ps1` | Install stops before touching WSL; nothing registered; reason in the log | _TODO_ | |
| Missing `cosign.exe` or seal | Remove `cosign.exe` (or the signed manifest) and run the installer without switches | Install stops; it continues only with `-SkipSignatureCheck`, which is logged as a warning | _TODO_ | |
| `.wslconfig` untouched by default | Hash `%UserProfile%\.wslconfig` (or note it is absent), install with the default `devbox.json` | Same hash after install, or still absent; no `.wslconfig.devbox-*.bak` created | _TODO_ | |
| Other distros unaffected | With a second distro installed (for example stock Ubuntu), record `wsl -l -v`, its `/etc/wsl.conf` and a test of `/mnt/c` and `cmd.exe` before and after the DevBox install | Second distro unchanged: same mounts, interop and settings | _TODO_ | |
| Host policy warning | Install on a machine without WSL host policies and without Hyper-V firewall default-deny | Installer prints a warning naming the missing controls; install continues | _TODO_ | |
| `apply-config` refuses symlinks | As the default user, replace `~/.vscode-server/server-env-setup` and `~/.m2/settings.xml` with symlinks to `/etc/shadow`, then run `.\Install-DevBox.ps1 -ConfigOnly` | Symlinks refused with a warning; `ls -l /etc/shadow` still `root:shadow` | _TODO_ | |
| Egress restriction (only if `network.egressAllow` is set) | As the default user: `curl` an allowed host and a non-allowed host; as root (`wsl -u root`): the same | User: allowed host works, other host blocked. Root: not filtered (documented). Record the WSL kernel version | _TODO_ | |
| Mirrored loopback closed | Start a listener on Windows `127.0.0.1:<port>`, connect from the distro, with and without `-LoopbackEnabled False` | Connection refused once loopback is disabled; VS Code Remote WSL still works | _TODO_ | |
| Kilo project configuration disabled | `echo $KILO_DISABLE_PROJECT_CONFIG` in a new shell; clone a test repository with `.kilo/` defining an MCP server and start `kilo` | Variable is `1`; the project MCP server is not started; `devbox selftest` stays green | _TODO_ | |
| Shared-kernel sysctl values | `sysctl kernel.yama.ptrace_scope kernel.kptr_restrict kernel.dmesg_restrict` in DevBox and in another distro | Values listed in [hardening-exceptions.md](../hardening-exceptions.md#kernel-parameters-on-the-shared-wsl2-kernel); note any key missing | _TODO_ | |
| Drift check task | Let the scheduled task run, then change `/etc/wsl.conf` as root (`interop enabled=true`) and wait for the next run | First run reports `ok: true`; after the change the output names `wsl.conf:interop.enabled`; output collected by device management | _TODO_ | |

## Issues raised

| Issue | Area | Severity | Status | Resolution |
|-------|------|----------|--------|------------|
| _TODO_ | | | | |

Totals by area and severity: _TODO_

## Survey results

| Area | Average (1-5) | Main comments |
|------|---------------|---------------|
| Installation | _TODO_ | |
| JDK switching and Maven | _TODO_ | |
| Kilo CLI | _TODO_ | |
| Kilo in VS Code | _TODO_ | |
| Kilo in IntelliJ | _TODO_ | |
| Performance | _TODO_ | |
| Documentation | _TODO_ | |

Would keep using DevBox: _TODO_ %

## What worked well

- _TODO_

## What must change before wider rollout

| Change | Owner | Target release |
|--------|-------|----------------|
| _TODO_ | | |

## Documentation updates

Changes needed in the user guide, admin guide and troubleshooting guide: _TODO_

## Recommendation

_TODO_: go / no-go, rollout scope and timeline, conditions.
