#!/usr/bin/env bash
# EKS cluster module on Moto: cluster, node group, KMS keys, log group, IAM roles and launch template applied through the real module
# code, then read back through the AWS API. Emulator only (LocalStack does NOT include EKS on our licence: docs/spike/SUMMARY.md).
# The scratch copy of the module DROPS what Moto cannot do (the committed module is untouched, and the script asserts each drop happened):
#   - the managed add-ons (vpc-cni, kube-proxy, eks-pod-identity-agent, coredns): Moto has no add-on API (404)
#   - access entries and access-policy associations: Moto has no such API (404) and ignores --access-config
#   - attachments of the AWS-managed EKS policies: Moto does not ship them
#   - the cluster-security-group SSM parameter: Moto returns an empty security group id
# and the root sets deletion_protection = false (Moto does not return it; the provider then crashes on the update it plans).
# NOT covered, so UNPROVEN anywhere: add-on / node-group ordering, nodes joining, CNI and CoreDNS health, access-entry and Pod Identity behaviour,
# envelope encryption actually working, IMDSv2 actually enforced on an instance, key-policy and IAM evaluation, any real EKS behaviour.
# The node group and launch template do not read back faithfully on Moto (old Kubernetes version, default SSH key, template tag specification),
# so a second plan is informational: it may differ in those two resources only, anything else fails the harness.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"
EP="http://127.0.0.1:5555"
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-central-1 AWS_ENDPOINT_URL="$EP" AWS_EC2_METADATA_DISABLED=true TF_CLI_ARGS="-no-color"
export AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_CONFIG_FILE=/dev/null
PY=python3
W="$(mktemp -d)"; trap 'rm -rf "$W" || true; docker compose -f "$ROOT/local/docker-compose.yml" --profile moto down >/dev/null 2>&1 || true' EXIT
PASSES=0
pass(){ echo "PASS  $*"; PASSES=$((PASSES+1)); }; fail(){ echo "FAIL  $*"; exit 1; }
cli(){ aws --endpoint-url "$EP" "$@"; }
eq(){ [ "$2" = "$3" ] && pass "$1" || fail "$1 (got '$2', want '$3')"; }
N=platform-eks-apps-sandbox

# ---------- 1. scratch copy: the module minus what Moto cannot do ----------
mkdir -p "$W/modules/eks" "$W/root"
cp -R "$ROOT/modules/eks/cluster" "$W/modules/eks/cluster"
find "$W" -name .terraform -prune -exec rm -rf {} + 2>/dev/null || true; rm -rf "$W/modules/eks/cluster/tests"
$PY -I - "$W/modules/eks/cluster/main.tf" <<'PYEOF'
import sys
p = sys.argv[1]; s = open(p).read(); dropped = []
def strip(s, header):
    i = s.index(header); j = s.index("{", i); d = 0; k = j
    while True:
        if s[k] == "{": d += 1
        elif s[k] == "}":
            d -= 1
            if d == 0: break
        k += 1
    dropped.append(header); return s[:i] + s[k + 2:]
for h in ('resource "aws_eks_addon" "before_compute"', 'resource "aws_eks_addon" "coredns"', 'resource "aws_eks_access_entry" "this"',
          'resource "aws_eks_access_policy_association" "this"', 'resource "aws_iam_role_policy_attachment" "cluster"', 'resource "aws_iam_role_policy_attachment" "node"'):
    s = strip(s, h)
for line in ("    aws_eks_addon.before_compute,\n", "    aws_iam_role_policy_attachment.cluster,\n", "    aws_iam_role_policy_attachment.node,\n", "    cluster_security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id\n"):
    assert line in s, line
    s = s.replace(line, ""); dropped.append(line.strip())
