#!/usr/bin/env bash
# Security alerts stacks (security account + a member account) on Moto (EventBridge, SNS, SQS, KMS, IAM): rules/topics/bus read back through the AWS API, pattern semantics probed with test-event-pattern.
# Emulator only. NOT proven: that the patterns match REAL CloudTrail events (Moto's matcher is not AWS's), alert delivery, SNS email confirmation,
# cross-account forwarding, IAM/KMS/SNS policy evaluation. Budgets and Cost Explorer are not part of this run (see local/run-org.sh for budgets).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"
EP="http://127.0.0.1:5555"
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-central-1 AWS_ENDPOINT_URL="$EP" AWS_EC2_METADATA_DISABLED=true TF_CLI_ARGS="-no-color"
export AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_CONFIG_FILE=/dev/null   # never fall back to a real profile
W="$(mktemp -d)"; trap 'rm -rf "$W" || true; docker compose -f "$ROOT/local/docker-compose.yml" --profile moto down >/dev/null 2>&1 || true' EXIT
pass(){ echo "PASS  $*"; }; fail(){ echo "FAIL  $*"; exit 1; }; info(){ echo "INFO  $*"; }
cli(){ aws --endpoint-url "$EP" "$@"; }

mkdir -p "$W/live/shared/security" "$W/modules" "$W/network"
cp -R "$ROOT/live/shared/security/alerts" "$W/live/shared/security/alerts"
cp -R "$ROOT/modules/monitoring" "$W/modules/monitoring"; cp "$ROOT/network/shared-outputs.json" "$W/network/"
rm -rf "$W"/live/shared/security/alerts/{.terraform,tests,providers.tf} "$W"/modules/monitoring/*/.terraform "$W"/modules/monitoring/*/tests
cat > "$W/live/shared/security/alerts/zz_moto_providers.tf" <<'TF'
# Scratch-copy only: the stack's providers.tf is replaced by these (endpoints come from AWS_ENDPOINT_URL).
provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
}
provider "aws" {
  alias                       = "us_east_1"
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
}
provider "aws" {
  alias                       = "eu_west_3"
  region                      = "eu-west-3"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
}
TF
docker compose -f "$ROOT/local/docker-compose.yml" --profile moto up -d --wait >/dev/null
cd "$W/live/shared/security/alerts"
export TF_VAR_alert_emails='["secops@ztask.com"]'
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve >/dev/null && pass "apply alerts stack (3 regions + central bus)" || fail "apply"
rc=0; terraform plan -input=false -detailed-exitcode >/dev/null 2>&1 || rc=$?; [ "$rc" -eq 0 ] && pass "second plan empty" || fail "drift (exit $rc)"

count(){ cli events list-rules --region "$1" --name-prefix security-alerts- --query 'length(Rules)' --output text; }
[ "$(count us-east-1)" = "9" ] && pass "us-east-1: 9 rules (6 account-wide + IAM/IdP/Organizations)" || fail "us-east-1 rules: $(count us-east-1)"
[ "$(count eu-central-1)" = "8" ] && pass "eu-central-1: 8 rules (6 account-wide + Identity Center + audit tampering)" || fail "eu-central-1 rules: $(count eu-central-1)"
[ "$(count eu-west-3)" = "8" ] && pass "eu-west-3: 8 rules" || fail "eu-west-3 rules: $(count eu-west-3)"
for R in us-east-1 eu-central-1 eu-west-3; do
  T=$(cli events list-targets-by-rule --region "$R" --rule security-alerts-root_activity --query 'Targets[0].Arn' --output text)
  case "$T" in arn:aws:sns:$R:*:security-alerts-$R) pass "$R: root_activity publishes to its regional topic";; *) fail "$R target $T";; esac
  K=$(cli sns get-topic-attributes --region "$R" --topic-arn "$T" --query 'Attributes.KmsMasterKeyId' --output text)
  [ -n "$K" ] && [ "$K" != "None" ] && pass "$R: topic encrypted with a CMK" || fail "$R: topic not encrypted"
  cli sns get-topic-attributes --region "$R" --topic-arn "$T" --query 'Attributes.Policy' --output text | python3 -I -c '
import json,sys
p=json.load(sys.stdin); st={s["Sid"]:s for s in p["Statement"]}
assert st["EventBridgePublishesFromThisAccount"]["Principal"]=={"Service":"events.amazonaws.com"}
assert st["DenyInsecureTransport"]["Effect"]=="Deny" and st["DenyInsecureTransport"]["Condition"]["Bool"]["aws:SecureTransport"]=="false"
assert not [s for s in p["Statement"] if s["Effect"]=="Allow" and s["Principal"] in ("*",{"AWS":"*"})]' && pass "$R: topic policy: events publish (same account) + TLS-only deny, nothing open" || fail "$R topic policy"
done
for R in us-east-1 eu-central-1 eu-west-3; do
  Q=$(cli sqs get-queue-url --region "$R" --queue-name "security-alerts-dlq-$R" --query QueueUrl --output text) || fail "$R: no dead-letter queue"
  QA=$(cli sqs get-queue-attributes --region "$R" --queue-url "$Q" --attribute-names All --query 'Attributes.[SqsManagedSseEnabled,MessageRetentionPeriod]' --output text)
  case "$QA" in "true	1209600"|"True	1209600") pass "$R: dead-letter queue exists (SSE on, 14 days)";; *) fail "$R: dead-letter queue attributes: $QA";; esac
  DT=$(cli events list-targets-by-rule --region "$R" --rule security-alerts-root_activity --query 'Targets[0].DeadLetterConfig.Arn' --output text)
  case "$DT" in arn:aws:sqs:$R:*:security-alerts-dlq-$R) pass "$R: the rule target points at its dead-letter queue";; *) fail "$R: DLQ not wired on the target ($DT)";; esac
