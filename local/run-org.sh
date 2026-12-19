#!/usr/bin/env bash
# Phase 1 integration test: applies live/_org to Moto in a scratch copy and asserts behaviour via the AWS CLI.
# Emulator only: proves wiring/guards, NOT SCP enforcement or real-AWS account creation semantics.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"   # providers are downloaded once, not per scratch copy
EP="http://127.0.0.1:5555"

# --- isolation: make it impossible to reach real AWS from this script ---
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
export AWS_ENDPOINT_URL="$EP" AWS_EC2_METADATA_DISABLED=true TF_CLI_ARGS="-no-color"
# Moto only accepts a subset of service principals (it rejects iam.amazonaws.com, and sso is untested): real runs use the full default list.
export TF_VAR_service_access_principals='["cloudtrail.amazonaws.com","config.amazonaws.com","config-multiaccountsetup.amazonaws.com","guardduty.amazonaws.com","securityhub.amazonaws.com","access-analyzer.amazonaws.com"]'
export TF_VAR_org_delegated_principals='["config-multiaccountsetup.amazonaws.com","access-analyzer.amazonaws.com"]'
export TF_VAR_enable_ram_org_sharing=false   # Moto lacks the RAM service-linked role the provider reads: org-wide RAM enablement is code-reviewed only
export TF_VAR_finops_ce_enabled=false TF_VAR_finops_budgets_enabled=false   # Moto: budgets lack ListTagsForResource (apply hangs), Cost Explorer returns 500: code-reviewed only
export TF_VAR_root_access_management_enabled=false   # Moto has no iam:EnableOrganizationsRootCredentialsManagement: code-reviewed only
export TF_VAR_delegate_securityhub=false   # Moto cannot register the Security Hub org admin (docs/spike/SUMMARY.md); real runs keep the default true

W="$(mktemp -d)"; trap 'rm -rf "$W" || true; docker compose -f "$ROOT/local/docker-compose.yml" --profile moto down >/dev/null 2>&1 || true' EXIT
pass(){ echo "PASS  $*"; }; fail(){ echo "FAIL  $*"; exit 1; }
cli(){ aws --endpoint-url "$EP" "$@"; }
norm(){ python3 -I -c 'import re,sys;print(re.sub(r"[\s│]+","",open(sys.argv[1],encoding="utf-8",errors="replace").read()))' "$1"; }
sq(){ printf %s "$1" | tr -d " "; }

mkdir -p "$W/live" "$W/modules"
cp -R "$ROOT/live/_org" "$W/live/_org"; cp -R "$ROOT/modules/org" "$W/modules/org"; cp -R "$ROOT/modules/finops" "$W/modules/finops"
rm -rf "$W/live/_org/.terraform"
cp "$ROOT/local/overrides/moto_override.tf.tmpl" "$W/live/_org/zz_moto_override.tf"
cd "$W/live/_org"
restore(){ cp "$ROOT/live/_org/accounts.auto.tfvars" accounts.auto.tfvars; }
# expect_reject <description> <python regex-sub: from> <to> <message fragment>
expect_reject(){
  local desc="$1" from="$2" to="$3" frag="$4"
  python3 -I - "$from" "$to" <<'PY'
import sys,re,pathlib
p=pathlib.Path("accounts.auto.tfvars"); s=p.read_text(); s2=re.sub(sys.argv[1],sys.argv[2],s,flags=re.S)
assert s!=s2,"mutation did not change tfvars"; p.write_text(s2)
PY
  if terraform plan -input=false >plan.err 2>&1; then restore; fail "$desc was ACCEPTED"; fi
  OUT=$(norm plan.err); if [[ "$OUT" == *"$(sq "$frag")"* ]]; then pass "$desc rejected"; else restore; fail "$desc rejected for wrong reason; wanted [$(sq "$frag")] got-tail: $(printf %s "$OUT" | tail -c 300)"; fi
  restore
}

docker compose -f "$ROOT/local/docker-compose.yml" --profile moto up -d --wait >/dev/null
terraform init -input=false >/dev/null

# isolation proof: the endpoint must answer as Moto, and the account must be Moto's fake one
curl -fsS "$EP/moto-api/" >/dev/null || fail "Moto not answering at $EP"
terraform apply -input=false -auto-approve >/dev/null && pass "apply"