open(p, "w").write(s)
print(len(dropped), "drops")
PYEOF
pass "scratch copy of modules/eks/cluster made; add-ons, access entries, managed-policy attachments and the security-group parameter dropped (Moto gaps)"
cat >"$W/root/main.tf" <<'TFEOF'
terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}
provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}
resource "aws_vpc" "v" { cidr_block = "10.0.0.0/16" }
resource "aws_subnet" "a" {
  vpc_id            = aws_vpc.v.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = "eu-central-1a"
}
resource "aws_subnet" "b" {
  vpc_id            = aws_vpc.v.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "eu-central-1b"
}
resource "aws_iam_policy" "boundary" {
  name   = "tf-apply-boundary"
  policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "*", Resource = "*" }] })
}
module "cluster" {
  source                   = "../modules/eks/cluster"
  team                     = "platform"
  environment              = "sandbox"
  owner                    = "platform-team"
  name                     = "apps"
  kubernetes_version       = "1.34"
  deletion_protection      = false # emulator only (Moto does not return the attribute)
  subnet_ids               = [aws_subnet.a.id, aws_subnet.b.id]
  permissions_boundary_arn = aws_iam_policy.boundary.arn
  node_groups              = { general = { min_size = 1, max_size = 3, desired_size = 2 } }
}
output "cluster_name" { value = module.cluster.cluster_name }
output "cluster_arn" { value = module.cluster.cluster_arn }
output "cluster_endpoint" { value = module.cluster.cluster_endpoint }
output "secrets_key" { value = module.cluster.secrets_kms_key_arn }
output "logs_key" { value = module.cluster.logs_kms_key_arn }
output "ssm" { value = module.cluster.ssm_parameter_names }
TFEOF

docker compose -f "$ROOT/local/docker-compose.yml" --profile moto up -d --wait >/dev/null 2>&1
pass "moto up ($(cli sts get-caller-identity --query Account --output text))"
cd "$W/root"
terraform init -input=false >/dev/null 2>&1 || { terraform init -input=false; fail "init"; }
terraform validate >/dev/null && pass "validate (scratch copy)" || fail "validate"
terraform apply -input=false -auto-approve >"$W/apply.out" 2>&1 && pass "apply: cluster, node group, 2 KMS keys, log group, 2 IAM roles, launch template" || { tail -30 "$W/apply.out"; fail "apply"; }

