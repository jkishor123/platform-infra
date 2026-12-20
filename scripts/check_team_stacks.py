#!/usr/bin/env python3
"""Team-stack policy (ADR 0014): what a team may put in live/<env>/<account>/<team>/<stack>/.

Allowed in a team stack: `module` blocks that call a catalog module by git tag, plus `variable`, `output` and `locals`.
Everything else is refused: `resource`, `data`, `provider`, `terraform`, `import`/`moved`/`check`..., provisioners, relative or
foreign module sources, branch refs, override files, JSON configs, local-file functions. The one exception is the platform-owned
`_platform.tf` (terraform + provider with default_tags), which must equal scripts/templates/team-platform.tf.tmpl except for
region, team and owner. Every team path must also have a CODEOWNERS entry owned by the team, with `ci.json` and `_platform.tf`
still owned by platform and security.

LIMIT: this reads code. It does not evaluate expressions or read plans, so it cannot see what a module will create for a given
input; it relies on the catalog modules being safe (module tests, review of modules/) and on the plan role being read-only.

Usage: check_team_stacks.py [root]      exit 1 on any problem.
"""
import json
import re
import sys
from pathlib import Path

REPO_URL = "git::https://github.com/jkishor123/platform-infra.git"
# area/name pairs a team may call. Adding one is a reviewed change to this file (CODEOWNERS: platform + security).
# eks/cluster is deliberately NOT here: a cluster is platform-provided (ADR 0015), teams get namespaces and roles on it, not clusters.
CATALOG = {"storage/s3-bucket", "messaging/sqs-queue", "database/rds-postgres", "iam/service-role"}
# Catalog modules that create IAM roles. Their module blocks must sit in `iam.tf`, which CODEOWNERS gives to platform and security
# (a team approves its own main.tf, but never a new role), and they must carry the account's permissions boundary as a literal.
IAM_MODULES = {"iam/service-role"}
IAM_FILE = "iam.tf"
BOUNDARY_NAME = "tf-apply-boundary"
# Arguments of a catalog module a team may not set at all (the module's own default is the platform rule).
FORBIDDEN_ARGS = {"iam/service-role": {"path_root"}}
# Platform layers that may sit directly under an account (live/<env>/<account>/<layer>); everything else there must be a team folder.
PLATFORM_LAYERS = {"network", "baseline", "alerts"}
RESERVED_TEAMS = {
    "network", "baseline", "tooling", "security", "log-archive", "access", "shared", "org", "platform", "admin", "root", "github",
    "state", "audit", "alerts", "monitoring", "finops", "iam", "identity-center", "modules", "live", "prod", "non-prod", "sandbox",
    "staging", "test", "prod-core", "aws", "ssm", "default", "tests", "docs", "scripts", "local",
}
TEAM_RE = re.compile(r"^[a-z][a-z0-9-]{1,28}[a-z0-9]$")
OWNER_RE = re.compile(r"^[a-z0-9][a-z0-9@._-]{1,62}$")
REGION_RE = re.compile(r"^[a-z]{2}-[a-z]+-[0-9]$")
SEMVER = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
SOURCE_RE = re.compile(re.escape(REPO_URL) + r"//modules/([a-z0-9-]+)/([a-z0-9-]+)\?ref=([a-z0-9-]+-v" + SEMVER + r")$")
ALLOWED_BLOCKS = {"module", "variable", "output", "locals"}
FORBIDDEN_IDS = {"provisioner", "connection"}
FORBIDDEN_STRINGS = {"local-exec", "remote-exec", "terraform_data", "null_resource"}
FORBIDDEN_FUNCS = {"file", "templatefile", "filebase64", "fileexists", "fileset", "abspath", "pathexpand", "filemd5", "filesha1", "filesha256", "filesha512", "filebase64sha256", "filebase64sha512"}
ALLOWED_FILES = {"ci.json", ".terraform.lock.hcl", "README.md", ".DS_Store"}
ENV_OF_ACCOUNT = {"sandbox": "sandbox", "staging": "staging", "test": "test"}
PLATFORM_TMPL = Path(__file__).resolve().parent / "templates" / "team-platform.tf.tmpl"
PLATFORM_FILE = "_platform.tf"


