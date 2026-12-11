# Pilot plan

Goal: validate DevBox with one real team, on their real machines and projects, before a wider
rollout in restricted enterprise environments. The pilot also closes the items marked **needs
validation on a real machine** in the [proof-of-concept findings](../poc/README.md).

Status: **planned, not started.** Results go into [findings.md](findings.md).

## Team profile

| Criterion | Target |
|-----------|--------|
| Size | 6 to 10 developers, plus one IT administrator and one security contact |
| Projects | At least one legacy Java 8 project and one Java 17 or 21 project, built with Maven |
| IDEs | Both VS Code and IntelliJ IDEA users (at least 2 each) |
| Machines | Standard managed laptops (no admin rights), at least one Windows 10 and one Windows 11 22H2+ device; at least one on VPN / remote |
| Policies | The target production set: `AllSigned` or `RemoteSigned` execution policy, WSL host policies from [host-policy.md](../host-policy.md), egress firewall, TLS-inspecting proxy if used |
| Availability | Willing to use DevBox as their main environment for the whole pilot and to give weekly feedback |

## Duration and phases

Six weeks in total:

| Week | Phase | Activities | Exit condition |
|------|-------|-----------|----------------|
| 0 | Preparation | IT prepares the bundle (`config/`, `ide/`) with the [admin guide](../admin-guide.md), signs it, deploys host policies and WSL 2.4.4+, sets up the feedback label. Dry run on one IT machine. Kick-off session (30 min) | Bundle installs on the IT machine; `devbox selftest` all green |
| 1 | Onboarding | Each pilot user installs alone with the [user guide](../user-guide.md); a support channel is open | All users installed, or blockers filed |
| 2-4 | Daily use | Normal project work in DevBox: builds, tests, Kilo in the CLI and in the IDE. Weekly 15-minute check-in. IT ships at least one `-ConfigOnly` change (for example a new Kilo rule) | |
| 5 | Upgrade | IT ships a new version (patch or minor bundle); users upgrade with side-by-side install and migration | All users on the new version, no data loss |
| 6 | Wrap-up | Final survey, drift check report, retrospective (1 h); [findings.md](findings.md) written | Go / no-go decision |

## Success criteria

| # | Area | Criterion | Target | Measured by |
|---|------|-----------|--------|-------------|
| 1 | Install | Users who install **without help** (no admin, no IT intervention beyond the documented prerequisites) | ≥ 90 % | Feedback forms, support channel |
| 2 | Install | Install time, from unzipped bundle to a green self-test | Median ≤ 15 min | Installer log timestamps |
| 3 | Health | `devbox selftest` all checks ok after install and after the upgrade | 100 % of machines | `devbox selftest --json` collected by IT |
| 4 | Isolation | `devbox check` drift findings during the pilot | 0 unexplained drift | Drift check from management tooling, daily |
| 5 | Network | Outbound connections from the WSL VM to hosts outside the allow list | 0 | Hyper-V firewall / proxy logs |
| 6 | Builds | Existing Maven builds pass in DevBox with the same result as before (Java 8 and 17/21, toolchains) | 100 % of pilot projects | Users, CI comparison |
| 7 | Build speed | Clean `mvn verify` duration compared with the current environment | ≤ 120 % | Timed by users on one project each |
| 8 | IDE | VS Code users connected through Remote WSL with Kilo working | ≥ 90 % of VS Code users | Feedback forms |
| 9 | IDE | IntelliJ users productive with the supported set-up (CLI in WSL terminal; Remote Development if tried) | ≥ 90 % of IntelliJ users; Remote Development result documented | Feedback forms |
| 10 | Kilo | Kilo sessions that reach the internal LLM without error | ≥ 95 % | User reports, gateway logs |
| 11 | Upgrade | Upgrade with migration completed without data loss (projects, Git config, SSH keys, `~/.m2/repository`) | 100 % | Users confirm; spot check by IT |
| 12 | Support | Blocking issues (severity "Blocked") open at the end of the pilot | 0 | `pilot-feedback` issues |
| 13 | Satisfaction | "Would you keep using DevBox?" | ≥ 70 % yes; average satisfaction ≥ 3.5 / 5 | Final survey |

Go: criteria 1, 3, 4, 5, 6, 11 and 12 met, and at most two others missed with an agreed fix.
No-go otherwise; the findings list what must change before a second pilot.

## Real-machine validations to complete

From the PoC findings; each one is recorded in [findings.md](findings.md):

- Install as a standard user with `wsl --install --from-file`, and the `wsl --import` fallback.
- Pre-check messages with WSL older than 2.4.4 or only inbox WSL; `wsl --version` in a
  non-English display language.
- `AllSigned` by policy: unsigned bundle refused, re-signed bundle accepted.
- VS Code Remote WSL with `remote.WSL.experimental.scriptLessStartup` and interop/automount off,
  offline, with the pre-seeded server and Kilo extension.
- IntelliJ Remote Development into WSL offline with the pre-seeded backend and bundled Kilo plugin;
  the fallback (Kilo CLI in a `wsl.exe` terminal).
- Host policies take effect (debug shell refused, locked `.wslconfig` keys ignored), Hyper-V
  firewall egress rules, Defender for Endpoint plug-in onboarding.

## Feedback process

- **Issues**: every problem or suggestion is a GitHub issue created with the **Pilot feedback**
  form (`.github/ISSUE_TEMPLATE/pilot-feedback.yml`, label `pilot`). One issue per problem. Never
  paste secrets, internal host names that must not leave the company, or source code.
- **Support channel** for quick questions during onboarding; anything that takes more than a few
  minutes becomes an issue.
- **Weekly check-in** (15 min): review new issues, agree on severity and owner.
- **Triage**: the platform team triages within one working day. Severity: *Blocked* (cannot work)
  fixed or worked around within 2 working days; *Major* within the pilot; *Minor* and
  suggestions go to the backlog.
- **Data collected by IT**: installer logs, `devbox selftest --json` after install and upgrade,
  daily `devbox check --json`, firewall/proxy denials for the WSL VM.
- **Final survey** (week 6, 10 minutes): satisfaction 1-5 per area (install, JDK/Maven, Kilo CLI,
  Kilo in IDE, performance, documentation), keep-using question, free text.

## Roles

| Role | Responsibility |
|------|---------------|
| Project owner | Plan, go / no-go decision, findings |
| Platform team | Bundle, fixes, triage, patch releases during the pilot |
| IT administrator | Prerequisites, host policies, signing, distribution, drift monitoring |
| Security contact | Reviews egress logs, drift reports and the Kilo configuration |
| Pilot users | Daily use, feedback issues, survey |
