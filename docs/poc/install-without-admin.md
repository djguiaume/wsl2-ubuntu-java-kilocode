# PoC: installing a `.wsl` image without admin rights (#5)

Status: **research only**. Nothing in this document was run on a real Windows machine: the
repository has no Windows host and the installer is tested on Linux with mocked `wsl.exe`. Every
statement below comes from Microsoft documentation and announcements (sources at the end) and must
be confirmed on a locked-down pilot machine (see "To verify on a real machine").

## Summary

| Question | Answer (research) | Confidence |
|----------|-------------------|-----------|
| Can a standard user register a distro? | Yes. Registration is per user (`HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss`) and the virtual disk goes into a folder of the user. Neither `wsl --install --from-file` nor `wsl --import` is documented as needing elevation. | High |
| What needs an administrator? | Installing or updating the WSL package itself (Store/MSI), enabling the Windows features *Virtual Machine Platform* (and *Windows Subsystem for Linux* for WSL 1), enabling VT-x/AMD-V in the firmware, and changing WSL group policies. The installer never tries any of these. | High |
| Minimum WSL version for `.wsl` files and `wsl --install --from-file` | **2.4.4**. Microsoft's "Build a custom Linux distribution" guide applies "only to WSL release 2.4.4 and higher"; the tar-based `.wsl` format, `--name` and `--location` were announced together with 2.4.4 (November 2024). | High for 2.4.4 as the documented floor; `--from-file` itself is not dated separately in the docs |
| Fallback for older WSL | `wsl --import <name> <dir> <file.wsl> --version 2`: a `.wsl` file is a (gzip) tar, which `--import` has accepted for years. `/etc/wsl-distribution.conf` (OOBE, shortcut, terminal profile) is ignored in that case, which is fine because the installer does the first-run setup itself (`devbox create-user`, `devbox apply-config`). | Medium |
| Minimum Windows build | Windows 10 21H1 (build 19043) with KB5020030, or Windows 11 21H2 (22000) with KB5019157: the requirement of the Store/MSI WSL package, which is what provides WSL 2.x. `networkingMode=mirrored` needs Windows 11 22H2 (22621); older builds fall back to NAT. | High |
| AllSigned execution policy | The script **and** its module (`DevBox.psm1`) must carry a valid Authenticode signature from a publisher in *Trusted Publishers*; otherwise PowerShell refuses to load them (see below). | High |

