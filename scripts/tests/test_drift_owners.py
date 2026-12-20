import sys

sys.dont_write_bytecode = True
import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "drift_owners.py"
spec = importlib.util.spec_from_file_location("drift_owners", SCRIPT)
do = importlib.util.module_from_spec(spec)
spec.loader.exec_module(do)

CODEOWNERS = """* @o/platform-team
/live/_org/ @o/platform-team @o/security-team
/live/shared/ @o/platform-team @o/security-team
/live/non-prod/ @o/platform-team @o/security-team
/live/non-prod/sandbox/payments/ @o/payments-team
/live/non-prod/sandbox/shop/ @o/shop-team  # trailing comment
**/ci.json @o/security-team @o/platform-team
"""
PAY = "live/non-prod/sandbox/payments/uploads"


def rules(text=CODEOWNERS):
    return do.cts.parse_codeowners(text)


def run_cli(*args, cwd=None):
    return subprocess.run([sys.executable, "-I", str(SCRIPT), *args], capture_output=True, text=True, cwd=cwd)


class Routing(unittest.TestCase):
    def test_team_stack_goes_to_the_team_alone(self):
        self.assertEqual(do.route(rules(), PAY), ("team", ["@o/payments-team"]))
        self.assertEqual(do.route(rules(), "live/non-prod/sandbox/shop/media"), ("team", ["@o/shop-team"]))

    def test_platform_layers_go_to_platform_and_security(self):
        for s in ("live/_org", "live/_org/alerts", "live/shared/tooling/state", "live/non-prod/staging/network", "live/non-prod/sandbox/network"):
            with self.subTest(s):
                self.assertEqual(do.route(rules(), s), ("platform", ["@o/platform-team", "@o/security-team"]))

    def test_negative_control_last_match_wins_not_first(self):
        # Same rules, team entry placed BEFORE the broad non-prod rule: the broad rule now wins, so the router must say platform.
        flipped = CODEOWNERS.replace("/live/non-prod/ @o/platform-team @o/security-team\n", "") + "/live/non-prod/ @o/platform-team @o/security-team\n"
        self.assertEqual(do.route(rules(flipped), PAY)[0], "platform")
        # and the real order routes to the team (a first-match parser would give platform here)
        self.assertEqual(do.route(rules(), PAY)[0], "team")

    def test_negative_control_a_team_is_not_routed_to_platform(self):
        kind, owners = do.route(rules(), PAY)
        self.assertNotIn("@o/platform-team", owners)
        self.assertNotIn("@o/security-team", owners)

    def test_unowned_when_no_rule_matches(self):
        self.assertEqual(do.route(rules("/live/_org/ @o/platform-team\n"), PAY), ("unowned", []))
        self.assertEqual(do.route([], PAY), ("unowned", []))

    def test_email_and_garbage_owners_are_dropped(self):
        txt = "* @o/platform-team\n/live/non-prod/ someone@ztask.com @o/x-team `$(id)` @bad/team/extra\n"
        self.assertEqual(do.route(rules(txt), PAY), ("team", ["@o/x-team"]))

    def test_bad_input_is_refused(self):
        for bad in ("", "modules/storage/s3-bucket", "live/../etc", "live/./x", "live/a b", "live/x;id", "live/x\ny", "/live/x", "live/$(id)", "live/a/../b"):
            with self.subTest(bad):
                with self.assertRaises(ValueError):
                    do.route(rules(), bad)

    def test_trailing_newline_is_not_accepted(self):
        with self.assertRaises(ValueError):
            do.route(rules(), PAY + "\n")


class Cli(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.co = Path(self.d.name) / "CODEOWNERS"
        self.co.write_text(CODEOWNERS)

    def tearDown(self):
        self.d.cleanup()

    def test_markdown_and_json(self):
        r = run_cli("--codeowners", str(self.co), PAY)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "Owners (owning team): @o/payments-team")
        r = run_cli("--codeowners", str(self.co), "--format", "json", "live/_org")
        self.assertEqual(json.loads(r.stdout), {"kind": "platform", "owners": ["@o/platform-team", "@o/security-team"]})

    def test_missing_codeowners_file_is_unowned_not_a_crash(self):
        r = run_cli("--codeowners", str(Path(self.d.name) / "nope"), PAY)
        self.assertEqual(r.returncode, 0)
        self.assertIn("none found", r.stdout)

    def test_bad_input_exit_2_and_no_stdout(self):
        r = run_cli("--codeowners", str(self.co), "live/../x")
        self.assertEqual(r.returncode, 2)
        self.assertEqual(r.stdout, "")


class Repository(unittest.TestCase):
    """The real CODEOWNERS and the real stacks: every stack the nightly job plans gets an owner, team stacks go to their team."""

    def test_every_real_stack_has_an_owner_and_team_stacks_route_to_teams(self):
        co = do.cts.parse_codeowners((REPO / ".github" / "CODEOWNERS").read_text())
        spec2 = importlib.util.spec_from_file_location("detect_stacks", REPO / "scripts" / "detect_stacks.py")
        ds = importlib.util.module_from_spec(spec2)
        spec2.loader.exec_module(ds)
        stacks = ds.find_stacks(REPO)
        self.assertGreater(len(stacks), 10)
        team = 0
        for s in stacks:
            kind, owners = do.route(co, s)
            self.assertNotEqual(kind, "unowned", s)
            parts = s.split("/")
            is_team_path = len(parts) == 5 and parts[1] in ("non-prod", "prod") and parts[3] not in do.cts.PLATFORM_LAYERS
            self.assertEqual(kind == "team", is_team_path, f"{s}: {kind} {owners}")
            team += is_team_path
        self.assertGreaterEqual(team, 4)


if __name__ == "__main__":
    unittest.main()
