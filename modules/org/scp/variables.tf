variable "policies" {
  description = "SCPs to create and where to attach them. targets is label -> id (root/OU/account); labels must be static because ids of resources created in the same apply are unknown at plan time. An empty map creates the policy without attaching it."
  type = map(object({
    description = string
    content     = string
    targets     = map(string)
  }))

  validation {
    condition     = alltrue([for n, p in var.policies : length(p.content) <= 5120])
    error_message = "An SCP document must be at most 5,120 characters."
  }

  validation {
    condition     = alltrue([for n, p in var.policies : alltrue([for s in jsondecode(p.content).Statement : s.Effect == "Deny"])])
    error_message = "Only Deny statements are allowed: this platform uses deny-list SCPs on top of FullAWSAccess (ADR 0006)."
  }

  validation {
    condition = alltrue([for n, p in var.policies : alltrue([
      for t in values(p.targets) : can(regex("^(r-[0-9a-z]{4,32}|ou-[0-9a-z]{4,32}-[0-9a-z]{8,32}|[0-9]{12})$", t))
    ])])
    error_message = "Targets must be a root id (r-...), OU id (ou-...) or 12-digit account id."
  }

  validation {
    condition = alltrue([
      for t in distinct(flatten([for p in values(var.policies) : values(p.targets)])) :
      length([for p in values(var.policies) : p if contains(values(p.targets), t)]) <= 4
    ])
    error_message = "AWS allows 5 SCPs per target and FullAWSAccess counts as one: at most 4 custom SCPs per target. Promote policies to 'full' before canarying more."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}
