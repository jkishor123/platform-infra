#!/usr/bin/env bash
# modules/baseline on LocalStack, read back through the AWS API.
# Emulator only: proves the resources are created with the intended settings, NOT that AWS Config actually records or delivers.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"   # providers are downloaded once, not per scratch copy
EP="http://127.0.0.1:4566"
TOKEN_FILE="$HOME/.config/localstack/token"
if [ -z "${LOCALSTACK_AUTH_TOKEN:-}" ] && [ -r "$TOKEN_FILE" ]; then export LOCALSTACK_AUTH_TOKEN="$(cat "$TOKEN_FILE")"; fi
[ -n "${LOCALSTACK_AUTH_TOKEN:-}" ] || { echo "LocalStack token missing (see docs)"; exit 1; }

unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-central-1 AWS_ENDPOINT_URL="$EP" AWS_EC2_METADATA_DISABLED=true TF_CLI_ARGS="-no-color"
W="$(mktemp -d)"
trap 'rm -rf "$W" || true; docker compose -f "$ROOT/local/docker-compose.yml" --profile localstack down -v >/dev/null 2>&1 || true' EXIT
pass(){ echo "PASS  $*"; }; fail(){ echo "FAIL  $*"; exit 1; }
cli(){ aws --endpoint-url "$EP" "$@"; }

cp -R "$ROOT/modules/baseline" "$W/baseline"; rm -rf "$W/baseline/.terraform" "$W/baseline/tests"
mkdir "$W/run"; cd "$W/run"
cat > main.tf <<'TF'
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
  s3_use_path_style           = true
  endpoints {
    s3        = "http://127.0.0.1:4566"
    s3control = "http://localhost:4566"
    ec2       = "http://127.0.0.1:4566"
    iam       = "http://127.0.0.1:4566"
    sts       = "http://127.0.0.1:4566"
    configservice = "http://127.0.0.1:4566"
  }
}
resource "aws_s3_bucket" "archive" {
  bucket = "emulator-config-archive"
}
module "baseline" {
  source        = "../baseline"
  account_alias = "ztask-emulator-sandbox"
  config_recorder = {
    delivery_bucket = aws_s3_bucket.archive.bucket
    frequency       = "DAILY"
  }
}
TF
docker compose -f "$ROOT/local/docker-compose.yml" --profile localstack up -d --wait >/dev/null
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve >/dev/null && pass "apply baseline" || fail "apply baseline"
terraform plan -input=false -detailed-exitcode >/dev/null && pass "idempotent: second plan is empty" || fail "drift after apply"

[ "$(cli ec2 get-ebs-encryption-by-default --query EbsEncryptionByDefault --output text)" = "True" ] && pass "EBS encryption by default (API)" || fail "EBS default encryption"
PW=$(cli iam get-account-password-policy --query 'PasswordPolicy.[MinimumPasswordLength,RequireSymbols,MaxPasswordAge,PasswordReusePrevention]' --output text | tr '\t' ' ')
[ "$PW" = "14 True 90 24" ] && pass "password policy: $PW" || fail "password policy: $PW"
[ "$(cli iam list-account-aliases --query 'AccountAliases[0]' --output text)" = "ztask-emulator-sandbox" ] && pass "account alias" || fail "alias"
REC=$(cli configservice describe-configuration-recorders --query 'ConfigurationRecorders[0].[name,recordingGroup.allSupported,recordingGroup.includeGlobalResourceTypes]' --output text | tr '\t' ' ')
[ "$REC" = "default True True" ] && pass "config recorder: $REC" || fail "config recorder: $REC"
FREQ=$(cli configservice describe-configuration-recorders --query 'ConfigurationRecorders[0].recordingMode.recordingFrequency' --output text)
[ "$FREQ" = "DAILY" ] && pass "recording frequency DAILY" || echo "INFO  recording frequency read back as '$FREQ': LocalStack does not return recordingMode, so DAILY is proven only by the mock test"
[ "$(cli configservice describe-delivery-channels --query 'DeliveryChannels[0].s3BucketName' --output text)" = "emulator-config-archive" ] && pass "delivery channel -> archive bucket" || fail "delivery channel"
[ "$(cli configservice describe-configuration-recorder-status --query 'ConfigurationRecordersStatus[0].recording' --output text)" = "True" ] && pass "recorder is recording (emulator flag)" || fail "recorder status"
# account-level S3 public access block needs s3control, which the CLI addresses via an account-id host prefix; read it with terraform state instead
PAB=$(terraform state show 'module.baseline.aws_s3_account_public_access_block.this' | grep -cE '(block_public_acls|block_public_policy|ignore_public_acls|restrict_public_buckets) += true')
[ "$PAB" = "4" ] && pass "account public access block: all 4 true (read from state; s3control read-back not possible via CLI here)" || fail "public access block"
echo "ALL BASELINE CHECKS PASSED (emulator: LocalStack; Config recording/delivery and SCP effects NOT covered)"
