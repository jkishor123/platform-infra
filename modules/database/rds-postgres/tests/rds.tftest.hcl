# Real provider in plan mode with dummy credentials: nothing here calls AWS.
provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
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

run "identifier_is_team_prefixed" {
  command = plan
  assert {
    condition     = aws_db_instance.this.identifier == "shop-storefront-orders-sandbox" && aws_db_instance.this.engine == "postgres"
    error_message = "identifier must be <team>-<service>-<name>-<env>"
  }
}

run "never_public_and_always_encrypted" {
  command = plan
  assert {
    condition     = aws_db_instance.this.publicly_accessible == false
    error_message = "the instance must never be publicly accessible"
  }
  assert {
    condition     = aws_db_instance.this.storage_encrypted == true
    error_message = "storage encryption must be on"
  }
  assert {
    condition     = aws_db_instance.this.performance_insights_enabled == true
    error_message = "Performance Insights stays on"
  }
}

run "cmk_reaches_storage_secret_and_insights" {
  command = plan
  variables {
    kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
  assert {
    condition     = aws_db_instance.this.kms_key_id == var.kms_key_arn && aws_db_instance.this.master_user_secret_kms_key_id == var.kms_key_arn && aws_db_instance.this.performance_insights_kms_key_id == var.kms_key_arn
    error_message = "one customer-managed key must protect storage, the master secret and Performance Insights"
  }
}

run "password_is_managed_by_rds_never_an_input" {
  command = plan
  assert {
    condition     = aws_db_instance.this.manage_master_user_password == true && aws_db_instance.this.password == null
    error_message = "the master password must be managed in Secrets Manager and never set by Terraform"
  }
  assert {
    condition     = aws_db_instance.this.iam_database_authentication_enabled == true
    error_message = "IAM database authentication must be on"
  }
}

run "backups_and_deletion_protection_by_default" {
  command = plan
  assert {
    condition     = aws_db_instance.this.backup_retention_period == 14 && aws_db_instance.this.deletion_protection == true && aws_db_instance.this.skip_final_snapshot == false
    error_message = "14 days of backups, deletion protection and a final snapshot are the defaults"
  }
  assert {
    condition     = aws_db_instance.this.copy_tags_to_snapshot == true && aws_db_instance.this.final_snapshot_identifier == "shop-storefront-orders-sandbox-final"
    error_message = "snapshots carry the tags; the final snapshot is named after the instance"
  }
}

run "sandbox_is_single_az_by_default" {
  command = plan
  assert {
    condition     = aws_db_instance.this.multi_az == false
    error_message = "non-production defaults to a single AZ"
  }
}

run "multi_az_can_be_chosen_outside_prod" {
  command = plan
  variables {
    multi_az = true
  }
  assert {
    condition     = aws_db_instance.this.multi_az == true
    error_message = "multi_az = true must reach the instance"
  }
}

run "prod_is_multi_az_by_default" {
  command = plan
  variables {
    environment = "prod"
  }
  assert {
    condition     = aws_db_instance.this.multi_az == true
    error_message = "prod defaults to Multi-AZ"
  }
}

run "prod_refuses_single_az" {
  command = plan
  variables {
    environment = "prod"
    multi_az    = false
  }
  expect_failures = [aws_db_instance.this]
}

run "prod_refuses_no_deletion_protection" {
  command = plan
  variables {
    environment         = "prod"
    deletion_protection = false
  }
  expect_failures = [aws_db_instance.this]
}

run "sandbox_may_drop_deletion_protection" {
  command = plan
  variables {
    deletion_protection = false
  }
  assert {
    condition     = aws_db_instance.this.deletion_protection == false && aws_db_instance.this.skip_final_snapshot == false
    error_message = "non-production may turn deletion protection off, but the final snapshot stays"
  }
}

run "pci_requires_a_customer_managed_key" {
  command = plan
  variables {
    data_classification = "pci"
    environment         = "prod"
  }
  expect_failures = [aws_db_instance.this]
}

run "pci_with_cmk_is_accepted" {
  command = plan
  variables {
    data_classification = "pci"
    environment         = "prod"
    kms_key_arn         = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
  assert {
    condition     = aws_db_instance.this.multi_az == true && aws_db_instance.this.deletion_protection == true
    error_message = "a compliant pci database plans cleanly"
  }
}

run "pci_refuses_single_az_even_outside_prod" {
  command = plan
  variables {
    data_classification = "pci"
    environment         = "staging"
    multi_az            = false
    kms_key_arn         = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
  expect_failures = [aws_db_instance.this]
}

run "pci_refuses_short_backup_retention" {
  command = plan
  variables {
    data_classification   = "pci"
    environment           = "prod"
    backup_retention_days = 7
    kms_key_arn           = "arn:aws:kms:eu-central-1:111111111111:key/1234abcd-12ab-34cd-56ef-1234567890ab"
  }
  expect_failures = [aws_db_instance.this]
}

run "backup_retention_bounds" {
  command = plan
  variables {
    backup_retention_days = 3
  }
  expect_failures = [var.backup_retention_days]
}

run "reserved_master_username_is_refused" {
  command = plan
  variables {
    master_username = "postgres"
  }
  expect_failures = [var.master_username]
}

run "alias_instead_of_key_arn_is_refused" {
  command = plan
  variables {
    kms_key_arn = "arn:aws:kms:eu-central-1:111111111111:alias/mine"
  }
  expect_failures = [var.kms_key_arn]
}

run "storage_bounds" {
  command = plan
  variables {
    allocated_storage_gb     = 100
    max_allocated_storage_gb = 50
  }
  expect_failures = [var.max_allocated_storage_gb]
}

run "single_subnet_is_refused" {
  command = plan
  variables {
    subnet_ids = ["subnet-0123456789abcdef0"]
  }
  expect_failures = [var.subnet_ids]
}

run "identifier_length_is_checked" {
  command = plan
  variables {
    team    = "aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    service = "aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    name    = "orders"
  }
  expect_failures = [aws_db_instance.this]
}

run "reserved_team_name_is_refused" {
  command = plan
  variables {
    team = "security"
  }
  expect_failures = [var.team]
}

# ---- network ----
run "ingress_only_from_named_security_groups" {
  command = plan
  variables {
    allowed_security_group_ids = ["sg-0123456789abcdef0", "sg-0123456789abcdef1"]
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.client) == 2
    error_message = "one ingress rule per allowed security group"
  }
  assert {
    condition     = alltrue([for r in aws_vpc_security_group_ingress_rule.client : r.from_port == 5432 && r.to_port == 5432 && r.ip_protocol == "tcp" && r.cidr_ipv4 == null && r.cidr_ipv6 == null])
    error_message = "ingress is TCP 5432 from a security group, never a CIDR"
  }
}

run "no_clients_means_no_rules" {
  command = plan
  variables {
    allowed_security_group_ids = []
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.client) == 0
    error_message = "with no allowed security groups nothing may connect"
  }
}

run "bad_security_group_id_is_refused" {
  command = plan
  variables {
    allowed_security_group_ids = ["0.0.0.0/0"]
  }
  expect_failures = [var.allowed_security_group_ids]
}

run "tls_is_forced_by_the_parameter_group" {
  command = plan
  assert {
    condition     = one([for p in aws_db_parameter_group.this.parameter : p.value if p.name == "rds.force_ssl"]) == "1"
    error_message = "rds.force_ssl must be 1"
  }
  assert {
    condition     = aws_db_parameter_group.this.family == "postgres16"
    error_message = "the family follows engine_major_version"
  }
}

run "family_follows_the_major_version" {
  command = plan
  variables {
    engine_major_version = "17"
  }
  assert {
    condition     = aws_db_parameter_group.this.family == "postgres17" && aws_db_instance.this.engine_version == "17"
    error_message = "the parameter group family and engine version must follow engine_major_version"
  }
}

run "exported_logs_have_bounded_retention" {
  command = plan
  assert {
    condition     = alltrue([for g in aws_cloudwatch_log_group.exported : g.retention_in_days == 365]) && length(aws_cloudwatch_log_group.exported) == 2
    error_message = "postgresql and upgrade log groups keep logs for 365 days by default"
  }
  assert {
    condition     = toset(aws_db_instance.this.enabled_cloudwatch_logs_exports) == toset(["postgresql", "upgrade"])
    error_message = "postgresql and upgrade logs must be exported"
  }
}

run "tags_cannot_be_overridden" {
  command = plan
  variables {
    tags = { team = "someone-else", cost-centre = "42" }
  }
  assert {
    condition     = aws_db_instance.this.tags["team"] == "shop" && aws_db_instance.this.tags["cost-centre"] == "42" && aws_db_instance.this.tags["managed-by"] == "terraform"
    error_message = "module tags win over caller tags; extra tags are kept"
  }
}

run "ssm_publication_can_be_switched_off" {
  command = plan
  variables {
    publish_to_ssm = false
  }
  assert {
    condition     = length(aws_ssm_parameter.this) == 0
    error_message = "no parameters when publish_to_ssm = false"
  }
}
