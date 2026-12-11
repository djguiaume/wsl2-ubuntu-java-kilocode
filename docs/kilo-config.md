# Kilo configuration reference (managed `/etc/kilo`)

Issue #4 (keys and precedence), used by #17 (managed defaults) and #20 (MCP allowlist, rules).
Everything below was read from the Kilo source of the pinned line (`Kilo-Org/kilocode` at
[`b6b344e9`](https://github.com/Kilo-Org/kilocode/tree/b6b344e9bd8c1f22f335d7960495a5188b6f6426),
package 7.8.44; the image ships 7.8.40, see `build/versions.env`) and checked against the
binary by `tests/image/in-container/oci-offline.sh` (`kilo debug config`, `kilo run` against a
fake OpenAI-compatible endpoint). Network-related findings are in [poc/kilo-cli.md](poc/kilo-cli.md).

Source files referenced below (all at that commit):

| Short name | File |
|---|---|
| `config.ts` | [packages/opencode/src/config/config.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/config/config.ts) (loading, merge order) |
| `managed.ts` | [packages/opencode/src/config/managed.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/config/managed.ts) (managed directory) |
| `schema` | [packages/core/src/v1/config/config.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/v1/config/config.ts) (all top-level keys) |
| `permission` | [packages/core/src/v1/config/permission.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/v1/config/permission.ts), evaluation in [packages/opencode/src/permission/index.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/opencode/src/permission/index.ts) |
| `mcp` | [packages/core/src/v1/config/mcp.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/v1/config/mcp.ts) |
| `policy` | [packages/core/src/policy.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/policy.ts), [packages/core/src/config/experimental.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/config/experimental.ts) |
| `flag.ts` | [packages/core/src/flag/flag.ts](https://github.com/Kilo-Org/kilocode/blob/b6b344e9bd8c1f22f335d7960495a5188b6f6426/packages/core/src/flag/flag.ts) (environment variables) |

The format is the opencode configuration format (Kilo is a fork); the upstream documentation
applies to the shared keys: [config](https://opencode.ai/docs/config/),
[providers](https://opencode.ai/docs/providers/), [permissions](https://opencode.ai/docs/permissions/),
[rules](https://opencode.ai/docs/rules/), [MCP servers](https://opencode.ai/docs/mcp-servers/).

## Where the files come from

```
bundle config/kilo/kilo.jsonc --+
                                 +-- devbox apply-config --> /etc/kilo/kilo.jsonc (root:root 0644)
/usr/share/devbox/kilo-baseline.jsonc (devbox-base)
bundle config/kilo/rules/*.md ----- devbox apply-config --> /etc/kilo/rules/*.md
devbox set-secret <name> (stdin) -------------------------> /etc/kilo/secrets/<name> (user 0400)
```

`devbox apply-config` merges the IT file over the baseline (`devboxlib.py kilo-render`) and then
forces the locked keys: `autoupdate: false`, `share: "disabled"`,
`experimental.openTelemetry: false`, and `/etc/kilo/rules/*.md` first in `instructions`.
Defaults added when IT does not set them: `enabled_providers` = the providers defined under
`provider`, `experimental.policies` = deny every provider except those, and the default
permissions (below). The installer validates the bundle file with
[`schemas/kilo.schema.json`](../schemas/kilo.schema.json) before it is copied.

Template: [`config-templates/kilo/kilo.jsonc`](../config-templates/kilo/kilo.jsonc) (commented),
rules sample: [`config-templates/kilo/rules/10-team.md`](../config-templates/kilo/rules/10-team.md).

## Precedence (managed config wins)

The managed directory is hard-coded to `/etc/kilo` on Linux (`managed.ts`); Kilo reads
`config.json`, `kilo.json` and `kilo.jsonc` there. Merge order in `config.ts`, later wins
(objects deep-merged, `instructions` concatenated and de-duplicated, other arrays replaced):

1. remote `.well-known` config of a logged-in "wellknown" auth entry
2. user global config `~/.config/kilo/{config.json,kilo.json,kilo.jsonc}`
3. `KILO_CONFIG` (file path)
4. project config (`kilo.json[c]` walking up from the cwd, `.kilo/` folders), skipped with
   `KILO_DISABLE_PROJECT_CONFIG=1`, **which the image sets** (see below)
5. `KILO_CONFIG_CONTENT` (inline JSON)
6. Kilo cloud organisation config (only when logged in to a Kilo account)
7. **managed `/etc/kilo/*`**
8. macOS MDM (not relevant)
9. `KILO_PERMISSION` (JSON merged into `permission` after the managed file)

Verified by test: a user `~/.config/kilo/kilo.jsonc` that sets `share`, `autoupdate`,
`enabled_providers` or `experimental.policies` does not change the effective value
(`oci-offline.sh`, "user cannot replace ...").

What this means:

| Can be enforced | Cannot be enforced by the config alone |
|---|---|
| Every key set in `/etc/kilo/kilo.jsonc` (scalar or the whole array) | Keys the managed file does not set: users can add them |
| Provider restriction (`enabled_providers`, `experimental.policies`) | Extra MCP servers under another name in the user config (reported by `devbox check`, check `kilo:mcp-unmanaged`, and `devbox selftest`, check `kilo:mcp-managed-only`). Project config is ignored (`KILO_DISABLE_PROJECT_CONFIG=1`) |
| Permission rules for a tool or pattern the managed file lists | Extra permission patterns the managed file does not list for a tool given as an object; set the tool to a single action string to lock it completely |
| Managed rules (`instructions` are concatenated, the managed entries always stay) | Extra rules files added by users or projects (`AGENTS.md`, user `instructions`) |
| | `KILO_PERMISSION` / `KILO_CONFIG_CONTENT` set by the user (reported by `devbox check`, check `kilo:no-override-env`) |
| | The `KILO_*` switches themselves: environment variables the user can unset or override (`devbox check` reports `KILO_DISABLE_PROJECT_CONFIG` overridden in its own environment, `kilo:project-config-disabled`) |

### Project configuration is disabled (`KILO_DISABLE_PROJECT_CONFIG=1`)

A cloned repository could otherwise define MCP servers (a `local` server is a command that Kilo
starts), permission patterns, agents and plugins through `kilo.json[c]` or `.kilo/` (audit M2).
The image sets `KILO_DISABLE_PROJECT_CONFIG=1` in `/etc/profile.d/devbox-kilo.sh`,
`/etc/environment` (devbox-kilo package) and the OCI image environment; VS Code Server sessions
source the same file through `~/.vscode-server/server-env-setup`. Consequences:

- project `kilo.json[c]` and `.kilo/` folders are not loaded (verified by test for MCP servers
  and permissions: `oci-offline.sh`, "project kilo.json cannot ..."). Whether a project
  `AGENTS.md` is still read with the switch set was not verified; it is text for the model, not
  configuration, and cannot start commands;
- team and project rules are supplied by IT as managed rules (`config/kilo/rules/*.md`, copied
  to `/etc/kilo/rules/`), or by the developer in the user configuration (`~/.config/kilo`);
- `devbox check` (`kilo:project-config-disabled`) and `devbox selftest`
  (`kilo:project-config-ignored`, with a probe `kilo.json`) report when project configuration is
  enabled again.

The variable is a user-controlled switch like the other `KILO_*` variables: a user can unset it
in their own shell. It protects against repositories, not against the user.

`autoupdate` and the telemetry switch are read from the user's global config only
(`Config.getGlobal()`), not from `/etc/kilo`: the image therefore also sets
`KILO_DISABLE_AUTOUPDATE=1`, `KILO_TELEMETRY_LEVEL=off` and the other `KILO_DISABLE_*`
switches in `/etc/profile.d/devbox-kilo.sh` and `/etc/environment` (`flag.ts`,
[poc/kilo-cli.md](poc/kilo-cli.md#environment-block-for-the-image)).

## Keys

### Provider and default model

| Key | Type | Notes |
|---|---|---|
| `provider.<id>.npm` | string | AI SDK package. `@ai-sdk/openai-compatible` is bundled in the binary: nothing is downloaded |
| `provider.<id>.name` | string | Display name |
| `provider.<id>.options.baseURL` | string | URL of the OpenAI-compatible API (the path that serves `/chat/completions`, usually ending in `/v1`) |
| `provider.<id>.options.apiKey` | string | `{file:/etc/kilo/secrets/<name>}` (recommended, written by `devbox set-secret`) or `{env:VAR}`; substitution is allowed in the managed file |
| `provider.<id>.options.headers` | object | Extra HTTP headers |
| `provider.<id>.models.<model>` | object | `name`, `limit.context`, `limit.output`; the model id sent to the API is `<model>` (or `id`) |
| `enabled_providers` | string[] | **Only** these providers are loaded (`schema`). Also skips the Kilo gateway catalogue when `kilo` is not listed |
| `disabled_providers` | string[] | Providers to hide |
| `model` | `"<provider>/<model>"` | Default model; `devbox apply-config` refuses a model whose provider is not enabled |
| `small_model` | `"<provider>/<model>"` | Used for titles and summaries; set it, otherwise Kilo may pick another provider |
| `experimental.policies` | `[{action, resource, effect}]` | Policy statements; action `provider.use`, effect `allow`/`deny`, **last matching statement wins** (`policy`: `findLast`). The baseline writes `deny *` followed by `allow <id>` per enabled provider |

### Permissions

`permission` is either one action for every tool or an object `tool -> rule` (`permission`).
An action is `"allow"`, `"ask"` or `"deny"`. A rule is an action or an object
`{ "<glob pattern>": action }`; patterns are evaluated in order and the **last** matching one
wins (`findLast` in `permission/index.ts`), so put `"*"` first.

| Tool key | Matches on | Toolbox default |
|---|---|---|
| `bash` | the command line, e.g. `"git status *": "allow"`, `"rm -rf *": "deny"` | `ask`, except a short allow list of read-only commands (`git status/diff/log`, `ls`, `pwd`) |
| `edit` | file path (covers write/patch) | `ask` |
| `read` | file path | Kilo default (`allow`) |
| `external_directory` | paths outside the project | `ask` |
| `webfetch` | URL (action only) | `deny` |
| `websearch` | action only | `deny` |
| `task`, `skill`, `todowrite`, `doom_loop`, `markdown_source`, `notebook_edit`, MCP tool names (`<server>_<tool>` globs) | | Kilo defaults |

**Permissions are usability guardrails, not a security control.** A rule matches the command
line only: `"curl *": "deny"` does not stop the same request through `python3`, `git`, `java` or
`bash -c`, all of which ship in the image. The templates therefore keep `bash` on `ask` with a
short allow list of read-only commands and do not ship `deny` patterns for network tools, which
would suggest a containment they cannot deliver (`rm -rf *` stays denied as protection against an
accident). Containment of the assistant and of builds running as the user relies on:

- the network egress firewall: Hyper-V firewall and proxy on the host
  ([host-policy.md](host-policy.md#3-network-egress-for-the-wsl-vm-hyper-v-firewall)), optionally
  the per-distro restriction `devbox.json` `network.egressAllow`;
- `KILO_DISABLE_PROJECT_CONFIG=1` (repositories cannot add MCP servers or permissions);
- the managed provider restriction (`enabled_providers`, `experimental.policies`).

### Rules / instructions

`instructions` is a list of file paths or globs loaded into every session. The baseline puts
`/etc/kilo/rules/*.md` first; `devbox apply-config` copies the bundle `config/kilo/rules/*.md`
there (the folder is replaced as a whole). Project `instructions` are ignored with
`KILO_DISABLE_PROJECT_CONFIG=1`; users can add their own in `~/.config/kilo`; managed entries
cannot be removed because the arrays are concatenated.

### MCP servers (allowlist)

`mcp.<name>` (`mcp`):

| Field | Local server | Remote server |
|---|---|---|
| `type` | `"local"` | `"remote"` |
| `command` | `["/path/to/server", "arg", ...]` | |
| `environment` (alias `env`) | `{ "VAR": "value" }` | |
| `url` | | `https://...` |
| `headers` | | `{ "Authorization": "Bearer {file:/etc/kilo/secrets/<name>}" }` |
| `oauth` | | object, or `false` to disable OAuth discovery |
| `enabled` | boolean | boolean |
| `timeout` | ms | ms |

`{ "enabled": false }` alone switches off a server of that name defined elsewhere: use it to
block known unwanted servers by name. The approved list is the `mcp` object of the managed
file. A user can still define servers under other names in `~/.config/kilo`; projects cannot,
because the image sets `KILO_DISABLE_PROJECT_CONFIG=1`. The real control for remote servers is
the network egress policy; local servers run with the user's own rights, like `bash`.
`devbox check` fails `kilo:mcp-unmanaged` when the user's global configuration defines servers
that the managed file does not define, and `devbox selftest` fails `kilo:mcp-managed-only` when
the effective configuration contains such servers.

### MCP registry / marketplace

The pinned Kilo release has **no configuration key for an MCP registry or marketplace URL**
(none in `schema`). The marketplace is a UI of the IDE extensions that writes the chosen server
into user or project configuration; offline it simply finds nothing. Consequences:

- nothing to set in `/etc/kilo`; the approved list above is the only source IT controls;
- servers added through the marketplace end up in user/project config and are reported by
  `devbox selftest`;
- re-check `schema` when bumping `KILO_VERSION` (`build/versions.env`).

### Locked keys

| Key | Value | Why |
|---|---|---|
| `autoupdate` | `false` | plus `KILO_DISABLE_AUTOUPDATE=1` (the key is read from the user config only) |
| `share` | `"disabled"` | plus `KILO_DISABLE_SHARE=1` |
| `experimental.openTelemetry` | `false` | plus `KILO_TELEMETRY_LEVEL=off` |

## Check what Kilo actually loads

```sh
kilo debug config | jq '{model, enabled_providers, share, autoupdate, permission, mcp: (.mcp|keys), instructions}'
devbox check           # kilo:project-config-disabled, kilo:mcp-unmanaged
devbox selftest        # kilo:managed-config-loaded, kilo:mcp-managed-only, kilo:project-config-ignored, llm:endpoint
```
