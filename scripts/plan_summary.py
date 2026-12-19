#!/usr/bin/env python3
"""Reduce `terraform show -json <plan>` to a values-free summary: one "<action> <address>" line per change.

Safe to post in PR comments and to compare between runs: it never contains attribute values (so no secrets).
Usage: plan_summary.py plan.json   -> summary on stdout, exit 0
"""
import json, sys

ORDER = {"delete": 0, "create": 1, "update": 2}


def summarize(plan: dict):
    lines = []
    for rc in plan.get("resource_changes", []):
        acts = rc["change"]["actions"]
        if acts == ["no-op"] or acts == ["read"]:
            continue
        label = "replace" if ("delete" in acts and "create" in acts) else acts[0]
        lines.append((label, rc["address"]))
    # Terraform exits 2 for imports and output-only changes too; they must appear in the approved summary.
    for rc in plan.get("resource_changes", []):
        if rc["change"].get("importing") and rc["change"]["actions"] in (["no-op"], ["read"]):
            lines.append(("import", rc["address"]))
    for name, oc in sorted(plan.get("output_changes", {}).items()):
        if oc["actions"] not in (["no-op"], ["read"]):
            lines.append(("output-" + oc["actions"][0], f"output.{name}"))
    lines.sort(key=lambda x: (x[1], x[0]))
    return [f"{a} {addr}" for a, addr in lines]


if __name__ == "__main__":
    with open(sys.argv[1]) as f:
        out = summarize(json.load(f))
    print("\n".join(out) if out else "no changes")
