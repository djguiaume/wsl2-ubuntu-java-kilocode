# devbox apt packages and internal apt repository

Issue #39. Configuration and tool updates can reach installed distros through apt instead of a
new `.wsl` image.

## Patch model

**The patch model is "replace the image".** Operating system and tool updates reach developers
as a new image version (patch release, see [support-policy.md](support-policy.md)), installed
side by side by the installer with the home directory migrated ([upgrade.md](upgrade.md)). The
in-place channels below are optional and only shorten the gap between two images:

- `devbox-*` packages from an internal apt repository (this document) for configuration and
  tool updates;
- an internal mirror of the Ubuntu archive (`devbox.json` `apt.mirror`, below) so that IT or a
  developer with root can run `apt-get upgrade` in an isolated network.

No automatic update is configured in the image (no unattended-upgrades): an installed distro
changes only when someone runs apt or installs a new image.

## Ubuntu archive mirror (`apt.mirror`)

The image ships the stock public Ubuntu sources (`/etc/apt/sources.list.d/ubuntu.sources`),
which are unreachable in an isolated network. Set the internal mirror in the bundle
`config/devbox.json` ([config-templates/README.md](../config-templates/README.md#apt)):

```json
"apt": {
  "mirror": {
    "url": "https://nexus.example.internal/repository/ubuntu/",
    "suites": [],
    "components": ["main", "universe"],
    "keyFile": "apt/mirror-key.asc"
  }
}
```

`devbox apply-config` (installer, `-ConfigOnly`, or `devbox-org-config`) then:

- writes `/etc/apt/sources.list.d/devbox-mirror.sources` (deb822: `URIs` = `url`, `Suites` =
  `suites` or `<codename> <codename>-updates <codename>-security`, `Components` = `components`
  or `main restricted universe multiverse`);
- sets `Signed-By` to `/etc/apt/keyrings/devbox-mirror.asc|.gpg` when `keyFile` names a key in
  the config folder (for a mirror that signs its own indexes), otherwise to the Ubuntu archive
  key (for a proxy or mirror that re-publishes the signed Ubuntu indexes unchanged, such as a
  Nexus or Artifactory apt proxy repository);
- renames the stock `ubuntu.sources` to `ubuntu.sources.disabled` (ignored by apt).

When `apt.mirror.url` is empty or absent, the mirror file and key are removed and the stock
`ubuntu.sources` is restored. The apt proxy still comes from `devbox.json` `proxy`. apply-config
does not run `apt-get update`; test with `wsl -d <distro> -u root -- apt-get update`.

## Packages

`make packages` builds four Debian packages with `dpkg-deb` only (no debhelper), in the
`packages` stage of `build/Containerfile` (`build/scripts/build-deb.sh`), and writes them with a
`SHA256SUMS` file to `dist/packages/`. CI uploads them as the `packages` artifact.

| Package | Arch | Depends | Content |
|---|---|---|---|
| `devbox-base` | all | bash, coreutils, tar, jq, python3, curl, openssl, ca-certificates, ... | `devbox` command, `wsl.conf` baseline, Kilo baseline |
| `devbox-java` | amd64 | devbox-base | Temurin 8/17/21, Maven, toolchains, `jdk` |
| `devbox-kilo` | amd64 | devbox-base | Kilo CLI, offline environment |
| `devbox-org-config` | all | devbox-base | a bundle `config/` folder, applied on install |

Package version = the toolbox version (`VERSION`, see [versioning.md](versioning.md)); file
times are clamped to `SOURCE_DATE_EPOCH`; compression is zstd (supported by dpkg on Ubuntu
26.04). The image installs exactly these files, so an image and the packages of the same version
are identical.

### IT variant of devbox-org-config

```sh
make packages ORG_CONFIG_DIR=/path/to/filled/config     # the bundle config/ folder of IT
```

The variant is marked `org-build` and re-applies its configuration on every install and upgrade
(`devbox apply-config --dir /usr/share/devbox/org-config/config`). The default package only
applies its neutral defaults while no other configuration was applied (for example by the
installer). Secrets never go into this package: API keys stay with `devbox set-secret`.

## Repository layout

A flat or a pool layout both work; the recommended layout for a generic web server or the
apt/raw repository of the internal repository manager:

```
devbox/
  dists/
    stable/                       # suite: current release line
      Release                     # signed: Release.gpg + InRelease
      main/binary-amd64/Packages(.gz)
      main/binary-all/Packages(.gz)
  pool/main/d/
    devbox-base/devbox-base_1.2.0_all.deb
    devbox-java/devbox-java_1.2.0_amd64.deb
    devbox-kilo/devbox-kilo_1.2.0_amd64.deb
    devbox-org-config/devbox-org-config_1.2.0_all.deb
```

Build the indexes with `apt-ftparchive` (package `apt-utils`), on any Linux host:

```sh
cd devbox
apt-ftparchive packages pool > dists/stable/main/binary-amd64/Packages
gzip -9kf dists/stable/main/binary-amd64/Packages
apt-ftparchive -o APT::FTPArchive::Release::Suite=stable -o APT::FTPArchive::Release::Codename=stable \
  -o APT::FTPArchive::Release::Architectures="amd64 all" -o APT::FTPArchive::Release::Components=main \
  release dists/stable > dists/stable/Release
gpg --default-key "$KEYID" -abs -o dists/stable/Release.gpg dists/stable/Release
gpg --default-key "$KEYID" --clearsign -o dists/stable/InRelease dists/stable/Release
```

Nexus Repository 3 (`apt` hosted repository) and Artifactory (Debian local repository) build
and sign the indexes themselves: upload the `.deb` files with distribution `stable`, component
`main`.

## Client configuration in the distro

Shipped by IT through `devbox-org-config` or the installer, not baked into the public image:

```
# /etc/apt/sources.list.d/devbox.sources
Types: deb
URIs: https://repo.example.internal/repository/devbox-apt/
Suites: stable
Components: main
Signed-By: /usr/share/keyrings/devbox-archive.gpg
```

The public key (`devbox-archive.gpg`, binary format) goes to `/usr/share/keyrings/`. The apt
proxy comes from `devbox.json` (`devbox apply-config` writes `/etc/apt/apt.conf.d/95devbox-proxy`).

Update: `sudo apt-get update && sudo apt-get install --only-upgrade 'devbox-*'` (as root:
`wsl -d <distro> -u root -- apt-get ...`). A configuration-only change is a new
`devbox-org-config` version; tool updates are new `devbox-java`/`devbox-kilo` versions.
Ubuntu security updates come from the Ubuntu archive or its internal mirror (`apt.mirror`
above), not from this repository. A new base image (Ubuntu point release, many CVEs) is delivered as a new `.wsl`
([upgrade.md](upgrade.md)).

## Rules

- Never publish a package with a lower version than the installed one; apt would not install it.
  Use a new patch version instead of reusing a number.
- Keep the four packages of one release at the same version (they depend on each other through
  `devbox-base` and the documented paths).
- Test a repository update on a pilot distro: `apt-get install --only-upgrade 'devbox-*'`
  followed by `devbox selftest`.
