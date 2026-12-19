terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # Phase 1: local state (emulator). Real use migrates to S3 in the tooling account (Phase 2 runbook).
}
