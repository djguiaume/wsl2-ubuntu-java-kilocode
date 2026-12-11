# Architecture and interfaces

This document is the contract between the parts of the repository. Each part can be built and
tested on its own as long as it respects the interfaces below.

## Repository layout

| Path | Owner part | Content |
|------|-----------|---------|
| `VERSION` | all | Semver of the image, bundle and packages (single source of truth) |
| `build/Containerfile` | image | Multi-stage build: `packages` (builds the devbox-* .deb), `toolbox-oci`, `toolbox-wsl` |
| `build/versions.env` | image | Every pinned input: base image digest, apt snapshot date, JDK/Maven/Node.js/Kilo versions, URLs and SHA-256 |
| `build/scripts/` | image | Build-time scripts (install, harden, export, normalise) |
| `packages/devbox-*/` | image | Sources of the `devbox-base`, `devbox-java`, `devbox-node`, `devbox-kilo`, `devbox-org-config` Debian packages |
| `tests/image/` | image | Tests run against the built OCI image / rootfs with Docker (no Windows needed) |
| `Makefile` | image | `make oci`, `make wsl`, `make test`, `make packages`, `make clean` |
| `installer/` | installer | `Install-DevBox.ps1`, its module(s) and Pester tests |
| `config-templates/` | installer + image | Templates IT fills in; copied as the `config/` folder of the bundle |
| `schemas/` | installer + image | JSON schemas used by the installer to validate the config folder |
| `.github/workflows/` | ci | build, release, rescan, lint workflows |
| `security/` | ci | Vulnerability allowlist (`.trivyignore.yaml`, grype config), gitleaks config |
| `docs/` | docs | User, admin, troubleshooting, PoC findings, policies |

## Build outputs (`make` targets, used by CI)

- `make oci` builds the `toolbox-oci` target and tags it `toolbox-oci:$(VERSION)`.
- `make wsl` builds the `toolbox-wsl` target, exports and normalises the filesystem and writes
  `dist/toolbox-wsl-$(VERSION).wsl` (a gzip tar created with `--numeric-owner`, fixed mtimes)
  plus `dist/toolbox-wsl-$(VERSION).wsl.sha256`.
- `make packages` writes the `.deb` files to `dist/packages/`.
- `make test` runs `tests/image/` against `toolbox-oci:$(VERSION)` and the exported rootfs.
- `make bundle` assembles `dist/devbox-bundle-$(VERSION).zip` (layout below).

## Install bundle layout

```
devbox-bundle-<version>/
  Install-DevBox.ps1           # entry point (plus installer/*.psm1 if any)
  toolbox-wsl-<version>.wsl
  SHA256SUMS                   # sha256 of every file in the bundle
  *.sigstore.json              # cosign keyless bundles (added by the release workflow)
  schemas/                     # JSON schemas
  config/                      # filled in by IT, starts as a copy of config-templates/
    devbox.json                # distro name, install dir, default user, proxy, .wslconfig keys
    certs/*.crt                # extra CA certificates (PEM)
    maven/settings.xml         # global Maven settings (mirror, proxy, server placeholders)
    npm/npmrc                  # optional global npm config (registry proxy, cafile, ${ENV_VAR} tokens)
    kilo/kilo.jsonc            # provider, default model, permissions, MCP servers, MCP registry
    kilo/rules/*.md            # team rules / instructions
  ide/                         # optional, pre-seeded IDE payloads (VS Code Server, VSIX, IntelliJ backend, plugin zip)
```

## In-distro command `devbox` (from the `devbox-base` package)

The installer never mounts Windows drives. It drives the distro only through `wsl.exe` and these
commands. All of them exist in the image and are testable in a plain Linux container.

| Command | Runs as | Purpose |
|---------|---------|---------|
| `devbox version` | any | Prints the content of `/etc/devbox-release` |
| `devbox apply-config` | root | Reads a tar of the bundle `config/` folder (and optional `ide/`) on **stdin** and applies it: certs into the system store and every JDK truststore, Maven settings into `/etc/maven/settings.xml` (and `~/.m2` of the default user), `npm/npmrc` into `/etc/npmrc` (0644, same validation as the installer), Kilo files into `/etc/kilo/`. Idempotent. |
| `devbox set-secret <name>` | root | Reads a secret value on stdin and stores it in `/etc/kilo/secrets/<name>` readable only by the default user (e.g. the LLM API key) |
| `devbox create-user <name>` | root | Creates the non-root default user, sets it in `/etc/wsl.conf` `[user] default=`, locks root login |
| `devbox check [--json]` | any | Isolation drift check against the baseline (mounts, interop, Windows PATH, wsl.conf keys) |
| `devbox selftest [--json]` | any | `devbox check` plus toolchain checks: java 8/17/21, `mvn -v`, Maven mirror reachable, `node --version`, `npm --version`, npm registry reachable, `kilo --version`, managed Kilo config loaded, LLM endpoint reachable |
| `jdk use <8\|17\|21>` / `jdk list` | any | JDK switcher (sourced shell function + `update-alternatives`) |

Exit code is 0 on success, non-zero on failure. `--json` prints one JSON object
`{"ok": bool, "checks": [{"name", "ok", "detail"}]}`.

## Fixed paths inside the distro

- `/etc/devbox-release` — `DEVBOX_VERSION=`, `DEVBOX_BUILD_DATE=`, `DEVBOX_GIT_SHA=`, `UBUNTU_VERSION=`
- `/usr/lib/jvm/temurin-8`, `temurin-17`, `temurin-21` (default 21)
- `/opt/maven` (Maven 3.9.x), `/etc/maven/settings.xml`, `/etc/maven/toolchains.xml`
- `/opt/node` (Node.js LTS; `node`, `npm`, `npx` linked in `/usr/bin`), `/etc/npmrc` (global npm
  config, root-owned 0644; `/opt/node/etc/npmrc` is a symlink to it)
- `/etc/kilo/kilo.jsonc` (managed config, root-owned 0644), `/etc/kilo/rules/`, `/etc/kilo/secrets/`
- `/etc/wsl.conf`, `/etc/wsl-distribution.conf`
- `/usr/lib/devbox/` — implementation of the `devbox` command

## Isolation baseline (`/etc/wsl.conf`)

```
[boot]
systemd=true
[automount]
enabled=false
mountFsTab=false
[interop]
enabled=false
appendWindowsPath=false
[gpu]
enabled=false
[user]
default=<set at install>
```

## Rules

- Never download anything at runtime inside the distro; every binary is pinned by SHA-256 in
  `build/versions.env` and checked at build time.
- No Gradle. Maven only. JDKs are exactly Temurin 8, 17 and 21.
- Node.js (with npm) is the only extra language runtime: one LTS release in `/opt/node`, pinned by
  SHA-256 like every other binary (no nvm or other version manager). npm reaches only the registry
  set in `/etc/npmrc`.
- Do not mention any specific industry or organisation: say "restricted enterprise environments".
