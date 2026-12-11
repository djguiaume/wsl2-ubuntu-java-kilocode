# Contributing

Thank you for helping. DevBox ships a signed image into restricted enterprise environments, so
every change follows the same reviewed path from pull request to signed release.
Vulnerabilities: see [SECURITY.md](SECURITY.md), never a public issue.

## Changes go through a pull request into `main`

- `main` is the default and only long-lived branch. It is protected by a repository ruleset:
  no direct push, no force push, no deletion (see
  [docs/release-process.md](docs/release-process.md#repository-settings-to-apply)).
- Work on a branch (fork or topic branch), open a pull request into `main`, and fill in the
  pull request template.
- Keep pull requests small and focused; reference the issue (`#123`).
- Changes written with an AI assistant are welcome but are reviewed like any other change: the
  human who opens the pull request is responsible for it and must have read the whole diff.

## Required checks

A pull request can be merged only when these checks pass (`build.yml` and `lint.yml`):

| Check | What it does |
|-------|--------------|
| Build, test, SBOM and scan | Builds the packages, the OCI image and the `.wsl`, runs the image tests, the SBOMs and the vulnerability gate |
| Windows smoke test (WSL1 import) | Imports the `.wsl` on Windows with WSL1 and runs the toolchain |
| Installer Pester tests (pwsh), Installer Pester tests (powershell) | Installer unit tests on PowerShell 7 and Windows PowerShell 5.1 |
| PSScriptAnalyzer (installer) | PowerShell static analysis |
| shellcheck | Every shell script |
| actionlint | Every workflow |
| Vulnerability allowlists | Entries have a statement and expire within 90 days |
| gitleaks (repository history) | No secret in the history |

Run most of them locally first (see [docs/ci.md](docs/ci.md#lintyml-36)):

```sh
ci/install-tools.sh actionlint shellcheck gitleaks
actionlint && ci/shellcheck.sh && python3 ci/allowlist.py check
make packages oci wsl test bundle
```

All review conversations must be resolved before merging, and a new push dismisses earlier
approvals.

## Code owner review

[.github/CODEOWNERS](.github/CODEOWNERS) names the owners. These paths are security-sensitive and
need the approval of a code owner other than the author as soon as the project has a second
maintainer (the ruleset then requires one approval and code owner review):

- `.github/` (workflows, release, CODEOWNERS)
- `build/versions.env` and `ci/tools.env` (pinned binaries and tools)
- `security/` (vulnerability allowlists, secret scanning rules)
- `installer/` (Windows installer and its signature checks)

While there is a single maintainer, these changes stay in an open pull request for at least one
day before merging, and the pull request says so.

## Changing a pin: evidence required

A pull request that changes `build/versions.env`, `ci/tools.env` or the SHA of a GitHub Action
must record, in the **Pin-change verification** section of the template, how the new value was
checked:

- the official upstream release page or download URL;
- where the SHA-256 comes from (upstream checksums file, or computed on a download from the
  official source, compared with a second source when one exists);
- for Temurin and Maven: the output of the publisher signature check (`gpg --verify` or the
  `fetch: <NAME> signature OK` line of the build log) and, if the signing key changed, where the
  new fingerprint was published (Adoptium documentation, Apache Maven `KEYS` file);
- for the Kilo CLI, which has no publisher signature: the checks done instead (download from the
  GitHub release of `Kilo-Org/kilocode`, comparison with the npm package `@kilocode/cli-linux-x64`
  of the same version, release notes read for the changed version);
- for a GitHub Action: the `git ls-remote --tags https://github.com/<owner>/<repo>` line that maps
  the tag to the full commit SHA, and the release notes read;
- for an allowlist entry in `security/`: the tracking issue with the analysis.

Changing any pin also needs at least a PATCH bump of `VERSION` before the next release
([docs/versioning.md](docs/versioning.md)).

Dependabot opens pull requests for GitHub Actions; the weekly `upstream-watch` workflow opens an
issue when a pinned binary or tool has a newer upstream release. Both still need the evidence
above.

## Releases and tags

- Only maintainers create release tags. Tags `v*` are protected by a tag ruleset (creation,
  update and deletion restricted to the repository admin role). Contributors never push tags.
- A release is the tag `v<VERSION>` on a commit that is already on `main`; the release workflow
  refuses any other commit and waits for the approval of a required reviewer in the `release`
  environment before it signs and publishes. See [docs/release-process.md](docs/release-process.md).

## Style

- Shell: `bash`, `set -euo pipefail`, shellcheck-clean, quote variables.
- Workflows: `permissions: {}` at workflow level and the minimum per job; third-party actions
  pinned by full commit SHA with a `# vX.Y.Z` comment; `persist-credentials: false`.
- Documentation in plain English, updated in the same pull request as the behaviour it describes.
