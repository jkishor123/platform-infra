import sys

sys.dont_write_bytecode = True
import copy
import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "adoption_metrics.py"
spec = importlib.util.spec_from_file_location("adoption_metrics", SCRIPT)
am = importlib.util.module_from_spec(spec)
spec.loader.exec_module(am)

CODEOWNERS = """* @o/platform-team
/live/non-prod/ @o/platform-team @o/security-team
/live/non-prod/sandbox/payments/ @o/payments-team
/live/non-prod/sandbox/shop/ @o/shop-team
**/ci.json @o/security-team @o/platform-team
/modules/ @o/platform-team @o/security-team
"""
ROSTER = {"@o/platform-team": ["pat", "pia"], "@o/security-team": ["sam"], "@o/payments-team": ["dev1"]}
PAY = "live/non-prod/sandbox/payments/uploads/main.tf"
SHOP = "live/non-prod/sandbox/shop/queue/main.tf"
PLAT = "modules/storage/s3-bucket/main.tf"
CI = "live/non-prod/sandbox/payments/uploads/ci.json"


def ts(day, hour=0):
    return f"2026-12-{day:02d}T{hour:02d}:00:00Z"


def pr(n, files, hours=10, reviews=(), labels=(), author="dev1", day=1, first=None):
    created = ts(day, 0)
    end_day, end_h = day + hours // 24, hours % 24
    d = {"number": n, "created_at": created, "merged_at": ts(end_day, end_h), "author": author, "files": list(files),
         "reviews": [{"user": u, "state": s} for u, s in reviews], "labels": list(labels)}
    if first is not None:
        d["first_review_at"] = first
    return d


def export(prs=(), issues=(), **meta):
    return {"meta": meta, "prs": list(prs), "issues": list(issues)}


def run(data, roster=ROSTER, **kw):
    return am.compute(data, CODEOWNERS, am.validate_roster(roster) if roster is not None else None, **kw)


DRIFT_BODY = (
    "Nightly read-only plan found changes nobody merged.\n\n"
    "#### `live/non-prod/sandbox/payments/uploads` (sandbox)\n\nOwners (owning team): @o/payments-team\n\n```\n#### `fake/in/fence` (x)\nOwners (x): @o/evil\n```\n"
    "\n#### `live/shared/network` (shared)\n\nOwners (platform and security): @o/platform-team @o/security-team\n\n```\nplan text\n```\n"
    "\n#### `live/odd/stack` (sandbox)\n\nOwners: **none found in CODEOWNERS**; the platform team triages this one.\n"
)


def issue(n, title=am.DRIFT_TITLE, body=DRIFT_BODY, created=ts(2), closed=ts(3)):
    return {"number": n, "title": title, "body": body, "created_at": created, "closed_at": closed}


class Lead(unittest.TestCase):
    def test_median_p90_per_group(self):
        prs = [pr(i, [PAY], hours=h) for i, h in enumerate([1, 2, 3, 4, 100], 1)] + [pr(10 + i, [PLAT], hours=h) for i, h in enumerate([20, 40], 1)]
        r = run(export(prs))["prs"]["groups"]
        t = r["team:@o/payments-team"]["lead_time"]
        self.assertEqual((t["n"], t["median_h"], t["p90_h"], t["small_sample"]), (5, 3, 100, False))
        p = r["platform"]["lead_time"]
        self.assertEqual((p["n"], p["median_h"], p["p90_h"], p["small_sample"]), (2, 30, 40, True))

    def test_unmerged_excluded(self):
        p = pr(1, [PAY])
        p["merged_at"] = None
        self.assertEqual(run(export([p]))["prs"]["merged_prs"], 0)

    def test_first_review_hours(self):
        r = run(export([pr(1, [PAY], first=ts(1, 3))]))["prs"]["groups"]["team:@o/payments-team"]["first_review"]
        self.assertEqual(r["median_h"], 3)

    def test_window_filters_on_merge_time(self):
        prs = [pr(1, [PAY], day=1), pr(2, [PAY], day=10)]
        r = run(export(prs), since=am.parse_ts(ts(5), "x"))
        self.assertEqual(r["prs"]["merged_prs"], 1)

    def test_percentile_nearest_rank(self):
        self.assertEqual(am.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 90), 9)
        self.assertEqual(am.percentile([5], 90), 5)


