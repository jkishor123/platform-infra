#!/usr/bin/env bash
# Seed (or update) the in-cluster git repository from THIS working tree (never GitHub). Idempotent: when nothing changed it makes no commit.
# Content: gitops/, local/kind/ (the kind overlay and values) and scripts/bump_image_tag.py. Local only.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib/kind-common.sh"
need_tools kubectl git python3
W="$(mktemp -d)"; trap 'git_pf_stop; rm -rf "$W" || true' EXIT
git_pf_start
git clone -q "$GIT_URL" "$W/repo" 2>/dev/null
cd "$W/repo"
git checkout -q -B main
# replace the tracked content with the working tree's
git rm -rq --ignore-unmatch . >/dev/null 2>&1 || true
rm -rf ./* 2>/dev/null || true
mkdir -p scripts local
cp -R "$ROOT/gitops" gitops
cp -R "$ROOT/local/kind" local/kind
cp "$ROOT/scripts/bump_image_tag.py" scripts/
find . -name '.DS_Store' -delete
git add -A
if git diff --cached --quiet; then echo "seed: git server already matches the working tree ($(git rev-parse --short HEAD 2>/dev/null || echo empty)); nothing to do"; exit 0; fi
git commit -q -m "seed from working tree ($(date -u +%Y-%m-%dT%H:%M:%SZ))"
git push -q origin main
echo "seed: pushed $(git rev-parse --short HEAD)"
