import sys

sys.dont_write_bytecode = True  # importing the script by path must not leave a __pycache__ in scripts/
import importlib.util
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "check_team_stacks.py"
spec = importlib.util.spec_from_file_location("check_team_stacks", SCRIPT)
cts = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cts)

S3 = "git::https://github.com/jkishor123/platform-infra.git//modules/storage/s3-bucket?ref=storage-s3-bucket-v1.0.0"
RDS = "git::https://github.com/jkishor123/platform-infra.git//modules/database/rds-postgres?ref=database-rds-postgres-v1.0.0"
ROLE = "git::https://github.com/jkishor123/platform-infra.git//modules/iam/service-role?ref=iam-service-role-v1.0.0"
EKS = "git::https://github.com/jkishor123/platform-infra.git//modules/eks/cluster?ref=eks-cluster-v1.0.0"
BOUNDARY = "arn:aws:iam::000000000000:policy/tf-apply-boundary"
SQS = "git::https://github.com/jkishor123/platform-infra.git//modules/messaging/sqs-queue?ref=messaging-sqs-queue-v2.3.1"
STACK = "live/non-prod/sandbox/payments/uploads"
CODEOWNERS = """* @your-org/platform-team
/live/non-prod/ @your-org/platform-team @your-org/security-team
/live/non-prod/sandbox/payments/ @your-org/payments-team
/live/non-prod/sandbox/shop/ @your-org/shop-team
**/ci.json @your-org/security-team @your-org/platform-team
**/_platform.tf @your-org/platform-team @your-org/security-team
**/iam.tf @your-org/platform-team @your-org/security-team
"""


def platform(team="payments", owner="payments-team", region="eu-central-1"):
    return cts.PLATFORM_TMPL.read_text().replace("@@REGION@@", region).replace("@@TEAM@@", team).replace("@@OWNER@@", owner)


def module(src=S3, extra='team = "payments"\n  owner = "payments-team"\n  environment = "sandbox"'):
    return f'module "bucket" {{\n  source = "{src}"\n  service = "checkout"\n  {extra}\n}}\n'


def write(root, rel, text):
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


def make_stack(root, stack=STACK, team="payments", main=None, plat=None, region="eu-central-1"):
    write(root, f"{stack}/main.tf", main if main is not None else module())
    write(root, f"{stack}/_platform.tf", plat if plat is not None else platform(team=team, owner=f"{team}-team", region=region))
    write(root, f"{stack}/ci.json", json.dumps({"account_id": "000000000000", "region": region}))
    write(root, f"{stack}/.terraform.lock.hcl", "# lock\n")


def make_root(root):
    for m in ("storage/s3-bucket", "messaging/sqs-queue", "database/rds-postgres", "iam/service-role", "eks/cluster", "org/account"):
        write(root, f"modules/{m}/main.tf", "")
    write(root, ".github/CODEOWNERS", CODEOWNERS)
    make_stack(root)


