#!/usr/bin/env python3
"""A small MODEL of SCP deny evaluation, for logic tests. It is not AWS.

Supports exactly what our SCPs use: Effect Deny; Action/NotAction; Resource/NotResource; Condition operators
StringEquals, StringNotEquals, StringLike, StringNotLike, ArnLike, ArnNotLike, Bool. Anything else raises, so an
unsupported construct can never pass silently. (The effective-permission model assumes FullAWSAccess is attached, i.e.
an action is allowed unless some attached SCP statement denies it.)

Semantics modelled: multiple operators and keys are ANDed; multiple values of one key are ORed for positive operators;
for negated operators the condition holds only if NO value matches, and a missing key makes a negated operator true.
Action names compare case-insensitively; everything else case-sensitively.
"""
import json, re

POSITIVE = {"StringEquals", "StringLike", "ArnLike", "Bool"}
NEGATED = {"StringNotEquals", "StringNotLike", "ArnNotLike"}
WILDCARD = {"StringLike", "StringNotLike", "ArnLike", "ArnNotLike"}


def _glob(pattern: str, value: str, ci=False) -> bool:
    rx = "^" + re.escape(pattern).replace(r"\*", ".*").replace(r"\?", ".") + "$"
    return re.match(rx, value, re.I if ci else 0) is not None


def _as_list(x):
    return x if isinstance(x, list) else [x]


def _match_one(op, pattern, value):
    if op == "Bool":
        return str(pattern).lower() == str(value).lower()
    if op in WILDCARD:
        return _glob(str(pattern), str(value))
    return str(pattern) == str(value)  # StringEquals / StringNotEquals


def _condition_holds(cond: dict, ctx: dict) -> bool:
    for op, keys in cond.items():
        if op not in POSITIVE | NEGATED:
            raise NotImplementedError(f"scp_sim does not model condition operator {op}")
        for key, wanted in keys.items():
            present = key in ctx
            if op in POSITIVE:
                if not present or not any(_match_one(op, w, v) for w in _as_list(wanted) for v in _as_list(ctx[key])):
                    return False
            else:
                base = {"StringNotEquals": "StringEquals", "StringNotLike": "StringLike", "ArnNotLike": "ArnLike"}[op]
                if present and any(_match_one(base, w, v) for w in _as_list(wanted) for v in _as_list(ctx[key])):
                    return False
    return True


def _action_applies(stmt, action):
    if "Action" in stmt:
        return any(_glob(p, action, ci=True) for p in _as_list(stmt["Action"]))
    if "NotAction" in stmt:
        return not any(_glob(p, action, ci=True) for p in _as_list(stmt["NotAction"]))
    raise ValueError("statement without Action/NotAction")


def _resource_applies(stmt, resource):
    if "Resource" in stmt:
        return any(_glob(p, resource) for p in _as_list(stmt["Resource"]))
    if "NotResource" in stmt:
        return not any(_glob(p, resource) for p in _as_list(stmt["NotResource"]))
    raise ValueError("statement without Resource/NotResource")


def evaluate(policies, action, resource="*", context=None):
    """policies: {name: policy-document-dict}. Returns (denied: bool, by: 'policy:Sid' | None)."""
    ctx = context or {}
    for name, doc in policies.items():
        for stmt in doc["Statement"]:
            if stmt["Effect"] != "Deny":
                raise NotImplementedError("scp_sim models deny-list SCPs only")
            if _action_applies(stmt, action) and _resource_applies(stmt, resource) and _condition_holds(stmt.get("Condition", {}), ctx):
                return True, f"{name}:{stmt.get('Sid', '?')}"
    return False, None


def load_rendered(path_or_obj):
    """terraform output -json policies  ->  {name: {'scope': ..., 'doc': dict}}"""
    obj = path_or_obj if isinstance(path_or_obj, dict) else json.load(open(path_or_obj))
    obj = obj.get("value", obj)
    return {n: {"scope": p["scope"], "doc": json.loads(p["content"])} for n, p in obj.items()}
