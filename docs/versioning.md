# Versioning

Issue #40. One version number, [Semantic Versioning 2.0.0](https://semver.org/), for
everything built from one commit.

## Single source of truth

The file `VERSION` at the repository root holds `MAJOR.MINOR.PATCH` (optionally
`-prerelease`, e.g. `1.3.0-rc.1`). The `Makefile` reads it; nothing else defines a version.
A release is the tag `v<VERSION>` (the release workflow refuses a tag that does not match the
file, see [ci.md](ci.md#releaseyml-10-38)).

| Artifact | Name / field |
|---|---|
| OCI image | `toolbox-oci:<version>`, label `org.opencontainers.image.version` |
| WSL image | `toolbox-wsl-<version>.wsl` (+ `.wsl.sha256`) |
| Bundle | `devbox-bundle-<version>.zip`, top folder `devbox-bundle-<version>/` |
| Debian packages | `devbox-{base,java,kilo,org-config}_<version>_<arch>.deb`, `Version: <version>` |
| Installed distro | `/etc/devbox-release` `DEVBOX_VERSION=<version>`, default distro name `DevBox-<version>` |

## What changes which number

| Change | Bump |
|---|---|
| Contract break: `devbox` command interface, bundle layout, `devbox.json` keys removed or renamed, fixed paths of [architecture.md](architecture.md), a JDK major removed | MAJOR |
| New feature, new tool, new `devbox.json` key (optional), Kilo or Maven minor upgrade, new Ubuntu snapshot with feature changes | MINOR |
| Security updates (new apt snapshot), JDK update releases, Kilo patch release, bug fixes, docs | PATCH |

Pre-releases (`-rc.N`, `-beta.N`) are built and signed like releases and are marked as
pre-release on GitHub. In Debian package versions the first `-` becomes `~`
(`1.3.0-rc.1` becomes `1.3.0~rc.1`) so that apt sorts the pre-release before the release.

## `/etc/devbox-release`

Written at build time in the `toolbox-oci` stage, mode 0644, `KEY=value` lines:

```
DEVBOX_VERSION=1.2.0
DEVBOX_BUILD_DATE=2026-12-10T08:00:00Z     # from SOURCE_DATE_EPOCH (commit time)
DEVBOX_GIT_SHA=0123456789ab
UBUNTU_VERSION=26.04
TEMURIN8_VERSION=8u514-b01
TEMURIN17_VERSION=17.0.21.1+2
TEMURIN21_VERSION=21.0.13.1+2
MAVEN_VERSION=3.9.16
KILO_VERSION=7.8.40
APT_SNAPSHOT_VERSION=20261210T000000Z
```

`devbox version` prints it; the installer reads `DEVBOX_VERSION` from it to decide between
install, reconfigure and upgrade ([upgrade.md](upgrade.md)).

## Component versions

Third-party versions are not part of the toolbox version; they are pinned in
`build/versions.env` (`<NAME>_VERSION`, `_URL`, `_SHA256`, and `_PGP_SIGNATURE`,
`_PGP_FINGERPRINT` for publisher-signed binaries, see [ci.md](ci.md)) and recorded in
`/etc/devbox-release` and the SBOMs. Changing any pin requires at least a PATCH bump of
`VERSION`.

## Reproducibility inputs

`SOURCE_DATE_EPOCH` (default: commit time) fixes file times in the `.wsl`, the packages and the
bundle; `GIT_SHA` defaults to `git rev-parse --short=12 HEAD`. Both can be overridden from the
environment (CI sets them).
