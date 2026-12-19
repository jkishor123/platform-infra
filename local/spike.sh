#!/usr/bin/env bash
# Phase 3.0 spike: which services does each emulator really support? One cheap API call per capability.
# Usage: local/spike.sh moto|localstack   -> prints a table and writes docs/spike/<emulator>.md
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; EMU="${1:?moto|localstack}"
case "$EMU" in moto) EP=http://127.0.0.1:5555;; localstack) EP=http://127.0.0.1:4566;; *) exit 2;; esac
TOKEN_FILE="$HOME/.config/localstack/token"
if [ "$EMU" = localstack ] && [ -z "${LOCALSTACK_AUTH_TOKEN:-}" ] && [ -r "$TOKEN_FILE" ]; then export LOCALSTACK_AUTH_TOKEN="$(cat "$TOKEN_FILE")"; fi
unset AWS_PROFILE AWS_SESSION_TOKEN
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-central-1 AWS_PAGER=""
docker compose -f "$ROOT/local/docker-compose.yml" --profile "$EMU" up -d --wait >/dev/null 2>&1
trap 'docker compose -f "$ROOT/local/docker-compose.yml" --profile "$EMU" down -v >/dev/null 2>&1 || true' EXIT
A(){ aws --endpoint-url "$EP" "$@"; }
OUT="$ROOT/docs/spike/$EMU.md"; mkdir -p "$ROOT/docs/spike"
{ echo "# Emulator capability spike: $EMU ($(date +%F))"; echo; echo "| Capability | Result | Note |"; echo "|---|---|---|"; } > "$OUT"
probe(){ # name, command...
  local name="$1"; shift; local out rc
  out=$("$@" 2>&1); rc=$?
  local res note; out=$(printf '%s' "$out" | tr '\n' ' ' | tr -s ' '); note=$(printf '%s' "$out" | tr '|' ' ' | cut -c1-110)
  if [ $rc -eq 0 ]; then res="OK"; note=""
  elif printf '%s' "$out" | grep -qiE "not included within your|not yet implemented|NotImplemented|501|unsupported|not supported"; then res="UNSUPPORTED"
  else res="ERROR"; fi
  echo "| $name | $res | $note |" >> "$OUT"; printf '%-52s %s\n' "$name" "$res"
}
ORG_OK=0
if A organizations create-organization --feature-set ALL >/dev/null 2>&1; then ORG_OK=1; fi
probe "organizations: create-organization" bash -c "[ $ORG_OK = 1 ] && true"
if [ $ORG_OK = 1 ]; then
  ROOT_ID=$(A organizations list-roots --query 'Roots[0].Id' --output text)
  probe "organizations: enable SCP policy type" A organizations enable-policy-type --root-id "$ROOT_ID" --policy-type SERVICE_CONTROL_POLICY
  PID=$(A organizations create-policy --name t --description t --type SERVICE_CONTROL_POLICY --content '{"Version":"2012-10-17","Statement":[{"Effect":"Deny","Action":"organizations:LeaveOrganization","Resource":"*"}]}' --query Policy.PolicySummary.Id --output text 2>/dev/null)
  probe "organizations: create SCP" bash -c "[ -n '$PID' ]"
  probe "organizations: attach SCP" A organizations attach-policy --policy-id "$PID" --target-id "$ROOT_ID"
  probe "organizations: enable service access (guardduty)" A organizations enable-aws-service-access --service-principal guardduty.amazonaws.com
  SEC=$(A organizations create-account --account-name sec --email aws+sec@ztask.com --query CreateAccountStatus.AccountId --output text 2>/dev/null)
  probe "organizations: register delegated admin" A organizations register-delegated-administrator --account-id "${SEC:-0}" --service-principal guardduty.amazonaws.com
