#!/usr/bin/env bash
# ci-plan.sh <stack-dir> [summary-out]
# Read-only plan (-lock=false: the plan role has no write access to state). Exit: 0 no changes, 2 changes, 1 error.
# The summary is values-free (see plan_summary.py) so it is safe for PR comments and for the apply-time comparison.
set -euo pipefail
STACK="${1:?stack dir}"; OUT="${2:-$STACK/plan.summary}"
cd "$STACK"
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
terraform init -input=false >/dev/null
set +e
terraform plan -input=false -lock=false -detailed-exitcode -out=tfplan >plan.log 2>&1
RC=$?
set -e
[ "$RC" = 1 ] && { tail -n 40 plan.log; exit 1; }
terraform show -json tfplan > plan.json
python3 -I "$SCRIPTS/plan_summary.py" plan.json > "$OUT"
rm -f plan.json
# rc 2 with an empty summary means a change we cannot describe: say so, never claim "no changes".
if [ "$RC" = 2 ] && [ "$(cat "$OUT")" = "no changes" ]; then echo "unspecified-change (see run log)" > "$OUT"; fi
cat "$OUT"
exit "$RC"