# ---------- 2. read back ----------
SK=$(terraform output -raw secrets_key); LK=$(terraform output -raw logs_key)
eq "cluster ACTIVE, private endpoint only" "$(cli eks describe-cluster --name $N --query 'cluster.[status,resourcesVpcConfig.endpointPrivateAccess,resourcesVpcConfig.endpointPublicAccess]' --output text | tr '\t' ' ')" "ACTIVE True False"
eq "all five control-plane log types enabled" "$(cli eks describe-cluster --name $N --query 'sort(cluster.logging.clusterLogging[0].types)' --output text | tr '\t' ' ')" "api audit authenticator controllerManager scheduler"
eq "secrets envelope encryption uses the module's key" "$(cli eks describe-cluster --name $N --query 'cluster.encryptionConfig[0].[resources[0],provider.keyArn]' --output text | tr '\t' ' ')" "secrets $SK"
eq "cluster role is the module's role (workload path)" "$(cli eks describe-cluster --name $N --query cluster.roleArn --output text)" "arn:aws:iam::123456789012:role/workload/eks/$N-cluster"
eq "cluster tags: team/owner/managed-by" "$(cli eks describe-cluster --name $N --query 'cluster.tags.[team,owner,"managed-by"]' --output text | tr '\t' ' ')" "platform platform-team terraform"
eq "node group scaling 1/3/2, AL2023, on-demand" "$(cli eks describe-nodegroup --cluster-name $N --nodegroup-name general --query 'nodegroup.[scalingConfig.minSize,scalingConfig.maxSize,scalingConfig.desiredSize,amiType,capacityType]' --output text | tr '\t' ' ')" "1 3 2 AL2023_x86_64_STANDARD ON_DEMAND"
eq "node group uses the node role" "$(cli eks describe-nodegroup --cluster-name $N --nodegroup-name general --query nodegroup.nodeRole --output text)" "arn:aws:iam::123456789012:role/workload/eks/$N-node"
eq "log group: name, 365 days, customer-managed key" "$(cli logs describe-log-groups --log-group-name-prefix /aws/eks/$N --query 'logGroups[0].[logGroupName,retentionInDays,kmsKeyId]' --output text | tr '\t' ' ')" "/aws/eks/$N/cluster 365 $LK"
eq "secrets key and logs key rotate" "$(cli kms get-key-rotation-status --key-id "${SK##*/}" --query KeyRotationEnabled --output text) $(cli kms get-key-rotation-status --key-id "${LK##*/}" --query KeyRotationEnabled --output text)" "True True"
for r in cluster node; do
  eq "$r role: workload path and the permissions boundary" "$(cli iam get-role --role-name $N-$r --query 'Role.[Path,PermissionsBoundary.PermissionsBoundaryArn]' --output text | tr '\t' ' ')" "/workload/eks/ arn:aws:iam::123456789012:policy/tf-apply-boundary"
done
cli iam get-role --role-name $N-cluster --query Role.AssumeRolePolicyDocument --output json >"$W/trust.json"
$PY -I - "$W/trust.json" <<'PYEOF' && pass "cluster role trust: eks.amazonaws.com only, pinned to the account" || fail "cluster trust shape"
import json, sys
s = json.load(open(sys.argv[1]))["Statement"]
assert len(s) == 1 and s[0]["Principal"] == {"Service": "eks.amazonaws.com"} and s[0]["Condition"]["StringEquals"]["aws:SourceAccount"] == "123456789012", s
PYEOF
cli iam get-role-policy --role-name $N-cluster --policy-name secrets-encryption-key --query PolicyDocument --output json >"$W/kms.json"
$PY -I - "$W/kms.json" "$SK" <<'PYEOF' && pass "cluster role may use exactly the secrets key (no administration actions)" || fail "cluster kms policy shape"
import json, sys
st = json.load(open(sys.argv[1]))["Statement"]
assert len(st) == 1 and st[0]["Resource"] == sys.argv[2] and st[0]["Effect"] == "Allow", st
assert not any(a in ("kms:*", "kms:ScheduleKeyDeletion", "kms:PutKeyPolicy") for a in st[0]["Action"]), st
PYEOF
LT=$(cli ec2 describe-launch-templates --query 'LaunchTemplates[0].LaunchTemplateId' --output text)
cli ec2 describe-launch-template-versions --launch-template-id "$LT" --versions '$Latest' --query 'LaunchTemplateVersions[0].LaunchTemplateData' --output json >"$W/lt.json"
$PY -I - "$W/lt.json" <<'PYEOF' && pass "launch template: IMDSv2 required, hop limit 1, encrypted 50 GiB gp3 root volume, monitoring on" || fail "launch template shape"
import json, sys
d = json.load(open(sys.argv[1]))
m = d["MetadataOptions"]; e = d["BlockDeviceMappings"][0]["Ebs"]
assert m["HttpTokens"] == "required" and m["HttpPutResponseHopLimit"] == 1 and m["HttpEndpoint"] == "enabled", m
assert e["Encrypted"] is True and e["VolumeSize"] == 50 and e["VolumeType"] == "gp3", e
assert d["Monitoring"]["Enabled"] is True, d.get("Monitoring")
PYEOF
for a in cluster_name:"$N" cluster_arn:"$(terraform output -raw cluster_arn)" cluster_endpoint:"$(terraform output -raw cluster_endpoint)" node_role_arn:"arn:aws:iam::123456789012:role/workload/eks/$N-node"; do
  eq "SSM ${a%%:*} published" "$(cli ssm get-parameter --name "/platform/eks/sandbox/apps/${a%%:*}" --query Parameter.Value --output text)" "${a#*:}"
done
eq "SSM parameters are type String" "$(cli ssm get-parameter --name /platform/eks/sandbox/apps/cluster_arn --query Parameter.Type --output text)" "String"

# ---------- 3. second plan (informational on Moto) ----------
rc=0; terraform plan -input=false -detailed-exitcode >"$W/plan.out" 2>&1 || rc=$?
if [ "$rc" -eq 0 ]; then pass "second plan is empty"; else
  changed=$(grep -aEc '^ {0,4}[-~+/]+ resource "' "$W/plan.out" || true)
  others=$(grep -aE '^ {0,4}[-~+/]+ resource "' "$W/plan.out" | grep -avE 'aws_eks_node_group|aws_launch_template' || true)
  [ "$changed" -ge 1 ] || fail "second plan exit $rc but no changed resource found (plan output not understood)"
  [ -z "$others" ] && echo "INFO  second plan (exit $rc) touches only aws_eks_node_group and aws_launch_template: Moto reports an old Kubernetes version and a default SSH key for node groups and does not return the template's own tag specification (emulator read-back, not a module drift)" || { grep -aE '^ +[-~+/]+ ' "$W/plan.out" | head -30; fail "second plan changes more than the node group"; }
fi
echo "SKIP  managed add-ons, access entries, Pod Identity, managed-policy attachments: Moto cannot (mocked tests only)"

echo "ALL EKS CHECKS PASSED: $PASSES PASS (emulator: Moto; add-ons, access entries, Pod Identity, node join, real EKS behaviour NOT covered)"
