import sys

sys.dont_write_bytecode = True
import importlib.util
import re
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("gitea_setup", REPO / "local" / "gitea_setup.py")
gs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gs)


class FakeGitea:
    """An in-memory model of the Gitea API calls local/gitea_setup.py makes (no network). Records every mutating call."""

    def __init__(self):
        self.users, self.passwords, self.tokens = {gs.ADMIN: "x"}, {}, {}
        self.org, self.teams, self.repos, self.collab, self.prot = False, {}, set(), {}, {}
        self.team_members, self.team_repos, self.next_id, self.mutations = {}, {}, 1, []

    def _who(self, auth):
        if auth and auth[0] == "token":
            return next((u for u, t in self.tokens.items() if t == auth[1]), None)
        return auth[1] if auth else None

    def req(self, method, path, body=None, auth=None):
        if method != "GET":
            self.mutations.append((method, path))
        p = path.split("?")[0]
        m = lambda rx: re.fullmatch(rx, p)
        if method == "GET" and p == "/user":
            u = self._who(auth)
            return (200, {"login": u}) if u in self.users else (401, None)
        if p == "/orgs" and method == "POST":
            self.org = True
            return 201, {}
        if method == "GET" and p == f"/orgs/{gs.ORG}":
            return (200, {}) if self.org else (404, None)
        if method == "GET" and p == f"/orgs/{gs.ORG}/members":
            names = {gs.ADMIN} | {u for ms in self.team_members.values() for u in ms}
            return 200, [{"login": n} for n in sorted(names)]
        if (x := m(r"/users/([^/]+)")) and method == "GET":
            return (200, {}) if x[1] in self.users else (404, None)
        if p == "/admin/users" and method == "POST":
            self.users[body["username"]] = 1
            self.passwords[body["username"]] = body["password"]
            return 201, {}
        if (x := m(r"/admin/users/([^/]+)")) and method == "PATCH":
            self.passwords[x[1]] = body["password"]
            return 200, {}
        if (x := m(r"/users/([^/]+)/tokens/([^/]+)")) and method == "DELETE":
            if self.passwords.get(x[1]) != auth[2]:
                return 401, None
            return (204, None) if self.tokens.pop(x[1], None) else (404, None)
        if (x := m(r"/users/([^/]+)/tokens")) and method == "POST":
            if self.passwords.get(x[1]) != auth[2]:
                return 401, None
            self.tokens[x[1]] = f"tok-{x[1]}-{len(self.mutations)}"
            return 201, {"sha1": self.tokens[x[1]]}
        if p == f"/orgs/{gs.ORG}/teams" and method == "GET":
            return 200, [{"name": n, "id": i} for n, i in self.teams.items()]
        if p == f"/orgs/{gs.ORG}/teams" and method == "POST":
            self.teams[body["name"]] = self.next_id
            self.team_members[self.next_id], self.team_repos[self.next_id] = set(), set()
            self.next_id += 1
            return 201, {"id": self.teams[body["name"]]}
        if (x := m(r"/teams/(\d+)/members")) and method == "GET":
            return 200, [{"login": u} for u in sorted(self.team_members[int(x[1])])]
        if (x := m(r"/teams/(\d+)/members/([^/]+)")):
            (self.team_members[int(x[1])].add if method == "PUT" else self.team_members[int(x[1])].discard)(x[2])
            return 204, None
        if (x := m(r"/teams/(\d+)/repos")) and method == "GET":
            return 200, [{"name": r} for r in sorted(self.team_repos[int(x[1])])]
        if (x := m(rf"/teams/(\d+)/repos/{gs.ORG}/([^/]+)")):
            (self.team_repos[int(x[1])].add if method == "PUT" else self.team_repos[int(x[1])].discard)(x[2])
            return 204, None
        if (x := m(rf"/repos/{gs.ORG}/([^/]+)")) and method == "GET":
            return (200, {}) if x[1] in self.repos else (404, None)
        if p == f"/orgs/{gs.ORG}/repos" and method == "POST":
            self.repos.add(body["name"])
            return 201, {}
        if (x := m(rf"/repos/{gs.ORG}/([^/]+)/collaborators")) and method == "GET":
            return 200, [{"login": u} for u in sorted(self.collab.get(x[1], set()))]
        if (x := m(rf"/repos/{gs.ORG}/([^/]+)/collaborators/([^/]+)")):
            s = self.collab.setdefault(x[1], set())
            (s.add if method == "PUT" else s.discard)(x[2])
            return 204, None
        if (x := m(rf"/repos/{gs.ORG}/([^/]+)/branch_protections")):
            if method == "GET":
                return 200, list(self.prot.get(x[1], {}).values())
            self.prot.setdefault(x[1], {})[body["rule_name"]] = dict(body)
            return 201, {}
        if (x := m(rf"/repos/{gs.ORG}/([^/]+)/branch_protections/([^/]+)")) and method == "DELETE":
            self.prot.get(x[1], {}).pop(x[2], None)
            return 204, None
        raise AssertionError(f"fake gitea: unhandled {method} {path}")


