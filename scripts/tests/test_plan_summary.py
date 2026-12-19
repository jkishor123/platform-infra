import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from plan_summary import summarize


def rc(addr, actions, before=None, after=None):
    return {"address": addr, "change": {"actions": actions, "before": before, "after": after}}


class T(unittest.TestCase):
    def test_no_changes(self):
        self.assertEqual(summarize({"resource_changes": [rc("a.b", ["no-op"]), rc("data.x", ["read"])]}), [])

    def test_labels_and_sorted(self):
        plan = {"resource_changes": [rc("z.c", ["create"]), rc("a.u", ["update"]), rc("m.r", ["delete", "create"]), rc("d.d", ["delete"])]}
        self.assertEqual(summarize(plan), ["update a.u", "delete d.d", "replace m.r", "create z.c"])

    def test_outputs_and_imports_are_in_the_summary(self):
        plan = {"resource_changes": [{"address": "aws_x.y", "change": {"actions": ["no-op"], "importing": {"id": "i-1"}}}],
                "output_changes": {"ids": {"actions": ["update"]}, "same": {"actions": ["no-op"]}}}
        self.assertEqual(summarize(plan), ["import aws_x.y", "output-update output.ids"])

    def test_never_leaks_values(self):
        plan = {"resource_changes": [rc("aws_x.y", ["update"], {"password": "hunter2"}, {"password": "s3cr3t"})]}
        out = "\n".join(summarize(plan))
        self.assertNotIn("hunter2", out); self.assertNotIn("s3cr3t", out)


if __name__ == "__main__":
    unittest.main()
