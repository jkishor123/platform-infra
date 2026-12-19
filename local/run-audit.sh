#!/usr/bin/env bash
# Audit pipeline on Moto: log-archive stack -> security/audit stack, settings read back through the AWS API.
# Emulator only. NOT proven: bucket/KMS policy evaluation, CloudTrail actually delivering, Object Lock enforcement,
# Access Analyzer, Security Hub, GuardDuty org enrolment and the Config aggregator (all switched off here: Moto cannot create an org analyzer or run UpdateSecurityHubConfiguration), Security Hub org admin, Config org aggregation.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"   # providers are downloaded once, not per scratch copy
EP="http://127.0.0.1:5555"
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-central-1 AWS_ENDPOINT_URL="$EP" AWS_EC2_METADATA_DISABLED=true TF_CLI_ARGS="-no-color"
W="$(mktemp -d)"; trap 'rm -rf "$W" || true; docker compose -f "$ROOT/local/docker-compose.yml" --profile moto down >/dev/null 2>&1 || true' EXIT
pass(){ echo "PASS  $*"; }; fail(){ echo "FAIL  $*"; exit 1; }
no_drift(){ local label="$1" rc=0; terraform plan -input=false -detailed-exitcode >"$W/plan.out" 2>&1 || rc=$?; if [ "$rc" -eq 0 ]; then pass "$label: second plan empty"; else echo "---- plan after apply ($label), emulator only:"; grep -aE "^\s+[#~+-]|will be|must be|Plan:" "$W/plan.out" | head -40; fail "$label drift (plan exit $rc)"; fi; }
cli(){ aws --endpoint-url "$EP" "$@"; }

mkdir -p "$W/live/shared/log-archive" "$W/live/shared/security" "$W/modules"
cp -R "$ROOT/live/shared/log-archive/archive" "$W/live/shared/log-archive/archive"
cp -R "$ROOT/live/shared/security/audit" "$W/live/shared/security/audit"
cp -R "$ROOT/modules/audit" "$W/modules/audit"
rm -rf "$W"/live/shared/*/*/.terraform "$W"/modules/audit/*/.terraform
cp "$ROOT/local/overrides/moto_audit_override_archive.tf.tmpl" "$W/live/shared/log-archive/archive/zz_moto_override.tf"
cp "$ROOT/local/overrides/moto_audit_override.tf.tmpl" "$W/live/shared/security/audit/zz_moto_override.tf"

docker compose -f "$ROOT/local/docker-compose.yml" --profile moto up -d --wait >/dev/null
ORG_ID=$(cli organizations create-organization --feature-set ALL --query Organization.Id --output text --region us-east-1)
MGMT=$(cli sts get-caller-identity --query Account --output text)
SEC=333333333333
pass "emulator org $ORG_ID, account $MGMT"

# ---------- 1. log-archive ----------
cd "$W/live/shared/log-archive/archive"
export TF_VAR_access_logging_enabled=false   # Moto rejects PutBucketLogging on a bucket-owner-enforced target; logging is read back on LocalStack (run-state.sh)
export TF_VAR_organization_id="$ORG_ID" TF_VAR_management_account_id="$MGMT" TF_VAR_security_account_id="$SEC"
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve >/dev/null && pass "apply log-archive stack" || fail "apply log-archive"
# Moto quirk: bucket tags set at creation are lost by a later bucket call (real S3 keeps them; the same module is idempotent on LocalStack). A second apply converges; the plan after it must be empty.
terraform apply -input=false -auto-approve >/dev/null && pass "converge (emulator tag quirk)" || fail "converge"
# Moto does not read back bucket EventBridge notifications or replication source_selection_criteria, so the second plan is not empty here.
# Archive convergence is asserted on LocalStack (run-state.sh), where it IS empty; here it is informational only.
rc=0; terraform plan -input=false -detailed-exitcode >/dev/null 2>&1 || rc=$?; [ "$rc" -eq 0 ] && pass "log-archive: second plan empty" || echo "INFO  log-archive second plan exit $rc (known Moto read-back gaps: bucket notification, replication selector)"
B=$(terraform output -raw bucket_name); K=$(terraform output -raw kms_key_arn)
S3="cli s3api"
[ "$(cli s3api get-object-lock-configuration --bucket "$B" --query 'ObjectLockConfiguration.[ObjectLockEnabled,Rule.DefaultRetention.Mode,Rule.DefaultRetention.Days]' --output text | tr '\t' ' ')" = "Enabled GOVERNANCE 395" ] && pass "object lock: GOVERNANCE 395 days" || fail "object lock"
[ "$(cli s3api get-bucket-versioning --bucket "$B" --query Status --output text)" = "Enabled" ] && pass "versioning on" || fail "versioning"
[ "$(cli s3api get-bucket-encryption --bucket "$B" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text)" = "aws:kms" ] && pass "SSE-KMS" || fail "encryption"
[ "$(cli s3api get-public-access-block --bucket "$B" --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,BlockPublicPolicy,IgnorePublicAcls,RestrictPublicBuckets]' --output text | tr '\t' ' ')" = "True True True True" ] && pass "public access blocked" || fail "public access"
cli s3api get-bucket-policy --bucket "$B" --query Policy --output text > "$W/policy.json"
python3 -I - "$W/policy.json" "$ORG_ID" <<'PY' && pass "bucket policy: TLS-only, org-scoped writers, break-glass-only retention bypass" || fail "bucket policy shape"
import json,sys
p=json.load(open(sys.argv[1])); org=sys.argv[2]
st={s["Sid"]:s for s in p["Statement"]}
assert st["DenyInsecureTransport"]["Effect"]=="Deny"
assert "ArnNotLike" in st["DenyRetentionBypassExceptBreakGlass"]["Condition"]
assert st["CloudTrailWrite"]["Condition"]["StringLike"]["aws:SourceArn"].endswith(":333333333333:trail/org-trail")
assert st["ConfigAndFlowLogsWrite"]["Condition"]["StringEquals"]["aws:SourceOrgID"]==org
assert not [s for s in p["Statement"] if s["Effect"]=="Allow" and s.get("Principal") in ("*",{"AWS":"*"})]
PY
KID=${K##*/}
[ "$(cli kms get-key-rotation-status --key-id "$KID" --query KeyRotationEnabled --output text)" = "True" ] && pass "KMS rotation on" || fail "kms rotation"
terraform destroy -input=false -auto-approve >/dev/null 2>&1 && fail "destroy must be blocked by prevent_destroy" || pass "destroy is blocked (prevent_destroy)"

