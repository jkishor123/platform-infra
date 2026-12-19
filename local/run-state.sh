#!/usr/bin/env bash
# Phase 2/3e rehearsal on LocalStack: state stack apply -> hardening assertions (Object Lock, access logs, RTC, alarms) -> state migration -> lock test -> recovery drill -> audit archive + replica stack.
# Emulator only: does NOT prove IAM/bucket-policy evaluation, KMS enforcement, or actual cross-region replication.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"   # providers are downloaded once, not per scratch copy
EP="http://127.0.0.1:4566"
TOKEN_FILE="$HOME/.config/localstack/token"
if [ -z "${LOCALSTACK_AUTH_TOKEN:-}" ] && [ -r "$TOKEN_FILE" ]; then export LOCALSTACK_AUTH_TOKEN="$(cat "$TOKEN_FILE")"; fi
[ -n "${LOCALSTACK_AUTH_TOKEN:-}" ] || { echo "LocalStack token missing (see docs)"; exit 1; }

# isolation: nothing here may reach real AWS
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-central-1 AWS_ENDPOINT_URL="$EP" AWS_EC2_METADATA_DISABLED=true TF_CLI_ARGS="-no-color"

W="$(mktemp -d)"
trap 'rm -rf "$W" || true; docker compose -f "$ROOT/local/docker-compose.yml" --profile localstack down -v >/dev/null 2>&1 || true' EXIT
pass(){ echo "PASS  $*"; }; fail(){ echo "FAIL  $*"; exit 1; }
s3(){ aws --endpoint-url "$EP" --region "${REGION:-eu-central-1}" s3api "$@"; }
TOOLING=000000000000

mkdir -p "$W/live/shared/tooling" "$W/modules"
cp -R "$ROOT/live/shared/tooling/state" "$W/live/shared/tooling/state"; cp -R "$ROOT/modules/state" "$W/modules/state"
cp -R "$ROOT/live/shared/tooling/ci-roles" "$W/live/shared/tooling/ci-roles"; cp -R "$ROOT/modules/iam" "$W/modules/iam"
rm -rf "$W/live/shared/tooling/state/.terraform"
cp "$ROOT/local/overrides/localstack_override.tf.tmpl" "$W/live/shared/tooling/state/zz_localstack_override.tf"
cp "$ROOT/local/overrides/state.emulator.tfvars" "$W/live/shared/tooling/state/emulator.auto.tfvars"
cd "$W/live/shared/tooling/state"

docker compose -f "$ROOT/local/docker-compose.yml" --profile localstack up -d --wait >/dev/null
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve >/dev/null && pass "apply (local state)"

