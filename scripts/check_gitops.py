#!/usr/bin/env python3
"""Static policy for the GitOps layer (ADR 0013, 0020): what a team may put in its deploy repository and how Argo CD is allowed to treat it.

Rules (each has a failing test in scripts/tests/test_check_gitops.py):
  projects    every AppProject restricts sourceRepos (EXACTLY [the team's own deploy repository, the platform repository]: no '*', no other team's
              repository), destinations (exactly one namespace, named like the project, no '*', no wildcard server) and cluster-scoped kinds
              (clusterResourceWhitelist present and empty); `default` is locked
  teams       each team has exactly one AppProject, one tenant Namespace and one non-example ApplicationSet; the team's repository URL is
              unique to it; no team id is a dash-prefix of another (Application names `<team>-<folder>` cannot collide); no team file
              (project, ApplicationSet, tenant, kind values, seed content) mentions another team's deploy repository
  appsets     the ApplicationSet is PLATFORM-owned: the generator repository, the sources' repositories, the AppProject and the destination
              (server, namespace) are literals (no template expression, so nothing in a team repository can change them); one git
              directory generator over the team repository (`*`, hidden folders excluded); the chart source is the platform golden-path
              chart, the values source is the team repository (ref `values`), valueFiles is exactly `$values/{{ .path.path }}/values.yaml`;
              the only spec keys are goTemplate, goTemplateOptions, generators, template (no templatePatch); Application names are
              `<team>-{{ .path.basename }}`; every folder of the seed content yields a valid, unique Application name
  apps        every other Application belongs to a team AppProject (never `default`) and uses only that team's repository and the platform one
  namespaces  no namespace is claimed by two projects; every project namespace has a tenant Namespace manifest labelled with the team
  seed repos  examples/team-repos/<team>/ holds only <service>/values.yaml (plus README.md and a CODEOWNERS template); no manifests, no nesting,
              no hidden folders; gitops/env/<cluster>/<team>/<service>/ (the dormant prod example) the same; values.team equals the team,
              values.service equals the folder
  images      image tags are explicit and not `latest`; repositories start with a registry allowed by the Kyverno policy
              restrict-image-registries; the same holds for every container in the rendered output
  rendered    `helm template` of every example renders only kinds the team's AppProject whitelists, never a cluster-scoped kind,
              and only into the team's namespace
  owners      CODEOWNERS gives everything under gitops/ to platform + security ONLY (a team writes to its own repository, never here)
  platform    chart pins (versions.env agrees with every platform Application); the `platform` AppProject (gitops/bootstrap, ADR 0018) is the only project with cluster-scoped kinds: one repository (the platform one),
              the in-cluster server, an explicit namespace list, no wildcard server or namespace; every Application under gitops/platform and
              gitops/bootstrap uses it, and the root Application is automated without a finalizer (deleting it must not delete the platform);
              teams cannot name a project `platform`; no platform namespace carries the tenant label; every Kyverno policy exempts the same
              platform namespaces and no tenant namespace; a *.example.yaml (dormant prod example) is never listed in a kustomization
  schemas     vendored kubeconform schemas still match gitops/schemas/SHA256SUMS
  contract    every ExternalSecret key the examples read is a path a catalog module instance in live/ publishes (see contract())

LIMITS: reads files and rendered manifests; it does not talk to a cluster, so it cannot see what Argo CD or Kyverno would decide at runtime.
Usage: check_gitops.py [root]   (needs PyYAML and `helm`; exit 1 on any problem)
"""
import hashlib
import importlib.util
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True
import yaml

_spec = importlib.util.spec_from_file_location("check_team_stacks", Path(__file__).resolve().parent / "check_team_stacks.py")
cts = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cts)

