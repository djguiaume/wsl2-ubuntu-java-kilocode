# Config folder templates

This folder is copied as `config/` into the install bundle. IT fills it in once for the whole
team; `Install-DevBox.ps1` validates it, then streams it into the distro (`devbox apply-config`)
without mounting any Windows drive.

| Path | Who writes the template | Validated by the installer against |
|------|------------------------|------------------------------------|
| `devbox.json` | installer | `schemas/devbox.schema.json` (fatal on error) |
| `kilo/kilo.jsonc` | image | `schemas/kilo.schema.json` (comments and trailing commas allowed; warning if the schema is missing) |
| `kilo/rules/*.md` | image | not validated (plain Markdown) |
| `maven/settings.xml` | image | XML well-formedness, root element `<settings>`, DTDs refused |
| `certs/*.crt` | IT | PEM format (see [certs/README.md](certs/README.md)) |
| `apt/*.asc`, `apt/*.gpg` | IT (optional) | not validated; the key named by `apt.mirror.keyFile` |

Any other `*.json` / `*.jsonc` file is checked for syntax only.

## `devbox.json`

JSON has no comments, so every key is described here. Only `distro.name` is required; every other
key has the default shown. Unknown keys are rejected so that typos are caught before install.

```json
{
  "$schema": "../schemas/devbox.schema.json",
  "distro": { "name": "DevBox", "versionedName": true, "installDir": "%LOCALAPPDATA%\\DevBox" },
  "user": { "name": "" },
  "proxy": { "http": "", "https": "", "noProxy": "localhost,127.0.0.1,::1" },
  "network": { "egressAllow": [] },
  "apt": { "mirror": { "url": "", "suites": [], "components": [], "keyFile": "" } },
  "wslconfig": { "manage": false, "networkingMode": "mirrored", "dnsTunneling": true, "autoProxy": true, "guiApplications": false },
  "llm": { "apiKeySecretName": "llm-api-key", "apiKeyEnvVar": "DEVBOX_LLM_API_KEY", "promptForApiKey": true },
  "verification": { "certificateIdentityRegexp": "...", "certificateOidcIssuer": "https://token.actions.githubusercontent.com", "trustedRoot": "", "offline": false, "cosignPath": "", "cosignSha256": "", "cosignVersion": "" },
  "selftest": { "enabled": true },
  "driftCheck": { "enabled": false, "outputDir": "%LOCALAPPDATA%\\DevBox\\drift", "schedule": "daily", "time": "10:00" }
}
```

### `$schema`

Optional. Lets editors such as VS Code offer completion and validation while IT edits the file.

### `distro`

| Key | Default | Meaning |
|-----|---------|---------|
| `name` | (required) | Base name of the WSL distribution. Letters, digits, `.`, `_`, `-`; max 48 characters. |
| `versionedName` | `true` | Register the distro as `<name>-<version>` (for example `DevBox-1.2.0`). Upgrades are then installed side by side and the home directory is migrated (see [docs/upgrade.md](../docs/upgrade.md)). With `false` the distro is registered as `<name>`; an upgrade still creates `<name>-<version>` next to it. |
| `installDir` | `%LOCALAPPDATA%\DevBox` | Parent folder of the virtual disk. The distro goes into `<installDir>\<distro name>`. Environment variables are expanded. Must be a folder the user can write to (no admin rights are used). |

### `user`

| Key | Default | Meaning |
|-----|---------|---------|
| `name` | `""` | Linux default user created by `devbox create-user`. Empty: the Windows user name, lowercased, domain and `@suffix` removed, accents stripped, other characters replaced by `-` (for example `DOMAIN\John.Doe` becomes `john-doe`). On upgrade, the user of the previous distro is reused. |

### `proxy`

Applied inside the distro by `devbox apply-config` (environment, apt, Maven). Leave empty when
there is no proxy or when `wslconfig.autoProxy` is enough.

| Key | Default | Meaning |
|-----|---------|---------|
| `http` | `""` | HTTP proxy URL, for example `http://proxy.example.internal:8080`. |
| `https` | `""` | HTTPS proxy URL. |
| `noProxy` | `localhost,127.0.0.1,::1` | Comma-separated hosts and domains reached directly. |

