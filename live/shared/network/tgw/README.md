# live/shared/network/tgw

The hub Transit Gateway, in the **shared-network** account, shared to the whole organization through AWS RAM (ADR 0009).
Applied by a human (`"apply": "manual"`): a change here touches every VPC, and the TGW and its share have `prevent_destroy`.
Values come from `network/shared-outputs.json` (placeholders until the producing stacks are applied; update in a reviewed PR).

Order: see ADR 0009 "Apply order". In short: `live/_org` -> ci-roles bootstrap for shared-network -> log-archive stack -> this stack -> VPC stacks.
Segmented routing (ADR 0009 update): one route table per environment (prod, non-prod); a VPC reaches only its own environment. The hub associates each attachment AFTER the spoke has attached: put `tgw_attachments` (name -> attachment id) in `network/shared-outputs.json` and re-apply. Data-tier NACLs still block other VPCs unless `data_tier_mesh_access`.
Only the pipeline can attach VPCs (SCP `DenyTgwAttachmentExceptPipeline`, once its stage is `full`).
