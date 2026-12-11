# Spike #2: VS Code Remote WSL with the Kilo extension, offline, interop and automount disabled

Status: **works with one mandatory setting, final confirmation needs a real Windows machine.**

* With the default start-up path the WSL extension runs `wslServer.sh` **from the Windows
  extension folder through `/mnt/c/...`**. With `[automount] enabled=false` that path does not
  exist, so the default path is **blocked** in our isolated distro (verified by reading the
  extension source).
* The WSL extension has an opt-in **script-less start-up**
  (`"remote.WSL.experimental.scriptLessStartup": true`) whose own description says it exists
  "to allow running in distros that have interop disabled". It starts a pre-seeded server
  only through `wsl.exe -d <distro> sh -c ...` and pipes everything over stdio, so it needs
  neither `/mnt/c` nor Linux-to-Windows interop (verified by source; **needs validation on a real
  machine** because it is marked experimental).
* The VS Code Server can be pre-seeded offline under `~/.vscode-server/bin/<commit>` and the
  Kilo VSIX installed on the WSL side offline (**verified by test here**, Docker
  `--network none`).

| | |
|---|---|
| VS Code (client and server) | 1.150.0, commit `c1c08d4bc39acf595a956a93846b9cd257d466af` |
| WSL extension inspected | `ms-vscode-remote.remote-wsl` 1.104.7 (VSIX unpacked, `dist/node/extension.js`, `dist/node/wslDaemon.js`, `scripts/*.sh`) |
| Kilo extension | `kilocode.kilo-code` 7.8.40, target `linux-x64` (Open VSX) |
| Date | 2026-12-11 |

## Acceptance criteria

| Criterion | Result | Notes |
|---|---|---|
| VS Code Server pre-seeded for a pinned VS Code version | **Verified by test here** | Extract to `~/.vscode-server/bin/<commit>/`; server starts offline and prints `Extension host agent listening on <port>` |
| Connection works offline | **Verified by documentation/source**, **needs validation on a real machine** | The probe `if [ -d ~/.vscode-server/bin/<commit> ]` finds the pre-seeded server, so no download is attempted |
| Kilo VSIX installed in the WSL side and uses the managed config | **Verified by test here** (install), **by source** (config) | `code-server --install-extension kilo.vsix` offline; the extension spawns its bundled `kilo serve`, which reads `/etc/kilo` (same binary as [kilo-cli.md](kilo-cli.md)) |
| Works with `[interop] enabled=false` and `[automount] enabled=false` | **Blocked by default; works by source with `remote.WSL.experimental.scriptLessStartup: true`; needs validation on a real machine** | Options below if the experimental mode fails |
| Findings written | Done | this file |

## 1. How the WSL extension starts the server

All quotes below are from `ms-vscode-remote.remote-wsl` 1.104.7.

