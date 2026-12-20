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

# ---- Gitea (the in-cluster Git server, ADR 0020) ----
GITEA_ORG=zeal
GITEA_PF_PID=""; GITEA_URL=""
# Port-forward Gitea to a free local port and set GITEA_URL (kubectl port-forward is how the harness reaches it; nothing else in the cluster may).
gitea_pf_start() {
  local port; port="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
  kubectl -n gitea port-forward svc/gitea-http "$port:3000" >/dev/null 2>&1 & GITEA_PF_PID=$!
  GITEA_URL="http://127.0.0.1:$port"
  local i=0; until curl -sf -m 3 "$GITEA_URL/api/healthz" >/dev/null 2>&1; do i=$((i + 1)); [ "$i" -ge 40 ] && { echo "gitea port-forward did not come up"; return 1; }; sleep 1; done
}
gitea_pf_stop() { if [ -n "$GITEA_PF_PID" ]; then kill "$GITEA_PF_PID" >/dev/null 2>&1 || true; wait "$GITEA_PF_PID" 2>/dev/null || true; fi; GITEA_PF_PID=""; }
# gitea_cred <user> <token|password>: read a generated credential from the cluster Secret (never printed by the scripts, never in Git)
gitea_cred() { kubectl -n gitea get secret gitea-credentials -o "go-template={{index .data \"$1.$2\" | base64decode}}"; }
# git_as <user> <git args...>: run git with that user's token (HTTP Basic header from the environment, so no secret is in argv or in .git/config)
git_as() {
  local u="$1"; shift
  local h; h="Authorization: Basic $(printf '%s:%s' "$u" "$(gitea_cred "$u" token)" | base64 | tr -d '\n')"
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="$h" GIT_TERMINAL_PROMPT=0 git "$@"
}
# gitea_api <user> <METHOD> <path> [json]: call the Gitea API as that user (header from a curl config on stdin); prints the body, status on the last line
gitea_api() {
  local u="$1" m="$2" p="$3" d="${4:-}"
  local h; h="Authorization: Basic $(printf '%s:%s' "$u" "$(gitea_cred "$u" token)" | base64 | tr -d '\n')"
  printf 'header = "%s"\n' "$h" | curl -s -m 20 -K - -X "$m" -H 'Content-Type: application/json' ${d:+-d "$d"} -w '\n%{http_code}' "$GITEA_URL/api/v1$p"
}

# verify_chart <name> <url> <sha256> <dest-dir>: pull the chart archive and compare its sha256 with gitops/versions.env
verify_chart() {
  ( cd "$4" && helm pull "$2" >/dev/null ) || fail "helm pull $1"
  local f; f="$(ls "$4"/"$1"-*.tgz 2>/dev/null | head -1)"; [ -n "$f" ] || fail "chart archive for $1 not found"
  eq "chart $1 sha256 matches gitops/versions.env" "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$3"
}
