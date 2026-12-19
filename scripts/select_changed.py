#!/usr/bin/env python3
"""Read approved/<idx>.json written by the merge-time plan jobs and emit GitHub step outputs:
matrix=<json list of stacks that have changes, in env order org->nonprod->prod>, any=true|false.
Fails if a stack reports changes but its summary file is missing or says 'no changes' (inconsistent run)."""
import json, sys
from pathlib import Path

ORDER = {"org": 0, "tooling": 1, "nonprod": 2, "prod": 3}


def select(d: Path, manual=None):
    items = []
    for f in sorted(d.glob("*.json")):
        m = json.loads(f.read_text())
        summ = d / f"{m['idx']}.summary"
        if m["changes"] and m.get("apply") == "manual":
            if manual is not None:
                manual.append(m["path"])
            continue
        if m["changes"]:
            if not summ.exists() or summ.read_text().strip() in ("", "no changes"):
                raise SystemExit(f"{m['path']}: reports changes but summary is missing/empty")
            items.append({k: m[k] for k in ("idx", "path", "env", "account_id", "region")})
    items.sort(key=lambda m: (ORDER[m["env"]], m["path"]))
    return items


if __name__ == "__main__":
    manual = []
    items = select(Path(sys.argv[1]), manual)
    for path in manual:  # annotations go to stderr; stdout is the GITHUB_OUTPUT file
        print(f"::warning title=Manual apply required::{path} has pending changes but is applied by a human (break-glass), not by CI", file=sys.stderr)
    print("matrix=" + json.dumps(items, separators=(",", ":")))
    print("any=" + str(bool(items)).lower())
