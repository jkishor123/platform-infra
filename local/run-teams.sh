#!/usr/bin/env bash
# Team stacks (payments, shop) on Moto: catalog modules s3-bucket and sqs-queue applied through the real stack files,
# settings read back through the AWS API, plus the team-stack policy script on the repository and on deliberate violations.
# Emulator only. NOT covered: fetching a module by git tag (the scratch copy rewrites each tagged source to the local module path,
# so the tag mechanism is NOT proven here; local/run-tags.sh proves it offline over file://, never https), policy evaluation (TLS-only denies are read back, not exercised),
# the DLQ redrive-allow policy (Moto does not return RedriveAllowPolicy, so the provider waits for it forever: the scratch copy of the module
# drops that one resource; it is covered by mocked tests only), SSE/KMS actually encrypting data, IAM/SCP enforcement, SSM/SQS/S3 behaviour on real AWS.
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
no_drift(){ local label="$1" rc=0; terraform plan -input=false -detailed-exitcode >"$W/plan.out" 2>&1 || rc=$?; if [ "$rc" -eq 0 ]; then pass "$label: second plan empty"; else echo "---- plan after apply ($label), emulator only:"; grep -aE "^\s+[#~+-]|will be|must be|Plan:|Error" "$W/plan.out" | head -40; fail "$label drift (plan exit $rc)"; fi; }
# Moto returns RedrivePolicy with spaces after ":" and ","; the provider then shows a whitespace-only diff on the main queue (real SQS returns compact JSON, which is what jsonencode produces). Accepted ONLY when it is the single change.
whitespace_only_drift(){ local label="$1" rc=0; terraform plan -input=false -detailed-exitcode >"$W/plan.out" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then pass "$label: second plan empty"; return; fi
  if [ "$rc" -eq 2 ] && grep -q "Plan: 0 to add, 1 to change, 0 to destroy" "$W/plan.out" && grep -q "redrive_policy .*whitespace changes" "$W/plan.out" && [ -z "$(grep -aE '^\s+[~+-] ' "$W/plan.out" | grep -avE 'update in-place|~ resource "aws_sqs_queue" "this"|~ redrive_policy')" ]; then
    pass "$label: second plan shows only the Moto RedrivePolicy whitespace quirk (nothing else drifts)"
  else grep -aE "^\s+[#~+-]|will be|Plan:|Error" "$W/plan.out" | head -30; fail "$label drift (plan exit $rc)"; fi; }
SP="live/non-prod/sandbox"
STACKS="payments/uploads payments/jobs shop/media shop/orders-queue"

# ---------- 0. policy script on the repository as committed (tag sources, nothing rewritten) ----------
cd "$ROOT"
$PY -I scripts/check_team_stacks.py >"$W/check.out" 2>&1 && pass "check_team_stacks accepts the repository ($(tail -1 "$W/check.out"))" || { cat "$W/check.out"; fail "check_team_stacks on the repository"; }

# ---------- 1. deliberate violations are caught (each in its own copy of the committed team stacks) ----------
mkneg(){ rm -rf "$W/neg"; mkdir -p "$W/neg/$SP" "$W/neg/.github" "$W/neg/modules"
  cp -R "$ROOT/$SP/payments" "$ROOT/$SP/shop" "$W/neg/$SP/"; find "$W/neg" -name .terraform -prune -exec rm -rf {} + 2>/dev/null || true
  cp "$ROOT/.github/CODEOWNERS" "$W/neg/.github/"; cp -R "$ROOT/modules/storage" "$ROOT/modules/messaging" "$W/neg/modules/"; }
expect_reject(){ local label="$1" needle="$2"; if $PY -I "$ROOT/scripts/check_team_stacks.py" "$W/neg" >"$W/neg.out" 2>&1; then fail "violation NOT caught: $label"; elif grep -q -- "$needle" "$W/neg.out"; then pass "violation caught: $label"; else cat "$W/neg.out"; fail "rejected for the wrong reason: $label"; fi; }
N="$W/neg/live/non-prod/sandbox/payments/uploads"
mkneg; printf 'resource "aws_iam_user" "bad" {\n  name = "x"\n}\n' >"$N/extra.tf"; expect_reject "a resource block" "'resource' blocks are not allowed"
mkneg; sed -i.bak 's#?ref=storage-s3-bucket-v1.0.0#?ref=main#' "$N/main.tf"; rm "$N/main.tf.bak"; expect_reject "a branch ref" "not a catalog tag source"
mkneg; sed -i.bak 's#git::[^"]*#../../../../../modules/storage/s3-bucket#' "$N/main.tf"; rm "$N/main.tf.bak"; expect_reject "a relative module source" "not a catalog tag source"
mkneg; printf 'provider "aws" {\n  alias = "x"\n  region = "us-east-1"\n}\n' >"$N/extra.tf"; expect_reject "a second provider block" "'provider' blocks are not allowed"
mkneg; printf '\n# tampered\n' >>"$N/_platform.tf"; expect_reject "an edited platform file" "differs from scripts/templates"
mkneg; mkdir -p "$W/neg/live/non-prod/sandbox/network2"; cp "$N/main.tf" "$W/neg/live/non-prod/sandbox/network2/"; expect_reject "a stack posing as a platform layer" "only platform layers"
mkneg; mv "$W/neg/live/non-prod/sandbox/shop" "$W/neg/live/non-prod/sandbox/network"; expect_reject "a reserved team name" "not a valid team name"

