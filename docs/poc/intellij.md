# Spike #3: IntelliJ remote development into WSL with the Kilo JetBrains plugin, offline

Status: **possible but fragile; the fallback is the recommended default.**

* Only **JetBrains Remote Development with the IDE backend inside WSL** keeps the Kilo plugin's
  backend (and therefore the Kilo CLI process, agent commands and edits) inside the distro.
  IntelliJ's **native WSL mode** (IDE on Windows, recommended by JetBrains since 2026.2) runs all
  plugins on Windows, so Kilo would run as a Windows process: not acceptable for the isolation
  goal.
* The backend can be pre-seeded in the distro, but the documented offline mode needs an internal
  HTTP mirror for the JetBrains products list, client and JBR; the WSL connector itself is closed
  source. **Needs validation on a real machine.**
* The Kilo plugin has an **offline "bundled" build** (CLI embedded). The Marketplace build
  downloads the CLI from GitHub at connect time and fails offline.
* Kilo-Org/kilocode#15918 (custom provider (+) button disabled offline) is **open, no fix**.
  Not blocking for us because the provider comes from the managed `/etc/kilo` config.
* **Fallback (works with interop off, recommended default): IntelliJ on Windows + Kilo CLI in a
  terminal tab whose shell is `wsl.exe -d <distro>`.**

| | |
|---|---|
| Kilo plugin source read | `packages/kilo-jetbrains` at `b6b344e9` (7.8.44) |
| JetBrains docs | IntelliJ IDEA 2026.2/2026.3 help, JetBrains Platform blog (Sept 2026) |
| Date | 2026-12-11 |

## Acceptance criteria

| Criterion | Result | Fallback |
|---|---|---|
| IntelliJ backend pre-seeded in the distro for a pinned version; client connects offline | **Needs validation on a real machine.** Pre-seed path and registration command verified by documentation (SSH flow); WSL connector behaviour not documented | Fallback below |
| Kilo JetBrains plugin installed offline and configured with a custom provider | **Verified by source**: bundled ZIP needs no download; CLI reads `/etc/kilo` (same binary as [kilo-cli.md](kilo-cli.md), tested). Plugin UI not tested (no IDE here). #15918 open | Managed config instead of the (+) dialog |
| Fallback validated: IntelliJ on Windows with the Kilo CLI in a WSL terminal | **Verified by documentation/source** (Windows-to-Linux `wsl.exe` is unaffected by `[interop] enabled=false`); Kilo CLI part **verified by test here**; terminal profile **needs validation on a real machine** | none needed |
| Findings written | Done | |

## 1. Which JetBrains WSL mode runs Kilo inside WSL

From [The evolution of WSL support in JetBrains IDEs](https://blog.jetbrains.com/platform/2026/09/the-evolution-of-wsl-support-in-jetbrains-ides/):

| Mode | Where the IDE and plugins run | Kilo CLI runs in | Fit |
|---|---|---|---|
| 9P / `\\wsl$` projects (legacy) | Windows | Windows | No |
| **Native mode** (2026.2+, IntelliJ IDEA, WebStorm, PhpStorm): IDE on Windows, small Rust agent "IJent" inside WSL for files and processes | Windows | Windows (the plugin starts `kilo serve` with a plain `ProcessBuilder`, [`KiloBackendCliManager.kt`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-jetbrains/backend/src/main/kotlin/ai/kilocode/backend/cli/KiloBackendCliManager.kt)) and it would read `%ProgramData%\kilo` | No |
| **Remote Development**, backend in WSL, thin client (or the Windows IDE as client) | Backend in WSL; UI plugins on the client | **WSL** (the Kilo plugin is split: `kilo.jetbrains.frontend` on the client, `kilo.jetbrains.backend` on the host, [`plugin.xml`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-jetbrains/src/main/resources/META-INF/plugin.xml)) | **Yes** |
| WSLg (IDE as Linux GUI app) | WSL | WSL | No: `[gpu] enabled=false`, not supported by JetBrains |

JetBrains calls the Welcome-screen Remote Development entry for WSL "no longer the recommended
way" but it still works. To stop the IDE from opening WSL projects natively, users must keep
**Advanced Settings > "Open WSL projects natively as local projects (without Remote
Development)"** off ([remote development docs](https://www.jetbrains.com/help/idea/2026.3/remote-development-a.html#run_in_wsl)).

