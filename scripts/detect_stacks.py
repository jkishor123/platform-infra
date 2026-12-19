#!/usr/bin/env python3
"""Map changed files to Terraform stacks (directories under live/ that contain versions.tf).

Usage: detect_stacks.py [--root DIR] [--all] [--allow-placeholder] < changed_files.txt   -> JSON list on stdout
Rules (fail toward running more, never less):
  * a file inside a stack dir            -> that stack
  * a file inside modules/<m>/           -> every stack using module <m>, directly or via another module
  * CI/pipeline/tooling files            -> all stacks
  * docs, ADRs and other files           -> nothing
Each stack needs ci.json: {"account_id": "<12 digits>", "region": "<aws region>"}; the placeholder account id is refused
unless --allow-placeholder (tests/emulator), so workflows fail closed until real ids are set.
Environment is derived from the path: live/_org -> org, live/shared/** -> tooling, live/non-prod/** -> nonprod, live/prod/** -> prod.
ci.json may set "ci": "skip" for stacks that do not use an AWS role (GitHub settings): they are left out of the matrix.
ci.json may set "apply": "manual" for stacks CI must only plan (state buckets, CI roles): changes are applied by a human via break-glass.
Callers must produce the changed-file list with `git diff --name-only --no-renames` (a rename must list the old path too).
"""
import argparse, json, re, sys
from pathlib import Path

PLACEHOLDER = "000000000000"
GLOBAL_PREFIXES = (".github/", "scripts/", "Makefile", ".tflint.hcl", ".terraform-version")
SKIP_ALLOWLIST = {"live/shared/github"}
ENV_ORDER = {"org": 0, "tooling": 1, "nonprod": 2, "prod": 3}


def env_of(stack: str) -> str:
    parts = Path(stack).parts
    if parts[:2] == ("live", "_org"):
        return "org"
    if parts[:2] == ("live", "shared"):
        return "tooling"
    if parts[:2] == ("live", "non-prod"):
        return "nonprod"
    if parts[:2] == ("live", "prod"):
        return "prod"
    raise SystemExit(f"cannot derive environment for stack {stack}: live/ layout is _org, shared, non-prod, prod")


def find_stacks(root: Path):
    # A stack is any directory under live/ with versions.tf OR ci.json (so a missing versions.tf cannot hide a stack).
    found = {p.parent for p in (root / "live").rglob("versions.tf")} | {p.parent for p in (root / "live").rglob("ci.json")}
    return sorted(str(d.relative_to(root)) for d in found)


def module_sources(dir_: Path):
    """Module dirs (relative to root) referenced by *.tf files in dir_, resolved from relative `source` paths."""
    found = set()
    for tf in dir_.glob("*.tf"):
        for m in re.finditer(r'source\s*=\s*"(\.\.?/[^"]+)"', tf.read_text()):
            found.add((dir_ / m.group(1)).resolve())
    return found


def affected(root: Path, changed, stacks):
    root = root.resolve()
    if any(c.startswith(GLOBAL_PREFIXES) for c in changed):
        return set(stacks)
    hit = set()
    changed_modules = set()
    for c in changed:
        for s in stacks:
            if c == s or c.startswith(s + "/"):
                hit.add(s)
        if c.startswith("modules/"):
            changed_modules.add((root / "/".join(c.split("/")[:-1])).resolve() if "/" in c else None)
    # module dir may be nested (modules/org/ou/main.tf): treat any parent-in-modules match
    def uses(dir_: Path, targets, seen=None):
        seen = seen or set()
        for src in module_sources(dir_):
            if src in seen:
                continue
            seen.add(src)
            if any(src == t or t in src.parents or src in t.parents for t in targets if t):
                return True
            if src.is_dir() and uses(src, targets, seen):
                return True
        return False
    if changed_modules:
        for s in stacks:
            if uses(root / s, changed_modules):
                hit.add(s)
    return hit


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=".")
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--allow-placeholder", action="store_true")
    a = ap.parse_args()
    root = Path(a.root)
    stacks = find_stacks(root)
    changed = [l.strip() for l in sys.stdin.read().splitlines() if l.strip()]
    chosen = set(stacks) if a.all else affected(root, changed, stacks)
    out = []
    for s in chosen:
        meta_path = root / s / "ci.json"
        if not meta_path.exists():
            raise SystemExit(f"{s}: missing ci.json (account_id, region)")
        meta = json.loads(meta_path.read_text())
        if meta.get("ci") == "skip":
            # An escape hatch must not become a way to hide a stack: allowlisted paths only, and never a stack that declares an AWS provider.
            if s not in SKIP_ALLOWLIST:
                raise SystemExit(f"{s}: ci=skip is only allowed for {sorted(SKIP_ALLOWLIST)}")
            if any(re.search(r'provider\s+"aws"', f.read_text()) for f in (root / s).glob("*.tf")):
                raise SystemExit(f"{s}: ci=skip is not allowed for a stack that uses the aws provider")
            # e.g. live/shared/github: needs GitHub credentials, not an AWS role, so CI cannot plan it. A human applies it.
            print(f"note: {s} is excluded from CI (ci.json ci=skip)", file=sys.stderr)
            continue
        acct = str(meta.get("account_id", ""))
        if not re.fullmatch(r"[0-9]{12}", acct):
            raise SystemExit(f"{s}: ci.json account_id must be 12 digits")
        if acct == PLACEHOLDER and not a.allow_placeholder:
            raise SystemExit(f"{s}: ci.json still has the placeholder account id; set the real account id first")
        if not re.fullmatch(r"[a-z]{2}-[a-z]+-[0-9]", str(meta.get("region", ""))):
            raise SystemExit(f"{s}: ci.json region invalid")
        apply_mode = meta.get("apply", "ci")
        if apply_mode not in ("ci", "manual"):
            raise SystemExit(f"{s}: ci.json apply must be 'ci' or 'manual'")
        out.append({"path": s, "env": env_of(s), "account_id": acct, "region": meta["region"], "apply": apply_mode})
    out.sort(key=lambda o: (ENV_ORDER[o["env"]], o["path"]))
    json.dump(out, sys.stdout)
    print()


if __name__ == "__main__":
    main()
