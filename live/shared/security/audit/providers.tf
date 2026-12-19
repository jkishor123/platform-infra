provider "aws" {
  region = "eu-central-1"
}

provider "aws" {
  alias  = "eu_west_3"
  region = "eu-west-3"
}
