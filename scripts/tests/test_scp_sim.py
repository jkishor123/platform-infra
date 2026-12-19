"""Scenario table for the generated SCPs, evaluated by the scp_sim MODEL (not by AWS)."""
import json, subprocess, sys, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from scp_sim import evaluate, load_rendered

ACCT = "123456789012"
ROOT_USER = f"arn:aws:iam::{ACCT}:root"
ADMIN = f"arn:aws:iam::{ACCT}:role/aws-reserved/sso.amazonaws.com/eu-central-1/AWSReservedSSO_PlatformAdmin_abc123"
BG = f"arn:aws:iam::{ACCT}:role/aws-reserved/sso.amazonaws.com/eu-central-1/AWSReservedSSO_BreakGlass_abc123"
BOOT = f"arn:aws:iam::{ACCT}:role/OrganizationAccountAccessRole"
TFAPPLY = f"arn:aws:iam::{ACCT}:role/tf-apply"
EU, EU2, US_E, US_W = "eu-central-1", "eu-west-3", "us-east-1", "us-west-2"
TF_APPLY_ROLE = f"arn:aws:iam::{ACCT}:role/tf-apply"
BOUNDARY = f"arn:aws:iam::{ACCT}:policy/tf-apply-boundary"
OIDC = f"arn:aws:iam::{ACCT}:oidc-provider/token.actions.githubusercontent.com"
WORKLOAD = f"arn:aws:iam::{ACCT}:role/workload/app"
INSTANCE = f"arn:aws:ec2:{EU}:{ACCT}:instance/i-0123456789abcdef0"
NIC = f"arn:aws:ec2:{EU}:{ACCT}:network-interface/*"


def render():
    d = ROOT / "tests" / "scp-render"
    for cmd in (["init", "-input=false"], ["apply", "-auto-approve", "-input=false", "-no-color"]):
        r = subprocess.run(["terraform", f"-chdir={d}", *cmd], capture_output=True, text=True)
        assert r.returncode == 0, r.stdout + r.stderr
    out = subprocess.run(["terraform", f"-chdir={d}", "output", "-json", "policies"], capture_output=True, text=True, check=True).stdout
    return load_rendered(json.loads(out))


POL = render()
ROOT_SET = ["guardrails-core", "region-restriction", "security-floor"]
SETS = {
    "prod": ROOT_SET + ["prod-hardening"],
    "nonprod": ROOT_SET + ["nonprod-cost"],
    "pci": ROOT_SET + ["prod-hardening", "pci-cde"],
}


def denied(setname, action, principal, region=EU, resource="*", **ctx):
    docs = {n: POL[n]["doc"] for n in SETS[setname]}
    return evaluate(docs, action, resource, {"aws:PrincipalArn": principal, "aws:RequestedRegion": region, **ctx})


