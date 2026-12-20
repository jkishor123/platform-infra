import sys

sys.dont_write_bytecode = True
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "bump_image_tag.py"
VALUES = """# comment
team: payments
service: checkout
image:
  repository: 000000000000.dkr.ecr.eu-central-1.amazonaws.com/payments/checkout
  tag: "1.0.0"   # keep me
env:
  tag: not-the-image
"""
REL = "gitops/env/non-prod/payments/checkout/values.yaml"


def run(cwd, *args):
    return subprocess.run([sys.executable, "-I", str(SCRIPT), *args], capture_output=True, text=True, cwd=cwd)


class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.root = Path(self.d.name)
        (self.root / REL).parent.mkdir(parents=True)
        (self.root / REL).write_text(VALUES)

    def tearDown(self):
        self.d.cleanup()

    def test_only_the_image_tag_line_changes(self):
        r = run(self.root, REL, "1.1.0")
        self.assertEqual(r.returncode, 0, r.stderr)
        old, new = VALUES.split("\n"), (self.root / REL).read_text().split("\n")
        self.assertEqual(len(old), len(new))
        diff = [(a, b) for a, b in zip(old, new) if a != b]
        self.assertEqual(diff, [('  tag: "1.0.0"   # keep me', '  tag: "1.1.0"   # keep me')])

    def test_negative_control_other_tag_keys_are_untouched(self):
        run(self.root, REL, "9.9.9")
        self.assertIn("  tag: not-the-image", (self.root / REL).read_text())

    def test_refused_tags(self):
        for bad in ("latest", "LATEST", "", "1.0 0", "a:b", "a@sha256:x", "-x", "1\n2", "x" * 129, "../x", "a/b"):
            with self.subTest(bad):
                r = run(self.root, REL, bad)
                self.assertEqual(r.returncode, 2, bad)
                self.assertEqual((self.root / REL).read_text(), VALUES)

    def test_refused_paths(self):
        for bad in ("gitops/env/non-prod/payments/checkout/other.yaml", "../x/values.yaml", "gitops/env/non-prod/payments/values.yaml",
                    "gitops/templates/service/values.yaml", "/etc/passwd", "gitops/env/non-prod/payments/../shop/x/values.yaml"):
            with self.subTest(bad):
                self.assertEqual(run(self.root, bad, "1.0.1").returncode, 2)

    def test_symlink_is_refused(self):
        other = self.root / "gitops/env/non-prod/payments/other"
        other.mkdir()
        os.symlink(self.root / REL, other / "values.yaml")
        self.assertEqual(run(self.root, "gitops/env/non-prod/payments/other/values.yaml", "2.0.0").returncode, 2)

    def test_zero_or_two_tag_lines_in_image_block(self):
        (self.root / REL).write_text(VALUES.replace('  tag: "1.0.0"   # keep me\n', ""))
        self.assertEqual(run(self.root, REL, "1.0.1").returncode, 2)
        (self.root / REL).write_text(VALUES.replace('  tag: "1.0.0"   # keep me\n', '  tag: "1.0.0"\n  tag: "2"\n'))
        self.assertEqual(run(self.root, REL, "1.0.1").returncode, 2)

    def test_real_examples_bump_cleanly(self):
        for rel in ("gitops/env/non-prod/payments/checkout/values.yaml", "gitops/env/non-prod/shop/storefront/values.yaml"):
            p = self.root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text((REPO / rel).read_text())
            self.assertEqual(run(self.root, rel, "7.7.7").returncode, 0)
            self.assertIn('tag: "7.7.7"', p.read_text())


if __name__ == "__main__":
    unittest.main()
