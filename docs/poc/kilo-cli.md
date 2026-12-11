# Spike #1: Kilo CLI offline against an OpenAI-compatible endpoint

Status: **works**. The pinned Kilo CLI binary runs fully offline against an internal
OpenAI-compatible endpoint configured only through `/etc/kilo/kilo.jsonc`. Five environment
variables are mandatory because the managed config alone does **not** stop telemetry or the
models catalogue fetch (verified by test below).

| | |
|---|---|
| Tested binary | `@kilocode/cli-linux-x64` **7.8.40** (npm tarball, contains `bin/kilo`, a Bun single-file executable) |
| Source read | `Kilo-Org/kilocode` `main` at `b6b344e9` (package version 7.8.44) |
| Test environment | Docker `ubuntu:26.04`, `--network none`, fake DNS + fake OpenAI stub, `strace -f -e trace=connect` |
| Date | 2026-12-11 |

## Acceptance criteria

| Criterion | Result | Evidence |
|---|---|---|
| Kilo CLI runs from a pinned release binary, no download at runtime | **Verified by test here** | `kilo --version` and `kilo run` work with no network at all; no `npm`/`bun` needed |
| Custom provider (baseURL, models, API key from env/file) via `/etc/kilo` managed config | **Verified by test here** | `{file:...}` and `{env:...}` both resolved; the stub received `Authorization: Bearer <key>` |
| Telemetry, sharing and auto-update off, no outbound calls besides the LLM endpoint | **Verified by test here** (DNS log + `strace` connect log) for `kilo run` and `kilo serve`; remaining hosts verified by source | See [Test results](#test-results) |
| Findings written to `docs/poc/kilo-cli.md` | Done | this file |

Inside a real WSL2 distro the only difference is the network stack; the CLI behaviour is the
same Linux binary. **Needs validation on a real machine**: run `devbox selftest` with a packet
capture on the Windows host (`pktmon` or the Hyper-V firewall log) to confirm the same result.

## 1. Pinned binary

* The npm package `@kilocode/cli` is only a launcher; the real binary is in the per-platform
  package `@kilocode/cli-linux-x64` (also `-baseline` for CPUs without AVX2, `-musl` variants).
  Tarball: `https://registry.npmjs.org/@kilocode/cli-linux-x64/-/cli-linux-x64-7.8.40.tgz`,
  sha256 `2f2237fac75e48e61fb0de99bc7ebf3bdb74a8005e9b005473c480a4f68a2cc9`,
  npm integrity `sha512-md0XduetbCltRCF9rcKKe4dWfCpi4wFeFev+lTZZzyFMunPMEmJb99gNUtleIkxX1VTQCi0Qbpf+kVZD6fRitg==`.
  The same binary is attached to the GitHub releases of `Kilo-Org/kilocode`.
* Content of `package/bin/`: `kilo` (265 MB, dynamically linked against glibc), `bwrap`,
  `kilo-sandbox-seccomp`, two sandbox helper `.js` files, `tree-sitter/`, `console/` (embedded
  web UI assets), `licenses/`. Install the whole `bin/` directory (the helpers are looked up next
  to the executable), e.g. into `/usr/lib/kilo/bin/` with a symlink `/usr/bin/kilo`.
* Do **not** install it under a path containing `.local/bin`, `.kilo/bin` or `npm`: the
  installation-method detection ([`installation/index.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/installation/index.ts))
  then treats it as a `curl`/`npm` install. Auto-upgrade only runs for npm/yarn/pnpm/bun installs
  ([`cli/upgrade.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/cli/upgrade.ts)),
  and there is no `npm` in the image, so a system path yields `unknown` = never upgrades.
* The VS Code extension and the JetBrains plugin ship **their own copy** of the same binary
  (see [vscode.md](vscode.md), [intellij.md](intellij.md)); all copies read the same `/etc/kilo`.

## 2. Managed config and precedence

The managed directory is hard-coded: `/etc/kilo` on Linux, `%ProgramData%\kilo` on Windows,
`/Library/Application Support/kilo` on macOS
([`config/managed.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/config/managed.ts)).
Files loaded from it: `config.json`, `kilo.json`, `kilo.jsonc` (and legacy `opencode.json[c]`).

Merge order in [`config/config.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/config/config.ts)
(later wins; objects are deep-merged, arrays such as `instructions`/`plugin` are concatenated):

1. Remote `.well-known/opencode` config of a "wellknown" auth entry (only if the user logged in to one)
2. Global user config `~/.config/kilo/{config.json,kilo.json,kilo.jsonc,opencode.json,opencode.jsonc}`
3. `KILO_CONFIG` (explicit file path)
4. Project config `kilo.json[c]` / `opencode.json[c]` walking up from the cwd, and `.kilo/` directories (skipped when `KILO_DISABLE_PROJECT_CONFIG=1`)
5. `KILO_CONFIG_CONTENT` (inline JSON)
6. Kilo cloud organisation config (only when logged in to a Kilo account with an organisation)
7. **Managed `/etc/kilo/*`** (wins over everything above)
8. macOS MDM plist (macOS only)
9. `KILO_PERMISSION` environment variable (JSON, deep-merged into `permission` **after** the managed config)

Consequences for the image:

* Keys set in `/etc/kilo/kilo.jsonc` cannot be overridden by user or project config, but a
  user can **add** providers, MCP servers or permission patterns the managed file does not set.
  Use `enabled_providers` to restrict providers (verified: with `["internal"]` only the internal
  provider is listed by `GET /provider`). Permission precedence details belong to #4.
* `KILO_PERMISSION` is applied after the managed file: do not let it be set system-wide
  (the drift check #33 can test for it).
* `{env:VAR}` and `{file:path}` substitution is allowed in the managed file (it is loaded as a
  trusted source; untrusted project config may not use `{env:}`). Verified both:
  `"apiKey": "{file:/etc/kilo/secrets/llm-api-key}"` and `"apiKey": "{env:LLM_API_KEY}"`.
  The file form matches `devbox set-secret` (file readable only by the default user).
* **Important:** the telemetry switch (`experimental.openTelemetry`) and `autoupdate` are read
  through `Config.getGlobal()`, which only covers the *user's global* config, **not** `/etc/kilo`
  ([`kilocode/cli/setup.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/kilocode/cli/setup.ts),
  `cli/upgrade.ts`). Test confirmed: with `"experimental": {"openTelemetry": false}` in
  `/etc/kilo/kilo.jsonc` the CLI still resolved `us.i.posthog.com`. Use the environment variables
  below; keep the keys in the managed file anyway for documentation and future versions.

Managed config used in the test (minimal provider part; full template is #4/#17):

```jsonc
{
  "$schema": "https://app.kilo.ai/config.json",
  "provider": {
    "internal": {
      "npm": "@ai-sdk/openai-compatible",          // bundled in the binary, not downloaded
      "name": "Internal LLM gateway",
      "options": {
        "baseURL": "http://llm.gateway.test:8080/v1",
        "apiKey": "{file:/etc/kilo/secrets/llm-api-key}"
      },
      "models": {
        "test-model": { "name": "Test model", "limit": { "context": 32000, "output": 4096 } }
      }
    }
  },
  "enabled_providers": ["internal"],
  "model": "internal/test-model",
  "small_model": "internal/test-model",              // otherwise title/summary calls may pick another provider
  "share": "disabled",
  "autoupdate": false,
  "experimental": { "openTelemetry": false },
  "permission": { "webfetch": "deny", "websearch": "deny" }   // agent-initiated egress, see below
}
```

## 3. Outbound hosts and how to neutralise each

Found by reading the source (`packages/opencode`, `packages/core`, `packages/kilo-gateway`,
`packages/kilo-telemetry`) and confirmed for the first two by the test.

| Host | Purpose | Trigger | Neutralise | Status |
|---|---|---|---|---|
| `us.i.posthog.com` | Product telemetry (PostHog, [`kilo-telemetry/src/client.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-telemetry/src/client.ts)) | Every start (`trackCliStart`) | `KILO_TELEMETRY_LEVEL=off` (also `KILO_TELEMETRY_HOST_DISABLED=1`, set by the VS Code extension when VS Code telemetry is off) | Verified by test |
| `models.dev` | Models catalogue, fetched at start and every 60 min ([`core/src/models-dev.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/models-dev.ts)) | Every start | `KILO_DISABLE_MODELS_FETCH=1`; optional offline catalogue file via `KILO_MODELS_PATH`, or internal mirror via `KILO_MODELS_URL` | Verified by test |
| `api.kilo.ai`, `ai-gateway.kilo.ai`, `auto-routing.kiloapps.io` | Kilo gateway provider: model list, chat, auto-routing | Only when provider `kilo` is enabled | `enabled_providers: ["internal"]` (the `kilo` member catalogue is skipped when `kilo` is not enabled, [`provider/models.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/provider/models.ts)); defence in depth: `KILO_API_URL`/`KILO_AI_GATEWAY_URL`/`KILO_AUTO_ROUTING_URL` can point to a dead local address | Verified by test (no lookup) |
| `app.kilo.ai`, `uts.kiloapps.io`, `events.kiloapps.io` | Kilo account login, org config, event service | Only after `kilo auth login` to a Kilo account | Do not log in; block at the proxy | Source |
| `ingest.kilosessions.ai`, `cloud-agent-next.kilosessions.ai` | Cloud session sync / sharing | Shared sessions or logged-in account | `KILO_DISABLE_SHARE=1`, `KILO_DISABLE_SESSION_INGEST=1`, `"share": "disabled"` | Source |
| `opncd.ai` | Upstream opencode share backend | `/share` | Same as above | Source |
| `registry.npmjs.org` | npm install of config plugins (`"plugin": ["pkg@ver"]`) and of local plugin dependencies in `.kilo/` dirs ([`core/src/npm-config.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/npm-config.ts) honours `.npmrc` `registry`) | Only if a config declares an npm plugin | Do not declare npm plugins in the managed config; optionally point `.npmrc` `registry=` to the internal npm mirror or to nothing; `KILO_DISABLE_DEFAULT_PLUGINS=1` keeps the built-in indexing/atomic-chat plugins off | Source; test showed no npm lookup with defaults |
| `registry.npmjs.org`, `formulae.brew.sh`, `raw.githubusercontent.com` | Auto-upgrade / `kilo upgrade` version check | Interactive TUI start, only for npm/yarn/pnpm/bun installs | `KILO_DISABLE_AUTOUPDATE=1` (the managed `autoupdate` key is **not** read here) | Source |
| `www.eclipse.org`, `github.com`, `api.github.com`, `download-cdn.jetbrains.com`, `api.releases.hashicorp.com` | Automatic LSP server downloads (e.g. `jdtls` for `.java` files) ([`lsp/server.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/lsp/server.ts)) | Agent touches a file type whose LSP is missing | `KILO_DISABLE_LSP_DOWNLOAD=1`. Optional: ship `jdtls` in the image later | Source |
| `mcp.exa.ai`, `search.parallel.ai` | Web search tools | Only if `KILO_ENABLE_EXA`/`KILO_ENABLE_PARALLEL`/`KILO_EXPERIMENTAL` | Leave those unset; `permission.websearch: deny` | Source |
| Any URL | `webfetch` tool, MCP servers, `git clone` | Agent decision | `permission.webfetch: deny`; MCP allowlist (#20); the corporate proxy is the real control | Source |
| `us.i.posthog.com` via OTLP | OpenTelemetry export | Only if `OTEL_EXPORTER_OTLP_ENDPOINT` is set | Leave unset | Source |

Built-in skills from Claude Code directories (`~/.claude`) and external skills are local files,
not network calls; `KILO_DISABLE_CLAUDE_CODE=1` and `KILO_DISABLE_EXTERNAL_SKILLS=1` only
keep the configuration surface small.

### Environment block for the image

Put this (with `export`) in `/etc/profile.d/kilo.sh`, and the same `KEY=value` lines in
`/etc/environment` for non-login PAM sessions. The VS Code remote extension host and the
JetBrains backend resolve their environment from a login shell, so they inherit
`/etc/profile.d`; for VS Code also source the file from `~/.vscode-server/server-env-setup`
(see [vscode.md](vscode.md)). Commands started by `wsl.exe -e` without a shell do not read any
of these files.

```sh
KILO_TELEMETRY_LEVEL=off          # mandatory: managed config does not stop PostHog
KILO_DISABLE_MODELS_FETCH=1       # mandatory: models.dev fetch at start + hourly
KILO_DISABLE_AUTOUPDATE=1         # mandatory: managed "autoupdate" is not read by the upgrade check
KILO_DISABLE_SHARE=1
KILO_DISABLE_SESSION_INGEST=1
KILO_DISABLE_LSP_DOWNLOAD=1       # stops jdtls download from eclipse.org
KILO_DISABLE_DEFAULT_PLUGINS=1
KILO_DISABLE_EXTERNAL_SKILLS=1
KILO_DISABLE_CLAUDE_CODE=1
KILO_DATA_COLLECTION=deny
```

The minimal set that produced zero outbound traffic in the test was
`KILO_TELEMETRY_LEVEL=off` + `KILO_DISABLE_MODELS_FETCH=1`; the others close paths that the
test did not exercise (TUI start, LSP, sharing).

## Test results

Harness (scripts kept out of the repository; reproduced here in short):

* `fake_dns.py`: UDP server on `127.0.0.1:53` that logs every query name and answers NXDOMAIN;
  `/etc/resolv.conf` points to it and `/etc/hosts` maps `llm.gateway.test` to `127.0.0.1`.
* `fake_llm.py`: `http.server` stub answering `GET /v1/models` and `POST /v1/chat/completions`
  (SSE stream and plain JSON) with "PONG from fake internal LLM", logging path and
  `Authorization` header.
* Container: `docker run --network none --cap-add SYS_PTRACE ubuntu:26.04` (+ `strace`,
  `python3`), binary mounted read-only at `/opt/kilo/bin`, config copied to
  `/etc/kilo/kilo.jsonc`, key in `/etc/kilo/secrets/llm-api-key`, run as non-root user `dev`:
  `strace -f -e trace=connect su dev -c "env <vars> /opt/kilo/bin/kilo run 'say ping'"`.

| Scenario | Output | DNS queries logged | `connect()` to inet sockets |
|---|---|---|---|
| `kilo --version` | `7.8.40` | none | none |
| `kilo run`, managed config only (no env vars) | `PONG from fake internal LLM` | `models.dev` x12, `us.i.posthog.com` x12 | 12 x DNS, 1 x LLM `127.0.0.1:8080` |
| `kilo run`, managed config + env block | `PONG from fake internal LLM` | **none** | **1 x LLM only** |
| `kilo run`, only `KILO_TELEMETRY_LEVEL=off` + `KILO_DISABLE_MODELS_FETCH=1` | PONG | none | 1 x LLM only |
| `kilo run`, API key via `{env:LLM_API_KEY}` | PONG, stub saw `Bearer sk-test-from-env` | none | 1 x LLM only |
| `kilo serve` + `GET /config`, `/provider`, `/config/providers`, `/agent` (what the IDE plugins do), no env vars | 200 OK | `models.dev`, `us.i.posthog.com` | DNS only |
| `kilo serve` + same calls, env block | 200 OK; only provider `internal` listed; `plugin: []` | **none** | **none** |

The request body confirmed the managed model (`"model":"test-model"`) and the key from the
managed secret file (`Authorization: Bearer sk-test-from-file`).

Not exercised by the test (no TTY): the interactive TUI. Its extra network path is the upgrade
check, closed by `KILO_DISABLE_AUTOUPDATE=1` and by the install path (method `unknown`).

## Risks and fallbacks

| Risk | Fallback |
|---|---|
| A future Kilo version adds a new endpoint or renames a flag | Pin the version in `build/versions.env`; re-run this harness in CI (`tests/image/`) on every Kilo bump: it fails if any DNS query other than the LLM host appears |
| User unsets the env vars in their shell | Network egress is the real control: the WSL VM only reaches the internal LLM gateway and repository managers (proxy allowlist / Hyper-V firewall, see [host-policy.md](../host-policy.md)); telemetry calls then fail silently (bounded 2 s shutdown timeout in `setup.ts`) |
| User adds their own provider in `~/.config/kilo` | `enabled_providers` in the managed file wins; the proxy blocks other hosts |
| `{file:}` secret readable by the user | Intended: the key is per user; rotate through `devbox set-secret` |

## Sources

* Kilo source at `b6b344e9`: [`core/src/flag/flag.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/flag/flag.ts),
  [`config/config.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/config/config.ts),
  [`config/managed.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/config/managed.ts),
  [`config/variable.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/config/variable.ts),
  [`kilo-telemetry/src/telemetry.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-telemetry/src/telemetry.ts),
  [`kilo-gateway/src/api/constants.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/kilo-gateway/src/api/constants.ts),
  [`kilo-sessions/kilo-sessions.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/kilo-sessions/kilo-sessions.ts),
  [`share/share-next.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/share/share-next.ts),
  [`effect/runtime-flags.ts`](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/effect/runtime-flags.ts)
* npm package: <https://www.npmjs.com/package/@kilocode/cli-linux-x64>
* Upstream opencode config documentation (same schema, `{env:}`/`{file:}`): <https://opencode.ai/docs/config/>
