# Continuous integration and supply chain

All images are built only by GitHub Actions, from the `make` targets described in
[architecture.md](architecture.md). This page lists every workflow, what triggers it, what
runs where, and which artifacts it produces. Signing and verification are described in
[signing.md](signing.md); the vulnerability allowlist review process in
[../security/README.md](../security/README.md).

## Overview

| Workflow | Trigger | Runs on | Purpose |
|----------|---------|---------|---------|
| `build.yml` | push (all branches), pull request, manual, `workflow_call` from `release.yml` | ubuntu-24.04, windows-2022 | Build, test, SBOM, vulnerability gate, bundle secret scan, Windows smoke test, installer Pester tests |
| `lint.yml` | push (all branches), pull request, manual | ubuntu-24.04 | actionlint, shellcheck, PSScriptAnalyzer, gitleaks, allowlist check |
| `release.yml` | tag `vX.Y.Z` | ubuntu-24.04 (+ `build.yml`) | Tag/VERSION/main check, build without cache, approval, sign, provenance and SBOM attestations, push to ghcr.io, GitHub release |
| `rescan.yml` | weekly (Monday 05:23 UTC), manual | ubuntu-24.04 | Rescan the latest release with a fresh vulnerability database, open/update a `security` issue |
| `reproducibility.yml` | weekly (Sunday 03:41 UTC), manual | ubuntu-24.04 | Build the `.wsl` twice without cache on two runners and compare the SHA-256 |
| `upstream-watch.yml` | weekly (Monday 06:17 UTC), manual | ubuntu-24.04 | Report new upstream releases of the pins in `build/versions.env` and `ci/tools.env`, open/update/close a `dependencies` issue |
| Dependabot (`.github/dependabot.yml`) | weekly (Monday) | GitHub | Pull requests that update the GitHub Actions SHA pins |

Common rules:

- Every third-party action is pinned by full commit SHA with a `# vX.Y.Z` comment.
  Update them together (SHA and comment), for example with Dependabot or by hand with
  `git ls-remote --tags https://github.com/<owner>/<repo> 'refs/tags/<tag>^{}'`.
- CLI tools (Trivy, Syft, Grype, gitleaks, shellcheck, actionlint) are not installed through
  actions: `ci/install-tools.sh` downloads the versions pinned in `ci/tools.env` and checks their
  SHA-256 before use. PowerShell modules (Pester, PSScriptAnalyzer) are downloaded from the
  PowerShell Gallery by exact version and checked against the SHA-256 of their `.nupkg`
  (`ci/Install-PinnedModule.ps1`, values in `ci/tools.env`); modules preinstalled on the runner
  are never used.
- Runners are pinned to an image version (`ubuntu-24.04`, `windows-2022`), not `*-latest`, so that
  a runner image change is a reviewed pull request. GitHub still updates the software inside an
  image version weekly; the build does not depend on it beyond Docker/buildx (recorded in
  `build-inputs/tools.txt`).
- `permissions: {}` at workflow level; each job asks only for what it needs.
- Checkouts use `persist-credentials: false`.
- Concurrency: a newer push to the same branch or PR cancels the running `build`/`lint`
  (never on `main` and never for a release build). Releases and rescans never cancel.

## build.yml

### Job `build` (ubuntu-24.04, `contents: read`)