### `network`

Applied inside the distro by `devbox apply-config`. Opt-in, off by default.

| Key | Default | Meaning |
|-----|---------|---------|
| `egressAllow` | `[]` | Per-distro egress restriction. When the list is not empty, processes of the non-root users (shells, IDE servers, Kilo, builds) may only reach these IPv4/IPv6 addresses or CIDRs, plus loopback: `devbox apply-config` writes `/etc/systemd/system/user-.slice.d/50-devbox-egress.conf` (`IPAddressDeny=any`, `IPAddressAllow=`), root sessions are exempted. List the proxy, the LLM gateway, the Maven/apt mirrors and the DNS resolver. Empty or absent: the drop-in is removed. Effective after `wsl --terminate <distro>`; `devbox check` reports `network:egress-restriction`. **Untested on the WSL2 kernel** (needs cgroup v2 and BPF): see [docs/host-policy.md](../docs/host-policy.md#per-distro-egress-restriction-devboxjson-networkegressallow). |

### `apt`

Applied inside the distro by `devbox apply-config` (see [docs/apt-repo.md](../docs/apt-repo.md)).

| Key | Default | Meaning |
|-----|---------|---------|
| `mirror.url` | `""` | Internal mirror of the Ubuntu archive, for example `https://nexus.example.internal/repository/ubuntu/`. When set, `/etc/apt/sources.list.d/devbox-mirror.sources` (deb822) is written and the stock `ubuntu.sources` is disabled (renamed to `ubuntu.sources.disabled`); when empty, the mirror file is removed and the stock file restored. |
| `mirror.suites` | `[]` | Empty: `<codename> <codename>-updates <codename>-security` of the image. |
| `mirror.components` | `[]` | Empty: `main restricted universe multiverse`. |
| `mirror.keyFile` | `""` | OpenPGP public key of the mirror, relative to the `config/` folder (for example `apt/mirror-key.asc`; `.asc` armored or `.gpg` binary), installed as `/etc/apt/keyrings/devbox-mirror.<ext>`. Empty: the Ubuntu archive key, for a mirror that re-publishes the signed Ubuntu indexes unchanged. |

### `wslconfig`

`%UserProfile%\.wslconfig` is shared by **every** WSL distribution of the user (same virtual
machine, kernel and network). By default (`manage: false`) the installer never reads or writes it,
so other distros of the developer are not affected. Set `manage` to `true` to opt in: the keys
below are then merged into its `[wsl2]` section; other keys, sections and comments are preserved,
a timestamped backup (`.wslconfig.devbox-<timestamp>.bak`) is written first, a warning is shown
for every value that is changed, and the self-test checks them. Changes apply after
`wsl --shutdown`.

With `manage: false` the WSL defaults (or what the user or your device management put in
`.wslconfig`) apply: NAT networking, and WSLg (`guiApplications`) enabled unless set otherwise.
The in-distro isolation baseline (`/etc/wsl.conf`: no drive mounts, no interop, GPU off) does not
depend on `.wslconfig`. To enforce the networking mode for everyone, prefer the host policies
`DefaultNetworkingMode` and `AllowNetworkingModeUserSetting` (see
[docs/host-policy.md](../docs/host-policy.md)).

| Key | Default | Meaning |
|-----|---------|---------|
| `manage` | `false` | `true` lets the installer merge the keys below into `.wslconfig`. `-NoWslConfig` on the command line always wins. |
| `networkingMode` | `mirrored` | `mirrored` (Windows 11 22H2+, the distro shares the Windows network stack and VPN), `nat`, `none` or `virtioproxy`. |
| `dnsTunneling` | `true` | Resolve DNS through Windows (works with VPN and split DNS). |
| `autoProxy` | `true` | Make the Windows proxy settings visible to the distro. |
| `guiApplications` | `false` | Must be `false` (WSLg disabled, part of the isolation baseline). |

### `llm`

| Key | Default | Meaning |
|-----|---------|---------|
| `apiKeySecretName` | `llm-api-key` | Name passed to `devbox set-secret`; the key is stored in `/etc/kilo/secrets/<name>`, readable only by the default user. |
| `apiKeyEnvVar` | `DEVBOX_LLM_API_KEY` | Windows environment variable read when `-ApiKey` is not given. |
| `promptForApiKey` | `true` | Ask for the key (hidden input) when neither `-ApiKey` nor the variable is set. Leave the prompt empty to skip; run `Install-DevBox.ps1 -ConfigOnly` later to add it. |

The key never appears on a command line: it is sent to `devbox set-secret` on stdin.

### `verification`

Verification fails closed (#54). Before it reads this file, the installer checks the bundle seal
`devbox-seal.psd1` written and Authenticode-signed by IT with `Seal-DevBoxBundle.ps1` (every file
of the bundle, including `config/` and `ide/`, must match it; see
[docs/signing.md](../docs/signing.md#seal-the-bundle)). It then checks the `.wsl` image against
`SHA256SUMS` and verifies its cosign (Sigstore keyless) signature `<image>.sigstore.json`. A missing
seal, `cosign.exe` or `.sigstore.json` stops the installation; only the command-line switch
`Install-DevBox.ps1 -SkipSignatureCheck` (logged) skips the signature checks. Nothing in this file
can weaken them.

| Key | Default | Meaning |
|-----|---------|---------|
| `certificateIdentityRegexp` | `^https://github\.com/djguiaume/wsl2-ubuntu-java-kilocode/\.github/workflows/release\.yml@refs/tags/v.+$` | Expected signer identity (`--certificate-identity-regexp`). The default is the release workflow of this repository on a `v*` tag; if you rebuild from a fork or an internal mirror, set your own repository here. |
| `certificateOidcIssuer` | `https://token.actions.githubusercontent.com` | Expected OIDC issuer. |
| `trustedRoot` | `""` | Path (relative to the bundle) of a Sigstore `trusted_root.json` for machines without internet access (`--trusted-root`). |
| `offline` | `false` | Pass `--offline` to cosign (verify with the material in the bundle only). |
| `cosignPath` | `""` | Explicit path of `cosign.exe`, for example a copy deployed by device management (`%ProgramFiles%\Sigstore\cosign.exe`); environment variables are expanded, a relative path is relative to the bundle. When set, it is the only cosign used: no fallback to the bundle folder or `PATH`. Empty: `cosign.exe` in the bundle folder, then in `PATH`. |
| `cosignSha256` | `""` | Pinned SHA-256 of `cosign.exe` (64 hex characters). Any other binary is refused before it is run. Empty: the installer logs the path, SHA-256 and version it found as a warning. |
| `cosignVersion` | `""` | Pinned cosign version, as printed by `cosign version` (`2.4.1` or `v2.4.1`). A different version is refused. |
| `requireSignature` | (none) | Deprecated and ignored: signatures are always required. Still accepted so that older files stay valid. |

### `selftest`

| Key | Default | Meaning |
|-----|---------|---------|
| `enabled` | `true` | Run the Windows-side checks and `devbox selftest --json` at the end of the install. |

### `driftCheck`

Opt-in scheduled isolation drift check (#61). When enabled, the installer (install, upgrade and
`-ConfigOnly`) registers a **per-user** Windows scheduled task `DevBox-DriftCheck-<distro.name>`
that runs, as the logged-on user and without elevation,
`wsl.exe -d <distro> -u <default user> -- devbox check --json` and writes its output to
`<outputDir>\devbox-check-<distro.name>.json` (errors to `.err` next to it), where your device
management agent can collect it. An upgrade re-points the task to the new distro; setting
`enabled` back to `false` removes the task at the next run of the installer; `-Uninstall` removes
it with the distro it targets. See [docs/admin-guide.md](../docs/admin-guide.md#7-drift-check-from-management-tooling).

| Key | Default | Meaning |
|-----|---------|---------|
| `enabled` | `false` | Register the scheduled task. |
| `outputDir` | `%LOCALAPPDATA%\DevBox\drift` | Folder of the JSON result; environment variables are expanded at install time. Must not contain `"`, `!`, `^`, `&`, `\|`, `<`, `>` (the task runs through `cmd.exe`). |
| `schedule` | `daily` | `daily` (at `time`) or `logon` (at each logon of the user). |
| `time` | `10:00` | Local time of the daily run (`HH:mm`). A missed run starts as soon as possible. |
