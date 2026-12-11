# DevBox troubleshooting

Known problems and their fixes. Start with:

- the `[FAIL]` and `[WARN]` lines of `Install-DevBox.ps1` and its log
  `Install-DevBox-<timestamp>.log` (next to the script);
- inside the distro, `devbox selftest` (all checks) or `devbox check` (isolation only); add
  `--json` for a machine-readable result;
- on Windows, `wsl --version` and `wsl -l -v`.

Many installer messages start with "Ask your IT support to ...": those need an administrator, the
installer never elevates.

## Contents

- [WSL missing or too old](#wsl-missing-or-too-old)
- [WSL blocked by policy](#wsl-blocked-by-policy)
- [Default WSL version is 1](#default-wsl-version-is-1)
- [Virtualization disabled](#virtualization-disabled)
- [Execution policy and script signature errors](#execution-policy-and-script-signature-errors)
- [Checksum mismatch](#checksum-mismatch)
- [Cosign signature not verified](#cosign-signature-not-verified)
- [Config validation errors](#config-validation-errors)
- [Proxy and CA errors](#proxy-and-ca-errors) (Maven PKIX, npm, Kilo TLS)
- [Kilo does not start or cannot reach the LLM](#kilo-does-not-start-or-cannot-reach-the-llm)
- [IDE version mismatch](#ide-version-mismatch) (VS Code Server, JetBrains backend)
- [Side effects of disabled interop and automount](#side-effects-of-disabled-interop-and-automount)
- [Upgrade and migration](#upgrade-and-migration)
- [Isolation drift reported by `devbox check`](#isolation-drift-reported-by-devbox-check)

## WSL missing or too old

| Message | Cause | Fix |
|---------|-------|-----|
| `wsl.exe not found` | WSL not installed | IT deploys the WSL package 2.4.4+ (Store or MSI from github.com/microsoft/WSL/releases) and enables *Virtual Machine Platform* |
| `only the legacy inbox WSL is present (wsl --version is not supported)` | Old Windows component WSL, no WSL package | IT deploys the WSL package 2.4.4+ |
| `WSL x.y.z is older than 2.4.4` | `.wsl` images and `wsl --install --from-file` need 2.4.4 | `wsl --update` if the Store is allowed, otherwise IT deploys a newer MSI |
| `build N is too old` | Windows below 10 build 19043 (21H1 with KB5020030) | Update Windows |
| `[WARN] Networking mode ... WSL will fall back to NAT` | `mirrored` needs Windows 11 22H2 (22621) | Harmless; DNS tunnelling and auto proxy still apply |

If `wsl --install --from-file` itself fails, the installer logs a warning and falls back to
`wsl --import` automatically; no action needed unless the fallback also fails.

## WSL blocked by policy

| Message | Fix |
|---------|-----|
| `WSL is disabled by group policy (HKLM\SOFTWARE\Policies\WSL AllowWSL=0)` | IT adds the machine/user to the group where *Allow the Windows Subsystem For Linux* is enabled ([host-policy.md](host-policy.md)) |
| `[WARN] inbox WSL is disabled by policy` | Expected with the recommended policies; the WSL package must be installed |
| A `.wslconfig` key has no effect (networking mode, nested virtualization...) | Locked by host policy on purpose; the policy value wins |
| `wsl --debug-shell` refused | Disabled by policy on purpose; IT re-enables it temporarily for diagnostics only |

Check the effective policies with `reg query HKLM\Software\Policies\WSL`.

## Default WSL version is 1

`the default WSL version is 1`: run `wsl --set-default-version 2` (no admin needed) and start the
installer again. If WSL1 is disabled by policy this is already enforced.

## Virtualization disabled

| Message | Fix |
|---------|-----|
| `hardware virtualization is disabled in the firmware` | IT enables Intel VT-x / AMD-V in the BIOS/UEFI |
| `no hypervisor is running` | IT enables the Windows feature *Virtual Machine Platform* and reboots |
| `[WARN] Virtualization could not be determined (WMI not readable)` | The installer continues; if the install then fails with `0x80370102` or "Please enable the Virtual Machine Platform", see the two lines above |

On virtual desktops, nested virtualization must be enabled on the host hypervisor.

## Execution policy and script signature errors

| Symptom | Cause | Fix |
|---------|-------|-----|
| `... cannot be loaded because running scripts is disabled on this system` | Policy `Restricted` | IT sets `RemoteSigned` or `AllSigned` by policy. `-ExecutionPolicy Bypass` is ignored when the policy comes from GPO |
| `... is not digitally signed` | `AllSigned`, unsigned bundle; or `RemoteSigned` with a zip downloaded from a browser (Mark of the Web) | IT signs the bundle ([signing.md](signing.md)); for `RemoteSigned`, `Unblock-File` the zip **before** extracting it, or copy it from an internal share |
| `Do you want to run software from this untrusted publisher?` | Signer certificate not in *Trusted Publishers* | IT deploys the certificate to Trusted Publishers. Do not answer "Always" unless IT told you to |
| `[FAIL] Script signature ... HashMismatch / NotTrusted` | Script modified after signing, or signer not trusted | Get a fresh copy of the bundle; IT must sign after the last edit |
| `[WARN] Script signature ... NotSigned` | Policy allowed an unsigned script | OK for testing; under `AllSigned` IT must sign `Install-DevBox.ps1` **and** `DevBox.psm1` |
| `DevBox.psm1 must be in the same folder as Install-DevBox.ps1` | Incomplete copy | Copy the whole bundle folder |

## Checksum mismatch

| Message | Meaning | Fix |
|---------|---------|-----|
| `SHA-256 mismatch: expected ..., got ...` on the `.wsl` or a schema | File corrupted or altered | Do **not** install. Get the bundle again from the official channel; IT re-verifies the release ([signing.md](signing.md)) |
| `SHA256SUMS is missing from the bundle` / `not listed in SHA256SUMS` | Incomplete or rebuilt bundle | Get the original bundle |
| `[WARN] SHA-256 differs (expected if IT re-signed the script)` on `*.ps1`/`*.psm1` | Authenticode signing changes the file | Expected after re-signing; IT can regenerate `SHA256SUMS` to silence it |
| `[WARN] listed but not present` | Optional file removed | Harmless unless it is the image |

Common causes: interrupted copy, antivirus quarantine of part of the zip, a transfer tool that
converts line endings (never transfer the bundle in text mode).

## Cosign signature not verified

| Message | Fix |
|---------|-----|
| `[WARN] cosign.exe not found ... SHA-256 only` | Normal unless IT requires signatures; IT can ship `cosign.exe` in the bundle |
| `[FAIL]` same message with `requireSignature: true` or `-RequireSignature` | Put `cosign.exe` in the bundle folder or `PATH` |
| `no .sigstore.json bundle found for the image` | Ship `toolbox-wsl-<version>.wsl.sigstore.json` next to the image |
| `cosign verification FAILED` | Always fatal. Wrong identity regexp (fork?), no internet (set `verification.trustedRoot` + `offline: true`), or a tampered image |

## Config validation errors

Shown under "Validating the config folder"; nothing is installed until they are fixed.

- `devbox.json`: unknown keys are rejected (typo?), `distro.name` only allows letters, digits,
  `.`, `_`, `-`.
- `kilo/kilo.jsonc`: comments and trailing commas are fine; check quotes and braces.
- `maven/settings.xml`: must be well-formed, root `<settings>`, no `<!DOCTYPE>`.
- `npm/npmrc line N: ...`: the line is not `key=value`, a `registry` is not `https://`, `cafile`
  is not an absolute Linux path, or `strict-ssl=false`. `literal secret in npm/npmrc line N: use
  ${ENV_VAR} or npm login`: replace the token with `${NPM_TOKEN}` (or remove the line and let
  users run `npm login`), and revoke the token if the bundle was already shared. Rules:
  [config-templates/README.md](../config-templates/README.md#npmnpmrc).
- `certs/x.crt: not a PEM certificate (export as Base-64 encoded X.509)`: re-export the
  certificate in Base-64 format (DER `.cer` files are binary).

## Proxy and CA errors

### Maven: `PKIX path building failed` / `unable to find valid certification path`

The JDK does not trust the certificate of the repository manager or of a TLS-inspecting proxy.

1. Find the issuer: `openssl s_client -connect nexus.example.internal:443 -showcerts </dev/null`.
2. IT adds the root (and intermediate) CA as PEM to `config/certs/`, then
   `.\Install-DevBox.ps1 -ConfigOnly`. The certificates go into **every** JDK truststore.
3. Check, for each JDK: `keytool -list -cacerts -storepass changeit | grep devbox-` (JDK 17 and
   21, after `jdk use 17` / `jdk use 21`); for JDK 8:
   `keytool -list -keystore /usr/lib/jvm/temurin-8/jre/lib/security/cacerts -storepass changeit | grep devbox-`.

Do not import certificates by hand into a JDK: the next `apply-config` replaces the `devbox-*`
set, and a hand-made truststore change is lost on upgrade.

### Maven: cannot reach the repository

- `devbox selftest` check `maven:mirror` shows the URL and whether it answers.
- `Could not transfer artifact ... from/to internal-repository`: wrong mirror URL, missing
  credentials (`MAVEN_REPO_USERNAME` / `MAVEN_REPO_PASSWORD` not exported in your shell), or a
  proxy needed: Maven ignores `http_proxy`; IT activates `<proxy>` in `maven/settings.xml`.
- `401 Unauthorized`: credentials; `403`: permissions on the repository manager.
- Requests going to `repo.maven.apache.org`: your `~/.m2/settings.xml` was edited and lost the
  mirror, or a project `settings.xml` is used (`mvn -s`). Compare with `/etc/maven/settings.xml`.

### npm: TLS, proxy and authentication errors

The self-test check `npm:registry` shows the registry URL and whether it answers. Then:

| Error | Cause | Fix |
|-------|-------|-----|
| `UNABLE_TO_GET_ISSUER_CERT_LOCALLY`, `SELF_SIGNED_CERT_IN_CHAIN`, `unable to get local issuer certificate` | The CA of the registry or of a TLS-inspecting proxy is missing from the system bundle, or `cafile` points elsewhere | IT adds the CA to `config/certs/` and runs `-ConfigOnly` (same as for Maven above). Check `npm config get cafile` is `/etc/ssl/certs/ca-certificates.crt` and that no `~/.npmrc` or project `.npmrc` overrides it. Never set `strict-ssl=false` |
| `ECONNREFUSED`, `ETIMEDOUT`, `ENOTFOUND`, `ECONNRESET` | Registry not reachable: wrong URL, a proxy needed or wrongly bypassed, or blocked by the egress firewall | `npm config get registry`; `env \| grep -i proxy`; `curl -v "$(npm config get registry)"`. Add the registry host to `noProxy` if it is reached directly, or ask IT for `proxy`/`https-proxy` in `npm/npmrc`. Requests to `registry.npmjs.org` mean a user or project `.npmrc` overrides the registry |
| `E401`, `Unable to authenticate` | Missing, wrong or expired token | Set the variable used in `/etc/npmrc` (`echo "${NPM_TOKEN:+set}"`) or run `npm login --registry "$(npm config get registry)"`. An old token in `~/.npmrc` wins: remove its `_authToken` line first |
| `Failed to replace env in config: ${NPM_TOKEN}` | `/etc/npmrc` references a variable that is not set in your shell | Export it (see the [user guide](user-guide.md#internal-registry)) |
| `E403` | Token valid but no permission on the repository, or the package is blocked by a repository manager policy | Ask the repository manager administrators |
| `E404` on a scoped package `@scope/name` | The scope is not mapped to the repository that hosts it | IT adds `@scope:registry=https://...` to `npm/npmrc` |
| `EACCES` on `npm install -g` | `prefix` overridden to `/opt/node` or `/usr` | Remove `prefix` from `~/.npmrc`; `npm config get prefix` must be `~/.local`. Never use `sudo npm` |

`npm config ls -l` shows every setting and the file it comes from.

### Kilo, curl, git: TLS errors

`unable to get local issuer certificate`, `self signed certificate in certificate chain`,
`UNABLE_TO_VERIFY_LEAF_SIGNATURE`, `SELF_SIGNED_CERT_IN_CHAIN`: the CA is missing from the system
store. Same fix as above (`config/certs/`, then `-ConfigOnly`). Check with
`curl -v https://llm.example.internal/v1/models`. Kilo (Node.js) uses the system store; do not set
`NODE_TLS_REJECT_UNAUTHORIZED=0`.

### Proxy

- Proxy variables come from `devbox.json` `proxy` (`/etc/profile.d/devbox-proxy.sh`): `env | grep -i proxy`.
- Internal hosts must be in `noProxy`, otherwise requests go to the proxy and may fail with
  `407` or a proxy error page.
- With `wslconfig.autoProxy: true` WSL also mirrors the Windows proxy; if both are set and
  disagree, remove one.
- After changing `.wslconfig`, run `wsl --shutdown` (stops all distributions).

## Kilo does not start or cannot reach the LLM

| Symptom | Fix |
|---------|-----|
| Error about `/etc/kilo/secrets/llm-api-key` missing | The API key was not stored: `.\Install-DevBox.ps1 -ConfigOnly` and enter the key |
| `401` / `403` from the endpoint | Wrong or expired key: same command with the new key |
| `selftest` `llm:endpoint` fails | `baseURL` wrong, endpoint not allowed by the egress firewall, proxy/CA (above) |
| `kilo:managed-config-loaded` fails | Kilo cannot parse the effective config, or a user/project setting conflicts; run `kilo debug config` |
| `kilo:mcp-managed-only` fails | An MCP server is defined in `~/.config/kilo` or a project file: remove it; only IT's list is approved |
| "No provider" / model not found | `model` must be `<provider>/<model>` and exist under `provider.<id>.models` |
| JetBrains: custom provider (+) button disabled | Known Kilo issue offline (Kilo-Org/kilocode#15918); not needed, the provider comes from the managed config |

## IDE version mismatch

### VS Code: the server is downloaded, or "Could not fetch remote environment"

The VS Code client looks for `~/.vscode-server/bin/<commit>` where `<commit>` is **its own**
build. If the client was updated (or is a different version than the one IT staged), the
pre-seeded server does not match, the extension tries to download one, and the download fails
offline.

1. Client commit: VS Code **Help > About** (Commit), or `code --version` on Windows (second line).
2. Staged servers: `ls ~/.vscode-server/bin/` in the distro.
3. Fix: install the VS Code version IT distributes (and keep `update.mode: none`), or IT ships a
   bundle whose `ide/vscode/` contains the server for the new commit, then
   `.\Install-DevBox.ps1 -ConfigOnly`.

Other VS Code problems:

- Connection fails immediately and the log mentions `wslServer.sh` or `/mnt/c/...`:
  `remote.WSL.experimental.scriptLessStartup` is not `true`.
- Kilo extension missing in WSL: the VSIX was not in `ide/vscode/extensions/`, or it was
  installed for another commit; check `~/.vscode-server/bin/<commit>/bin/code-server --list-extensions`.
- The Kilo VSIX requires a minimum VS Code version: keep client, server and Kilo versions pinned
  together.

### JetBrains: backend is downloaded or the client version does not match

- Select the **pre-installed** backend version in the Remote Development dialog; any other
  version triggers a download (`~2 GB`) that fails offline.
- Staged backends: `ls ~/.cache/JetBrains/RemoteDev/dist/`.
- The JetBrains Client must match the backend build; offline, it comes from the internal mirror
  configured in Gateway (`clientDownloadUrl`, `jreDownloadUrl`). Ask IT if the mirror lacks the
  build.
- Kilo panel missing on the backend: the plugin must be the **bundled** build in
  `~/.local/share/JetBrains/<product><version>/`; the Marketplace build fails offline.
- If Remote Development does not work, use the default set-up (IntelliJ on Windows, Kilo CLI in a
  `wsl.exe -d <distro>` terminal), see the [user guide](user-guide.md#8-kilo-with-intellij-idea).

## Side effects of disabled interop and automount

These are by design (isolation baseline), not bugs:

| Does not work | Use instead |
|---------------|-------------|
| `code .` in a DevBox terminal outside VS Code | Open the distro from VS Code (WSL: Connect to WSL). `code <file>` works in the VS Code integrated terminal |
| `explorer.exe .`, `cmd.exe`, `powershell.exe`, `clip.exe`, any `*.exe` | Browse `\\wsl.localhost\<distro>\home\<you>` from Windows Explorer; copy/paste through the terminal |
| `/mnt/c`, `/mnt/d` | Copy files in through `\\wsl.localhost\<distro>\...` from Windows, or with `git clone` |
| Windows tools in `PATH` (`git.exe`, `docker.exe`...) | Use the Linux tools inside the distro |
| Opening a browser from a Linux tool (`xdg-open`, OAuth device flows) | Copy the URL and open it on Windows |
| Linux GUI apps (WSLg) | Not available (`guiApplications=false`) |
| JetBrains IntelliJ "native WSL" mode with the Kilo plugin | Kilo would run on Windows: use the CLI in a WSL terminal |

`wsl.exe` from Windows into the distro (terminals, VS Code, IntelliJ, the installer) is not
affected.

## Upgrade and migration

- `Copying home ...` failed: the old distribution is left untouched; free disk space (both disks
  exist during the upgrade) and run `.\Install-DevBox.ps1 -Migrate -From <old>`.
- Wrong user name in the new distro: the installer reuses the user of the old one; pass
  `-UserName` on a fresh install only.
- Roll back: `wsl -d <old>` as long as it is registered. See [upgrade.md](upgrade.md).

## Isolation drift reported by `devbox check`

| Check | Meaning | Fix |
|-------|---------|-----|
| `wsl.conf:*` | `/etc/wsl.conf` was edited (automount, interop, Windows PATH, GPU...) or has wrong ownership | Restore it (reinstall or IT procedure) and run `wsl --terminate <distro>`; report it, it requires root |
| `runtime:windows-mounts` / `runtime:interop` / `runtime:windows-path` | The running distro does not match `/etc/wsl.conf` | `wsl --terminate <distro>` then start again |
| `wsl.conf:user.default` | No default user, or root | `wsl -d <distro> -u root -- devbox create-user <name>` |
| `root:password-locked` | Root has a usable password | `passwd -l root` as root |
| `kilo:managed-config` / `kilo:telemetry-off` | Managed Kilo config changed or missing | `.\Install-DevBox.ps1 -ConfigOnly` |

## Collecting information for support

```powershell
wsl --version
wsl -l -v
wsl -d DevBox-1.0.0 -- devbox version
wsl -d DevBox-1.0.0 -- devbox selftest --json > devbox-selftest.json
```

Attach these, the `Install-DevBox-<timestamp>.log` and the exact error message. Never attach the
API key, `~/.m2/settings.xml` with passwords, `~/.npmrc` with tokens, or `/etc/kilo/secrets/`.
