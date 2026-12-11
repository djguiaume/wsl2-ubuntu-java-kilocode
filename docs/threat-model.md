# Threat model

What DevBox protects, against whom, and what it leaves to the Windows host. Read this before
relying on DevBox in restricted enterprise environments. Audit finding H3.

## In one sentence

DevBox is a **configuration baseline** that stops accidental crossings between the distro and
Windows and constrains the AI assistant and the builds running as the non-root Linux user. It is
**not a security boundary against the Windows user**, who is an administrator of the machine and
can always become root in the distro.

## Who is trusted

| Actor | Trust | Why |
|-------|-------|-----|
| The Windows user (the developer) | Trusted | Owns the distro, is usually a local administrator, and can run `wsl -d <distro> -u root` without a password. No control in DevBox can be enforced against them. |
| IT (bundle preparation, signing, host policies) | Trusted | Seals the bundle and decides the configuration. |
| The release workflow of this repository | Trusted for origin | Verified through the cosign signature and the IT seal ([signing.md](signing.md)). |
| Processes of the non-root Linux user: the Kilo assistant, its shell tool, Maven builds and plugins, test code, cloned projects | **Contained** | They may act on a poisoned prompt or a malicious dependency. This is the containment target. |
| Other WSL distros of the same user | Not managed | DevBox changes nothing in them by default and cannot protect against them. |

## What is contained

For processes of the non-root user inside the DevBox distro:

- No Windows drives (`/mnt/c` and others are not mounted).
- No Windows executables (interop off) and no Windows `PATH`.
- No root: the user has no sudo, root password login is locked, `su` is restricted.
  `devbox apply-config` writes into the user's home as the user and refuses symlinks, so a planted
  link cannot turn a root write into a privilege escalation (finding M1).
- The managed Kilo configuration in `/etc/kilo` is root-owned. `KILO_DISABLE_PROJECT_CONFIG=1`
  is set system-wide, so a cloned repository cannot add MCP servers or permissions through its
  own `kilo.json` or `.kilo/` folder.
