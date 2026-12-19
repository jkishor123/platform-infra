#!/usr/bin/env bash
# Hub Transit Gateway + all four VPC stacks on LocalStack (EC2/TGW work; RAM is licence-gated there and Moto cannot read RAM shares), read back via the EC2 API.
# Emulator only. NOT proven: packet flow, route evaluation, cross-account RAM share acceptance / attachment acceptance (single account here),
# organization-wide RAM enablement (needs a real org), flow-log delivery.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"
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
q(){ cli ec2 "$@" --output text; }

HUB=live/shared/network/tgw
SPOKES="live/prod/prod-core/network live/non-prod/staging/network live/non-prod/test/network live/non-prod/sandbox/network"
mkdir -p "$W/live/shared/network" "$W/live/prod/prod-core" "$W/live/non-prod/staging" "$W/live/non-prod/test" "$W/live/non-prod/sandbox" "$W/modules" "$W/network"
for s in $HUB $SPOKES; do mkdir -p "$W/$(dirname $s)"; cp -R "$ROOT/$s" "$W/$s"; rm -rf "$W/$s/.terraform"; cp "$ROOT/local/overrides/moto_audit_override_default.tf.tmpl" "$W/$s/zz_moto_override.tf"; done
cp -R "$ROOT/modules/network" "$W/modules/network"; rm -rf "$W"/modules/network/*/.terraform; cp "$ROOT/network/cidr-registry.json" "$ROOT/network/shared-outputs.json" "$W/network/"

docker compose -f "$ROOT/local/docker-compose.yml" --profile localstack up -d --wait >/dev/null
cli s3api create-bucket --bucket emulator-flow-archive --create-bucket-configuration LocationConstraint=eu-central-1 >/dev/null
ACCT=$(cli sts get-caller-identity --query Account --output text)
export TF_VAR_flow_log_bucket_arn="arn:aws:s3:::emulator-flow-archive"

apply(){ ( cd "$W/$1"; terraform init -input=false >/dev/null && terraform apply -input=false -auto-approve >/dev/null ) && pass "apply $1" || fail "apply $1"
         ( cd "$W/$1"; terraform plan -input=false -detailed-exitcode >/dev/null ) && pass "$1: second plan empty" || fail "$1 drift"; }

# ---------- hub ----------
export TF_VAR_flow_log_bucket_arn="arn:aws:s3:::emulator-flow-archive"
export TF_VAR_share_with_principals="[\"$ACCT\"]" TF_VAR_ram_share_enabled=false   # LocalStack has no RAM and Moto cannot read RAM shares: the share is mock-tested only
apply $HUB
TGW=$(cd "$W/$HUB" && terraform output -raw transit_gateway_id)
[ "$(q describe-transit-gateways --transit-gateway-ids "$TGW" --query 'TransitGateways[0].[Options.AutoAcceptSharedAttachments,Options.DefaultRouteTableAssociation,Options.DefaultRouteTablePropagation]' | tr '\t' ' ')" = "enable disable disable" ] && pass "TGW: auto-accept shared attachments, NO default association/propagation (segmented)" || fail "TGW options"
[ "$(q describe-flow-logs --query 'FlowLogs[?ResourceId==`'"$TGW"'`]|[0].LogDestination')" = "arn:aws:s3:::emulator-flow-archive/flow-logs/" ] && pass "TGW flow logs -> archive" || { q describe-flow-logs --query "FlowLogs[].[FlowLogId,ResourceId,TrafficType,LogDestination]"; fail "TGW flow logs (dump above)"; }
echo "INFO  RAM share not created here (emulator gap): covered by mock tests only; org-wide enablement is in live/_org"

# ---------- spokes ----------
export TF_VAR_transit_gateway_id="$TGW"
for S in $SPOKES; do
  apply $S
  CIDR=$(python3 -I -c "import json,sys;print(json.load(open('$ROOT/network/cidr-registry.json'))['vpcs'][sys.argv[1]]['cidr'])" "$(basename "$(dirname "$S")")")
  V=$(q describe-vpcs --filters "Name=cidr,Values=$CIDR" --query 'Vpcs[0].VpcId'); N=$(basename "$(dirname "$S")")
  [ "$V" != "None" ] && pass "$N: VPC $CIDR" || fail "$N: VPC missing"
  [ "$(q describe-subnets --filters "Name=vpc-id,Values=$V" --query 'length(Subnets)')" = "12" ] && pass "$N: 12 subnets (public/private/data/tgw x 3 AZ)" || fail "$N: subnet count"
  [ "$(q describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$V" --query 'length(InternetGateways)')" = "1" ] && pass "$N: internet gateway attached" || fail "$N: IGW"
  [ "$(q describe-nat-gateways --filter "Name=vpc-id,Values=$V" --query 'length(NatGateways[?State!=`deleted`])')" = "3" ] && pass "$N: three NAT gateways" || fail "$N: NAT count"
  # every private subnet's default route goes to a NAT that lives in the SAME AZ
  for SN in $(q describe-subnets --filters "Name=vpc-id,Values=$V" "Name=tag:tier,Values=private" --query 'Subnets[].SubnetId'); do
    AZ=$(q describe-subnets --subnet-ids "$SN" --query 'Subnets[0].AvailabilityZone')
    NAT=$(q describe-route-tables --filters "Name=association.subnet-id,Values=$SN" --query 'RouteTables[0].Routes[?DestinationCidrBlock==`0.0.0.0/0`].NatGatewayId|[0]')
    NAZ=$(q describe-subnets --subnet-ids "$(q describe-nat-gateways --nat-gateway-ids "$NAT" --query 'NatGateways[0].SubnetId')" --query 'Subnets[0].AvailabilityZone')
    [ "$AZ" = "$NAZ" ] || fail "$N: private subnet $SN in $AZ routes to a NAT in $NAZ"
  done
  pass "$N: each private subnet uses the NAT in its own AZ"
  # 10.0.0.0/8 -> TGW from every route table (public, 3 private, data); data has no default route
  [ "$(q describe-route-tables --filters "Name=vpc-id,Values=$V" --query 'length(RouteTables[?Routes[?DestinationCidrBlock==`10.0.0.0/8` && TransitGatewayId==`'"$TGW"'`]])')" = "5" ] && pass "$N: 10.0.0.0/8 -> TGW in all 5 workload route tables" || fail "$N: TGW routes"
  for SN in $(q describe-subnets --filters "Name=vpc-id,Values=$V" "Name=tag:tier,Values=data" --query 'Subnets[].SubnetId'); do
    [ "$(q describe-route-tables --filters "Name=association.subnet-id,Values=$SN" --query 'RouteTables[0].Routes[?DestinationCidrBlock==`0.0.0.0/0`]|length(@)')" = "0" ] || fail "$N: data subnet $SN has a default route"
  done
  pass "$N: data tier has no 0.0.0.0/0 route"
  # data-tier NACL: the rest of 10.0.0.0/8 is denied both ways, the VPC's own CIDR is allowed first
  for SN in $(q describe-subnets --filters "Name=vpc-id,Values=$V" "Name=tag:tier,Values=data" --query 'Subnets[].SubnetId'); do
    NA=$(q describe-network-acls --filters "Name=association.subnet-id,Values=$SN" --query 'NetworkAcls[0].Entries[?RuleAction==`deny` && CidrBlock==`10.0.0.0/8`]|length(@)')
    [ "$NA" = "2" ] || fail "$N: data subnet $SN NACL has $NA mesh deny entries (expected ingress+egress)"
  done
  pass "$N: data-tier NACL denies 10.0.0.0/8 in both directions"
  [ "$(q describe-transit-gateway-vpc-attachments --filters "Name=vpc-id,Values=$V" --query 'TransitGatewayVpcAttachments[0].[TransitGatewayId,State]' | tr '\t' ' ')" = "$TGW available" ] && pass "$N: attached to the hub TGW (available)" || fail "$N: attachment"
  ATT_SUBNETS=$(q describe-transit-gateway-vpc-attachments --filters "Name=vpc-id,Values=$V" --query 'TransitGatewayVpcAttachments[0].SubnetIds' | tr '\t' '\n' | sort | tr '\n' ' ')
  TGW_SUBNETS=$(q describe-subnets --filters "Name=vpc-id,Values=$V" "Name=tag:tier,Values=tgw" --query 'Subnets[].SubnetId' | tr '\t' '\n' | sort | tr '\n' ' ')
  [ "$ATT_SUBNETS" = "$TGW_SUBNETS" ] && pass "$N: attachment sits in the three dedicated tgw subnets" || fail "$N: attachment subnets"
  [ "$(q describe-vpc-endpoints --filters "Name=vpc-id,Values=$V" "Name=vpc-endpoint-type,Values=Gateway" --query 'length(VpcEndpoints)')" = "2" ] && pass "$N: S3 + DynamoDB gateway endpoints" || fail "$N: gateway endpoints"
  [ "$(q describe-vpc-endpoints --filters "Name=vpc-id,Values=$V" "Name=vpc-endpoint-type,Values=Interface" --query 'length(VpcEndpoints)')" = "6" ] && pass "$N: 6 interface endpoints" || fail "$N: interface endpoints"
  FL=$(q describe-flow-logs --filter "Name=resource-id,Values=$V" --query 'FlowLogs[0].[TrafficType,LogDestination]' | tr '\t' ' ')
  [ "$FL" = "ALL arn:aws:s3:::emulator-flow-archive/flow-logs/" ] && pass "$N: flow logs $FL" || fail "$N: flow logs $FL"
  SG=$(q describe-security-groups --filters "Name=vpc-id,Values=$V" "Name=group-name,Values=default" --query 'SecurityGroups[0].[length(IpPermissions),length(IpPermissionsEgress)]' | tr '\t' ' ')
  [ "$SG" = "0 0" ] && pass "$N: default SG has no rules" || fail "$N: default SG $SG"
done
[ "$(q describe-transit-gateway-vpc-attachments --filters "Name=transit-gateway-id,Values=$TGW" --query 'length(TransitGatewayVpcAttachments)')" = "4" ] && pass "hub TGW has 4 VPC attachments (prod-core, staging, test, sandbox)" || fail "attachment count on the hub"
# ---------- segmentation: the hub places each attachment in ITS environment's route table (second hub apply) ----------
ATT_JSON="{"
for S in $SPOKES; do
  NAME=$(basename "$(dirname "$S")"); AID=$(cd "$W/$S" && terraform output -raw tgw_attachment_id)
  ATT_JSON="$ATT_JSON\"$NAME\":\"$AID\","
  eval "AID_$(echo "$NAME" | tr '-' '_')=$AID"
done
export TF_VAR_attachments="${ATT_JSON%,}}"
apply $HUB
rt_of(){ q describe-transit-gateway-route-tables --query 'TransitGatewayRouteTables[?TransitGatewayId==`'"$TGW"'` && Tags[?Key==`environment` && Value==`'"$1"'`]]|[0].TransitGatewayRouteTableId' --output text; }  # client-side: LocalStack ignores tag filters
RT_PROD=$(rt_of prod); RT_NONPROD=$(rt_of non-prod)
[ -n "$RT_PROD" ] && [ "$RT_PROD" != "None" ] && [ -n "$RT_NONPROD" ] && [ "$RT_NONPROD" != "None" ] && [ "$RT_PROD" != "$RT_NONPROD" ] && pass "two separate route tables (prod, non-prod)" || fail "route tables prod=$RT_PROD non-prod=$RT_NONPROD"
sorted(){ tr '\t' '\n' | sort | tr '\n' ' '; }
ASSOC_PROD=$(q get-transit-gateway-route-table-associations --transit-gateway-route-table-id "$RT_PROD" --query 'Associations[].TransitGatewayAttachmentId' | sorted)
ASSOC_NP=$(q get-transit-gateway-route-table-associations --transit-gateway-route-table-id "$RT_NONPROD" --query 'Associations[].TransitGatewayAttachmentId' | sorted)
WANT_PROD=$(echo "$AID_prod_core" | sorted)
WANT_NP=$(echo "$AID_staging $AID_test $AID_sandbox" | tr ' ' '\n' | sort | tr '\n' ' ')
[ "$ASSOC_PROD" = "$WANT_PROD" ] && pass "prod table is associated with prod-core only" || fail "prod associations: $ASSOC_PROD (want $WANT_PROD)"
[ "$ASSOC_NP" = "$WANT_NP" ] && pass "non-prod table is associated with staging, test, sandbox only" || fail "non-prod associations: $ASSOC_NP (want $WANT_NP)"
PROP_PROD=$(q get-transit-gateway-route-table-propagations --transit-gateway-route-table-id "$RT_PROD" --query 'TransitGatewayRouteTablePropagations[].TransitGatewayAttachmentId' | sorted)
PROP_NP=$(q get-transit-gateway-route-table-propagations --transit-gateway-route-table-id "$RT_NONPROD" --query 'TransitGatewayRouteTablePropagations[].TransitGatewayAttachmentId' | sorted)
[ "$PROP_PROD" = "$WANT_PROD" ] && pass "only prod-core propagates into the prod table" || fail "prod propagations: $PROP_PROD"
[ "$PROP_NP" = "$WANT_NP" ] && pass "only non-prod VPCs propagate into the non-prod table" || fail "non-prod propagations: $PROP_NP"
echo "ALL NETWORK CHECKS PASSED (emulator: LocalStack, single account; traffic and actual route evaluation (which CIDRs a table really contains), cross-account share/attachment acceptance NOT covered)"
