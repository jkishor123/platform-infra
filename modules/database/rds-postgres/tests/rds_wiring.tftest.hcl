# Mocked provider, apply mode: computed values (endpoint, ARNs, the managed secret) exist, so what is published can be compared with the resources.
mock_provider "aws" {}

override_resource {
  target = aws_db_instance.this
  values = {
    address     = "shop-storefront-orders-sandbox.abcdefghijkl.eu-central-1.rds.amazonaws.com"
    port        = 5432
    arn         = "arn:aws:rds:eu-central-1:111111111111:db:shop-storefront-orders-sandbox"
    resource_id = "db-ABCDEFGHIJKLMNOP"
    master_user_secret = [{
      kms_key_id    = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
      secret_arn    = "arn:aws:secretsmanager:eu-central-1:111111111111:secret:rds!db-abc-AbCdEf"
      secret_status = "active"
    }]
  }
}

variables {
  team                       = "shop"
  service                    = "storefront"
  environment                = "sandbox"
  owner                      = "shop-team"
  name                       = "orders"
  vpc_id                     = "vpc-0123456789abcdef0"
  subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  allowed_security_group_ids = ["sg-0123456789abcdef0"]
}

run "published_values_match_the_resources" {
  command = apply
  assert {
    condition     = aws_ssm_parameter.this["endpoint"].value == aws_db_instance.this.address && aws_ssm_parameter.this["instance_arn"].value == aws_db_instance.this.arn && aws_ssm_parameter.this["port"].value == "5432" && aws_ssm_parameter.this["db_name"].value == "app"
    error_message = "each SSM parameter must carry the matching attribute"
  }
  assert {
    condition     = aws_ssm_parameter.this["master_secret_arn"].value == aws_db_instance.this.master_user_secret[0].secret_arn
    error_message = "the master secret ARN (not its value) must be published"
  }
}

run "parameter_names_follow_the_convention" {
  command = apply
  assert {
    condition     = join(",", output.ssm_parameter_names) == "/shop/storefront/sandbox/orders/db_name,/shop/storefront/sandbox/orders/endpoint,/shop/storefront/sandbox/orders/instance_arn,/shop/storefront/sandbox/orders/master_secret_arn,/shop/storefront/sandbox/orders/port"
    error_message = "parameters must be /<team>/<service>/<env>/<name>/<attribute>"
  }
  assert {
    condition     = alltrue([for p in aws_ssm_parameter.this : p.type == "String"])
    error_message = "identifiers only: type String, never SecureString secrets"
  }
}

run "no_password_anywhere_in_the_published_set" {
  command = apply
  assert {
    condition     = !contains(keys(aws_ssm_parameter.this), "password") && !contains(keys(aws_ssm_parameter.this), "master_password")
    error_message = "the module must never publish a password"
  }
  assert {
    condition     = output.master_secret_arn == aws_db_instance.this.master_user_secret[0].secret_arn
    error_message = "the output is the secret's ARN"
  }
}
