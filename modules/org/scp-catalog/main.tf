# Deny-only SCPs (ADR 0006). The default FullAWSAccess stays attached; these only take away.
locals {
  not_break_glass       = { ArnNotLike = { "aws:PrincipalArn" = var.break_glass_principal_arns } }
  not_break_glass_or_ci = { ArnNotLike = { "aws:PrincipalArn" = concat(var.break_glass_principal_arns, var.ci_apply_principal_arns) } }

  break_glass_identity_arns = [
    "arn:aws:iam::*:role/OrganizationAccountAccessRole",
    "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_BreakGlass_*",
    "arn:aws:iam::*:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_BreakGlass_*",
  ]

  ci_identity_arns = [
    "arn:aws:iam::*:role/tf-plan",
    "arn:aws:iam::*:role/tf-apply",
    "arn:aws:iam::*:policy/tf-apply-boundary",
    "arn:aws:iam::*:oidc-provider/token.actions.githubusercontent.com",
  ]

  guardrails_core = {
    Version = "2012-10-17"
    Statement = [
      { Sid = "DenyLeaveOrganization", Effect = "Deny", Action = "organizations:LeaveOrganization", Resource = "*" },
      { Sid = "DenyRootUser", Effect = "Deny", Action = "*", Resource = "*", Condition = { StringLike = { "aws:PrincipalArn" = ["arn:aws:iam::*:root"] } } },
      { Sid = "DenyLongLivedCredentials", Effect = "Deny", Resource = "*", Action = ["iam:CreateUser", "iam:CreateAccessKey", "iam:CreateLoginProfile", "iam:UpdateLoginProfile"] },
      { Sid = "DenyDisablingAuditServices", Effect = "Deny", Resource = "*", Condition = local.not_break_glass,
        Action = ["cloudtrail:StopLogging", "cloudtrail:DeleteTrail", "config:StopConfigurationRecorder", "config:DeleteConfigurationRecorder", "config:DeleteDeliveryChannel",
      "guardduty:DeleteDetector", "guardduty:DisassociateFromAdministratorAccount", "guardduty:DisassociateFromMasterAccount", "securityhub:DisableSecurityHub", "securityhub:DisassociateFromAdministratorAccount", "access-analyzer:DeleteAnalyzer"] },
      # The pipeline maintains the org trail (KMS key, bucket, selectors), so UpdateTrail is exempt for it; stopping/deleting is not.
      { Sid = "DenyTrailChangesExceptPipeline", Effect = "Deny", Resource = "*", Condition = local.not_break_glass_or_ci, Action = ["cloudtrail:UpdateTrail", "cloudtrail:PutEventSelectors"] },
      # ADR 0009: with auto-accepted attachments, ANY account that can attach a VPC could pull traffic for its CIDR into the hub.
      # Only the pipeline (whose CIDRs come from the reviewed registry) may create a TGW or attach to one.
      { Sid = "DenyTgwAttachmentExceptPipeline", Effect = "Deny", Resource = "*", Condition = local.not_break_glass_or_ci,
      Action = ["ec2:CreateTransitGateway", "ec2:CreateTransitGatewayVpcAttachment", "ec2:AcceptTransitGatewayVpcAttachment", "ec2:CreateTransitGatewayPeeringAttachment"] },
      # ADR 0008: root sessions can bypass resource policies, so only break-glass admins and the pipeline may start one.
      { Sid = "DenyAssumeRootExceptBreakGlass", Effect = "Deny", Action = ["sts:AssumeRoot"], Resource = "*", Condition = local.not_break_glass_or_ci },
      { Sid = "DenyChangingAccountProtections", Effect = "Deny", Resource = "*", Condition = local.not_break_glass_or_ci,
      Action = ["s3:PutAccountPublicAccessBlock", "ec2:DisableEbsEncryptionByDefault"] },
      # No exemption for the pipeline: it must never edit its own identity (ADR 0004/0006).
      # The exemption above is only as strong as the identities it names: nobody (except the bootstrap role itself) may create, edit or retag them,
      # otherwise any admin could make a role with that name or rewrite its trust policy and walk out of every deny.
      # Governance-mode Object Lock is only as strong as who may bypass it (3e review): break-glass only, not even the pipeline.
      { Sid = "DenyGovernanceBypassExceptBreakGlass", Effect = "Deny", Action = ["s3:BypassGovernanceRetention"], Resource = "*", Condition = local.not_break_glass },
      { Sid       = "ProtectBreakGlassIdentity", Effect = "Deny", Resource = local.break_glass_identity_arns,
        Condition = { ArnNotLike = { "aws:PrincipalArn" = ["arn:aws:iam::*:role/OrganizationAccountAccessRole"] } },
      Action = ["iam:CreateRole", "iam:Delete*", "iam:Update*", "iam:Put*", "iam:Attach*", "iam:Detach*", "iam:Tag*", "iam:Untag*"] },
      { Sid = "ProtectCiIdentity", Effect = "Deny", Resource = local.ci_identity_arns, Condition = local.not_break_glass,
      Action = ["iam:Delete*", "iam:Update*", "iam:Put*", "iam:Attach*", "iam:Detach*", "iam:CreatePolicyVersion", "iam:SetDefaultPolicyVersion", "iam:Tag*", "iam:Untag*", "iam:AddClientIDToOpenIDConnectProvider", "iam:RemoveClientIDFromOpenIDConnectProvider"] },
    ]
  }

  region_restriction = {
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyOutsideAllowedRegions"
      Effect    = "Deny"
      NotAction = var.global_service_actions
      Resource  = "*"
      Condition = { StringNotEquals = { "aws:RequestedRegion" = var.allowed_regions }, ArnNotLike = { "aws:PrincipalArn" = concat(var.break_glass_principal_arns, var.region_exempt_principal_arns) } }
    }]
  }

  security_floor = {
    Version = "2012-10-17"
    Statement = [
      { Sid = "RequireImdsV2", Effect = "Deny", Action = "ec2:RunInstances", Resource = "arn:aws:ec2:*:*:instance/*", Condition = { StringNotEquals = { "ec2:MetadataHttpTokens" = "required" } } },
      { Sid = "DenyPublicS3Acls", Effect = "Deny", Resource = "*", Action = ["s3:PutBucketAcl", "s3:PutObjectAcl", "s3:PutObjectVersionAcl"],
      Condition = { StringEquals = { "s3:x-amz-acl" = ["public-read", "public-read-write", "authenticated-read"] } } },
    ]
  }

  prod_hardening = {
    Version = "2012-10-17"
    Statement = [{
      Sid    = "DenyKeyAndBackupDestruction", Effect = "Deny", Resource = "*", Condition = local.not_break_glass,
      Action = ["kms:ScheduleKeyDeletion", "kms:DisableKey", "backup:DeleteBackupVault", "backup:DeleteRecoveryPoint"]
    }]
  }

  nonprod_cost = {
    Version = "2012-10-17"
    Statement = [
      { Sid = "DenyCostlyInstanceTypes", Effect = "Deny", Action = "ec2:RunInstances", Resource = "arn:aws:ec2:*:*:instance/*", Condition = { StringNotLike = { "ec2:InstanceType" = var.nonprod_allowed_instance_types } } },
      { Sid = "DenyCommitments", Effect = "Deny", Resource = "*", Condition = local.not_break_glass,
      Action = ["ec2:PurchaseReservedInstancesOffering", "rds:PurchaseReservedDBInstancesOffering", "savingsplans:CreateSavingsPlan", "shield:CreateSubscription", "directconnect:CreateConnection"] },
    ]
  }

  pci_cde = {
    Version = "2012-10-17"
    Statement = [
      { Sid = "DenyCrossAccountNetworkLinks", Effect = "Deny", Resource = "*", Condition = local.not_break_glass,
      Action = ["ec2:CreateVpcPeeringConnection", "ec2:AcceptVpcPeeringConnection", "ec2:CreateVpnConnection", "ec2:CreateVpnGateway", "directconnect:CreatePrivateVirtualInterface"] },
      # ADR 0009: internet gateways and Transit Gateway attachments are now allowed in PCI accounts (uniform networking). Peering, VPN and Direct Connect stay denied.
      { Sid = "DenyPublicIpAtLaunch", Effect = "Deny", Action = "ec2:RunInstances", Resource = "arn:aws:ec2:*:*:network-interface/*", Condition = { Bool = { "ec2:AssociatePublicIpAddress" = "true" } } },
    ]
  }
}
