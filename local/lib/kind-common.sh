# Shared helpers for the kind demo scripts (sourced, not run). Local only: Docker + kind. No AWS, no real credentials.
# shellcheck shell=bash
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLUSTER="${DEMO_CLUSTER:-zeal-demo}"           # the ONLY cluster these scripts create or delete
export PATH="/usr/local/bin:$ROOT/.tools/bin:$PATH"
# shellcheck disable=SC1091
. "$ROOT/gitops/versions.env"
unset AWS_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_ENDPOINT_URL
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo@example.invalid GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo@example.invalid
STATE_DIR="$ROOT/.tools/kind-demo"             # git-ignored (.tools/)
mkdir -p "$STATE_DIR"
export KUBECONFIG="$STATE_DIR/kubeconfig"      # never the user's ~/.kube/config
GIT_PF_PID=""

pass() { echo "PASS  $*"; echo x >>"${PASS_FILE:-/dev/null}"; }
fail() { echo "FAIL  $*"; exit 1; }
info() { echo "----  $*"; }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got '$2', want '$3')"; }
# wait_for <description> <seconds> <command...>: poll until the command succeeds
wait_for() { local d="$1" t="$2"; shift 2; local i=0; until "$@" >/dev/null 2>&1; do i=$((i + 5)); [ "$i" -ge "$t" ] && fail "timeout ($t s): $d"; sleep 5; done; pass "$d"; }
need_tools() { for b in "$@"; do command -v "$b" >/dev/null || { echo "missing tool: $b"; exit 2; }; done; docker info >/dev/null 2>&1 || { echo "Docker is not running"; exit 2; }; }
cluster_exists() { kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; }
app_state() { kubectl -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null; }
refresh() { kubectl -n argocd annotate application "$1" argocd.argoproj.io/refresh=hard --overwrite >/dev/null 2>&1 || true; }

# Port-forward the in-cluster git server to a free local port and set GIT_URL.
git_pf_start() {
  local port; port="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
  kubectl -n gitserver port-forward svc/gitserver "$port:9418" >/dev/null 2>&1 & GIT_PF_PID=$!
  GIT_URL="git://127.0.0.1:$port/repo.git"
  local i=0; until git ls-remote "$GIT_URL" >/dev/null 2>&1; do i=$((i + 1)); [ "$i" -ge 20 ] && { echo "git port-forward did not come up"; return 1; }; sleep 1; done
}
git_pf_stop() { if [ -n "$GIT_PF_PID" ]; then kill "$GIT_PF_PID" >/dev/null 2>&1 || true; wait "$GIT_PF_PID" 2>/dev/null || true; fi; GIT_PF_PID=""; }

# verify_chart <name> <url> <sha256> <dest-dir>: pull the chart archive and compare its sha256 with gitops/versions.env
verify_chart() {
  ( cd "$4" && helm pull "$2" >/dev/null ) || fail "helm pull $1"
  local f; f="$(ls "$4"/"$1"-*.tgz 2>/dev/null | head -1)"; [ -n "$f" ] || fail "chart archive for $1 not found"
  eq "chart $1 sha256 matches gitops/versions.env" "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$3"
}
