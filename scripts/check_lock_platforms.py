#!/usr/bin/env python3
"""Every committed .terraform.lock.hcl must carry h1 hashes for at least two platforms (macOS for developers, linux_amd64
for CI). A lock with one h1 hash makes `terraform init` reject the plugin cache on the other platform. A local
`terraform init` (or any tool that rewrites the lock) can silently drop the extra hash; fix with:
    terraform providers lock -platform=linux_amd64 -platform=darwin_arm64
Usage: check_lock_platforms.py [root]   (checks tracked-looking files under root, skipping .terraform/ and .tools/)"""
import pathlib
import re
import sys


def problems(root):
    out = []
    for p in sorted(pathlib.Path(root).rglob(".terraform.lock.hcl")):
        if {".terraform", ".tools"} & set(p.parts) or "modules" in p.relative_to(root).parts[:1]:
            continue  # module locks are gitignored scratch files
        for m in re.finditer(r'provider "([^"]+)" \{(.*?)\n\}', p.read_text(), re.S):
            n = len(re.findall(r'"h1:', m.group(2)))
            if n < 2:
                out.append(f"{p}: {m.group(1)} has {n} h1 hash(es), need >= 2 (linux + macOS)")
    return out


if __name__ == "__main__":
    errs = problems(sys.argv[1] if len(sys.argv) > 1 else ".")
    print("\n".join(errs))
    print(f"check_lock_platforms: {len(errs)} error(s)")
    sys.exit(1 if errs else 0)