# ---------- 2. scratch copy with tagged sources rewritten to local module paths ----------
mkdir -p "$W/$SP" "$W/modules"
cp -R "$ROOT/$SP/payments" "$ROOT/$SP/shop" "$W/$SP/"
cp -R "$ROOT/modules/storage" "$ROOT/modules/messaging" "$W/modules/"
find "$W" -name .terraform -prune -exec rm -rf {} + 2>/dev/null || true
$PY -I - "$W" <<'PY'
import re, sys, pathlib
w = pathlib.Path(sys.argv[1]); n = 0
for f in w.glob("live/non-prod/sandbox/*/*/main.tf"):
    s = f.read_text()
    s2 = re.sub(r'git::https://github\.com/jkishor123/platform-infra\.git//modules/([a-z0-9-]+)/([a-z0-9-]+)\?ref=[a-z0-9.-]+', r'../../../../../modules/\1/\2', s)
    assert s2 != s, f; f.write_text(s2); n += 1
assert n == 4, n
PY
# Moto gap: the provider waits for RedriveAllowPolicy to appear on the DLQ and Moto never returns it. Scratch copy only; the committed module is untouched.
$PY -I - "$W/modules/messaging/sqs-queue/main.tf" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
t = re.sub(r'resource "aws_sqs_queue_redrive_allow_policy" "dlq" \{.*?\n\}\n', '', s, flags=re.S)
assert t != s and "redrive_allow" not in t; open(p, "w").write(t)
PY
for s in $STACKS; do cp "$ROOT/local/overrides/moto_teams_override.tf.tmpl" "$W/$SP/$s/zz_moto_override.tf"; done
pass "scratch copy: 4 tagged sources rewritten to local paths (tag fetching NOT exercised)"
# the rewritten tree is no longer a valid team tree: the policy script must say so (negative control for the rewrite itself)
mkdir -p "$W/rw/.github" && cp "$ROOT/.github/CODEOWNERS" "$W/rw/.github/" && cp -R "$W/live" "$W/rw/live" && cp -R "$W/modules" "$W/rw/modules" && rm -f "$W"/rw/live/non-prod/sandbox/*/*/zz_moto_override.tf
$PY -I scripts/check_team_stacks.py "$W/rw" >/dev/null 2>&1 && fail "rewritten (relative) sources must not pass the policy script" || pass "policy script rejects the rewritten tree (relative sources), as it should"

docker compose -f "$ROOT/local/docker-compose.yml" --profile moto up -d --wait >/dev/null
pass "moto up ($(cli sts get-caller-identity --query Account --output text))"

apply_stack(){ cd "$W/$SP/$1"; terraform init -input=false >/dev/null 2>&1 || { terraform init -input=false; fail "init $1"; }
  terraform validate >/dev/null && pass "$1: validate" || fail "$1: validate"
  terraform apply -input=false -auto-approve >"$W/apply.out" 2>&1 && pass "$1: apply" || { tail -30 "$W/apply.out"; fail "$1: apply"; }
  # Moto quirk (same as run-audit.sh): bucket tags set at creation are dropped by a later bucket call; real S3 keeps them. One more apply converges.
  case "$1" in */media|*/uploads) terraform apply -input=false -auto-approve >/dev/null 2>&1 && pass "$1: converge (Moto bucket-tag quirk)" || fail "$1: converge";; esac
  case "$1" in */media|*/uploads) no_drift "$1";; *) whitespace_only_drift "$1";; esac; }

