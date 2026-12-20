#!/usr/bin/env python3
"""Guard against silently removing organization service principals / policy types (ADR 0007, live/_org).

`aws_organizations_organization` OWNS aws_service_access_principals and enabled_policy_types: a value missing from the
configuration is switched OFF in AWS on the next apply (CloudTrail/Config/GuardDuty/Security Hub/Identity Center/RAM stop
working organization-wide). Terraform shows that as a one-line list change that reviewers miss.

Checks (all static, no AWS):
  1. each of the three variables' `default` in live/_org/variables.tf contains every entry of the committed allowlist
     (scripts/org-principals.allowlist.json); removals fail, additions only print a notice;
  2. live/_org/main.tf still wires the organization from var.service_access_principals / var.enabled_policy_types (a
     hard-coded literal would bypass check 1), and delegation.tf from var.org_delegated_principals;
  3. no tfvars file under live/_org, and nothing in .github/ or the CI scripts, overrides those variables (an override
     would bypass the defaults). local/run-org.sh narrows them for the emulator on purpose and is not scanned;
  4. every principal the code itself depends on (contains(var.service_access_principals, "x") in live/_org/*.tf) is in the allowlist.
Limits: it reads defaults, not a plan, so a removal done by an override outside the repo (a -var on a laptop) is not seen; the
plan summary in CI is the second line of defence. Usage: check_org_principals.py [repo_root]"""
import json
import pathlib
import re
import sys

VARS = ("service_access_principals", "enabled_policy_types", "org_delegated_principals")
WIRING = {"main.tf": ("service_access_principals", "enabled_policy_types"), "delegation.tf": ("org_delegated_principals",)}


def strip_comments(text):
    """Remove #, // and /* */ comments but keep string literals intact (a decoy block inside a comment must not be read)."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1]); i = j + 1
        elif c == "#" or text.startswith("//", i):
            j = text.find("\n", i); i = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2); i = n if j < 0 else j + 2
        else:
            out.append(c); i += 1
    return "".join(out)


def default_list(text, name):
    """Entries of `default = [ ... ]` of variable `name` (None if the variable or a list default is missing)."""
    text = strip_comments(text)
    found = list(re.finditer(r'^variable\s+"%s"\s*\{' % re.escape(name), text, re.M))
    if len(found) != 1:  # none, or a second definition that could shadow the real one
        return None
    m = found[0]
    # the variable block ends at the first closing brace at column 0
    block = text[m.end():].split("\n}", 1)[0]
    d = re.search(r'\bdefault\s*=\s*\[(.*?)\]', block, re.S)
    if not d:
        return None
    return re.findall(r'"([^"]+)"', d.group(1))


def problems(root, allowlist=None):
    root = pathlib.Path(root)
    org = root / "live" / "_org"
    allow = json.loads((allowlist or root / "scripts" / "org-principals.allowlist.json").read_text())
    errs, notes = [], []
    vtext = (org / "variables.tf").read_text()
    for name in VARS:
        have = default_list(vtext, name)
        if have is None:
            errs.append(f"live/_org/variables.tf: variable {name} has no list default (the guard cannot read it)")
            continue
        for want in allow.get(name, []):
            if want not in have:
                errs.append(f"live/_org/variables.tf: {name} no longer contains {want!r}: applying would switch it OFF organization-wide. "
                            f"Restore it, or remove it from scripts/org-principals.allowlist.json in a CODEOWNERS-reviewed change")
        for extra in have:
            if extra not in allow.get(name, []):
                notes.append(f"notice: {name} contains {extra!r} which the allowlist does not protect yet")
    for fname, names in WIRING.items():
        text = strip_comments((org / fname).read_text())
        for n in names:
            if not re.search(r'=\s*(toset\()?var\.%s\b' % n, text):
                errs.append(f"live/_org/{fname}: {n} is no longer taken from var.{n} (a literal would bypass the guard)")
    for p in sorted(org.rglob("*.tf")) + sorted(org.rglob("*.tf.json")):
        if p.name == "override.tf" or p.name.endswith("_override.tf") or p.name.endswith("_override.tf.json") or p.name == "override.tf.json" or p.suffix == ".json":
            errs.append(f"{p.relative_to(root)}: override files merge over variable defaults and bypass the guard; not allowed in live/_org")
    for p in sorted(org.rglob("*.tfvars")) + sorted(org.rglob("*.tfvars.json")):
        if {".terraform"} & set(p.parts):
            continue
        for n in VARS:
            if re.search(r'\b%s\b' % n, p.read_text()):
                errs.append(f"{p.relative_to(root)}: overrides {n}; set the default in variables.tf instead so the guard can read it")
    for base in (root / ".github", root / "scripts", root / "Makefile"):
        for p in sorted(base.rglob("*")) if base.is_dir() else [base]:
            if not p.is_file() or p.suffix in (".pyc", ".json") or "tests" in p.relative_to(root).parts or p.name == "check_org_principals.py":
                continue
            try:
                t = p.read_text()
            except UnicodeDecodeError:
                continue
            for n in VARS:
                if re.search(r'TF_VAR_%s\b|-var[ =]+"?%s\b' % (n, n), t) or re.search(r'TF_CLI_ARGS\w*\s*[:=]|-var-file', t):
                    errs.append(f"{p.relative_to(root)}: sets {n} outside live/_org/variables.tf")
    used = set()
    for p in org.glob("*.tf"):
        used |= set(re.findall(r'contains\(\s*var\.service_access_principals\s*,\s*"([^"]+)"', p.read_text()))
        for lst in re.findall(r'for\s+\w+\s+in\s+\[([^\]]*)\]\s*:\s*contains\(\s*var\.service_access_principals', p.read_text()):
            used |= set(re.findall(r'"([^"]+)"', lst))
    for u in sorted(used):
        if u not in allow.get("service_access_principals", []):
            errs.append(f"live/_org: code depends on {u!r} (contains(var.service_access_principals, ...)) but the allowlist does not protect it")
    return errs, notes


if __name__ == "__main__":
    root = sys.argv[1] if len(sys.argv) > 1 else "."
    errs, notes = problems(root)
    print("\n".join(notes + errs))
    print(f"check_org_principals: {len(errs)} error(s)")
    sys.exit(1 if errs else 0)
