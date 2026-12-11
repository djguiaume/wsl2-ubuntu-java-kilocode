# Change and release process

Issue #53 (audit findings H1 and L4). This page describes who can change the code, who can cut a
signed release, the controls that enforce it, and the repository settings the maintainer applies
by hand (GitHub does not let a workflow or an outside tool change them without admin rights).

## Controls

| Control | Where | Enforced by |
|---------|-------|-------------|
| Every change reaches `main` through a pull request | ruleset `main protection` | GitHub (settings below) |
| Required checks pass before merging (build, Windows smoke, Pester x2, PSScriptAnalyzer, shellcheck, actionlint, allowlists, gitleaks) | ruleset `main protection` | GitHub |
| Stale approvals dismissed on new pushes, review conversations resolved | ruleset `main protection` | GitHub |
| No force push, no deletion of `main` | ruleset `main protection` | GitHub |
| Code owner review of `.github/`, `build/versions.env`, `ci/tools.env`, `security/`, `installer/` | [.github/CODEOWNERS](../.github/CODEOWNERS) + ruleset (once a second reviewer exists) | GitHub |
| Only maintainers create, move or delete `v*` tags | ruleset `release tags` | GitHub |
| A release is built only from a commit that is on `main` | `release.yml`, job `check-version`, step "Tagged commit must be on main" | workflow (fails the release) |
| The tag equals `v` + `VERSION` | `release.yml`, job `check-version` | workflow |
| Signing and publishing wait for a human approval | `release.yml`, job `publish`, `environment: release` (required reviewer, deployments only from `v*` tags) | GitHub environment |
| Signatures and provenance | `release.yml`, job `publish` ([signing.md](signing.md)) | workflow + Sigstore |
| Private vulnerability reporting | [SECURITY.md](../SECURITY.md) | GitHub setting |
| Contribution rules and pin-change evidence | [CONTRIBUTING.md](../CONTRIBUTING.md), [pull request template](../.github/pull_request_template.md) | review |

What the cosign signature now proves: the file was built by `release.yml` of this repository, at
a `v*` tag pointing to a commit of `main` (which only changes through pull requests with green
checks), and a required reviewer approved the `publish` job. The signing identity itself is
unchanged (`.../.github/workflows/release.yml@refs/tags/vX.Y.Z`), so the verification commands in
[signing.md](signing.md) and the installer configuration stay valid.

## Making a release

1. Open a pull request into `main` that bumps `VERSION` (and updates the version table of
   [support-policy.md](support-policy.md)). Merge it when the checks are green.
2. Tag the merge commit **on `main`** and push the tag (maintainers only):

   ```sh
   git fetch origin main
   git tag -a "v$(cat VERSION)" -m "DevBox $(cat VERSION)" origin/main
   git push origin "v$(cat VERSION)"
   ```

   Without a computer: on github.com open **Releases** > **Draft a new release**, type the tag
   `v<VERSION>` (choose "Create new tag on publish"), target `main`, tick **Set as a pre-release**
   for `0.x`, and **Publish release**. The workflow then attaches the assets to that release and
   replaces its notes.

3. `release.yml` checks the tag against `VERSION` and that the commit is on `main`, then builds
   everything (`build.yml` with `release: true`).
4. When the build is green, the `publish` job waits for approval. The reviewer opens the run
   (Actions tab, or the e-mail notification), checks that the tag, the commit and the build
   results are the expected ones, and clicks **Review deployments**, ticks `release`, **Approve and
   deploy**.
5. `publish` signs, attests provenance, pushes the image and creates the GitHub release
   (pre-release for `-rc.N`-style versions).

A tag pushed on a commit that is not on `main` makes the release fail before any build; delete
the tag (admins only) and tag the right commit.

## Single maintainer: what the controls do and do not give

While the repository has one maintainer, the ruleset requires **0 approvals** (GitHub does not let
an author approve their own pull request, so 1 would block every merge), and the maintainer is the
required reviewer of his own releases. The controls still guarantee that every released commit
went through a pull request with all checks green, on `main`, with an explicit approval step and an
audit trail (pull request, workflow run, deployment approval). They do **not** give independent
review. As soon as a second person can review:

1. add them as collaborator and to [.github/CODEOWNERS](../.github/CODEOWNERS) for the
   security-sensitive paths;
2. re-run `ci/apply-repo-settings.sh --approvals 1 --reviewer <login>` (or change the settings
   below by hand): 1 approval, code owner review, approval of the most recent push, and
   "Prevent self-review" on the `release` environment.

## Production use: move the trust anchor (audit H1 item 5)