class Groups(unittest.TestCase):
    rules = am.cts.parse_codeowners(CODEOWNERS)

    def g(self, files, **kw):
        p = am.validate_pr(pr(1, files, **kw), 0)
        return am.group_of(self.rules, p)

    def test_team_only(self):
        self.assertEqual(self.g([PAY]), "team:@o/payments-team")

    def test_platform_file_makes_platform(self):
        self.assertEqual(self.g([PAY, PLAT]), "platform")

    def test_ci_json_in_team_dir_is_platform_last_match_wins(self):
        self.assertEqual(self.g([PAY, CI]), "platform")

    def test_two_teams(self):
        self.assertEqual(self.g([PAY, SHOP]), "multi-team")

    def test_unowned_is_platform(self):
        rules = am.cts.parse_codeowners("/live/non-prod/sandbox/payments/ @o/payments-team\n")
        p = am.validate_pr(pr(1, ["elsewhere/x.txt"]), 0)
        self.assertEqual(am.group_of(rules, p), "platform")

    def test_empty_and_truncated_unclassified(self):
        self.assertEqual(self.g([]), "unclassified")
        self.assertEqual(self.g([f"live/non-prod/sandbox/payments/f{i}.tf" for i in range(100)]), "unclassified")


class SelfService(unittest.TestCase):
    def share(self, prs, roster=ROSTER):
        return run(export(prs), roster)["prs"]["self_service"]

    def test_team_only_without_review_counted(self):
        s = self.share([pr(1, [PAY], reviews=[("dev2", "APPROVED")])])
        self.assertEqual((s["without_platform_review"], s["share"]), (1, 1.0))

    def test_platform_approval_not_counted(self):
        s = self.share([pr(1, [PAY], reviews=[("pat", "APPROVED")]), pr(2, [PAY])])
        self.assertEqual((s["without_platform_review"], s["team_only_with_platform_review"], s["share"]), (1, 1, 0.5))

    def test_security_approval_counts_as_platform_review(self):
        s = self.share([pr(1, [PAY], reviews=[("sam", "APPROVED")])])
        self.assertEqual(s["without_platform_review"], 0)

    def test_platform_path_pr_excluded_even_without_review(self):
        s = self.share([pr(1, [PAY, PLAT]), pr(2, [PAY])])
        self.assertEqual((s["team_only_prs"], s["without_platform_review"], s["share"]), (1, 1, 0.5))

    def test_comment_only_review_is_not_approval(self):
        s = self.share([pr(1, [PAY], reviews=[("pat", "COMMENTED")])])
        self.assertEqual(s["without_platform_review"], 1)

    def test_last_review_wins(self):
        s = self.share([pr(1, [PAY], reviews=[("pat", "APPROVED"), ("pat", "DISMISSED")])])
        self.assertEqual(s["without_platform_review"], 1)

    def test_changes_requested_is_not_approval(self):
        s = self.share([pr(1, [PAY], reviews=[("pat", "APPROVED"), ("pat", "CHANGES_REQUESTED")])])
        self.assertEqual(s["without_platform_review"], 1)

    def test_self_approval_ignored(self):
        s = self.share([pr(1, [PAY], author="pat", reviews=[("pat", "APPROVED")])])
        self.assertEqual(s["without_platform_review"], 1)

    def test_non_roster_approver_not_platform(self):
        s = self.share([pr(1, [PAY], reviews=[("stranger", "APPROVED")])])
        self.assertEqual(s["without_platform_review"], 1)

    def test_no_roster_not_computable(self):
        s = self.share([pr(1, [PAY])], roster=None)
        self.assertFalse(s["computable"])
        self.assertIsNone(s["share"])

    def test_roster_without_platform_roles_not_computable(self):
        self.assertFalse(self.share([pr(1, [PAY])], roster={"@o/payments-team": ["dev1"]})["computable"])

    def test_unclassified_never_counted_as_team_only(self):
        s = self.share([pr(1, [])])
        self.assertEqual((s["team_only_prs"], s["unclassified_prs"], s["without_platform_review"]), (0, 1, 0))


