#!/usr/bin/env python3
"""Idempotent setup of the in-cluster Gitea of the kind demo (ADR 0020). Local only; no AWS, no GitHub.

  gitea_setup.py secrets                 create the cluster Secret `gitea/gitea-admin` (generated password) when absent
  gitea_setup.py configure --url URL     create/repair, through the Gitea API: the org, the users, per-user tokens, teams, repositories,
                                         per-repository permissions, protected `main` branches and the read-only credentials Argo CD uses

Desired state (everything else is removed from the objects this script owns):
  org `zeal` (private); repositories platform-infra, payments-deploy, shop-deploy (private)
  team platform  -> platform-user, platform-dev-user   -> write on platform-infra ONLY
  team payments  -> payments-user                      -> write on payments-deploy ONLY
  team shop      -> shop-user                          -> write on shop-deploy ONLY
  argocd-<x>-ro  -> read-only collaborator on exactly one repository, token scope read:repository (kept as an Argo CD repository Secret)
  `main` of every repository: push only by the listed users, no force push, no deletion, no bypass list
  platform-dev-user is a platform team member who is NOT on the push list of platform-infra main (the "non-whitelisted writer" case)

Secrets: the admin password, user passwords and tokens are generated here and stored ONLY in cluster Secrets (`gitea/gitea-admin`,
`gitea/gitea-credentials`, `argocd/repo-*`). Nothing is printed. Running it again changes nothing (it prints `0 change(s)`).
"""
import argparse
import base64
import json
import secrets
import subprocess
import sys
import urllib.error
import urllib.request

sys.dont_write_bytecode = True

ORG = "zeal"
ADMIN = "zeal-admin"
IN_CLUSTER = "http://gitea-http.gitea.svc.cluster.local:3000"
REPOS = ["platform-infra", "payments-deploy", "shop-deploy"]
WRITERS = ["platform-user", "platform-dev-user", "payments-user", "shop-user"]
READERS = {"platform-infra": "argocd-platform-ro", "payments-deploy": "argocd-payments-ro", "shop-deploy": "argocd-shop-ro"}
TEAMS = {  # team -> (members, repositories)
    "platform": (["platform-user", "platform-dev-user"], ["platform-infra"]),
    "payments": (["payments-user"], ["payments-deploy"]),
    "shop": (["shop-user"], ["shop-deploy"]),
}
PUSHERS = {"platform-infra": ["platform-user"], "payments-deploy": ["payments-user"], "shop-deploy": ["shop-user"]}
TOKEN_NAME = "zeal-bootstrap"
SCOPES = {"write": ["write:repository", "read:user"], "read": ["read:repository", "read:user"]}
UNITS = {"repo.code": "write", "repo.issues": "write", "repo.pulls": "write", "repo.releases": "read", "repo.wiki": "none",
         "repo.ext_wiki": "none", "repo.ext_issues": "none", "repo.projects": "none", "repo.packages": "none", "repo.actions": "none"}


def repo_url(repo):
    return f"{IN_CLUSTER}/{ORG}/{repo}.git"


def gen():
    return secrets.token_urlsafe(24)


class Api:
    """Thin HTTP client. auth is ("basic", user, password), ("token", token) or None."""

    def __init__(self, base):
        self.base = base.rstrip("/")

    def req(self, method, path, body=None, auth=None):
        headers = {"Content-Type": "application/json", "Accept": "application/json"}
        if auth and auth[0] == "basic":
            headers["Authorization"] = "Basic " + base64.b64encode(f"{auth[1]}:{auth[2]}".encode()).decode()
        elif auth and auth[0] == "token":
            headers["Authorization"] = "token " + auth[1]
        r = urllib.request.Request(self.base + "/api/v1" + path, method=method, headers=headers,
                                   data=json.dumps(body).encode() if body is not None else None)
        try:
            with urllib.request.urlopen(r, timeout=30) as resp:
                raw = resp.read()
                return resp.status, (json.loads(raw) if raw else None)
        except urllib.error.HTTPError as e:
            raw = e.read()
            try:
                return e.code, json.loads(raw) if raw else None
            except ValueError:
                return e.code, None


