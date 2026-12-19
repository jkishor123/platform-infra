# One block per account. Changes here are CODEOWNERS-reviewed. Keys are immutable account names.
# Emails are placeholders: use a monitored shared alias per account.
accounts = {
  prod-core = {
    email       = "aws+prod-core@ztask.com"
    environment = "prod"
    owner       = "platform"
    cost_center = "cc-platform"
    pci_scope   = true
  }
  staging = {
    email       = "aws+staging@ztask.com"
    environment = "staging"
    owner       = "platform"
    cost_center = "cc-platform"
  }
  sandbox = {
    email       = "aws+sandbox@ztask.com"
    environment = "sandbox"
    owner       = "platform"
    cost_center = "cc-platform"
  }
  test = {
    email       = "aws+test@ztask.com"
    environment = "test"
    owner       = "platform"
    cost_center = "cc-platform"
  }
  shared-tooling = {
    email       = "aws+shared-tooling@ztask.com"
    environment = "shared"
    owner       = "platform"
    cost_center = "cc-platform"
  }
  shared-log-archive = {
    email       = "aws+shared-log-archive@ztask.com"
    environment = "shared"
    owner       = "security"
    cost_center = "cc-platform"
  }
  shared-security = {
    email       = "aws+shared-security@ztask.com"
    environment = "shared"
    owner       = "security"
    cost_center = "cc-platform"
  }
  shared-network = {
    email       = "aws+shared-network@ztask.com"
    environment = "shared"
    owner       = "platform"
    cost_center = "cc-platform"
  }
}

# Monthly budget per account in USD. PLACEHOLDERS: set from the first month's real spend. Alerts at 80% / 100% (actual) and 100% (forecast).
budgets_usd = {
  prod-core          = 3000
  staging            = 1000
  test               = 500
  sandbox            = 300
  shared-tooling     = 200
  shared-log-archive = 500
  shared-security    = 500
  shared-network     = 400
}
