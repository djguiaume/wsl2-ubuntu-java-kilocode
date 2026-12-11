# Support and deprecation policy

How long a DevBox version is supported, when new versions come out, and how fast security fixes
are delivered. It applies to the image (`toolbox-wsl-<version>.wsl`, `toolbox-oci`), the install
bundle and the `devbox-*` packages, which always share one version number (`VERSION`, shown by
`devbox version` from `/etc/devbox-release`).

> Status: this policy applies from the first stable release (1.0.0). Releases `0.x` are
> pre-release builds for the proof of concept and the pilot, supported on a best-effort basis
> only: always move to the latest `0.x`.

## Versions

Semantic versioning `MAJOR.MINOR.PATCH`:

| Change | Example | Contains |
|--------|---------|----------|
| **PATCH** | 1.2.0 to 1.2.1 | Security fixes, bug fixes, refreshed Ubuntu packages. No change to commands, paths or the `config/` format. |
| **MINOR** | 1.2 to 1.3 | The quarterly image refresh: new JDK update releases, Maven patch/minor, Kilo, VS Code Server and IDE pins, new features. Backwards-compatible `config/` (new optional keys only). |
| **MAJOR** | 1.x to 2.0 | Breaking changes: a new Ubuntu base, removal of a JDK, an incompatible `config/` or `devbox` command change. Announced at least one quarter ahead with a migration note. |

## Supported versions

- **The current minor release and the previous one are supported** (for example 1.3.x and
  1.2.x when 1.3.0 is the latest). Only the **latest patch** of each supported minor receives
  fixes: install patch releases as they come.
- When a new minor release is published, the minor release before the previous one (1.1.x in the
  example) enters its **end-of-life notice period**, then is no longer supported.
- A new major release is supported together with the last minor release of the previous major for
  at least **six months**.

"Supported" means: security fixes per the SLA below, bug fixes for blocking defects, help from the
platform team, and the installer can upgrade from it with home-directory migration.

## Release cadence

| What | When |
|------|------|
| **Quarterly image refresh** (minor release) | Once per quarter, in the first month of the quarter (January, April, July, October). Rebuilt from a new apt snapshot and the latest JDK update releases (the JDK CPU releases come out in January, April, July and October). |
| Patch release | When needed: security fixes (SLA below) or blocking bugs. |
| Weekly rescan | Every released and supported version is rescanned weekly with fresh vulnerability data ([ci.md](ci.md#rescanyml-37)); a new fixable critical finding opens a `security` issue. |

## Security fix SLA

Counted from the moment a fix is available upstream (Ubuntu, Temurin, Maven, Kilo, VS Code) and
the vulnerability is known to affect DevBox (build gate, weekly rescan, or advisory), until a
signed patch release of **every supported minor** is published:

| Severity (CVSS / vendor rating) | Patch release published within | Notification |
|--------------------------------|--------------------------------|--------------|
| **Critical** | **7 calendar days** (72 hours when actively exploited) | Security issue and release notes; IT is notified when the release is out |
| **High** | **30 calendar days** | Release notes |
| Medium | Next quarterly refresh | Release notes |
| Low | Best effort | |

- Builds with fixable critical or high vulnerabilities are blocked by the CI gate; a finding that
  does not affect DevBox can only be accepted through a reviewed allowlist entry that expires
  after at most 90 days ([security/README.md](../security/README.md)).
- When no upstream fix exists, the issue documents the exposure and any mitigation (configuration,
  egress firewall, host policy) until a fix is published.
- **Patch model: replace the image.** A security fix is delivered as a new image version (patch
  release); installed distros are not patched in place by the project and no automatic update
  runs inside them. Fixes reach the developers when IT distributes the new bundle and the
  installer installs it side by side ([upgrade.md](upgrade.md)); IT's own rollout target should
  match these timelines, so that the 7-day and 30-day targets above hold on the developer
  machines and not only in the release. `devbox check --json` reports the installed image version
  of each distro ([drift-check.md](drift-check.md#machine-readable-report-check---json)) to measure it.
- Optional, between two images: IT can point the distros to an internal Ubuntu mirror
  (`devbox.json` `apt.mirror`, [apt-repo.md](apt-repo.md#ubuntu-archive-mirror-aptmirror)) and
  run `apt-get upgrade` as root. This does not replace the image update: the next image must still
  be installed within the targets above.

## End of life

- **Notice period: 90 days.** The end-of-life date of a minor release is announced in the release
  notes of the release that starts its notice period (the minor release two versions newer), and
  in the table below.
- During the notice period the version still receives critical and high security fixes.
- After the end-of-life date: no fixes, no help; the installer of newer versions still upgrades
  from it, but migration is tested only from supported versions. Upgrade before that date.
- A JDK version removed in a major release (for example when a Temurin line reaches its own end
  of availability) is announced at least **six months** ahead.

## Version table

| Version | Released | Status | End of life |
|---------|----------|--------|-------------|
| 0.1.x | 2026-12 | Pre-release (PoC and pilot) | When 1.0.0 is released |

Update this table in the same pull request as each release.

## Third-party components

DevBox pins upstream versions; their own support policies still apply:

- Ubuntu: the base release and its security updates for the lifetime of the image's Ubuntu
  version.
- Eclipse Temurin 8, 17 and 21: the LTS lines as long as Adoptium publishes updates for them.
- Kilo CLI and extensions, VS Code, JetBrains IDEs: the pinned versions are updated at each
  quarterly refresh; between refreshes only for security fixes.

When an upstream component reaches end of life before DevBox can replace it, the release notes
say so and the next minor or major release removes or replaces it.