## 2. Backend installation in WSL and offline pre-seeding

* Gateway or the IDE Welcome screen: *Remote Development > WSL > New Connection > distro > IDE
  version > Start IDE and Connect*; "the backend IDE is downloaded" into the distro
  ([docs](https://www.jetbrains.com/help/idea/2026.3/remote-development-a.html#run_in_wsl)).
  Since 2025.3 the remote project can open in the same window as the local IDE.
* Default install location on the remote: `~/.cache/JetBrains/RemoteDev/dist/<hash>_<product>-<version>/`
  (documented for SSH; same folder name for WSL per the
  [troubleshooting page](https://www.jetbrains.com/help/idea/remote-development-troubleshooting.html)).
* Pre-seed (documented for SSH hosts, applies to any Linux host): unpack the pinned
  `ideaIU-<version>.tar.gz` (Linux x64) in the distro, then from its `bin/` run
  `./remote-dev-server.sh registerBackendLocationForGateway` so Gateway lists it as an installed
  backend. Plugins of the backend go to `~/.local/share/JetBrains/<product><version>/`.
* [Fully offline mode](https://www.jetbrains.com/help/idea/2026.2/fully-offline-mode.html):
  run the Linux-only *JetBrains Client Downloader* online
  (documented example: `--products-filter IU --build-filter <build> --platforms-filter linux-x64
  --download-backends <dir>`, then a second run without `--download-backends` for clients and
  JBR; see `jetbrains-clients-downloader -h`), host the result on an internal web server (the internal repository
  manager's raw/generic repository can serve it), and set the Gateway settings `productsInfoUrl`,
  `clientDownloadUrl`, `jreDownloadUrl`, `pgpPublicKeyUrl` as string values under
  `HKLM\SOFTWARE\JetBrains\RemoteDev` (or HKCU). Optional client version lock:
  `versionManagementEnabled`.
* Sizes: backend about 2 GB extra disk (JetBrains blog), JetBrains recommends 8 GB RAM / 4 CPUs
  for the host: raise the `.wslconfig` memory limit accordingly.

### Does it need interop or `\\wsl$`?

* The Windows side controls the distro through `wsl.exe` (Windows-to-Linux), which
  `[interop] enabled=false` does not block: that key only stops Linux from launching Windows
  executables ([wsl.conf](https://learn.microsoft.com/windows/wsl/wsl-config#interop-settings)).
* Windows reading the Linux file system through `\\wsl$` / `\\wsl.localhost` is the 9P server
  of WSL itself, independent of `[automount]` (which is the opposite direction).
* Nothing in the docs states that the backend calls Windows executables or needs `/mnt/c`.
  JetBrains does not document the WSL connector transport (closed source), so: **needs validation
  on a real machine** with the isolation baseline. Test plan: connect once with network to
  observe, then repeat with the distro offline and the backend pre-seeded; watch
  `~/.cache/JetBrains/RemoteDev/` and the Gateway log.

## 3. Kilo JetBrains plugin offline

* Two builds per release ([RELEASING.md](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-jetbrains/RELEASING.md)):
  * **Marketplace build**: no CLI inside; at connect time the backend downloads
    `https://github.com/Kilo-Org/kilocode/releases/download/...` (and `api.github.com` for the
    release) into `<IDE system dir>/kilo/cli/<version>/<platform>/`
    ([`KiloCliDownloader.kt`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-jetbrains/backend/src/main/kotlin/ai/kilocode/backend/cli/KiloCliDownloader.kt)).
    **Fails offline.**
  * **Bundled build** `kilo-code-<version>-bundled.zip` on the GitHub release (signed, CLI for all
    platforms embedded, "runtime extracts the bundled current-platform CLI instead of downloading
    it"). Extracted to `<IDE system dir>/kilo/repo-cli/<version>/<platform>/bin/kilo`
    (`KiloRepoCli.kt`). **Use this one.** Its stable custom plugin repository
    `https://kilo-org.github.io/kilocode/jetbrains/updatePlugins.xml` must not be configured
    (no internet); updates come with the bundle.
* Install on the **backend** (WSL side) offline: unzip the bundled ZIP into
  `~/.local/share/JetBrains/<product><version>/` of the default user (the documented backend
  plugin folder; `remote-dev-server.sh installPlugins` needs Marketplace access). The frontend
  module is delivered to the client by the IDE in split mode (to validate).
* Fallback if the bundled ZIP is not available for a version: pre-create the download cache
  `<system dir>/kilo/cli/<version>/<platform>/bin/kilo` plus the `.complete` marker file from the
  pinned CLI tarball of [kilo-cli.md](kilo-cli.md).
* Environment: the backend builds the CLI environment from `EnvironmentUtil.getEnvironmentMap()`
  (the IDE's login-shell environment, so `/etc/profile.d/kilo.sh` applies) and adds its own
  `KILO_*` variables; it forces `KILO_TELEMETRY_LEVEL=off` only in dev mode, so the image's
  system-wide variable is required.
* Configuration: the CLI reads `/etc/kilo/kilo.jsonc` with the internal provider,
  `enabled_providers` and `model`; no UI step is needed.

### Kilo-Org/kilocode#15918

[Issue #15918](https://github.com/Kilo-Org/kilocode/issues/15918), "Custom provider (+) button is
disabled in air-gapped environments even though adding a provider shouldn't require internet",
opened 2026-11-06 for the JetBrains plugin (bundled "Kilo Core" build, Windows). State: **open**,
labels `bug`, `area:jetbrains`, `needs-triage`; no maintainer comment and no linked PR.

Source reading (`ProvidersSettingsUi.kt`): the (+) action is enabled only when the panel is not
`busy`, and the panel is busy while it loads the provider state from the CLI. Offline, that load
waits on network calls (models catalogue, Kilo gateway), which is a plausible cause. With our
environment variables (`KILO_DISABLE_MODELS_FETCH=1`) and `enabled_providers` the CLI answers
`GET /provider` immediately offline (tested in [kilo-cli.md](kilo-cli.md#test-results)), so the
button may work, but we do not depend on it: the provider is in the managed config. **Needs
validation on a real machine.**

## 4. Fallback: IntelliJ on Windows + Kilo CLI in a WSL terminal

* IntelliJ runs on Windows (project either in the distro via native WSL mode, or a Windows
  checkout). In *Settings > Tools > Terminal*, set **Shell path** to
  `wsl.exe -d <distro> --cd ~` (or add it as a terminal profile). `wsl.exe` from Windows starts a
  Linux shell; interop off only blocks the reverse direction, so this works in the isolated
  distro.
* The user runs `kilo` (TUI) in that tab. Agent commands and edits happen inside WSL with the
  managed config; the CLI was tested offline in [kilo-cli.md](kilo-cli.md).
* Limits: no Kilo UI inside the editor (no inline diffs); the project must live in the distro for
  Kilo to edit it (Windows files are not mounted). With native WSL mode the editor and Kilo see
  the same files through `\\wsl.localhost\<distro>\home\<user>\...`.
* Do **not** install the Kilo JetBrains plugin on the Windows IDE in this setup: it would start a
  Windows Kilo process.

## Sources

* JetBrains: [Remote development overview](https://www.jetbrains.com/help/idea/2026.3/remote-development-overview.html),
  [Connect to WSL2](https://www.jetbrains.com/help/idea/2026.3/remote-development-a.html#run_in_wsl),
  [Fully offline mode](https://www.jetbrains.com/help/idea/2026.2/fully-offline-mode.html),
  [Work inside a remote project (plugins)](https://www.jetbrains.com/help/idea/2026.3/work-inside-remote-project.html),
  [Troubleshooting](https://www.jetbrains.com/help/idea/remote-development-troubleshooting.html),
  [WSL in IntelliJ](https://www.jetbrains.com/help/idea/2026.3/how-to-use-wsl-development-environment-in-product.html),
  [Platform blog, Sept 2026](https://blog.jetbrains.com/platform/2026/09/the-evolution-of-wsl-support-in-jetbrains-ides/)
* Kilo source at `b6b344e9`: [`packages/kilo-jetbrains/README.md`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-jetbrains/README.md),
  `RELEASING.md`, `backend/.../cli/KiloBackendCliManager.kt`, `KiloCliDownloader.kt`,
  `KiloRepoCli.kt`, `frontend/.../settings/providers/ProvidersSettingsUi.kt`
* Issue: <https://github.com/Kilo-Org/kilocode/issues/15918>
* WSL interop semantics: <https://learn.microsoft.com/windows/wsl/wsl-config>
