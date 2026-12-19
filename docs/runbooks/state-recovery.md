# Runbook: state recovery and failover

Rehearsed on LocalStack by `make integration-state` (deletion recovery). Region failover is **not** rehearsed locally.

## A. State object deleted or corrupted (primary bucket healthy)
1. Stop applies: pause the `apply` workflow (disable it in GitHub) so nobody writes new state.
2. `aws s3api list-object-versions --bucket <bucket> --prefix <key>`.
3. Deleted: remove the latest **delete marker** (`delete-object --version-id <marker>`). Corrupted: copy the last good version over the key (`copy-object --copy-source "<bucket>/<key>?versionId=<id>"`).
4. `terraform plan` must be clean or show only the expected diff. Re-enable the workflow.
Versions are kept 90 days (`noncurrent_expiration_days`).

## B. Lost or unavailable primary region (eu-central-1)
Replica buckets in eu-west-3 hold asynchronous copies (delete markers are NOT replicated). A very recent apply may be missing.
1. Stop applies. Confirm the outage is real and long enough to justify failover.
2. Point a stack's backend at the replica bucket (`region = eu-west-3`, replica KMS key) via `-backend-config`; `terraform init -reconfigure`.
3. `plan`: differences since the last replication are real-world changes missing from state -> import/reconcile before any apply.
4. After recovery, copy the newest state back to the primary and switch back; do not run two active backends.

## C. Lock stuck after a crashed run
`terraform force-unlock <id>` only after confirming no run is active (check Actions). Lock objects are `<key>.tflock` next to the state.
