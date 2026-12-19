# Primary region for all state (ADR-0005); backup region is eu-west-3 (Paris).
provider "aws" {
  region = "eu-central-1"
}

provider "aws" {
  alias  = "replica"
  region = "eu-west-3"
}
