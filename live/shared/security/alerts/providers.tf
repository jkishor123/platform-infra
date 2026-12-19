# IAM, Organizations and console sign-in events are delivered by CloudTrail to us-east-1 only: the "global" rules live there.
provider "aws" {
  region = "eu-central-1"
}

provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

provider "aws" {
  alias  = "eu_west_3"
  region = "eu-west-3"
}
