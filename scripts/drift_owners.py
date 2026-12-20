#!/usr/bin/env python3
"""Route a drifted stack to its owners, using .github/CODEOWNERS (last matching rule wins).

The drift workflow opens ONE issue for all drifted stacks; each stack section names who must look at it:
  * a team stack (live/<env>/<account>/<team>/<stack>) -> the team alone (the CODEOWNERS entry of its path)
  * a platform layer (live/_org, live/shared/**, network, baseline ...) -> platform and security
  * no matching owner -> "unowned": the issue says so and the platform team triages (never a silent skip)

The CODEOWNERS parser is the one in scripts/check_team_stacks.py (imported, not copied), so the checker that guards the
file and this router can never disagree about which rule wins.

Usage: drift_owners.py [--codeowners FILE] [--format md|json|handles] <stack-dir>
Input is validated (a stack path from the workflow matrix is still treated as untrusted text); exit 2 on bad input.
Handles are printed only if they look like a GitHub user or team (`@name` or `@org/team`); e-mail owners are dropped.
"""
import argparse
import importlib.util
import json
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True  # importing by path must not leave a __pycache__ in scripts/

_spec = importlib.util.spec_from_file_location("check_team_stacks", Path(__file__).resolve().parent / "check_team_stacks.py")
cts = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cts)

STACK_RE = re.compile(r"^live/[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*$")
HANDLE_RE = re.compile(r"^@[A-Za-z0-9][A-Za-z0-9_.-]*(?:/[A-Za-z0-9][A-Za-z0-9_.-]*)?$")
PLATFORM_ROLES = ("platform-team", "security-team")


def route(rules, stack):
    """Return (kind, handles) for a stack path. kind is team | platform | unowned."""
    if not STACK_RE.fullmatch(stack) or ".." in stack.split("/") or "." in stack.split("/"):
        raise ValueError(f"not a stack path under live/: {stack!r}")
    handles = [h for h in cts.owners_of(rules, stack) if HANDLE_RE.fullmatch(h)]
    if not handles:
        return "unowned", []
    if any(cts._is(h, r) for h in handles for r in PLATFORM_ROLES):
        return "platform", handles
    return "team", handles


def render(kind, handles, fmt):
    if fmt == "json":
        return json.dumps({"kind": kind, "owners": handles})
    if fmt == "handles":
        return " ".join(handles)
    if kind == "unowned":
        return "Owners: **none found in CODEOWNERS**; the platform team triages this one."
    label = "owning team" if kind == "team" else "platform and security"
    return f"Owners ({label}): " + " ".join(handles)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("stack")
    ap.add_argument("--codeowners", default=".github/CODEOWNERS")
    ap.add_argument("--format", choices=["md", "json", "handles"], default="md")
    a = ap.parse_args(argv)
    co = Path(a.codeowners)
    rules = cts.parse_codeowners(co.read_text()) if co.is_file() else []
    try:
        kind, handles = route(rules, a.stack)
    except ValueError as e:
        print(f"drift_owners: {e}", file=sys.stderr)
        return 2
    print(render(kind, handles, a.format))
    return 0


if __name__ == "__main__":
    sys.exit(main())