REPO_URL = "https://github.com/jkishor123/platform-infra.git"
CHART_DIR = "gitops/templates/service"
SVC_RE = re.compile(r"^[a-z][a-z0-9-]{0,39}$")        # a service folder in a team repository (becomes part of an Application name)
APP_NAME_RE = re.compile(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?$")
VALUES_FILE = "$values/{{ .path.path }}/values.yaml"
DIRECTORIES = [{"path": "*"}, {"path": ".*", "exclude": True}]
APPSET_SPEC_KEYS = {"goTemplate", "goTemplateOptions", "generators", "template"}
TAG_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$")
NS_RE = re.compile(r"^[a-z][a-z0-9-]{1,28}[a-z0-9]$")
# Kinds with no namespace: a team path must never be able to create one.
CLUSTER_SCOPED = {"Namespace", "ClusterRole", "ClusterRoleBinding", "CustomResourceDefinition", "PersistentVolume", "StorageClass",
                  "MutatingWebhookConfiguration", "ValidatingWebhookConfiguration", "ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding",
                  "PriorityClass", "IngressClass", "RuntimeClass", "Node", "APIService", "ClusterPolicy", "ValidatingPolicy", "MutatingPolicy",
                  "ClusterSecretStore", "ClusterExternalSecret", "AppProject", "Application", "ApplicationSet"}
APP_KINDS = {"Application", "ApplicationSet"}
IN_CLUSTER = "https://kubernetes.default.svc"
TENANT_LABEL = "platform.ztask.com/tenant"
# Namespaces the platform owns: never tenants. The Kyverno policies exempt exactly these (plus `gitea`, which exists only on kind and is
# exempted by the kind overlay), see EXEMPT_REQUIRED.
EXEMPT_REQUIRED = {"kube-system", "kube-public", "kube-node-lease", "argocd", "kyverno", "external-secrets", "monitoring"}
PLATFORM_NAMESPACES = EXEMPT_REQUIRED | {"gitea", "local-path-storage"}
PLATFORM_DEST_NS = {"argocd", "monitoring"}       # namespaces the platform AppProject may deploy into besides the tenant namespaces
PLATFORM_CHART_REPOS = {"https://prometheus-community.github.io/helm-charts", "https://grafana.github.io/helm-charts"}  # Helm repositories platform Applications may use (ADR 0019)
CONTAINER_PATHS = (("spec", "template", "spec"), ("spec", "jobTemplate", "spec", "template", "spec"))


def docs(path):
    try:
        return [d for d in yaml.safe_load_all(Path(path).read_text()) if isinstance(d, dict)]
    except yaml.YAMLError as e:
        raise ValueError(f"{path}: not valid YAML ({str(e).splitlines()[0]})")


def rel(root, p):
    return Path(p).relative_to(root).as_posix()


def get(d, *keys, default=None):
    for k in keys:
        if not isinstance(d, dict) or k not in d:
            return default
        d = d[k]
    return d


def team_repo(team):
    """The deploy repository of a team: <org>/<team>-deploy next to the platform repository (ADR 0020)."""
    return f"{REPO_URL.rsplit('/', 1)[0]}/{team}-deploy.git"


def allowed_registries(root):
    f = Path(root) / "gitops/platform/kyverno/policies/restrict-image-registries.yaml"
    if not f.is_file():
        return []
    return re.findall(r"startsWith\('([^']+)'\)", f.read_text())


def split_image(image):
    """(repository, tag-or-None) of an image reference; a digest counts as pinned and is returned as tag '@digest'."""
    if "@sha256:" in image:
        return image.split("@", 1)[0], "@digest"
    last = image.rsplit("/", 1)[-1]
    if ":" in last:
        return image.rsplit(":", 1)[0], image.rsplit(":", 1)[1]
    return image, None


def render(root, ns, app, values):
    """values: one file or a list of files (later wins, like Argo CD's valueFiles)."""
    values = values if isinstance(values, (list, tuple)) else [values]
    helm = os.environ.get("HELM") or shutil.which("helm")
    if not helm:
        raise RuntimeError("helm not found (set HELM or install it): the rendered-output rules need it")
    r = subprocess.run([helm, "template", app, str(Path(root) / CHART_DIR), "-n", ns] + [a for v in values for a in ("-f", str(v))], capture_output=True, text=True)
    if r.returncode:
        raise ValueError(f"helm template failed for {', '.join(map(str, values))}: {r.stderr.strip().splitlines()[-1] if r.stderr.strip() else r.returncode}")
    return [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict)]


# ---------------------------------------------------------------- rules
def check_projects(root, errs):
    projects = {}
    for f in sorted((root / "gitops/platform/projects").glob("*.yaml")):
        for d in docs(f):
            if d.get("kind") != "AppProject":
                errs.append(f"{rel(root, f)}: only AppProject objects belong in platform/projects (got {d.get('kind')})")
                continue
            if get(d, "metadata", "name") in projects:
                errs.append(f"{rel(root, f)}: AppProject {get(d, 'metadata', 'name')!r} is defined twice (one AppProject per team)")
            projects[get(d, "metadata", "name")] = (f, d)
    for name, (f, d) in projects.items():
        where, spec = rel(root, f), d.get("spec") or {}
        repos, dests = spec.get("sourceRepos"), spec.get("destinations")
        if name == "platform":
            errs.append(f"{where}: `platform` is reserved for the platform AppProject (gitops/bootstrap); a team cannot use it")
        if name == "default":
            if repos != [] or dests != []:
                errs.append(f"{where}: the default project must be locked (sourceRepos: [] and destinations: [])")
            continue
        if not isinstance(repos, list) or not repos:
            errs.append(f"{where}: sourceRepos must list the allowed repositories (an empty or missing list is not a restriction on a team project)")
        elif repos != [team_repo(name), REPO_URL]:
            errs.append(f"{where}: sourceRepos must be exactly [{team_repo(name)}, {REPO_URL}] (the team's own deploy repository and the platform repository), got {repos!r}")
        if not isinstance(dests, list) or len(dests) != 1:
            errs.append(f"{where}: destinations must be exactly one namespace of the team (got {dests!r})")
        else:
            dd = dests[0]
            if dd.get("namespace") != name:
                errs.append(f"{where}: destination namespace {dd.get('namespace')!r} must equal the project name {name!r}")
            if dd.get("server") != "https://kubernetes.default.svc" or dd.get("name") not in (None, ""):
                errs.append(f"{where}: destination must be the in-cluster server only (got server={dd.get('server')!r}, name={dd.get('name')!r})")
            if any("*" in str(dd.get(k, "")) for k in ("namespace", "server", "name")):
                errs.append(f"{where}: wildcard in destination")
        if spec.get("clusterResourceWhitelist") != []:
            errs.append(f"{where}: clusterResourceWhitelist must be present and empty (no cluster-scoped kinds)")
        wl = spec.get("namespaceResourceWhitelist")
        if not isinstance(wl, list) or not wl:
            errs.append(f"{where}: namespaceResourceWhitelist must list the allowed kinds (empty or missing allows everything)")
        else:
            for k in wl:
                if "*" in (k.get("group", ""), k.get("kind", "")) or k.get("kind") in CLUSTER_SCOPED:
                    errs.append(f"{where}: namespaceResourceWhitelist may not contain {k!r}")
    if "default" not in projects:
        errs.append("gitops/platform/projects: the built-in `default` project must be locked by a manifest (default.yaml)")
    # namespaces claimed by two projects
    claimed = {}
    for name, (f, d) in projects.items():
        for dd in (get(d, "spec", "destinations", default=[]) or []):
            claimed.setdefault(dd.get("namespace"), set()).add(name)
    for ns, ps in sorted(claimed.items(), key=lambda kv: str(kv[0])):
        if len(ps) > 1:
            errs.append(f"namespace {ns!r} is claimed by more than one project: {sorted(ps)} (a namespace belongs to exactly one team)")
    # tenants
    tenants = {}
    for f in sorted((root / "gitops/platform/tenants").glob("*.yaml")):
        for d in docs(f):
            if d.get("kind") == "Namespace":
                if get(d, "metadata", "name") in tenants:
                    errs.append(f"{rel(root, f)}: tenant Namespace {get(d, 'metadata', 'name')!r} is defined twice (one namespace per team)")
                tenants[get(d, "metadata", "name")] = get(d, "metadata", "labels", default={}) or {}
    for name in projects:
        if name != "default" and (name not in tenants or tenants[name].get("team") != name):
            errs.append(f"gitops/platform/tenants: project {name!r} needs a Namespace {name!r} labelled team={name}")
    return projects


