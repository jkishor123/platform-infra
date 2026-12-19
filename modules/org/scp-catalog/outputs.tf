output "policies" {
  description = "name -> { description, content (JSON), scope } ; scope says where the policy finally attaches."
  value = {
    "guardrails-core"    = { description = "No root, no long-lived keys, audit services and CI identity protected", scope = "root", content = jsonencode(local.guardrails_core) }
    "region-restriction" = { description = "Only approved regions; global services exempt", scope = "root", content = jsonencode(local.region_restriction) }
    "security-floor"     = { description = "IMDSv2 required, no public S3 ACLs (same floor in prod and non-prod)", scope = "root", content = jsonencode(local.security_floor) }
    "prod-hardening"     = { description = "No key/backup destruction in prod", scope = "prod_ou", content = jsonencode(local.prod_hardening) }
    "nonprod-cost"       = { description = "Cost guardrails for non-prod", scope = "nonprod_ou", content = jsonencode(local.nonprod_cost) }
    "pci-cde"            = { description = "CDE isolation: no peering/TGW/VPN, no IGW, no public IPs", scope = "pci_accounts", content = jsonencode(local.pci_cde) }
  }
}
