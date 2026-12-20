#!/usr/bin/env python3
"""Turn the AppProject roles of gitops/platform/projects/*.yaml into an Argo CD RBAC policy (ADR 0020), so the real `argocd` CLI can evaluate it
offline: `argocd admin settings rbac can <group> <action> applications <project>/<app> --policy-file <file>`.

Argo CD binds a group to a project role through `roles[].groups` and checks the role's `p, proj:<project>:<role>, ...` lines. The CLI's
policy file has no AppProject, so this script writes the same facts as a casbin policy: the `p` lines as they are, and
`g, <group>, proj:<project>:<role>` for every group of every role. It does NOT model the OIDC `groups` claim (SSO is not set up locally).

Usage: argocd_rbac_policy.py [projects-dir]   (prints the policy.csv text; exit 2 when a role line is malformed)
"""
import sys
from pathlib import Path

sys.dont_write_bytecode = True
import yaml


def policy(projects_dir):
    lines = []
    for f in sorted(Path(projects_dir).glob("*.yaml")):
        for d in yaml.safe_load_all(f.read_text()):
            if not isinstance(d, dict) or d.get("kind") != "AppProject":
                continue
            name = d["metadata"]["name"]
            for role in (d.get("spec") or {}).get("roles") or []:
                subject = f"proj:{name}:{role['name']}"
                for p in role.get("policies") or []:
                    fields = [x.strip() for x in p.split(",")]
                    if len(fields) != 6 or fields[0] != "p" or fields[1] != subject:
                        raise ValueError(f"{f}: role line {p!r} is not 'p, {subject}, <resource>, <action>, <object>, <effect>'")
                    lines.append(", ".join(fields))
                for g in role.get("groups") or []:
                    lines.append(f"g, {g}, {subject}")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    try:
        sys.stdout.write(policy(sys.argv[1] if len(sys.argv) > 1 else "gitops/platform/projects"))
    except ValueError as e:
        print(e, file=sys.stderr)
        sys.exit(2)
