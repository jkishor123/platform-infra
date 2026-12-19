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