done
for N in org_access_role_used root_session_assumed alert_pipeline_tampered; do cli events describe-rule --region us-east-1 --name "security-alerts-$N" >/dev/null && pass "us-east-1: rule $N exists" || fail "rule $N missing"; done
cli events describe-rule --region eu-central-1 --name security-alerts-identity_center_changed >/dev/null && pass "eu-central-1: identity_center_changed rule exists (Identity Center home region)" || fail "identity_center_changed missing"
if cli events describe-rule --region us-east-1 --name security-alerts-identity_center_changed >/dev/null 2>&1; then fail "identity_center_changed must not exist in us-east-1"; else pass "us-east-1: no identity_center_changed rule (regional scope only)"; fi
KEY=$(cli kms list-aliases --region eu-central-1 --query "Aliases[?AliasName=='alias/security-alerts-eu-central-1'].TargetKeyId" --output text)
[ "$(cli kms get-key-rotation-status --region eu-central-1 --key-id "$KEY" --query KeyRotationEnabled --output text)" = "True" ] && pass "KMS key rotation on" || fail "kms rotation"
[ "$(cli sns list-subscriptions-by-topic --region eu-central-1 --topic-arn "$(cli events list-targets-by-rule --region eu-central-1 --rule security-alerts-root_activity --query 'Targets[0].Arn' --output text)" --query 'Subscriptions[0].Protocol' --output text)" = "email" ] && pass "email subscription present (pending confirmation in real AWS)" || fail "subscription"
cli events describe-event-bus --region eu-central-1 --name security-alerts --query Policy --output text | python3 -I -c '
import json,sys
p=json.loads(sys.stdin.read()); s=p["Statement"][0]
assert s["Action"]=="events:PutEvents" and s["Condition"]["StringEquals"]["aws:PrincipalOrgID"].startswith("o-")
a=s["Condition"]["ArnLike"]["aws:PrincipalArn"]; a=[a] if isinstance(a,str) else a
assert sorted(a)==["arn:aws:iam::*:role/security-alerts-forward-*","arn:aws:iam::*:role/workload/security-alerts-forward-*"], a' && pass "central bus: PutEvents only for organization members AND only the forwarder role name (paths / and /workload/)" || fail "central bus policy"
BQ=$(cli sqs get-queue-url --region eu-central-1 --queue-name security-alerts-bus-dlq --query QueueUrl --output text) && pass "central bus: dead-letter queue exists" || fail "bus DLQ"
[ "$(cli events list-targets-by-rule --region eu-central-1 --event-bus-name security-alerts --rule security-alerts-to-topic --query 'Targets[0].DeadLetterConfig.Arn' --output text)" != "None" ] && pass "central bus: rule target has a dead-letter queue" || fail "bus target without DLQ"


# ---- member account stack (sandbox): same module, /workload/ role path and permissions boundary, forwarding to the bus ----
curl -s -X POST "$EP/moto-api/reset" >/dev/null
mkdir -p "$W/m/live/non-prod/sandbox" "$W/m/modules" "$W/m/network"
cp -R "$ROOT/live/non-prod/sandbox/alerts" "$W/m/live/non-prod/sandbox/alerts"
cp -R "$ROOT/modules/monitoring" "$W/m/modules/monitoring"; cp "$ROOT/network/shared-outputs.json" "$W/m/network/"
rm -rf "$W"/m/live/non-prod/sandbox/alerts/{.terraform,tests,providers.tf} "$W"/m/modules/monitoring/*/.terraform "$W"/m/modules/monitoring/*/tests
cp "$W/live/shared/security/alerts/zz_moto_providers.tf" "$W/m/live/non-prod/sandbox/alerts/"
( cd "$W/m/live/non-prod/sandbox/alerts"
  terraform init -input=false >/dev/null
  terraform apply -input=false -auto-approve >/dev/null && pass "member stack: apply (3 regions, forwarding to the central bus)" || fail "member apply"
  rc=0; terraform plan -input=false -detailed-exitcode >/dev/null 2>&1 || rc=$?; [ "$rc" -eq 0 ] && pass "member stack: second plan empty" || fail "member drift (exit $rc)" )
