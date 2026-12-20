# Runbook: rolling back an infrastructure change

Verification level: **designed and reviewed, never exercised on a real pipeline.** The workflows (`plan.yml`, `apply.yml`) have not run on GitHub and no AWS account exists. The parts that are tested: the state-version recovery on LocalStack (`local/run-state.sh`, see `state-recovery.md`), `prevent_destroy` blocking a destroy (same harness), and the owner routing used below (`scripts/drift_owners.py`, its tests). Read with `docs/CASE.md` (Part 1, rollback).

## Principle
Git is the rollback mechanism for *configuration*; it is not for *data*. Reverting a pull request makes the pipeline plan and apply the **inverse change** from the previous commit. That restores the previous configuration; it does not bring back anything that was destroyed (section 4).

## 1. Normal case: revert the pull request
1. **Stop the bleeding first if it is spreading**: pause the `apply` workflow (disable it in GitHub Actions) so no further merge applies. Do this for a bad change that keeps re-applying or for a corrupted state; skip it for a single clean revert.
2. Open a revert pull request (`git revert -m 1 <merge-commit>`; GitHub's "Revert" button does the same). Do not hand-edit forward unless the revert cannot apply (step 5).
3. Read the **plan summary** the pull request posts. It must show the inverse of the original change and nothing else. Anything unexpected (a destroy, a replacement, a resource you did not touch) means the revert is not clean: stop and use section 3 or 4.
4. Approval and merge follow the same routing as any change (CODEOWNERS; below). Merging applies from `main` through the protected GitHub Environment. For a stack marked `"apply": "manual"` (foundation stacks such as state, CI roles, TGW, audit) CI only plans: a human applies with break-glass access, with a ticket id in the pull request.
5. After the apply, the next `plan` must be empty. If it is not, something changed outside Git (drift): see the drift issue and section 5.

## 2. Who approves
| What is reverted | Approver (CODEOWNERS, last match wins) |
|---|---|
| A team stack (`live/<env>/<account>/<team>/<stack>`) | The owning team alone. A rollback is not an exception: it is a normal change that restores a known state |
| A new IAM role or `iam.tf` | Platform and security (the team never approves its own role) |
| `live/_org`, SCPs, OUs, accounts, shared layers, network, `ci.json`, `_platform.tf`, `modules/` | Platform and security |
| Prod (`live/prod/`) | Platform and security, plus the GitHub Environment reviewers for `apply` |
`scripts/drift_owners.py <stack-dir>` prints the owners of any stack path (the nightly drift issue uses it). CODEOWNERS teams are placeholders and no ruleset exists on the live repository, so **none of this is enforced today** (`docs/EXCEPTIONS.md` section 7).

## 3. When the revert cannot apply
| Symptom | Cause | Action |
|---|---|---|
| `Error acquiring the state lock` | A crashed or concurrent run | Confirm in Actions that no run is active, then `terraform force-unlock <id>` (see `state-recovery.md` C). Never unlock while a run is active |
| The plan wants to destroy something with `prevent_destroy` (accounts, OUs, state and archive buckets, the hub TGW, the GitHub ruleset, root access management) | The inverse of the change would remove a protected resource | The plan fails on purpose. Do **not** remove the `lifecycle` block to push it through. Decide with platform and security whether the resource should really go; if so it is a separate, reviewed change that removes protection first, in its own pull request. Accounts are never closed by Terraform (no auto-close) |
| State is corrupted, or an object was deleted | Failed apply, manual edit | Restore an earlier state version from the bucket's version history (`state-recovery.md` A). Then plan: the diff is the real-world drift to reconcile |
| A partial apply left half a change | Provider error mid-run | Re-run the same plan after fixing the cause. If the resources exist but are not in state, `terraform import`; if they are in state but gone, `terraform state rm` after confirming. Both are break-glass actions with a ticket id |
| The revert recreates a resource with a new id or name | The original change replaced it | Dependents (security groups, policies, DNS) must be re-pointed; plan before merge and check every consumer |

## 4. What cannot be rolled back (Git does not help)
| Item | Why | What to do instead |
|---|---|---|
| **KMS key after its deletion waiting period** | Once the key is deleted, everything encrypted under it is unreadable, permanently. During the 7 to 30 day waiting window a key can be cancelled from deletion (`aws kms cancel-key-deletion`), not after it | Treat a key removal as a data-loss change: platform and security approval, check what uses the key. State and archive keys have 30-day windows |
| **S3 Object Lock data** (state and audit archive) | Locked object versions cannot be deleted or overwritten until retention ends; governance mode can be bypassed only by break-glass, compliance mode by nobody | Do not try to "revert" a lock. A wrong retention is corrected by a new change; existing objects keep their retention |
| **RDS data after deletion** | A deleted instance leaves its **final snapshot** (`<identifier>-final`, mandatory in the catalog module); everything written after that snapshot is gone (whether automated backups outlive the instance depends on provider settings that were not tested). Re-creating a database with the same name fails while the old final snapshot exists | Restore from the snapshot into a new instance, then point the service at it (the SSM endpoint parameter changes). Deletion protection is on in prod and PCI; do not turn it off in a rollback |
| **Destroyed non-versioned data** (a bucket without versioning, a queue's messages) | Nothing keeps it | The catalog modules enable versioning and refuse to destroy a non-empty bucket; the data owner provides backup and restore |
| **A closed AWS account** | Closing is not reversible after the suspension period and is not done by Terraform | None; accounts are never closed by this repository |
| **Anything whose side effects left AWS** (an e-mail sent, a notification delivered, a secret that was read) | The action already happened | Rotate secrets that may have been exposed; follow incident handling |

## 5. Rollback versus drift
A **rollback** is a deliberate pull request. **Drift** (the nightly plan found changes nobody merged) is *not* rolled back by re-applying blindly: find the cause first (CloudTrail), then either revert the manual change in AWS or bring the code in line by pull request. The owner named in the drift issue does this; the platform fixes only platform layers.

## 6. After any rollback
Write down the cause in the pull request, add a test or a check if the failure class is new (the repository's rule: a negative control per rule), and note unexpected, unrecoverable losses in `docs/EXCEPTIONS.md` if they reveal a gap.
