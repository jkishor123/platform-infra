import pathlib, sys, tempfile, unittest
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import check_lock_platforms as c

LOCK = 'provider "registry.terraform.io/hashicorp/aws" {\n  version = "6.75.0"\n  hashes = [\n%s\n  ]\n}\n'


class T(unittest.TestCase):
    def run_on(self, hashes):
        with tempfile.TemporaryDirectory() as d:
            s = pathlib.Path(d, "live", "x"); s.mkdir(parents=True)
            (s / ".terraform.lock.hcl").write_text(LOCK % "\n".join(f'    "{h}",' for h in hashes))
            return c.problems(d)

    def test_two_platforms_ok(self):
        self.assertEqual(self.run_on(["h1:aaa=", "h1:bbb=", "zh:ccc"]), [])

    def test_single_platform_rejected(self):
        self.assertEqual(len(self.run_on(["h1:aaa=", "zh:ccc"])), 1)

    def test_no_h1_rejected(self):
        self.assertEqual(len(self.run_on(["zh:ccc"])), 1)


if __name__ == "__main__":
    unittest.main()
