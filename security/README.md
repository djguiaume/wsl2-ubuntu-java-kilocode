# Security configuration

| File | Used by | Purpose |
|------|---------|---------|
| `.trivyignore.yaml` | `ci/scan.sh` (build gate), `rescan.yml` | Reviewed, expiring allowlist for Trivy |
| `grype.yaml` | `ci/scan.sh` (Grype cross-check) | Grype configuration and the same allowlist for Grype |
| `gitleaks.toml` | `lint.yml` (repository history), `ci/secret-scan-bundle.sh` (bundle content) | Secret scanning rules and allowlist |

How the scans run and where the results go is described in [../docs/ci.md](../docs/ci.md).

## The vulnerability gate

The build fails when Trivy (image or `.wsl` root filesystem) or Grype (SBOM cross-check) reports
a **fixable** CRITICAL or HIGH vulnerability that is not in the allowlist. Unfixed
vulnerabilities do not fail the build; they appear in the SARIF results in code scanning and in
the scan summary of each release.

The normal answer to a failing gate is to fix it:

1. Rebuild: the apt snapshot date or the base image digest in `build/versions.env` may need a bump
   to pick up the fixed package.
2. For JDK, Maven or Kilo findings, bump the version, URL and SHA-256 in `build/versions.env`.

Only when a fix is not possible in time, add an allowlist entry following the process below.

## Allowlist review process

An entry is a documented, temporary risk acceptance. Each one must:

- name exactly one vulnerability (`id` in Trivy, `vulnerability` in Grype), scoped as narrowly as
  possible to the affected package (`purls`/`paths` for Trivy, `package` for Grype);
- give a statement: why it is not exploitable in the toolbox or why it cannot be fixed yet, the
  compensating measure if any, who reviewed it and when, and the tracking issue;
- expire at most **90 days** after the review: `expired_at: YYYY-MM-DD` in `.trivyignore.yaml`,
  `reason: "expires YYYY-MM-DD; <statement>"` in `grype.yaml`;
- be added to **both** files when both scanners report it.

`ci/allowlist.py check` (run in `lint.yml` and before every scan) rejects entries without a
statement or an expiry, or with an expiry more than 90 days ahead. Trivy stops applying an entry
after its `expired_at`; `ci/allowlist.py grype-effective` drops expired Grype rules before each
scan. An expired entry therefore makes the gate fail again until it is reviewed.

Workflow:

1. Open an issue labelled `security` with the finding, the analysis and the proposed expiry.
2. Add the entries in a pull request referencing the issue. `security/` is code-owned
   ([.github/CODEOWNERS](../.github/CODEOWNERS)); once the project has a second maintainer the
   `main` ruleset requires a code owner approval, so an entry cannot be accepted by its author
   alone ([docs/release-process.md](../docs/release-process.md)). Until then, the pull request
   stays open at least one day and says that it was self-reviewed.
3. Before the expiry, review again: renew (new date, new statement, new approval) or remove.
4. Remove the entry as soon as a fixed package is available and the image is rebuilt.

Example entries are at the top of each file (commented out).

## Secret scanning

`gitleaks.toml` extends the default gitleaks rules. Its allowlist only covers placeholders
(`CHANGE_ME`, `<value>`, `${VAR}`, `example.com`, ...) and generated files (checksums, signatures,
SBOMs). Do not allowlist a real secret: remove it from the history and rotate it. A finding in
the bundle fails the build; a finding in the repository fails `lint.yml`. Findings are redacted in
the logs and uploaded to code scanning.

## Reporting in the release notes

Each release note publishes the number of **unfixed** CRITICAL and HIGH findings (no fixed version
upstream yet), counted from the Trivy reports of the release build, so that the residual risk
accepted with each release is visible (audit M7).

## Weekly rescan

`rescan.yml` rescans the latest release every week with a fresh database and opens or updates the
issue `Security: fixable CRITICAL vulnerabilities in release vX.Y.Z` (label `security`). Answer it
with a patch release, or with a reviewed allowlist entry as above.