def check_apps(root, projects, errs):
    """Applications and ApplicationSets anywhere under gitops/. Returns the (team, service) pairs the team ApplicationSets would deploy."""
    appsets = []
    for f in sorted((root / "gitops").rglob("*.yaml")):
        parts = f.relative_to(root).parts
        if parts[:2] == ("gitops", "schemas") or parts[:4] == ("gitops", "templates", "service", "templates") or f.name in ("values.yaml", "Chart.yaml"):
            continue
        try:
            ds = docs(f)
        except ValueError:
            continue  # unreadable files are the kubeconform step's finding, not this script's
        for d in ds:
            if d.get("kind") not in APP_KINDS:
                continue
            where = f"{rel(root, f)} ({d['kind']} {get(d, 'metadata', 'name')})"
            if d["kind"] == "Application" and (get(d, "spec", "project") == "platform" or parts[:2] in (("gitops", "platform"), ("gitops", "bootstrap"))):
                check_platform_app(where, d, errs)
            elif d["kind"] == "Application":
                check_app_spec(root, where, d.get("spec") or {}, projects, errs, literal=True)
            else:
                team = check_appset(where, d, projects, errs, example=f.name.endswith(".example.yaml"))
                if team:
                    gens = get(d, "spec", "generators", default=[]) or [{}]
                    appsets.append((where, team, f.name.endswith(".example.yaml"), get(gens[0], "git", "repoURL")))
    return check_teams(root, appsets, projects, errs)


def is_literal(where, what, value, errs):
    if not isinstance(value, str) or "{{" in value or "}}" in value:
        errs.append(f"{where}: {what} must be a literal written by the platform team, not a template expression (got {value!r}): nothing in a team repository may choose it")
        return False
    return True


def check_appset(where, d, projects, errs, example=False):
    """The per-team ApplicationSet (ADR 0020). Returns the team (its literal project) or None."""
    spec = d.get("spec") or {}
    for k in sorted(set(spec) - APPSET_SPEC_KEYS):
        errs.append(f"{where}: spec.{k} is not allowed in a team ApplicationSet (only {sorted(APPSET_SPEC_KEYS)}): it could template the repository, project or namespace from team data")
    tpl = get(spec, "template", "spec", default={}) or {}
    team = tpl.get("project")
    if not is_literal(where, "template project", team, errs):
        return None
    if team in ("", "default", "platform") or team not in projects:
        errs.append(f"{where}: project {team!r} must be an existing team AppProject (not default or platform)")
        return None
    if get(tpl, "destination", "namespace") != team:
        errs.append(f"{where}: destination namespace {get(tpl, 'destination', 'namespace')!r} must be the literal team namespace {team!r}")
    dest = tpl.get("destination") or {}
    for k in ("server", "name", "namespace"):
        if k in dest:
            is_literal(where, f"destination.{k}", dest[k], errs)
    if dest.get("server") != IN_CLUSTER and not (example and dest.get("name") and not dest.get("server")):
        errs.append(f"{where}: destination must be the in-cluster server (got server={dest.get('server')!r})")
    name = get(d, "spec", "template", "metadata", "name")
    want_name = ("prod-" if example else "") + f"{team}-{{{{ .path.basename }}}}"   # a dormant prod example is prefixed so it can never collide with the real apps
    if name != want_name:
        errs.append(f"{where}: Application name must be '{want_name}' (got {name!r})")
    gens = spec.get("generators") or []
    if len(gens) != 1 or set(gens[0]) != {"git"}:
        errs.append(f"{where}: exactly one git generator is understood (got {[sorted(g) for g in gens]})")
        return team
    g = gens[0]["git"]
    for k in sorted(set(g) - {"repoURL", "revision", "directories"}):
        errs.append(f"{where}: generator key {k!r} is not allowed (only repoURL, revision, directories: no files generator, no template overrides)")
    if g.get("repoURL") != team_repo(team):
        errs.append(f"{where}: generator repository {g.get('repoURL')!r} must be the team's deploy repository {team_repo(team)}")
    is_literal(where, "generator repoURL", g.get("repoURL"), errs)
    is_literal(where, "generator revision", g.get("revision"), errs)
    if g.get("directories") != DIRECTORIES:
        errs.append(f"{where}: generator directories must be exactly {DIRECTORIES} (one app per top-level folder, hidden folders excluded), got {g.get('directories')!r}")
    srcs = tpl.get("sources") or []
    if len(srcs) != 2:
        errs.append(f"{where}: exactly two sources are understood: the platform chart and the team's values (got {len(srcs)})")
        return team
    chart, vals = srcs
    for what, s in (("chart source", chart), ("values source", vals)):
        is_literal(where, f"{what} repoURL", s.get("repoURL"), errs)
        is_literal(where, f"{what} targetRevision", s.get("targetRevision"), errs)
    if chart.get("repoURL") != REPO_URL or chart.get("path") != CHART_DIR:
        errs.append(f"{where}: the chart source must be {REPO_URL} path {CHART_DIR} (got {chart.get('repoURL')!r} {chart.get('path')!r})")
    if vals.get("repoURL") != team_repo(team) or vals.get("ref") != "values" or vals.get("path"):
        errs.append(f"{where}: the values source must be the team's repository {team_repo(team)} with ref 'values' and no path (got {vals!r})")
    helm = chart.get("helm") or {}
    if set(helm) != {"valueFiles"} or helm.get("valueFiles") != [VALUES_FILE]:
        errs.append(f"{where}: chart helm must have only valueFiles exactly ['{VALUES_FILE}'] (no inline values or parameters), got {helm!r}")
    return team