# 1. hardening, read back through the AWS API
for Z in org nonprod prod; do
  B="ztask-tfstate-$Z-$TOOLING"; R="$B-replica"
  for BK in "$B:eu-central-1" "$R:eu-west-3"; do
    N=${BK%%:*}; REGION=${BK##*:}; export REGION
    [ "$(s3 get-bucket-versioning --bucket "$N" --query Status --output text)" = Enabled ] && pass "$N versioning on" || fail "$N versioning"
    [ "$(s3 get-bucket-encryption --bucket "$N" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text)" = "aws:kms" ] && pass "$N SSE-KMS" || fail "$N encryption"
    [ "$(s3 get-public-access-block --bucket "$N" --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,BlockPublicPolicy,IgnorePublicAcls,RestrictPublicBuckets]' --output text | tr '\t' ' ')" = "True True True True" ] && pass "$N public access blocked" || fail "$N public access"
    s3 get-bucket-policy --bucket "$N" --query Policy --output text | grep -q DenyInsecureTransport && pass "$N denies non-TLS" || fail "$N TLS policy"
    [ "$(s3 get-object-lock-configuration --bucket "$N" --query 'ObjectLockConfiguration.[ObjectLockEnabled,Rule.DefaultRetention.Mode,Rule.DefaultRetention.Days]' --output text | tr '\t' ' ')" = "Enabled GOVERNANCE 30" ] && pass "$N Object Lock GOVERNANCE 30d" || fail "$N object lock"
    [ "$(s3 get-bucket-logging --bucket "$N" --query 'LoggingEnabled.TargetBucket' --output text)" = "$N-logs" ] && pass "$N server access logs -> $N-logs" || fail "$N access logging"
    [ "$(s3 get-bucket-encryption --bucket "$N-logs" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text)" = "AES256" ] && pass "$N-logs exists, SSE-S3, in $REGION" || fail "$N-logs bucket"
    s3 get-bucket-notification-configuration --bucket "$N" --output json | grep -q EventBridgeConfiguration && pass "$N EventBridge notifications on" || fail "$N notifications"
  done
  export REGION=eu-central-1
  RC=$(s3 get-bucket-replication --bucket "$B" --query 'ReplicationConfiguration.Rules[0].[Status,DeleteMarkerReplication.Status,Destination.Bucket]' --output text | tr '\t' ' ')
  [ "$RC" = "Enabled Disabled arn:aws:s3:::$R" ] && pass "$Z replicates to $R (delete markers off)" || fail "$Z replication config: $RC"
  RT=$(s3 get-bucket-replication --bucket "$B" --query 'ReplicationConfiguration.Rules[0].Destination.[ReplicationTime.Status,Metrics.Status]' --output text | tr '\t' ' ')
  [ "$RT" = "Enabled Enabled" ] && pass "$Z replication has Time Control and metrics" || fail "$Z replication RTC/metrics: $RT"
  [ "$(aws --endpoint-url "$EP" --region eu-central-1 cloudwatch describe-alarms --alarm-name-prefix "$B-replication" --query 'length(MetricAlarms)' --output text)" = "2" ] && pass "$Z replication alarms (failed + slow) exist" || fail "$Z replication alarms"
  LOC=$(aws --endpoint-url "$EP" --region eu-west-3 s3api get-bucket-location --bucket "$R" --query LocationConstraint --output text)
  [ "$LOC" = "eu-west-3" ] && pass "$Z replica lives in eu-west-3" || fail "$Z replica region: $LOC"
done
KEYID=$(terraform output -json zones | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["org"]["kms_key_arn"].split("/")[-1])')
[ "$(aws --endpoint-url "$EP" --region eu-central-1 kms get-key-rotation-status --key-id "$KEYID" --query KeyRotationEnabled --output text)" = True ] && pass "org key rotation on" || fail "key rotation"

# 2. bootstrap migration: local state -> the org bucket this stack just created
B="ztask-tfstate-org-$TOOLING"; KEY="accounts/$TOOLING/tooling-state/terraform.tfstate"
KMS_ARN=$(terraform output -json zones | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["org"]["kms_key_arn"])')
cat > backend.tf <<TF
terraform {
  backend "s3" {
    bucket       = "$B"
    key          = "$KEY"
    region       = "eu-central-1"
    encrypt      = true
    kms_key_id   = "$KMS_ARN"
    use_lockfile = true
    # emulator-only settings (stripped from the real backend config)
    endpoints                   = { s3 = "$EP", sts = "$EP", iam = "$EP" }
    use_path_style              = true
    access_key                  = "test"
    secret_key                  = "test"
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
  }
}
TF
terraform init -migrate-state -force-copy -input=false >/dev/null 2>init.err || { cat init.err | head -20; fail "state migration"; }
s3 head-object --bucket "$B" --key "$KEY" >/dev/null && pass "state object exists in $B/$KEY"
rm -f terraform.tfstate terraform.tfstate.backup
terraform plan -input=false -detailed-exitcode >/dev/null && pass "plan from S3 backend shows no changes (local state deleted)" || fail "plan after migration"

# 3. locking: Terraform must honour an existing lock object, and must create one itself
TF_LOG=DEBUG terraform plan -input=false >/dev/null 2>lock.log || true
grep -q "tflock" lock.log && pass "terraform uses the native .tflock object" || fail "no .tflock activity seen (use_lockfile unsupported by emulator?)"
printf '{"ID":"11111111-1111-1111-1111-111111111111","Operation":"OperationTypeApply","Info":"","Who":"drill","Version":"1.15.6","Created":"2026-12-19T00:00:00Z","Path":"%s/%s"}' "$B" "$KEY" > lock.json
s3 put-object --bucket "$B" --key "$KEY.tflock" --body lock.json >/dev/null
if terraform plan -input=false -lock-timeout=2s >lock.err 2>&1; then fail "plan ignored an existing lock"; else grep -qi "Error acquiring the state lock" lock.err && pass "second runner is blocked by an existing lock" || fail "failed for another reason: $(head -c 300 lock.err)"; fi
s3 delete-object --bucket "$B" --key "$KEY.tflock" >/dev/null
terraform plan -input=false -lock-timeout=2s >/dev/null && pass "plan works again after lock release" || fail "plan after unlock"

# 4. recovery drill: someone deletes the state object; versioning brings it back
s3 delete-object --bucket "$B" --key "$KEY" >/dev/null
s3 head-object --bucket "$B" --key "$KEY" >/dev/null 2>&1 && fail "object should look deleted" || pass "state object deleted (delete marker)"
MARKER=$(s3 list-object-versions --bucket "$B" --prefix "$KEY" --query 'DeleteMarkers[?IsLatest==`true`].VersionId | [0]' --output text)
s3 delete-object --bucket "$B" --key "$KEY" --version-id "$MARKER" >/dev/null
terraform plan -input=false -detailed-exitcode >/dev/null && pass "recovered by removing the delete marker; plan is clean" || fail "recovery failed"

# 5. tooling CI roles built from the REAL outputs of the state stack, read back through the IAM API
terraform output -json zones > "$W/zones.json"
cd "$W/live/shared/tooling/ci-roles"; rm -rf .terraform
cp "$ROOT/local/overrides/localstack_override_default.tf.tmpl" zz_localstack_override.tf
python3 -I - "$W/zones.json" <<'PY'
import json,sys
zones=json.load(open(sys.argv[1]))
json.dump({"github_org":"ztask","github_repo":"platform-infra","allow_placeholder_repo":True,"tooling_account_id":"000000000000","management_account_id":"111111111111","zones":zones},open("emulator.auto.tfvars.json","w"))
PY
terraform init -input=false >/dev/null && terraform apply -input=false -auto-approve >/dev/null && pass "ci-roles apply (tooling account)"
iam(){ aws --endpoint-url "$EP" --region eu-central-1 iam "$@"; }
iam get-role --role-name tf-apply --output json | python3 -I -c '
import json,sys
r=json.load(sys.stdin)["Role"]
c=r["AssumeRolePolicyDocument"]["Statement"][0]["Condition"]["StringEquals"]
assert c["token.actions.githubusercontent.com:sub"]==["repo:ztask/platform-infra:environment:tooling"], c
assert c["token.actions.githubusercontent.com:aud"]=="sts.amazonaws.com", c
assert r["PermissionsBoundary"]["PermissionsBoundaryArn"].endswith("policy/tf-apply-boundary"), r
assert r["MaxSessionDuration"]==3600' && pass "tf-apply: exact environment:tooling trust, boundary attached, 1h session" || fail "tf-apply role as stored by IAM"
iam get-role --role-name tf-plan --output json | python3 -I -c '
import json,sys
c=json.load(sys.stdin)["Role"]["AssumeRolePolicyDocument"]["Statement"][0]["Condition"]["StringEquals"]
assert c["token.actions.githubusercontent.com:sub"]==["repo:ztask/platform-infra:pull_request","repo:ztask/platform-infra:ref:refs/heads/main"], c' && pass "tf-plan: exact PR + main trust" || fail "tf-plan trust as stored by IAM"
BARN=$(iam list-policies --scope Local --query "Policies[?PolicyName=='tf-apply-boundary'].Arn | [0]" --output text)
BVER=$(iam get-policy --policy-arn "$BARN" --query Policy.DefaultVersionId --output text)
iam get-policy-version --policy-arn "$BARN" --version-id "$BVER" --output json | python3 -I -c '
import json,sys
st={s["Sid"]:s for s in json.load(sys.stdin)["PolicyVersion"]["Document"]["Statement"]}
assert st["RolesOnlyWithBoundary"]["Effect"]=="Deny"
assert "arn:aws:s3:::ztask-tfstate-org-000000000000" in st["ProtectStateConfig"]["Resource"]
assert "arn:aws:s3:::ztask-tfstate-prod-000000000000/*" in st["NoOtherZoneState"]["Resource"]
assert st["RoleChangesOnlyInWorkloadPath"]["NotResource"].endswith(":role/workload/*")' && pass "boundary stored by IAM: denies unbounded roles, state tampering, other zones' state" || fail "boundary document as stored by IAM"
cd "$W/live/shared/tooling/state"

# 6. replication: informational only (emulator may not execute it)
sleep 3
if aws --endpoint-url "$EP" --region eu-west-3 s3api head-object --bucket "$B-replica" --key "$KEY" >/dev/null 2>&1; then echo "INFO  object replicated to eu-west-3 by the emulator"; else echo "INFO  emulator did not replicate the object (configuration verified, behaviour NOT proven)"; fi
# 7. audit archive stack (Phase 3e): write-once archive + eu-west-3 replica, access logs, replication alarms
mkdir -p "$W/live/shared/log-archive" "$W/modules"
cp -R "$ROOT/live/shared/log-archive/archive" "$W/live/shared/log-archive/archive"; cp -R "$ROOT/modules/audit" "$W/modules/audit"
rm -rf "$W"/live/shared/log-archive/archive/.terraform "$W"/modules/audit/*/.terraform
cd "$W/live/shared/log-archive/archive"
cp "$ROOT/local/overrides/localstack_override.tf.tmpl" zz_localstack_override.tf
export TF_VAR_organization_id=o-localtest1234 TF_VAR_management_account_id=111111111111 TF_VAR_security_account_id=333333333333
terraform init -input=false >/dev/null && terraform apply -input=false -auto-approve >/dev/null && pass "apply log-archive stack (primary + replica region)" || fail "apply log-archive"
AB=ztask-audit-archive-$TOOLING; AR=$AB-replica
[ "$(s3 get-object-lock-configuration --bucket "$AB" --query 'ObjectLockConfiguration.[Rule.DefaultRetention.Mode,Rule.DefaultRetention.Days]' --output text | tr '\t' ' ')" = "GOVERNANCE 395" ] && pass "archive Object Lock GOVERNANCE 395d" || fail "archive lock"
[ "$(REGION=eu-west-3 s3 get-object-lock-configuration --bucket "$AR" --query 'ObjectLockConfiguration.[Rule.DefaultRetention.Mode,Rule.DefaultRetention.Days]' --output text | tr '\t' ' ')" = "GOVERNANCE 395" ] && pass "archive replica (eu-west-3) Object Lock GOVERNANCE 395d" || fail "replica lock"
RC=$(s3 get-bucket-replication --bucket "$AB" --query 'ReplicationConfiguration.Rules[0].[Status,DeleteMarkerReplication.Status,Destination.Bucket,Destination.ReplicationTime.Status,Destination.Metrics.Status]' --output text | tr '\t' ' ')
[ "$RC" = "Enabled Disabled arn:aws:s3:::$AR Enabled Enabled" ] && pass "archive replicates to $AR (delete markers off, RTC + metrics)" || fail "archive replication: $RC"
[ "$(s3 get-bucket-logging --bucket "$AB" --query LoggingEnabled.TargetBucket --output text)" = "$AB-logs" ] && pass "archive access logs -> $AB-logs" || fail "archive logging"
[ "$(REGION=eu-west-3 s3 get-bucket-logging --bucket "$AR" --query LoggingEnabled.TargetBucket --output text)" = "$AB-rlogs" ] && pass "replica access logs -> $AB-rlogs (backup region)" || fail "replica logging"
[ "$(aws --endpoint-url "$EP" --region eu-central-1 cloudwatch describe-alarms --alarm-name-prefix "$AB-replication" --query 'length(MetricAlarms)' --output text)" = "2" ] && pass "archive replication alarms exist" || fail "archive alarms"
RK=$(terraform output -raw replica_kms_key_arn | sed 's|.*/||')
[ "$(aws --endpoint-url "$EP" --region eu-west-3 kms get-key-rotation-status --key-id "$RK" --query KeyRotationEnabled --output text)" = True ] && pass "replica key rotation on" || fail "replica key rotation"
rc=0; terraform plan -input=false -detailed-exitcode >/dev/null 2>&1 || rc=$?; [ "$rc" -eq 0 ] && pass "log-archive second plan empty" || echo "INFO  log-archive second plan exit $rc (emulator read-back differences)"
if terraform destroy -input=false -auto-approve >"$W/destroy.out" 2>&1; then fail "archive destroy must be blocked by prevent_destroy"; fi
grep -q "Instance cannot be destroyed" "$W/destroy.out" && pass "archive destroy is blocked BY prevent_destroy" || { tail -5 "$W/destroy.out"; fail "destroy failed for another reason"; }

echo "ALL STATE + ARCHIVE CHECKS PASSED (emulator: LocalStack; policy evaluation, Object Lock enforcement, log delivery and real replication NOT covered)"