# ---------------------------------------------------------------- minimal HCL tokenizer (enough to read block structure)
class HclError(Exception):
    pass


def _skip_interp(t, i):
    depth = 1
    while i < len(t):
        c = t[i]
        if t.startswith("<<", i):
            # A heredoc inside ${ } hides quotes and braces from this tokenizer (review checkpoint 2, H1): fail closed.
            raise HclError("heredocs inside ${ } are not allowed in a team stack")
        if c == "#" or t.startswith("//", i) or t.startswith("/*", i):
            # A quote inside a comment would desync this tokenizer from Terraform's parser (and hide blocks), so fail closed.
            raise HclError("comments inside ${ } are not allowed in a team stack")
        if c == '"':
            _, _, i = _read_string(t, i + 1)
            continue
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    raise HclError("unterminated ${ } interpolation")


def _read_string(t, i):
    buf, templated = [], False
    while i < len(t):
        c = t[i]
        if c == "\\":
            buf.append(t[i:i + 2]); i += 2
        elif c == '"':
            return "".join(buf), templated, i + 1
        elif t.startswith("$${", i) or t.startswith("%%{", i):
            buf.append(t[i:i + 3]); i += 3
        elif t.startswith("${", i) or t.startswith("%{", i):
            templated = True; buf.append("${}"); i = _skip_interp(t, i + 2)
        else:
            buf.append(c); i += 1
    raise HclError("unterminated string")


def tokenize(t):
    """Tokens: ("id", name), ("str", value, templated), ("num", text), ("p", char)."""
    toks, i, n = [], 0, len(t)
    while i < n:
        c = t[i]
        if c in " \t\r\n":
            i += 1
        elif c == "#" or t.startswith("//", i):
            j = t.find("\n", i); i = n if j < 0 else j + 1
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2)
            if j < 0:
                raise HclError("unterminated /* comment")
            i = j + 2
        elif c == '"':
            v, templated, i = _read_string(t, i + 1); toks.append(("str", v, templated))
        elif t.startswith("<<", i):
            m = re.match(r"<<-?([A-Za-z_][A-Za-z0-9_]*)[ \t]*\r?\n", t[i:])
            if not m:
                raise HclError("bad heredoc")
            tag = m.group(1); i += m.end(); lines = []
            while True:
                j = t.find("\n", i)
                line = t[i:] if j < 0 else t[i:j]
                i = n if j < 0 else j + 1
                if line.strip() == tag:
                    break
                lines.append(line)
                if j < 0:
                    raise HclError("unterminated heredoc")
            body = "\n".join(lines)
            toks.append(("str", body, "${" in body or "%{" in body))
        elif c.isalpha() or c == "_":
            m = re.match(r"[A-Za-z_][A-Za-z0-9_-]*", t[i:])
            if not m:
                raise HclError(f"non-ASCII identifier {c!r}")
            toks.append(("id", m.group(0))); i += m.end()
        elif c.isdigit():
            m = re.match(r"[0-9][0-9A-Za-z_.]*", t[i:]); toks.append(("num", m.group(0))); i += m.end()
        else:
            toks.append(("p", c)); i += 1
    return toks


def blocks_of(text):
    """Top-level blocks as (type, labels, body_tokens). Anything else at top level raises HclError."""
    toks, i, out = tokenize(text), 0, []
    while i < len(toks):
        if toks[i][0] != "id":
            raise HclError(f"unexpected {toks[i][1]!r} at top level")
        btype, labels = toks[i][1], []
        i += 1
        while i < len(toks) and toks[i][0] in ("str", "id"):
            labels.append(toks[i][1]); i += 1
        if i >= len(toks) or toks[i] != ("p", "{"):
            raise HclError(f"{btype}: expected '{{' (top-level attributes are not allowed)")
        depth, j = 1, i + 1
        while j < len(toks) and depth:
            if toks[j] == ("p", "{"):
                depth += 1
            elif toks[j] == ("p", "}"):
                depth -= 1
            j += 1
        if depth:
            raise HclError(f"{btype}: unbalanced braces")
        out.append((btype, labels, toks[i + 1:j - 1])); i = j
    return out


