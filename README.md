# wsl2-ubuntu-java-kilocode

Proof of concept of a developer toolbox for Java (Temurin JDK 8, 17, 21 and Maven) with the
Kilo Code AI assistant, shipped as a WSL2 Ubuntu 26.04 image that can be installed in
restricted enterprise environments, including networks without internet access.

- The image is built only in GitHub Actions, from one OCI Containerfile (`toolbox-oci`), and exported
  as a `.wsl` file (`toolbox-wsl`).
- A companion PowerShell installer (`Install-DevBox.ps1`) installs the image and applies the
  configuration found in its own folder (Maven, CA certificates, Kilo provider, permissions, rules,
  MCP servers), and applies a configuration baseline to the distro (no drive mounts, no Windows
  PATH, no interop). It changes nothing outside its own distro by default.

The baseline stops accidental crossings between the distro and Windows and constrains the AI
assistant and builds running as the non-root user. It is **not a security boundary against the
Windows user**, who can always become root in the distro, and it does not filter the network on
its own: restricted environments also need the [host policy pack](docs/host-policy.md) and a
Hyper-V firewall default-deny. What is and is not contained: [threat model](docs/threat-model.md).

See [docs/architecture.md](docs/architecture.md) for the layout and the interfaces between parts.

## Documentation

| For | Document |
|-----|----------|
| Developers | [User guide](docs/user-guide.md): install, JDK switching, Maven, Kilo CLI, VS Code, IntelliJ, upgrade |
| IT administrators | [Admin guide](docs/admin-guide.md): preparing the bundle and `config/`, signatures, distribution, drift check, API keys, data protection, licences |
| Support | [Troubleshooting](docs/troubleshooting.md) |
| Everyone | [Support policy](docs/support-policy.md), [upgrade and migration](docs/upgrade.md) |
| Security and platform | [Threat model](docs/threat-model.md), [host policy pack](docs/host-policy.md), [hardening exceptions](docs/hardening-exceptions.md), [signing and verification](docs/signing.md), [CI](docs/ci.md), [architecture](docs/architecture.md), [config templates](config-templates/README.md) |
| Contributors | [Contributing](CONTRIBUTING.md), [security policy and vulnerability reporting](SECURITY.md), [change and release process](docs/release-process.md) |
| Project | [Licence](LICENSE) (Apache 2.0), [third-party notices](THIRD-PARTY-NOTICES.md), [proof-of-concept findings](docs/poc/README.md), [pilot plan](docs/pilot/plan.md), [pilot findings](docs/pilot/findings.md) |