# ---------- 2. security/audit ----------
cd "$W/live/shared/security/audit"
export TF_VAR_archive_bucket_name="$B" TF_VAR_archive_kms_key_arn="$K" TF_VAR_access_analyzer_enabled=false TF_VAR_securityhub_enabled=false TF_VAR_guardduty_organization_enabled=false TF_VAR_config_aggregator_enabled=false
export TF_VAR_state_bucket_arns='["arn:aws:s3:::ztask-tfstate-prod-000000000000"]'
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve >/dev/null && pass "apply security/audit stack" || fail "apply security/audit"
no_drift security/audit
T=$(cli cloudtrail describe-trails --query 'trailList[?Name==`org-trail`]|[0].[IsOrganizationTrail,IsMultiRegionTrail,LogFileValidationEnabled,IncludeGlobalServiceEvents]' --output text | tr '\t' ' ')
[ "$T" = "True True True True" ] && pass "trail: org-wide, multi-region, validated, global events" || fail "trail flags: $T"
[ "$(cli cloudtrail describe-trails --query 'trailList[?Name==`org-trail`]|[0].KmsKeyId' --output text)" = "$K" ] && pass "trail encrypted with the archive CMK" || fail "trail kms"
SEL=$(cli cloudtrail get-event-selectors --trail-name org-trail --query 'AdvancedEventSelectors[].Name' --output text | tr '\t' ',')
[ "$SEL" = "Management events,S3 data events for protected buckets" ] && pass "event selectors: $SEL" || fail "selectors: $SEL"
for R in eu-central-1 eu-west-3; do
  [ "$(cli guardduty list-detectors --region $R --query 'length(DetectorIds)' --output text)" = "1" ] && pass "GuardDuty detector in $R" || fail "guardduty $R"
done
echo "ALL AUDIT CHECKS PASSED (emulator: Moto; policy evaluation, log delivery and Object Lock enforcement NOT covered)"
