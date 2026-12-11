# Extra CA certificates

Put here every root or intermediate CA certificate the distro must trust (TLS-inspecting proxy,
internal Maven repository, internal LLM endpoint, internal MCP servers).

- One certificate per file, extension `.crt`.
- PEM format ("Base-64 encoded X.509"): the file starts with `-----BEGIN CERTIFICATE-----`.
  DER files are rejected by the installer. To convert a DER file:
  `certutil -encode ca.cer ca.crt` (Windows) or `openssl x509 -inform der -in ca.cer -out ca.crt`.
- Use a descriptive file name, for example `corp-root-ca.crt`, `proxy-issuing-ca.crt`.

`devbox apply-config` adds them to the system CA store of the distro and to the truststore of
every installed JDK (8, 17 and 21). Re-run
`Install-DevBox.ps1 -ConfigOnly` after adding or replacing a certificate.

This README is ignored by the installer.
