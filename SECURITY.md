# Security policy

DevBox is a developer toolbox (WSL image, installer bundle, `devbox-*` packages) for restricted
enterprise environments, so security reports are welcome and handled with priority.

## Report a vulnerability privately

**Do not open a public issue, discussion or pull request for a vulnerability.**

Use GitHub private vulnerability reporting:

1. Open <https://github.com/djguiaume/wsl2-ubuntu-java-kilocode/security/advisories/new>
   (tab **Security**, then **Report a vulnerability**).
2. Describe the issue, the affected version (`devbox version`, or the release tag / bundle name),
   how to reproduce it, and the impact you expect. Attach logs with secrets removed.

The report is visible only to you and the maintainers. We work on the fix in a private fork of
the advisory, credit you in the advisory unless you ask us not to, and publish the advisory
together with the patched release.

If private reporting is unavailable, open a public issue that says only "security contact
requested" (no details) and a maintainer will reach out.

## Supported versions

The rules are in [docs/support-policy.md](docs/support-policy.md); in short:

| Version | Supported |
|---------|-----------|
| Latest `0.x` (pre-release, proof of concept and pilot) | Best effort: fixes land in the next `0.x` only; always move to the latest `0.x` |
| Older `0.x` | No |
| From 1.0.0: the current minor release and the previous one, latest patch of each | Yes |
| A minor release in its 90-day end-of-life notice period | Critical and high security fixes only |
| Older releases | No |

## Response targets

| Step | Target |
|------|--------|
| Acknowledge the report | 3 business days |
| First assessment (confirmed or not, severity) | 10 business days |
| Signed patch release, **critical** (CVSS 9.0+ or vendor critical) | 7 calendar days after a fix is available, 72 hours when actively exploited |
| Signed patch release, **high** | 30 calendar days |
| Medium | Next quarterly image refresh |
| Low | Best effort |

Patch-release targets are those of the security fix SLA in
[docs/support-policy.md](docs/support-policy.md#security-fix-sla) and apply to every supported
minor release. For `0.x` releases they are goals, not commitments.

## Scope

In scope: the image built by this repository, the installer and its verification of signatures
and checksums, the `devbox` commands and packages, the CI/CD workflows and the release signing.

Out of scope: vulnerabilities in upstream components (Ubuntu packages, Temurin, Maven, the Kilo
CLI, VS Code, JetBrains) with no DevBox-specific impact. Report them upstream; DevBox picks up the
fix through its weekly rescan and patch releases. Do tell us when an upstream issue is made worse by
the way DevBox ships or configures the component.

## How releases are protected

Releases are built and signed only by `.github/workflows/release.yml`, from a tag on a reviewed
commit of `main`, after approval in the protected `release` environment. See
[docs/release-process.md](docs/release-process.md) and [docs/signing.md](docs/signing.md) for the
controls and for how to verify what you downloaded.
