locals {
  all_zone_buckets = flatten([for z in values(var.zones) : [z.bucket_arn, "${z.bucket_arn}/*", z.replica_bucket_arn, "${z.replica_bucket_arn}/*"]])
  all_zone_keys    = flatten([for z in values(var.zones) : [z.kms_key_arn, z.replica_kms_key_arn]])
}

# The tooling account holds ALL state. Its pipeline identity may use only its own prefix in the org (control-plane) zone
# and may never change state buckets/keys (those stacks are applied by a human: see ci.json "apply": "manual").
module "ci" {
  source = "../../../../modules/iam/github-oidc"

  github_org             = var.github_org
  github_repo            = var.github_repo
  allow_placeholder_repo = var.allow_placeholder_repo
  apply_environment      = "tooling"

  state_bucket_arn  = var.zones["org"].bucket_arn
  state_kms_key_arn = var.zones["org"].kms_key_arn
  state_key_prefix  = "accounts/${var.tooling_account_id}/"

  protected_state_arns = concat(local.all_zone_buckets, local.all_zone_keys)
  denied_state_object_arns = [
    "${var.zones["nonprod"].bucket_arn}/*",
    "${var.zones["prod"].bucket_arn}/*",
    "${var.zones["org"].bucket_arn}/accounts/${var.management_account_id}/*",
  ]
  tags = { "managed-by" = "terraform" }
}
