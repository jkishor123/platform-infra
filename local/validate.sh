#!/usr/bin/env bash
# Usage: local/validate.sh moto|localstack
# Brings up the emulator, applies smoke test, checks accounts landed in the right OU, tests idempotency, destroys.
set -euo pipefail
cd "$(dirname "$0")"
EMU="${1:-moto}"
case "$EMU" in
  moto) EP="http://127.0.0.1:5555" ;;
  localstack) EP="http://127.0.0.1:4566" ;;
  *) echo "usage: $0 moto|localstack" >&2; exit 2 ;;
esac
TOKEN_FILE="$HOME/.config/localstack/token"
if [ "$EMU" = localstack ] && [ -z "${LOCALSTACK_AUTH_TOKEN:-}" ] && [ -r "$TOKEN_FILE" ]; then
  export LOCALSTACK_AUTH_TOKEN="$(cat "$TOKEN_FILE")"   # never echoed or committed
fi
[ "$EMU" = localstack ] && [ -z "${LOCALSTACK_AUTH_TOKEN:-}" ] && { echo "export LOCALSTACK_AUTH_TOKEN first" >&2; exit 1; }
docker compose --profile  "$EMU" up -d --wait
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
cd smoke
terraform init -input=false -upgrade=false >/dev/null
terraform validate
terraform apply -input=false -auto-approve -var "endpoint=$EP"
echo "--- idempotency (expect no changes)"
terraform plan -input=false -detailed-exitcode -var "endpoint=$EP" && echo "OK: no drift"
echo "--- placement check via AWS API"
OUS=$(aws --endpoint-url "$EP" organizations list-organizational-units-for-parent \
  --parent-id "$(aws --endpoint-url "$EP" organizations list-roots --query 'Roots[0].Id' --output text)" \
  --query 'OrganizationalUnits[].Name' --output text)
echo "OUs: $OUS"
for pair in "prod prod-core" "non-prod staging" "non-prod sandbox" "non-prod test"; do
  set -- $pair
  OUID=$(terraform output -json ou_ids | python3 -c "import json,sys;print(json.load(sys.stdin)['$1'])")
  N=$(aws --endpoint-url "$EP" organizations list-accounts-for-parent --parent-id "$OUID" --query "Accounts[?Name=='$2'] | length(@)" --output text)
  [ "$N" = "1" ] && echo "PASS $2 in OU $1" || { echo "FAIL $2 not in OU $1"; exit 1; }
done
terraform destroy -input=false -auto-approve -var "endpoint=$EP" >/dev/null && echo "destroy OK"
