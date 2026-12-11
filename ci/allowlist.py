#!/usr/bin/env python3
"""Check and apply the reviewed vulnerability allowlists.

Usage:
  ci/allowlist.py check [--max-days N] [--today YYYY-MM-DD]
      Validate security/.trivyignore.yaml and security/grype.yaml:
      every entry needs an id, a statement/reason and an expiry at most N days
      (default 90) ahead. Expired entries are reported as warnings (they no
      longer apply). Exit 1 on an invalid entry.

  ci/allowlist.py grype-effective [--today YYYY-MM-DD] OUTPUT
      Write a copy of security/grype.yaml without the expired ignore rules
      (Grype has no native expiry). Used by ci/scan.sh and the rescan workflow.

Requires PyYAML (python3-yaml), present on the GitHub-hosted Ubuntu runners.
"""
import argparse
import datetime as dt
import json
import os
import re
import sys

try:
    import yaml
except ImportError:  # pragma: no cover
    sys.exit("error: PyYAML is required (apt-get install python3-yaml)")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TRIVY = os.path.join(ROOT, "security", ".trivyignore.yaml")
GRYPE = os.path.join(ROOT, "security", "grype.yaml")
EXPIRES_RE = re.compile(r"^\s*expires\s+(\d{4}-\d{2}-\d{2})\s*;\s*(\S.*)$", re.S)


def load(path):
    with open(path, encoding="utf-8") as fh:
        return yaml.safe_load(fh) or {}


def as_date(value):
    if isinstance(value, dt.datetime):
        return value.date()
    if isinstance(value, dt.date):
        return value
    return dt.date.fromisoformat(str(value)[:10])


def annotate(level, path, msg):
    rel = os.path.relpath(path, ROOT)
    if os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::{level} file={rel}::{msg}")
    else:
        print(f"{level}: {rel}: {msg}")


def grype_expiry(rule):
    m = EXPIRES_RE.match(str(rule.get("reason") or ""))
    if not m:
        return None
    return dt.date.fromisoformat(m.group(1))


def check(today, max_days):
    errors = 0
    horizon = today + dt.timedelta(days=max_days)

    trivy = load(TRIVY)
    for kind in ("vulnerabilities", "misconfigurations", "secrets", "licenses"):
        for i, entry in enumerate(trivy.get(kind) or []):
            label = f"{kind}[{i}] {entry.get('id', '?')}"
            if not entry.get("id"):
                annotate("error", TRIVY, f"{label}: missing id"); errors += 1
            if not str(entry.get("statement") or "").strip():
                annotate("error", TRIVY, f"{label}: missing statement"); errors += 1
            if "expired_at" not in entry:
                annotate("error", TRIVY, f"{label}: missing expired_at"); errors += 1
                continue
            try:
                exp = as_date(entry["expired_at"])
            except ValueError:
                annotate("error", TRIVY, f"{label}: expired_at is not a date"); errors += 1
                continue
            if exp > horizon:
                annotate("error", TRIVY, f"{label}: expired_at {exp} is more than {max_days} days ahead"); errors += 1
            elif exp < today:
                annotate("warning", TRIVY, f"{label}: expired on {exp}, no longer applied; review or remove it")

    grype = load(GRYPE)
    for i, rule in enumerate(grype.get("ignore") or []):
        label = f"ignore[{i}] {rule.get('vulnerability', '?')}"
        if not rule.get("vulnerability"):
            annotate("error", GRYPE, f"{label}: missing vulnerability"); errors += 1
        exp = grype_expiry(rule)
        if exp is None:
            annotate("error", GRYPE, f"{label}: reason must start with 'expires YYYY-MM-DD; <statement>'"); errors += 1
        elif exp > horizon:
            annotate("error", GRYPE, f"{label}: expiry {exp} is more than {max_days} days ahead"); errors += 1
        elif exp < today:
            annotate("warning", GRYPE, f"{label}: expired on {exp}, no longer applied; review or remove it")

    print(f"allowlists: {errors} error(s)")
    return 1 if errors else 0


def grype_effective(today, output):
    grype = load(GRYPE)
    kept = []
    for rule in grype.get("ignore") or []:
        exp = grype_expiry(rule)
        if exp is not None and exp >= today:
            kept.append(rule)
        else:
            print(f"dropping grype ignore rule {rule.get('vulnerability', '?')} (expired or no expiry)",
                  file=sys.stderr)
    grype["ignore"] = kept
    with open(output, "w", encoding="utf-8") as fh:
        # JSON is valid YAML and keeps the output unambiguous.
        json.dump(grype, fh, indent=2, default=str)
        fh.write("\n")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--today", type=dt.date.fromisoformat, default=dt.datetime.now(dt.timezone.utc).date())
    sub = parser.add_subparsers(dest="cmd", required=True)
    p_check = sub.add_parser("check")
    p_check.add_argument("--max-days", type=int, default=90)
    p_eff = sub.add_parser("grype-effective")
    p_eff.add_argument("output")
    args = parser.parse_args()
    if args.cmd == "check":
        return check(args.today, args.max_days)
    return grype_effective(args.today, args.output)


if __name__ == "__main__":
    sys.exit(main())
