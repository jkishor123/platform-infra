# live/shared/security/audit

Organization CloudTrail, Config aggregator, and per-region GuardDuty / Security Hub / Access Analyzer, all administered from
**shared-security** (ADR 0007). Applied by a human (`"apply": "manual"`) until the pipeline role for this account is bootstrapped and reviewed.
Prerequisites: `live/_org` applied (service access + delegated administrators registered), log-archive stack applied.

Not proven locally: Moto implements the trail, GuardDuty and Security Hub enablement; Access Analyzer, the Security Hub
organization admin and Config organization aggregation are checked only by mock-provider tests.