def check_teams(root, appsets, projects, errs):
    """One ApplicationSet / AppProject / namespace / repository per team; unique repositories; no cross references; the folders it would deploy."""
    teams = sorted(n for n in projects if n != "default")
    per = {}
    used = {}
    for where, team, example, repo in appsets:
        if not example:
            per.setdefault(team, []).append(where)
            used.setdefault(repo, set()).add(team)
    for repo, ts in sorted(used.items(), key=lambda kv: str(kv[0])):
        if len(ts) > 1:
            errs.append(f"teams {sorted(ts)} share the repository {repo!r}: each team has its own deploy repository (ADR 0020)")
    for team in teams:
        n = len(per.get(team, []))
        if n != 1:
            errs.append(f"team {team!r} needs exactly one ApplicationSet (found {n}: {per.get(team, [])}); the shared per-environment ApplicationSet is gone (ADR 0020)")
    for t in teams:
        for u in teams:
            if t != u and u.startswith(t + "-"):
                errs.append(f"team ids {t!r} and {u!r}: Application names '{t}-<folder>' and '{u}-<folder>' could collide (no team id may be a dash-prefix of another)")
    # no file of one team mentions another team's deploy repository
    for t in teams:
        files = [root / f"gitops/platform/projects/{t}.yaml", root / f"gitops/platform/tenants/{t}.yaml", root / f"gitops/platform/applicationsets/teams/{t}.yaml"]
        for base in (root / "local/kind/values" / t, root / "examples/team-repos" / t):
            files += sorted(base.rglob("*")) if base.is_dir() else []
        for f in files:
            if not f.is_file():
                continue
            text = f.read_text(errors="replace")
            for u in teams:
                if u != t and re.search(rf"(?<![A-Za-z0-9-]){re.escape(u)}-deploy\b", text):
                    errs.append(f"{rel(root, f)}: a file of team {t!r} refers to team {u!r}'s deploy repository ({u}-deploy); teams are separated by repository")
    # the Applications the team ApplicationSets would create from the seed content (each top-level, non-hidden folder)
    found, names = [], {}
    for where, team, example, _repo in appsets:
        if example:
            continue
        base = root / "examples/team-repos" / team
        for svc in sorted(p for p in base.glob("*") if p.is_dir() and not p.name.startswith(".")) if base.is_dir() else []:
            app = f"{team}-{svc.name}"
            if not APP_NAME_RE.match(app) or len(app) > 63:
                errs.append(f"{where}: folder {svc.name!r} would produce the invalid Application name {app!r}")
            if app in names:
                errs.append(f"Application name {app!r} is produced twice ({names[app]} and {where})")
            names[app] = where
            found.append((team, svc.name))
    return found


def platform_repos():
    return {REPO_URL} | PLATFORM_CHART_REPOS


def check_platform_app(where, d, errs):
    spec = d.get("spec") or {}
    if spec.get("project") != "platform":
        errs.append(f"{where}: Applications under gitops/platform and gitops/bootstrap must use the `platform` project (got {spec.get('project')!r})")
    if get(spec, "destination", "server") != IN_CLUSTER:
        errs.append(f"{where}: destination must be the in-cluster server")
    srcs = spec.get("sources") or ([spec["source"]] if spec.get("source") else [])
    if not srcs:
        errs.append(f"{where}: no source")
    for s_ in srcs:
        if s_.get("repoURL") not in platform_repos():
            errs.append(f"{where}: source repo {s_.get('repoURL')!r} is not the platform repository or an allowed chart repository")
        rev = s_.get("targetRevision")
        if s_.get("chart") and not re.fullmatch(r"\d+\.\d+\.\d+", str(rev)):
            errs.append(f"{where}: chart {s_.get('chart')!r} must pin an exact version (got {rev!r})")


