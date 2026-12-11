# WSL host policy pack (Intune and Group Policy)

Recommended Windows host policies for machines that run the DevBox distro in restricted
enterprise environments. They complement the in-distro isolation baseline
(`/etc/wsl.conf`, see [architecture.md](architecture.md#isolation-baseline-etcwslconf)) and the
drift check (`devbox check`, #33). The [threat model](threat-model.md) explains why these host
controls are prerequisites in restricted enterprise environments: the in-distro baseline alone
does not filter the network and cannot be enforced against the Windows user.

Scope and limits:

* WSL host policies are **machine** policies in `HKLM\Software\Policies\WSL`. Most of them only
  apply to the **Store (packaged) version of WSL**, which is also the only one that receives
  them; that is why inbox WSL is turned off.
* There is **no host policy for `/etc/wsl.conf`** (`[interop]`, `[automount]`): those keys live
  inside the distro and are enforced by the image, by the `devbox check` drift check and, where
  needed, by Defender for Endpoint detections.
* Exact names below come from the WSL ADMX/ADML published in the WSL repository
  ([`intune/WSL.admx`](https://github.com/microsoft/WSL/blob/master/intune/WSL.admx),
  [`intune/en-US/WSL.adml`](https://github.com/microsoft/WSL/blob/master/intune/en-US/WSL.adml),
  read on 2026-12-11) and from [Intune settings for WSL](https://learn.microsoft.com/windows/wsl/intune).

## 1. Deploy

* **Intune**: *Devices > Configuration > Create > New policy > Windows 10 and later > Settings
  catalog*, category **Windows Subsystem for Linux**
  ([Intune settings for WSL](https://learn.microsoft.com/windows/wsl/intune)). If a setting is
  not yet in the catalog of your tenant, import `WSL.admx`/`WSL.adml` as an *Imported
  administrative template* ([ADMX-backed policies](https://learn.microsoft.com/windows/client-management/understanding-admx-backed-policies)).
* **Group Policy**: copy `WSL.admx` to the Central Store (`\\<domain>\SYSVOL\<domain>\Policies\PolicyDefinitions`)
  and `WSL.adml` to its `en-US` folder; settings appear under *Computer Configuration >
  Administrative Templates > Windows Subsystem for Linux*.
* Registry result (for audit or for the installer's pre-flight check): `REG_DWORD` values under
  `HKLM\Software\Policies\WSL`, `1` = enabled/allowed, `0` = disabled.

## 2. Recommended settings

| Display name (Intune / GPO) | ADMX policy | Registry value (`HKLM\Software\Policies\WSL`) | Recommended | Why |
|---|---|---|---|---|
| Allow the Windows Subsystem For Linux | `AllowWSL` | `AllowWSL` | **Enabled** (1) on DevBox machines, Disabled elsewhere | Scope WSL to the developer device group |
| Allow the Inbox version of the Windows Subsystem For Linux | `AllowInboxWSL` | `AllowInboxWSL` | **Disabled** (0) | Only Store WSL honours the policies below and receives fixes; minimum WSL version is set by #5 |
| Allow WSL1 | `AllowWSL1` | `AllowWSL1` | **Disabled** (0) | WSL1 has no VM boundary; Defender plug-in only supports WSL2 |
| Allow custom kernel configuration | `CustomKernelUserSettingConfigurable` | `AllowKernelUserSetting` | **Disabled** (0) | Blocks `.wslconfig` `kernel=`; also unsupported by the Defender plug-in |
| Allow kernel command line configuration | `CustomKernelCommandLineUserSettingConfigurable` | `AllowKernelCommandLineUserSetting` | **Disabled** (0) | Blocks `kernelCommandLine=` |
| Allow custom system distribution configuration | `CustomSystemDistroUserSettingConfigurable` | `AllowSystemDistroUserSetting` | **Disabled** (0) | Blocks `systemDistro=` (WSLg system distro replacement) |
| Allow the debug shell | `AllowDebugShell` | `AllowDebugShell` | **Disabled** (0) | Blocks `wsl --debug-shell` (root shell in the utility VM). Temporarily re-enable only for Defender support (section 3) |
| Allow nested virtualization | `NestedVirtualizationUserSettingConfigurable` | `AllowNestedVirtualization` | **Disabled** (0) | Blocks `nestedVirtualization=`; no VMs inside the dev VM |
| Allow kernel debugging | `KernelDebugUserSettingConfigurable` | `AllowKernelDebugUserSetting` | **Disabled** (0) | Blocks `kernelDebugPort=` |
| Allow custom networking configuration | `CustomNetworkingUserSettingConfigurable` | `AllowNetworkingModeUserSetting` | **Disabled** (0) | Users cannot change `networkingMode` |
| Configure default networking mode | `DefaultNetworkingMode` | `DefaultNetworkingMode` | **Enabled**, `Mirrored` (3) on Windows 11 22H2+; `NAT` (1) otherwise | Mirrored mode applies the Hyper-V firewall and host proxy/DNS consistently. Values: None 0, NAT 1, Mirrored 3, Consomme 4 (Bridged deliberately absent) |
| Allow user setting firewall configuration | `FirewallUserSettingConfigurable` | `AllowFirewallUserSetting` | **Disabled** (0) | Users cannot set `firewall=false` (default `true`) |
| Allow passthrough disk mount | `AllowDiskMount` | `AllowDiskMount` | **Disabled** (0) | Blocks `wsl --mount` of physical disks |
| Allow WSL container | `AllowWSLContainer` | `AllowWSLContainer` | **Disabled** (0) unless a team needs Linux containers through WSL | The DevBox does not use WSL containers; note: disabling can break Windows apps that rely on them |
| Allow privileged WSL containers | `AllowWSLContainerPrivileged` | `AllowWSLContainerPrivileged` | **Disabled** (0) | If containers are allowed, no privileged mode or extra capabilities |
| Allowlist for WSL container registries | `WSLContainerRegistryAllowlist` | `HKLM\Software\Policies\WSL\WSLContainerRegistryAllowlist\AllowedRegistry*` (list) | **Enabled**, internal registry only | Image pulls only from the internal repository manager |

Mapping to the issue's list: WSL1 off (`AllowWSL1`), inbox WSL off (`AllowInboxWSL`), custom
kernel / command line / system distro off (three `*UserSettingConfigurable` policies), debug shell
off (`AllowDebugShell`), nested virtualization off, networking and firewall user settings locked
(`CustomNetworkingUserSettingConfigurable`, `FirewallUserSettingConfigurable`, plus
`DefaultNetworkingMode`), WSL containers restricted (`AllowWSLContainer`,
`AllowWSLContainerPrivileged`, `WSLContainerRegistryAllowlist`).

Verification on a client: `reg query HKLM\Software\Policies\WSL`, then try
`wsl --debug-shell` (must be refused) and a `.wslconfig` with `nestedVirtualization=true`
(the setting must not take effect). **Needs validation on a real machine.**

## 3. Network egress for the WSL VM (Hyper-V firewall)

The distro must reach only the internal LLM gateway, the Maven and apt repository managers and
the proxy. On Windows 11 22H2+ WSL traffic is filtered by the **Hyper-V firewall**
([docs](https://learn.microsoft.com/windows/security/operating-system-security/network-security/windows-firewall/hyper-v-firewall)),
configurable with Intune through the Firewall CSP (`MdmStore/HyperVVMSettings` and
`MdmStore/HyperVFirewallRules`, see the
[Firewall CSP](https://learn.microsoft.com/windows/client-management/mdm/firewall-csp)) or with
PowerShell. The WSL VM creator id is `{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}`.

```powershell
# Default deny outbound for WSL, then allow the internal endpoints (example values)
Set-NetFirewallHyperVVMSetting -Name '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -DefaultOutboundAction Block -DefaultInboundAction Block
New-NetFirewallHyperVRule -Name DevBox-LLM -DisplayName 'DevBox LLM gateway' -Direction Outbound `
  -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol TCP -RemoteAddresses 10.0.0.10 -RemotePorts 443
```

Keep `.wslconfig` `firewall=true` (locked by `FirewallUserSettingConfigurable`). Exact rule set
depends on the proxy design; **needs validation on a real machine**. This is the control that
makes Kilo's optional outbound calls harmless even if a user unsets the `KILO_*` variables
([kilo-cli.md](poc/kilo-cli.md)).

### Per-distro egress restriction (devbox.json network.egressAllow)

> **UNTESTED on the WSL2 kernel.** Validated only as generated files and with
> `systemd-analyze verify`, not on a real WSL2 distro. It needs systemd (the WSL image enables
> it), the unified cgroup v2 hierarchy and cgroup BPF programs (`CONFIG_CGROUP_BPF`) in the
> Microsoft kernel. When one of them is missing, systemd silently skips the filter. Run
> `devbox check` and test a blocked connection before relying on it.

The Hyper-V firewall above applies to the whole WSL virtual machine, so it also applies to every
other distro of the user. As a complement, IT can restrict the egress of this distro only by
setting `network.egressAllow` in `devbox.json` (opt-in, off by default,
[config-templates/README.md](../config-templates/README.md#network)):

```json
"network": { "egressAllow": ["10.0.0.10/32", "10.0.20.0/24", "10.255.255.254/32"] }
```

List the proxy, the LLM gateway, the Maven and apt repository managers and the DNS resolver of
the distro (with `dnsTunneling` the resolver is the address in `/etc/resolv.conf`). `devbox
apply-config` then writes:

| File | Content |
|------|---------|
| `/etc/systemd/system/user-.slice.d/50-devbox-egress.conf` | `[Slice]` `IPAddressDeny=any`, `IPAddressAllow=localhost` and one `IPAddressAllow=` per entry. Applies to every `user-<uid>.slice`: login sessions (shell, VS Code Server, JetBrains backend, Kilo, Maven builds) and the user's systemd manager `user@<uid>.service`, which runs inside the slice |
| `/etc/systemd/system/user-0.slice.d/60-devbox-egress-root.conf` | Empty `IPAddressDeny=` and `IPAddressAllow=`: root sessions (`wsl -u root`, used by the installer, IT and apt) are not restricted |

An empty or absent list removes both files. The change applies to new sessions after
`systemctl daemon-reload` (done by apply-config); restart the distro (`wsl --terminate <distro>`)
to be sure that every process of the user is covered. `devbox check` reports
`network:egress-restriction`: `info` when not configured, `pass` when systemd reports the deny
list on the default user's slice, `fail` when the drop-in exists but systemd is not running, the
cgroup v2 hierarchy is missing or the drop-in is not loaded.

Limits: it filters by IP address only (not by port or name); it does not stop root (who can also
delete the drop-in), processes started outside a user session (system services), or traffic of
other distros. The containment target is the non-root user and the assistant running as that
user (threat model: audit finding H3). For domain-based allow lists use the proxy.

## 4. Microsoft Defender for Endpoint plug-in for WSL

Source: [Microsoft Defender for Endpoint plug-in for WSL](https://learn.microsoft.com/defender-endpoint/mde-plugin-wsl).

What it does: gives EDR visibility (process, file and network events) of WSL2 distros as separate
Linux devices in the Defender portal. It does **not** provide antimalware, vulnerability management
or response actions for the WSL device.

Prerequisites:

* Windows 10 build 19044 or later (the page says "version 2004 and later (build 19044 and later)"), or Windows 11; x64 only (no ARM64, no multi-session).
* Store WSL **2.0.7.0** or later (WSL containers need 2.9.12+). The inbox WSL policy above
  enforces the Store version.
* Host onboarded to Defender for Endpoint, **Plan 2** licence.
* No custom kernel or kernel command line (enforced by the policies above). WSL1 distros are
  not supported (enforced by `AllowWSL1` = Disabled).

Deployment:

1. Download the MSI from the Defender portal: *Settings > Endpoints > Onboarding*, operating
   system **Windows Subsystem for Linux 2 (plug-in)** (`DefenderPlugin-x64-<version>.msi`).
2. Deploy it with Intune as a Windows line-of-business app (MSI) to the same device group as the
   WSL policies. Installation stops `WslService` if running; schedule it before the DevBox
   install or after `wsl --shutdown`.
3. The plug-in onboards automatically into the host's tenant. Files: `%ProgramFiles%\Microsoft
   Defender for Endpoint plug-in for WSL\` (`plug-in\DefenderforEndpointPlug-in.dll`,
   `tools\healthcheck.exe`) and `%ProgramData%`.
4. Updates arrive through Windows Update (version 1.24.522.2 and later); WSUS/ConfigMgr only for
   the Production ring.

Proxy: the plug-in uses, in order, the Defender telemetry proxy (`TelemetryProxyServer`), the
WinHTTP proxy, then the Windows network proxy; only HTTP proxies. The old `DefenderProxyServer`
and `ConnectivityTest` registry values are no longer supported. Microsoft recommends
`dnsTunneling=true` and `networkingMode=mirrored` on Windows 11 for connectivity, which matches
the networking policy above.

Optional device tag: `HKLM\SOFTWARE\Policies\Microsoft\Windows Advanced Threat Protection\DeviceTagging`,
`GROUP` (`REG_SZ`); the WSL device shows it with the `_WSL2` suffix.

Verification (after starting the distro, wait 5 to 30 minutes for onboarding):

```bat
cd "%ProgramFiles%\Microsoft Defender for Endpoint plug-in for WSL\tools"
healthcheck.exe                 & rem expect "Defender Health Status: Healthy"
healthcheck.exe --extendedProxy & rem proxy diagnostics
healthcheck.exe --supportBundle & rem support bundle
```

In the portal, filter devices by tag `WSL2`. Advanced hunting: WSL devices have
`OSPlatform == "Linux"` and a non-empty `HostDeviceId` in `DeviceInfo`. Useful hunting ideas for
the isolation baseline: processes reading or writing `/etc/wsl.conf`, `mount -t drvfs` or `9p`
inside the distro, and executions of `*.exe` from inside WSL (should be impossible with interop
off).

Interaction with the policies: Microsoft's connectivity troubleshooting uses
`wsl --debug-shell`; with `AllowDebugShell` disabled, IT re-enables it temporarily on the single
machine being diagnosed.

## 5. Related settings outside WSL

* VS Code client policies (`UpdateMode`, `TelemetryLevel`, `ExtensionsAutoUpdate`,
  `AllowedExtensions`): see [poc/vscode.md](poc/vscode.md#4-settings-to-deploy).
* JetBrains Gateway offline settings (`productsInfoUrl`, `clientDownloadUrl`, `jreDownloadUrl`,
  `pgpPublicKeyUrl` under `HKLM\SOFTWARE\JetBrains\RemoteDev`): see
  [poc/intellij.md](poc/intellij.md#2-backend-installation-in-wsl-and-offline-pre-seeding).
* WSL enterprise overview: <https://learn.microsoft.com/windows/wsl/enterprise>.