fi
probe "s3: create bucket + object lock config" bash -c "A(){ aws --endpoint-url $EP \"\$@\"; }; A s3api create-bucket --bucket spike-lock --object-lock-enabled-for-bucket --create-bucket-configuration LocationConstraint=eu-central-1 >/dev/null && A s3api put-object-lock-configuration --bucket spike-lock --object-lock-configuration '{\"ObjectLockEnabled\":\"Enabled\",\"Rule\":{\"DefaultRetention\":{\"Mode\":\"GOVERNANCE\",\"Days\":30}}}'"
probe "s3control: account public access block" A s3control put-public-access-block --account-id 000000000000 --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
probe "s3: server access logging" bash -c "A(){ aws --endpoint-url $EP \"\$@\"; }; A s3api create-bucket --bucket spike-src --create-bucket-configuration LocationConstraint=eu-central-1 >/dev/null; A s3api put-bucket-logging --bucket spike-src --bucket-logging-status '{\"LoggingEnabled\":{\"TargetBucket\":\"spike-lock\",\"TargetPrefix\":\"l/\"}}'"
probe "cloudtrail: org trail with validation" A cloudtrail create-trail --name spike --s3-bucket-name spike-lock --is-organization-trail --enable-log-file-validation --is-multi-region-trail
probe "cloudtrail: data event selectors" A cloudtrail put-event-selectors --trail-name spike --advanced-event-selectors '[{"Name":"s","FieldSelectors":[{"Field":"eventCategory","Equals":["Data"]},{"Field":"resources.type","Equals":["AWS::S3::Object"]}]}]'
probe "config: configuration recorder" A configservice put-configuration-recorder --configuration-recorder name=default,roleARN=arn:aws:iam::000000000000:role/r --recording-group allSupported=true
probe "config: delivery channel" A configservice put-delivery-channel --delivery-channel name=default,s3BucketName=spike-lock
probe "guardduty: create detector" A guardduty create-detector --enable
probe "guardduty: org admin account" A guardduty enable-organization-admin-account --admin-account-id 111111111111
probe "securityhub: enable" A securityhub enable-security-hub --no-enable-default-standards
probe "securityhub: org admin account" A securityhub enable-organization-admin-account --admin-account-id 111111111111
probe "accessanalyzer: org analyzer" A accessanalyzer create-analyzer --analyzer-name spike --type ORGANIZATION
probe "sso-admin: list instances" A sso-admin list-instances
probe "iam: central root access management" A iam enable-organizations-root-credentials-management
probe "iam: account password policy" A iam update-account-password-policy --minimum-password-length 14
probe "events: put rule" A events put-rule --name spike --event-pattern '{"source":["aws.iam"]}'
probe "sns: create topic" A sns create-topic --name spike
probe "budgets: create budget" A budgets create-budget --account-id 000000000000 --budget 'BudgetName=spike,BudgetLimit={Amount=100,Unit=USD},TimeUnit=MONTHLY,BudgetType=COST'
probe "ce: anomaly monitor" A ce create-anomaly-monitor --anomaly-monitor 'MonitorName=spike,MonitorType=DIMENSIONAL,MonitorDimension=SERVICE'
probe "ec2: vpc + subnet" bash -c "A(){ aws --endpoint-url $EP \"\$@\"; }; V=\$(A ec2 create-vpc --cidr-block 10.0.0.0/16 --query Vpc.VpcId --output text) && A ec2 create-subnet --vpc-id \$V --cidr-block 10.0.1.0/24"
probe "ec2: nat gateway" bash -c "A(){ aws --endpoint-url $EP \"\$@\"; }; V=\$(A ec2 create-vpc --cidr-block 10.1.0.0/16 --query Vpc.VpcId --output text); S=\$(A ec2 create-subnet --vpc-id \$V --cidr-block 10.1.1.0/24 --query Subnet.SubnetId --output text); E=\$(A ec2 allocate-address --query AllocationId --output text); A ec2 create-nat-gateway --subnet-id \$S --allocation-id \$E"
probe "ec2: flow logs to s3" bash -c "A(){ aws --endpoint-url $EP \"\$@\"; }; V=\$(A ec2 create-vpc --cidr-block 10.2.0.0/16 --query Vpc.VpcId --output text); A ec2 create-flow-logs --resource-ids \$V --resource-type VPC --traffic-type ALL --log-destination-type s3 --log-destination arn:aws:s3:::spike-lock"
probe "ec2: vpc gateway endpoint (s3)" bash -c "A(){ aws --endpoint-url $EP \"\$@\"; }; V=\$(A ec2 create-vpc --cidr-block 10.3.0.0/16 --query Vpc.VpcId --output text); A ec2 create-vpc-endpoint --vpc-id \$V --service-name com.amazonaws.eu-central-1.s3"
probe "ec2: ebs default encryption" A ec2 enable-ebs-encryption-by-default
probe "kms: create key" A kms create-key
probe "logs: create log group" A logs create-log-group --log-group-name spike
echo; echo "written: $OUT"
