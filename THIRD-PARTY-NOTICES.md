# Third-party notices

The source code of this repository is licensed under the [Apache License 2.0](LICENSE).

The DevBox image (`toolbox-wsl-<version>.wsl` and the `toolbox-oci` image) redistributes
third-party software under its own licence. This file lists the main components. It is not the
complete list.

## Complete per-package list

Every release carries SBOMs that list each package with its version and declared licence:

| Release asset | Content |
|---------------|---------|
| `toolbox-wsl-<version>.spdx.json`, `toolbox-wsl-<version>.cdx.json` | All packages of the `.wsl` root filesystem (Syft, SPDX and CycloneDX) |
| `toolbox-oci-<version>.spdx.json`, `toolbox-oci-<version>.cdx.json` | Same for the OCI image |
| `sbom-extra-<version>.cdx.json` | Binaries installed outside apt (JDKs, Maven, Kilo CLI), from `build/versions.env` |

The SBOM of the release you install is the authoritative list. Inside the distro, the licence of
each Debian package is in `/usr/share/doc/<package>/copyright`; the JDKs, Maven and the Kilo CLI
keep the licence files of their upstream archives in their installation folders.

## Main components

| Component | Version source | Licence | Upstream |
|-----------|----------------|---------|----------|
| Ubuntu 26.04 base image and packages (including git, git-lfs, python3, OpenSSL, build-essential) | Ubuntu snapshot pinned in `build/versions.env` | Various free and open source licences, per package (GPL, LGPL, MIT, BSD, Apache 2.0 and others) | <https://ubuntu.com/legal/intellectual-property-policy> |
| Eclipse Temurin JDK 8, 17 and 21 | `TEMURIN*_VERSION` in `build/versions.env` | GNU General Public License v2 with the Classpath Exception (GPLv2+CE) | <https://adoptium.net/> |
| Apache Maven 3.9 | `MAVEN_VERSION` in `build/versions.env` | Apache License 2.0 (bundled libraries keep their own licences, listed in Maven's `lib/` and `NOTICE`) | <https://maven.apache.org/> |
| Kilo CLI | `KILO_VERSION` in `build/versions.env` | MIT (per the `LICENSE` file of `Kilo-Org/kilocode` at the pinned tag); it is a self-contained binary that bundles its own dependencies | <https://github.com/Kilo-Org/kilocode> |
| DevBox packages (`devbox-base`, `devbox-java`, `devbox-kilo`, `devbox-org-config`) | This repository | Apache License 2.0 | This repository |

## Not redistributed by this project

The bundle's optional `ide/` folder is filled by each organisation's IT team, not by this project.
VS Code Server, VS Code extensions, JetBrains IDE backends and plugins come with their vendors'
licence terms, some of which restrict redistribution. IT must check them before placing those
binaries in a bundle ([admin guide](docs/admin-guide.md#ide-binaries-and-redistribution-terms)).

The `cosign.exe` that IT may add to the bundle is licensed under Apache License 2.0 by the
Sigstore project.