# (set, action, principal, region, resource, extra-context, expected_denied, expected_by_prefix)
CASES = [
    ("prod", "s3:ListBucket", ROOT_USER, EU, "*", {}, True, "guardrails-core:DenyRootUser"),
    ("prod", "iam:CreateAccessKey", ADMIN, US_E, "*", {}, True, "guardrails-core:DenyLongLivedCredentials"),
    ("prod", "iam:CreateAccessKey", BG, US_E, "*", {}, True, "guardrails-core:DenyLongLivedCredentials"),  # no exemption, even break-glass
    ("prod", "organizations:LeaveOrganization", ADMIN, US_E, "*", {}, True, "guardrails-core:DenyLeaveOrganization"),
    ("prod", "ec2:DescribeInstances", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "ec2:DescribeInstances", TFAPPLY, US_W, "*", {}, True, "region-restriction"),
    ("prod", "iam:CreateRole", TFAPPLY, US_E, "*", {}, False, None),            # global service allowed from us-east-1
    ("prod", "sts:AssumeRole", ADMIN, US_W, "*", {}, False, None),
    ("prod", "s3:CreateBucket", ADMIN, EU2, "*", {}, False, None),
    ("prod", "s3:CreateBucket", ADMIN, US_E, "*", {}, True, "region-restriction"),
    ("prod", "cloudtrail:StopLogging", ADMIN, EU, "*", {}, True, "guardrails-core:DenyDisablingAuditServices"),
    ("prod", "cloudtrail:StopLogging", TFAPPLY, EU, "*", {}, True, "guardrails-core:DenyDisablingAuditServices"),
    ("prod", "cloudtrail:StopLogging", BG, EU, "*", {}, False, None),
    # legitimate pipeline work must NOT be blocked (reviewer finding M1/H2): the trail and Config are maintained by tf-apply
    ("prod", "cloudtrail:UpdateTrail", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "cloudtrail:UpdateTrail", ADMIN, EU, "*", {}, True, "guardrails-core:DenyTrailChangesExceptPipeline"),
    ("prod", "cloudtrail:CreateTrail", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "config:PutConfigurationRecorder", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "config:PutDeliveryChannel", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "s3:PutBucketPolicy", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "guardduty:CreateDetector", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "securityhub:EnableSecurityHub", TFAPPLY, EU2, "*", {}, False, None),
    ("prod", "kms:CreateKey", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "ec2:DescribeInstances", BG, US_W, "*", {}, False, None),  # break-glass can clean up in any region (L2)
    ("prod", "ram:CreateResourceShare", TFAPPLY, US_E, "*", {}, False, None),
    ("prod", "guardduty:DeleteDetector", ADMIN, EU, "*", {}, True, "guardrails-core:DenyDisablingAuditServices"),
    ("prod", "s3:PutAccountPublicAccessBlock", TFAPPLY, EU, "*", {}, False, None),
    ("prod", "s3:PutAccountPublicAccessBlock", ADMIN, EU, "*", {}, True, "guardrails-core:DenyChangingAccountProtections"),
    ("prod", "iam:PutRolePolicy", TFAPPLY, US_E, TF_APPLY_ROLE, {}, True, "guardrails-core:ProtectCiIdentity"),  # pipeline cannot edit its own identity
    ("prod", "iam:CreatePolicyVersion", TFAPPLY, US_E, BOUNDARY, {}, True, "guardrails-core:ProtectCiIdentity"),
    ("prod", "iam:UpdateOpenIDConnectProviderThumbprint", ADMIN, US_E, OIDC, {}, True, "guardrails-core:ProtectCiIdentity"),
    ("prod", "iam:PutRolePolicy", TFAPPLY, US_E, WORKLOAD, {}, False, None),
    ("prod", "iam:PutRolePolicy", BG, US_E, TF_APPLY_ROLE, {}, False, None),
    ("prod", "iam:PutRolePolicy", BOOT, US_E, TF_APPLY_ROLE, {}, False, None),   # bootstrap exemption (removed with 3c)
    ("prod", "ec2:RunInstances", TFAPPLY, EU, INSTANCE, {"ec2:MetadataHttpTokens": "optional"}, True, "security-floor:RequireImdsV2"),
    ("prod", "ec2:RunInstances", TFAPPLY, EU, INSTANCE, {}, True, "security-floor:RequireImdsV2"),  # missing key + negated operator => deny
    ("prod", "ec2:RunInstances", TFAPPLY, EU, INSTANCE, {"ec2:MetadataHttpTokens": "required"}, False, None),
    ("prod", "s3:PutBucketAcl", ADMIN, EU, "*", {"s3:x-amz-acl": "public-read"}, True, "security-floor:DenyPublicS3Acls"),
    ("prod", "s3:PutBucketAcl", ADMIN, EU, "*", {"s3:x-amz-acl": "private"}, False, None),
    ("prod", "kms:ScheduleKeyDeletion", ADMIN, EU, "*", {}, True, "prod-hardening:DenyKeyAndBackupDestruction"),
    ("prod", "kms:ScheduleKeyDeletion", BG, EU, "*", {}, False, None),
    ("nonprod", "kms:ScheduleKeyDeletion", ADMIN, EU, "*", {}, False, None),     # prod-only rule
    ("nonprod", "ec2:RunInstances", TFAPPLY, EU, INSTANCE, {"ec2:MetadataHttpTokens": "required", "ec2:InstanceType": "p4d.24xlarge"}, True, "nonprod-cost:DenyCostlyInstanceTypes"),
    ("nonprod", "ec2:RunInstances", TFAPPLY, EU, INSTANCE, {"ec2:MetadataHttpTokens": "required", "ec2:InstanceType": "t3.micro"}, False, None),
    ("prod", "ec2:RunInstances", TFAPPLY, EU, INSTANCE, {"ec2:MetadataHttpTokens": "required", "ec2:InstanceType": "p4d.24xlarge"}, False, None),  # cost rule is non-prod only
    ("nonprod", "ec2:PurchaseReservedInstancesOffering", ADMIN, EU, "*", {}, True, "nonprod-cost:DenyCommitments"),
    # ADR 0009: uniform networking, so PCI accounts may create IGWs and TGW attachments
    ("pci", "ec2:CreateInternetGateway", TFAPPLY, EU, "*", {}, False, None),
    ("pci", "ec2:CreateTransitGatewayVpcAttachment", TFAPPLY, EU, "*", {}, False, None),
    # only the pipeline may attach to the mesh: a human or app role in any account must not (rogue-CIDR hijack, review H1)
    ("prod", "ec2:CreateTransitGatewayVpcAttachment", ADMIN, EU, "*", {}, True, "guardrails-core:DenyTgwAttachmentExceptPipeline"),
    ("nonprod", "ec2:CreateTransitGatewayVpcAttachment", WORKLOAD, EU, "*", {}, True, "guardrails-core:DenyTgwAttachmentExceptPipeline"),
    ("nonprod", "ec2:AcceptTransitGatewayVpcAttachment", ADMIN, EU, "*", {}, True, "guardrails-core:DenyTgwAttachmentExceptPipeline"),
    ("prod", "ec2:CreateTransitGateway", ADMIN, EU, "*", {}, True, "guardrails-core:DenyTgwAttachmentExceptPipeline"),
    ("prod", "ec2:CreateTransitGatewayVpcAttachment", BG, EU, "*", {}, False, None),
    ("prod", "ec2:DescribeTransitGateways", ADMIN, EU, "*", {}, False, None),
    ("prod", "sts:AssumeRoot", ADMIN, EU, "*", {}, True, "guardrails-core:DenyAssumeRootExceptBreakGlass"),
    ("nonprod", "sts:AssumeRoot", WORKLOAD, EU, "*", {}, True, "guardrails-core:DenyAssumeRootExceptBreakGlass"),
    # review H1: exempt identities cannot be rewritten by ordinary admins
    ("nonprod", "iam:UpdateAssumeRolePolicy", ADMIN, EU, "arn:aws:iam::222222222222:role/OrganizationAccountAccessRole", {}, True, "guardrails-core:ProtectBreakGlassIdentity"),
    ("nonprod", "iam:CreateRole", ADMIN, EU, "arn:aws:iam::222222222222:role/aws-reserved/sso.amazonaws.com/eu-central-1/AWSReservedSSO_BreakGlass_abc", {}, True, "guardrails-core:ProtectBreakGlassIdentity"),
    ("nonprod", "iam:AttachRolePolicy", ADMIN, EU, "arn:aws:iam::222222222222:role/OrganizationAccountAccessRole", {}, True, "guardrails-core:ProtectBreakGlassIdentity"),
    ("nonprod", "iam:CreateRole", ADMIN, EU, "arn:aws:iam::222222222222:role/app-role", {}, False, None),
    ("prod", "s3:BypassGovernanceRetention", TFAPPLY, EU, "*", {}, True, "guardrails-core:DenyGovernanceBypassExceptBreakGlass"),
    ("prod", "s3:BypassGovernanceRetention", ADMIN, EU, "*", {}, True, "guardrails-core:DenyGovernanceBypassExceptBreakGlass"),
    ("prod", "s3:BypassGovernanceRetention", BG, EU, "*", {}, False, None),
    ("prod", "sts:AssumeRoot", BG, EU, "*", {}, False, None),
    ("prod", "sts:AssumeRoot", TFAPPLY, EU, "*", {}, False, None),
    ("pci", "ec2:CreateNatGateway", TFAPPLY, EU, "*", {}, False, None),
    ("pci", "ec2:CreateVpnConnection", TFAPPLY, EU, "*", {}, True, "pci-cde:DenyCrossAccountNetworkLinks"),
    ("prod", "ec2:CreateInternetGateway", TFAPPLY, EU, "*", {}, False, None),
    ("pci", "ec2:CreateVpcPeeringConnection", ADMIN, EU, "*", {}, True, "pci-cde:DenyCrossAccountNetworkLinks"),
    ("pci", "ec2:RunInstances", TFAPPLY, EU, NIC, {"ec2:MetadataHttpTokens": "required", "ec2:AssociatePublicIpAddress": "true"}, True, "pci-cde:DenyPublicIpAtLaunch"),
    ("pci", "ec2:RunInstances", TFAPPLY, EU, NIC, {"ec2:MetadataHttpTokens": "required", "ec2:AssociatePublicIpAddress": "false"}, False, None),
]


