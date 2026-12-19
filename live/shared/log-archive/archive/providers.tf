provider "aws" {
  region = "eu-central-1"
}

# Backup region for the evidence replica (ADR 0011).
provider "aws" {
  alias  = "replica"
  region = "eu-west-3"
}
