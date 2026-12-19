# ADR 0009: Uniform VPC design for prod and non-prod, joined by a shared Transit Gateway

- Status: accepted (direction given by the project owner, 2026-12-19); supersedes plan decisions D18 (single NAT in non-prod), D20 (no TGW) and the "PCI VPC has no internet path" rule from 3b.

## Decision (as instructed)
Every VPC, prod and non-prod alike: 3 AZs, three NAT gateways (one per AZ), an internet gateway, public/private/data tiers, S3 and DynamoDB gateway endpoints on every route table, optional interface endpoints, mandatory flow logs.
Every VPC attaches to one Transit Gateway owned by a new `shared-network` account and shared to the organization through AWS RAM. VPC-to-VPC traffic goes through the TGW (private), not the internet.
Each VPC has a route `10.0.0.0/8 -> TGW` in the public, private and data route tables (more specific than the default route, so the NAT/IGW paths are untouched). A dedicated /28 `tgw` subnet per AZ carries the attachment.

## Options considered for TGW routing
| Option | Security | Operability | Cost | Reversibility |
|---|---|---|---|---|
| A. One TGW route table, full mesh (default association + propagation) - **initial choice, superseded below by option B** | Every VPC can reach every other, prod included | Simplest: new VPCs just work, no two-pass applies | Lowest | High |
| B. Separate TGW route tables for prod and non-prod | Prod isolated from non-prod | Hub must associate each spoke attachment (two-pass apply, cross-account ids) | Same | High |

**Chosen: A** (matches "all VPCs communicate through the TGW"). **Consequence to accept explicitly:** a compromised sandbox VPC has a network path to `prod-core`. Compensating controls in this repo: the data tier of every VPC has a NACL that denies the rest of 10.0.0.0/8 in both directions (opt-in `data_tier_mesh_access`); TGW and VPC flow logs go to the archive; there is no baseline for workload security groups yet (default SG is empty), which remains the main barrier for the private tier. **B is the recommended hardening** and is a module extension, not a rewrite. Change my mind if a PCI assessor requires network segmentation between CDE and non-CDE (it normally does).

## Costs worth knowing
Per VPC: 3 NAT gateways + 3 EIPs, a TGW attachment (hourly + per-GB), and any interface endpoints (hourly per AZ). Four VPCs = 12 NATs. Sandbox and test are the first candidates to trim if cost matters.

## PCI notes
The `pci-cde` SCP denied internet gateways and TGW attachments. Both are needed by this design, so those two statements were removed from the SCP (it stays `off` until its stage is raised). Peering, VPN, Direct Connect and public-IP-at-launch denials remain. This is a security trade-off decided by the project owner; it is flagged for explicit confirmation and should be reviewed with the QSA before the CDE goes live.

## Not covered
Packet flow, route evaluation, cross-account RAM acceptance and TGW attachment acceptance cannot be tested locally (the emulators are single-account). Network Firewall / inspection remains deferred.

## Hardening added after independent review (2026-12-19)
- **Who may attach:** `auto_accept_shared_attachments` plus full-mesh propagation means any account that can attach a VPC could pull traffic for its CIDR (a rogue overlapping CIDR hijacks routes). `guardrails-core` now denies `ec2:CreateTransitGateway`, `CreateTransitGatewayVpcAttachment`, `AcceptTransitGatewayVpcAttachment` and TGW peering to everyone except the pipeline (`tf-apply`) and break-glass, so attached CIDRs always come from the reviewed registry. Not enforced until the SCP reaches its full stage. Share by OU or account ids instead of the whole org if you want a second layer.
- **Data tier:** NACL blocks the mesh by default (see above); public subnets still route 10/8 to the TGW (internet-facing hosts can reach the mesh: keep their security groups tight).
- **Hub protection:** `prevent_destroy` on the TGW and its RAM share; TGW flow logs to the archive.
- **Apply order (nothing enforces it, so follow it):** `live/_org` (creates shared-network, enables RAM org sharing) -> bootstrap `ci-roles` for shared-network, log-archive, security -> `live/shared/log-archive/archive` (with `member_account_ids`) -> `live/shared/network/tgw` -> update `network/shared-outputs.json` in a reviewed PR -> VPC stacks. A spoke planned before the hub is visible fails at plan time (TGW lookup).
- **10.0.0.0/8 summary:** also routes the reserved 10.64+ space and any future on-prem range placed inside 10/8; add such ranges to the registry and to `check_cidrs.py` before attaching them.

## Rough idle cost (list prices, eu-central-1, my estimate, not verified)
12 NAT gateways ~USD 455/month + 12 EIPs ~44; 24 interface endpoints x 3 AZ (72 endpoint-AZs) ~580; 4 TGW attachments ~145 + data processing per GB. **~USD 1,200/month before any traffic.**
Biggest lever: drop interface endpoints in sandbox/test (set `interface_endpoints = []`: workloads still reach AWS through the NATs), then single NAT in sandbox/test. Both reverse the "identical everywhere" rule, so they are your call.

## Update 2026-12-19: segmented by environment (owner decision: "use separate route tables per environment for the TGW")
The full mesh (option A) is **replaced**. The hub TGW now has no default association or propagation, and one route table per environment (`prod`, `non-prod`). After a spoke has attached, the hub account associates the attachment with, and propagates it into, **only its own environment's table**. A prod VPC therefore learns only prod CIDRs, and staging/test/sandbox learn only each other's. There is deliberately **no prod <-> non-prod route**; opening one is a reviewed change to the hub module (explicit propagation), not a default.
- The environment of an attachment comes from `network/cidr-registry.json` (single source of truth); the hub stack refuses an attachment whose VPC name is not registered. Nobody types an environment by hand.
- **Two-step apply:** the spoke VPC stack attaches (it reaches nothing yet, because nothing is associated); then `tgw_attachments` (name -> attachment id, from each spoke's `tgw_attachment_id` output) is put in `network/shared-outputs.json` in a reviewed PR and the hub stack is applied again. Until then a spoke is isolated by default, which is the safe failure mode.
- Every VPC still routes `10.0.0.0/8` to the TGW; the TGW now decides what is reachable. Data-tier NACLs still block other VPCs unless `data_tier_mesh_access`. Both layers remain on purpose (defence in depth).
- `pci-cde` SCP: unchanged from the earlier relaxation (IGW and TGW-attachment denials removed because the uniform design needs them); attaching to the TGW remains pipeline-only (`DenyTgwAttachmentExceptPipeline`). The QSA review is still needed.
- **Proven:** 12 mocked module tests (two mutations caught: propagation into the wrong table, default association re-enabled) and the LocalStack run (76 checks): hub options, two tables, and each table's associations and propagations match the environments exactly. **Not proven:** that routes actually do not leak between tables, packet flow, and cross-account attachment (`tgw-attach` acceptance and association from the hub account).
- **Residual risk:** the three non-prod VPCs still see each other (sandbox can reach staging). Split `non-prod` into more tables only if that matters; it is a one-line change in `route_table_environments` plus registry environments.
