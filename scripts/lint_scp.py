#!/usr/bin/env python3
"""Lint rendered SCPs: size limit, deny-only, and parliament's IAM policy checks (unknown actions, bad conditions, typos).

Usage: lint_scp.py <rendered.json | policy.json ...>   (rendered = `terraform output -json policies`)
Exit 1 on any finding at or above MEDIUM, or on a size/deny-only violation.
Parliament checks syntax and action/condition-key names against AWS's published service definitions. It does NOT
evaluate whether a policy behaves as intended: that is scp_sim's job (a model, not AWS); real enforcement is untested by design.
"""
import json, sys

try:
    import parliament
except ImportError as e:  # not only "missing": parliament needs pkg_resources (setuptools<81) and boto3
    sys.exit(f"parliament could not be imported ({e!r}); install parliament and 'setuptools<81' (make tools)")

MAX_BYTES = 5120
SEVERE = {"CRITICAL", "HIGH", "MEDIUM"}
# Parliament rates these LOW, but in an SCP a misspelt action silently denies nothing, so they are always fatal.
ALWAYS_FATAL = {"UNKNOWN_ACTION", "UNKNOWN_PREFIX", "UNKNOWN_CONDITION_KEY", "MALFORMED_JSON", "INVALID_ARN", "UNKNOWN_OPERATOR"}


def load(paths):
    docs = {}
    for p in paths:
        obj = json.load(open(p))
        obj = obj.get("value", obj)
        if "Statement" in obj:
            docs[p] = json.dumps(obj, separators=(",", ":"))
        else:
            docs.update({n: v["content"] for n, v in obj.items()})
    return docs


def main(paths):
    problems = []
    for name, content in load(paths).items():
        if len(content.encode()) > MAX_BYTES:
            problems.append(f"{name}: {len(content.encode())} bytes exceeds {MAX_BYTES}")
        if any(s.get("Effect") != "Deny" for s in json.loads(content)["Statement"]):
            problems.append(f"{name}: non-Deny statement")
        for f in parliament.analyze_policy_string(content).findings:
            parliament.enhance_finding(f)  # severity is empty until enhanced
            # fail closed: an unrecognised severity counts as severe
            if f.issue in ALWAYS_FATAL or f.severity in SEVERE or f.severity not in {"LOW", "INFO"}:
                problems.append(f"{name}: [{f.severity}] {f.issue} {f.detail or ''} {f.location or ''}"[:300])
    for p in problems:
        print("FINDING", p)
    print(f"lint_scp: {len(problems)} finding(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]) if len(sys.argv) > 1 else sys.exit("usage: lint_scp.py FILE..."))
