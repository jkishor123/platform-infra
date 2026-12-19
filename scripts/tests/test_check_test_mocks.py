import subprocess, sys, tempfile, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/check_test_mocks.py"


class T(unittest.TestCase):
    def test_repo_is_clean(self):
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), str(ROOT / "modules"), ], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout)
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), str(ROOT / "live")], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_unmocked_alias_is_caught(self):
        # the historical mistake: a stack with an aliased aws provider whose test mocks only the default one
        with tempfile.TemporaryDirectory() as d:
            stack = Path(d) / "stack"; (stack / "tests").mkdir(parents=True)
            (stack / "main.tf").write_text('provider "aws" {\n  alias  = "us_east_1"\n  region = "us-east-1"\n}\n')
            (stack / "tests/x.tftest.hcl").write_text('mock_provider "aws" {\n}\n\nrun "x" {\n  command = plan\n}\n')
            r = subprocess.run([sys.executable, "-I", str(SCRIPT), d], capture_output=True, text=True)
            self.assertNotEqual(r.returncode, 0)
            self.assertIn("us_east_1", r.stdout)
            (stack / "tests/x.tftest.hcl").write_text('mock_provider "aws" {\n}\n\nmock_provider "aws" {\n  alias = "us_east_1"\n}\n\nrun "x" {\n  command = plan\n}\n')
            r = subprocess.run([sys.executable, "-I", str(SCRIPT), d], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout)


if __name__ == "__main__":
    unittest.main()
