import pathlib, shutil, sys, tempfile, unittest
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import check_org_principals as c

REPO = pathlib.Path(__file__).resolve().parents[2]


class T(unittest.TestCase):
    def setUp(self):
        self.d = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.d, True)
        (self.d / "live").mkdir()
        shutil.copytree(REPO / "live" / "_org", self.d / "live" / "_org", ignore=shutil.ignore_patterns(".terraform", "alerts", "*.lock.hcl"))
        (self.d / "scripts").mkdir()
        shutil.copy(REPO / "scripts" / "org-principals.allowlist.json", self.d / "scripts")
        (self.d / ".github").mkdir()

    def edit(self, rel, old, new):
        p = self.d / rel
        t = p.read_text()
        self.assertIn(old, t, "fixture drifted: the mutation would test nothing")
        p.write_text(t.replace(old, new, 1))

    def errs(self):
        return c.problems(self.d)[0]

    def test_real_repo_is_clean(self):
        self.assertEqual(self.errs(), [])

    # negative controls: each mutation is a realistic way to lose a principal and must be caught
    def test_removed_service_principal_is_caught(self):
        self.edit("live/_org/variables.tf", '"sso.amazonaws.com", ', "")
        e = self.errs()
        self.assertTrue(any("sso.amazonaws.com" in x and "service_access_principals" in x for x in e), e)

    def test_removed_policy_type_is_caught(self):
        self.edit("live/_org/variables.tf", 'default     = ["SERVICE_CONTROL_POLICY", "TAG_POLICY"]', 'default     = ["SERVICE_CONTROL_POLICY"]')
        self.assertTrue(any("TAG_POLICY" in x for x in self.errs()))

    def test_removed_delegated_principal_is_caught(self):
        self.edit("live/_org/variables.tf", '"config-multiaccountsetup.amazonaws.com", "access-analyzer.amazonaws.com"]', '"access-analyzer.amazonaws.com"]')
        self.assertTrue(any("org_delegated_principals" in x and "config-multiaccountsetup" in x for x in self.errs()))

    def test_literal_in_main_bypassing_the_variable_is_caught(self):
        self.edit("live/_org/main.tf", "var.service_access_principals", '["cloudtrail.amazonaws.com"]')
        self.assertTrue(any("main.tf" in x and "bypass" in x for x in self.errs()))

    def test_tfvars_override_is_caught(self):
        (self.d / "live/_org/narrow.auto.tfvars").write_text('service_access_principals = ["cloudtrail.amazonaws.com"]\n')
        self.assertTrue(any("narrow.auto.tfvars" in x for x in self.errs()))

    def test_workflow_override_is_caught(self):
        (self.d / ".github/x.yml").write_text("env:\n  TF_VAR_enabled_policy_types: '[]'\n")
        self.assertTrue(any("x.yml" in x for x in self.errs()))

    # review checkpoint 5, H1: the four reproduced bypasses
    def test_commented_decoy_block_does_not_hide_a_removal(self):
        v = self.d / "live/_org/variables.tf"; text = v.read_text()
        start = text.index('variable "service_access_principals"'); end = text.index("\n}\n", start) + 3
        block = text[start:end]
        shrunk = block.replace('"sso.amazonaws.com", ', "")
        self.assertNotEqual(block, shrunk)
        v.write_text(text[:start] + "/*\n" + block + "\n*/\n" + shrunk + text[end:])
        self.assertTrue(any("sso.amazonaws.com" in x for x in self.errs()), self.errs())

    def test_second_definition_of_the_variable_is_refused(self):
        v = self.d / "live/_org/variables.tf"
        v.write_text(v.read_text() + '\nvariable "service_access_principals" {\n  default = []\n}\n')
        self.assertTrue(self.errs())

    def test_literal_hidden_behind_a_trailing_comment_is_caught(self):
        self.edit("live/_org/main.tf", "var.service_access_principals", '["cloudtrail.amazonaws.com"] // = var.service_access_principals')
        self.assertTrue(any("main.tf" in x and "bypass" in x for x in self.errs()))

    def test_override_file_is_caught(self):
        (self.d / "live/_org/zz_override.tf").write_text('variable "service_access_principals" {\n  default = []\n}\n')
        self.assertTrue(any("zz_override.tf" in x and "override" in x for x in self.errs()))

    def test_cli_args_and_var_file_are_caught(self):
        (self.d / ".github/y.yml").write_text("env:\n  TF_CLI_ARGS_plan: -var=x\n")
        self.assertTrue(any("y.yml" in x for x in self.errs()))
        (self.d / ".github/y.yml").write_text("run: terraform plan -var-file=narrow.tfvars\n")
        self.assertTrue(any("y.yml" in x for x in self.errs()))

    def test_code_dependency_missing_from_allowlist_is_caught(self):
        import json
        p = self.d / "scripts/org-principals.allowlist.json"
        a = json.loads(p.read_text()); a["service_access_principals"].remove("iam.amazonaws.com"); p.write_text(json.dumps(a))
        self.assertTrue(any("iam.amazonaws.com" in x and "depends" in x for x in self.errs()))

    def test_addition_is_only_a_notice(self):
        self.edit("live/_org/variables.tf", '"ram.amazonaws.com",', '"ram.amazonaws.com", "backup.amazonaws.com",')
        errs, notes = c.problems(self.d)
        self.assertEqual(errs, [])
        self.assertTrue(any("backup.amazonaws.com" in n for n in notes))


if __name__ == "__main__":
    unittest.main()