# ---------- 3. buckets ----------
check_bucket(){ local stack="$1" team="$2" svc="$3" name="$4"
  cd "$W/$SP/$stack"; local B A; B=$(terraform output -raw bucket_name); A=$(terraform output -raw bucket_arn)
  eq "$stack: bucket name is team-prefixed and account-scoped" "$B" "$team-$svc-$name-sandbox-123456789012"
  eq "$stack: SSE-S3 default" "$(cli s3api get-bucket-encryption --bucket "$B" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text)" "AES256"
  eq "$stack: public access fully blocked" "$(cli s3api get-public-access-block --bucket "$B" --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,BlockPublicPolicy,IgnorePublicAcls,RestrictPublicBuckets]' --output text | tr '\t' ' ')" "True True True True"
  eq "$stack: versioning enabled" "$(cli s3api get-bucket-versioning --bucket "$B" --query Status --output text)" "Enabled"
  eq "$stack: ACLs disabled (BucketOwnerEnforced)" "$(cli s3api get-bucket-ownership-controls --bucket "$B" --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text)" "BucketOwnerEnforced"
  eq "$stack: noncurrent versions expire after 90 days, multipart aborted after 7" "$(cli s3api get-bucket-lifecycle-configuration --bucket "$B" --query 'Rules[0].[NoncurrentVersionExpiration.NoncurrentDays,AbortIncompleteMultipartUpload.DaysAfterInitiation,Status]' --output text | tr '\t' ' ')" "90 7 Enabled"
  cli s3api get-bucket-policy --bucket "$B" --query Policy --output text >"$W/policy.json"
  $PY -I - "$W/policy.json" "$B" <<'PY' && pass "$stack: bucket policy is deny-only, TLS-only and TLS >= 1.2, scoped to this bucket" || fail "$stack: bucket policy shape"
import json, sys
p = json.load(open(sys.argv[1])); b = sys.argv[2]
st = {s["Sid"]: s for s in p["Statement"]}
assert set(st) == {"DenyInsecureTransport", "DenyOutdatedTls"}, st.keys()
assert all(s["Effect"] == "Deny" for s in p["Statement"])
assert st["DenyInsecureTransport"]["Condition"]["Bool"]["aws:SecureTransport"] == "false"
assert st["DenyOutdatedTls"]["Condition"]["NumericLessThan"]["s3:TlsVersion"] == "1.2"
assert all(f"arn:aws:s3:::{b}" in s["Resource"] and f"arn:aws:s3:::{b}/*" in s["Resource"] for s in p["Statement"])
PY
  eq "$stack: owner/team/env/service tags on the bucket" "$(cli s3api get-bucket-tagging --bucket "$B" --query 'TagSet[?Key==`owner`||Key==`team`||Key==`env`||Key==`service`]|sort_by(@,&Key)[].Value' --output text | tr '\t' ' ')" "sandbox $team-team $svc $team"
  eq "$stack: SSM bucket_name published" "$(cli ssm get-parameter --name "/$team/$svc/sandbox/$name/bucket_name" --query Parameter.Value --output text)" "$B"
  eq "$stack: SSM bucket_arn published" "$(cli ssm get-parameter --name "/$team/$svc/sandbox/$name/bucket_arn" --query Parameter.Value --output text)" "$A"
  eq "$stack: SSM parameters are type String (identifiers only) and tagged with the owner" "$(cli ssm list-tags-for-resource --resource-type Parameter --resource-id "/$team/$svc/sandbox/$name/bucket_arn" --query 'TagList[?Key==`owner`].Value' --output text)-$(cli ssm get-parameter --name "/$team/$svc/sandbox/$name/bucket_arn" --query Parameter.Type --output text)" "$team-team-String"
}
apply_stack payments/uploads; check_bucket payments/uploads payments checkout uploads
apply_stack shop/media;       check_bucket shop/media shop storefront media

