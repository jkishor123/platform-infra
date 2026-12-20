# Adoption metrics

How we know developers like the platform, measured from data the repository already produces. Definitions are in the docstring of
`scripts/adoption_metrics.py` and match `docs/CASE.md` (section "Adoption"); the tests in `scripts/tests/test_adoption_metrics.py` pin them.

| Metric | Definition | Reads |
|---|---|---|
| PR lead time | `created_at` to `merged_at` of merged PRs, hours, median and p90 (nearest rank), per path group: `platform` (any file owned by platform or security, or unowned), `team:<handle>`, `multi-team`, `unclassified` (no files, or the 100-file API cap was hit) | changed files + `.github/CODEOWNERS`, last matching rule wins |
| Time to first review | same, to the first review by someone other than the author (the case promises a same-day platform review) | reviews |
| Self-service share | merged PRs that touched **only** team-owned paths and had **no** platform or security approval, divided by **all** merged PRs. A PR touching any platform path never counts | files, CODEOWNERS, reviews, roster |
| Drift incidents per owner | issues titled `Terraform drift detected` (opened by `drift.yml`), attributed to the owners named in the stack sections of the body; median hours open when closed. `Terraform drift check FAILED` issues are counted apart | issues |
| Ticket-free share | merged PRs without the label `platform-request`, divided by all merged PRs; "not derivable" until at least one PR carries that label | labels |

## Run it (the owner; nothing here runs in `make check`)

```
gh auth status                                   # you are logged in as yourself; the scripts store no credential
scripts/collect_pr_export.sh OWNER/NAME export.json 2026-10-01      # read-only: gh pr list, gh issue list
echo '{"@your-org/platform-team": ["login1"], "@your-org/security-team": ["login2"]}' > roster.json   # who sits in those teams
python3 -I scripts/adoption_metrics.py report export.json --roster roster.json --since 2026-10-01T00:00:00Z --md report.md --json report.json
```

The weekly workflow `.github/workflows/adoption-report.yml` does the same with the repository's `GITHUB_TOKEN` and posts or updates one issue,
`Adoption metrics report`. It is dormant until the repository variable `ADOPTION_REPORT_ENABLED` is `true`; the roster comes from the variable
`ADOPTION_ROSTER_JSON` (the token cannot read organisation teams, so the roster is kept by hand). Without a roster the self-service share is
reported as **not computable**; it is never guessed. The input export format is the one `normalize` writes (see the test fixtures).

## Limits (read before quoting a number)

- **GitHub data only.** Lead time "from asking for a database to using it" includes ticket queueing that GitHub cannot see; this measures
  PR open to merge. Tickets, Slack requests and unplanned platform work come from the survey and the platform team's own queue.
- **Small samples.** 12 teams mean most groups hold few PRs. A group with fewer than 5 PRs is flagged "indicative only"; with fewer than
  5 merged PRs in total the report says every figure is anecdote. Compare quarters, not weeks.
- **Drift is episodes, not nightly counts.** The workflow keeps one issue open and rewrites it; a stack that was fixed before the last rewrite
  is not visible. Treat the count as a floor.
- **No individual ranking.** Output is aggregated by group or team handle; authors and reviewers are read only to exclude self-approval and
  are never printed. Do not add per-person views. Handles are printed in backticks so the issue does not notify anyone.
- **Review means APPROVED** by a roster member of platform-team or security-team (their last decisive review). A comment is not a review.
  A bot or auto-merge PR is counted like any other; filter at the source if that distorts a group.
- **Unproven on real GitHub.** Tested on fixtures and on the exact text `drift.yml` and `drift_owners.py` produce; the collector and the workflow have
  never run against GitHub (see `docs/EXCEPTIONS.md`). Teams in CODEOWNERS are placeholders, so on this repository the shares are not yet meaningful.

## Quarterly survey

`docs/adoption/survey-template.md`: three pulse questions plus mapped follow-ups; how scores feed the roadmap is described there.

## Known limits (tf-reviewer, checkpoint 4)
- Classification uses CODEOWNERS at the checkout, not as it was at merge time, so old PRs are re-classified when CODEOWNERS changes; compare quarters with that in mind.
- "Self-service" means no platform or security approval, not "reviewed": a team-only PR merged with no review at all counts.
- `gh` shows only the new path of a rename, so a PR containing a rename, copy or delete is reported as `unclassified`, never as self-service. The same goes for files with unusual names and for PRs with 100 or more files.
- "Time to first review" is the first review by anyone (bots and comments included), not a platform review.
- `gh pr list --search` returns at most about 1000 PRs; the "export reached its limit" warning does not fire at that cap.
- Only CODEOWNERS handles appear in output; a handle that is an individual (no `/`) would be named, so keep CODEOWNERS to teams.
- If the collect job fails, the post job is skipped and nothing is raised (no failure notification yet).