def check_platform(root, errs):
    """The platform AppProject, the root Application, namespaces, exemptions and the dormant examples (ADR 0018)."""
    pf = root / "gitops/bootstrap/platform-project.yaml"
    rf = root / "gitops/bootstrap/platform-root.yaml"
    if not pf.is_file() or not rf.is_file():
        errs.append("gitops/bootstrap: platform-project.yaml and platform-root.yaml are required (the app-of-apps bootstrap)")
        return
    tenant_ns = set()
    for f in (root / "gitops/platform/tenants").glob("*.yaml"):
        tenant_ns |= {get(d, "metadata", "name") for d in docs(f) if d.get("kind") == "Namespace"}
    proj = next((d for d in docs(pf) if d.get("kind") == "AppProject" and get(d, "metadata", "name") == "platform"), None)
    if proj is None:
        errs.append(f"{rel(root, pf)}: no AppProject named platform")
    else:
        spec, where = proj.get("spec") or {}, rel(root, pf)
        repos = spec.get("sourceRepos")
        if not isinstance(repos, list) or not repos or any(r not in platform_repos() for r in repos):
            errs.append(f"{where}: sourceRepos must be the platform repository (and allowed chart repositories) only (got {repos!r})")
        for dd in spec.get("destinations") or []:
            if dd.get("server") != IN_CLUSTER:
                errs.append(f"{where}: destination server must be the in-cluster server (got {dd.get('server')!r})")
            ns = str(dd.get("namespace", ""))
            if "*" in ns or "*" in str(dd.get("name", "")) or ns not in PLATFORM_DEST_NS | tenant_ns:
                errs.append(f"{where}: destination namespace {ns!r} is not an explicit platform or tenant namespace")
        if not spec.get("destinations"):
            errs.append(f"{where}: destinations must list explicit namespaces")
    root_app = next((d for d in docs(rf) if d.get("kind") == "Application"), None)
    if root_app is None:
        errs.append(f"{rel(root, rf)}: no Application")
    else:
        where, spec = rel(root, rf), root_app.get("spec") or {}
        if get(spec, "source", "path") != "gitops/platform":
            errs.append(f"{where}: the root Application must sync gitops/platform (got {get(spec, 'source', 'path')!r})")
        if get(spec, "syncPolicy", "automated") is None:
            errs.append(f"{where}: the root Application must have automated sync (the gap it closes is applying by hand)")
        if get(root_app, "metadata", "finalizers"):
            errs.append(f"{where}: no finalizer on the root Application (deleting it would delete the platform layer)")
    # namespaces: a platform namespace is never a tenant, a tenant is never exempt from the policies
    for base in ("gitops", "local/kind"):
        for f in sorted((root / base).rglob("*.yaml")) if (root / base).is_dir() else []:
            if "schemas" in f.parts or f.name in ("values.yaml", "Chart.yaml") or "templates" in f.parts and "service" in f.parts:
                continue
            try:
                ds = docs(f)
            except ValueError:
                continue
            for d in ds:
                if d.get("kind") == "Namespace" and get(d, "metadata", "name") in PLATFORM_NAMESPACES \
                        and str(get(d, "metadata", "labels", TENANT_LABEL, default="")).lower() == "true":
                    errs.append(f"{rel(root, f)}: platform namespace {get(d, 'metadata', 'name')!r} must not carry {TENANT_LABEL}=true")
    lists = {}
    for f in sorted((root / "gitops/platform/kyverno/policies").glob("*.yaml")):
        for d in docs(f):
            exprs = [c.get("expression", "") for c in get(d, "spec", "matchConditions", default=[]) or []]
            ex = next((set(re.findall(r"'([^']+)'", e)) for e in exprs if " in [" in e), None)
            if ex is None:
                errs.append(f"{rel(root, f)}: no platform-namespace exemption condition (`namespace in [...]`)")
                continue
            lists[rel(root, f)] = ex
    for name, ex in lists.items():
        if ex != EXEMPT_REQUIRED:
            errs.append(f"{name}: exempt namespaces {sorted(ex)} differ from the platform list {sorted(EXEMPT_REQUIRED)} (a tenant must never be exempt)")
    # every chart a platform Application installs has its version and sha256 recorded in gitops/versions.env, and they agree
    venv = root / "gitops/versions.env"
    pins = dict(re.findall(r"^([A-Z0-9_]+)=(\S+)", venv.read_text(), re.M)) if venv.is_file() else {}
    for f in sorted((root / "gitops/platform").rglob("*.yaml")):
        for d in docs(f):
            src = get(d, "spec", "source", default={}) or {}
            if d.get("kind") == "Application" and src.get("chart"):
                key = re.sub(r"[^A-Z0-9]", "_", src["chart"].upper())
                if pins.get(f"{key}_CHART_VERSION") != str(src.get("targetRevision")):
                    errs.append(f"{rel(root, f)}: chart {src['chart']} version {src.get('targetRevision')!r} differs from {key}_CHART_VERSION in gitops/versions.env ({pins.get(key + '_CHART_VERSION')!r})")
                if not re.fullmatch(r"[0-9a-f]{64}", pins.get(f"{key}_CHART_SHA256", "")):
                    errs.append(f"gitops/versions.env: {key}_CHART_SHA256 must be a sha256 digest of the chart archive")
    # dormant examples must not be applied by any kustomization
    for base in ("gitops", "local"):
        for k in sorted((root / base).rglob("kustomization.yaml")) if (root / base).is_dir() else []:
            for d in docs(k):
                for r in d.get("resources") or []:
                    if str(r).endswith(".example.yaml"):
                        errs.append(f"{rel(root, k)}: lists {r}, a dormant example; examples must never be applied")


