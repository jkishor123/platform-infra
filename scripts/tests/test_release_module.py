import sys

sys.dont_write_bytecode = True
import importlib.util
import shutil
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("release_module", REPO / "scripts" / "release_module.py")
rm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rm)

MOD = "modules/storage/s3-bucket"
CHANGELOG = "# Changelog\n\n## [1.1.0] - 2026-12-21\n\n- x\n\n## [1.0.0] - 2026-12-20\n\n- y\n"


def write(root, rel, text):
    p = Path(root) / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


class Release(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.root = Path(self.d.name)
        write(self.root, f"{MOD}/main.tf", "")
        write(self.root, f"{MOD}/CHANGELOG.md", CHANGELOG)

    def tearDown(self):
        self.d.cleanup()

    def check(self, version="1.1.0", module=MOD, tags=()):
        return rm.check_release(self.root, module, version, set(tags))

    def rejected(self, needle, **kw):
        tag, errs = self.check(**kw)
        self.assertIsNone(tag)
        self.assertTrue(any(needle in e for e in errs), errs)

    def test_positive_control_first_and_next_release(self):
        self.assertEqual(self.check("1.0.0"), ("storage-s3-bucket-v1.0.0", []))
        self.assertEqual(self.check("1.1.0", tags=["storage-s3-bucket-v1.0.0"]), ("storage-s3-bucket-v1.1.0", []))

    def test_module_path_must_be_exactly_modules_area_name(self):
        for bad in ("", "modules/storage", "modules/storage/s3-bucket/", "../modules/storage/s3-bucket", "modules/Storage/s3-bucket", "modules/storage/s3_bucket",
                    "modules/storage/s3-bucket/../../x", "/modules/storage/s3-bucket", "modules/storage/s3-bucket;rm -rf", "modules/storage/s3-bucket extra", "modules/a/b/c", "modules/storage/s3-bucket\n", "modules/storage/s3-bucket\ntag=evil"):
            with self.subTest(bad):
                self.rejected("must look like modules/<area>/<name>", module=bad)

    def test_path_that_is_not_a_module_rejected(self):
        self.rejected("is not a module", module="modules/storage/nothing")

    def test_version_must_be_plain_semver(self):
        for bad in ("", "v1.1.0", "1.1", "1.1.0-rc1", "1.1.0+build", "01.1.0", "1.1.0\n", "1.1.0 ", "1.1.x", "latest"):
            with self.subTest(bad):
                self.rejected("plain semver", version=bad)

    def test_existing_tag_refused(self):
        self.rejected("already exists", version="1.0.0", tags=["storage-s3-bucket-v1.0.0"])

    def test_version_must_be_greater_than_the_latest_tag(self):
        self.rejected("must be greater than the latest", version="1.0.0", tags=["storage-s3-bucket-v1.1.0"])
        self.rejected("must be greater than the latest", version="1.9.0", tags=["storage-s3-bucket-v2.0.0"])
        # numeric, not lexical: 1.10.0 is greater than 1.9.0
        write(self.root, f"{MOD}/CHANGELOG.md", CHANGELOG + "\n## [1.10.0] - 2026-12-22\n")
        self.assertEqual(self.check("1.10.0", tags=["storage-s3-bucket-v1.9.0"])[1], [])

    def test_tags_of_other_modules_do_not_count(self):
        self.assertEqual(self.check("1.0.0", tags=["messaging-sqs-queue-v9.0.0", "storage-s3-bucket-extra-v9.0.0"])[1], [])

    def test_changelog_entry_is_required(self):
        self.rejected("has no entry `## [2.0.0]", version="2.0.0")
        (self.root / MOD / "CHANGELOG.md").unlink()
        self.rejected("CHANGELOG.md is missing")

    def test_joined_name_collision_refused(self):
        write(self.root, "modules/storage-s3/bucket/main.tf", "")  # also produces storage-s3-bucket
        self.rejected("also produced by")

    def test_real_repository_changelogs_are_consistent(self):
        self.assertEqual(rm.changelog_problems(REPO), [])


class Changelogs(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.root = Path(self.d.name)
        shutil.copytree(REPO / "scripts", self.root / "scripts", ignore=shutil.ignore_patterns("tests", "__pycache__", "templates"))
        for m in rm._load_checker(REPO).CATALOG | rm.ALSO_VERSIONED:
            write(self.root, f"modules/{m}/main.tf", "")
            write(self.root, f"modules/{m}/CHANGELOG.md", CHANGELOG)

    def tearDown(self):
        self.d.cleanup()

    def errs(self):
        return rm.changelog_problems(self.root)

    def test_positive_control(self):
        self.assertEqual(self.errs(), [])

    def test_missing_changelog_rejected(self):
        (self.root / "modules/iam/service-role/CHANGELOG.md").unlink()
        self.assertTrue(any("iam/service-role/CHANGELOG.md is missing" in e for e in self.errs()), self.errs())

    def test_eks_cluster_is_versioned_too(self):
        (self.root / "modules/eks/cluster/CHANGELOG.md").unlink()
        self.assertTrue(any("eks/cluster/CHANGELOG.md is missing" in e for e in self.errs()))

    def test_malformed_changelog_rejected(self):
        p = self.root / "modules/storage/s3-bucket/CHANGELOG.md"
        for text, needle in (("no heading\n## [1.0.0] - 2026-12-20\n", "must start with '# Changelog'"), ("# Changelog\n\nnothing\n", "has no `## [X.Y.Z]"),
                             ("# Changelog\n\n## [1.0.0] - 2026-12-20\n\n## [1.1.0] - 2026-12-21\n", "newest first"),
                             ("# Changelog\n\n## [1.0.0] - 2026-12-20\n\n## [1.0.0] - 2026-12-19\n", "newest first")):
            with self.subTest(needle):
                p.write_text(text)
                self.assertTrue(any(needle in e for e in self.errs()), self.errs())

    def test_a_pinned_tag_without_an_entry_rejected(self):
        write(self.root, "live/non-prod/sandbox/payments/uploads/main.tf",
              'module "b" {\n  source = "git::https://github.com/jkishor123/platform-infra.git//modules/storage/s3-bucket?ref=storage-s3-bucket-v7.0.0"\n}\n')
        self.assertTrue(any("pins storage-s3-bucket-v7.0.0 but" in e for e in self.errs()), self.errs())
        write(self.root, "live/non-prod/sandbox/payments/uploads/main.tf",
              'module "b" {\n  source = "git::https://github.com/jkishor123/platform-infra.git//modules/storage/s3-bucket?ref=storage-s3-bucket-v1.1.0"\n}\n')
        self.assertEqual(self.errs(), [])

    def test_catalog_module_that_does_not_exist_rejected(self):
        shutil.rmtree(self.root / "modules/database")
        self.assertTrue(any("does not exist" in e for e in self.errs()))


if __name__ == "__main__":
    unittest.main()
