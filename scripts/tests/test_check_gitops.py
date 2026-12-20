import sys

sys.dont_write_bytecode = True
import importlib.util
import re
import shutil
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
import os

# CHECK_GITOPS_PATH points the tests at a mutated copy of the script (mutation checking: a deliberate break must make a test fail)
spec = importlib.util.spec_from_file_location("check_gitops", os.environ.get("CHECK_GITOPS_PATH") or REPO / "scripts" / "check_gitops.py")
cg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cg)

COPY = ["gitops", "local/kind", "examples/team-repos", ".github/CODEOWNERS", "live/non-prod/sandbox", "modules/storage/s3-bucket", "modules/messaging/sqs-queue",
        "modules/database/rds-postgres", "modules/iam/service-role"]
SKIP = shutil.ignore_patterns(".terraform", ".terraform.lock.hcl", "tests", "*.md", "CHANGELOG.md")
PAY = "examples/team-repos/payments/checkout/values.yaml"
PROJ = "gitops/platform/projects/payments.yaml"
APPSET = "gitops/platform/applicationsets/teams/payments.yaml"


class Base(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.root = Path(self.d.name)
        for c in COPY:
            src, dst = REPO / c, self.root / c
            dst.parent.mkdir(parents=True, exist_ok=True)
            if src.is_dir():
                shutil.copytree(src, dst, ignore=SKIP)
            else:
                shutil.copy(src, dst)

    def tearDown(self):
        self.d.cleanup()

    def edit(self, rel, old, new, count=1):
        p = self.root / rel
        t = p.read_text()
        self.assertIn(old, t, f"test setup: {old!r} not in {rel}")
        p.write_text(t.replace(old, new, count))

    def set_source_repos(self, rel, repos):
        p = self.root / rel
        body = " []\n" if not repos else "\n" + "".join(f"    - {r}\n" for r in repos)
        p.write_text(re.sub(r"  sourceRepos:(?: \[\]\n|\n(?:    - .*\n)+)", "  sourceRepos:" + body, p.read_text(), count=1))

    def errs(self):
        return cg.problems(self.root)[0]

    def assertFails(self, *needles):
        e = "\n".join(self.errs())
        self.assertTrue(e, "expected an error, got none")
        for n in needles:
            self.assertIn(n, e)

    def assertClean(self):
        self.assertEqual(self.errs(), [])


class Baseline(Base):
    def test_repository_copy_is_clean_and_sees_both_apps(self):
        e, n = cg.problems(self.root)
        self.assertEqual((e, n), ([], 3))  # payments/checkout, shop/storefront and the dormant prod example


class Projects(Base):
    def test_empty_source_repos(self):
        self.set_source_repos(PROJ, [])
        self.assertFails("sourceRepos must list")

    def test_wildcard_and_foreign_repo(self):
        self.set_source_repos(PROJ, ["'*'"])
        self.assertFails("sourceRepos must be exactly")

    def test_wildcard_destination_namespace(self):
        self.edit(PROJ, "namespace: payments", "namespace: '*'")
        self.assertFails("must equal the project name", "wildcard")

    def test_two_destinations(self):
        self.edit(PROJ, "namespace: payments\n", "namespace: payments\n    - server: https://kubernetes.default.svc\n      namespace: shop\n")
        self.assertFails("exactly one namespace")

    def test_destination_other_cluster(self):
        self.edit(PROJ, "server: https://kubernetes.default.svc", "server: https://other.example.com")
        self.assertFails("in-cluster server only")

    def test_cluster_whitelist_missing_or_nonempty(self):
        self.edit(PROJ, "  clusterResourceWhitelist: []\n", "")
        self.assertFails("clusterResourceWhitelist must be present and empty")

    def test_cluster_whitelist_with_a_kind(self):
        self.edit(PROJ, "clusterResourceWhitelist: []", "clusterResourceWhitelist:\n    - {group: '', kind: Namespace}")
        self.assertFails("clusterResourceWhitelist must be present and empty")

    def test_namespace_whitelist_missing(self):
        t = (self.root / PROJ).read_text()
        a, b = t.index("  namespaceResourceWhitelist:"), t.index("  orphanedResources")
        (self.root / PROJ).write_text(t[:a] + t[b:])
        self.assertFails("namespaceResourceWhitelist must list")

    def test_namespace_whitelist_wildcard_or_cluster_kind(self):
        self.edit(PROJ, "- {group: apps, kind: Deployment}", "- {group: '*', kind: '*'}")
        self.assertFails("may not contain")
        self.edit(PROJ, "- {group: '*', kind: '*'}", "- {group: rbac.authorization.k8s.io, kind: ClusterRole}")
        self.assertFails("may not contain")

    def test_default_project_not_locked(self):
        self.edit("gitops/platform/projects/default.yaml", "sourceRepos: []", "sourceRepos: ['*']")
        self.assertFails("default project must be locked")

    def test_default_project_missing(self):
        (self.root / "gitops/platform/projects/default.yaml").unlink()
        self.assertFails("`default` project must be locked by a manifest")

    def test_namespace_shared_by_two_teams(self):
        self.edit("gitops/platform/projects/shop.yaml", "namespace: shop", "namespace: payments")
        self.assertFails("claimed by more than one project")

    def test_tenant_namespace_missing_label(self):
        self.edit("gitops/platform/tenants/shop.yaml", "    team: shop\n", "", 1)
        self.assertFails("needs a Namespace 'shop' labelled team=shop")


class Apps(Base):
    def test_project_default(self):
        self.edit(APPSET, "      project: payments\n", "      project: default\n")
        self.assertFails("must be an existing team AppProject")

    def test_project_taken_from_the_team_repository_fails(self):
        self.edit(APPSET, "      project: payments\n", "      project: '{{ .path.basename }}'\n")
        self.assertFails("must be a literal")

    def test_foreign_source_repo(self):
        self.edit(APPSET, "- repoURL: https://github.com/jkishor123/payments-deploy.git\n          targetRevision: main\n          ref: values",
                  "- repoURL: https://example.com/evil.git\n          targetRevision: main\n          ref: values")
        self.assertFails("the values source must be the team's repository")

    def test_generator_path_must_be_the_top_level_folders(self):
        self.edit(APPSET, '          - path: "*"\n', '          - path: "*/*"\n')
        self.assertFails("generator directories must be exactly")

    def test_values_file_must_be_the_folders_own(self):
        self.edit(APPSET, "$values/{{ .path.path }}/values.yaml", "$values/checkout/values.yaml")
        self.assertFails("chart helm must have only valueFiles exactly")

    def test_chart_source_must_be_the_golden_path(self):
        self.edit(APPSET, "path: gitops/templates/service", "path: gitops/platform/projects")
        self.assertFails("the chart source must be")

    def test_standalone_application_source_repo(self):
        app = ("apiVersion: argoproj.io/v1alpha1\nkind: Application\nmetadata: {name: x, namespace: argocd}\nspec:\n  project: payments\n"
               "  source: {repoURL: %s, path: p, targetRevision: main}\n  destination: {server: https://kubernetes.default.svc, namespace: payments}\n")
        for ok in ("https://github.com/jkishor123/payments-deploy.git", "https://github.com/jkishor123/platform-infra.git"):
            (self.root / "gitops/extra.yaml").write_text(app % ok)
            self.assertClean()
        (self.root / "gitops/extra.yaml").write_text(app % "https://github.com/jkishor123/shop-deploy.git")
        self.assertFails("neither the team's deploy repository nor the platform repository")

    def test_standalone_application_must_use_a_team_project(self):
        app = ("apiVersion: argoproj.io/v1alpha1\nkind: Application\nmetadata: {name: x, namespace: argocd}\nspec:\n  project: %s\n"
               "  source: {repoURL: https://github.com/jkishor123/platform-infra.git, path: p, targetRevision: main}\n"
               "  destination: {server: https://kubernetes.default.svc, namespace: %s}\n")
        (self.root / "gitops/extra.yaml").write_text(app % ("payments", "payments"))
        self.assertClean()  # control: a well-formed Application passes
        (self.root / "gitops/extra.yaml").write_text(app % ("default", "payments"))
        self.assertFails("must be an existing team AppProject")
        (self.root / "gitops/extra.yaml").write_text(app % ("payments", "shop"))
        self.assertFails("must equal the project")


class EnvPaths(Base):
    def test_latest_tag(self):
        self.edit(PAY, 'tag: "1.0.0"', "tag: latest")
        self.assertFails("never 'latest'")

    def test_empty_tag(self):
        self.edit(PAY, 'tag: "1.0.0"', 'tag: ""')
        self.assertFails("image.tag")

    def test_tag_inside_repository(self):
        self.edit(PAY, "payments/checkout\n", "payments/checkout:latest\n")
        self.assertFails("must not carry a tag")

    def test_foreign_registry(self):
        self.edit(PAY, "000000000000.dkr.ecr.eu-central-1.amazonaws.com/payments/checkout", "docker.io/library/nginx")
        self.assertFails("not in an allowed registry")

    def test_registry_prefix_trick(self):
        self.edit(PAY, "000000000000.dkr.ecr.eu-central-1.amazonaws.com/payments", "000000000000.dkr.ecr.eu-central-1.amazonaws.com.evil.io/payments")
        self.assertFails("not in an allowed registry")

    def test_manifest_in_env_path(self):
        (self.root / "examples/team-repos/payments/checkout/clusterrole.yaml").write_text("kind: ClusterRole\n")
        self.assertFails("may hold only <service>/values.yaml")

    def test_deeper_folder(self):
        (self.root / "examples/team-repos/payments/checkout/extra").mkdir()
        self.assertFails("deeper than")

    def test_team_mismatch(self):
        self.edit(PAY, "team: payments", "team: shop")
        self.assertFails("values.team")

    def test_service_mismatch(self):
        self.edit(PAY, "service: checkout", "service: other")
        self.assertFails("values.service")

    def test_digest_pinned_example_is_not_a_tag_problem_but_the_repository_rule_holds(self):
        self.edit(PAY, "payments/checkout\n", "payments/checkout@sha256:" + "a" * 64 + "\n")
        self.assertFails("must not carry a tag or digest")


class Rendered(Base):
    T = "gitops/templates/service/templates/"

    def test_chart_renders_a_cluster_scoped_kind(self):
        (self.root / (self.T + "role.yaml")).write_text("apiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRole\nmetadata: {name: x}\nrules: []\n")
        self.assertFails("cluster-scoped kind ClusterRole")

    def test_chart_renders_a_kind_the_project_does_not_allow(self):
        (self.root / (self.T + "cm2.yaml")).write_text("apiVersion: v1\nkind: Secret\nmetadata: {name: x, namespace: {{ .Release.Namespace }}}\n")
        self.assertFails("core/Secret", "does not whitelist")

    def test_chart_renders_into_another_namespace(self):
        self.edit(self.T + "service.yaml", "namespace: {{ .Release.Namespace }}", "namespace: shop")
        self.assertFails("rendered into namespace 'shop'")

    def test_chart_hardcodes_latest(self):
        self.edit(self.T + "deployment.yaml", '"{{ .Values.image.repository }}:{{ .Values.image.tag }}"', '"{{ .Values.image.repository }}:latest"')
        self.assertFails("has no explicit tag or uses latest")

    def test_chart_hardcodes_a_foreign_registry(self):
        self.edit(self.T + "deployment.yaml", '"{{ .Values.image.repository }}:{{ .Values.image.tag }}"', '"docker.io/library/busybox:1.36"')
        self.assertFails("is not from an allowed registry")

    def test_helm_failure_is_reported(self):
        self.edit(PAY, "environment: sandbox", "environment: nowhere")  # rejected by values.schema.json
        self.assertFails("helm template failed")


class Owners(Base):
    CO = ".github/CODEOWNERS"
    GO = "/gitops/                              @your-org/platform-team @your-org/security-team\n"

    def test_a_team_line_for_a_gitops_path_is_refused(self):
        (self.root / self.CO).write_text((self.root / self.CO).read_text() + "/gitops/platform/applicationsets/teams/payments.yaml @your-org/payments-team\n")
        self.assertFails("must be owned by platform + security only")

    def test_a_team_line_for_the_dormant_prod_folder_is_refused(self):
        (self.root / self.CO).write_text((self.root / self.CO).read_text() + "/gitops/env/prod/payments/ @your-org/payments-team\n")
        self.assertFails("gitops/env/prod/payments/checkout/values.yaml must be owned by platform + security only")

    def test_platform_files_without_security(self):
        self.edit(self.CO, self.GO, "/gitops/                              @your-org/platform-team\n")
        self.assertFails("must be owned by the platform and security teams")

    def test_gitops_without_any_rule_is_refused(self):
        t = (self.root / self.CO).read_text().replace(self.GO, "")
        (self.root / self.CO).write_text(t.replace("/examples/team-repos/                 @your-org/platform-team @your-org/security-team\n", ""))
        self.assertFails("CODEOWNERS:")


class Schemas(Base):
    def test_edited_schema(self):
        p = self.root / "gitops/schemas/crds/argoproj.io/appproject_v1alpha1.json"
        p.write_text(p.read_text() + " ")
        self.assertFails("sha256 differs")

    def test_unlisted_schema(self):
        (self.root / "gitops/schemas/crds/extra.json").write_text("{}")
        self.assertFails("not listed in SHA256SUMS")

    def test_missing_schema(self):
        (self.root / "gitops/schemas/crds/argoproj.io/appproject_v1alpha1.json").unlink()
        self.assertFails("listed but missing")


class Contract(Base):
    def test_helper_joins_in_another_order(self):
        self.edit("gitops/templates/service/templates/_helpers.tpl", ".root.Values.service .root.Values.environment", ".root.Values.environment .root.Values.service")
        self.assertFails("service.ssmPath must join team, service, environment, resource, attribute")

    def test_module_renames_an_attribute(self):
        self.edit("modules/messaging/sqs-queue/main.tf", "queue_url = aws_sqs_queue.this.url", "queue_uri = aws_sqs_queue.this.url")
        self.assertFails("publishes ['dlq_arn', 'dlq_url', 'queue_arn', 'queue_uri'], not 'queue_url'")

    def test_module_renames_a_literal_attribute(self):
        self.edit("modules/storage/s3-bucket/main.tf", '"${local.ssm_prefix}/bucket_name"', '"${local.ssm_prefix}/bucket_id"')
        self.assertFails("not 'bucket_name'")

    def test_module_reorders_the_path(self):
        self.edit("modules/messaging/sqs-queue/main.tf", 'ssm_prefix = "/${var.team}/${var.service}/${var.environment}/${var.name}"',
                  'ssm_prefix = "/${var.team}/${var.environment}/${var.service}/${var.name}"')
        self.assertFails("contract broken")

    def test_no_stack_publishes_the_path(self):
        shutil.rmtree(self.root / "live/non-prod/sandbox/payments/jobs")
        self.assertFails("no catalog module instance in live/ publishes payments/checkout/sandbox/jobs")

    def test_stack_turns_publishing_off(self):
        self.edit("live/non-prod/sandbox/payments/jobs/main.tf", 'name        = "jobs"', 'name        = "jobs"\n  publish_to_ssm = false')
        self.assertFails("no catalog module instance")

    def test_example_asks_for_an_attribute_nobody_publishes(self):
        self.edit(PAY, "attribute: queue_url", "attribute: queue_endpoint")
        self.assertFails("publishes", "not 'queue_endpoint'")

    def test_chart_reads_another_teams_path(self):
        (self.root / "gitops/templates/service/templates/es2.yaml").write_text(
            "apiVersion: external-secrets.io/v1\nkind: ExternalSecret\nmetadata: {name: x, namespace: {{ .Release.Namespace }}}\n"
            "spec:\n  data:\n    - {secretKey: K, remoteRef: {key: /shop/storefront/sandbox/orders/queue_url}}\n")
        self.assertFails("outside the namespace 'payments'")

    def test_other_published_attributes_are_accepted(self):
        self.edit(PAY, "attribute: bucket_name", "attribute: bucket_arn")
        self.assertClean()


SHOPSET = "gitops/platform/applicationsets/teams/shop.yaml"
SEED = "examples/team-repos"
PAYREPO = "https://github.com/jkishor123/payments-deploy.git"
SHOPREPO = "https://github.com/jkishor123/shop-deploy.git"


class PerTeam(Base):
    """ADR 0020: one ApplicationSet, AppProject, namespace and repository per team; literals; no cross references."""

    def copy(self, src, dst, old, new):
        s = self.root / src
        d = self.root / dst
        d.write_text(s.read_text().replace(old, new))

    def test_baseline_is_clean_and_seed_folders_become_applications(self):
        self.assertClean()

    def test_team_without_an_applicationset(self):
        (self.root / SHOPSET).unlink()
        self.assertFails("team 'shop' needs exactly one ApplicationSet (found 0")

    def test_team_with_two_applicationsets(self):
        self.copy(APPSET, "gitops/platform/applicationsets/teams/payments-second.yaml", "name: team-payments", "name: team-payments-second")
        self.assertFails("team 'payments' needs exactly one ApplicationSet (found 2")

    def test_team_with_two_appprojects(self):
        self.copy(PROJ, "gitops/platform/projects/payments-copy.yaml", "x", "x")
        self.assertFails("AppProject 'payments' is defined twice")

    def test_team_with_two_tenant_namespaces(self):
        self.copy("gitops/platform/tenants/payments.yaml", "gitops/platform/tenants/payments2.yaml", "x", "x")
        self.assertFails("tenant Namespace 'payments' is defined twice")

    def test_two_teams_on_one_repository(self):
        self.edit(SHOPSET, SHOPREPO, PAYREPO, count=2)
        self.assertFails("share the repository", "must be the team's deploy repository")

    def test_project_lists_another_teams_repository(self):
        self.set_source_repos(PROJ, [SHOPREPO, "https://github.com/jkishor123/platform-infra.git"])
        self.assertFails("sourceRepos must be exactly")

    def test_project_lists_an_extra_repository(self):
        self.set_source_repos(PROJ, [PAYREPO, "https://github.com/jkishor123/platform-infra.git", SHOPREPO])
        self.assertFails("sourceRepos must be exactly")

    def test_project_without_the_platform_repository(self):
        self.set_source_repos(PROJ, [PAYREPO])
        self.assertFails("sourceRepos must be exactly")

    def test_project_repository_order_is_part_of_the_contract(self):
        self.set_source_repos(PROJ, ["https://github.com/jkishor123/platform-infra.git", PAYREPO])
        self.assertFails("sourceRepos must be exactly")

    def test_team_id_that_is_a_dash_prefix_of_another(self):
        self.copy("gitops/platform/projects/shop.yaml", "gitops/platform/projects/shop-x.yaml", "shop", "shop-x")
        self.copy("gitops/platform/tenants/shop.yaml", "gitops/platform/tenants/shop-x.yaml", "shop", "shop-x")
        self.assertFails("could collide")

    # -- the ApplicationSet is platform-owned: nothing a team writes can choose the repository, project or namespace
    def test_generator_repository_from_a_template(self):
        self.edit(APPSET, "        repoURL: https://github.com/jkishor123/payments-deploy.git\n        revision", "        repoURL: '{{ .path.basename }}'\n        revision")
        self.assertFails("generator repoURL must be a literal")

    def test_generator_repository_is_another_teams(self):
        self.edit(APPSET, "        repoURL: https://github.com/jkishor123/payments-deploy.git\n        revision", f"        repoURL: {SHOPREPO}\n        revision")
        self.assertFails("generator repository", "must be the team's deploy repository")

    def test_namespace_from_a_template(self):
        self.edit(APPSET, "        namespace: payments\n", "        namespace: '{{ .path.basename }}'\n")
        self.assertFails("destination.namespace must be a literal", "must be the literal team namespace")

    def test_namespace_of_another_team(self):
        self.edit(APPSET, "        namespace: payments\n", "        namespace: shop\n")
        self.assertFails("must be the literal team namespace 'payments'")

    def test_destination_server_from_a_template(self):
        self.edit(APPSET, "        server: https://kubernetes.default.svc\n        namespace: payments", "        server: '{{ .path.basename }}'\n        namespace: payments")
        self.assertFails("destination.server must be a literal")

    def test_project_of_another_team(self):
        self.edit(APPSET, "      project: payments\n", "      project: shop\n")
        self.assertFails("generator repository")

    def test_template_patch_is_refused(self):
        self.edit(APPSET, "spec:\n  goTemplate: true\n", "spec:\n  goTemplate: true\n  templatePatch: |\n    spec:\n      project: '{{ .path.basename }}'\n")
        self.assertFails("spec.templatePatch is not allowed")

    def test_files_generator_is_refused(self):
        self.edit(APPSET, "        directories:\n          - path: \"*\"\n          - path: \".*\"       # no hidden folder (.github, .git) becomes an app\n            exclude: true\n", "        files:\n          - path: \"*/config.json\"\n")
        self.assertFails("generator key 'files' is not allowed")

    def test_second_generator_is_refused(self):
        self.edit(APPSET, "  template:\n", "    - list: {elements: [{x: y}]}\n  template:\n")
        self.assertFails("exactly one git generator")

    def test_hidden_folders_must_stay_excluded(self):
        self.edit(APPSET, "          - path: \".*\"       # no hidden folder (.github, .git) becomes an app\n            exclude: true\n", "")
        self.assertFails("generator directories must be exactly")

    def test_inline_helm_parameters_are_refused(self):
        self.edit(APPSET, "            valueFiles:\n", "            parameters: [{name: team, value: shop}]\n            valueFiles:\n")
        self.assertFails("chart helm must have only valueFiles")

    def test_application_name_not_from_the_folder(self):
        self.edit(APPSET, "'payments-{{ .path.basename }}'", "'{{ .path.basename }}'")
        self.assertFails("Application name must be 'payments-{{ .path.basename }}'")

    def test_chart_from_the_team_repository(self):
        self.edit(APPSET, "- repoURL: https://github.com/jkishor123/platform-infra.git\n          targetRevision: main\n          path: gitops/templates/service",
                  f"- repoURL: {PAYREPO}\n          targetRevision: main\n          path: gitops/templates/service")
        self.assertFails("the chart source must be")

    def test_revision_from_a_template(self):
        self.edit(APPSET, "          targetRevision: main\n          ref: values", "          targetRevision: '{{ .path.basename }}'\n          ref: values")
        self.assertFails("values source targetRevision must be a literal")

    # -- no team file refers to another team's repository
    def test_a_team_file_refers_to_another_teams_repository(self):
        (self.root / PAY).write_text((self.root / PAY).read_text() + "# deploys like shop-deploy\n")
        self.assertFails("refers to team 'shop'")
        (self.root / PAY).write_text((self.root / PAY).read_text().replace("shop-deploy", "payments-deploy"))
        self.assertClean()   # control: naming its own repository is fine

    def test_kind_values_of_a_team_refer_to_another_teams_repository(self):
        p = self.root / "local/kind/values/shop/storefront.yaml"
        p.write_text(p.read_text() + "# see payments-deploy\n")
        self.assertFails("refers to team 'payments'")

    # -- the seed content of a team repository
    def test_extra_file_in_a_team_repository(self):
        (self.root / SEED / "payments/notes.txt").write_text("x")
        self.assertFails("may hold only <service>/values.yaml")

    def test_codeowners_and_readme_templates_are_allowed(self):
        (self.root / SEED / "payments/README.md").write_text("# payments-deploy\n")
        (self.root / SEED / "payments/CODEOWNERS").write_text("* @your-org/payments-team\n")
        self.assertClean()

    def test_hidden_folder_in_a_team_repository(self):
        (self.root / SEED / "payments/.github").mkdir()
        (self.root / SEED / "payments/.github/values.yaml").write_text((self.root / PAY).read_text())
        self.assertFails("service folder '.github'")

    def test_service_folder_that_is_not_a_valid_name(self):
        (self.root / SEED / "payments/my_svc").mkdir()
        self.assertFails("service folder 'my_svc'")
        shutil.rmtree(self.root / SEED / "payments/my_svc")
        (self.root / SEED / ("payments/" + "x" * 41)).mkdir()
        self.assertFails("service folder")

    def test_team_folder_without_a_project(self):
        (self.root / SEED / "ghost/app").mkdir(parents=True)
        (self.root / SEED / "ghost/app/values.yaml").write_text((self.root / PAY).read_text())
        self.assertFails("team folder 'ghost' has no team AppProject")

    def test_team_folder_named_default(self):
        (self.root / SEED / "default/app").mkdir(parents=True)
        (self.root / SEED / "default/app/values.yaml").write_text((self.root / PAY).read_text())
        self.assertFails("'default'")

    def test_values_file_at_the_top_of_the_team_repository(self):
        (self.root / SEED / "payments/values.yaml").write_text("team: payments\n")
        self.assertFails("may hold only <service>/values.yaml")

    def test_a_service_folder_that_claims_another_team(self):
        self.edit(PAY, "team: payments", "team: shop")
        self.assertFails("values.team 'shop' must equal the team 'payments'")


BOOT = "gitops/bootstrap/platform-project.yaml"
ROOTAPP = "gitops/bootstrap/platform-root.yaml"
POLICY = "gitops/platform/kyverno/policies/require-team-label.yaml"
KUST = "gitops/platform/kustomization.yaml"


class Platform(Base):
    """ADR 0018: the platform project, the root Application, platform namespaces, exemptions, dormant examples."""

    def test_platform_project_foreign_repo(self):
        self.edit(BOOT, "- https://github.com/jkishor123/platform-infra.git", "- https://example.com/evil.git")
        self.assertFails("sourceRepos must be the platform repository")

    def test_platform_project_wildcard_namespace_and_server(self):
        self.edit(BOOT, "namespace: monitoring", "namespace: '*'")
        self.assertFails("not an explicit platform or tenant namespace")
        self.edit(BOOT, "namespace: '*'", "namespace: monitoring")
        self.edit(BOOT, "{server: https://kubernetes.default.svc, namespace: shop}", "{server: '*', namespace: shop}")
        self.assertFails("destination server must be the in-cluster server")

    def test_platform_project_unlisted_namespace(self):
        self.edit(BOOT, "namespace: monitoring", "namespace: kube-system")
        self.assertFails("not an explicit platform or tenant namespace")

    def test_a_team_cannot_name_a_project_platform(self):
        t = (self.root / "gitops/platform/projects/shop.yaml").read_text().replace("name: shop", "name: platform", 1)
        (self.root / "gitops/platform/projects/platform.yaml").write_text(t)
        self.assertFails("`platform` is reserved")

    def test_bootstrap_missing(self):
        (self.root / ROOTAPP).unlink()
        self.assertFails("platform-project.yaml and platform-root.yaml are required")

    def test_root_app_must_be_automated_and_without_finalizer(self):
        self.edit(ROOTAPP, "    automated:\n      prune: true\n      selfHeal: true\n", "    syncOptions: []\n")
        self.edit(ROOTAPP, "    syncOptions:\n      - CreateNamespace=false\n      - PruneLast=true\n", "")
        self.assertFails("must have automated sync")
        self.edit(ROOTAPP, "  namespace: argocd\nspec:", "  namespace: argocd\n  finalizers: [resources-finalizer.argocd.argoproj.io]\nspec:")
        self.assertFails("no finalizer on the root Application")

    def test_root_app_wrong_path(self):
        self.edit(ROOTAPP, "path: gitops/platform", "path: gitops")
        self.assertFails("must sync gitops/platform")

    def test_platform_app_in_a_team_project_or_foreign_repo(self):
        self.edit(ROOTAPP, "project: platform", "project: payments")
        self.assertFails("must use the `platform` project")
        self.edit(ROOTAPP, "project: payments", "project: platform")
        self.edit(ROOTAPP, "repoURL: https://github.com/jkishor123/platform-infra.git", "repoURL: https://example.com/evil.git")
        self.assertFails("is not the platform repository or an allowed chart repository")

    def test_platform_app_chart_from_an_unlisted_repository(self):
        self.edit("gitops/platform/apps/loki.yaml", "repoURL: https://grafana.github.io/helm-charts", "repoURL: https://charts.example.com")
        self.assertFails("is not the platform repository or an allowed chart repository")

    def test_platform_project_with_an_unlisted_chart_repository(self):
        self.edit(BOOT, "    - https://grafana.github.io/helm-charts", "    - https://charts.example.com")
        self.assertFails("sourceRepos must be the platform repository")

    def test_chart_version_differs_from_versions_env(self):
        self.edit("gitops/platform/apps/loki.yaml", "targetRevision: 7.7.0", "targetRevision: 7.7.1")
        self.assertFails("differs from LOKI_CHART_VERSION")

    def test_chart_without_sha256(self):
        self.edit("gitops/versions.env", "LOKI_CHART_SHA256=174c803546f65879a5b4dac60d2780621fd69bc790c1e66de936046e43ccbc43", "LOKI_CHART_SHA256=abc")
        self.assertFails("LOKI_CHART_SHA256 must be a sha256")

    def test_chart_range_is_refused(self):
        self.edit("gitops/platform/apps/alloy.yaml", "targetRevision: 1.17.0", "targetRevision: '1.*'")
        self.assertFails("must pin an exact version")

    def test_kind_values_render_a_kind_the_project_does_not_whitelist(self):
        self.edit("gitops/platform/projects/payments.yaml", "    - {group: monitoring.coreos.com, kind: ServiceMonitor}", "    - {group: autoscaling, kind: HorizontalPodAutoscaler}")
        self.assertFails("monitoring.coreos.com/ServiceMonitor, which the AppProject 'payments' does not whitelist")

    def test_kind_values_with_a_foreign_registry(self):
        self.edit("local/kind/values/payments/checkout.yaml", "kind.local/payments/checkout", "docker.io/evil/checkout")
        self.assertFails("is not from an allowed registry")

    def test_platform_namespace_labelled_as_tenant(self):
        (self.root / "gitops/platform/ns.yaml").write_text(
            "apiVersion: v1\nkind: Namespace\nmetadata:\n  name: monitoring\n  labels: {platform.ztask.com/tenant: 'true'}\n")
        self.assertFails("platform namespace 'monitoring' must not carry")

    def test_kind_overlay_namespace_is_checked_too(self):
        (self.root / "local/kind/ns.yaml").write_text(
            "apiVersion: v1\nkind: Namespace\nmetadata:\n  name: gitea\n  labels: {platform.ztask.com/tenant: 'true'}\n")
        self.assertFails("platform namespace 'gitea' must not carry")

    def test_policy_exemption_list_drifts(self):
        self.edit(POLICY, ", 'monitoring']", "]")
        self.assertFails("differ from the platform list")

    def test_a_tenant_namespace_is_exempted(self):
        self.edit(POLICY, ", 'monitoring']", ", 'monitoring', 'payments']")
        self.assertFails("a tenant must never be exempt")

    def test_policy_without_exemption_condition(self):
        self.edit(POLICY, "!(object.metadata.namespace in [", "!(object.metadata.namespace == 'x' || false) || (")
        self.assertFails("no platform-namespace exemption condition")

    def test_dormant_example_listed_in_a_kustomization(self):
        self.edit(KUST, "  - applicationsets/teams/payments.yaml\n", "  - applicationsets/teams/payments.yaml\n  - applicationsets/teams/payments-prod.example.yaml\n")
        self.assertFails("a dormant example; examples must never be applied")

    def test_dormant_example_listed_in_the_kind_overlay(self):
        self.edit("local/kind/platform/kustomization.yaml", "resources:\n", "resources:\n  - ../../../gitops/platform/applicationsets/teams/payments-prod.example.yaml\n")
        self.assertFails("a dormant example")

    def test_prod_example_is_checked_like_any_environment(self):
        self.edit("gitops/env/prod/payments/checkout/values.yaml", 'tag: "1.0.0"', 'tag: "latest"')
        self.assertFails("never 'latest'")


if __name__ == "__main__":
    unittest.main()