The repository belongs to a personal GitHub account. Anyone who takes over that account can
change the settings above and produce a validly signed image. For production use, mirror the
repository into an **organisation-owned** GitHub account or an **internal forge**, apply the same
controls there (organisation rulesets, at least two maintainers, enforced 2FA or SSO), rebuild and
sign from that copy, and point the installer's `certificateIdentityRegexp`
([signing.md](signing.md)) at the organisation's workflow identity. The personal repository then
remains the upstream source only.

## Repository settings to apply

GitHub refused repository-settings API calls from the automated environment, so the maintainer
applies these once, either with the script or by hand in the web UI. They need the repository
admin role.

### With the script (recommended)

On your own machine, with the GitHub CLI logged in as the repository owner:

```sh
gh auth login                       # scope: repo (classic) or Administration + Environments: write
ci/apply-repo-settings.sh --dry-run # shows every request
ci/apply-repo-settings.sh           # applies them; safe to re-run (rulesets are matched by name)
```

It sets the default branch, both rulesets, the `release` environment and its deployment policy,
and private vulnerability reporting, then prints what GitHub reports.

### By hand

#### 1. Default branch -> `main`

1. Open <https://github.com/djguiaume/wsl2-ubuntu-java-kilocode/settings> (**Settings** >
   **General**).
2. Under **Default branch**, click the switch icon next to the current branch, choose `main`,
   click **Update**, and confirm **I understand, update the default branch**.
3. Older UI: <https://github.com/djguiaume/wsl2-ubuntu-java-kilocode/settings/branches> shows the
   same **Default branch** box.

#### 2. Branch ruleset on `main`

1. Open <https://github.com/djguiaume/wsl2-ubuntu-java-kilocode/settings/rules> (**Settings** >
   **Rules** > **Rulesets**), **New ruleset** > **New branch ruleset**.
2. **Ruleset name**: `main protection`. **Enforcement status**: `Active`.
3. **Bypass list**: leave empty.
4. **Target branches**: **Add target** > **Include by pattern** > `main` (or **Include default
   branch** once step 1 is done).
5. **Rules**, tick:
   - **Restrict deletions**;
   - **Require a pull request before merging**, with:
     - **Required approvals**: `0` while there is a single maintainer, `1` once a second reviewer
       exists;
     - **Dismiss stale pull request approvals when new commits are pushed**: on;
     - **Require review from Code Owners**: on once approvals are `1` (off before, it would block);
     - **Require approval of the most recent reviewable push**: on once approvals are `1`;
     - **Require conversation resolution before merging**: on;
   - **Require status checks to pass**, **Add checks**, and add each of (type the exact name; choose
     the source **GitHub Actions**):
     - `Build, test, SBOM and scan`
     - `Windows smoke test (WSL1 import)`
     - `Installer Pester tests (pwsh)`
     - `Installer Pester tests (powershell)`
     - `PSScriptAnalyzer (installer)`
     - `shellcheck`
     - `actionlint`
     - `Vulnerability allowlists`
     - `gitleaks (repository history)`
   - **Block force pushes**.
6. **Create**.

#### 3. Tag ruleset on `refs/tags/v*`

1. Same page, **New ruleset** > **New tag ruleset**.
2. **Ruleset name**: `release tags`. **Enforcement status**: `Active`.
3. **Bypass list**: **Add bypass** > **Repository admin** role (mode: always).
4. **Target tags**: **Add target** > **Include by pattern** > `v*`.
5. **Rules**, tick **Restrict creations**, **Restrict updates**, **Restrict deletions**.
6. **Create**.

#### 4. Environment `release`

1. Open <https://github.com/djguiaume/wsl2-ubuntu-java-kilocode/settings/environments>,
   **New environment**, name `release`, **Configure environment**.
2. **Deployment protection rules**: tick **Required reviewers**, add `djguiaume`. Leave **Prevent
   self-review** off while there is a single maintainer (turn it on with a second reviewer). Leave
   **Allow administrators to bypass configured protection rules** off.
3. **Deployment branches and tags**: choose **Selected branches and tags**, **Add deployment branch
   or tag rule**, **Ref type: Tag**, pattern `v*`, **Add rule**. Do not add any branch.
4. **Save protection rules**.

#### 5. Private vulnerability reporting

**Settings** > **Advanced Security** (or **Code security**) > **Private vulnerability reporting**:
**Enable**. [SECURITY.md](../SECURITY.md) points reporters there.

### Check

- <https://github.com/djguiaume/wsl2-ubuntu-java-kilocode/settings/rules> lists `main protection`
  (branch, active) and `release tags` (tag, active).
- A direct `git push origin main` is rejected; `git push origin v0.0.0-test` by a non-admin is
  rejected.
- The next release run shows the `publish` job as **Waiting** for review with the environment
  `release`.