def check_app_spec(root, where, spec, projects, errs, literal=False, project=None, namespace=None):
    project = project if project is not None else spec.get("project")
    ns = namespace if namespace is not None else get(spec, "destination", "namespace")
    if project in (None, "", "default") or project not in projects:
        errs.append(f"{where}: project {project!r} must be an existing team AppProject (not default)")
    if ns != project:
        errs.append(f"{where}: destination namespace {ns!r} must equal the project {project!r}")
    if get(spec, "destination", "server") != "https://kubernetes.default.svc" and literal:
        errs.append(f"{where}: destination must be the in-cluster server")
    srcs = spec.get("sources") or ([spec["source"]] if spec.get("source") else [])
    if not srcs:
        errs.append(f"{where}: no source")
    for s in srcs:
        if s.get("repoURL") not in (REPO_URL, team_repo(str(project))):
            errs.append(f"{where}: source repo {s.get('repoURL')!r} is neither the team's deploy repository nor the platform repository")


def check_env(root, projects, errs):
    """Seed content of the team repositories (examples/team-repos) and the dormant prod example (gitops/env): layout, values, rendered output."""
    regs = allowed_registries(root)
    if not regs:
        errs.append("gitops/platform/kyverno/policies/restrict-image-registries.yaml: no allowed registry found (startsWith('...'))")
    count, rendered_all, targets = 0, [], []   # targets: (values file, team, service)
    seed = root / "examples/team-repos"
    for team_dir in sorted(seed.glob("*")) if seed.is_dir() else []:
        if not team_dir.is_dir():
            errs.append(f"{rel(root, team_dir)}: examples/team-repos holds one folder per team (the seed content of <team>-deploy), not files")
            continue
        for p in sorted(team_dir.rglob("*")):
            parts = p.relative_to(team_dir).parts
            if p.is_dir() and len(parts) == 1 and not SVC_RE.match(parts[0]):
                errs.append(f"{rel(root, p)}: service folder {parts[0]!r} must be lower-case letters, digits and dashes, starting with a letter (it becomes part of an Application name; no hidden folders)")
            elif p.is_dir() and len(parts) > 1:
                errs.append(f"{rel(root, p)}: folders deeper than <service>/ are not allowed in a team repository")
            elif p.is_file() and not ((len(parts) == 1 and parts[0] in ("README.md", "CODEOWNERS")) or (len(parts) == 2 and parts[1] == "values.yaml")):
                errs.append(f"{rel(root, p)}: a team repository may hold only <service>/values.yaml (plus README.md and a CODEOWNERS template); manifests belong in the chart")
        for vf in sorted(team_dir.glob("*/values.yaml")):
            targets.append((vf, team_dir.name, vf.parent.name))
    env = root / "gitops/env"
    for p in sorted(env.rglob("*")) if env.is_dir() else []:
        parts = p.relative_to(env).parts
        if p.is_file() and not (len(parts) == 4 and parts[3] == "values.yaml"):
            errs.append(f"{rel(root, p)}: gitops/env/<cluster>/<namespace>/<app>/ may hold only values.yaml (manifests belong in the chart)")
        if p.is_dir() and len(parts) > 3:
            errs.append(f"{rel(root, p)}: folders deeper than <cluster>/<namespace>/<app> are not allowed")
    for vf in sorted(env.glob("*/*/*/values.yaml")):
        targets.append((vf, vf.relative_to(env).parts[1], vf.relative_to(env).parts[2]))
    for vf, ns, app in targets:
        where = rel(root, vf)
        count += 1
        try:
            vals = docs(vf)
        except ValueError as e:
            errs.append(str(e)); continue
        v = vals[0] if vals else {}
        if ns not in projects or ns == "default":
            errs.append(f"{where}: team folder {ns!r} has no team AppProject")
        if v.get("team") != ns:
            errs.append(f"{where}: values.team {v.get('team')!r} must equal the team {ns!r}")
        if v.get("service") != app:
            errs.append(f"{where}: values.service {v.get('service')!r} must equal the app folder {app!r}")
        repo, tag = str(get(v, "image", "repository", default="")), str(get(v, "image", "tag", default=""))
        if not TAG_RE.match(tag) or tag.lower() == "latest":
            errs.append(f"{where}: image.tag {tag!r} must be an explicit tag, never 'latest' or empty")
        if "@" in repo or ":" in repo.rsplit("/", 1)[-1]:
            errs.append(f"{where}: image.repository must not carry a tag or digest (the tag is image.tag)")
        if regs and not any(repo.startswith(r) for r in regs):
            errs.append(f"{where}: image.repository {repo!r} is not in an allowed registry {regs}")
        if ns not in projects:
            continue
        try:
            objs = render(root, ns, app, vf)
        except ValueError as e:
            errs.append(str(e)); continue
        check_rendered(where, ns, objs, projects[ns][1], regs, errs)
        rendered_all.append((where, ns, objs))
        kv = root / "local/kind/values" / ns / f"{app}.yaml"   # the kind demo's second values file (ADR 0018): same rules, plus its local image prefix
        if kv.is_file():
            try:
                kobjs = render(root, ns, app, [vf, kv])
            except ValueError as e:
                errs.append(str(e)); continue
            check_rendered(rel(root, kv), ns, kobjs, projects[ns][1], regs + ["kind.local/"], errs)
    return count, rendered_all


