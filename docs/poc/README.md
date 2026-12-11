# Proof-of-concept findings (milestone M0)

No Windows machine was available. Each spike combines official documentation, the source code
of the components (Kilo `Kilo-Org/kilocode` at `b6b344e9`, the VS Code WSL extension 1.104.7
VSIX, the WSL ADMX) and, where possible, a Linux test in Docker `ubuntu:26.04` with
`--network none`. Every acceptance criterion in the spike files is marked **verified by test
here**, **verified by documentation/source** or **needs validation on a real machine**, with
its fallback.

| Issue | Spike | Conclusion | Risk | Fallback |
|---|---|---|---|---|
| #1 | [Kilo CLI offline](kilo-cli.md) | **Works.** Pinned CLI 7.8.40 binary runs offline against an OpenAI-compatible endpoint from `/etc/kilo/kilo.jsonc` (`{file:}`/`{env:}` key). With the env block, zero outbound traffic except the LLM (tested with DNS log + `strace`). Managed config alone does **not** stop telemetry (PostHog) or the `models.dev` fetch. | Low. New endpoints in future versions: re-run the harness on every Kilo bump; egress firewall as the real control | n/a |
| #2 | [VS Code Remote WSL](vscode.md) | **Works with `remote.WSL.experimental.scriptLessStartup: true`** (by source). Default start-up runs `wslServer.sh` from `/mnt/c` and is blocked by automount off. Server pre-seeding in `~/.vscode-server/bin/<commit>` and offline Kilo VSIX install **tested**. | Medium: the needed mode is marked experimental; client and server commit must stay pinned together | Remote - SSH into the distro; or VS Code on Windows + Kilo CLI in a `wsl.exe -d <distro>` terminal |
| #3 | [IntelliJ remote dev](intellij.md) | **Possible, not validated.** Only Remote Development (backend in WSL) keeps Kilo in WSL; native WSL mode runs plugins and Kilo on Windows. Offline needs the bundled Kilo plugin ZIP and a pre-seeded backend (+ internal mirror for the offline Gateway mode). Kilo-Org/kilocode#15918 still open, avoided by managed config. | High: closed-source WSL connector, ~2 GB backend, recommended path deprecated by JetBrains | **Default:** IntelliJ on Windows + Kilo CLI in a `wsl.exe -d <distro>` terminal (works with interop off) |
| #5 | [Install without admin rights](install-without-admin.md) | Written separately; see the file. | see file | see file |
| #32 | [Host policy pack](../host-policy.md) | Exact WSL ADMX/Intune names and registry values for every requested lock, Hyper-V firewall egress, Defender for Endpoint WSL plug-in guide. | Low; policies only apply to Store WSL (inbox WSL turned off) | n/a |

## Facts the image and installer must apply

1. **Kilo environment** (`/etc/profile.d/kilo.sh` and `/etc/environment`): `KILO_TELEMETRY_LEVEL=off`,
   `KILO_DISABLE_MODELS_FETCH=1`, `KILO_DISABLE_AUTOUPDATE=1`, `KILO_DISABLE_SHARE=1`,
   `KILO_DISABLE_SESSION_INGEST=1`, `KILO_DISABLE_LSP_DOWNLOAD=1`,
   `KILO_DISABLE_DEFAULT_PLUGINS=1`, `KILO_DISABLE_EXTERNAL_SKILLS=1`,
   `KILO_DISABLE_CLAUDE_CODE=1`, `KILO_DATA_COLLECTION=deny`. Never set `KILO_PERMISSION`
   system-wide (it is applied after `/etc/kilo`).
2. **Kilo config precedence** (later wins): remote well-known < `~/.config/kilo` < `KILO_CONFIG`
   < project `kilo.json[c]`/`.kilo/` < `KILO_CONFIG_CONTENT` < Kilo cloud org < **`/etc/kilo`** <
   `KILO_PERMISSION`. Use `enabled_providers` to lock the provider and set both `model` and
   `small_model`.
3. **Kilo binary**: install the whole `bin/` of `@kilocode/cli-linux-x64` to a system path (not
   `~/.local/bin`). The VS Code extension and the JetBrains plugin each bundle their own copy;
   pin all three to the same version.
4. **VS Code**: server at `~/.vscode-server/bin/<commit>/` (classic layout used by the WSL
   extension); the CLI layout `~/.vscode-server/cli/servers/Stable-<commit>/server` is only used
   with an exec server (optional symlink). Install the Kilo VSIX with
   `~/.vscode-server/bin/<commit>/bin/code-server --install-extension <vsix>`. Write
   `~/.vscode-server/server-env-setup` sourcing `/etc/profile.d/kilo.sh`. Client settings:
   `remote.WSL.experimental.scriptLessStartup: true`, `remote.WSL.downloadInBackground: false`,
   `telemetry.telemetryLevel: off`, `update.mode: none`.
5. **JetBrains**: use the `kilo-code-<version>-bundled.zip` plugin build, never the Marketplace
   build offline.