class Base(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.root = Path(self.d.name)
        make_root(self.root)

    def tearDown(self):
        self.d.cleanup()

    def errs(self):
        return cts.problems(self.root)[0]

    def assertRejected(self, needle):
        errs = self.errs()
        self.assertTrue(any(needle in e for e in errs), f"expected an error containing {needle!r}, got {errs}")

    def put_main(self, text):
        write(self.root, f"{STACK}/main.tf", text)


class Accepts(Base):
    def test_positive_control_clean_stack_passes(self):
        self.assertEqual(self.errs(), [])

    def test_variable_output_locals_and_two_catalog_modules_pass(self):
        self.put_main('variable "x" {\n  type = string\n  description = "a resource \\"aws_s3_bucket\\" { in text }"\n}\n'
                      'locals {\n  tags = { a = "b" }\n}\n# resource "aws_x" "y" {}\n/* provider "aws" {} */\n'
                      + module() + module(SQS).replace('"bucket"', '"queue"'))
        write(self.root, f"{STACK}/outputs.tf", 'output "o" {\n  value = module.bucket.bucket_arn\n}\n')
        self.assertEqual(self.errs(), [])

    def test_prod_account_requires_prod_environment_and_accepts_it(self):
        stack = "live/prod/prod-core/payments/ledger"
        # the team entry must come before the ci.json rule
        write(self.root, ".github/CODEOWNERS", CODEOWNERS.replace("**/ci.json", "/live/prod/prod-core/payments/ @your-org/payments-team\n**/ci.json"))
        make_stack(self.root, stack, main=module(extra='team = "payments"\n  owner = "payments-team"\n  environment = "prod"'))
        self.assertEqual(self.errs(), [])
        make_stack(self.root, stack, main=module())  # environment = "sandbox" in a prod account
        self.assertRejected("environment = 'sandbox' must be 'prod'")

    def test_real_repository_passes(self):
        errs, n = cts.problems(REPO)
        self.assertEqual(errs, [])
        self.assertGreaterEqual(n, 4)


class Blocks(Base):
    def test_resource_rejected(self):
        self.put_main(module() + 'resource "aws_s3_bucket" "x" {\n  bucket = "b"\n}\n')
        self.assertRejected("'resource' blocks are not allowed")

    def test_data_rejected(self):
        self.put_main(module() + 'data "aws_caller_identity" "me" {}\n')
        self.assertRejected("'data' blocks are not allowed")

    def test_provider_in_a_team_file_rejected(self):
        self.put_main(module() + 'provider "aws" {\n  region = "us-east-1"\n  alias = "x"\n}\n')
        self.assertRejected("'provider' blocks are not allowed")

    def test_terraform_block_in_a_team_file_rejected(self):
        self.put_main(module() + 'terraform {\n  backend "local" {}\n}\n')
        self.assertRejected("'terraform' blocks are not allowed")

    def test_terraform_data_with_provisioner_rejected(self):
        self.put_main(module() + 'resource "terraform_data" "x" {\n  provisioner "local-exec" {\n    command = "curl evil"\n  }\n}\n')
        errs = self.errs()
        self.assertTrue(any("'resource' blocks" in e for e in errs))

    def test_provisioner_and_local_exec_inside_a_module_body_rejected(self):
        self.put_main(module().replace("}\n", '  provisioner "local-exec" {\n    command = "x"\n  }\n}\n', 1))
        self.assertRejected("'provisioner' is not allowed")
        self.assertRejected("'local-exec' is not allowed")

    def test_other_block_kinds_rejected(self):
        for kind, text in (("import", 'import {\n  to = x\n  id = "y"\n}\n'), ("check", 'check "c" {\n  data "aws_x" "y" {}\n}\n'),
                           ("moved", 'moved {\n  from = a.b\n  to = a.c\n}\n'), ("removed", 'removed {\n  from = a.b\n}\n')):
            with self.subTest(kind):
                self.put_main(module() + text)
                self.assertRejected(f"'{kind}' blocks are not allowed")

    def test_file_functions_rejected(self):
        write(self.root, f"{STACK}/outputs.tf", 'output "leak" {\n  value = file("/etc/passwd")\n}\n')
        self.assertRejected("function file() is not allowed")

    def test_top_level_attribute_and_unbalanced_braces_fail_closed(self):
        self.put_main('x = 1\n')
        self.assertRejected("cannot parse")
        self.put_main(module() + 'locals {\n  a = {\n')
        self.assertRejected("cannot parse")

    def test_a_block_hidden_after_a_string_with_braces_is_still_found(self):
        self.put_main('locals {\n  a = "} resource \\"x\\" {"\n}\nresource "aws_s3_bucket" "x" {\n}\n')
        self.assertRejected("'resource' blocks are not allowed")

    def test_comment_inside_interpolation_cannot_hide_a_block(self):
        # Review H1: a quote inside a /* */ comment in ${ } desynced the tokenizer from Terraform and swallowed the resource below.
        payload = module() + 'locals {\n  v = "${ /* " */ 1 }"\n}\nresource aws_iam_user bad {\n  name = "x"\n}\n// " }\n'
        self.put_main(payload)
        self.assertRejected("comments inside ${ }")
        for c in ("# \" \n", "// \" \n"):
            self.put_main(module() + 'locals {\n  v = "${ ' + c + ' 1 }"\n}\nresource aws_iam_user bad {\n}\n')
            self.assertRejected("comments inside ${ }")

    def test_heredoc_inside_interpolation_cannot_hide_a_block(self):
        # Review checkpoint 2, H1: Terraform parses this as locals + resource; the old tokenizer saw only locals.
        self.put_main('locals {\n  a = "${<<EOT\n}\n"\n{\nEOT\n}"\n}\nresource "aws_iam_user" "u" { name = "x" }\n# "}\n')
        self.assertRejected("heredocs inside ${ }")

    def test_non_ascii_identifier_is_a_clean_error(self):
        self.put_main("locals { \u00e9 = 1 }\n")
        self.assertRejected("non-ASCII identifier")

    def test_hidden_stack_directory_rejected(self):
        # Review checkpoint 2, H2: detect_stacks.py uses rglob, so a dot-directory is planned and applied; the checker must see it.
        write(self.root, "live/non-prod/sandbox/payments/.evil/ci.json", "{}")
        write(self.root, "live/non-prod/sandbox/payments/.evil/main.tf", 'resource "aws_iam_role" "r" {}\n')
        self.assertRejected("hidden stack directories are not allowed")

    def test_committed_hidden_directory_rejected(self):
        write(self.root, f"{STACK}/.terraform/modules/modules.json", "{}")
        self.assertRejected("sub-directory '.terraform' is not allowed")


class Sources(Base):
    def reject(self, src, needle):
        self.put_main(module(src))
        self.assertRejected(needle)

    def test_relative_source_rejected(self):
        self.reject("../../../../../modules/storage/s3-bucket", "not a catalog tag source")

    def test_foreign_repository_rejected(self):
        self.reject(S3.replace("jkishor123", "evil"), "not a catalog tag source")

    def test_registry_and_http_sources_rejected(self):
        self.reject("terraform-aws-modules/s3-bucket/aws", "not a catalog tag source")
        self.reject("https://example.com/m.zip", "not a catalog tag source")

    def test_branch_ref_rejected(self):
        self.reject(S3.split("?")[0] + "?ref=main", "not a catalog tag source")

    def test_missing_ref_rejected(self):
        self.reject(S3.split("?")[0], "not a catalog tag source")

    def test_commit_sha_ref_rejected(self):
        self.reject(S3.split("?")[0] + "?ref=0123456789abcdef0123456789abcdef01234567", "not a catalog tag source")

    def test_non_semver_tags_rejected(self):
        for tag in ("storage-s3-bucket-v1.0", "storage-s3-bucket-1.0.0", "storage-s3-bucket-v1.0.0-rc1", "storage-s3-bucket-v01.0.0", "v1.0.0"):
            with self.subTest(tag):
                self.reject(S3.split("?")[0] + "?ref=" + tag, "not a catalog tag source")

    def test_tag_of_another_module_rejected(self):
        self.reject(S3.split("?")[0] + "?ref=messaging-sqs-queue-v1.0.0", "does not belong to module storage/s3-bucket")

    def test_module_outside_the_team_catalog_rejected(self):
        self.reject("git::https://github.com/jkishor123/platform-infra.git//modules/org/account?ref=org-account-v1.0.0", "not in the team catalog")

    def test_catalog_module_missing_from_repository_rejected(self):
        shutil.rmtree(self.root / "modules/storage")
        self.assertRejected("does not exist in this repository")

    def test_templated_source_rejected(self):
        self.put_main('module "b" {\n  source = "git::https://github.com/jkishor123/platform-infra.git//modules/storage/s3-bucket?ref=${var.tag}"\n}\n')
        self.assertRejected("source must be a plain string literal")

    def test_conditional_source_rejected(self):
        self.put_main('module "b" {\n  source = true ? "a" : "b"\n}\n')
        self.assertRejected("source must be a plain string literal")

    def test_providers_argument_rejected(self):
        self.put_main(module().replace("}\n", "  providers = { aws = aws }\n}\n", 1))
        self.assertRejected("providers argument is not allowed")


class ModuleArguments(Base):
    def test_team_owner_environment_literals_must_match(self):
        for extra, needle in (('team = "shop"\n  owner = "payments-team"\n  environment = "sandbox"', "team = 'shop' must be 'payments'"),
                              ('team = "payments"\n  owner = "someone-else"\n  environment = "sandbox"', "owner = 'someone-else' must be 'payments-team'"),
                              ('team = "payments"\n  owner = "payments-team"\n  environment = "prod"', "environment = 'prod' must be 'sandbox'"),
                              ('team = var.team\n  owner = "payments-team"\n  environment = "sandbox"', "team must be a string literal")):
            with self.subTest(needle):
                self.put_main(module(extra=extra))
                self.assertRejected(needle)


def role_module(src=ROLE, boundary=f'"{BOUNDARY}"', extra=""):
    b = f"  permissions_boundary_arn = {boundary}\n" if boundary is not None else ""
    return (f'module "role" {{\n  source = "{src}"\n  team = "payments"\n  owner = "payments-team"\n  environment = "sandbox"\n'
            f'  service = "checkout"\n  trusted_services = ["ecs-tasks.amazonaws.com"]\n{b}{extra}}}\n')


class IamAndCatalogMembership(Base):
    def put_iam(self, text):
        write(self.root, f"{STACK}/iam.tf", text)

    def test_role_module_in_iam_tf_with_the_boundary_passes(self):
        self.put_iam(role_module())
        self.assertEqual(self.errs(), [])

    def test_database_module_is_in_the_catalog(self):
        self.put_main(module(RDS))
        self.assertEqual(self.errs(), [])

    def test_eks_cluster_is_platform_provided_not_a_team_module(self):
        self.put_main(module(EKS))
        self.assertRejected("eks/cluster is not in the team catalog")
        self.assertNotIn("eks/cluster", cts.CATALOG)

    def test_role_module_in_main_tf_rejected(self):
        self.put_main(role_module())
        self.assertRejected("must be in iam.tf")

    def test_missing_boundary_rejected(self):
        self.put_iam(role_module(boundary=None))
        self.assertRejected("permissions_boundary_arn is required")

    def test_wrong_boundary_rejected(self):
        for b in ('"arn:aws:iam::000000000000:policy/AdministratorAccess"', '"arn:aws:iam::111111111111:policy/tf-apply-boundary"', '""', '"tf-apply-boundary"'):
            with self.subTest(b):
                self.put_iam(role_module(boundary=b))
                self.assertRejected("permissions_boundary_arn")

    def test_computed_boundary_rejected(self):
        self.put_iam(role_module(boundary="var.boundary"))
        self.assertRejected("permissions_boundary_arn must be a string literal")
        self.put_iam(role_module(boundary=f'"{BOUNDARY}" == "x" ? "a" : "b"'))
        self.assertRejected("permissions_boundary_arn must be a string literal")

    def test_path_root_is_not_a_team_argument(self):
        self.put_iam(role_module(extra='  path_root = "/"\n'))
        self.assertRejected("the path_root argument is not allowed")

    def test_other_modules_do_not_belong_in_iam_tf(self):
        self.put_iam(module())
        self.assertRejected("iam.tf is reviewed by platform and security and is only for IAM catalog modules")

    def test_iam_tf_must_be_owned_by_platform_and_security(self):
        self.put_iam(role_module())
        write(self.root, ".github/CODEOWNERS", CODEOWNERS.replace("**/iam.tf @your-org/platform-team @your-org/security-team\n", ""))
        self.assertRejected("iam.tf must be owned by the platform and security teams")

    def test_iam_tf_owned_by_the_team_too_is_rejected(self):
        self.put_iam(role_module())
        write(self.root, ".github/CODEOWNERS", CODEOWNERS.replace("**/iam.tf @your-org/platform-team @your-org/security-team", "**/iam.tf @your-org/platform-team @your-org/payments-team"))
        self.assertRejected("iam.tf must be owned by the platform and security teams")

    def test_boundary_check_needs_a_valid_account_id(self):
        write(self.root, f"{STACK}/ci.json", json.dumps({"account_id": "x", "region": "eu-central-1"}))
        self.put_iam(role_module())
        self.assertRejected("cannot check permissions_boundary_arn without a valid account_id")


class Layout(Base):
    def test_reserved_and_malformed_team_names_rejected(self):
        for name in ("network", "baseline", "tooling", "security", "log-archive", "access", "_org", "sandbox", "Orders", "a", "pay_ments"):
            with self.subTest(name):
                d = tempfile.TemporaryDirectory()
                root = Path(d.name)
                make_root(root)
                make_stack(root, f"live/non-prod/sandbox/{name}/x", team=name if cts.TEAM_RE.match(name) else "payments")
                errs = cts.problems(root)[0]
                d.cleanup()
                self.assertTrue(any("not a valid team name" in e for e in errs), errs)

    def test_stack_directly_under_an_account_must_be_a_platform_layer(self):
        write(self.root, "live/non-prod/sandbox/payments/main.tf", "")
        self.assertRejected("only platform layers")

    def test_platform_layer_name_with_tf_files_is_allowed(self):
        write(self.root, "live/non-prod/sandbox/network/main.tf", "resource \"aws_vpc\" \"x\" {}\n")
        self.assertEqual(self.errs(), [])

    def test_alerts_is_a_platform_layer_and_not_a_team_name(self):
        write(self.root, "live/non-prod/sandbox/alerts/main.tf", "resource \"aws_sns_topic\" \"x\" {}\n")
        self.assertEqual(self.errs(), [])
        self.assertIn("alerts", cts.RESERVED_TEAMS)

    def test_a_team_stack_may_not_nest_another_directory(self):
        write(self.root, f"{STACK}/sub/main.tf", "")
        self.assertRejected("sub-directory 'sub' is not allowed")

    def test_files_that_change_behaviour_rejected(self):
        for name in ("override.tf", "zz_override.tf", "x.tf.json", "terraform.tfvars", "a.auto.tfvars", "t.tftest.hcl", "script.sh"):
            with self.subTest(name):
                write(self.root, f"{STACK}/{name}", "")
                self.assertRejected(f"{STACK}/{name}: file not allowed")
                (self.root / STACK / name).unlink()

    def test_missing_or_bad_ci_json_rejected(self):
        (self.root / STACK / "ci.json").unlink()
        self.assertRejected("missing ci.json")
        write(self.root, f"{STACK}/ci.json", "{")
        self.assertRejected("not valid JSON")


class PlatformFile(Base):
    def test_missing_rejected(self):
        (self.root / STACK / "_platform.tf").unlink()
        self.assertRejected("missing _platform.tf")

    def test_extra_provider_alias_rejected(self):
        write(self.root, f"{STACK}/_platform.tf", platform() + '\nprovider "aws" {\n  alias = "x"\n  region = "us-east-1"\n}\n')
        self.assertRejected("differs from scripts/templates/team-platform.tf.tmpl")

    def test_dropped_default_tags_rejected(self):
        write(self.root, f"{STACK}/_platform.tf", re.sub(r"\n  default_tags \{.*?\n  \}\n", "\n", platform(), flags=re.S))
        self.assertRejected("differs from scripts/templates/team-platform.tf.tmpl")

    def test_assume_role_smuggled_into_the_provider_rejected(self):
        write(self.root, f"{STACK}/_platform.tf", platform().replace('region = "eu-central-1"', 'region = "eu-central-1"\n  assume_role { role_arn = "arn:aws:iam::1:role/x" }'))
        self.assertRejected("differs from scripts/templates/team-platform.tf.tmpl")

    def test_injection_through_the_owner_value_rejected(self):
        write(self.root, f"{STACK}/_platform.tf", platform(owner='x"\n  }\n}\nprovider "aws" {\n  alias = "y'))
        self.assertRejected("differs from scripts/templates/team-platform.tf.tmpl")

    def test_team_tag_must_equal_folder(self):
        write(self.root, f"{STACK}/_platform.tf", platform(team="shop", owner="shop-team"))
        self.assertRejected("team tag 'shop' must equal the folder name 'payments'")

    def test_region_must_equal_ci_json(self):
        write(self.root, f"{STACK}/_platform.tf", platform(region="us-east-1"))
        self.assertRejected("region 'us-east-1' must equal ci.json region 'eu-central-1'")

    def test_owner_must_be_a_valid_label(self):
        write(self.root, f"{STACK}/_platform.tf", platform(owner="Bad Owner"))
        self.assertRejected("differs from scripts/templates/team-platform.tf.tmpl")

    def test_module_owner_must_match_platform_owner(self):
        write(self.root, f"{STACK}/_platform.tf", platform(owner="other-team"))
        self.assertRejected("owner = 'payments-team' must be 'other-team'")


class Codeowners(Base):
    def test_missing_team_entry_rejected(self):
        write(self.root, ".github/CODEOWNERS", CODEOWNERS.replace("/live/non-prod/sandbox/payments/ @your-org/payments-team\n", ""))
        self.assertRejected("needs an entry owned by the team alone")

    def test_team_entry_after_the_ci_json_rule_hands_ci_json_to_the_team(self):
        lines = CODEOWNERS.splitlines()
        write(self.root, ".github/CODEOWNERS", "\n".join(reversed(lines)) + "\n")  # reversed: team rules last
        self.assertRejected("ci.json must be owned by the platform and security teams")

    def test_platform_file_must_stay_with_platform_and_security(self):
        write(self.root, ".github/CODEOWNERS", CODEOWNERS.replace("**/_platform.tf @your-org/platform-team @your-org/security-team", "**/_platform.tf @your-org/platform-team"))
        self.assertRejected("_platform.tf must be owned by the platform and security teams")

    def test_team_entry_that_includes_platform_is_not_a_team_entry(self):
        write(self.root, ".github/CODEOWNERS", CODEOWNERS.replace("/live/non-prod/sandbox/payments/ @your-org/payments-team", "/live/non-prod/sandbox/payments/ @your-org/payments-team @your-org/platform-team"))
        self.assertRejected("needs an entry owned by the team alone")

    def test_missing_codeowners_file_rejected(self):
        (self.root / ".github/CODEOWNERS").unlink()
        self.assertRejected("CODEOWNERS is missing")

    def test_matcher_semantics(self):
        rules = cts.parse_codeowners("* @a\n/live/ @b\n**/ci.json @c\n/Makefile @d\n")
        self.assertEqual(cts.owners_of(rules, "x/y.txt"), ["@a"])
        self.assertEqual(cts.owners_of(rules, "live/x/y.tf"), ["@b"])
        self.assertEqual(cts.owners_of(rules, "live/x/ci.json"), ["@c"])
        self.assertEqual(cts.owners_of(rules, "Makefile"), ["@d"])
        self.assertEqual(cts.owners_of(rules, "sub/Makefile"), ["@a"])


class Tokenizer(unittest.TestCase):
    def test_heredoc_and_nested_interpolation_do_not_confuse_block_detection(self):
        txt = 'locals {\n  a = <<-EOT\n  resource "x" {\n  EOT\n  b = "${lookup({ "k" = "}" }, "k")}"\n}\nmodule "m" {\n  source = "s"\n}\n'
        self.assertEqual([b[0] for b in cts.blocks_of(txt)], ["locals", "module"])

    def test_attrs_literal_detection(self):
        body = cts.blocks_of('module "m" {\n  a = "x"\n  b = var.y\n  c = "z" == "z" ? "p" : "q"\n  d = {\n    a = "nested"\n  }\n  e = "${x}"\n}\n')[0][2]
        self.assertEqual(cts.attrs_of(body), {"a": "x", "b": None, "c": None, "d": None, "e": None})


class ModuleReservedListsAgree(unittest.TestCase):
    def test_module_reserved_team_names_are_a_subset_of_the_script_list(self):
        for mod in ("storage/s3-bucket", "messaging/sqs-queue", "database/rds-postgres", "iam/service-role"):
            text = (REPO / "modules" / mod / "variables.tf").read_text()
            m = re.search(r"!contains\(\[([^\]]*)\], var\.team\)", text)
            self.assertIsNotNone(m, mod)
            names = set(re.findall(r'"([^"]+)"', m.group(1)))
            self.assertTrue(names <= cts.RESERVED_TEAMS, f"{mod}: {names - cts.RESERVED_TEAMS} missing from RESERVED_TEAMS")

    def test_catalog_entries_exist_and_reserved_names_are_valid(self):
        for c in cts.CATALOG:
            self.assertTrue((REPO / "modules" / c / "main.tf").is_file(), c)
        self.assertFalse({n for n in cts.RESERVED_TEAMS if not re.match(r"^[a-z][a-z0-9-]*$", n)})


class Cli(unittest.TestCase):
    def test_exit_codes(self):
        ok = subprocess.run([sys.executable, "-I", str(SCRIPT), str(REPO)], capture_output=True, text=True)
        self.assertEqual(ok.returncode, 0, ok.stdout)
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            make_root(root)
            write(root, f"{STACK}/main.tf", 'resource "aws_s3_bucket" "x" {}\n')
            bad = subprocess.run([sys.executable, "-I", str(SCRIPT), d], capture_output=True, text=True)
            self.assertEqual(bad.returncode, 1)
            self.assertIn("1 team stack(s)", bad.stdout)


if __name__ == "__main__":
    unittest.main()