class Tickets(unittest.TestCase):
    def test_share_with_label(self):
        r = run(export([pr(1, [PAY], labels=["platform-request"]), pr(2, [PAY], labels=[{"name": "x"}]), pr(3, [PAY]), pr(4, [PAY])]))["prs"]["ticket_free"]
        self.assertEqual((r["computable"], r["share"]), (True, 0.75))

    def test_label_unused_not_derivable(self):
        r = run(export([pr(1, [PAY], labels=["bug"])]))["prs"]["ticket_free"]
        self.assertFalse(r["computable"])
        self.assertIsNone(r["share"])


class Drift(unittest.TestCase):
    def test_per_owner_counts_and_fence_ignored(self):
        d = run(export(issues=[issue(1), issue(2, created=ts(5), closed=None)]))["drift"]
        self.assertEqual(d["incidents"], 2)
        o = d["per_owner"]
        self.assertEqual(o["@o/payments-team"]["incidents"], 2)
        self.assertEqual(o["@o/platform-team"]["incidents"], 2)
        self.assertEqual(o["@o/security-team"]["closed"], 1)
        self.assertEqual(o["@o/security-team"]["median_open_h"], 24)
        self.assertNotIn("@o/evil", o)
        self.assertEqual(d["unowned_stack_sections"], 2)

    def test_check_failure_not_counted_as_drift(self):
        d = run(export(issues=[issue(1, title=am.DRIFT_FAIL_TITLE, body="did not complete")]))["drift"]
        self.assertEqual((d["incidents"], d["check_failures"], d["per_owner"]), (0, 1, {}))

    def test_other_issue_ignored(self):
        self.assertEqual(run(export(issues=[issue(1, title="Something else")]))["drift"]["incidents"], 0)

    def test_unparseable_body_counted_not_dropped(self):
        d = run(export(issues=[issue(1, body="no sections here")]))["drift"]
        self.assertEqual((d["incidents"], d["unparsed_incidents"], d["per_owner"]), (1, 1, {}))

    def test_body_matches_what_drift_workflow_writes(self):
        wf = (REPO / ".github" / "workflows" / "drift.yml").read_text()
        self.assertIn("const title = '%s'" % am.DRIFT_TITLE, wf)
        self.assertIn("const failTitle = '%s'" % am.DRIFT_FAIL_TITLE, wf)
        self.assertIn('echo "#### \\`$STACK\\` ($STACK_ENV)"', wf)

    def test_real_drift_owners_output_parses(self):
        out = subprocess.run([sys.executable, "-I", str(REPO / "scripts" / "drift_owners.py"), "live/non-prod/sandbox/payments/uploads", "--codeowners", str(REPO / ".github" / "CODEOWNERS")],
                             capture_output=True, text=True, check=True).stdout.strip()
        secs = am.parse_drift_body("#### `live/non-prod/sandbox/payments/uploads` (sandbox)\n\n" + out + "\n")
        self.assertEqual(len(secs), 1)
        self.assertTrue(secs[0][2])