class T(unittest.TestCase):
    def test_table(self):
        failures = []
        for i, (s, action, who, region, res, ctx, want, by) in enumerate(CASES):
            got, why = denied(s, action, who, region, res, **ctx)
            if got != want or (want and not (why or "").startswith(by)):
                failures.append(f"case {i}: {s} {action} as ...{who.split('/')[-1]} in {region}: expected denied={want} by {by}, got denied={got} by {why}")
        self.assertEqual(failures, [], "\n" + "\n".join(failures))

    def test_every_deny_statement_is_exercised(self):
        """A statement no scenario can trigger is untested policy: fail so the table grows with the catalog."""
        fired = set()
        for (st, action, who, region, res, ctx, want, by) in CASES:
            got, why = denied(st, action, who, region, res, **ctx)
            if got:
                fired.add(why)
        missing = [f"{n}:{x['Sid']}" for n, p in POL.items() for x in p["doc"]["Statement"] if f"{n}:{x['Sid']}" not in fired]
        self.assertEqual(missing, [], "statements with no scenario that triggers them: " + ", ".join(missing))

    def test_unsupported_constructs_fail_loudly(self):
        with self.assertRaises(NotImplementedError):
            evaluate({"x": {"Statement": [{"Effect": "Deny", "Action": "*", "Resource": "*", "Condition": {"DateGreaterThan": {"aws:CurrentTime": "2020-01-01"}}}]}}, "s3:ListBucket")
        with self.assertRaises(NotImplementedError):
            evaluate({"x": {"Statement": [{"Effect": "Allow", "Action": "*", "Resource": "*"}]}}, "s3:ListBucket")


if __name__ == "__main__":
    unittest.main()