class Kube:
    """Secrets through kubectl (KUBECONFIG comes from the environment). Secret values travel on stdin, never in argv."""

    def __init__(self, kubectl="kubectl"):
        self.kubectl = kubectl

    def _run(self, args, stdin=None):
        return subprocess.run([self.kubectl] + args, input=stdin, capture_output=True, text=True)

    def get_secret(self, ns, name):
        r = self._run(["-n", ns, "get", "secret", name, "-o", "json"])
        if r.returncode:
            return None
        d = json.loads(r.stdout).get("data") or {}
        return {k: base64.b64decode(v).decode() for k, v in d.items()}

    def put_secret(self, ns, name, data, labels=None):
        doc = {"apiVersion": "v1", "kind": "Secret", "type": "Opaque",
               "metadata": {"name": name, "namespace": ns, **({"labels": labels} if labels else {})},
               "data": {k: base64.b64encode(v.encode()).decode() for k, v in data.items()}}
        exists = self._run(["-n", ns, "get", "secret", name]).returncode == 0
        r = self._run(["replace" if exists else "create", "-f", "-"], json.dumps(doc))
        if r.returncode:
            raise RuntimeError(f"kubectl could not write secret {ns}/{name}: {r.stderr.strip().splitlines()[-1:]}")

    def create_admin(self):
        # the password is read from the pod's environment (a secretKeyRef), so it is not on any command line
        sh = ('gitea admin user create --admin --username "$ZEAL_ADMIN_USER" --password "$ZEAL_ADMIN_PASSWORD" '
              '--email "$ZEAL_ADMIN_USER@example.invalid" --must-change-password=false')
        r = self._run(["-n", "gitea", "exec", "deploy/gitea", "--", "env", f"ZEAL_ADMIN_USER={ADMIN}", "sh", "-c", sh])
        if r.returncode:
            raise RuntimeError("gitea admin user create failed: " + (r.stderr.strip().splitlines() or ["?"])[-1])


class Setup:
    def __init__(self, api, kube, log=print):
        self.api, self.kube, self.log = api, kube, log
        self.changes = 0
        self.trace = False
        self.admin = None
        self.creds = {}

    # ---- plumbing
    def call(self, method, path, body=None, auth=None, ok=(200, 201, 204), allow=()):
        st, data = self.api.req(method, path, body, auth or self.admin)
        if st not in ok and st not in allow:
            raise RuntimeError(f"{method} {path} -> {st} {json.dumps(data)[:200] if data else ''}")
        if method != "GET" and st in ok:
            self.changes += 1
            if self.trace:
                self.log(f"change: {method} {path}")
        return st, data

    def get(self, path, auth=None):
        st, data = self.api.req("GET", path, None, auth or self.admin)
        return st, data

    def save_creds(self):
        self.kube.put_secret("gitea", "gitea-credentials", self.creds)

    # ---- steps
    def ensure_admin(self):
        s = self.kube.get_secret("gitea", "gitea-admin")
        if not s or not s.get("password"):
            raise RuntimeError("secret gitea/gitea-admin is missing: run `gitea_setup.py secrets` first")
        self.admin = ("basic", ADMIN, s["password"])
        st, _ = self.get(f"/users/{ADMIN}")
        if st == 200:
            return
        self.kube.create_admin()
        self.changes += 1
        st, _ = self.get(f"/users/{ADMIN}")
        if st != 200:
            raise RuntimeError("the admin user could not be created")

    def ensure_org(self):
        st, _ = self.get(f"/orgs/{ORG}")
        if st == 404:
            self.call("POST", "/orgs", {"username": ORG, "visibility": "private", "repo_admin_change_team_access": False})

    def ensure_user(self, name, kind):
        pw = self.creds.get(f"{name}.password")
        fresh = pw is None
        if fresh:
            pw = gen()
        st, _ = self.get(f"/users/{name}")
        if st == 404:
            self.call("POST", "/admin/users", {"username": name, "email": f"{name}@example.invalid", "password": pw, "must_change_password": False,
                                               "restricted": True, "visibility": "private", "send_notify": False})
        elif fresh:  # the user exists but the password is unknown (credentials Secret lost): set a new one
            self.call("PATCH", f"/admin/users/{name}", {"login_name": name, "source_id": 0, "password": pw, "must_change_password": False,
                                                        "restricted": True})
        if fresh:
            self.creds[f"{name}.password"] = pw
            self.save_creds()
        tok = self.creds.get(f"{name}.token")
        if tok:
            st, d = self.get("/user", ("token", tok))
            if st == 200 and d and d.get("login") == name:
                return
        self.call("DELETE", f"/users/{name}/tokens/{TOKEN_NAME}", auth=("basic", name, pw), allow=(404,), ok=(204,))
        _, d = self.call("POST", f"/users/{name}/tokens", {"name": TOKEN_NAME, "scopes": SCOPES[kind]}, auth=("basic", name, pw))
        self.creds[f"{name}.token"] = d["sha1"]
        self.save_creds()

    def ensure_repo(self, repo):
        st, _ = self.get(f"/repos/{ORG}/{repo}")
        if st == 404:
            self.call("POST", f"/orgs/{ORG}/repos", {"name": repo, "private": True, "default_branch": "main", "auto_init": False,
                                                       "description": f"{repo} (kind demo, ADR 0020)"})

    def team_id(self, name):
        st, teams = self.get(f"/orgs/{ORG}/teams?limit=50")
        for t in teams or []:
            if t["name"] == name:
                return t["id"]
        _, t = self.call("POST", f"/orgs/{ORG}/teams", {"name": name, "description": f"{name} team (ADR 0020)", "permission": "write",
                                                         "includes_all_repositories": False, "can_create_org_repo": False, "units_map": UNITS})
        return t["id"]

    def ensure_team(self, name, members, repos):
        tid = self.team_id(name)
        _, have = self.get(f"/teams/{tid}/members")
        have = {m["login"] for m in have or []}
        for m in sorted(set(members) - have):
            self.call("PUT", f"/teams/{tid}/members/{m}")
        for m in sorted(have - set(members)):
            self.call("DELETE", f"/teams/{tid}/members/{m}")
        _, have = self.get(f"/teams/{tid}/repos")
        have = {r["name"] for r in have or []}
        for r in sorted(set(repos) - have):
            self.call("PUT", f"/teams/{tid}/repos/{ORG}/{r}")
        for r in sorted(have - set(repos)):
            self.call("DELETE", f"/teams/{tid}/repos/{ORG}/{r}")

    def ensure_readers(self, repo, reader):
        _, have = self.get(f"/repos/{ORG}/{repo}/collaborators")
        have = {c["login"] for c in have or []}
        if reader not in have:
            self.call("PUT", f"/repos/{ORG}/{repo}/collaborators/{reader}", {"permission": "read"})
        for c in sorted(have - {reader}):
            self.call("DELETE", f"/repos/{ORG}/{repo}/collaborators/{c}")

    def protection_body(self, repo):
        return {"rule_name": "main", "enable_push": True, "enable_push_whitelist": True, "push_whitelist_usernames": PUSHERS[repo],
                "push_whitelist_teams": [], "push_whitelist_deploy_keys": False, "enable_force_push": False,
                "enable_force_push_allowlist": False, "enable_merge_whitelist": False, "required_approvals": 0,
                "enable_status_check": False, "block_on_rejected_reviews": True, "dismiss_stale_approvals": True, "enable_bypass_allowlist": False}

    def ensure_protection(self, repo):
        want = self.protection_body(repo)
        _, rules = self.get(f"/repos/{ORG}/{repo}/branch_protections")
        cur = next((r for r in rules or [] if r.get("rule_name") == "main" or r.get("branch_name") == "main"), None)
        if cur is not None:
            same = (cur.get("enable_push") and cur.get("enable_push_whitelist") and sorted(cur.get("push_whitelist_usernames") or []) == sorted(want["push_whitelist_usernames"])
                    and not cur.get("enable_force_push") and not cur.get("enable_bypass_allowlist"))
            if same:
                return
            self.call("DELETE", f"/repos/{ORG}/{repo}/branch_protections/{cur.get('rule_name') or 'main'}")
        self.call("POST", f"/repos/{ORG}/{repo}/branch_protections", want)

    def ensure_argocd_secret(self, repo):
        reader = READERS[repo]
        data = {"type": "git", "url": repo_url(repo), "username": reader, "password": self.creds[f"{reader}.token"]}
        if self.kube.get_secret("argocd", f"repo-{repo}") == data:
            return
        self.kube.put_secret("argocd", f"repo-{repo}", data, {"argocd.argoproj.io/secret-type": "repository"})
        self.changes += 1

    def run(self):
        self.ensure_admin()
        self.creds = self.kube.get_secret("gitea", "gitea-credentials") or {}
        self.ensure_org()
        for u in WRITERS:
            self.ensure_user(u, "write")
        for u in READERS.values():
            self.ensure_user(u, "read")
        for r in REPOS:
            self.ensure_repo(r)
        for t, (members, repos) in TEAMS.items():
            self.ensure_team(t, members, repos)
        for r in REPOS:
            self.ensure_readers(r, READERS[r])
            self.ensure_protection(r)
            self.ensure_argocd_secret(r)
        self.verify_org_members()
        self.log(f"gitea setup: {self.changes} change(s)")
        return self.changes

    def verify_org_members(self):
        """Nobody but the admin and the team users may be in the organization (the Owners team in particular)."""
        _, ms = self.get(f"/orgs/{ORG}/members?limit=50")
        have = {m["login"] for m in ms or []}
        want = {ADMIN} | set(WRITERS)
        if not have <= want:
            raise RuntimeError(f"unexpected organization members: {sorted(have - want)}")