1. **Probe** (runs through `wsl.exe -d <distro>` with the user's default shell):
   `if [ -d ~/.vscode-server/bin/<commit> ]; then printf 'install-found '; fi; ...; uname -m`.
   The data folder name comes from VS Code's `product.json` `serverDataFolderName`
   (`.vscode-server` for Stable, `.vscode-server-insiders` for Insiders).
2. If not found, the extension **downloads the server on the Windows side** from
   `https://update.code.visualstudio.com/commit:<commit>/server-linux-x64/stable` (it falls back
   to `wget` inside WSL). Offline both fail, so pre-seeding is mandatory.
3. **Start**, two variants:
   * **Default (script) mode**: runs
     `"$VSCODE_WSL_EXT_LOCATION/scripts/wslServer.sh" <commit> stable code-server .vscode-server <args>`
     with `WSLENV=VSCODE_WSL_EXT_LOCATION/up`, i.e. the Windows folder
     `%USERPROFILE%\.vscode\extensions\ms-vscode-remote.remote-wsl-<ver>\` translated to a
     `/mnt/c/...` path. `wslServer.sh` then calls `wslDownload.sh` next to it. **Needs
     automount** (the scripts live on C:) and path translation of `WSLENV` (interop side).
   * **Script-less mode** (`remote.WSL.experimental.scriptLessStartup: true`): the extension
     sends one inline `sh -c` that sources `$HOME/.vscode-server/server-env-setup` if present and
     runs `$HOME/.vscode-server/bin/<commit>/bin/code-server --host=127.0.0.1 --port=0
     --connection-token=... --use-host-proxy --without-browser-env-var
     --disable-websocket-compression --accept-server-license-terms [--disable-telemetry]
     --telemetry-level=<level>`. If the server is missing it streams the tarball through
     **stdin** into `tar -xz -C ~/.vscode-server/bin/<commit>-<ts> --strip-components 1`.
     No Windows path is used.
4. **Connection**: for every socket the extension starts
   `wsl.exe -d <distro> -e <server node> -e "<net.createConnection to 127.0.0.1:port>"` and pipes
   stdio ("'wsl.exe' is now always used to forward the connection to WSL", from the deprecated
   `remote.WSL2.connectionMethod` description). This is Windows-to-Linux process creation, which
   `[interop] enabled=false` does not affect (that key only controls launching **Windows**
   binaries from Linux, see the [wsl.conf documentation](https://learn.microsoft.com/windows/wsl/wsl-config#interop-settings)).
   No localhost forwarding, firewall rule or 9P share is needed.

What does **not** work with interop disabled, by design: `code .` typed in a WSL shell outside
VS Code (`wslCode.sh` starts the Windows `Code.exe`). Users open the distro from VS Code
instead ("WSL: Connect to WSL using Distro...", or the Remote Explorer). The `code` command
inside the VS Code integrated terminal is the server's `remote-cli` and keeps working.

## 2. Server layouts

| Layout | Used by | Path |
|---|---|---|
| Classic | WSL extension (desktop), script and script-less modes | `~/.vscode-server/bin/<commit>/` containing `bin/code-server`, `node`, `out/`, ... |
| CLI | WSL extension when VS Code runs with an exec server (vscode.dev / tunnels), Remote-SSH with `remote.SSH.useExecServer` | CLI binary at `~/.vscode-server/bin-cli/<commit>/code-cli`; the CLI then installs servers to `~/.vscode-server/cli/servers/Stable-<commit>/server/` |

For desktop VS Code with the WSL extension only the **classic** layout is needed. To be robust
against a future switch to the CLI path, the image can additionally create
`~/.vscode-server/cli/servers/Stable-<commit>/server` as a symlink to the classic directory (no
extra disk use). The extension deletes other 40-hex-character directories in `bin/` when a new
commit connects (`rm -rf "$VSCODE_REMOTE_BIN"/<40 chars>`), so only the pinned commit survives.

## 3. Pre-seeding procedure (for `devbox apply-config` with the bundle `ide/` folder)

The commit must match the VS Code **client** version exactly. Pin the client version in the
software distribution and keep client updates off (`UpdateMode` policy = `none`).

```sh
COMMIT=c1c08d4bc39acf595a956a93846b9cd257d466af          # VS Code 1.150.0
# build time (online): sha256 e9780da0e53187b754908502c3cba018d9b256cc24eb86df610799c659d6695a
#   https://update.code.visualstudio.com/commit:$COMMIT/server-linux-x64/stable
# install time, as the default user:
install -d ~/.vscode-server/bin/$COMMIT
tar -xzf vscode-server-linux-x64.tar.gz -C ~/.vscode-server/bin/$COMMIT --strip-components 1
~/.vscode-server/bin/$COMMIT/bin/code-server --install-extension kilocode.kilo-code-7.8.40@linux-x64.vsix
printf '. /etc/profile.d/kilo.sh\n' > ~/.vscode-server/server-env-setup
```

Test here (Docker `ubuntu:26.04`, `--network none`, fake DNS logging every lookup):

* Extraction OK; `--install-extension` printed `Extension 'kilo.vsix' was successfully installed.`;
  `--list-extensions --show-versions` gave `kilocode.kilo-code@7.8.40`.
* Starting the server with the script-less arguments printed
  `Extension host agent listening on 43981`; **no DNS lookup** in 25 s idle (an error
  "Unable to retrieve mac address" is only caused by `--network none` having no NIC).
* Disk use: server 541 MB unpacked (191 MB tarball), Kilo extension 563 MB unpacked (151 MB
  VSIX; it bundles its own 265 MB `kilo` binary and a 68 MB `ffmpeg`). Budget about 1.1 GB per
  user. To save space the server can live in `/opt/vscode-server/<commit>` with
  `~/.vscode-server/bin/<commit>` as a symlink.
* Not testable here: a real VS Code client connecting through `wsl.exe`.

## 4. Settings to deploy

Client side (Windows, via VS Code policies where available, otherwise `settings.json` in the
user profile pushed by the installer). Policy names from the
[VS Code enterprise policy reference](https://code.visualstudio.com/docs/enterprise/policies):

| Setting | Value | Policy | Why |
|---|---|---|---|
| `remote.WSL.experimental.scriptLessStartup` | `true` | none (user setting) | Required with automount/interop off |
| `remote.WSL.downloadInBackground` | `false` | none | Stops background server downloads for recently used platforms |
| `remote.downloadExtensionsLocally` | `false` (default) | none | Extensions are pre-installed on the WSL side; nothing should be fetched |
| `remote.WSL.useShellEnvironment` | `true` (default) | none | Extension host gets `/etc/profile.d` (Kilo env vars) |
| `telemetry.telemetryLevel` | `off` | `TelemetryLevel` | The WSL extension then starts the server with `--disable-telemetry --telemetry-level=off`; the Kilo extension sets `KILO_TELEMETRY_HOST_DISABLED=1` for its CLI |
| `update.mode` | `none` | `UpdateMode` | Keeps the client commit equal to the pre-seeded server |
| `extensions.autoUpdate` | `false` | `ExtensionsAutoUpdate` | No gallery access |
| `extensions.allowed` | allow `ms-vscode-remote.remote-wsl`, `kilocode.kilo-code`, Java pack, ... | `AllowedExtensions` | Optional lock-down |
| `kilo-code.new.model.providerID` / `modelID` | leave empty | none | The managed `model` in `/etc/kilo` wins over these (source: `computeDefaultSelection`); they are only a fallback |

The WSL extension (`ms-vscode-remote.remote-wsl`) itself must be pre-installed on the Windows
side from its VSIX (Windows installer step, not part of the distro).

## 5. Kilo extension in WSL

* `extensionKind` is not set, so VS Code runs it in the **remote (WSL) extension host**. Agent
  commands and edits therefore run inside the distro.
* The platform VSIX `linux-x64` bundles `extension/bin/kilo` (same 7.8.40 binary) and starts
  `kilo serve --port 0` with the extension host environment plus its own variables
  ([`server-manager.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-vscode/src/services/cli-backend/server-manager.ts)),
  so the managed `/etc/kilo/kilo.jsonc` and the `KILO_*` variables from `/etc/profile.d` apply.
  The `kilo serve` path was tested offline in [kilo-cli.md](kilo-cli.md#test-results).
* It honours `kilo-code.new.extraCaCerts` (sets `NODE_EXTRA_CA_CERTS`) and VS Code `http.proxy`;
  with the CA installed in the system store (`NODE_USE_SYSTEM_CA=1` is the default) nothing is
  needed.
* The VSIX engine requirement is `vscode ^1.105.1`: pin client and Kilo versions together.

## 6. Options if script-less start-up does not work on a real machine

| Option | Isolation impact | Effort |
|---|---|---|
| A. Keep automount off but mount only the WSL extension folder read-only via `/etc/fstab` with `drvfs` (`C:\Users\<u>\.vscode\extensions` on `/mnt/c/Users/<u>/.vscode/extensions`) | Exposes one Windows folder (read-only) to the distro; interop still off | Low, but per-user path and `mountFsTab` must be enabled |
| B. Use Remote - SSH into the distro instead of Remote WSL (sshd in the distro bound to 127.0.0.1, key-based) | sshd inside the distro; no Windows mounts; server pre-seeded in the CLI layout `~/.vscode-server/cli/servers/Stable-<commit>/server` | Medium |
| C. Fallback without remote: VS Code on Windows for editing only and Kilo CLI in a terminal profile `wsl.exe -d <distro>` | Kilo still runs in WSL; files must live in WSL (accessed via `\\wsl.localhost`) | Low |

Recommended order: script-less mode, then B, then C. Option A is a documented exception only.

## Sources

* WSL extension 1.104.7 from the Marketplace (`scripts/wslServer.sh`, `scripts/wslDownload.sh`,
  `dist/node/wslDaemon.js`, `package.nls.json` description of `remote.WSL.experimental.scriptLessStartup`):
  <https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-wsl>
* VS Code remote troubleshooting (server start, `server-env-setup`, shell environment):
  <https://code.visualstudio.com/docs/remote/troubleshooting>
* VS Code enterprise policies: <https://code.visualstudio.com/docs/enterprise/policies>
* VS Code server download API: `https://update.code.visualstudio.com/api/update/server-linux-x64/stable/latest`
* WSL `wsl.conf` interop and automount: <https://learn.microsoft.com/windows/wsl/wsl-config>
* Reports of the script mode depending on Windows-side scripts (non-executable `wslServer.sh`
  with custom automount options): <https://github.com/microsoft/vscode-remote-release/issues/2126>
* Kilo extension on Open VSX: <https://open-vsx.org/extension/kilocode/kilo-code>
