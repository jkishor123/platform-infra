#!/usr/bin/env python3
"""Static policy for the GitOps layer (ADR 0013): what a team may put under gitops/env/ and how Argo CD is allowed to treat it.

Rules (each has a failing test in scripts/tests/test_check_gitops.py):
  projects    every AppProject restricts sourceRepos (one allowed repository, no '*'), destinations (exactly one namespace, named like the
              project, no '*', no wildcard server) and cluster-scoped kinds (clusterResourceWhitelist present and empty); `default` is locked
  apps        every Application, and every ApplicationSet template, belongs to a team AppProject (never `default`); its destination namespace
              equals that project; its sources use only the allowed repository. For the ApplicationSet the project and namespace expressions
              are evaluated for every folder the generator would match (only `{{ index .path.segments N }}` is understood; anything else fails)
  namespaces  no namespace is claimed by two projects; every project namespace has a tenant Namespace manifest labelled with the team
  env paths   gitops/env/<cluster>/<namespace>/<app>/ holds only values.yaml (no manifests, so no cluster-scoped kinds can hide there);
              values.team equals the folder, values.service equals the app folder
  images      image tags are explicit and not `latest`; repositories start with a registry allowed by the Kyverno policy
              restrict-image-registries; the same holds for every container in the rendered output
  rendered    `helm template` of every example renders only kinds the team's AppProject whitelists, never a cluster-scoped kind,
              and only into the team's namespace
  owners      CODEOWNERS gives each env/<cluster>/<namespace>/ to the team alone and gitops/platform, gitops/templates to platform + security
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
CHART_PATH_RE = re.compile(r"^\{\{ ?\.path\.path ?\}\}$")
SEG_RE = re.compile(r"^\{\{ ?index \.path\.segments (\d+) ?\}\}$")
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
# Namespaces the platform owns: never tenants. The Kyverno policies exempt exactly these (plus `gitserver`, which exists only on kind and is
# exempted by the kind overlay), see EXEMPT_REQUIRED.
EXEMPT_REQUIRED = {"kube-system", "kube-public", "kube-node-lease", "argocd", "kyverno", "external-secrets", "monitoring"}
PLATFORM_NAMESPACES = EXEMPT_REQUIRED | {"gitserver", "local-path-storage"}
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
            errs.append(f"{where}: sourceRepos must list the allowed repository (an empty or missing list is not a restriction on a team project)")
        else:
            for r in repos:
                if r != REPO_URL:
                    errs.append(f"{where}: sourceRepos entry {r!r} is not the platform repository {REPO_URL}")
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
                tenants[get(d, "metadata", "name")] = get(d, "metadata", "labels", default={}) or {}
    for name in projects:
        if name != "default" and (name not in tenants or tenants[name].get("team") != name):
            errs.append(f"gitops/platform/tenants: project {name!r} needs a Namespace {name!r} labelled team={name}")
    return projects


def project_of_segment(expr, segs, where, errs):
    m = SEG_RE.match(str(expr))
    if not m:
        errs.append(f"{where}: expression {expr!r} is not understood (only '{{{{ index .path.segments N }}}}' or a literal team project); refusing to guess")
        return None
    i = int(m.group(1))
    return segs[i] if i < len(segs) else None


def check_apps(root, projects, errs):
    """Applications and ApplicationSets anywhere under gitops/. Returns the example app folders (cluster, ns, app)."""
    found = []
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
                check_appset(root, where, d, projects, errs, found)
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
        if s.get("repoURL") != REPO_URL:
            errs.append(f"{where}: source repo {s.get('repoURL')!r} is not the platform repository")


def check_appset(root, where, d, projects, errs, found):
    spec = d.get("spec") or {}
    tpl = get(spec, "template", "spec", default={}) or {}
    gens = spec.get("generators") or []
    if len(gens) != 1 or not get(gens[0], "git", "directories"):
        errs.append(f"{where}: exactly one git directory generator is understood (got {len(gens)} generator(s))")
        return
    g = gens[0]["git"]
    if g.get("repoURL") != REPO_URL:
        errs.append(f"{where}: generator repo {g.get('repoURL')!r} is not the platform repository")
    pat = g["directories"][0].get("path", "")
    if len(g["directories"]) != 1 or not re.fullmatch(r"gitops/env/[a-z0-9-]+/\*/\*", pat):
        errs.append(f"{where}: generator path {pat!r} must be gitops/env/<cluster>/*/* (namespace folder, then app folder)")
        return
    for s in tpl.get("sources") or []:
        if s.get("repoURL") != REPO_URL:
            errs.append(f"{where}: source repo {s.get('repoURL')!r} is not the platform repository")
    vf = [v for s in tpl.get("sources") or [] for v in get(s, "helm", "valueFiles", default=[]) or []]
    if vf != ["$values/{{ .path.path }}/values.yaml"]:
        errs.append(f"{where}: valueFiles must be exactly ['$values/{{{{ .path.path }}}}/values.yaml'] (got {vf})")
    chart_srcs = [s for s in tpl.get("sources") or [] if s.get("path")]
    if [s["path"] for s in chart_srcs] != [CHART_DIR]:
        errs.append(f"{where}: the only chart source must be {CHART_DIR}")
    if tpl.get("project") in (None, "", "default") or get(tpl, "destination", "namespace") != tpl.get("project"):
        errs.append(f"{where}: template project and destination namespace must be the same expression")
    cluster = pat.split("/")[2]
    for ns_dir in sorted((root / "gitops/env" / cluster).glob("*")):
        for app_dir in sorted(ns_dir.glob("*")):
            if not app_dir.is_dir():
                continue
            segs = app_dir.relative_to(root).as_posix().split("/")
            proj = project_of_segment(tpl.get("project"), segs, where, errs)
            ns = project_of_segment(get(tpl, "destination", "namespace"), segs, where, errs)
            if proj is None:
                return
            if proj == "default" or proj not in projects:
                errs.append(f"{where}: folder {'/'.join(segs)} would create an Application in project {proj!r}, which is not a team AppProject")
            if ns != proj:
                errs.append(f"{where}: folder {'/'.join(segs)} destination namespace {ns!r} differs from project {proj!r}")
            found.append((cluster, segs[3], segs[4]))


def check_env(root, projects, errs):
    """Folder layout, values content, rendered output. Returns the number of example apps."""
    env = root / "gitops/env"
    regs = allowed_registries(root)
    if not regs:
        errs.append("gitops/platform/kyverno/policies/restrict-image-registries.yaml: no allowed registry found (startsWith('...'))")
    count, rendered_all = 0, []
    for p in sorted(env.rglob("*")) if env.is_dir() else []:
        parts = p.relative_to(env).parts
        if p.is_file() and not (len(parts) == 4 and parts[3] == "values.yaml"):
            errs.append(f"{rel(root, p)}: gitops/env/<cluster>/<namespace>/<app>/ may hold only values.yaml (manifests belong in the chart)")
        if p.is_dir() and len(parts) > 3:
            errs.append(f"{rel(root, p)}: folders deeper than <cluster>/<namespace>/<app> are not allowed")
    for vf in sorted(env.glob("*/*/*/values.yaml")):
        cluster, ns, app = vf.relative_to(env).parts[:3]
        where = rel(root, vf)
        count += 1
        try:
            vals = docs(vf)
        except ValueError as e:
            errs.append(str(e)); continue
        v = vals[0] if vals else {}
        if ns not in projects or ns == "default":
            errs.append(f"{where}: namespace folder {ns!r} has no team AppProject")
        if v.get("team") != ns:
            errs.append(f"{where}: values.team {v.get('team')!r} must equal the namespace folder {ns!r}")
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
    for p in ("gitops/platform/kustomization.yaml", "gitops/platform/projects/payments.yaml", "gitops/bootstrap/platform-root.yaml", "gitops/bootstrap/platform-project.yaml", "gitops/templates/service/Chart.yaml", "gitops/versions.env", "gitops/schemas/SHA256SUMS"):
        o = owners_for(rules, p)
        if not (any(cts._is(h, "platform-team") for h in o) and any(cts._is(h, "security-team") for h in o)):
            errs.append(f"CODEOWNERS: {p} must be owned by the platform and security teams (got {o or 'nobody'})")
    env = root / "gitops/env"
    for ns_dir in sorted(p for p in env.glob("*/*") if p.is_dir()):
        o = owners_for(rules, rel(root, ns_dir) + "/values.yaml")
        if not o or any(cts._is(h, "platform-team") or cts._is(h, "security-team") for h in o):
            errs.append(f"CODEOWNERS: {rel(root, ns_dir)}/ needs an entry owned by the team alone (got {o or 'nobody'})")
        elif not all(h.rsplit('/', 1)[-1] == f"{ns_dir.name}-team" for h in o):
            errs.append(f"CODEOWNERS: {rel(root, ns_dir)}/ must be owned by @<org>/{ns_dir.name}-team only (got {o})")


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
        errs.append("gitops: no ApplicationSet evaluated any example folder (nothing is deployed from gitops/env)")
    return errs, count


if __name__ == "__main__":
    e, n = problems(sys.argv[1] if len(sys.argv) > 1 else ".")
    print("\n".join(e))
    print(f"check_gitops: {n} example app(s), {len(e)} error(s)")
    sys.exit(1 if e else 0)