def check_rendered(where, ns, objs, project, regs, errs):
    allowed = {(k.get("group", ""), k.get("kind")) for k in get(project, "spec", "namespaceResourceWhitelist", default=[]) or []}
    for o in objs:
        kind, api = o.get("kind"), str(o.get("apiVersion", ""))
        group = api.split("/")[0] if "/" in api else ""
        if kind in CLUSTER_SCOPED:
            errs.append(f"{where}: the chart renders cluster-scoped kind {kind}")
        elif (group, kind) not in allowed:
            errs.append(f"{where}: the chart renders {group or 'core'}/{kind}, which the AppProject {ns!r} does not whitelist")
        n = get(o, "metadata", "namespace")
        if n is not None and n != ns:
            errs.append(f"{where}: {kind} {get(o, 'metadata', 'name')} is rendered into namespace {n!r}, not {ns!r}")
        for path in CONTAINER_PATHS:
            pod = get(o, *path)
            if isinstance(pod, dict):
                for c in (pod.get("containers") or []) + (pod.get("initContainers") or []):
                    repo, tag = split_image(str(c.get("image", "")))
                    if tag is None or tag == "latest":
                        errs.append(f"{where}: container {c.get('name')} image {c.get('image')!r} has no explicit tag or uses latest")
                    if regs and not any(str(c.get("image", "")).startswith(r) for r in regs):
                        errs.append(f"{where}: container {c.get('name')} image {c.get('image')!r} is not from an allowed registry")


def check_owners(root, projects, errs):
    co = root / ".github/CODEOWNERS"
    if not co.is_file():
        errs.append(".github/CODEOWNERS is missing"); return
    rules = cts.parse_codeowners(co.read_text())
    for p in ("gitops/platform/kustomization.yaml", "gitops/platform/projects/payments.yaml", "gitops/platform/applicationsets/teams/payments.yaml", "gitops/platform/applicationsets/teams/shop.yaml", "gitops/bootstrap/platform-root.yaml", "gitops/bootstrap/platform-project.yaml", "gitops/templates/service/Chart.yaml", "gitops/versions.env", "gitops/schemas/SHA256SUMS"):
        o = owners_for(rules, p)
        if not (any(cts._is(h, "platform-team") for h in o) and any(cts._is(h, "security-team") for h in o)):
            errs.append(f"CODEOWNERS: {p} must be owned by the platform and security teams (got {o or 'nobody'})")
    # a team deploys by writing to ITS OWN repository (ADR 0020): nothing under gitops/ may be owned by a team, only by platform + security
    for f in sorted(p for p in (root / "gitops").rglob("*") if p.is_file()):
        o = owners_for(rules, rel(root, f))
        if not o or not all(cts._is(h, "platform-team") or cts._is(h, "security-team") for h in o):
            errs.append(f"CODEOWNERS: {rel(root, f)} must be owned by platform + security only (a team writes to its own deploy repository, not here); got {o or 'nobody'}")
            break   # one finding per rule is enough; the rest of the tree has the same rule


def owners_for(rules, path):
    return cts.owners_of(rules, path)


def check_schemas(root, errs):
    sums = root / "gitops/schemas/SHA256SUMS"
    if not sums.is_file():
        errs.append("gitops/schemas/SHA256SUMS is missing"); return
    listed = {}
    for line in sums.read_text().splitlines():
        h, _, name = line.partition("  ")
        listed[name.removeprefix("./")] = h
    on_disk = {p.relative_to(root / "gitops/schemas").as_posix() for p in (root / "gitops/schemas").rglob("*.json")}
    for name in sorted(on_disk - set(listed)):
        errs.append(f"gitops/schemas/{name}: not listed in SHA256SUMS")
    for name, h in listed.items():
        f = root / "gitops/schemas" / name
        if not f.is_file():
            errs.append(f"gitops/schemas/{name}: listed but missing")
        elif hashlib.sha256(f.read_bytes()).hexdigest() != h:
            errs.append(f"gitops/schemas/{name}: sha256 differs from SHA256SUMS (edited or corrupted)")


# ---------------------------------------------------------------- infra-to-app contract
def _blocks(text, start_re):
    """Yield the text of brace-balanced blocks that start where start_re matches (naive: no braces inside strings other than ${...})."""
    for m in re.finditer(start_re, text):
        i = text.index("{", m.end() - 1)
        depth, j = 0, i
        while j < len(text):
            c = text[j]
            if c == "{" and text[j - 1:j] != "$":
                depth += 1
            elif c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        yield text[i:j + 1]


def module_publishes(module_dir):
    """What a catalog module publishes to SSM: (path template segments, attribute set) read from its main.tf.
    Template segments are the variable names in `local.ssm_prefix`, e.g. ['team','service','environment','name']."""
    text = (Path(module_dir) / "main.tf").read_text()
    m = re.search(r'ssm_prefix\s*=\s*"([^"]+)"', text)
    if not m:
        return None, set()
    segs = [s for s in m.group(1).split("/") if s]
    names = []
    for s in segs:
        v = re.fullmatch(r"\$\{var\.([a-z_]+)\}", s)
        names.append(v.group(1) if v else f"literal:{s}")
    attrs = set()
    for blk in _blocks(text, r'resource\s+"aws_ssm_parameter"\s+"[a-z_]+"\s*\{'):
        n = re.search(r'\bname\s*=\s*"\$\{local\.ssm_prefix\}/([^"]+)"', blk)
        if not n:
            continue
        if n.group(1) == "${each.key}":
            fe = re.search(r"for_each\s*=[^{]*\{", blk)
            if fe:
                body = blk[fe.end():]
                depth, keys = 1, []
                for line in body.splitlines():
                    if depth == 1:
                        k = re.match(r"\s*([a-z_]+)\s*=", line)
                        if k:
                            keys.append(k.group(1))
                    depth += line.count("{") - line.count("}")
                    if depth <= 0:
                        break
                attrs |= set(keys)
        else:
            attrs.add(n.group(1))
    return names, attrs


