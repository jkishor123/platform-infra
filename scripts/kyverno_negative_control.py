#!/usr/bin/env python3
"""Negative control for `kyverno test` (make gitops-kyverno): flip every expected result and require the run to FAIL.

Why: `kyverno test` reports a policy that did not match a resource at all (for example a wrong match condition) as a pass, so a
green run alone does not prove the policies evaluate anything. With every expectation inverted a real policy set must fail.
Usage: kyverno_negative_control.py <kyverno-binary> <policy-dir> <tests-dir>   exit 0 when the flipped run fails (as it must).
"""
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def flip(text):
    return re.sub(r"result: (pass|fail)", lambda m: "result: " + ("fail" if m.group(1) == "pass" else "pass"), text)


def main(kyverno, policies, tests):
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        shutil.copytree(policies, root / "policies")
        shutil.copytree(tests, root / "tests")
        f = root / "tests" / "kyverno-test.yaml"
        f.write_text(flip(f.read_text()))
        r = subprocess.run([kyverno, "test", str(root / "tests")], capture_output=True, text=True)
    if r.returncode == 0:
        print("negative control FAILED: kyverno accepted flipped expectations (a policy matches nothing?)")
        return 1
    print("negative control ok (flipped expectations fail)")
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:4]))
