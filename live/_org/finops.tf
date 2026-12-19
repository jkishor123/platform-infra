# Cost controls (ADR 0010). Runs in the management account: budgets filter by linked account, the anomaly monitor and the tag policy are org-level.
variable "budgets_usd" {
  description = "Monthly budget per account name in USD (see accounts.auto.tfvars). Accounts without an entry get no budget."
  type        = map(number)
  default     = {}
  validation {
    condition     = alltrue([for k in keys(var.budgets_usd) : contains(keys(var.accounts), k)])
    error_message = "budgets_usd has a key that is not an account in `accounts`."
  }
}

variable "budget_alert_emails" {
  description = "Recipients for budget and anomaly alerts. Use a monitored shared mailbox."
  type        = list(string)
  default     = ["finops@ztask.com"]
}

variable "finops_ce_enabled" {
  description = "Cost Explorer features (anomaly monitor, cost-allocation tags). Keep true. False only for emulators that lack the API."
  type        = bool
  default     = true
}

variable "finops_budgets_enabled" {
  description = "Create the per-account budgets. Keep true. False only for emulators whose Budgets API is incomplete."
  type        = bool
  default     = true
}

variable "cost_allocation_tag_keys" {
  description = "Tag keys to activate for cost allocation. Set after the keys exist on some resource (AWS rejects unknown keys), e.g. [\"owner\",\"cost-center\",\"env\",\"pci-scope\"]."
  type        = list(string)
  default     = []
}

variable "tag_policy_enabled" {
  description = "Create the report-only tag policy (flags non-compliant tags, blocks nothing). Requires TAG_POLICY in enabled_policy_types."
  type        = bool
  default     = true
}

resource "terraform_data" "tag_policy_prerequisite" {
  lifecycle {
    precondition {
      condition     = !var.tag_policy_enabled || contains(var.enabled_policy_types, "TAG_POLICY")
      error_message = "tag_policy_enabled needs TAG_POLICY in enabled_policy_types."
    }
  }
}

module "finops" {
  source       = "../../modules/finops/cost-controls"
  alert_emails = var.budget_alert_emails

  budget_owner_account_id = aws_organizations_organization.this.master_account_id

  budgets = { for k, usd in var.budgets_usd : k => { account_id = module.account[k].id, limit_usd = usd } if var.finops_budgets_enabled }

  anomaly_monitor_enabled  = var.finops_ce_enabled
  cost_allocation_tag_keys = var.finops_ce_enabled ? var.cost_allocation_tag_keys : []

  depends_on = [terraform_data.tag_policy_prerequisite]

  tag_policy = {
    enabled = var.tag_policy_enabled
    root_id = aws_organizations_organization.this.roots[0].id
  }
}

check "finops_is_fully_on" {
  assert {
    condition     = var.finops_ce_enabled && var.finops_budgets_enabled && length(var.cost_allocation_tag_keys) > 0 && var.tag_policy_enabled
    error_message = "FinOps is not fully on: Cost Explorer features off, budgets off, no cost-allocation tag keys activated, or the tag policy is off. Expected during bootstrap/emulator runs; resolve before relying on cost reporting."
  }
}