- Optional: outbound connections restricted to an allow list (`network.egressAllow` in
  `devbox.json`, systemd IP address filtering on the user slices). **Not yet tested on the WSL2
  kernel**; see [Residual risks](#residual-risks).

Kilo's command rules (`permission.bash` patterns) are **usability guardrails**, not containment.
A denied `curl` can be replaced by `python3`, `git`, `java` or `bash -c`. Network containment comes
from the egress controls below.

## What is not contained

| Path | Why it stays open | What closes it, if anything |
|------|-------------------|-----------------------------|
| Root in the distro through `wsl -d <distro> -u root` | WSL gives every Windows user root in their own distros without a password. Root can re-enable interop and drive mounts in `/etc/wsl.conf`. | Nothing in the distro. `devbox check` detects the drift afterwards (scheduled drift check, [drift-check.md](drift-check.md)); Defender for Endpoint can alert. |
| Windows reading and writing the distro through `\\wsl.localhost\<distro>` | Built into WSL; any Windows process of the user can read the home directory and `/etc/kilo/secrets/`. | Nothing. Treat the distro's content as readable by the Windows user and their processes. |
| Network egress | DevBox does not filter the shared network stack. Without host controls, any process can reach any host the Windows machine can reach. | Hyper-V firewall default-deny with an allow list ([host-policy.md](host-policy.md#3-network-egress-for-the-wsl-vm-hyper-v-firewall)), the enterprise proxy, and optionally `network.egressAllow`. |
| Other WSL distros of the user | All WSL2 distros of a user run in one virtual machine and share its kernel, network stack and `.wslconfig`. A process in another distro is outside DevBox's reach. | WSL host policies limit what users can configure; they do not separate distros. |
| Windows loopback services (mirrored networking) | See [below](#mirrored-networking-and-loopback). | Hyper-V firewall loopback setting. |

## Scope of each control

Developers are administrators and may run other distros, so by default DevBox changes nothing
outside its own distro.

| Control | Where it lives | Scope | Effect on other distros |
|---------|----------------|-------|-------------------------|
| No drive mounts, no Windows executables, no Windows `PATH`, GPU off, non-root default user | `/etc/wsl.conf` in the distro | This distro only | None |
| Kilo, Maven, proxy, CA and apt mirror configuration; `KILO_DISABLE_PROJECT_CONFIG=1` | Files in the distro | This distro only | None |
| Egress allow list for the user's processes (`network.egressAllow`, optional) | systemd user slices in the distro | Processes of the non-root user in this distro | None (root and other distros are not filtered) |
| `networkingMode`, `dnsTunneling`, `autoProxy`, `guiApplications` | `%UserProfile%\.wslconfig` | Every distro of the user | **None by default**: the installer leaves `.wslconfig` untouched (`wslconfig.manage: false`). If IT opts in with `manage: true`, the keys apply to every distro of the user. |
| Kernel parameters (`kernel.*`, `fs.*` sysctl) | `/etc/sysctl.d/60-devbox-cis.conf` | Shared VM kernel | Set on the shared kernel at distro start, so they apply to every running distro, or are no-ops; see [hardening-exceptions.md](hardening-exceptions.md#kernel-parameters-on-the-shared-wsl2-kernel) |
| WSL host policies | `HKLM\Software\Policies\WSL` | Whole machine | Optional, applied by IT, not by the installer. The installer warns when they are absent. |
| Hyper-V firewall rules | Windows, per WSL virtual machine | Every distro of the user | Optional, applied by IT. The installer warns when default-deny is absent. |
| Network egress filtering on the host | Shared network stack of the WSL virtual machine | Cannot be scoped to one distro | A rule set on Windows or inside any distro applies to all |

## Mirrored networking and loopback

In `mirrored` networking mode the distro shares the Windows network interfaces, including
loopback. A process in the distro can connect to a service that listens only on `127.0.0.1` on
Windows (a local admin console, a debug port, a database started by another tool), and Windows
processes can reach services listening in the distro. In NAT mode Windows loopback services are
not reachable from the distro by default.

Mirrored mode is still recommended because it applies the Hyper-V firewall and the host proxy and
DNS consistently. Close the loopback path with the Hyper-V firewall setting for the WSL virtual
machine:

```powershell
Set-NetFirewallHyperVVMSetting -Name '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -LoopbackEnabled False
```

Deploy it with the other Hyper-V firewall settings ([host-policy.md](host-policy.md)).
**Needs validation on a real machine**: check that a Windows service bound to `127.0.0.1` is no
longer reachable from the distro and that VS Code Remote WSL still connects.

DevBox no longer sets `networkingMode` itself (`.wslconfig` is untouched by default). The mode in
effect is the user's own setting or the one locked by the `DefaultNetworkingMode` host policy.

## Prerequisites for restricted enterprise environments

The containment claims above hold only with these host controls in place:

1. WSL host policies from [host-policy.md](host-policy.md) (no WSL1, no custom kernel, no debug
   shell, locked networking and firewall user settings).
2. Hyper-V firewall default-deny outbound for the WSL virtual machine, with an allow list for the
   LLM gateway, repository managers and proxy, and loopback disabled.
3. A signed, sealed bundle installed with signature verification on (the default).
4. The scheduled drift check (`devbox check --json`) collected by device management.

The installer warns when 1 or 2 are missing. It does not apply them: they need administrator
rights and affect every distro.

## Residual risks

| Risk | Impact | Mitigation |
|------|--------|------------|
| The developer, or malware running as the developer on Windows, turns the baseline off as root | Interop and drive mounts back on; assistant no longer constrained | Drift check, EDR, user awareness. Accepted: the developer is trusted. |
| No host firewall applied | Assistant and builds can send data to any reachable host | Make the firewall a prerequisite; installer warning; proxy logs |
| `network.egressAllow` untested on the WSL2 kernel | Filter may silently not apply (missing cgroup BPF support) | Validate in the pilot ([pilot/findings.md](pilot/findings.md)); keep the host firewall as the primary control |
| LLM API key readable by every process of the user | Key can be used outside Kilo or exfiltrated | Personal, short-lived keys; rotation ([admin-guide.md](admin-guide.md#llm-api-keys)) |
| Another distro of the user is compromised | Shares the VM, kernel and network with DevBox | Host policies; out of DevBox's scope |
| Windows processes read the distro through `\\wsl.localhost` | Source code and secrets visible to Windows-side tools | Host EDR and disk encryption ([admin-guide.md](admin-guide.md#data-protection)) |
| Kilo command rules bypassed with another interpreter | Commands run that the rules seem to deny | Treat rules as guardrails; rely on egress controls |
| Isolation never exercised on a real WSL2 machine | Claims rest on design reasoning | Pilot validation table ([pilot/findings.md](pilot/findings.md)) |
