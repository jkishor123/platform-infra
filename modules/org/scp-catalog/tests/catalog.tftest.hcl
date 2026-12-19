run "all_scps_are_deny_only_and_fit_the_size_limit" {
  command = plan
  assert {
    condition     = alltrue([for n, p in output.policies : alltrue([for s in jsondecode(p.content).Statement : s.Effect == "Deny"])])
    error_message = "SCPs are deny-list only (ADR 0006)"
  }
  assert {
    condition     = alltrue([for n, p in output.policies : length(p.content) <= 5120])
    error_message = "an SCP exceeds the 5,120 byte limit"
  }
}

run "root_carries_at_most_three_custom_scps" {
  command = plan
  assert {
    condition     = length([for n, p in output.policies : n if p.scope == "root"]) <= 3
    error_message = "root: 3 custom + FullAWSAccess must stay within the 5-attachment limit with room for the canary stage"
  }
}

run "core_blocks_root_user_and_credentials" {
  command = plan
  assert {
    condition     = [for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyRootUser"][0].Condition.StringLike["aws:PrincipalArn"] == ["arn:aws:iam::*:root"]
    error_message = "root user must be denied everything"
  }
  assert {
    condition     = contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyLongLivedCredentials"][0].Action, "iam:CreateAccessKey") && !can([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyLongLivedCredentials"][0].Condition)
    error_message = "access keys denied for everyone, no exemption"
  }
}

run "ci_identity_protection_exempts_only_break_glass_never_the_pipeline" {
  command = plan
  assert {
    condition = [for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "ProtectCiIdentity"][0].Condition.ArnNotLike["aws:PrincipalArn"] == [
      "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*", "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_BreakGlass_*", "arn:aws:iam::*:role/OrganizationAccountAccessRole"
    ]
    error_message = "only break-glass/bootstrap may touch the CI identity"
  }
  assert {
    condition     = contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyChangingAccountProtections"][0].Condition.ArnNotLike["aws:PrincipalArn"], "arn:aws:iam::*:role/tf-apply")
    error_message = "the pipeline may configure account protections"
  }
}

run "region_restriction_uses_notaction_and_exact_regions" {
  command = plan
  assert {
    condition     = jsondecode(output.policies["region-restriction"].content).Statement[0].Condition.StringNotEquals["aws:RequestedRegion"] == ["eu-central-1", "eu-west-3"] && length(jsondecode(output.policies["region-restriction"].content).Statement[0].Condition.ArnNotLike["aws:PrincipalArn"]) == 3 && contains(jsondecode(output.policies["region-restriction"].content).Statement[0].NotAction, "iam:*")
    error_message = "exactly the two EU regions, global services exempt"
  }
}

run "pci_cde_keeps_peering_vpn_and_public_ip_denials_but_allows_igw_and_tgw_per_adr_0009" {
  command = plan
  assert {
    condition     = alltrue([for a in ["ec2:CreateVpcPeeringConnection", "ec2:CreateVpnConnection", "directconnect:CreatePrivateVirtualInterface"] : contains([for s in jsondecode(output.policies["pci-cde"].content).Statement : s if s.Sid == "DenyCrossAccountNetworkLinks"][0].Action, a)])
    error_message = "peering, VPN and Direct Connect stay denied in PCI accounts"
  }
  assert {
    condition     = !strcontains(output.policies["pci-cde"].content, "InternetGateway") && !strcontains(output.policies["pci-cde"].content, "TransitGateway")
    error_message = "ADR 0009: IGW and TGW attachment are intentionally NOT denied any more"
  }
  assert {
    condition     = length([for s in jsondecode(output.policies["pci-cde"].content).Statement : s if s.Sid == "DenyPublicIpAtLaunch"]) == 1
    error_message = "no public IPs at instance launch"
  }
}

run "rejects_bare_wildcard_break_glass" {
  command = plan
  variables {
    break_glass_principal_arns = ["*"]
  }
  expect_failures = [var.break_glass_principal_arns]
}

run "rejects_empty_regions" {
  command = plan
  variables {
    allowed_regions = []
  }
  expect_failures = [var.allowed_regions]
}

run "only_the_pipeline_and_break_glass_may_attach_to_the_tgw_mesh" {
  command = plan
  assert {
    condition     = contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyTgwAttachmentExceptPipeline"][0].Action, "ec2:CreateTransitGatewayVpcAttachment") && contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyTgwAttachmentExceptPipeline"][0].Action, "ec2:AcceptTransitGatewayVpcAttachment")
    error_message = "create and accept of TGW attachments must be pipeline-only"
  }
  assert {
    condition     = contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyTgwAttachmentExceptPipeline"][0].Condition.ArnNotLike["aws:PrincipalArn"], "arn:aws:iam::*:role/tf-apply")
    error_message = "the pipeline role is the exemption"
  }
  assert {
    condition     = alltrue([for n, p in output.policies : length(p.content) <= 5120])
    error_message = "guardrails-core must still fit the SCP size limit"
  }
}

run "the_exempted_break_glass_identities_cannot_be_created_or_edited_except_by_the_bootstrap_role" {
  command = plan
  assert {
    condition     = [for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "ProtectBreakGlassIdentity"][0].Condition.ArnNotLike["aws:PrincipalArn"] == ["arn:aws:iam::*:role/OrganizationAccountAccessRole"]
    error_message = "only the bootstrap role may touch the exempted identities (a break-glass session must not be able to rewrite its own exemption)"
  }
  assert {
    condition     = contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "ProtectBreakGlassIdentity"][0].Action, "iam:CreateRole") && contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "ProtectBreakGlassIdentity"][0].Action, "iam:Update*")
    error_message = "creating a look-alike role and rewriting the trust policy must both be denied"
  }
}

run "governance_retention_bypass_is_break_glass_only" {
  command = plan
  assert {
    condition     = contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyGovernanceBypassExceptBreakGlass"][0].Action, "s3:BypassGovernanceRetention") && !contains([for s in jsondecode(output.policies["guardrails-core"].content).Statement : s if s.Sid == "DenyGovernanceBypassExceptBreakGlass"][0].Condition.ArnNotLike["aws:PrincipalArn"], "arn:aws:iam::*:role/tf-apply")
    error_message = "the pipeline must NOT be able to bypass Object Lock governance"
  }
}

run "region_exemption_is_empty_by_default_and_only_accepts_exact_roles" {
  command = plan
  assert {
    condition     = length(jsondecode(output.policies["region-restriction"].content).Statement[0].Condition.ArnNotLike["aws:PrincipalArn"]) == 3
    error_message = "no extra exemption unless asked"
  }
}

run "region_exemption_adds_exactly_the_named_role" {
  command = plan
  variables {
    region_exempt_principal_arns = ["arn:aws:iam::333333333333:role/tf-apply"]
  }
  assert {
    condition     = contains(jsondecode(output.policies["region-restriction"].content).Statement[0].Condition.ArnNotLike["aws:PrincipalArn"], "arn:aws:iam::333333333333:role/tf-apply") && length(jsondecode(output.policies["region-restriction"].content).Statement[0].Condition.ArnNotLike["aws:PrincipalArn"]) == 4
    error_message = "the named role, and nothing broader"
  }
}

run "region_exemption_rejects_wildcards" {
  command = plan
  variables {
    region_exempt_principal_arns = ["arn:aws:iam::*:role/tf-apply"]
  }
  expect_failures = [var.region_exempt_principal_arns]
}
