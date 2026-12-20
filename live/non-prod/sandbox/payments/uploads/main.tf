module "bucket" {
  #checkov:skip=CKV_TF_1:Pinned to a release tag of our own catalog repository (ADR 0012), not a commit hash; tag protection and the release workflow come in checkpoint 2
  source = "git::https://github.com/jkishor123/platform-infra.git//modules/storage/s3-bucket?ref=storage-s3-bucket-v1.0.0"

  team        = "payments"
  service     = "checkout"
  environment = "sandbox"
  owner       = "payments-team"
  name        = "uploads"
}
