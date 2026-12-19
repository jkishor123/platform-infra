import json, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from select_changed import select


def put(d, idx, path, env, changes, summary, apply="ci"):
    (d / f"{idx}.json").write_text(json.dumps({"idx": idx, "path": path, "env": env, "account_id": "123456789012", "region": "eu-central-1", "changes": changes, "apply": apply}))
    (d / f"{idx}.summary").write_text(summary)


class T(unittest.TestCase):
    def test_only_changed_stacks_in_env_order(self):
        with tempfile.TemporaryDirectory() as t:
            d = Path(t)
            put(d, "0", "live/prod/a", "prod", True, "create x.y")
            put(d, "1", "live/_org", "org", True, "update a.b")
            put(d, "2", "live/non-prod/b", "nonprod", False, "no changes")
            self.assertEqual([m["path"] for m in select(d)], ["live/_org", "live/prod/a"])

    def test_manual_stacks_are_never_applied_by_ci_but_reported(self):
        with tempfile.TemporaryDirectory() as t:
            d = Path(t); manual = []
            put(d, "0", "live/shared/tooling/state", "tooling", True, "update x.y", apply="manual")
            put(d, "1", "live/_org", "org", True, "update a.b")
            self.assertEqual([m["path"] for m in select(d, manual)], ["live/_org"])
            self.assertEqual(manual, ["live/shared/tooling/state"])

    def test_nothing_changed(self):
        with tempfile.TemporaryDirectory() as t:
            put(Path(t), "0", "live/_org", "org", False, "no changes")
            self.assertEqual(select(Path(t)), [])

    def test_inconsistent_run_fails(self):
        with tempfile.TemporaryDirectory() as t:
            put(Path(t), "0", "live/_org", "org", True, "no changes")
            with self.assertRaises(SystemExit):
                select(Path(t))


if __name__ == "__main__":
    unittest.main()