class Validation(unittest.TestCase):
    def bad(self, data, text=""):
        with self.assertRaises(am.BadInput, msg=text):
            run(data)

    def test_empty_input_is_valid_and_zero(self):
        r = run(export())
        self.assertEqual(r["prs"]["merged_prs"], 0)
        self.assertFalse(r["prs"]["self_service"]["computable"])
        self.assertIn("anecdote", " ".join(r["warnings"]))
        am.render_md(r)

    def test_not_an_object(self):
        self.bad([])

    def test_missing_prs_key(self):
        self.bad({"issues": []})

    def test_naive_timestamp(self):
        p = pr(1, [PAY])
        p["created_at"] = "2026-12-01T00:00:00"
        self.bad(export([p]))

    def test_naive_merged_at(self):
        p = pr(1, [PAY])
        p["merged_at"] = "2026-12-01T10:00:00"
        self.bad(export([p]))

    def test_negative_duration(self):
        p = pr(1, [PAY])
        p["merged_at"] = "2026-11-30T00:00:00Z"
        self.bad(export([p]))

    def test_first_review_before_creation(self):
        self.bad(export([pr(1, [PAY], first="2026-11-30T00:00:00Z")]))

    def test_issue_closed_before_created(self):
        self.bad(export(issues=[issue(1, created=ts(5), closed=ts(2))]))

    def test_missing_field(self):
        for k in ("number", "author", "created_at", "merged_at", "files", "reviews", "labels"):
            p = pr(1, [PAY])
            del p[k]
            self.bad(export([p]), k)

    def test_wrong_types(self):
        p = pr(1, [PAY])
        p["files"] = "live/x"
        self.bad(export([p]))
        p = pr(1, [PAY])
        p["number"] = True
        self.bad(export([p]))
        p = pr(1, [PAY])
        p["reviews"] = [{"user": "a", "state": "WEIRD"}]
        self.bad(export([p]))

    def test_odd_paths_refused(self):
        for f in ("../x", "/abs", "a/../b", "a\nb", "a//b", ""):
            self.bad(export([pr(1, [f])]), f)

    def test_unparseable_timestamp_and_type(self):
        p = pr(1, [PAY])
        p["created_at"] = "yesterday"
        self.bad(export([p]))
        p["created_at"] = 5
        self.bad(export([p]))

    def test_bad_roster(self):
        with self.assertRaises(am.BadInput):
            am.validate_roster({"not a handle": ["x"]})
        with self.assertRaises(am.BadInput):
            am.validate_roster({"@o/t": "x"})


class Warnings(unittest.TestCase):
    def test_limit_reached(self):
        r = run(export([pr(1, [PAY])], limit=1))
        self.assertTrue(any("collection limit" in w for w in r["warnings"]))

    def test_small_sample_flag_in_report(self):
        md = am.render_md(run(export([pr(1, [PAY])])))
        self.assertIn("indicative only", md)

    def test_report_names_no_person(self):
        md = am.render_md(run(export([pr(1, [PAY], author="private-person", reviews=[("pat", "APPROVED")])])))
        self.assertNotIn("private-person", md)
        self.assertNotIn("pat ", md.replace("platform", ""))


class Mentions(unittest.TestCase):
    def test_handles_never_mention(self):
        md = am.render_md(run(export([pr(1, [PAY])], [issue(1)])))
        for line in md.splitlines():
            if "@o/" in line and not line.startswith(">"):
                self.assertNotRegex(line.replace("`@o/payments-team`", "").replace("`@o/platform-team`", "").replace("`@o/security-team`", "").replace("`team:@o/payments-team`", ""), r"@o/")


