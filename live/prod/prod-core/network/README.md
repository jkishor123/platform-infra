# live/prod/prod-core/network

VPC `prod-core` (CIDR from `network/cidr-registry.json`): 3 AZs, public/private/data/tgw tiers, an internet gateway, **one NAT gateway per AZ**,
S3/DynamoDB gateway endpoints on every route table, interface endpoints (logs, kms, sts, ssm*), flow logs to the audit archive.
Attached to the shared Transit Gateway; `10.0.0.0/8` routes to it from every tier, so VPC-to-VPC traffic stays private (ADR 0009).
Identical to every other VPC by design (prod and non-prod). PCI scope: see ADR 0009 for the accepted trade-off (IGW + TGW mesh) and tighten gateway_endpoint_policy before the CDE goes live.

Before the first apply: the hub (`live/shared/network/tgw`) is applied and shared; this account is in the archive's `member_account_ids`
(flow-log delivery); the backend block is added at the bootstrap step (docs/runbooks/bootstrap.md).
