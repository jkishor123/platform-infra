# Organizations is a global service homed in us-east-1. Credentials come from the environment (OIDC role in CI).
provider "aws" {
  region = "us-east-1"
}

# GuardDuty and Security Hub are REGIONAL: the delegated administrator must be designated in every region where the
# security account runs them (and nowhere else: the region SCP forbids us-east-1 for members).
provider "aws" {
  alias  = "eu_central_1"
  region = "eu-central-1"
}

provider "aws" {
  alias  = "eu_west_3"
  region = "eu-west-3"
}
