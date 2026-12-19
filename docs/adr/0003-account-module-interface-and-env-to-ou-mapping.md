# ADR 0003: Account module interface and environment -> OU mapping

- Status: accepted
- Date: 2026-12-19

## Context
Each account must come from a module and land in the OU for its environment. Mistakes here move workloads to the wrong
security boundary, and account replacement is near-irreversible.

## Options considered
| Option | Security | Governance | Scalability | Dev friction | Reversibility |
|---|---|---|---|---|---|
| A. Caller passes `parent_id` | Mapping duplicated per caller; easy to get wrong | Weak | OK | Low | High |
| B. `ou` module outputs `env_to_ou_id`; account module takes `environment`, looks it up, **fails on unknown env** | Fail-closed | Strong: one place defines env->OU | Add env = one map entry | Low | High |
| C. As B but unknown env defaults to non-prod | Typo (`prd`) lands prod in loose OU | Weak | OK | Lowest | High |

## Decision
**B.** `shared` maps to the org root (log-archive/tooling accounts, pending confirmation). The `ou` module rejects any OU name
other than `prod` / `non-prod`, enforcing the two-OU rule. Accounts are declared as a typed map in `live/_org/accounts.auto.tfvars`
and instantiated with `for_each`, so adding an account is a one-block, CODEOWNERS-reviewed diff.

## Consequences
New environments need an explicit mapping (small friction, intended). Accounts are keyed by name; renaming a key replaces the resource, so names are treated as immutable.

- `shared` accounts sit at the root: root-level SCPs hit them but the management account is never affected by SCPs. `shared` is limited to an explicit allow-list (`shared_account_names`) because it removes an account from OU-scoped SCPs; `pci_scope=true` requires `prod`.

## Revisit when
A third OU (e.g. security/infrastructure, or a PCI OU) is required; the allow-list in the `ou` module then changes via a new ADR.