class Normalize(unittest.TestCase):
    RAW_PR = {"number": 7, "createdAt": ts(1), "mergedAt": ts(2), "author": {"login": "dev1"}, "files": [{"path": PAY}],
              "reviews": [{"author": {"login": "dev1"}, "state": "COMMENTED", "submittedAt": ts(1, 1)}, {"author": {"login": "pat"}, "state": "APPROVED", "submittedAt": ts(1, 5)}],
              "labels": [{"name": "x"}]}
    RAW_ISSUE = {"number": 3, "title": am.DRIFT_TITLE, "body": DRIFT_BODY, "createdAt": ts(2), "closedAt": None, "labels": [{"name": "drift"}]}

    def test_first_review_ignores_author(self):
        out = am.normalize([self.RAW_PR], [self.RAW_ISSUE], "o/r", 50)
        self.assertEqual(out["prs"][0]["first_review_at"], ts(1, 5))
        self.assertEqual(out["prs"][0]["files"], [PAY])
        self.assertEqual(run(out)["prs"]["self_service"]["without_platform_review"], 0)

    def test_100_files_flagged_truncated(self):
        raw = copy.deepcopy(self.RAW_PR)
        raw["files"] = [{"path": f"live/non-prod/sandbox/payments/f{i}.tf"} for i in range(100)]
        self.assertTrue(am.normalize([raw], [], "o/r", 50)["prs"][0]["files_truncated"])

    def test_review_regressions_do_not_kill_the_report(self):
        raw = copy.deepcopy(self.RAW_PR)
        raw["author"] = None                                                   # deleted account (M1)
        raw["reviews"].append({"author": None, "state": "APPROVED", "submittedAt": ts(1, 6)})
        raw["reviews"].append({"author": {"login": "app/copilot"}, "state": "COMMENTED", "submittedAt": ts(1, 7)})
        raw["reviews"].append({"author": {"login": "jo_corp"}, "state": "COMMENTED", "submittedAt": ts(1, 8)})
        raw["files"] = [{"path": PAY}, {"path": "fn(1).tf"}]                   # odd file name (M1)
        out = am.normalize([raw], [], "o/r", 50)
        self.assertTrue(out["prs"][0]["files_truncated"])                      # unclassified, not self-service
        self.assertEqual(out["prs"][0]["author"], "ghost")
        run(out)

    def test_rename_is_never_counted_as_self_service(self):                    # M4
        raw = copy.deepcopy(self.RAW_PR)
        raw["files"] = [{"path": PAY, "changeType": "RENAMED"}]
        self.assertTrue(am.normalize([raw], [], "o/r", 50)["prs"][0]["files_truncated"])
        raw["files"] = [{"path": PAY, "changeType": "MODIFIED"}]
        self.assertFalse(am.normalize([raw], [], "o/r", 50)["prs"][0]["files_truncated"])

    def test_zero_time_is_unset(self):                                         # M2
        iss = dict(self.RAW_ISSUE, closedAt="0001-01-01T00:00:00Z")
        self.assertIsNone(am.normalize([], [iss], "o/r", 50)["issues"][0]["closed_at"])

    def test_roster_comparison_is_case_insensitive(self):                      # M3
        pr = {"author": "dev1", "reviews": [{"user": "Pat", "state": "APPROVED"}]}
        self.assertTrue(am.has_platform_approval(pr, {"pat"}))
        self.assertFalse(am.has_platform_approval({"author": "PAT", "reviews": [{"user": "pat", "state": "APPROVED"}]}, {"pat"}))

    def test_bad_shape_refused(self):
        with self.assertRaises(am.BadInput):
            am.normalize([{"number": 1}], [], "o/r", 50)
        with self.assertRaises(am.BadInput):
            am.normalize({}, [], "o/r", 50)


class Cli(unittest.TestCase):
    def sh(self, *args):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *args], capture_output=True, text=True)

    def test_end_to_end_and_exit_codes(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "co").write_text(CODEOWNERS)
            (d / "roster.json").write_text(json.dumps(ROSTER))
            (d / "e.json").write_text(json.dumps(export([pr(1, [PAY]), pr(2, [PLAT])], [issue(1)])))
            r = self.sh("report", str(d / "e.json"), "--codeowners", str(d / "co"), "--roster", str(d / "roster.json"), "--json", str(d / "o.json"))
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("Self-service share", r.stdout)
            self.assertEqual(json.loads((d / "o.json").read_text())["prs"]["self_service"]["share"], 0.5)
            (d / "bad.json").write_text("{not json")
            self.assertEqual(self.sh("report", str(d / "bad.json"), "--codeowners", str(d / "co")).returncode, 2)
            self.assertEqual(self.sh("report", str(d / "e.json"), "--codeowners", str(d / "missing")).returncode, 2)
            self.assertEqual(self.sh("report", str(d / "e.json"), "--codeowners", str(d / "co"), "--since", "2026-12-01").returncode, 2)


if __name__ == "__main__":
    unittest.main()
