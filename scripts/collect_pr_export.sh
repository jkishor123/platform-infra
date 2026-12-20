#!/usr/bin/env bash
# Collect the GitHub data that scripts/adoption_metrics.py needs: merged pull requests and drift issues of ONE repository.
# READ-ONLY: only `gh pr list` and `gh issue list`. It needs `gh` already authenticated by the caller (the owner, or the weekly
# workflow's GITHUB_TOKEN); this script never reads or stores a credential. Never run by `make check` (no network in the gate).
#
# Usage: scripts/collect_pr_export.sh OWNER/NAME OUT.json [SINCE_DATE YYYY-MM-DD] [LIMIT]
# Arguments are validated, quoted and passed as argv; nothing is interpolated into a shell string or an eval.
set -euo pipefail

repo="${1:-}"; out="${2:-}"; since="${3:-}"; limit="${4:-500}"
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "usage: $0 OWNER/NAME OUT.json [YYYY-MM-DD] [LIMIT]" >&2; exit 2; }
[[ -n "$out" ]] || { echo "OUT.json is required" >&2; exit 2; }
[[ -z "$since" || "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "SINCE_DATE must be YYYY-MM-DD" >&2; exit 2; }
[[ "$limit" =~ ^[1-9][0-9]{0,3}$ ]] || { echo "LIMIT must be 1-9999" >&2; exit 2; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

search_args=()
[[ -n "$since" ]] && search_args=(--search "merged:>=${since}")

gh pr list --repo "$repo" --state merged --limit "$limit" ${search_args[@]+"${search_args[@]}"} \
  --json number,createdAt,mergedAt,author,files,reviews,labels > "$tmp/prs.json"
gh issue list --repo "$repo" --label drift --state all --limit "$limit" \
  --json number,title,body,createdAt,closedAt,labels > "$tmp/issues.json"

python3 -I "$here/adoption_metrics.py" normalize --prs "$tmp/prs.json" --issues "$tmp/issues.json" --repo "$repo" --limit "$limit" --out "$out"
echo "wrote $out" >&2