# ---------- 4. queues ----------
check_queue(){ local stack="$1" team="$2" svc="$3" name="$4"
  cd "$W/$SP/$stack"; local U A D DU; U=$(terraform output -raw queue_url); A=$(terraform output -raw queue_arn); D=$(terraform output -raw dlq_arn)
  DU=$(cli sqs get-queue-url --queue-name "$team-$svc-$name-sandbox-dlq" --query QueueUrl --output text)
  eq "$stack: queue exists with a team-prefixed name" "${U##*/}" "$team-$svc-$name-sandbox"
  eq "$stack: DLQ ARN output equals the DLQ's real ARN" "$(cli sqs get-queue-attributes --queue-url "$DU" --attribute-names QueueArn --query Attributes.QueueArn --output text)" "$D"
  eq "$stack: redrive policy targets the DLQ with maxReceiveCount 5" "$(cli sqs get-queue-attributes --queue-url "$U" --attribute-names RedrivePolicy --query Attributes.RedrivePolicy --output text | $PY -I -c 'import json,sys; p=json.load(sys.stdin); print(p["deadLetterTargetArn"], p["maxReceiveCount"])')" "$D 5"
  echo "SKIP  $stack: DLQ redrive-allow policy (Moto gap, mocked tests only)"
  for q in "$U" "$DU"; do
    eq "$stack: ${q##*/} is encrypted (SSE-SQS)" "$(cli sqs get-queue-attributes --queue-url "$q" --attribute-names SqsManagedSseEnabled --query Attributes.SqsManagedSseEnabled --output text)" "true"
    cli sqs get-queue-attributes --queue-url "$q" --attribute-names Policy --query Attributes.Policy --output text >"$W/qpolicy.json"
    $PY -I - "$W/qpolicy.json" <<'PY' && pass "$stack: ${q##*/} policy denies plain HTTP" || fail "$stack: ${q##*/} policy shape"
import json, sys
p = json.load(open(sys.argv[1])); s = p["Statement"]
assert len(s) == 1 and s[0]["Effect"] == "Deny" and s[0]["Condition"]["Bool"]["aws:SecureTransport"] == "false", s
PY
  done
  eq "$stack: retention 4 days main, 14 days DLQ" "$(cli sqs get-queue-attributes --queue-url "$U" --attribute-names MessageRetentionPeriod --query Attributes.MessageRetentionPeriod --output text)-$(cli sqs get-queue-attributes --queue-url "$DU" --attribute-names MessageRetentionPeriod --query Attributes.MessageRetentionPeriod --output text)" "345600-1209600"
  eq "$stack: owner/team tags on both queues" "$(cli sqs list-queue-tags --queue-url "$U" --query 'Tags.[owner,team]' --output text | tr '\t' ' ')|$(cli sqs list-queue-tags --queue-url "$DU" --query 'Tags.[owner,team]' --output text | tr '\t' ' ')" "$team-team $team|$team-team $team"
  for a in queue_url:"$U" queue_arn:"$A" dlq_arn:"$D" dlq_url:"$DU"; do
    eq "$stack: SSM ${a%%:*} published" "$(cli ssm get-parameter --name "/$team/$svc/sandbox/$name/${a%%:*}" --query Parameter.Value --output text)" "${a#*:}"
  done
}
apply_stack payments/jobs;      check_queue payments/jobs payments checkout jobs
apply_stack shop/orders-queue;  check_queue shop/orders-queue shop storefront orders

# ---------- 5. isolation between teams ----------
eq "SSM: the two teams' parameters live under separate prefixes" "$(cli ssm get-parameters-by-path --path /payments --recursive --query 'length(Parameters)' --output text)/$(cli ssm get-parameters-by-path --path /shop --recursive --query 'length(Parameters)' --output text)" "6/6"

# ---------- 6. object-level behaviour (last: the destroy attempt removes the stack's parameters before it fails) ----------
# Moto evaluates the bucket policy for object requests: the endpoint is plain HTTP, so the TLS-only deny must refuse a PutObject.
cd "$W/$SP/payments/uploads"; B=$(terraform output -raw bucket_name)
echo hello >"$W/obj.txt"
cli s3api put-object --bucket "$B" --key a.txt --body "$W/obj.txt" >/dev/null 2>"$W/put.err" && fail "PutObject over plain HTTP must be denied by the bucket policy" || { grep -q "403" "$W/put.err" && pass "$B: PutObject over plain HTTP is denied (TLS-only policy, evaluated by Moto)" || fail "PutObject failed for another reason: $(cat "$W/put.err")"; }
# Remove the policy in the emulator only to get an object in, then check that a non-empty bucket cannot be destroyed (force_destroy = false).
cli s3api delete-bucket-policy --bucket "$B" && cli s3api put-object --bucket "$B" --key a.txt --body "$W/obj.txt" >/dev/null && pass "$B: object written once the policy is removed (emulator only)" || fail "could not seed an object"
terraform destroy -input=false -auto-approve >"$W/destroy.out" 2>&1 && fail "destroy of a non-empty bucket must fail (force_destroy=false)" || pass "$B: destroy of a non-empty bucket is refused (force_destroy = false)"

echo "ALL TEAM-STACK CHECKS PASSED: $PASSES PASS (emulator: Moto; module fetching by git tag, policy evaluation and encryption behaviour NOT covered)"