The installer never accepts WSL older than 2.4.4: its pre-check (#21) requires 2.4.4 because the
image is built and tested for that format. The `--import` fallback exists for WSL builds that are
new enough but where `--install --from-file` fails (policy, Store component missing, unexpected
error); it is logged as a warning.

## Commands used by the installer

```powershell
# Preferred (WSL >= 2.4.4), no elevation
wsl.exe --install --from-file C:\path\toolbox-wsl-1.2.0.wsl --name DevBox-1.2.0 --location %LOCALAPPDATA%\DevBox\DevBox-1.2.0 --no-launch

# Fallback, no elevation
wsl.exe --import DevBox-1.2.0 %LOCALAPPDATA%\DevBox\DevBox-1.2.0 C:\path\toolbox-wsl-1.2.0.wsl --version 2
```

`--no-launch` keeps WSL from starting the distribution's OOBE: the installer runs its own steps
right after. The install folder must be writable by the user; the default
`%LOCALAPPDATA%\DevBox\<name>` always is.

### Pre-checks without elevation

| Check | How (standard user) |
|-------|---------------------|
| Windows build | `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\CurrentBuildNumber` (readable by everyone) |
| WSL version | `wsl --version` with `WSL_UTF8=1`. The output is localised ("WSL version", "Version de WSL", ...), so only the first dotted number is used. The legacy inbox `wsl.exe` does not know `--version`: that is reported as "WSL package missing". |
| WSL blocked by policy | `HKLM\SOFTWARE\Policies\WSL` (`AllowWSL=0`) |
| WSL 2 by default | `HKCU\...\Lxss\DefaultVersion` (absent means 2). If it is 1, the user can run `wsl --set-default-version 2` without elevation; the installer tells them to. |
| Virtualization | `Win32_ComputerSystem.HypervisorPresent` (true once Virtual Machine Platform runs) and `Win32_Processor.VirtualizationFirmwareEnabled`. `Get-WindowsOptionalFeature` is **not** used because it requires elevation. |
| Script signature | `Get-AuthenticodeSignature` on the script, `Get-ExecutionPolicy` |

## Execution policy and signing

### Behaviour by policy

| Effective policy | Unsigned bundle (as downloaded) | Bundle re-signed by IT |
|------------------|-------------------------------|------------------------|
| `Restricted` (Windows client default) | Refused | Refused (no script runs); IT must set at least `RemoteSigned` or `AllSigned` |
| `RemoteSigned` | Refused if the zip carried the Mark of the Web (downloaded from a browser); runs after `Unblock-File` or if the bundle was copied from an internal share | Runs |
| `AllSigned` | Refused: "is not digitally signed" | Runs if the signing certificate chains to a trusted root **and** is in *Trusted Publishers*; otherwise PowerShell asks once "Do you want to run software from this untrusted publisher?" (`[A] Always run` adds it for the user) |
| Set by GPO (`MachinePolicy`/`UserPolicy` scope) | `-ExecutionPolicy Bypass` on the command line is ignored | as above |

Under `AllSigned` both `Install-DevBox.ps1` and `DevBox.psm1` are checked (a module is a script
file). The installer's pre-check reports `HashMismatch` / `NotTrusted` as an error and `NotSigned`
as a warning (the latter can only be seen under `RemoteSigned`/`Bypass`, because `AllSigned` would
have refused to start the script at all).

### How IT re-signs the installer

Changing a signed file (even a comment) invalidates its signature, so IT signs **after** any local
change. Prerequisites: a code-signing certificate (Enhanced Key Usage *Code Signing*,
1.3.6.1.5.5.7.3.3) from the enterprise PKI, with its private key, on the signing workstation; the
certificate deployed to *Trusted Publishers* (`Cert:\LocalMachine\TrustedPublisher`) on developer
machines by GPO or Intune.

```powershell
$cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert |
        Where-Object Subject -like '*DevBox Signing*' | Select-Object -First 1
$files = 'Install-DevBox.ps1', 'DevBox.psm1'
foreach ($f in $files) {
    Set-AuthenticodeSignature -FilePath $f -Certificate $cert -HashAlgorithm SHA256 `
        -TimestampServer 'http://timestamp.example.internal' -IncludeChain NotRoot
}
Get-AuthenticodeSignature $files | Format-Table Path, Status, SignerCertificate
```

- Use a timestamp server (internal TSA if there is no internet access) so the signature stays valid
  after the certificate expires.
- Files must keep their encoding; the scripts are pure ASCII so this is not an issue.
- `SHA256SUMS` lists the original hashes of the scripts. The installer only **warns** when a
  `*.ps1`/`*.psm1` hash differs, precisely because re-signing changes it; the `.wsl` image and the
  schemas must still match exactly. IT may regenerate `SHA256SUMS` after signing.
- The cosign signature (`*.sigstore.json`) covers the `.wsl` image and is independent of the
  Authenticode signature.

## Fallbacks when something is blocked

| Blocked | Symptom | What to do (IT) |
|---------|---------|-----------------|
| WSL package not installed / only inbox WSL | `wsl --version` fails | Deploy the WSL MSI (from github.com/microsoft/WSL/releases) or the Store package, >= 2.4.4 |
| Microsoft Store blocked | `wsl --update` fails | Same: deploy the MSI with the software distribution tool |
| Virtual Machine Platform off | `HypervisorPresent` false | Enable the feature (admin + reboot) |
| VT-x / AMD-V off | `VirtualizationFirmwareEnabled` false | Firmware setting |
| WSL disabled by policy | `AllowWSL=0` | Change the policy for the developer group |
| `--install --from-file` refused | Error from `wsl --install` | The installer falls back to `wsl --import` automatically |
| Script execution not allowed | PowerShell refuses to start the script | Sign the bundle (above) or allow `RemoteSigned` |
| Custom kernel / `.wslconfig` keys restricted by policy | Keys ignored by WSL | Not needed: the installer only sets `networkingMode`, `dnsTunneling`, `autoProxy`, `guiApplications` |

## To verify on a real machine

1. Standard user, WSL 2.4.4+: `Install-DevBox.ps1` end to end (`--install --from-file` path).
2. Same with `--install --from-file` forced to fail (for example an invalid `--location`) to
   exercise the `--import` fallback.
3. Inbox WSL only, and WSL 2.3.x: the pre-check message.
4. `AllSigned` by GPO: unsigned bundle refused, re-signed bundle accepted, behaviour when the
   publisher is not in Trusted Publishers.
5. `wsl --version` in at least one non-English display language.
6. Whether `wsl --install --from-file` honours `/etc/wsl-distribution.conf` `[oobe]` when
   `--no-launch` is given (expected: OOBE deferred to the first interactive start).

## Sources

- Microsoft Learn, "Build a custom Linux distribution for WSL" (states the 2.4.4 minimum, `.wsl`
  format, `wsl --install --from-file`): https://learn.microsoft.com/windows/wsl/build-custom-distro
- Microsoft Learn, "Basic commands for WSL" (`--install` options `--location`, `--no-launch`;
  `--import ... --version`): https://learn.microsoft.com/windows/wsl/basic-commands
- Windows Command Line blog, November 2024 (new tar-based distribution format, `--name` and
  `--location`): https://devblogs.microsoft.com/commandline/?p=10355
- Windows Command Line blog, November 2022 (Store WSL generally available; Windows 10 21H1+ with
  KB5020030, Windows 11 21H2 with KB5019157):
  https://devblogs.microsoft.com/commandline/the-windows-subsystem-for-linux-in-the-microsoft-store-is-now-generally-available-on-windows-10-and-11/
- Microsoft Learn, `about_Execution_Policies` and `about_Signing` (AllSigned, Trusted Publishers,
  `Set-AuthenticodeSignature`).
