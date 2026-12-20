#!/usr/bin/env python3
"""Per-module release rules (ADR 0012): one git tag per catalog module, `<area>-<name>-v<MAJOR>.<MINOR>.<PATCH>`.

  release_module.py check        MODULE=modules/<area>/<name> VERSION=<semver> in the environment (used by release-module.yml).
                                 Prints `tag=<tag>` when the release is allowed, otherwise the reasons and exit 1. Refuses: a module
                                 path that is not modules/<area>/<name>, a version that is not plain semver (no `v`, no pre-release),
                                 a joined name <area>-<name> that another module also produces, a tag that already exists, a version
                                 not greater than the module's latest tag, a missing CHANGELOG.md entry for that version.
  release_module.py changelogs   Repository check (part of `make scripts-test`): every catalog module and eks/cluster has a
                                 well-formed CHANGELOG.md, and every tag a team stack pins has an entry in that module's changelog.

Inputs only come from the environment or the repository, never from a command line that a workflow template could inject into.
The script creates nothing; the workflow creates the tag after the module's tests pass.
"""
import importlib.util
import os
import re
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
SEMVER = r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
SEMVER_RE = re.compile(SEMVER)  # always used with fullmatch: `$` would accept a trailing newline
MODULE_RE = re.compile(r"modules/([a-z0-9]+(?:-[a-z0-9]+)*)/([a-z0-9]+(?:-[a-z0-9]+)*)")  # always used with fullmatch
# Modules that must keep a CHANGELOG.md although teams do not call them (platform-provided, but versioned the same way).
ALSO_VERSIONED = {"eks/cluster"}
ENTRY_RE = re.compile(rf"^## \[({SEMVER})\] - ([0-9]{{4}}-[0-9]{{2}}-[0-9]{{2}})\s*$", re.M)


def semver(v):
    m = SEMVER_RE.fullmatch(v)
    return tuple(int(x) for x in m.groups()) if m else None


def modules_in(root):
    base = Path(root) / "modules"
    return sorted(p.parent.relative_to(root).as_posix() for p in base.glob("*/*/main.tf"))


def tag_prefix(module):
    m = MODULE_RE.fullmatch(module)
    return f"{m.group(1)}-{m.group(2)}" if m else None


def versions_of(tags, prefix):
    out = []
    for t in tags:
        m = re.fullmatch(re.escape(prefix) + r"-v" + SEMVER, t)
        if m:
            out.append(tuple(int(x) for x in m.groups()))
    return out


def changelog_versions(text):
    return [e.group(1) for e in ENTRY_RE.finditer(text)]


def check_release(root, module, version, existing_tags):
    """Returns (tag, errors)."""
    root, errs = Path(root), []
    m = MODULE_RE.fullmatch(module or "")
    if not m:
        return None, [f"module {module!r} must look like modules/<area>/<name> (lower case, digits, hyphens)"]
    if semver(version or "") is None:
        errs.append(f"version {version!r} must be plain semver X.Y.Z (no leading v, no pre-release or build suffix on a tag a team may use)")
    if not (root / module / "main.tf").is_file():
        errs.append(f"{module} is not a module (no main.tf)")
    prefix = tag_prefix(module)
    clash = [o for o in modules_in(root) if o != module and tag_prefix(o) == prefix]
    if clash:
        errs.append(f"the tag name {prefix}-v... is also produced by {clash}; module names must stay unique when joined with a hyphen")
    if errs:
        return None, errs
    tag = f"{prefix}-v{version}"
    if tag in existing_tags:
        errs.append(f"tag {tag} already exists (tags are never moved or reused; release a new version)")
    latest = max(versions_of(existing_tags, prefix), default=None)
    if latest is not None and semver(version) <= latest:
        errs.append(f"version {version} must be greater than the latest released version {'.'.join(map(str, latest))} of {module}")
    cl = root / module / "CHANGELOG.md"
    if not cl.is_file():
        errs.append(f"{module}/CHANGELOG.md is missing")
    elif version not in changelog_versions(cl.read_text()):
        errs.append(f"{module}/CHANGELOG.md has no entry `## [{version}] - YYYY-MM-DD`")
    return (None if errs else tag), errs


def _load_checker(root):
    spec = importlib.util.spec_from_file_location("check_team_stacks", Path(root) / "scripts" / "check_team_stacks.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def changelog_problems(root):
    root, errs = Path(root), []
    cts = _load_checker(root)
    required = sorted(set(cts.CATALOG) | ALSO_VERSIONED)
    for mod in required:
        cl = root / "modules" / mod / "CHANGELOG.md"
        if not (root / "modules" / mod / "main.tf").is_file():
            errs.append(f"modules/{mod}: listed as versioned but does not exist")
        elif not cl.is_file():
            errs.append(f"modules/{mod}/CHANGELOG.md is missing")
    for cl in sorted((root / "modules").glob("*/*/CHANGELOG.md")):
        text, rel = cl.read_text(), cl.relative_to(root).as_posix()
        if not text.startswith("# Changelog"):
            errs.append(f"{rel}: must start with '# Changelog'")
        vs = changelog_versions(text)
        if not vs:
            errs.append(f"{rel}: has no `## [X.Y.Z] - YYYY-MM-DD` entry")
        elif [semver(v) for v in vs] != sorted((semver(v) for v in vs), reverse=True) or len(set(vs)) != len(vs):
            errs.append(f"{rel}: entries must be unique and newest first")
    # every tag a team stack pins must be documented in that module's changelog
    for tf in sorted((root / "live").glob("*/*/*/*/*.tf")):
        for m in re.finditer(r'source\s*=\s*"([^"]+)"', tf.read_text()):
            sm = cts.SOURCE_RE.fullmatch(m.group(1))
            if not sm:
                continue
            area, name, ref = sm.groups()
            version = ref.rsplit("-v", 1)[1]
            cl = root / "modules" / area / name / "CHANGELOG.md"
            if not cl.is_file() or version not in changelog_versions(cl.read_text()):
                errs.append(f"{tf.relative_to(root).as_posix()}: pins {ref} but modules/{area}/{name}/CHANGELOG.md has no entry for {version}")
    return errs


def main(argv):
    if len(argv) != 2 or argv[1] not in ("check", "changelogs"):
        print(__doc__)
        return 2
    if argv[1] == "changelogs":
        errs = changelog_problems(ROOT)
        print("\n".join(errs))
        print(f"release_module changelogs: {len(errs)} error(s)")
        return 1 if errs else 0
    tags = subprocess.run(["git", "-C", str(ROOT), "tag", "--list"], capture_output=True, text=True, check=True).stdout.split()
    tag, errs = check_release(ROOT, os.environ.get("MODULE", ""), os.environ.get("VERSION", ""), set(tags))
    if errs:
        print("\n".join(f"REFUSED: {e}" for e in errs))
        return 1
    print(f"tag={tag}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