# 1. placement via the AWS API against a HARD-CODED expectation table (independent of module logic)
# portable (macOS bash 3.2 has no associative arrays): hard-coded expectation table
want_ou(){ case "$1" in prod-core) echo prod;; staging|sandbox|test) echo non-prod;; shared-tooling|shared-log-archive|shared-security|shared-network) echo ROOT;; *) echo UNEXPECTED;; esac; }
EXPECTED_NAMES="prod-core staging sandbox test shared-tooling shared-log-archive shared-security shared-network"
terraform output -json accounts > accounts.json
N=$(python3 -I -c 'import json;print(len(json.load(open("accounts.json"))))')
[ "$N" = "$(echo $EXPECTED_NAMES | wc -w | tr -d " ")" ] && pass "account count is $N" || fail "expected 8 accounts, got $N"
ROOT_ID=$(cli organizations list-roots --query 'Roots[0].Id' --output text)
OUS=$(cli organizations list-organizational-units-for-parent --parent-id "$ROOT_ID" --query 'OrganizationalUnits[].Name' --output text | tr '\t' '\n' | sort | tr '\n' ' ')
[ "$OUS" = "non-prod prod " ] && pass "exactly two OUs: $OUS" || fail "OUs are: $OUS"
for NAME in $EXPECTED_NAMES; do
  ID=$(python3 -I -c "import json;print(json.load(open('accounts.json'))['$NAME']['id'])")
  PARENT=$(cli organizations list-parents --child-id "$ID" --query 'Parents[0].[Type,Id]' --output text)
  TYPE=${PARENT%%$'\t'*}; PID=${PARENT##*$'\t'}
  if [ "$TYPE" = ROOT ]; then GOT=ROOT; else GOT=$(cli organizations describe-organizational-unit --organizational-unit-id "$PID" --query 'OrganizationalUnit.Name' --output text); fi
  [ "$GOT" = "$(want_ou "$NAME")" ] && pass "$NAME in $GOT" || fail "$NAME in $GOT, wanted $(want_ou "$NAME")"
done

# 2. idempotency
terraform plan -input=false -detailed-exitcode >/dev/null && pass "re-plan has no changes" || fail "drift after apply"

# 2b. SCP staging and delegated administrators, read back through the AWS API
SANDBOX_ID=$(python3 -I -c "import json;print(json.load(open('accounts.json'))['sandbox']['id'])")
SEC_ID=$(python3 -I -c "import json;print(json.load(open('accounts.json'))['shared-security']['id'])")
custom_scps(){ cli organizations list-policies-for-target --target-id "$1" --filter SERVICE_CONTROL_POLICY --query 'Policies[].Name' --output text | tr '\t' '\n' | grep -v '^FullAWSAccess$' | sort | tr '\n' ' '; }
[ "$(custom_scps "$SANDBOX_ID")" = "guardrails-core region-restriction security-floor " ] && pass "canary: sandbox account carries the 3 root-scoped SCPs" || fail "sandbox SCPs: $(custom_scps "$SANDBOX_ID")"
[ -z "$(custom_scps "$ROOT_ID")" ] && pass "root has no custom SCP before promotion" || fail "root already has SCPs: $(custom_scps "$ROOT_ID")"
ALL_POLICIES=$(cli organizations list-policies --filter SERVICE_CONTROL_POLICY --query 'Policies[].Name' --output text | tr '\t' '\n' | grep -v '^FullAWSAccess$' | sort | tr '\n' ' ')
[ "$ALL_POLICIES" = "guardrails-core nonprod-cost pci-cde prod-hardening region-restriction security-floor " ] && pass "all 6 SCPs exist (3 attached to canary, 3 staged 'off')" || fail "policies: $ALL_POLICIES"
DA=$(cli organizations list-delegated-administrators --query 'DelegatedAdministrators[].Id' --output text | tr '\t' '\n' | sort -u | tr '\n' ' ')
[ "$DA" = "$SEC_ID " ] && pass "delegated admin is shared-security only" || fail "delegated admins: $DA"
SVC=$(cli organizations list-delegated-services-for-account --account-id "$SEC_ID" --query 'DelegatedServices[].ServicePrincipal' --output text | tr '\t' '\n' | sort | tr '\n' ' ')
[ "$SVC" = "access-analyzer.amazonaws.com config-multiaccountsetup.amazonaws.com " ] && pass "security account administers: $SVC" || fail "delegated services: $SVC"
cat > promote.tfvars <<'TFV'
scp_stage = {
  "guardrails-core"    = "full"
  "region-restriction" = "canary"
  "security-floor"     = "canary"
  "prod-hardening"     = "off"
  "nonprod-cost"       = "off"
  "pci-cde"            = "off"
}
TFV
terraform apply -input=false -auto-approve -var-file=promote.tfvars >/dev/null && pass "promote guardrails-core to full"
[ "$(custom_scps "$ROOT_ID")" = "guardrails-core " ] && pass "after promotion the root carries guardrails-core" || fail "root SCPs: $(custom_scps "$ROOT_ID")"
[ "$(custom_scps "$SANDBOX_ID")" = "region-restriction security-floor " ] && pass "canary attachment of the promoted SCP was removed (inherited from root now)" || fail "sandbox SCPs after promotion: $(custom_scps "$SANDBOX_ID")"
terraform apply -input=false -auto-approve >/dev/null && pass "demote back to the committed stages (baseline for the remaining checks)"
terraform plan -input=false -detailed-exitcode >/dev/null && pass "no drift after demotion" || fail "drift after demotion"

# 3. env change = exactly one in-place update on that account, nothing else (Moto may not mark ForceNew like real AWS)
python3 -I - <<'PY'
import re,pathlib
p=pathlib.Path("accounts.auto.tfvars"); s=p.read_text()
s2=re.sub(r'(  test = \{.*?environment = )"test"', r'\1"prod"', s, flags=re.S); assert s!=s2; p.write_text(s2)
PY
terraform plan -input=false -out=move.plan >plan.err 2>&1 || fail "move plan failed: $(norm plan.err | tail -c 300)"
terraform show -json move.plan | python3 -I -c '
import json,sys
ch={c["address"]:c["change"]["actions"] for c in json.load(sys.stdin)["resource_changes"] if c["change"]["actions"]!=["no-op"]}
want={"module.account[\"test\"].aws_organizations_account.this":["update"]}
sys.exit(0 if ch==want else (print(ch) or 1))' && pass "moving test: non-prod -> prod is exactly one in-place update" || fail "unexpected change set for env move"
restore

# 4-8. guards (each must be rejected, for the right reason)
expect_reject "typo environment"            '(  sandbox = \{.*?environment = )"sandbox"' '\1"sandbxo"' "environment must be one of"
expect_reject "duplicate email"             'aws\+test@ztask\.com' 'aws+staging@ztask.com' "unique root email"
expect_reject "PCI account demoted to non-prod" '(  prod-core = \{.*?environment = )"prod"' '\1"staging"' "pci_scope=true requires"
expect_reject "non-allow-listed shared account" '(  staging = \{.*?environment = )"staging"' '\1"shared"' "only allowed for names in shared_account_names"
expect_reject "root email outside allowed domain" 'aws\+test@ztask\.com' 'aws+test@gmail.com' "Root emails must belong to allowed_email_domains"

# 9. pipeline scripts (what the workflows run): values-free summary, exit codes, approval-matching apply guard
SCRIPTS="$ROOT/scripts"
ou_name_of(){ # account name -> OU name or ROOT, straight from the AWS API
  local id par type pid; id=$(python3 -I -c "import json;print(json.load(open('accounts.json'))['$1']['id'])")
  par=$(cli organizations list-parents --child-id "$id" --query 'Parents[0].[Type,Id]' --output text); type=${par%%$'\t'*}; pid=${par##*$'\t'}
  if [ "$type" = ROOT ]; then echo ROOT; else cli organizations describe-organizational-unit --organizational-unit-id "$pid" --query 'OrganizationalUnit.Name' --output text; fi
}
set +e; "$SCRIPTS/ci-plan.sh" . clean.summary >/dev/null 2>&1; RC=$?; set -e
[ "$RC" = 0 ] && [ "$(cat clean.summary)" = "no changes" ] && pass "ci-plan: exit 0 and 'no changes' on a clean stack" || fail "ci-plan clean: rc=$RC"
python3 -I - <<'PY'
import re,pathlib
p=pathlib.Path("accounts.auto.tfvars"); s=p.read_text()
s2=re.sub(r'(  test = \{.*?environment = )"test"', r'\1"prod"', s, flags=re.S); assert s!=s2; p.write_text(s2)
PY
set +e; "$SCRIPTS/ci-plan.sh" . approved.summary >/dev/null 2>&1; RC=$?; set -e
[ "$RC" = 2 ] && pass "ci-plan: exit 2 when there are changes" || fail "ci-plan changes: rc=$RC"
EXPECTED_SUMMARY='update module.account["test"].aws_organizations_account.this
output-update output.accounts'
[ "$(cat approved.summary)" = "$EXPECTED_SUMMARY" ] && pass "summary lists address+action only (incl. the output change): $(tr '\n' ';' < approved.summary)" || fail "unexpected summary: $(cat approved.summary)"
grep -q "ztask.com" approved.summary && fail "summary leaked attribute values" || pass "summary contains no attribute values"
printf 'update module.account["staging"].aws_organizations_account.this\n' > wrong.summary
set +e; "$SCRIPTS/ci-apply.sh" . wrong.summary >/dev/null 2>apply.err; RC=$?; set -e
[ "$RC" = 3 ] && [ "$(ou_name_of test)" = non-prod ] && pass "ci-apply: mismatching approval aborts (exit 3) and changes nothing" || fail "mismatch guard: rc=$RC test is in $(ou_name_of test)"
"$SCRIPTS/ci-apply.sh" . approved.summary >/dev/null 2>apply.err || fail "ci-apply with matching approval failed: $(tail -c 300 apply.err)"
[ "$(ou_name_of test)" = prod ] && pass "ci-apply: matching approval applied (test now in prod OU)" || fail "apply did not move the account"
restore

# 10. destroy is blocked
if terraform destroy -input=false -auto-approve >destroy.err 2>&1; then fail "destroy succeeded"; else OUT=$(norm destroy.err); [[ "$OUT" == *prevent_destroy* ]] && pass "destroy blocked by prevent_destroy" || fail "destroy failed for another reason"; fi
echo "ALL PHASE 1 INTEGRATION CHECKS PASSED (emulator: Moto; SCP enforcement NOT covered)"
