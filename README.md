# wsl2-ubuntu-java-kilocode

Proof of concept of a developer toolbox for Java (Temurin JDK 8, 17, 21 and Maven), Node.js LTS
with npm, and the Kilo Code AI assistant, shipped as a WSL2 Ubuntu 26.04 image that can be
installed in isolated, restricted enterprise environments.

- The image is built only in GitHub Actions, from one OCI Containerfile (`toolbox-oci`), and exported
  as a `.wsl` file (`toolbox-wsl`).
- A companion PowerShell installer (`Install-DevBox.ps1`) installs the image and applies the
  configuration found in its own folder (Maven, npm registry, CA certificates, Kilo provider,
  permissions, rules, MCP servers), and isolates the distro from Windows (no drive mounts, no Windows PATH, no interop).

See [docs/architecture.md](docs/architecture.md) for the layout and the interfaces between parts.

## Documentation

| For | Document |
|-----|----------|
| Developers | [User guide](docs/user-guide.md): install, JDK switching, Maven, Node.js and npm, Kilo CLI, VS Code, IntelliJ, upgrade |
| IT administrators | [Admin guide](docs/admin-guide.md): preparing the bundle and `config/`, signatures, distribution, drift check |
| Support | [Troubleshooting](docs/troubleshooting.md) |
| Everyone | [Support policy](docs/support-policy.md), [upgrade and migration](docs/upgrade.md) |
| Security and platform | [Host policy pack](docs/host-policy.md), [signing and verification](docs/signing.md), [CI](docs/ci.md), [architecture](docs/architecture.md), [config templates](config-templates/README.md) |
| Contributors | [Contributing](CONTRIBUTING.md), [security policy and vulnerability reporting](SECURITY.md), [change and release process](docs/release-process.md) |
| Project | [Proof-of-concept findings](docs/poc/README.md), [pilot plan](docs/pilot/plan.md), [pilot findings](docs/pilot/findings.md) |
