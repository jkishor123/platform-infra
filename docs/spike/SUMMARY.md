# Phase 3.0 spike: what each emulator can and cannot prove (2026-12-19)

One cheap API call per capability. "OK" means the emulator **accepted the call**, which proves Terraform wiring only; it does
not prove the service would behave that way in AWS. Raw tables: `moto.md`, `localstack.md` (re-run: `local/spike.sh moto|localstack`).
Note: the classifier in the first run labelled some LocalStack licence errors "ERROR"; all of them read
"the <service> service is not included within your LocalStack license" and are treated as UNSUPPORTED below.

| Capability | Moto 5.2.x | LocalStack free (2026.12) | Decision for tests |
|---|---|---|---|
| Organizations, SCP create/attach, delegated admin, service access | OK | UNSUPPORTED (licence) | **Moto** |
| CloudTrail (org trail, validation, data selectors) | OK | UNSUPPORTED | **Moto** |
| Config recorder + delivery channel | OK | OK | either (Moto for org-level, LocalStack for per-account) |
| GuardDuty (+ org admin) | OK | UNSUPPORTED | **Moto** |
| Security Hub enable | OK | UNSUPPORTED | **Moto** |
| Security Hub org admin | ERROR (InvalidInput) | UNSUPPORTED | **mock-provider only** (prereq unknown) |
| IAM Access Analyzer | ERROR (500, not implemented) | UNSUPPORTED | **mock-provider only** |
| IAM Identity Center (sso-admin) | list OK | UNSUPPORTED | Moto for list/permission sets (verify per resource in 3c), else mock |
| Centralized root access mgmt | ERROR (not implemented) | UNSUPPORTED | **mock-provider only** |
| Budgets | OK | UNSUPPORTED | **Moto** |
| Cost Explorer anomaly monitor | ERROR (500) | UNSUPPORTED | **mock-provider only** |
| EC2/VPC, subnets, NAT, flow logs to S3, gateway endpoints, EBS default encryption | OK | OK | **LocalStack** (read back via API) |
| S3 object lock config | OK | OK | LocalStack |
| S3 server access logging | needs log-delivery ACL on target (setup artifact) | OK | LocalStack |
| S3 Control account public access block | probe failed on host-prefix addressing (probe artifact, unknown) | same | verify through the Terraform resource in 3a; else mock |
| KMS, IAM password policy, EventBridge, SNS, CloudWatch Logs | OK | OK | LocalStack |

Consequences: (1) org-level and security-service stacks run on **Moto**; network/S3/KMS/IAM/event stacks on **LocalStack**.
(2) Access Analyzer, root access management, SecurityHub org admin and CE anomaly monitor get **mock-provider tests only**
and are labelled "no runtime evidence" in every status report. (3) Nothing here proves SCP *enforcement*: see the `scp_sim` model.


## Identity Center (3c)
Moto: sso-admin permission sets, identitystore groups and account assignments work through the CLI, but `sso-admin list-tags-for-resource` is not implemented. The AWS provider calls it when it reads a permission set, so `terraform apply` of a permission set hangs retrying (observed: >70 s, killed). LocalStack free: no SSO. Moto: `iam enable-organizations-root-credentials-management` not implemented.
Consequence: the access module is proven only by mocked `terraform test` (guards, matrix shape, mutation-checked); nothing in 3c runs against an emulator.


## EKS and Kubernetes tooling (checkpoint 0, 2026-12-20)
Probes were cheap AWS CLI calls with dummy credentials against the emulator endpoints (`local/docker-compose.yml`, profiles `moto`
and `localstack`; the containers were started for the probe and stopped afterwards). A call that returns OK proves only that the
emulator accepted it.

**(a) Local tools** (host: macOS x86_64, Docker Engine 29.x running).

| Tool | State | Decision |
|---|---|---|
| `kind` | v0.33.0 installed, no clusters (`kind get clusters`) | use for the optional, developer-run GitOps harness |
| `helm` | v4.3.2 installed | static `helm lint` / `template` |
| `kubectl` | client v1.37.2 installed | used by the optional `kind` harness |
| `kubeconform` | v0.8.0 installed | static manifest validation with pinned CRD schemas |
| `kyverno` CLI | **was missing**; v1.20.0 (darwin x86_64) downloaded from the project's GitHub release into `.tools/bin/kyverno` (git-ignored) after the archive's sha256 matched the release's `checksums.txt` (`2e31ed3d...7376275`) | **use it** for `kyverno test`. The checksum file comes from the same release page, so this proves integrity, not authenticity (the release also publishes sigstore bundles; verifying them is not done). CI must pin the linux_x86_64 archive by sha256 (`06b8f3ca...80942e2`) |
| `argocd` CLI | not installed | **not needed**: Argo CD objects are validated as YAML (kubeconform with CRD schemas, plus a Python ownership check) and, in the optional kind run, through `kubectl` |

**(b) Moto (profile `moto`, pinned image).** Calls tried against one VPC, two subnets and two roles:

| EKS call | Result |
|---|---|
| `create-cluster` (private endpoint, logging, secrets encryption config) | OK; `describe-cluster` returns ACTIVE and echoes encryption and logging; **ignores `--access-config` (returns null) and reports an old default Kubernetes version (1.19)** |
| `create-nodegroup`, `describe-nodegroup`, `delete-nodegroup`, `delete-cluster`, `tag-resource` | OK |
| `create-addon`, `describe-addon`, `describe-addon-versions` | **404, not implemented** |
| `create-access-entry`, `associate-access-policy`, `list-access-entries` | **404, not implemented** |
| `create-pod-identity-association`, `list-pod-identity-associations` | **404, not implemented** |

Consequence: a Moto harness can only cover `aws_eks_cluster` and `aws_eks_node_group`. It cannot apply `aws_eks_addon` or
`aws_eks_access_entry` (the provider would fail on the first call), and it would give wrong read-back for authentication mode and
version. It is not worth a harness for the full module.

**(c) LocalStack with the owner's existing token (loaded from the token file; never printed).** Every EKS call returned
`the eks service is not included within your LocalStack license, but is available in an upgraded license`
(create/describe/delete cluster, nodegroup, addon, access entry, pod identity). EKS is therefore **not available on the owner's
licence tier**; the owner's rule ("LocalStack if free, otherwise Moto or mocked tests") applies.

**(d) `kind`.** Docker is running and `kind get clusters` reports none, so a cluster can be created. Not created in this
checkpoint. It cannot test the EKS module (see `docs/ROADMAP.md` section 2).

**Decision.** `eks/cluster` is verified by **mocked `terraform test` (L1) and static checks (L0)** only, with the same
mutation-check approach used elsewhere. An optional Moto harness for cluster plus node group only is allowed if it is cheap, but it
must say it does not cover add-ons, access entries or pod identity. Nothing about EKS behaviour (access entries, add-on
reconciliation, Pod Identity, node bootstrap, endpoint reachability) is proven anywhere; it must be listed in `docs/EXCEPTIONS.md`
when the module lands.
