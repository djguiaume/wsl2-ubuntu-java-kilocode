# Toolbox content

What the image contains (issue #15) and where each piece comes from. Every apt package is
installed from the Ubuntu snapshot pinned in `build/versions.env` (`APT_SNAPSHOT_*`); every
binary downloaded outside apt is pinned by version, URL and SHA-256 in the same file and checked
by `build/scripts/fetch.sh` (the build fails on mismatch). Exact package versions of a build are
in its SBOMs (see [ci.md](ci.md)).

## Base image

`ubuntu:26.04` pinned by digest (`BASE_IMAGE_SHA256`, same digest in the `FROM` line of
`build/Containerfile`; `tests/image/test-static.sh` checks they match).

## Base developer tools (apt, `toolbox-oci` stage)

| Area | Packages |
|---|---|
| Version control | `git`, `git-lfs` (`git lfs install --system`) |
| Network / TLS | `curl`, `ca-certificates`, `openssl`, `openssh-client`, `gnupg`, `iproute2`, `iputils-ping` |
| Archives | `unzip`, `zip`, `xz-utils`, `zstd` (GNU `tar`, `gzip` from the base image) |
| JSON / YAML | `jq`, `yq` |
| Build | `make`, `build-essential` (gcc, g++, libc headers) |
| Scripting | `python3`, `bash-completion`, `less`, `nano`, `vim-tiny`, `file`, `procps` |
| System | `sudo`, `libpam-pwquality`, `tzdata`, `locales`, `fontconfig`, `zlib1g` |

The WSL stage adds `systemd`, `systemd-sysv`, `dbus` and `libpam-systemd`.

Not shipped on purpose: Gradle (Maven only), SDKMAN or any other online installer, Node.js
(the Kilo CLI is self-contained), `openssh-server`, telnet/rsh/ftp clients (removed by the
hardening script).

## devbox packages (built in this repository)

| Package | Content |
|---|---|
| `devbox-base` | the `devbox` command (`/usr/bin/devbox`, `/usr/lib/devbox/`), the `/etc/wsl.conf` baseline, the baseline managed Kilo configuration |
| `devbox-java` | Eclipse Temurin JDK 8, 17, 21 in `/usr/lib/jvm/temurin-{8,17,21}` (21 is the default through `update-alternatives`, `/usr/lib/jvm/devbox-default`), Apache Maven in `/opt/maven` (`/usr/bin/mvn`), `/etc/maven/toolchains.xml`, the `jdk` switcher, `/etc/profile.d/devbox-java.sh` |
| `devbox-kilo` | Kilo CLI in `/opt/kilo` (`/usr/bin/kilo`), offline environment switches in `/etc/profile.d/devbox-kilo.sh` and `/etc/environment` |
| `devbox-org-config` | a bundle `config/` folder applied with `devbox apply-config --dir` (neutral defaults, or an IT build) |

Packaging and hosting: [apt-repo.md](apt-repo.md).

## Pinned binaries (`build/versions.env`)

| Key | Version |
|---|---|
| `TEMURIN8` | 8u514-b01 |
| `TEMURIN17` | 17.0.21.1+2 |
| `TEMURIN21` | 21.0.13.1+2 |
| `MAVEN` | 3.9.16 |
| `KILO` | 7.8.40 (GitHub release `kilo-linux-x64.tar.gz`) |

## Java usage

```sh
java -version                 # Temurin 21 (default)
jdk list                      # installed JDKs, * = current shell, d = system default
jdk use 17                    # this shell only: JAVA_HOME and PATH
eval "$(jdk env 8)"           # same, from a script
sudo jdk default 17           # system default (update-alternatives)
mvn -v                        # Maven with the current JAVA_HOME
```

Projects pick their JDK with `maven-toolchains-plugin`; `/etc/maven/toolchains.xml` declares
`temurin-8` (version 1.8), `temurin-17` and `temurin-21` (vendor `temurin`). Samples:
`tests/image/projects/java8-app` and `java21-app`.