def attrs_of(body):
    """Depth-0 attributes of a block body: name -> literal string value, or None when the value is not a plain literal."""
    out, depth = {}, 0
    for k, tok in enumerate(body):
        if tok[0] == "p" and tok[1] in "{[(":
            depth += 1
        elif tok[0] == "p" and tok[1] in "}])":
            depth -= 1
        elif depth == 0 and tok[0] == "id" and k + 1 < len(body) and body[k + 1] == ("p", "=") and not (k + 2 < len(body) and body[k + 2][0] == "p" and body[k + 2][1] in "=>"):
            v = body[k + 2] if k + 2 < len(body) else None
            after = body[k + 3] if k + 3 < len(body) else None
            literal = v is not None and v[0] == "str" and not v[2] and "\\" not in v[1] and (after is None or after[0] == "id")
            out[tok[1]] = v[1] if literal else None
    return out


# ---------------------------------------------------------------- CODEOWNERS
def _glob_re(pattern):
    anchored = pattern.startswith("/") or ("/" in pattern.rstrip("/") and not pattern.startswith("**/"))
    is_dir = pattern.endswith("/")
    p = pattern.strip("/") if is_dir else pattern.lstrip("/")
    rx, i = "", 0
    while i < len(p):
        if p.startswith("**/", i):
            rx += "(?:.*/)?"; i += 3
        elif p.startswith("**", i):
            rx += ".*"; i += 2
        elif p[i] == "*":
            rx += "[^/]*"; i += 1
        elif p[i] == "?":
            rx += "[^/]"; i += 1
        else:
            rx += re.escape(p[i]); i += 1
    return re.compile(("^" if anchored else "(?:^|.*/)") + rx + "(?:/.*)?$")


def parse_codeowners(text):
    rules = []
    for line in text.splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            pat, *owners = line.split()
            rules.append((_glob_re(pat), owners))
    return rules


def owners_of(rules, path):
    got = []
    for rx, owners in rules:  # last matching rule wins
        if rx.match(path):
            got = owners
    return got


def _is(handle, role):
    return handle.rsplit("/", 1)[-1] == role


# ---------------------------------------------------------------- checks
def check_platform_file(path, team, region):
    errs = []
    if not path.is_file():
        return [f"{path.parent}: missing {PLATFORM_FILE} (copy scripts/templates/team-platform.tf.tmpl with region, team, owner filled in)"], None
    parts = re.split(r"(@@(?:REGION|TEAM|OWNER)@@)", PLATFORM_TMPL.read_text())
    rx = "".join(
        {"@@REGION@@": "(?P<region>[a-z]{2}-[a-z]+-[0-9])", "@@TEAM@@": "(?P<team>[a-z0-9-]+)", "@@OWNER@@": "(?P<owner>[a-z0-9@._-]+)"}.get(p, re.escape(p))
        for p in parts
    )
    m = re.fullmatch(rx, path.read_text())
    if not m:
        return [f"{path}: differs from scripts/templates/team-platform.tf.tmpl (only region, team and owner may be filled in; edit nothing else)"], None
    if m["team"] != team:
        errs.append(f"{path}: team tag {m['team']!r} must equal the folder name {team!r}")
    if not OWNER_RE.match(m["owner"]):
        errs.append(f"{path}: owner {m['owner']!r} is not a valid owner label")
    if region and m["region"] != region:
        errs.append(f"{path}: region {m['region']!r} must equal ci.json region {region!r}")
    return errs, m["owner"]


