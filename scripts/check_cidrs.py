#!/usr/bin/env python3
"""Validate network/cidr-registry.json: every VPC is a /16 in its environment's range, nothing overlaps, names are real accounts."""
import ipaddress, json, re, sys
from pathlib import Path

RANGES = {"prod": (0, 15), "non-prod": (16, 63)}  # second octet; 64+ is reserved


ENV_OF_ACCOUNT = {"prod": "prod", "staging": "non-prod", "sandbox": "non-prod", "test": "non-prod"}


def load_registry(text: str) -> dict:
    """json.loads, but a duplicate key (which would silently hide an entry) is an error."""
    def no_dupes(pairs):
        keys = [k for k, _ in pairs]
        dup = {k for k in keys if keys.count(k) > 1}
        if dup:
            raise ValueError(f"duplicate key(s) in registry: {sorted(dup)}")
        return dict(pairs)
    return json.loads(text, object_pairs_hook=no_dupes)


def validate(registry: dict, account_names=None):
    errors, seen = [], []
    vpcs = registry.get("vpcs", {})
    if not vpcs:
        errors.append("registry has no vpcs")
    for name, v in vpcs.items():
        try:
            net = ipaddress.ip_network(v["cidr"], strict=True)
        except (ValueError, KeyError) as e:
            errors.append(f"{name}: invalid cidr ({e})")
            continue
        env = v.get("env")
        if net.prefixlen != 16:
            errors.append(f"{name}: {net} is not a /16")
        if not net.subnet_of(ipaddress.ip_network("10.0.0.0/8")):
            errors.append(f"{name}: {net} is outside 10.0.0.0/8")
        if env not in RANGES:
            errors.append(f"{name}: env must be one of {sorted(RANGES)}, got {env!r}")
        else:
            lo, hi = RANGES[env]
            octet = int(str(net.network_address).split(".")[1])
            if not lo <= octet <= hi:
                errors.append(f"{name}: {net} is outside the {env} range 10.{lo}-{hi}.x.x")
        for other, onet in seen:
            if net.overlaps(onet):
                errors.append(f"{name}: {net} overlaps {other} ({onet})")
        seen.append((name, net))
        if account_names is not None:
            if name not in account_names:
                errors.append(f"{name}: no account with this name in live/_org/accounts.auto.tfvars")
            elif ENV_OF_ACCOUNT.get(account_names[name]) != env:
                errors.append(f"{name}: registry env {env!r} does not match the account's environment {account_names[name]!r}")
    return errors


def account_names(root: Path):
    """name -> environment, parsed from live/_org/accounts.auto.tfvars. Fails loudly if nothing parses."""
    text = (root / "live/_org/accounts.auto.tfvars").read_text()
    out = {}
    for m in re.finditer(r"^[ \t]+([a-z][a-z0-9-]*)[ \t]*=[ \t]*\{(.*?)^[ \t]*\}", text, re.M | re.S):
        env = re.search(r'environment\s*=\s*"([a-z-]+)"', m.group(2))
        if env:
            out[m.group(1)] = env.group(1)
    if not out:
        raise SystemExit("check_cidrs: could not parse any account from accounts.auto.tfvars")
    return out


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    try:
        reg = load_registry((root / "network/cidr-registry.json").read_text())
    except ValueError as e:
        print("ERROR", e); sys.exit(1)
    errs = validate(reg, account_names(root))
    for e in errs:
        print("ERROR", e)
    print(f"check_cidrs: {len(errs)} error(s)")
    sys.exit(1 if errs else 0)