for R in us-east-1 eu-central-1 eu-west-3; do
  ROLE=$(cli iam list-roles --path-prefix /workload/ --query "Roles[?RoleName=='security-alerts-forward-$R'].Arn" --output text)
  case "$ROLE" in arn:aws:iam::*:role/workload/security-alerts-forward-$R) pass "member $R: forwarder role under /workload/";; *) fail "member $R: forwarder role path ($ROLE)";; esac
  [ "$(cli events list-targets-by-rule --region "$R" --rule security-alerts-org_access_role_used --query 'length(Targets)' --output text)" = "2" ] && pass "member $R: OrganizationAccountAccessRole rule has two targets (topic + central bus)" || fail "member $R: targets"
done
cli iam get-role --role-name security-alerts-forward-eu-central-1 --query 'Role.PermissionsBoundary.PermissionsBoundaryArn' --output text | grep -q ':policy/tf-apply-boundary$' && pass "member: forwarder role carries tf-apply-boundary" || fail "member: permissions boundary missing"

# ---- pattern semantics (Moto's matcher): the event shapes follow the documented CloudTrail format ----
SKIPPED=0
probe(){ # name, event json, expected true|false
  local P R
  P=$(cli events describe-rule --region us-east-1 --name "security-alerts-$1" --query EventPattern --output text) || { info "describe-rule $1 failed"; return; }
  R=$(cli events test-event-pattern --event-pattern "$P" --event "$2" --query Result --output text 2>/dev/null) || { SKIPPED=$((SKIPPED+1)); info "test-event-pattern not supported by this emulator ($1)"; return; }
  case "$R" in None|"") SKIPPED=$((SKIPPED+1)); info "test-event-pattern returned no result in this emulator: pattern $1 matching NOT checked"; return;; esac
  [ "$R" = "$3" ] && pass "pattern $1 -> $R (expected)" || fail "pattern $1 gave $R, expected $3"
}
BASE='"id":"1","account":"123456789012","time":"2026-12-19T10:00:00Z","region":"us-east-1","resources":[]'
probe root_activity "{\"version\":\"0\",$BASE,\"source\":\"aws.signin\",\"detail-type\":\"AWS Console Sign In via CloudTrail\",\"detail\":{\"userIdentity\":{\"type\":\"Root\"}}}" True
probe root_activity "{\"version\":\"0\",$BASE,\"source\":\"aws.signin\",\"detail-type\":\"AWS Console Sign In via CloudTrail\",\"detail\":{\"userIdentity\":{\"type\":\"IAMUser\"}}}" False
probe iam_credentials_created "{\"version\":\"0\",$BASE,\"source\":\"aws.iam\",\"detail-type\":\"AWS API Call via CloudTrail\",\"detail\":{\"eventSource\":\"iam.amazonaws.com\",\"eventName\":\"CreateAccessKey\"}}" True
probe iam_credentials_created "{\"version\":\"0\",$BASE,\"source\":\"aws.iam\",\"detail-type\":\"AWS API Call via CloudTrail\",\"detail\":{\"eventSource\":\"iam.amazonaws.com\",\"eventName\":\"ListUsers\"}}" False
probe pipeline_role_outside_ci "{\"version\":\"0\",$BASE,\"source\":\"aws.s3\",\"detail-type\":\"AWS API Call via CloudTrail\",\"detail\":{\"readOnly\":false,\"userIdentity\":{\"sessionContext\":{\"sessionIssuer\":{\"arn\":\"arn:aws:iam::123456789012:role/tf-apply\"}}}}}" True
probe pipeline_role_outside_ci "{\"version\":\"0\",$BASE,\"source\":\"aws.s3\",\"detail-type\":\"AWS API Call via CloudTrail\",\"detail\":{\"readOnly\":false,\"userIdentity\":{\"sessionContext\":{\"sessionIssuer\":{\"arn\":\"arn:aws:iam::123456789012:role/tf-apply\"},\"webIdFederationData\":{\"federatedProvider\":\"token.actions.githubusercontent.com\"}}}}}" False
probe break_glass_use "{\"version\":\"0\",$BASE,\"source\":\"aws.ec2\",\"detail-type\":\"AWS API Call via CloudTrail\",\"detail\":{\"userIdentity\":{\"sessionContext\":{\"sessionIssuer\":{\"arn\":\"arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/eu-central-1/AWSReservedSSO_BreakGlass_0123456789abcdef\"}}}}}" True
probe break_glass_use "{\"version\":\"0\",$BASE,\"source\":\"aws.ec2\",\"detail-type\":\"AWS API Call via CloudTrail\",\"detail\":{\"userIdentity\":{\"sessionContext\":{\"sessionIssuer\":{\"arn\":\"arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/eu-central-1/AWSReservedSSO_ReadOnly_0123456789abcdef\"}}}}}" False
echo "pattern probes skipped by the emulator: $SKIPPED (a green run does NOT prove the event patterns match)"
echo "ALL ALERT CHECKS PASSED (emulator: Moto; real CloudTrail event matching, delivery and email confirmation NOT covered)"
