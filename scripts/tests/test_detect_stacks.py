import json, subprocess, sys, tempfile, unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "detect_stacks.py"


def make_tree(root: Path):
    def w(rel, text="x"):
        p = root / rel; p.parent.mkdir(parents=True, exist_ok=True); p.write_text(text)
    w("modules/a/main.tf"); w("modules/b/main.tf", 'module "a" { source = "../a" }')
    w("modules/c/main.tf")
    for stack, uses in {"live/_org": "../../modules/a", "live/non-prod/sandbox/net": "../../../../modules/b",
                        "live/prod/core/net": "../../../../modules/c", "live/shared/tooling/state": "../../../../modules/c"}.items():
        w(f"{stack}/versions.tf"); w(f"{stack}/main.tf", f'module "m" {{ source = "{uses}" }}')
        w(f"{stack}/ci.json", json.dumps({"account_id": "123456789012", "region": "eu-central-1"}))


def run(root, changed, *flags, ok=True):
    r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--root", str(root), *flags], input="\n".join(changed), capture_output=True, text=True)
    if ok:
        assert r.returncode == 0, r.stderr
        return [(s["env"], s["path"]) for s in json.loads(r.stdout)]
    return r


class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory(); self.root = Path(self.d.name); make_tree(self.root)

    def tearDown(self):
        self.d.cleanup()

    def test_docs_only_changes_nothing(self):
        self.assertEqual(run(self.root, ["docs/PLAN.md", "docs/adr/0001.md"]), [])

    def test_file_in_stack_selects_that_stack_only(self):
        self.assertEqual(run(self.root, ["live/prod/core/net/main.tf"]), [("prod", "live/prod/core/net")])

    def test_module_change_selects_every_consumer_including_transitive(self):
        got = run(self.root, ["modules/a/main.tf"])
        self.assertEqual(sorted(p for _, p in got), ["live/_org", "live/non-prod/sandbox/net"])  # _org direct, sandbox via module b

    def test_shared_module_hits_org_and_prod_with_org_first(self):
        self.assertEqual(run(self.root, ["modules/c/main.tf"]), [("tooling", "live/shared/tooling/state"), ("prod", "live/prod/core/net")])

    def test_pipeline_change_runs_everything(self):
        self.assertEqual(len(run(self.root, [".github/workflows/apply.yml"])), 4)
        self.assertEqual(len(run(self.root, ["scripts/ci-plan.sh"])), 4)

    def test_environment_derivation_and_order(self):
        envs = [e for e, _ in run(self.root, [], "--all")]
        self.assertEqual(envs, ["org", "tooling", "nonprod", "prod"])

    def test_placeholder_account_is_refused_unless_allowed(self):
        (self.root / "live/prod/core/net/ci.json").write_text('{"account_id":"000000000000","region":"eu-central-1"}')
        r = run(self.root, ["live/prod/core/net/main.tf"], ok=False)
        self.assertNotEqual(r.returncode, 0); self.assertIn("placeholder", r.stderr)
        self.assertEqual(run(self.root, ["live/prod/core/net/main.tf"], "--allow-placeholder"), [("prod", "live/prod/core/net")])

    def test_bad_account_id_and_missing_ci_json_fail(self):
        (self.root / "live/prod/core/net/ci.json").write_text('{"account_id":"12","region":"eu-central-1"}')
        self.assertNotEqual(run(self.root, ["live/prod/core/net/main.tf"], ok=False).returncode, 0)
        (self.root / "live/prod/core/net/ci.json").unlink()
        self.assertNotEqual(run(self.root, ["live/prod/core/net/main.tf"], ok=False).returncode, 0)

    def test_stack_without_versions_tf_is_still_a_stack(self):
        (self.root / "live/prod/core/net/versions.tf").unlink()
        self.assertIn(("prod", "live/prod/core/net"), run(self.root, [], "--all"))

    def test_manual_apply_flag_is_passed_through(self):
        (self.root / "live/shared/tooling/state/ci.json").write_text('{"account_id":"123456789012","region":"eu-central-1","apply":"manual"}')
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--root", str(self.root), "--all"], input="", capture_output=True, text=True)
        got = {s["path"]: s["apply"] for s in json.loads(r.stdout)}
        self.assertEqual(got["live/shared/tooling/state"], "manual"); self.assertEqual(got["live/prod/core/net"], "ci")

    def test_ci_skip_only_for_the_allowlisted_non_aws_stack(self):
        d = self.root / "live/shared/github"; d.mkdir(parents=True)
        (d / "ci.json").write_text('{"ci":"skip"}'); (d / "main.tf").write_text('provider "github" {}\n')
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--root", str(self.root), "--all"], input="", capture_output=True, text=True)
        got = {s["path"] for s in json.loads(r.stdout)}
        self.assertNotIn("live/shared/github", got); self.assertIn("live/prod/core/net", got); self.assertIn("excluded from CI", r.stderr)

    def test_ci_skip_cannot_hide_an_arbitrary_or_aws_stack(self):
        (self.root / "live/prod/core/net/ci.json").write_text('{"ci":"skip"}')
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--root", str(self.root), "--all"], input="", capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0); self.assertIn("ci=skip is only allowed", r.stderr + r.stdout)
        d = self.root / "live/shared/github"; d.mkdir(parents=True)
        (d / "ci.json").write_text('{"ci":"skip"}'); (d / "main.tf").write_text('provider "aws" {}\n')
        (self.root / "live/prod/core/net/ci.json").write_text('{"account_id":"123456789012","region":"eu-central-1"}')
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--root", str(self.root), "--all"], input="", capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0); self.assertIn("aws provider", r.stderr + r.stdout)

    def test_invalid_apply_mode_fails(self):
        (self.root / "live/prod/core/net/ci.json").write_text('{"account_id":"123456789012","region":"eu-central-1","apply":"yolo"}')
        self.assertNotEqual(run(self.root, ["live/prod/core/net/main.tf"], ok=False).returncode, 0)

    def add_team_stack(self, stack="live/non-prod/sandbox/payments/uploads"):
        w = self.root / stack; w.mkdir(parents=True)
        (w / "_platform.tf").write_text("x"); (w / "ci.json").write_text('{"account_id":"123456789012","region":"eu-central-1"}')
        (w / "main.tf").write_text('module "b" { source = "git::https://github.com/jkishor123/platform-infra.git//modules/c?ref=c-v1.0.0" }')

    def test_team_stack_is_a_stack_in_the_nonprod_environment(self):
        self.add_team_stack()
        self.assertIn(("nonprod", "live/non-prod/sandbox/payments/uploads"), run(self.root, [], "--all"))
        self.assertEqual(run(self.root, ["live/non-prod/sandbox/payments/uploads/main.tf"]), [("nonprod", "live/non-prod/sandbox/payments/uploads")])

    def test_team_stack_needs_ci_json_like_any_other(self):
        self.add_team_stack(); (self.root / "live/non-prod/sandbox/payments/uploads/ci.json").unlink()
        (self.root / "live/non-prod/sandbox/payments/uploads/versions.tf").write_text("x")  # found via versions.tf, then refused: no ci.json
        self.assertNotEqual(run(self.root, ["live/non-prod/sandbox/payments/uploads/main.tf"], ok=False).returncode, 0)

    def test_a_module_change_does_not_select_a_stack_pinned_by_git_tag(self):
        # Team stacks pin modules by tag, so a change to modules/c on a branch must not re-plan them; only a change inside the stack does.
        self.add_team_stack()
        got = [p for _, p in run(self.root, ["modules/c/main.tf"])]
        self.assertNotIn("live/non-prod/sandbox/payments/uploads", got); self.assertIn("live/prod/core/net", got)

    def test_team_stack_with_placeholder_account_is_refused_unless_allowed(self):
        self.add_team_stack()
        (self.root / "live/non-prod/sandbox/payments/uploads/ci.json").write_text('{"account_id":"000000000000","region":"eu-central-1"}')
        self.assertNotEqual(run(self.root, ["live/non-prod/sandbox/payments/uploads/main.tf"], ok=False).returncode, 0)
        self.assertEqual(run(self.root, ["live/non-prod/sandbox/payments/uploads/main.tf"], "--allow-placeholder"), [("nonprod", "live/non-prod/sandbox/payments/uploads")])

    def test_unknown_layout_fails_closed(self):
        (self.root / "live/weird/x").mkdir(parents=True)
        for n, t in {"versions.tf": "x", "ci.json": '{"account_id":"123456789012","region":"eu-central-1"}'}.items():
            (self.root / "live/weird/x" / n).write_text(t)
        self.assertNotEqual(run(self.root, ["live/weird/x/a.tf"], ok=False).returncode, 0)


if __name__ == "__main__":
    unittest.main()
