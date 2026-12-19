terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # Bootstrap: first applied with LOCAL state, then `terraform init -migrate-state` into the org bucket this stack creates
  # (docs/runbooks/bootstrap.md). A backend block is added at that step.
}
