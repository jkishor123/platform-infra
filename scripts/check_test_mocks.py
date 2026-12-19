#!/usr/bin/env python3
"""Safety guard: a `terraform test` must never fall back to the real AWS provider.

For every directory that has *.tftest.hcl files, collect the aws provider aliases that its code (or the modules it calls) needs, and require that
every test file either uses `mock_provider "aws"` for the default and each alias, or configures dummy-credential `provider "aws"` blocks for them.
An un-mocked alias uses the default credential chain: once this reached a real account (Phase 3d).
"""
import re, sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
errors = []
for tests_dir in sorted(root.glob("**/tests")):
    if ".terraform" in tests_dir.parts or ".tools" in tests_dir.parts:
        continue
    test_files = list(tests_dir.glob("*.tftest.hcl"))
    if not test_files:
        continue
    cfg = tests_dir.parent
    aliases = set()
    for tf in cfg.glob("*.tf"):
        txt = tf.read_text()
        aliases |= set(re.findall(r'provider\s+"aws"\s*\{[^}]*?alias\s*=\s*"([^"]+)"', txt, flags=re.S))
        for block in re.findall(r"configuration_aliases\s*=\s*\[([^\]]*)\]", txt):
            aliases |= set(re.findall(r"aws\.([A-Za-z0-9_]+)", block))
    alltxt = "\n".join(f.read_text() for f in cfg.glob("*.tf"))
    needs_aws = bool(re.search(r'(resource|data)\s+"aws_', alltxt)) or bool(aliases) or bool(re.search(r'provider\s+"aws"', alltxt)) or (
        bool(re.search(r'^\s*module\s+"', alltxt, flags=re.M)) and "hashicorp/aws" in alltxt)
    if not needs_aws:
        continue
    for tf in test_files:
        txt = tf.read_text()
        header = re.findall(r'mock_provider\s+"aws"\s*\{\s*alias\s*=\s*"([^"]+)"', txt)
        real_dummy = re.findall(r'provider\s+"aws"\s*\{[^}]*?alias\s*=\s*"([^"]+)"[^}]*?access_key\s*=\s*"test"', txt, flags=re.S)
        have = set(header) | set(real_dummy)
        has_default = bool(re.search(r'mock_provider\s+"aws"\s*\{(?!\s*alias)', txt)) or bool(re.search(r'provider\s+"aws"\s*\{[^}]*?access_key\s*=\s*"test"', txt, flags=re.S))
        if not has_default and (re.search(r"^(run)\s", txt, flags=re.M)):
            errors.append(f"{tf}: no mocked/dummy default aws provider")
        missing = aliases - have
        if missing:
            errors.append(f"{tf}: provider alias(es) {sorted(missing)} are not mocked: they would use real credentials")
for e in errors:
    print("FAIL", e)
print(f"check_test_mocks: {len(errors)} error(s)")
sys.exit(1 if errors else 0)
