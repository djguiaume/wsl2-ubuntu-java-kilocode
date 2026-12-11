# Pilot findings

> **The pilot has not been run yet.** This file is a template: fill in every section at the end of
> the pilot (week 6 of the [pilot plan](plan.md)). Replace each _TODO_ and remove this note.

## Summary

- Dates: _TODO_ (start) to _TODO_ (end)
- DevBox versions used: _TODO_ (installed), _TODO_ (upgraded to)
- Participants: _TODO_ developers (_TODO_ VS Code, _TODO_ IntelliJ), IT administrator, security contact
- Decision: _TODO_ Go / No-go, with conditions
- Three most important learnings: _TODO_

## Results against the success criteria

| # | Criterion | Target | Result | Met? | Notes |
|---|-----------|--------|--------|------|-------|
| 1 | Install without help | ≥ 90 % | _TODO_ | | |
| 2 | Install time (median) | ≤ 15 min | _TODO_ | | |
| 3 | `devbox selftest` green after install and upgrade | 100 % | _TODO_ | | |
| 4 | Unexplained isolation drift | 0 | _TODO_ | | |
| 5 | Outbound connections outside the allow list | 0 | _TODO_ | | |
| 6 | Existing Maven builds pass | 100 % | _TODO_ | | |
| 7 | Build duration vs current environment | ≤ 120 % | _TODO_ | | |
| 8 | VS Code Remote WSL with Kilo working | ≥ 90 % | _TODO_ | | |
| 9 | IntelliJ users productive | ≥ 90 % | _TODO_ | | |
| 10 | Kilo sessions reaching the LLM | ≥ 95 % | _TODO_ | | |
| 11 | Upgrade without data loss | 100 % | _TODO_ | | |
| 12 | Blocking issues open at the end | 0 | _TODO_ | | |
| 13 | Keep using / satisfaction | ≥ 70 %, ≥ 3.5 / 5 | _TODO_ | | |

## Real-machine validations

| Item (from the PoC) | Result | Evidence / notes | Follow-up |
|---------------------|--------|------------------|-----------|
| Install as standard user (`--install --from-file`) | _TODO_ | | |
| `wsl --import` fallback | _TODO_ | | |
| Pre-check messages (old WSL, inbox WSL, non-English) | _TODO_ | | |
| `AllSigned` with the re-signed bundle | _TODO_ | | |
| VS Code script-less start-up, offline, interop/automount off | _TODO_ | | |
| IntelliJ Remote Development into WSL, offline | _TODO_ | | |
| IntelliJ fallback: Kilo CLI in a WSL terminal | _TODO_ | | |
| Host policies effective | _TODO_ | | |
| Hyper-V firewall egress rules | _TODO_ | | |
| Defender for Endpoint plug-in for WSL | _TODO_ | | |

## Issues raised

| Issue | Area | Severity | Status | Resolution |
|-------|------|----------|--------|------------|
| _TODO_ | | | | |

Totals by area and severity: _TODO_

## Survey results

| Area | Average (1-5) | Main comments |
|------|---------------|---------------|
| Installation | _TODO_ | |
| JDK switching and Maven | _TODO_ | |
| Kilo CLI | _TODO_ | |
| Kilo in VS Code | _TODO_ | |
| Kilo in IntelliJ | _TODO_ | |
| Performance | _TODO_ | |
| Documentation | _TODO_ | |

Would keep using DevBox: _TODO_ %

## What worked well

- _TODO_

## What must change before wider rollout

| Change | Owner | Target release |
|--------|-------|----------------|
| _TODO_ | | |

## Documentation updates

Changes needed in the user guide, admin guide and troubleshooting guide: _TODO_

## Recommendation

_TODO_: go / no-go, rollout scope and timeline, conditions.
