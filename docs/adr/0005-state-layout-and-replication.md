# ADR 0005: Terraform state layout, locking and backup region

- Status: accepted (2026-12-19)

## Context
Small blast radius, PCI separation (non-prod must not read prod state), recoverability, and a backup region in the EU close to eu-central-1.

## Options: bucket layout
| Option | Isolation | Ops cost | Verdict |
|---|---|---|---|
| One bucket for all | Prefix policies only | Lowest | Prod/non-prod mixing is hard to defend to an assessor |
| **Bucket per trust zone (org / non-prod / prod), per-account prefix** | Zone by `aws:PrincipalOrgPaths` (OU path) or account id; account by `${aws:PrincipalAccount}` prefix | 3 buckets + 3 keys | **Chosen** |
| Bucket per account | Strongest | Grows with accounts | Little added isolation for the cost |

Locking: S3 native lockfile (`use_lockfile`) instead of DynamoDB: one less service; verify on emulator, fall back to DynamoDB if unsupported.
Key layout: `accounts/<account-id>/<layer>/terraform.tfstate`. The tooling account's own state lives in the `org` (control-plane) bucket.

## Options: backup region (primary eu-central-1)
| Region | In EU | Enabled by default | Distance from Frankfurt | Notes |
|---|---|---|---|---|
| eu-central-2 Zurich | No (Switzerland) | No, opt-in per account | closest (~300 km) | Violates "in EU"; opt-in adds SCP/account setup |
| **eu-west-3 Paris** | Yes | Yes | ~480 km | **Chosen**: closest EU region without opt-in |
| eu-south-1 Milan | Yes | No, opt-in | ~520 km | Opt-in friction |
| eu-west-1 Ireland | Yes | Yes | ~1100 km | Largest service set, farther |

## Decision
Per-zone buckets with per-account prefix; replicate each to a versioned KMS-encrypted replica in **eu-west-3** with a separate key; delete markers not replicated.

## Consequences
Replication is asynchronous (recent applies may be missing in the replica); failover is a documented manual procedure. Replica and primary keys/buckets double cost slightly (small for state). eu-west-3 has fewer services than eu-west-1; irrelevant for S3/KMS.

## Revisit when
Compliance needs a strict RPO (add S3 Replication Time Control), or an assessor requires Swiss/other residency rules.