def cmd_secrets(kube):
    if kube.get_secret("gitea", "gitea-admin"):
        print("secret gitea/gitea-admin exists: unchanged")
        return
    kube.put_secret("gitea", "gitea-admin", {"password": gen()})
    print("secret gitea/gitea-admin generated (read it with kubectl; it is not in Git)")


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("cmd", choices=["secrets", "configure"])
    p.add_argument("--url", help="Gitea base URL reachable from here (a kubectl port-forward)")
    p.add_argument("--kubectl", default="kubectl")
    p.add_argument("--trace", action="store_true", help="print the method and path of every change made (never bodies or secrets)")
    a = p.parse_args(argv)
    import os
    from urllib.parse import urlparse
    if a.url and urlparse(a.url).hostname not in ("127.0.0.1", "localhost"):
        p.error("--url must be a local port-forward (127.0.0.1)")
    if not os.environ.get("KUBECONFIG"):
        p.error("KUBECONFIG must be set explicitly (the kind demo's own file), never the ambient kubeconfig")
    kube = Kube(a.kubectl)
    if a.cmd == "secrets":
        cmd_secrets(kube)
        return 0
    if not a.url:
        p.error("configure needs --url")
    s = Setup(Api(a.url), kube)
    s.trace = a.trace
    s.run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
