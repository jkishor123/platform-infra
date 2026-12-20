# PLATFORM-OWNED FILE. Do not edit by hand; changes need platform and security review (CODEOWNERS).
# scripts/check_team_stacks.py verifies this file against scripts/templates/team-platform.tf.tmpl: only region, team and owner
# may differ, and they must match ci.json, the folder name and each other. Teams own every other file in this stack.
terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

provider "aws" {
  region = "eu-central-1"

  default_tags {
    tags = {
      team         = "payments"
      owner        = "payments-team"
      "managed-by" = "terraform"
    }
  }
}
