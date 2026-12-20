import sys

sys.dont_write_bytecode = True
import importlib.util
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("argocd_rbac_policy", REPO / "scripts" / "argocd_rbac_policy.py")
rp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rp)

PROJ = """apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata: {name: %s}
spec:
  roles:
    - name: deployer
      policies:
        - p, proj:%s:deployer, applications, get, %s/*, allow
      groups: [%s-team]
"""


class T(unittest.TestCase):
    def test_real_projects_produce_a_policy_per_team(self):
        out = rp.policy(REPO / "gitops/platform/projects")
        for team in ("payments", "shop"):
            self.assertIn(f"p, proj:{team}:deployer, applications, get, {team}/*, allow", out)
            self.assertIn(f"p, proj:{team}:deployer, applications, sync, {team}/*, allow", out)
            self.assertIn(f"g, {team}-team, proj:{team}:deployer", out)
        self.assertNotIn("delete", out)      # no create/delete/override for teams
        self.assertNotIn("create", out)

    def test_foreign_subject_line_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.yaml").write_text(PROJ % ("a", "b", "a", "a"))     # the role line names project b
            with self.assertRaises(ValueError):
                rp.policy(d)

    def test_malformed_line_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.yaml").write_text((PROJ % ("a", "a", "a", "a")).replace("get, a/*, allow", "get"))
            with self.assertRaises(ValueError):
                rp.policy(d)

    def test_projects_without_roles_add_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.yaml").write_text("apiVersion: argoproj.io/v1alpha1\nkind: AppProject\nmetadata: {name: a}\nspec: {}\n")
            self.assertEqual(rp.policy(d), "\n")


if __name__ == "__main__":
    unittest.main()