1. Reads `VERSION` (must be semver) and sets `SOURCE_DATE_EPOCH` to the commit time.
2. Frees disk space (`ci/free-disk.sh`: removes preinstalled SDKs, the image needs several GB).
3. Checks the allowlists (`ci/allowlist.py check`), installs the pinned scanners.
4. Sets up Docker Buildx (docker-container driver) and exposes the Actions cache to it, so
   the `make` targets can use `type=gha` cache. With the input `no-cache: true` (set by
   `release.yml`) the cache is neither exposed, read nor written: release builds start from a
   fresh builder on a fresh runner and share nothing with branch or pull request builds (#63).
   The three `make` targets of the job still reuse each other's layers, so the packages, the
   image and the `.wsl` come from a single build.
5. Runs `make packages`, `make oci`, `make wsl`, `make test`, `make bundle`, each with
   `BUILDX_FLAGS` (cache import/export per target, OCI labels, `--metadata-file`).
6. Records the build inputs (`ci/record-build-inputs.sh`).
7. Uploads the artifacts, then scans the bundle for secrets, extracts the `.wsl`
   root filesystem, generates the SBOMs and runs the vulnerability scans.
8. Fails at the end if the vulnerability gate failed (after the reports were uploaded).

Artifacts:

| Artifact | Content | Retention |
|----------|---------|-----------|
| `build-inputs` | `VERSION`, `versions.env`, `base-image.txt` (pinned `FROM` and digests), `git.txt` (SHA, ref, run), `tools.txt` (docker, buildx, BuildKit), `buildx-{packages,oci,wsl}.json` (buildx metadata), `image.json`, `outputs.sha256` | default |
| `toolbox-wsl` | `toolbox-wsl-<version>.wsl` and `.wsl.sha256` | 14 days |
| `packages` | `dist/packages/*.deb` | default |
| `bundle` | `devbox-bundle-<version>.zip` | 14 days |
| `sboms` | `toolbox-{oci,wsl}-<version>.{spdx,cdx,syft}.json`, `sbom-extra-<version>.cdx.json` | default |
| `scan-results` | `scan/trivy-*.json`, `scan/trivy-*.sarif`, `scan/grype-*.json`, `scan/gitleaks-bundle.sarif`, `scan-summary.md` | default |
| `oci-image` | `docker save` archive of `toolbox-oci:<version>` (release builds only) | 3 days |

### SBOMs (#34)

`ci/sbom.sh` runs Syft on the image (`docker:toolbox-oci:<version>`) and on the extracted
`.wsl` root filesystem (`ci/extract-rootfs.sh`), in SPDX JSON, CycloneDX JSON and Syft JSON
(the latter feeds Grype). Binaries installed outside apt (JDKs, Maven, Kilo) are not always
identified by Syft, so `ci/sbom-extra.sh` turns `build/versions.env` into a CycloneDX file
(`dist/sbom-extra.json`, released as `sbom-extra-<version>.cdx.json`): one component per
`<NAME>_URL` / `<NAME>_SHA256` pair with `<NAME>_VERSION`, download URL, SHA-256 and a
`pkg:generic` purl. The file is parsed, never sourced; `${VAR}` references to other keys of the
file are expanded. Test it locally with any `versions.env`:

```sh
ci/sbom-extra.sh build/versions.env /tmp/sbom-extra.json
```

### Publisher signatures of the upstream binaries (#62)

`build/scripts/fetch.sh` (stage `fetch` of the Containerfile, which installs `gpg` for it) checks
every binary installed outside apt twice:

1. its SHA-256 against `<NAME>_SHA256` in `build/versions.env`;
2. when `<NAME>_PGP_FINGERPRINT` is set, the publisher's detached OpenPGP signature
   (`<NAME>_PGP_SIGNATURE`). The public key is committed in
   `build/keys/<FINGERPRINT>.asc` (exported minimal; no keyserver is contacted at build time, so the
   build does not depend on keyserver availability) and checked with `gpgv` against a throw-away keyring (no agent, no trust database);
   the build fails unless gpg reports `GOODSIG` and the `VALIDSIG` primary key fingerprint equals
   the pinned one. Whatever the key file contains, only that exact key is accepted. Signatures are checked on every build,
   also when the file comes from the download cache.

| Component | Signature | Pinned key | Source of the fingerprint |
|-----------|-----------|------------|---------------------------|
| Temurin 8, 17, 21 | `<file>.sig` next to the GitHub release asset | Adoptium GPG key `3B04D753C9050D9A5D343F39843C48A565F8F04B` | <https://adoptium.net/installation/gpg-verification/> |
| Maven 3.9.16 | `<file>.asc` on archive.apache.org | release manager Slawomir Jaranowski, `84789D24DF77A32433CE1F079EB80E92EB2135B1` | <https://downloads.apache.org/maven/KEYS> |
| Kilo CLI | none published | n/a | the GitHub release has no signature, checksum file or Sigstore bundle |

When Maven is bumped, check who signed the new release (`gpg --list-packets <file>.asc`, issuer
fingerprint) and that this key is in the Maven `KEYS` file; Apache releases are signed by the
release manager of each version, so the fingerprint can change. The Kilo CLI stays pinned by
SHA-256 only: the pull request that changes `KILO_*` must record the evidence asked for in
`.github/pull_request_template.md` (download from the official release, comparison with the npm
package `@kilocode/cli-linux-x64` of the same version, and `gh attestation verify` output if
upstream ever starts publishing attestations).

### Vulnerability gate (#35)

`ci/scan.sh`:

- Trivy on the image and on the root filesystem, twice per target: a report of all CRITICAL
  and HIGH findings (JSON, converted to SARIF), and the gate run
  `--ignore-unfixed --severity CRITICAL,HIGH --exit-code 1`.
- Grype on the Syft SBOMs as a cross-check; it also counts as failed on fixable CRITICAL/HIGH.
- Both use the reviewed allowlists: `security/.trivyignore.yaml` (Trivy applies `expired_at`
  itself) and `security/grype.yaml` (expired rules are removed by `ci/allowlist.py` before the scan).
- Writes `dist/scan-summary.md` (also in the job summary and in the release notes).

Fresh vulnerability databases are downloaded in every run (no cache).

The job `code-scanning` (`security-events: write`) uploads the Trivy SARIF files and the bundle
gitleaks SARIF to GitHub code scanning, also when the gate failed. It is skipped for pull
requests from forks (no write token).

### Secret scan of the bundle (#36)

`ci/secret-scan-bundle.sh` extracts `devbox-bundle-<version>.zip` and runs `gitleaks dir` with
`security/gitleaks.toml` on everything (config templates, schemas, scripts). Files over 50 MB
(the `.wsl`) are skipped. A finding fails the build.

### Job `smoke-windows` (windows-2022, #9)

GitHub-hosted Windows runners have **no nested virtualization**: WSL2 (a Hyper-V VM) cannot
start there. The job uses WSL1 instead:

1. `Vampire/setup-wsl` enables WSL and sets version 1 (it also installs a small helper
   distribution, not used by the test).
2. `ci/windows-smoke.ps1` checks the `.sha256`, runs
   `wsl --import devbox-smoke <dir> toolbox-wsl-<version>.wsl --version 1`, then as root in a login
   shell: `cat /etc/devbox-release`, `/usr/lib/jvm/temurin-{8,17,21}/bin/java -version`, `mvn -v`,
   `kilo --version`. Any non-zero exit code fails the job. The distribution is unregistered at the end.

What WSL1 does **not** cover, and must be checked on a real Windows machine with WSL2 (pilot,
see the user and troubleshooting guides): systemd (`[boot] systemd=true` is ignored by WSL1),
the WSL2 kernel and networking (proxy, DNS, mirrored mode), `.wslconfig`, the isolation settings
of `/etc/wsl.conf` as enforced by WSL2, the first-run (OOBE) script of
`/etc/wsl-distribution.conf` (not run by `wsl --import`), and `wsl --install --from-file`.
The job does not use `continue-on-error`. If a future runner image cannot run WSL1 at all, the
fallback is to mark this job `continue-on-error: true` and say so in this section.

### Job `installer-tests` (windows-2022)

Runs the installer Pester 5 tests (`installer/tests/`) with `ci/run-pester.ps1` under both
Windows PowerShell 5.1 (`powershell`) and PowerShell 7 (`pwsh`). Pester is installed at the
version and `.nupkg` SHA-256 pinned in `ci/tools.env` (`ci/Install-PinnedModule.ps1`). NUnit XML results are uploaded as `pester-<shell>`.

## lint.yml (#36)

| Job | Tool | Scope |
|-----|------|-------|
| `actionlint` | actionlint (+ shellcheck on `run:` blocks) | `.github/workflows/` |
| `shellcheck` | shellcheck (`ci/shellcheck.sh`) | `*.sh`, `*.bash` and files with a sh/bash/dash shebang under `build/`, `packages/`, `tests/`, `ci/` |
| `psscriptanalyzer` | PSScriptAnalyzer (`ci/run-psscriptanalyzer.ps1`) | `installer/`, with `installer/PSScriptAnalyzerSettings.psd1` when present; fails on any Error or Warning |
| `allowlists` | `ci/allowlist.py check` | `security/.trivyignore.yaml`, `security/grype.yaml` |
| `gitleaks` | `gitleaks git` with `security/gitleaks.toml` | full git history; SARIF to code scanning |

Run the same checks locally:

```sh
ci/install-tools.sh actionlint shellcheck gitleaks     # into ~/.local/bin
actionlint
ci/shellcheck.sh
python3 ci/allowlist.py check
gitleaks git . --config security/gitleaks.toml --redact
pwsh -c ./ci/run-psscriptanalyzer.ps1
```

## release.yml (#10, #38)

Trigger: a pushed tag `vX.Y.Z` (optionally `-prerelease`). The controls around it (rulesets,
environment, who may tag) are in [release-process.md](release-process.md). Steps:

1. `check-version` (`contents: read`): the tag must equal `v` + `VERSION`, and the tagged commit
   must be an ancestor of `origin/main` (main is fetched explicitly; checkout keeps
   `persist-credentials: false`), otherwise the release stops before any build. Versions `0.x`
   and versions with a `-suffix` are flagged as pre-releases.
2. `build`: calls `build.yml` with `release: true` and `no-cache: true` (same jobs and gates as
   every build, without the shared build cache, plus the
   `oci-image` artifact). The release is published only if every build job passed, including the
   vulnerability gate, the Windows smoke test and the Pester tests.
3. `publish` (`contents: write`, `packages: write`, `id-token: write`, `attestations: write`,
   `actions: read` for the reproducibility link),
   in the protected environment `release`: the job waits until a required reviewer approves it,
   and the environment only accepts deployments from `v*` tags. Then:
   - `cosign sign-blob --bundle` of the `.wsl` (keyless, GitHub OIDC);
   - adds `toolbox-wsl-<version>.wsl.sigstore.json` into the bundle zip and its `SHA256SUMS`
     (`ci/bundle-add-files.sh`), then signs the zip;
   - verifies both signatures;
   - pushes `toolbox-oci` to `ghcr.io/<lowercase owner>/toolbox-oci:<version>` and signs it by
     digest with `cosign sign`;
   - SLSA build provenance (`actions/attest-build-provenance`) for the `.wsl`, the zip and the
     image (the image attestation is also pushed to the registry);
   - SBOM attestations (`actions/attest` with `sbom-path`, CycloneDX) for the `.wsl` and the zip
     (`toolbox-wsl` SBOM and `sbom-extra`) and for the image (pushed to the registry); the job
     fails if an SBOM exceeds the 16 MB attestation limit;
   - writes `SHA256SUMS` of all assets, signs it (`SHA256SUMS.sigstore.json`) and verifies the
     signature;
   - writes the release notes (`ci/release-notes.sh`): assets, verification commands, the scan
     summary, the **number of unfixed CRITICAL and HIGH findings** (Trivy, image and root
     filesystem, no upstream fix yet; #64), the latest reproducibility result, and the checksums;
   - creates the GitHub release, as a pre-release for `0.x` and `-suffix` versions.

Release assets: `devbox-bundle-<version>.zip`, `devbox-bundle-<version>.zip.sigstore.json`,
`toolbox-wsl-<version>.wsl`, `.wsl.sha256`, `.wsl.sigstore.json`,
`toolbox-{oci,wsl}-<version>.{spdx,cdx}.json`, `sbom-extra-<version>.cdx.json`,
`scan-summary-<version>.md`, `SHA256SUMS`, `SHA256SUMS.sigstore.json`.

Limits and one-time settings:

- GitHub release assets are limited to 2 GiB per file: the `.wsl` and the bundle zip must stay
  below that.
- The first push creates the `toolbox-oci` package as private; it is linked to the repository
  through the `org.opencontainers.image.source` label. Change its visibility in the package
  settings if it must be pulled anonymously.
- To make a release, bump `VERSION` in a pull request into `main`, then tag the merge commit and
  push the tag (maintainers only), see [release-process.md](release-process.md#making-a-release).

## rescan.yml (#37)

Weekly and on demand (`tag` input, default: the newest release, pre-releases included):

1. Downloads `toolbox-wsl-<version>.wsl` from the release, checks its SHA-256 and its cosign
   signature, extracts the root filesystem.
2. Pulls `ghcr.io/<owner>/toolbox-oci:<version>` and verifies its signature.
3. Runs Trivy with a freshly downloaded database, `--ignore-unfixed --severity CRITICAL`, with the
   allowlist of the default branch.
4. `ci/rescan-issue.sh` opens one issue per release, titled
   `Security: fixable CRITICAL vulnerabilities in release vX.Y.Z` and labelled `security`, or
   updates it (body and a comment) only when findings not seen before appear. The existing issue is
   found by exact title among the open `security` issues, so there are no duplicates. Close the
   issue once a patch release is out.

Permissions: `contents: read`, `packages: read`, `issues: write`.

## reproducibility.yml (#63)

Weekly and on demand. Audit M6 asked for proof that the build is reproducible:

1. Two jobs (`a` and `b`) on separate `ubuntu-24.04` runners check out the same commit, set
   `SOURCE_DATE_EPOCH` (commit time) and `GIT_SHA` exactly as `build.yml` does, and run
   `make wsl BUILDX_FLAGS=--no-cache` with a fresh buildx builder: no layer comes from any cache.
2. Each uploads the `.wsl` SHA-256 and a sorted `tar -tv` listing of the image.
3. `compare` writes both hashes to the job summary and fails when they differ, with the diff of
   the listings to locate the difference.

The release notes link the latest completed run and say whether it ran on the release commit
(best effort: the release itself is built once). Known sources of non-reproducibility to watch:
the `ca-certificates` bootstrap from the live Ubuntu archive in the `base` stage, and any upstream
download that is not pinned by hash.

## Keeping pins up to date (#64)

Audit M7: nothing proposed updates of the pins.

- **GitHub Actions**: Dependabot (`.github/dependabot.yml`, ecosystem `github-actions`, weekly,
  one grouped pull request). It keeps the full-SHA pins and updates the `# vX.Y.Z` comments.
- **Binaries and tools**: `upstream-watch.yml` runs `ci/upstream-check.sh`, which compares every
  pin with the latest upstream release and writes a Markdown report:

  | Pin | Source |
  |-----|--------|
  | `TEMURIN8/17/21` | Adoptium API (`api.adoptium.net/v3/assets/latest/<N>/hotspot`) |
  | `MAVEN` | Maven Central `maven-metadata.xml` (newest release of the pinned line, newest line for information) |
  | `KILO`, every tool of `ci/tools.env` | latest GitHub release of the repository in `<NAME>_URL` (`gh api`) |
  | `PESTER`, `PSSCRIPTANALYZER` | PowerShell Gallery |
  | `APT_SNAPSHOT` | age of the snapshot; refresh due after 30 days |

  Job `check` (`contents: read`) produces the report; job `issue` (`contents: read`,
  `issues: write`, the only job with write access) runs `ci/upstream-issue.sh`: it opens the issue
  `Upstream updates available for pinned versions` (label `dependencies`), replaces its body on
  later runs (with a comment only when the list changed) and closes it when everything is up to
  date. Run it locally: `GH_TOKEN=... ci/upstream-check.sh`.

Neither updates a pin by itself: each update is a pull request with the evidence required by the
pull request template ([CONTRIBUTING.md](../CONTRIBUTING.md)).

## Expectations on the Makefile

Beyond the targets and outputs in [architecture.md](architecture.md), the workflows assume:

- `BUILDX_FLAGS` (make variable) is appended to every `docker buildx build` call of the target.
  CI passes cache flags (`--cache-from/--cache-to type=gha`), OCI labels and `--metadata-file`.
- `make oci` loads `toolbox-oci:$(VERSION)` into the local Docker image store (`--load`), since CI
  uses the docker-container buildx driver.
- `SOURCE_DATE_EPOCH` and `GIT_SHA` are taken from the environment when set (CI sets them; buildx
  also forwards `SOURCE_DATE_EPOCH` as a build argument).
- `make test` and `make bundle` reuse the outputs of the previous targets in `dist/` without
  rebuilding from scratch.
- `build/versions.env` uses `<NAME>_VERSION`, `<NAME>_URL`, `<NAME>_SHA256` lines for every binary
  installed outside apt, plus `<NAME>_PGP_SIGNATURE` and `<NAME>_PGP_FINGERPRINT` where the
  publisher signs its releases (public keys in `build/keys/`).
