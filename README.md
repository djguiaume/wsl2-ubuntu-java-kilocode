# wsl2-ubuntu-java-kilocode

Proof of concept of a developer toolbox for Java (Temurin JDK 8, 17, 21 and Maven) with the
Kilo Code AI assistant, shipped as a WSL2 Ubuntu 26.04 image that can be installed in isolated,
restricted enterprise environments.

- The image is built only in GitHub Actions, from one OCI Containerfile (`toolbox-oci`), and exported
  as a `.wsl` file (`toolbox-wsl`).
- A companion PowerShell installer (`Install-DevBox.ps1`) installs the image and applies the
  configuration found in its own folder (Maven, CA certificates, Kilo provider, permissions, rules,
  MCP servers), and isolates the distro from Windows (no drive mounts, no Windows PATH, no interop).

See [docs/architecture.md](docs/architecture.md) for the layout and the interfaces between parts.
