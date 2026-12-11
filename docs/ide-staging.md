# IDE payloads: pre-seeding VS Code Server and the JetBrains backend

Issues #18 and #19, in-distro part. The distro has no internet access and no Windows mounts,
so the IDE components that normally download themselves into WSL are delivered in the bundle
`ide/` folder and installed by `devbox apply-config` (`/usr/lib/devbox/cmd/ide.sh`) for the
default user. Research and test results: [poc/vscode.md](poc/vscode.md),
[poc/intellij.md](poc/intellij.md).

## Bundle layout

```
devbox-bundle-<version>/
  ide/                                          # optional, filled by IT
    vscode/
      vscode-server-linux-x64.tar.gz            # exactly one, the commit of the pinned VS Code client
      extensions/
        kilocode.kilo-code-<v>@linux-x64.vsix   # any number of VSIX files
    jetbrains/
      ideaIU-<version>.tar.gz                   # exactly one Linux x64 IDE (remote development backend)
      plugins/
        kilocode-<v>.zip                        # plugin ZIPs for that backend
```

The installer streams `ide/` together with `config/` (one tar on stdin); `ide/` needs the
default user to exist, so the installer runs `devbox create-user` first. Running
`devbox apply-config` again with the same files changes nothing (each payload is marked with
its SHA-256).

## Getting the files (online, at bundle preparation time)

| File | Source |
|---|---|
| VS Code Server | `https://update.code.visualstudio.com/commit:<COMMIT>/server-linux-x64/stable`, where `<COMMIT>` is the commit of the VS Code client version deployed on the workstations (*Help > About*) |
| Kilo VSIX | Visual Studio Marketplace or Open VSX, **platform** package `linux-x64` of `kilocode.kilo-code` (it bundles the Linux `kilo` binary) |
| IntelliJ backend | `https://download.jetbrains.com/idea/ideaIU-<version>.tar.gz` (same version as the Windows client) |
| Kilo JetBrains plugin | JetBrains Marketplace, plugin `Kilo Code`, ZIP of the version compatible with that IDE build |

Record the SHA-256 of each file next to the bundle (the bundle `SHA256SUMS` covers them when
`ide/` is added before signing).

## What `devbox apply-config` does

VS Code (`ide/vscode/`):

1. reads `commit` from `product.json` of the tarball and unpacks it to
   `~/.vscode-server/bin/<commit>/` (plus the newer layout link
   `~/.vscode-server/cli/servers/Stable-<commit>/server`);
2. writes `~/.vscode-server/data/Machine/settings.json` if absent:
   `telemetry.telemetryLevel: off`, `extensions.autoUpdate: false`,
   `extensions.autoCheckUpdates: false`, `update.mode: none`;
3. writes `~/.vscode-server/server-env-setup`, which sources `/etc/profile.d/devbox-kilo.sh`
   (the Kilo offline switches for the extension host);
4. installs each VSIX with the server's own `code-server --install-extension` as the user.

JetBrains (`ide/jetbrains/`):

1. unpacks the IDE to `~/.cache/JetBrains/RemoteDev/dist/<top folder>/` (the location the IDE
   and Gateway use for WSL backends);
2. runs `bin/remote-dev-server.sh registerBackendLocationForGateway` as the user (a warning, not
   an error, if it fails: the backend can be selected from the IDE);
3. unpacks each plugin ZIP into `~/.local/share/JetBrains/<dataDirectoryName>/<plugin>/`
   (`dataDirectoryName` from `product-info.json`).

## Settings for IT on the Windows side

VS Code client (policies where they exist, [VS Code enterprise policies](https://code.visualstudio.com/docs/enterprise/policies)):

| Setting | Value | Why |
|---|---|---|
| `telemetry.telemetryLevel` | `off` (policy `TelemetryLevel`) | No telemetry from the client; the WSL extension then starts the server with telemetry off, and the Kilo extension sets `KILO_TELEMETRY_HOST_DISABLED=1` |
| `update.mode` | `none` (policy `UpdateMode`) | The client commit must stay equal to the pre-seeded server |
| `extensions.autoUpdate` | `false` (policy `ExtensionsAutoUpdate`) | No marketplace access |
| `remote.WSL.experimental.scriptLessStartup` | `true` | Needed with interop and automount off |
| `remote.WSL.downloadInBackground` | `false` | No background server downloads |

The WSL extension (`ms-vscode-remote.remote-wsl`) is installed on Windows from its VSIX by the
software distribution. JetBrains offline settings (`productsInfoUrl`, `clientDownloadUrl`, ...
under `HKLM\SOFTWARE\JetBrains\RemoteDev`) are in [poc/intellij.md](poc/intellij.md).

## Fallback: Kilo CLI in the IDE terminal

When the remote backend cannot be used (version mismatch, disk space, policy), keep the IDE on
Windows and use the Kilo CLI inside WSL from the IDE terminal:

- IntelliJ: *Settings > Tools > Terminal > Shell path* = `wsl.exe -d <distro> --cd ~`, then run
  `kilo` in the terminal tab. Do not install the Kilo plugin in the Windows IDE (it would start
  a Windows Kilo process).
- VS Code: terminal profile `wsl.exe -d <distro>`.

The project must live inside the distro (Windows drives are not mounted); the IDE sees it
through `\\wsl.localhost\<distro>\home\<user>\...`. Agent commands and edits run in WSL with the
managed `/etc/kilo` configuration.

## Disk space

About 1.1 GB per user for VS Code Server plus the Kilo extension (it bundles its own `kilo`
binary), about 2 GB for an IntelliJ backend.
