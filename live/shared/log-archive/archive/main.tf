data "aws_caller_identity" "this" {}

module "archive" {
  source = "../../../../modules/audit/log-archive"
  providers = {
    aws         = aws
    aws.replica = aws.replica
  }

  bucket_name            = coalesce(var.bucket_name, "ztask-audit-archive-${data.aws_caller_identity.this.account_id}")
  organization_id        = var.organization_id
  management_account_id  = var.management_account_id
  trail_owner_account_id = var.security_account_id
  retention_days         = var.retention_days
  member_account_ids     = var.member_account_ids
  reader_role_arns       = var.reader_role_arns
  alarm_actions          = var.alarm_actions
  access_logging_enabled = var.access_logging_enabled
}