def check_module_block(stack, fname, labels, body, root, team, owner, env, account_id=None):
    errs, where = [], f"{stack}/{fname}: module {'.'.join(labels)}"
    attrs = attrs_of(body)
    src = attrs.get("source")
    mod = None
    if src is None:
        errs.append(f"{where}: source must be a plain string literal")
    else:
        m = SOURCE_RE.fullmatch(src)
        if not m:
            hint = "relative paths, other repositories and branch refs (?ref=main) are not allowed"
            errs.append(f"{where}: source {src!r} is not a catalog tag source ({hint}); form: {REPO_URL}//modules/<area>/<name>?ref=<area>-<name>-v<semver>")
        else:
            area, name, ref = m.groups()
            mod = f"{area}/{name}"
            if ref.rsplit("-v", 1)[0] != f"{area}-{name}":
                errs.append(f"{where}: tag {ref!r} does not belong to module {area}/{name} (expected {area}-{name}-v<semver>)")
            if f"{area}/{name}" not in CATALOG:
                errs.append(f"{where}: {area}/{name} is not in the team catalog {sorted(CATALOG)}")
            elif not (root / "modules" / area / name / "main.tf").is_file():
                errs.append(f"{where}: modules/{area}/{name} does not exist in this repository")
    if "providers" in attrs:
        errs.append(f"{where}: the providers argument is not allowed (the provider comes from {PLATFORM_FILE})")
    for arg in sorted(FORBIDDEN_ARGS.get(mod, ())):
        if arg in attrs:
            errs.append(f"{where}: the {arg} argument is not allowed for {mod} (the module's default is the platform rule)")
    if fname == IAM_FILE and mod is not None and mod not in IAM_MODULES:
        errs.append(f"{where}: {IAM_FILE} is reviewed by platform and security and is only for IAM catalog modules {sorted(IAM_MODULES)}; put {mod} in main.tf")
    if mod in IAM_MODULES:
        if fname != IAM_FILE:
            errs.append(f"{where}: {mod} creates IAM roles, so the module block must be in {IAM_FILE} (reviewed by platform and security), not {fname}")
        want = f"arn:aws:iam::{account_id}:policy/{BOUNDARY_NAME}" if account_id else None
        got = attrs.get("permissions_boundary_arn", "<missing>")
        if got is None:
            errs.append(f"{where}: permissions_boundary_arn must be a string literal so it can be checked")
        elif got == "<missing>":
            errs.append(f"{where}: permissions_boundary_arn is required for {mod} (arn:aws:iam::<account id>:policy/{BOUNDARY_NAME})")
        elif want is None:
            errs.append(f"{where}: cannot check permissions_boundary_arn without a valid account_id in ci.json")
        elif got != want:
            errs.append(f"{where}: permissions_boundary_arn = {got!r} must be {want!r} (the boundary the pipeline requires, in this account)")
    for key, expected in (("team", team), ("owner", owner), ("environment", env)):
        if key in attrs:
            if attrs[key] is None:
                errs.append(f"{where}: {key} must be a string literal so it can be checked")
            elif expected is not None and attrs[key] != expected:
                errs.append(f"{where}: {key} = {attrs[key]!r} must be {expected!r}")
    return errs


