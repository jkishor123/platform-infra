#!/usr/bin/env bash
# Offline proof that a team stack can fetch a catalog module BY GIT TAG (ADR 0012), and that the release rules work on a real git history.
# A scratch git repository holds this repository's modules and release script; a module is tagged by the same rules the release workflow
# uses (scripts/release_module.py check); a copy of a real team stack has its source rewritten to git::file://<scratch>//modules/<area>/<name>?ref=<tag>;
# `terraform init` must fetch exactly the tagged content (not the newer HEAD), `validate` must pass, and `plan` against Moto must succeed.
# NOT covered: https:// access to GitHub (file:// is used, so authentication, rate limits, redirects and TLS are not exercised), the
# workflow itself (release-module.yml is only linted), tag immutability or protection (needs a repository ruleset), the apply of the module
# (run-teams.sh does that), real AWS. Only Moto, on 127.0.0.1:5555, and the local filesystem are used; the only network use is the provider download on a cold plugin cache.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export TF_PLUGIN_CACHE_DIR="$ROOT/.tools/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"
EP="http://127.0.0.1:5555"
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-central-1 AWS_ENDPOINT_URL="$EP" AWS_EC2_METADATA_DISABLED=true TF_CLI_ARGS="-no-color"
export AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_CONFIG_FILE=/dev/null
# Deterministic git: no user or system configuration (URL rewrites, hooks, signing), a fixed identity that is not a person.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=harness GIT_AUTHOR_EMAIL=harness@example.invalid GIT_COMMITTER_NAME=harness GIT_COMMITTER_EMAIL=harness@example.invalid
PY=python3
W="$(mktemp -d)"; trap 'rm -rf "$W" || true; docker compose -f "$ROOT/local/docker-compose.yml" --profile moto down >/dev/null 2>&1 || true' EXIT
PASSES=0
pass(){ echo "PASS  $*"; PASSES=$((PASSES+1)); }; fail(){ echo "FAIL  $*"; exit 1; }
eq(){ [ "$2" = "$3" ] && pass "$1" || fail "$1 (got '$2', want '$3')"; }
R="$W/repo"; MOD=modules/storage/s3-bucket; TAG1=storage-s3-bucket-v1.0.0; TAG2=storage-s3-bucket-v1.1.0
STACK_SRC="$ROOT/live/non-prod/sandbox/payments/uploads"
g(){ git -C "$R" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
release_check(){ ( cd "$R" && MODULE="$1" VERSION="$2" $PY -I scripts/release_module.py check ); }

# ---------- 1. scratch repository with this repository's modules and the release script ----------
mkdir -p "$R/scripts"
cp -R "$ROOT/modules" "$R/modules"; find "$R" -name .terraform -prune -exec rm -rf {} + 2>/dev/null || true
cp "$ROOT/scripts/release_module.py" "$ROOT/scripts/check_team_stacks.py" "$R/scripts/"
g init -q -b main >/dev/null; g add -A; g commit -q -m "release 1.0.0 content"
pass "scratch git repository created with $(g ls-files | grep -c '^modules/') module files"

# ---------- 2. release rules on a real history ----------
eq "release check names the tag for a first release" "$(release_check "$MOD" 1.0.0)" "tag=$TAG1"
g tag "$TAG1"
out="$(release_check "$MOD" 1.0.0 2>&1 || true)"; echo "$out" | grep -q "already exists" && pass "re-releasing 1.0.0 is refused (tag exists)" || fail "existing tag not refused: $out"
out="$(release_check "$MOD" 1.2.3 2>&1 || true)"; echo "$out" | grep -q "no entry" && pass "a version without a CHANGELOG entry is refused" || fail "missing changelog entry not refused: $out"
out="$(release_check "modules/storage/s3-bucket/../../org/ou" 1.0.0 2>&1 || true)"; echo "$out" | grep -q "must look like modules/<area>/<name>" && pass "a path-traversal module argument is refused" || fail "traversal not refused: $out"
# second release: the module changes, the changelog gains an entry
printf '\n# MARKER-SECOND-RELEASE\n' >>"$R/$MOD/main.tf"
$PY -I - "$R/$MOD/CHANGELOG.md" <<'PYEOF'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("## [1.0.0]", "## [1.1.0] - 2026-12-21\n\n### Changed\n- scratch release for the tag harness\n\n## [1.0.0]", 1)
open(p, "w").write(s)
PYEOF
g add -A; g commit -q -m "release 1.1.0 content"
out="$(release_check "$MOD" 1.0.1 2>&1 || true)"; echo "$out" | grep -q "no entry" && pass "1.0.1 without a changelog entry is refused" || fail "$out"
eq "release check accepts 1.1.0 after 1.0.0" "$(release_check "$MOD" 1.1.0)" "tag=$TAG2"
g tag "$TAG2"
out="$(release_check "$MOD" 1.0.5 2>&1 || true)"; echo "$out" | grep -q "must be greater than the latest" && pass "a version below the latest tag is refused" || fail "$out"
# an unreleased commit on main: HEAD now differs from both tags
printf '\n# MARKER-UNRELEASED-HEAD\n' >>"$R/$MOD/main.tf"; g add -A; g commit -q -m "unreleased change on main"
eq "tags: $(g tag --list | tr '\n' ' ')" "$(g tag --list | wc -l | tr -d ' ')" "2"

# ---------- 3. a team stack fetches the module by tag ----------
S="$W/stack"; mkdir -p "$S"
cp "$STACK_SRC"/{main.tf,outputs.tf,_platform.tf,.terraform.lock.hcl} "$S/"
cp "$ROOT/local/overrides/moto_teams_override.tf.tmpl" "$S/zz_moto_override.tf"
rewrite(){ $PY -I - "$S/main.tf" "$1" "$R" <<'PYEOF'
import re, sys
p, tag, repo = sys.argv[1:4]
s = open(p).read()
t, n = re.subn(r'git::https://github\.com/jkishor123/platform-infra\.git//modules/storage/s3-bucket\?ref=[a-z0-9.-]+',
               f'git::file://{repo}//modules/storage/s3-bucket?ref={tag}', s)
assert n == 1, "the team stack must use exactly one tagged s3-bucket source"
open(p, "w").write(t)
PYEOF
}
# With a //subdirectory source Terraform keeps the whole clone and records the module's directory in modules.json.
fetched(){ local d; d=$($PY -I -c "import json;print([x for x in json.load(open('$S/.terraform/modules/modules.json'))['Modules'] if x['Key']=='bucket'][0]['Dir'])"); cat "$S/$d/main.tf"; }
cd "$S"
rewrite "$TAG1"
grep -q "git::file://$R//modules/storage/s3-bucket?ref=$TAG1" main.tf && pass "stack source rewritten to git::file://<scratch>//$MOD?ref=$TAG1" || fail "rewrite"
terraform init -input=false >"$W/init1.out" 2>&1 && pass "terraform init resolved the module from the tag $TAG1" || { cat "$W/init1.out"; fail "init at $TAG1"; }
grep -q "Downloading git::file://" "$W/init1.out" && pass "init output shows a git download (not a local path)" || { cat "$W/init1.out"; fail "no git download in init output"; }
eq "fetched module equals the tagged content byte for byte" "$(fetched | shasum -a 256 | cut -d' ' -f1)" "$(g show "$TAG1:$MOD/main.tf" | shasum -a 256 | cut -d' ' -f1)"
fetched | grep -q "MARKER-" && fail "tag $TAG1 content must not contain later markers" || pass "v1.0.0 contains neither the 1.1.0 nor the unreleased marker"
$PY -I -c "
import json,sys
m=[x for x in json.load(open('.terraform/modules/modules.json'))['Modules'] if x['Key']=='bucket'][0]
assert m['Source'].startswith('git::file://') and m['Source'].endswith('?ref=$TAG1'), m
" && pass "modules.json records the git source and the ref" || fail "modules.json"
terraform validate >/dev/null && pass "validate passes against the fetched module" || fail "validate at $TAG1"

# the second tag: the stack changes ONE line (the ref) and gets different content, but not the unreleased HEAD
rewrite_ref(){ sed -i.bak "s#ref=$1#ref=$2#" main.tf && rm main.tf.bak; }
rewrite_ref "$TAG1" "$TAG2"
terraform init -input=false >"$W/init2.out" 2>&1 && pass "terraform init re-resolved the module after the ref changed to $TAG2" || { cat "$W/init2.out"; fail "init at $TAG2"; }
fetched | grep -q "MARKER-SECOND-RELEASE" && pass "v1.1.0 content (second release marker) was fetched" || fail "tag $TAG2 content missing"
fetched | grep -q "MARKER-UNRELEASED-HEAD" && fail "unreleased HEAD content must not be fetched when a tag is pinned" || pass "the unreleased commit on main was NOT fetched (the pin holds)"
eq "fetched module equals the $TAG2 content" "$(fetched | shasum -a 256 | cut -d' ' -f1)" "$(g show "$TAG2:$MOD/main.tf" | shasum -a 256 | cut -d' ' -f1)"

# ---------- 4. negative controls ----------
rewrite_ref "$TAG2" "storage-s3-bucket-v9.9.9"
terraform init -input=false >"$W/init3.out" 2>&1 && fail "init must fail for a tag that does not exist" || pass "init fails for a tag that does not exist (storage-s3-bucket-v9.9.9)"
rewrite_ref "storage-s3-bucket-v9.9.9" "$TAG1"

# ---------- 5. plan against Moto ----------
terraform init -input=false >/dev/null 2>&1 || fail "init back at $TAG1"
docker compose -f "$ROOT/local/docker-compose.yml" --profile moto up -d --wait >/dev/null 2>&1
pass "moto up"
rc=0; terraform plan -input=false -detailed-exitcode >"$W/plan.out" 2>&1 || rc=$?
[ "$rc" -eq 2 ] && grep -qE "Plan: [0-9]+ to add, 0 to change, 0 to destroy" "$W/plan.out" && pass "plan against Moto with the tagged module: $(grep -E 'Plan:' "$W/plan.out")" || { tail -30 "$W/plan.out"; fail "plan (exit $rc)"; }
grep -q "payments-checkout-uploads-sandbox-" "$W/plan.out" && pass "the plan names the team-prefixed bucket from the fetched module" || fail "bucket name not in plan"

echo "ALL TAG-RESOLUTION CHECKS PASSED: $PASSES PASS (offline git over file://, emulator Moto for the plan only; https access to GitHub, the workflow itself, tag immutability and any apply NOT covered)"