def chart_path_order(root):
    """Order of values the chart's service.ssmPath helper joins: e.g. ['team','service','environment','resource','attribute']."""
    f = root / CHART_DIR / "templates/_helpers.tpl"
    if not f.is_file():
        return None
    m = re.search(r'printf\s+"((?:/%s)+)"\s+((?:\.\w+(?:\.\w+)*\s*)+)', f.read_text())
    if not m:
        return None
    return [a.split(".")[-1] for a in m.group(2).split()]


def default_of(module_dir, var):
    t = (Path(module_dir) / "variables.tf").read_text()
    for blk in _blocks(t, r'variable\s+"%s"\s*\{' % re.escape(var)):
        d = re.search(r'\bdefault\s*=\s*"([^"]*)"', blk)
        return d.group(1) if d else None
    return None


def team_instances(root):
    """Catalog module instances in team stacks: dict (team, service, environment, name) -> (set of attributes, stack path)."""
    out = {}
    live = root / "live"
    for mf in sorted(live.glob("*/*/*/*/main.tf")):
        stack = mf.parent
        try:
            blocks = cts.blocks_of(mf.read_text())
        except cts.HclError:
            continue
        for btype, labels, body in blocks:
            if btype != "module":
                continue
            a = cts.attrs_of(body)
            m = cts.SOURCE_RE.match(a.get("source") or "")
            if not m:
                continue
            area_name = f"{m.group(1)}/{m.group(2)}"
            mod_dir = root / "modules" / area_name
            if not (mod_dir / "main.tf").is_file():
                continue
            segs, attrs = module_publishes(mod_dir)
            if not segs or a.get("publish_to_ssm") not in (None, "true"):
                # publish_to_ssm is a bool (not a string literal in attrs_of): treat any explicit setting we cannot read as "unknown -> not published"
                if segs and "publish_to_ssm" in a:
                    continue
            vals = []
            for s in segs or []:
                v = a.get(s)
                if v is None:
                    v = default_of(mod_dir, s)
                vals.append(v)
            if segs and None not in vals and "publish_to_ssm" not in a:
                out[tuple(vals)] = (attrs, rel(root, stack))
    return out


def check_contract(root, rendered_all, errs):
    order = chart_path_order(root)
    if order != ["team", "service", "environment", "resource", "attribute"]:
        errs.append(f"{CHART_DIR}/templates/_helpers.tpl: service.ssmPath must join team, service, environment, resource, attribute (got {order})")
        return
    mods = {}
    for md in sorted((root / "modules").glob("*/*/main.tf")):
        segs, attrs = module_publishes(md.parent)
        if segs:
            mods[rel(root, md.parent)] = (segs, attrs)
    for name, (segs, attrs) in mods.items():
        if segs != ["team", "service", "environment", "name"]:
            errs.append(f"{name}/main.tf: ssm_prefix is {segs}; the chart reads /<team>/<service>/<environment>/<resource>/<attribute> (contract broken)")
        if not attrs:
            errs.append(f"{name}/main.tf: publishes no SSM attribute")
    inst = team_instances(root)
    for where, ns, objs in rendered_all:
        for o in objs:
            if o.get("kind") != "ExternalSecret":
                continue
            for item in get(o, "spec", "data", default=[]) or []:
                key = get(item, "remoteRef", "key", default="")
                parts = key.strip("/").split("/")
                if len(parts) != 5 or not key.startswith("/"):
                    errs.append(f"{where}: ExternalSecret key {key!r} is not /<team>/<service>/<environment>/<resource>/<attribute>")
                    continue
                team, service, envn, res, attr = parts
                hit = inst.get((team, service, envn, res))
                if team != ns:
                    errs.append(f"{where}: ExternalSecret key {key!r} is outside the namespace {ns!r}")
                elif not hit:
                    errs.append(f"{where}: ExternalSecret key {key!r}: no catalog module instance in live/ publishes {team}/{service}/{envn}/{res}")
                elif attr not in hit[0]:
                    errs.append(f"{where}: ExternalSecret key {key!r}: the module at {hit[1]} publishes {sorted(hit[0])}, not {attr!r}")


def problems(root):
    root = Path(root).resolve()
    errs = []
    try:
        projects = check_projects(root, errs)
        check_platform(root, errs)
        found = check_apps(root, projects, errs)
        count, rendered_all = check_env(root, projects, errs)
        check_owners(root, projects, errs)
        check_schemas(root, errs)
        check_contract(root, rendered_all, errs)
    except ValueError as e:
        errs.append(str(e)); count = 0; found = []
    if not found:
        errs.append("gitops: no team ApplicationSet matches any seed folder (nothing would be deployed from examples/team-repos)")
    return errs, count


if __name__ == "__main__":
    e, n = problems(sys.argv[1] if len(sys.argv) > 1 else ".")
    print("\n".join(e))
    print(f"check_gitops: {n} example app(s), {len(e)} error(s)")
    sys.exit(1 if e else 0)