def check_stack(root, stack, team, rules, env_dir, account):
    errs, sdir = [], root / stack
    if sdir.name.startswith("."):
        errs.append(f"{stack}: hidden stack directories are not allowed (detect_stacks.py would still plan and apply them)")
    ci, region, account_id = {}, None, None
    try:
        ci = json.loads((sdir / "ci.json").read_text())
        region = ci.get("region")
        account_id = ci.get("account_id") if re.fullmatch(r"[0-9]{12}", str(ci.get("account_id"))) else None
        if not REGION_RE.match(str(region)):
            errs.append(f"{stack}/ci.json: region invalid")
    except FileNotFoundError:
        errs.append(f"{stack}: missing ci.json")
    except ValueError:
        errs.append(f"{stack}/ci.json: not valid JSON")

    tf_files = []
    for p in sorted(sdir.iterdir()):
        if p.is_dir():
            # Hidden directories count too: a committed .terraform/ could carry module code that `init` would reuse.
            errs.append(f"{stack}: sub-directory {p.name!r} is not allowed (a team stack is flat; never commit .terraform/)")
        elif p.suffix == ".tf" and not (p.name == "override.tf" or p.name.endswith("_override.tf")):
            tf_files.append(p)
        elif p.name not in ALLOWED_FILES:
            errs.append(f"{stack}/{p.name}: file not allowed (override files, .tf.json, tfvars and test files can change what runs)")

    perrs, owner = check_platform_file(sdir / PLATFORM_FILE, team, region)
    errs += perrs
    env = "prod" if env_dir == "prod" else ENV_OF_ACCOUNT.get(account)

    for p in tf_files:
        if p.name == PLATFORM_FILE:
            continue
        try:
            for btype, labels, body in blocks_of(p.read_text()):
                if btype not in ALLOWED_BLOCKS:
                    errs.append(f"{stack}/{p.name}: '{btype}' blocks are not allowed in a team stack (use a catalog module); allowed: {sorted(ALLOWED_BLOCKS)}")
                    continue
                for k, tok in enumerate(body):
                    if tok[0] == "id" and tok[1] in FORBIDDEN_IDS:
                        errs.append(f"{stack}/{p.name}: '{tok[1]}' is not allowed")
                    elif tok[0] == "id" and tok[1] in FORBIDDEN_FUNCS and k + 1 < len(body) and body[k + 1] == ("p", "("):
                        errs.append(f"{stack}/{p.name}: function {tok[1]}() is not allowed (no local file access)")
                    elif tok[0] == "str" and tok[1] in FORBIDDEN_STRINGS:
                        errs.append(f"{stack}/{p.name}: {tok[1]!r} is not allowed")
                if btype == "module":
                    errs += check_module_block(stack, p.name, labels, body, root, team, owner, env, account_id)
        except HclError as e:
            errs.append(f"{stack}/{p.name}: cannot parse ({e})")

    files = [("main.tf", False), ("ci.json", True), (PLATFORM_FILE, True)] + ([(IAM_FILE, True)] if (sdir / IAM_FILE).is_file() else [])
    for fname, need_platform in files:
        o = owners_of(rules, f"{stack}/{fname}")
        if need_platform:
            if not (any(_is(h, "platform-team") for h in o) and any(_is(h, "security-team") for h in o)):
                errs.append(f"CODEOWNERS: {stack}/{fname} must be owned by the platform and security teams (got {o or 'nobody'})")
        elif not o or any(_is(h, "platform-team") or _is(h, "security-team") for h in o):
            errs.append(f"CODEOWNERS: {stack}/ needs an entry owned by the team alone (got {o or 'nobody'}); add '/{stack.rsplit('/', 1)[0]}/ @your-org/{team}-team' before the ci.json rule")
    return errs


def problems(root):
    root = Path(root)
    errs, count = [], 0
    co = root / ".github" / "CODEOWNERS"
    rules = parse_codeowners(co.read_text()) if co.is_file() else []
    if not co.is_file():
        errs.append(".github/CODEOWNERS is missing")
    for env_dir in ("non-prod", "prod"):
        for acct in sorted(p for p in (root / "live" / env_dir).glob("*") if p.is_dir()) if (root / "live" / env_dir).is_dir() else []:
            for d in sorted(p for p in acct.iterdir() if p.is_dir()):
                rel = d.relative_to(root).as_posix()
                if any(d.glob("*.tf")) or (d / "ci.json").exists():
                    if d.name not in PLATFORM_LAYERS:
                        errs.append(f"{rel}: only platform layers {sorted(PLATFORM_LAYERS)} may sit directly under an account; team stacks go in live/{env_dir}/{acct.name}/<team>/<stack>")
                    continue
                if d.name in RESERVED_TEAMS or not TEAM_RE.match(d.name):
                    errs.append(f"{rel}: {d.name!r} is not a valid team name (reserved or malformed; reserved: platform layers, account names, AWS prefixes)")
                    continue
                for s in sorted(p for p in d.iterdir() if p.is_dir()):
                    count += 1
                    errs += check_stack(root, s.relative_to(root).as_posix(), d.name, rules, env_dir, acct.name)
    return errs, count


if __name__ == "__main__":
    e, n = problems(sys.argv[1] if len(sys.argv) > 1 else ".")
    print("\n".join(e))
    print(f"check_team_stacks: {n} team stack(s), {len(e)} error(s)")
    sys.exit(1 if e else 0)
