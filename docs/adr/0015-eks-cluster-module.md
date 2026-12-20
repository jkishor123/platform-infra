# ADR 0015: EKS cluster module: our own small module, platform-provided, private by default

- Status: accepted (owner decision on scope, 2026-12-20: "an `eks` cluster module" in the roadmap; design by the platform builder, checkpoint 2)
- Date: 2026-12-20

## Context
The case has EKS plus older self-managed clusters, a PCI part, and teams that deploy through GitOps (Part 2). The roadmap asks for an `eks/cluster` catalog-style module with managed node groups, add-ons, access entries, envelope encryption, encrypted control-plane logs, IMDSv2 and a private-endpoint-only option for PCI.
Constraints: no real AWS (owner decision), so the module is proven by mocked `terraform test`, static checks and, for cluster plus node group only, Moto (LocalStack does not include EKS on our licence, Moto has no add-ons, access entries or Pod Identity: `docs/spike/SUMMARY.md`). The pipeline may create IAM roles only under the workload path with the permissions boundary (ADR 0004). Teams never create clusters: a cluster is shared infrastructure with a blast radius of every team on it.

## Options considered
| Option | Security | Governance / PCI | Resiliency | Scalability | Cost | Operability / dev friction | Reversibility |
|---|---|---|---|---|---|---|---|
| A. Own small module (this ADR): one cluster, managed node groups, managed add-ons, access entries | Every default is ours and mutation-tested (private API, CMK secrets and logs, IMDSv2 hop 1, no creator-admin) | Reviewable in one file set; pci rules are preconditions | Add-on and node ordering encoded; unproven on real EKS | One module, many clusters (per env, per PCI scope) | One CMK pair per cluster (about 2 USD/month) plus the cluster itself | We maintain it and must follow EKS changes; developers never touch it (platform-provided) | High: swap the source for B or C per stack |
| B. Community module (`terraform-aws-modules/eks`) | Broad and well used, but hundreds of inputs; secure settings are possible, not the default; supply-chain surface of a large dependency | Hard to show an assessor which of 300 inputs matter; upgrades of the module change many resources | Mature ordering logic, battle-tested on real clusters | Very good | Same | Fast start; a big input surface to constrain, and a registry/network dependency at `init` | High |
| C. EKS Auto Mode | Less to harden (AWS runs nodes, CNI, CoreDNS) | AWS-managed data plane; fewer knobs for a QSA to inspect; node behaviour and access to the host are AWS's choice | AWS operates nodes (good), fewer ways to pin versions | Good | Per-node management fee on top of EC2 | Least operating work, least control; GitOps charts and Pod Identity behave the same | Medium: moving off Auto Mode means recreating node capacity |
| D. Do less: `eksctl` or the console once | Whatever the person chose that day | No audit trail in the pipeline (violates "every account and resource through Terraform") | Unreproducible | None | Free | Fast the first time, never again | Low |

## Decision
**A: an own, small, opinionated module**, **platform-provided**: it is *not* in the team catalog of `scripts/check_team_stacks.py`, so a team stack cannot instantiate it (a test asserts that). Reasons: the security defaults are the product and must be visible and tested in one place (B hides them in a large interface); Auto Mode (C) reduces the operating burden but removes inspectable controls we want for the PCI cluster, and can be adopted later by a new module version without changing callers; D contradicts requirement 3. B is the fallback if keeping up with EKS changes outgrows the platform team.

Choices inside A (each is a test or a precondition):
| Choice | Why | Alternative rejected |
|---|---|---|
| API server **private-endpoint-only by default**; a public endpoint needs explicit non-world CIDRs; `pci` forbids it | The Kubernetes API is the most valuable network target; our network is uniform with a Transit Gateway so humans and CI reach it privately | Public with an allow-list: a leaked credential from anywhere on that list works. Cost of private: CI and kubectl need a network path (documented, not solved here) |
| **Access entries only** (`authentication_mode = API`); `bootstrap_cluster_creator_admin_permissions = false` | Who may do what is data in Terraform, reviewable, and not a ConfigMap anyone with cluster-admin can edit; the pipeline role gets no hidden cluster-admin | `API_AND_CONFIG_MAP`: two sources of truth |
| **Envelope encryption of Secrets with a customer-managed key**, created by default (rotation on); the cluster role may use it, not administer it | Required evidence for cardholder-data clusters and cheap | AWS-owned key: cannot be audited or disabled by us |
| **All five log types** into a log group we create, encrypted with a CMK whose policy names this one log group, kept at least 365 days | Audit logs are the PCI evidence of who did what in the cluster | EKS-created log group: unencrypted, never expires |
| **Managed node groups with our launch template**: IMDSv2 required, hop limit 1, encrypted gp3 root volume, detailed monitoring, no SSH key | Pods must not reach the node role (hop limit); no remote access removes a lateral-movement path | Default node group without a template: IMDSv1 allowed, default volume |
| **Managed add-ons** (`vpc-cni`, `kube-proxy`, `coredns`, `eks-pod-identity-agent`) with `bootstrap_self_managed_addons = false` | Patched by EKS, visible in Terraform; nothing unmanaged on the nodes | Self-managed add-ons: we would own their CVEs |
| **EKS Pod Identity** for workload roles, no IRSA/OIDC provider | No OIDC provider to trust or secure; roles come from `iam/service-role` with the boundary; the Terraform stays small | IRSA: an OIDC provider per cluster and trust conditions to get right |
| Cluster and node **roles created in the module with the required permissions boundary under `/workload/eks/`** | The pipeline can create roles only that way (ADR 0004); the module cannot be used to escape it | Roles passed in: moves the risk to every caller |
| `prod`/`pci`: deletion protection required, at least two nodes per node group; `pci`: CMKs for secrets, logs and disks | Cheap rules that match the failure modes (a one-node group is an outage; a deleted cluster is a day lost) | Documentation only |
| `kubernetes_version` has **no default** | An upgrade is a reviewed change, never an accident of the module's version | Default to "latest": a module bump silently plans a control-plane upgrade |

## Consequences
- **Unproven on real EKS** (owner decision: no real AWS). Tested: inputs, guards, resource arguments and wiring (mocked, mutation-checked), static checks, and cluster plus node group, KMS keys, log group, roles, launch template on Moto (`local/run-eks.sh`). Not proven anywhere: that add-ons and nodes become healthy in the encoded order (`depends_on` is invisible to tests), node join, CNI and CoreDNS behaviour, access-entry and Pod Identity behaviour, that the AWS-managed policy attachments suffice, that the key policies let the services use the keys. Listed in `docs/EXCEPTIONS.md`.
- Add-on versions float with the EKS default unless pinned in `addon_versions`; a cluster upgrade can change them.
- The module needs a network path to the private API for whoever applies add-on-dependent Kubernetes changes; this module creates no Kubernetes objects, so Terraform itself never needs it.
- One cluster per module call; multi-cluster federation is out of scope (roadmap section 6).
- Spot is allowed per node group but never default; no autoscaler is installed (a cluster autoscaler or Karpenter would own `desired_size`, which the module therefore ignores after creation).

## Revisit when
The platform team cannot keep the module current with EKS releases (move to B, or to Auto Mode for non-PCI clusters); a QSA accepts Auto Mode for the CDE; a real cluster shows an ordering or key-policy defect (fix, add a regression test); teams need self-service clusters (they should not: add namespaces and roles instead).
