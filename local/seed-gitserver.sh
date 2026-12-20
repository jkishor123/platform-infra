#!/usr/bin/env bash
# Seed (or update) the three in-cluster Gitea repositories from THIS working tree (never GitHub), each pushed AS the user who owns it (ADR 0020):
#   platform-infra  <- gitops/, local/kind/, scripts/bump_image_tag.py      (as platform-user, the only account that may push its protected main)
#   payments-deploy <- examples/team-repos/payments/                         (as payments-user)
#   shop-deploy     <- examples/team-repos/shop/                             (as shop-user)
# Idempotent: when a repository already matches the working tree it makes no commit. Local only. Needs local/gitea_setup.py to have run.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib/kind-common.sh"
need_tools kubectl git python3 curl
W="$(mktemp -d)"; trap 'gitea_pf_stop; rm -rf "$W" || true' EXIT
gitea_pf_start

# seed <repo> <user> <populate-function>
seed() {
  local repo="$1" user="$2" fn="$3" d="$W/$1"
  git_as "$user" clone -q "$GITEA_URL/$GITEA_ORG/$repo.git" "$d" 2>/dev/null || fail "clone $repo as $user"
  ( cd "$d"
    git checkout -q -B main
    git rm -rq --ignore-unmatch . >/dev/null 2>&1 || true
    find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
    "$fn"
    find . -name '.DS_Store' -delete
    git add -A
    if git diff --cached --quiet; then echo "seed: $repo already matches the working tree ($(git rev-parse --short HEAD 2>/dev/null || echo empty)); nothing to do"; exit 0; fi
    git -c user.name="$user" -c user.email="$user@example.invalid" commit -q -m "seed from working tree ($(date -u +%Y-%m-%dT%H:%M:%SZ))"
    git_as "$user" push -q origin main || fail "push $repo as $user"
    echo "seed: $repo pushed $(git rev-parse --short HEAD)"
  )
}
populate_platform() { mkdir -p scripts local; cp -R "$ROOT/gitops" gitops; cp -R "$ROOT/local/kind" local/kind; cp "$ROOT/scripts/bump_image_tag.py" scripts/; }
populate_payments() { cp -R "$ROOT/examples/team-repos/payments/." .; }
populate_shop() { cp -R "$ROOT/examples/team-repos/shop/." .; }
seed platform-infra platform-user populate_platform
seed payments-deploy payments-user populate_payments
seed shop-deploy shop-user populate_shop
