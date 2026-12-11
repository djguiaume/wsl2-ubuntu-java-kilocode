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
  "wslconfig": { "manage": true, "networkingMode": "mirrored", "dnsTunneling": true, "autoProxy": true, "guiApplications": false },
  "llm": { "apiKeySecretName": "llm-api-key", "apiKeyEnvVar": "DEVBOX_LLM_API_KEY", "promptForApiKey": true },
  "verification": { "requireSignature": false, "certificateIdentityRegexp": "...", "certificateOidcIssuer": "https://token.actions.githubusercontent.com", "trustedRoot": "", "offline": false },
  "selftest": { "enabled": true }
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

Keys merged into the `[wsl2]` section of `%UserProfile%\.wslconfig`. This file is shared by every
WSL distribution of the user: other keys, sections and comments are preserved, a timestamped
backup (`.wslconfig.devbox-<timestamp>.bak`) is written first, and a warning is shown for every
value that is changed. Changes apply after `wsl --shutdown`.

| Key | Default | Meaning |
|-----|---------|---------|
| `manage` | `true` | Set to `false` to never touch `.wslconfig` (same as `-NoWslConfig`). |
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

The `.wsl` image is always checked against `SHA256SUMS`. These keys control the cosign
(Sigstore keyless) check of `<image>.sigstore.json`, done when `cosign.exe` is in the bundle folder
or in `PATH`.

| Key | Default | Meaning |
|-----|---------|---------|
| `requireSignature` | `false` | `true` makes a missing cosign or bundle fatal (same as `-RequireSignature`). A failed verification is always fatal. |
| `certificateIdentityRegexp` | release workflow of this repository on a `v*` tag | Expected signer identity (`--certificate-identity-regexp`). |
| `certificateOidcIssuer` | `https://token.actions.githubusercontent.com` | Expected OIDC issuer. |
| `trustedRoot` | `""` | Path (relative to the bundle) of a Sigstore `trusted_root.json` for machines without internet access (`--trusted-root`). |
| `offline` | `false` | Pass `--offline` to cosign (verify with the material in the bundle only). |

### `selftest`

| Key | Default | Meaning |
|-----|---------|---------|
| `enabled` | `true` | Run the Windows-side checks and `devbox selftest --json` at the end of the install. |
