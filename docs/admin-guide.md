# DevBox admin guide

For the IT team that prepares, signs and distributes the DevBox install bundle in a restricted
enterprise environment. Developers follow the [user guide](user-guide.md).

Overview:

1. Download a release and **verify** it (section 1).
2. Fill in the `config/` folder once for the whole team (section 2) and optionally add IDE
   payloads in `ide/` (section 3).
3. Re-sign the installer with your Authenticode certificate if your execution policy requires it,
   and **seal** the bundle with `Seal-DevBoxBundle.ps1` (section 4).
4. Distribute the bundle; apply the host policies (sections 5 and 6).
5. Monitor drift from your management tooling, optionally with the scheduled task the installer
   registers (section 7).

## Bundle layout

```
devbox-bundle-<version>/
  Install-DevBox.ps1, DevBox.psm1   # installer (sign both)
  Seal-DevBoxBundle.ps1             # seals the prepared bundle (section 4)
  devbox-seal.psd1                  # written and signed by Seal-DevBoxBundle.ps1
  toolbox-wsl-<version>.wsl         # the image (never modify)
  toolbox-wsl-<version>.wsl.sigstore.json
  SHA256SUMS
  schemas/                          # devbox.schema.json, kilo.schema.json
  config/                           # you fill this in (starts as a copy of config-templates/)
    devbox.json
    certs/*.crt
    maven/settings.xml
    kilo/kilo.jsonc
    kilo/rules/*.md
  ide/                              # optional, pre-seeded IDE payloads (section 3)
  cosign.exe                        # you add it: the image signature is verified at install time
```

The installer validates `config/` before touching anything, then streams `config/` and `ide/` as a
tar into `devbox apply-config` inside the distro. No Windows drive is ever mounted. Applying the
same folder twice changes nothing, so `.\Install-DevBox.ps1 -ConfigOnly` is the way to roll out a
configuration change to an installed distro.

## 1. Verify the release

Before changing anything, verify the downloaded `devbox-bundle-<version>.zip` and
`toolbox-wsl-<version>.wsl` on a connected machine (or in your artifact import pipeline):

- `SHA256SUMS` of the release assets,
- the cosign keyless signatures (`*.sigstore.json`), checking the signer identity (the release
  workflow of the repository on a `v*` tag) and the OIDC issuer,
- the SLSA build provenance with `gh attestation verify`.

Exact commands, and the offline variant with a saved Sigstore trusted root: [signing.md](signing.md).

At install time the installer fails closed: it verifies the bundle seal (section 4) before it
reads `config/`, checks the `.wsl` image against `SHA256SUMS` and runs `cosign verify-blob` on it.
Ship `cosign.exe` (and, for machines without internet, `trustedRoot` + `offline`, see below).
Only `Install-DevBox.ps1 -SkipSignatureCheck` skips the signature checks; it is logged.

## 2. The `config/` folder

Start from `config-templates/` of the release (it is already the `config/` folder of the bundle).
Validation rules applied by the installer:

| File | Validation | On error |
|------|-----------|----------|
| `devbox.json` | `schemas/devbox.schema.json` (unknown keys rejected) | install stops |
| `kilo/kilo.jsonc` | `schemas/kilo.schema.json` (comments and trailing commas allowed) | install stops; warning only if the schema is missing |
| `maven/settings.xml` | well-formed XML, root `<settings>`, no DTD | install stops |
| `certs/*.crt` | PEM | install stops |
| `kilo/rules/*.md` | none (Markdown) | |

### 2.1 `devbox.json`: distro, user, proxy, `.wslconfig`, API key, verification

Every key, with defaults, is documented in [config-templates/README.md](../config-templates/README.md).
Decisions to take:

