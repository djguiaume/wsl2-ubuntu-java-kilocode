## What and why

<!-- What does this change, and why? Link the issue: "Fixes #123" / "Part of #123". -->

## How it was tested

<!-- Local commands, CI run, manual test on a Windows machine (WSL2), ... -->

## Checklist

- [ ] The change is in a pull request into `main` and I have read the whole diff (also when an AI assistant wrote it).
- [ ] Required checks pass (build, Windows smoke, Pester x2, PSScriptAnalyzer, shellcheck, actionlint, allowlists, gitleaks).
- [ ] Documentation updated in this pull request (`docs/`, `README.md`, comments).
- [ ] `VERSION` bumped if this changes a pin or the shipped image (see `docs/versioning.md`).
- [ ] No secret, credential or internal host name added.
- [ ] Touches a code-owned path (`.github/`, `build/versions.env`, `ci/tools.env`, `security/`, `installer/`): the code owner review is requested.

## Pin-change verification

<!--
Required when this pull request changes build/versions.env, ci/tools.env, the SHA of a GitHub
Action, or an entry in security/. Delete this section otherwise. See CONTRIBUTING.md.
Paste command output, not a summary.
-->

| Pin | Old | New | Upstream release page |
|-----|-----|-----|-----------------------|
|     |     |     |                       |

**SHA-256 source** (upstream checksums file, or computed from the official download and compared
with a second source):

```text

```

**Publisher signature** (Temurin, Maven: `gpg --verify` output or the
`fetch: <NAME> signature OK (OpenPGP key ...)` lines of the build log; if a key fingerprint
changed, where the new fingerprint is published):

```text

```

**Kilo CLI** (no publisher signature exists: download URL on the `Kilo-Org/kilocode` GitHub
release, SHA-256 compared with the npm package `@kilocode/cli-linux-x64` of the same version,
release notes read):

```text

```

**GitHub Actions** (`git ls-remote --tags https://github.com/<owner>/<repo>` line mapping the tag to
the full commit SHA; release notes read):

```text

```

**Allowlist entries** (`security/`): tracking issue, analysis, expiry date (at most 90 days):

```text

```