class FakeKube:
    def __init__(self):
        self.s, self.admin_created = {}, 0
        self.s[("gitea", "gitea-admin")] = {"password": "admin-pw"}

    def get_secret(self, ns, name):
        v = self.s.get((ns, name))
        return dict(v) if v is not None else None

    def put_secret(self, ns, name, data, labels=None):
        self.s[(ns, name)] = dict(data)

    def create_admin(self):
        self.admin_created += 1


def run(api, kube):
    logs = []
    n = gs.Setup(api, kube, log=logs.append).run()
    return n, logs


class SetupTests(unittest.TestCase):
    def setUp(self):
        self.api, self.kube = FakeGitea(), FakeKube()
        self.api.users.pop(gs.ADMIN)  # the admin does not exist yet: create_admin is exercised
        orig = self.kube.create_admin

        def make():
            orig()
            self.api.users[gs.ADMIN] = 1

        self.kube.create_admin = make

    def test_fresh_run_builds_the_permission_matrix(self):
        n, _ = run(self.api, self.kube)
        self.assertGreater(n, 10)
        ids = self.api.teams
        members = {t: self.api.team_members[i] for t, i in ids.items()}
        repos = {t: self.api.team_repos[i] for t, i in ids.items()}
        self.assertEqual(members, {"platform": {"platform-user", "platform-dev-user"}, "payments": {"payments-user"}, "shop": {"shop-user"}})
        self.assertEqual(repos, {"platform": {"platform-infra"}, "payments": {"payments-deploy"}, "shop": {"shop-deploy"}})
        # a team user is a member of exactly one team, and no team sees another team's repository
        for u in gs.WRITERS:
            self.assertEqual(sum(u in m for m in members.values()), 1)

    def test_argocd_credentials_are_read_only_and_one_per_repository(self):
        run(self.api, self.kube)
        for repo, reader in gs.READERS.items():
            sec = self.kube.s[("argocd", f"repo-{repo}")]
            self.assertEqual(sec["url"], gs.repo_url(repo))
            self.assertEqual(sec["username"], reader)
            self.assertEqual(self.api.collab[repo], {reader})
            self.assertNotIn(reader, sum(map(list, self.api.team_members.values()), []))
        self.assertEqual({k for k in self.kube.s if k[0] == "argocd"}, {("argocd", f"repo-{r}") for r in gs.REPOS})

    def test_read_tokens_cannot_have_write_scope(self):
        self.assertEqual(gs.SCOPES["read"], ["read:repository", "read:user"])
        self.assertNotIn("write:repository", gs.SCOPES["read"])

    def test_main_is_protected_everywhere(self):
        run(self.api, self.kube)
        for repo in gs.REPOS:
            r = self.api.prot[repo]["main"]
            self.assertFalse(r["enable_force_push"])
            self.assertFalse(r["enable_bypass_allowlist"])
            self.assertEqual(r["push_whitelist_usernames"], gs.PUSHERS[repo])
        self.assertNotIn("platform-dev-user", gs.PUSHERS["platform-infra"])  # a platform writer who may not push main

    def test_second_run_changes_nothing(self):
        run(self.api, self.kube)
        self.api.mutations.clear()
        n, logs = run(self.api, self.kube)
        self.assertEqual((n, self.api.mutations), (0, []))
        self.assertEqual(logs, ["gitea setup: 0 change(s)"])
        self.assertEqual(self.kube.admin_created, 1)

    def test_drift_is_repaired(self):
        run(self.api, self.kube)
        self.api.team_members[self.api.teams["payments"]].add("shop-user")      # a stray member
        self.api.team_repos[self.api.teams["shop"]].add("payments-deploy")      # a team that gained a repo
        self.api.collab["shop-deploy"].add("payments-user")                     # a stray collaborator
        self.api.prot["platform-infra"]["main"]["enable_force_push"] = True     # force push switched on
        self.api.prot["payments-deploy"]["main"]["push_whitelist_usernames"] = ["payments-user", "shop-user"]
        n, _ = run(self.api, self.kube)
        self.assertGreaterEqual(n, 5)
        self.assertEqual(self.api.team_members[self.api.teams["payments"]], {"payments-user"})
        self.assertEqual(self.api.team_repos[self.api.teams["shop"]], {"shop-deploy"})
        self.assertEqual(self.api.collab["shop-deploy"], {"argocd-shop-ro"})
        self.assertFalse(self.api.prot["platform-infra"]["main"]["enable_force_push"])
        self.assertEqual(self.api.prot["payments-deploy"]["main"]["push_whitelist_usernames"], ["payments-user"])
        self.api.mutations.clear()
        self.assertEqual(run(self.api, self.kube)[0], 0)

    def test_lost_credentials_secret_is_regenerated_and_argo_follows(self):
        run(self.api, self.kube)
        old = self.kube.s[("argocd", "repo-payments-deploy")]["password"]
        del self.kube.s[("gitea", "gitea-credentials")]
        n, _ = run(self.api, self.kube)
        self.assertGreater(n, 5)
        new = self.kube.s[("argocd", "repo-payments-deploy")]["password"]
        self.assertNotEqual(old, new)
        self.assertEqual(new, self.api.tokens["argocd-payments-ro"])
        self.assertEqual(run(self.api, self.kube)[0], 0)

    def test_revoked_token_is_replaced(self):
        run(self.api, self.kube)
        del self.api.tokens["payments-user"]
        self.assertGreaterEqual(run(self.api, self.kube)[0], 1)
        self.assertEqual(self.kube.s[("gitea", "gitea-credentials")]["payments-user.token"], self.api.tokens["payments-user"])

    def test_stray_org_member_is_refused(self):
        run(self.api, self.kube)
        self.api.team_members[self.api.teams["shop"]].add("intruder")
        # the team repair removes it from the team, so inject it as an org member another way
        orig = self.api.req

        def req(method, path, body=None, auth=None):
            st, d = orig(method, path, body, auth)
            if method == "GET" and path.startswith(f"/orgs/{gs.ORG}/members"):
                d = d + [{"login": "intruder"}]
            return st, d

        self.api.req = req
        with self.assertRaises(RuntimeError):
            run(self.api, self.kube)

    def test_secrets_are_not_logged(self):
        _, logs = run(self.api, self.kube)
        blob = "\n".join(logs)
        for v in list(self.api.passwords.values()) + list(self.api.tokens.values()) + ["admin-pw"]:
            self.assertNotIn(v, blob)

    def test_missing_admin_secret_is_an_error(self):
        del self.kube.s[("gitea", "gitea-admin")]
        with self.assertRaises(RuntimeError):
            run(self.api, self.kube)

    def test_secrets_command_is_idempotent(self):
        k = FakeKube()
        del k.s[("gitea", "gitea-admin")]
        gs.cmd_secrets(k)
        first = k.s[("gitea", "gitea-admin")]["password"]
        gs.cmd_secrets(k)
        self.assertEqual(k.s[("gitea", "gitea-admin")]["password"], first)
        self.assertGreaterEqual(len(first), 24)


if __name__ == "__main__":
    unittest.main()