| Key | Recommendation |
|-----|----------------|
| `distro.name` | Short and stable (`DevBox`). Keep `versionedName: true` so that upgrades install side by side ([upgrade.md](upgrade.md)). |
| `distro.installDir` | Keep `%LOCALAPPDATA%\DevBox` unless profiles are roamed or the disk is small; it must be writable by the user. |
| `user.name` | Leave empty: the sanitised Windows user name is used. |
| `proxy.http` / `https` / `noProxy` | Fill in when the distro must use an explicit proxy. Applied to `/etc/environment`, `/etc/profile.d/devbox-proxy.sh` and apt. Put the LLM gateway, the repository manager and other internal hosts in `noProxy` if they are reached directly. Leave empty if `wslconfig.autoProxy` (Windows proxy settings mirrored into WSL) is enough. Maven does **not** read these variables: configure its `<proxy>` in `maven/settings.xml`. |
| `wslconfig.*` | `manage` defaults to `false`: the installer leaves `%UserProfile%\.wslconfig` (shared by all the user's distros) untouched. Prefer the host policies (`DefaultNetworkingMode`, locked) to set networking for everyone. Set `manage: true` only if you want the installer to merge `networkingMode`, `dnsTunneling`, `autoProxy` and `guiApplications: false` into it. |
| `llm.*` | Keep `apiKeySecretName: llm-api-key` (it must match the `{file:...}` path in `kilo.jsonc`). `apiKeyEnvVar` lets a software distribution tool pass the key non-interactively. |
| `verification.*` | Ship `cosign.exe` (or deploy it with device management and set `cosignPath`) and pin it with `cosignSha256` and `cosignVersion`: the signature check is mandatory (`requireSignature` is ignored). For offline machines put a Sigstore `trusted_root.json` in the bundle, set `trustedRoot` to its relative path and `offline: true`. If you rebuild from a fork, set `certificateIdentityRegexp` to your repository (the default accepts only this repository's release workflow). |
| `selftest.enabled` | Keep `true`: the self-test at the end of the install catches most configuration errors. |

### 2.2 `certs/`: CA certificates

Put every internal root and intermediate CA certificate needed to reach the proxy (TLS
inspection), the repository manager, the LLM gateway and MCP servers, as **PEM** files
(`.crt`, "Base-64 encoded X.509" in the Windows export wizard). A file may contain a chain.
`devbox apply-config` installs them:

- into the system store (`/usr/local/share/ca-certificates/devbox/`, `update-ca-certificates`),
  used by curl, git, apt, and by Kilo (Node.js uses the system store);
- into the `cacerts` truststore of **every** JDK (aliases `devbox-*`), used by Maven.

The set is replaced as a whole: removing a file and re-applying removes the certificate. See
[config-templates/certs/README.md](../config-templates/certs/README.md).

### 2.3 `maven/settings.xml`

Installed as `/etc/maven/settings.xml` (global) and copied to `~/.m2/settings.xml` of the default
user, unless the user has edited that copy. The template is commented; fill in:

1. **`<mirror>`**: the one internal repository manager URL with `mirrorOf="*"` (Nexus group
   repository or Artifactory virtual repository; example URLs are in the template). Maven then
   never reaches Maven Central.
2. **`<server>`**: same `<id>` as the mirror. The template reads `${env.MAVEN_REPO_USERNAME}` and
   `${env.MAVEN_REPO_PASSWORD}` from each developer's environment; remove the block for anonymous
   read access. Never put shared credentials in the bundle.
3. **`<proxy>`**: only if the repository manager is reached through an HTTP proxy
   (`<active>true</active>`).
4. Keep `<interactiveMode>false</interactiveMode>` and the `internal-repository` profile.

Toolchains for the three JDKs (`/etc/maven/toolchains.xml`) are part of the image; there is
nothing to configure.

### 2.4 `kilo/kilo.jsonc`: provider, models, permissions, MCP

`devbox apply-config` merges this file over the built-in baseline and installs the result as the
**managed** configuration `/etc/kilo/kilo.jsonc` (root-owned, 0644). Kilo gives it precedence
over user (`~/.config/kilo`) and project (`kilo.json`, `.kilo/`) configuration. Always enforced
whatever the file says: `autoupdate: false`, `share: "disabled"`,
`experimental.openTelemetry: false`, the rules in `instructions`, and `KILO_TELEMETRY_LEVEL=off`
system-wide. Without this file no provider is enabled at all.

| Section | What to set |
|---------|-------------|
| `provider.<id>` | One OpenAI-compatible endpoint: `npm: "@ai-sdk/openai-compatible"` (bundled, nothing downloaded), `options.baseURL` (the URL that serves `/chat/completions`, usually ending in `/v1`), `options.apiKey: "{file:/etc/kilo/secrets/llm-api-key}"`, and the `models` the gateway serves with their `limit.context` / `limit.output`. |
| `enabled_providers` | `["<id>"]`: only this provider can be used. The baseline also adds a deny-all `experimental.policies` rule for other providers. |
| `model`, `small_model` | Default model and the small model used for titles and summaries, as `<provider>/<model>`. Set both, otherwise Kilo may pick a model it cannot reach. |
| `permission` | `allow`, `ask` or `deny` per tool (`bash`, `edit`, `external_directory`, `webfetch`, `websearch`), or a map of glob patterns. **The last matching pattern wins**: put `"*"` first, then exceptions. Recommended: `bash` ask with a short allow list of read-only commands, `rm -rf *` denied; `edit` ask; `webfetch` and `websearch` deny. These are usability guardrails, not a security control: containment relies on the egress firewall ([kilo-config.md](kilo-config.md#permissions)). |
| `instructions` | Keep `/etc/kilo/rules/*.md`. |
| `mcp` | The **approved list** of MCP servers. `type: "remote"` with a `url` (internal HTTPS endpoint), or `type: "local"` with a `command` that already exists in the image. `enabled: false` ships a definition switched off. Tokens: `headers` with `{file:/etc/kilo/secrets/<name>}`, stored with `devbox set-secret <name>`. |

**MCP registry / marketplace.** The pinned Kilo release has no configuration key for an MCP
registry: the marketplace is a UI of the IDE extensions that writes into user or project
configuration. Control what runs with the managed `mcp` list above, the egress firewall (only
internal endpoints are reachable) and the self-test check `kilo:mcp-managed-only`, which fails
when an MCP server is defined outside `/etc/kilo`. If your team wants an internal catalogue,
publish it as documentation and add approved servers to `kilo.jsonc` through a new bundle.

**Secrets.** The installer stores the LLM API key with `devbox set-secret llm-api-key` (value on
stdin, file `/etc/kilo/secrets/llm-api-key` readable only by the default user). Kilo refuses to
start while a referenced `{file:...}` is missing; `apply-config` warns about it. For other
secrets (MCP tokens) run, as the user, from PowerShell:

```powershell
Read-Host -AsSecureString | ConvertFrom-SecureString -AsPlainText |
  wsl -d DevBox-1.0.0 -u root -- devbox set-secret mcp-docs-token
```

(`ConvertFrom-SecureString -AsPlainText` needs PowerShell 7; the value never appears on a command
line.)

### 2.5 `kilo/rules/*.md`: team rules

Every Markdown file is copied to `/etc/kilo/rules/` and loaded in every Kilo session (CLI, VS Code,
JetBrains). Use them for coding conventions, "Maven only", data-handling rules and anything the
assistant must never do. Keep them short; the sample `10-team.md` is a starting point. The folder
is replaced as a whole on each apply.

## 3. IDE payloads (`ide/`, optional)

Pre-seeded so that IDEs never download anything. `devbox apply-config` installs them for the
default user; each payload is skipped when its checksum did not change.

```
ide/
  vscode/vscode-server-linux-x64*.tar.gz     # exactly one, official VS Code Server tarball
  vscode/extensions/*.vsix                   # e.g. the Kilo extension, linux-x64 build
  jetbrains/<ide>-<version>.tar.gz           # exactly one JetBrains IDE for Linux x64 (backend)
  jetbrains/plugins/*.zip                    # e.g. kilo-code-<version>-bundled.zip
```

### VS Code

- Download, on a connected machine, the server for **the exact commit of the VS Code client you
  distribute**: `https://update.code.visualstudio.com/commit:<commit>/server-linux-x64/stable`.
  The commit is read from the tarball's `product.json`; the server is extracted to
  `~/.vscode-server/bin/<commit>/` (plus the `cli/servers/Stable-<commit>/server` link) with
  machine settings that turn off telemetry and extension updates.
- Add the Kilo VSIX for `linux-x64` (from Open VSX), same version as the Kilo CLI of the image.
- On the **Windows** side (your software distribution, not the installer): pin the VS Code
  version, pre-install the `ms-vscode-remote.remote-wsl` extension from its VSIX, and deploy:
  - policies `UpdateMode = none`, `TelemetryLevel = off`, `ExtensionsAutoUpdate = false`,
    optionally `AllowedExtensions`;
  - user settings `remote.WSL.experimental.scriptLessStartup: true` (**mandatory**, the default
    start-up needs `/mnt/c`) and `remote.WSL.downloadInBackground: false`.
- Every VS Code client update needs a new bundle with the matching server
  (`.\Install-DevBox.ps1 -ConfigOnly` re-applies `ide/`).

Background and alternatives: [poc/vscode.md](poc/vscode.md).

### IntelliJ IDEA (Remote Development)

- The default set-up for IntelliJ users is IntelliJ on Windows with the Kilo CLI in a
  `wsl.exe -d <distro>` terminal: nothing to stage. Do not install the Kilo plugin in the Windows
  IDE (it would run Kilo on Windows).
- For Remote Development with the backend in WSL: add the Linux x64 IDE tarball (staged to
  `~/.cache/JetBrains/RemoteDev/dist/<folder>/`) and the **bundled** Kilo plugin build
  `kilo-code-<version>-bundled.zip` (installed into `~/.local/share/JetBrains/<product><version>/`).
  The Marketplace build downloads the CLI at runtime and fails offline.
- Configure JetBrains Gateway offline (`productsInfoUrl`, `clientDownloadUrl`, `jreDownloadUrl`,
  `pgpPublicKeyUrl` under `HKLM\SOFTWARE\JetBrains\RemoteDev`) and pin the client version.
- This path is not validated on a real machine yet: [poc/intellij.md](poc/intellij.md).

Disk budget per user: about 1.1 GB for VS Code (server + Kilo extension), about 2 GB for a
JetBrains backend.

## 4. Re-sign the installer and seal the bundle

Under `AllSigned` (or `RemoteSigned` with a downloaded zip) Windows only runs scripts signed by a
trusted publisher. Sign `Install-DevBox.ps1`, `DevBox.psm1` and `Seal-DevBoxBundle.ps1` after your
last change, with a timestamp, and deploy your certificate to *Trusted Publishers* on developer
machines. Step-by-step: [signing.md](signing.md#re-signing-install-devboxps1-with-a-company-authenticode-certificate).

A `*.ps1`/`*.psm1` whose hash differs from the release `SHA256SUMS` is accepted only when it
carries a valid Authenticode signature; otherwise the installation stops. The `.wsl` image and the
schemas must match `SHA256SUMS` exactly. The `.wsl` is never modified, so its cosign signature
stays valid.

Then, once `config/` and `ide/` are final, **seal** the bundle:

```powershell
.\Seal-DevBoxBundle.ps1 -SignScripts -TimestampServer <your timestamp URL>
```

It writes `devbox-seal.psd1` (SHA-256 of every file of the bundle, including `config/` and `ide/`)
and signs it with your code signing certificate. The installer refuses to read `config/` when the
seal is missing, unsigned, signed by a certificate that is not in *Trusted Publishers*, or when any
file was changed, removed or added after sealing. Re-seal after every change of `config/`. Details
and the hardware-token variant (`-NoSign`, then `signtool`): [signing.md](signing.md#seal-the-bundle).

## 5. Distribute

- Zip the prepared folder and publish it through your usual software distribution channel
  (Intune Win32 app, ConfigMgr, internal share). Keep the original release files and their
  `.sigstore.json` bundles as evidence of origin.
- Users run it themselves (no admin rights). For a silent run in the user context:

  ```powershell
  powershell.exe -NoProfile -File .\Install-DevBox.ps1 -Force
  ```

  with the API key in the environment variable named by `llm.apiKeyEnvVar`
  (`promptForApiKey: false` avoids the prompt). `-Force` only skips confirmations (removal of the
  old distro after an upgrade). Exit code 0 means success; the log is written next to the script.
- Prerequisites to deploy beforehand with admin rights: the WSL package **2.4.4 or later**
  (Store or MSI), the *Virtual Machine Platform* feature, virtualization in the firmware.
- Test every new bundle with `-WhatIf` and on a pilot machine before broad rollout.

## 6. Host policy recommendations

The in-distro baseline (`/etc/wsl.conf`: no automount, no interop, no Windows `PATH`, no GPU,
systemd) is enforced by the image and checked by `devbox check`. Complement it on the Windows
host: [host-policy.md](host-policy.md). In short:

- Allow WSL only for the developer device group; disable inbox WSL and WSL1.
- Disable custom kernel, kernel command line, system distro, debug shell, nested virtualization,
  kernel debugging and passthrough disk mount; lock networking mode (`Mirrored` on Windows 11
  22H2+) and the firewall user setting.
- Default-deny egress for the WSL VM with the Hyper-V firewall, then allow only the LLM gateway,
  the repository manager(s) and the proxy.
- Deploy the Microsoft Defender for Endpoint plug-in for WSL for EDR visibility.

For restricted environments the policy pack and the default-deny Hyper-V firewall are
**prerequisites**. The installer checks them on every install and `-ConfigOnly` run, without
admin rights, and warns (it does not stop) when they are absent:

- `Host policy`: every value of the pack in `HKLM\Software\Policies\WSL` (`AllowInboxWSL`,
  `AllowWSL1`, `AllowKernelUserSetting`, `AllowKernelCommandLineUserSetting`,
  `AllowSystemDistroUserSetting`, `AllowDebugShell`, `AllowNestedVirtualization`,
  `AllowKernelDebugUserSetting`, `AllowNetworkingModeUserSetting`, `AllowFirewallUserSetting`,
  `AllowDiskMount`, `AllowWSLContainerPrivileged`) set to `0`;
- `Hyper-V firewall`: the WSL VM (`{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}`) enabled with a default
  outbound action of `Block` (`Get-NetFirewallHyperVVMSetting`, else every
  `Get-NetFirewallHyperVProfile` profile). Where these cmdlets do not exist (Windows 10) the
  warning says that egress is not filtered by the host.

These checks still need validation on a real machine (H4).

## 7. Drift check from management tooling

`devbox check --json` compares the running distro with the isolation baseline (`/etc/wsl.conf`
keys and ownership, no Windows mounts, interop off, no Windows `PATH`, default user not root, root
password locked, managed Kilo config present and locked, telemetry off). `devbox selftest --json`
adds the toolchain, Maven mirror, Kilo and LLM endpoint checks. Output:
`{"ok": bool, "checks": [{"name", "ok", "detail"}]}`, exit code non-zero on failure.

Distros are registered **per user**, so the check must run in the **logged-on user's context**
(not SYSTEM). Example Intune remediation detection script ("Run this script using the logged-on
credentials": Yes) or ConfigMgr configuration item:

```powershell
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$distros = @(wsl.exe --list --quiet | Where-Object { $_ -match '^DevBox' })
if (-not $distros) { Write-Output 'no DevBox distro'; exit 0 }
$failed = $false
foreach ($d in $distros) {
    $json = wsl.exe -d $d -- devbox check --json | Out-String
    $r = $json | ConvertFrom-Json
    if (-not $r.ok) {
        $failed = $true
        $bad = ($r.checks | Where-Object { -not $_.ok } | ForEach-Object { "$($_.name): $($_.detail)" }) -join '; '
        Write-Output "$d drift: $bad"
    }
}
if ($failed) { exit 1 } else { Write-Output 'compliant'; exit 0 }
```

Instead of (or in addition to) such a script, the installer can register the check as a
**scheduled task** (#61): set `driftCheck.enabled` to `true` in `devbox.json` (keys in
[config-templates/README.md](../config-templates/README.md#driftcheck)). Each install, upgrade and
`-ConfigOnly` run then registers the per-user task `DevBox-DriftCheck-<distro.name>` ("run only
when user is logged on", no elevation, daily at `driftCheck.time` or at logon) running
`wsl.exe -d <distro> -u <default user> -- devbox check --json`, and writes the result to
`<driftCheck.outputDir>\devbox-check-<distro.name>.json`. Collect that file with your device
management agent (inventory, compliance script or log collection) and alert on `"ok": false` or
on a file older than a few days. Turning the setting off removes the task at the next
`-ConfigOnly`; `-Uninstall` removes it with its distro. A console window may flash briefly when
the task runs (validation on a real machine pending).

Note that the command starts the distro if it is stopped. Remediation is
`.\Install-DevBox.ps1 -ConfigOnly` (re-applies the managed files) or, for `/etc/wsl.conf` changes,
a reinstall; investigate who changed it first (the user needs root inside the distro for that).
Defender for Endpoint hunting ideas for the same baseline are in
[host-policy.md](host-policy.md#4-microsoft-defender-for-endpoint-plug-in-for-wsl).

## 8. Updating

- New release: verify, copy your `config/` (and `ide/`) into the new bundle, re-sign, seal,
  distribute.
  The installer upgrades side by side and migrates home directories ([upgrade.md](upgrade.md)).
- Configuration-only change: ship the same bundle with the new `config/`, sealed again; users (or
  your tooling) run `.\Install-DevBox.ps1 -ConfigOnly`.
- Supported versions and security fix timelines: [support-policy.md](support-policy.md).

---

The sections below cover secrets, data protection and licensing. They apply whatever the
installer version.

## LLM API keys

The installer stores the key in `/etc/kilo/secrets/llm-api-key` (mode 0400, owned by the default
user). Kilo needs to read it, so **every process of that user can read it too**: the assistant's
shell tool, Maven builds and plugins, test code, and any Windows process of the user through
`wsl -u root` or `\\wsl.localhost`. Plan for the key to leak and limit what a leaked key is worth.

| Rule | Why |
|------|-----|
| One **personal** key per developer, issued by the LLM gateway | The gateway logs then attribute every request to a person. A shared team key removes attribution: you cannot tell who sent a prompt or revoke one person's access without breaking everyone. |
| **Short-lived** keys (for example 30 to 90 days), with expiry enforced by the gateway | Bounds the use of a copied key. |
| Scope the key to the LLM gateway only, with a rate or cost limit | A leaked key cannot reach other services. |
| Revoke on leave, on device loss, and after any suspected leak | |
| Never put a key in `config/`, in `kilo.jsonc` or in a project | `config/` is distributed to every user and copied in clear (see [Credentials and the `config/` folder](#credentials-and-the-config-folder)). |

Rotation (by the developer, or by your tooling in the user's context):

1. Issue the new key at the gateway.
2. Run `.\Install-DevBox.ps1 -ConfigOnly` from the bundle folder and paste the new key at the
   prompt, or pass it with `-ApiKey (Read-Host -AsSecureString)` or the environment variable
   named by `llm.apiKeyEnvVar`. The key goes to `devbox set-secret` on stdin and replaces the file.
3. Check that Kilo works (`devbox selftest`), then revoke the old key at the gateway.

If your tooling passes the key through `llm.apiKeyEnvVar`, set the variable for that process only,
never as a persistent user or machine environment variable.

## Credentials and the `config/` folder

Do not put credentials, tokens or private keys anywhere in `config/`, in particular not in
`maven/settings.xml` (`<server>` passwords). The folder is not a secret store:

- it is distributed unchanged to every developer of the team;
- at each install and `-ConfigOnly` run, the installer packs `config/` (and `ide/`) into a tar file
  `devbox-config-<guid>.tar` in the user's `%TEMP%`, in clear, and deletes it after
  `devbox apply-config` returns (a crash can leave it behind);
- the installer log `Install-DevBox-<timestamp>.log` is written next to the installer in the
  bundle folder (or in `%TEMP%` if that folder is read-only), so anyone who can read the bundle
  folder can read past logs.

Keep repository manager credentials per developer, in environment variables read by
`settings.xml` (`${env.MAVEN_REPO_USERNAME}`, `${env.MAVEN_REPO_PASSWORD}`, see section 2.3), and
MCP tokens in `devbox set-secret`.

## Data protection

All work in DevBox (source code, local Git history, `~/.m2/repository`, Kilo sessions, secrets)
lives in one virtual disk, `ext4.vhdx`, under `distro.installDir`, by default
`%LOCALAPPDATA%\DevBox\<distro name>\`. It is not encrypted by WSL.

| Topic | Rule |
|-------|------|
| Backup | DevBox has no backup. Developers push their work to the Git server; anything not pushed is lost with the virtual disk. Do not rely on Windows profile backup of `%LOCALAPPDATA%` (the disk is large and changes constantly). |
| Disk encryption | Require host disk encryption (for example BitLocker) on every machine that runs DevBox. It is the only protection of the virtual disk at rest. |
| Uninstall | `.\Install-DevBox.ps1 -Uninstall` runs `wsl --unregister`, which **deletes the virtual disk and everything in it**, without a recycle bin. The installer asks first unless `-Force` is given. |
| Retention | When a developer leaves or a machine is reassigned, unregister their DevBox distros (or wipe the profile) as part of the usual device process. Old versions kept after an upgrade (answering **No** to removal) keep a full copy of the home until unregistered. |
| Windows access | Any Windows process of the user can read the distro's files through `\\wsl.localhost` while it runs. Host EDR and the user's Windows account protection apply. |

What the upgrade migration copies ([upgrade.md](upgrade.md#migration)):

- **What**: the whole home directory of the old default user (projects, Git configuration, SSH
  keys, `~/.m2/repository`, shell files), except `~/.m2/settings.xml`, `~/.cache` and
  `~/.vscode-server/bin`. Nothing outside the home is copied.
- **As which user**: `tar` reads the old home as **root** (so unreadable files are not skipped)
  and extracts it in the new distro as the **new default user** (`--no-same-owner`), never as
  root, because the archive is content the user controls (audit finding M1). Root then runs
  `chown -R -h <user>:` on the new home, which never follows symbolic links.
- **How**: through a pipe between two `wsl.exe` processes started by `cmd.exe`. No copy is written
  to a Windows drive or to `%TEMP%`.
- **After**: the old distro, with its full copy of the data, stays until the user agrees to
  unregister it.

## Licences and redistribution

This repository is licensed under the [Apache License 2.0](../LICENSE). The image redistributes
Ubuntu packages, Eclipse Temurin (GPLv2 with Classpath Exception), Apache Maven (Apache 2.0) and
the Kilo CLI (MIT); see [THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md). The full
per-package list with licences is the SBOM attached to each release.

### IDE binaries and redistribution terms

The `ide/` folder is your organisation's redistribution, not this project's. Before you place
VS Code Server, VS Code extensions, a JetBrains IDE backend or JetBrains plugins in a bundle,
check the vendor licence terms with your legal or software asset team:

- VS Code Server and the Remote WSL extension are covered by Microsoft's product licence terms,
  which restrict redistribution and use with non-Microsoft products.
- JetBrains IDE backends are covered by the JetBrains licence for your edition and need valid
  licences for every user; internal redistribution must stay within those terms.
- Extensions and plugins (including the Kilo extension and plugin) each have their own licence;
  check each one.

Distribute the bundle only inside the organisation that holds those licences.
