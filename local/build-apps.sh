#!/usr/bin/env bash
# Build the demo apps with Docker, tag them with the tags the env values files pin (plus the next patch version, which the demo flow
# releases), and load them into the kind cluster. Never `latest`. Local only; no registry.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/lib/kind-common.sh"
need_tools docker kind python3
cluster_exists || { echo "cluster $CLUSTER does not exist: run local/bootstrap-kind.sh first"; exit 2; }
# <example dir>|<team>/<service>  (the image is kind.local/<team>/<service>:<tag>, as in local/kind/values)
for spec in "checkout|payments/checkout" "shop|shop/storefront"; do
  IFS='|' read -r dir ref <<<"$spec"
  vf="$ROOT/examples/team-repos/$ref/values.yaml"
  tag="$(python3 -I - "$vf" <<'PY'
import re, sys
m = re.search(r'^image:\n(?:[ \t]+.*\n)*?[ \t]+tag:\s*"?([^"\s#]+)', open(sys.argv[1]).read(), re.M)
print(m.group(1))
PY
)"
  next="$(python3 -I -c 'import sys;a=sys.argv[1].split(".");a[-1]=str(int(a[-1])+1);print(".".join(a))' "$tag")"
  for t in "$tag" "$next"; do
    [ "$t" != latest ] || fail "refusing tag latest"
    img="kind.local/$ref:$t"
    docker build -q -t "$img" "$ROOT/examples/apps/$dir" >/dev/null || fail "docker build $img"
    if docker exec "$CLUSTER-control-plane" crictl inspecti "$img" 2>/dev/null | python3 -c 'import sys,json;sys.exit(0 if json.load(sys.stdin)["status"]["id"] else 1)' 2>/dev/null \
       && [ "$(docker exec "$CLUSTER-control-plane" crictl inspecti "$img" | python3 -c 'import sys,json;print(json.load(sys.stdin)["status"]["id"].split(":")[-1])')" = "$(docker image inspect "$img" --format '{{.Id}}' | sed 's/^sha256://')" ]; then info "$img already on the node"
    else kind load docker-image "$img" --name "$CLUSTER" >/dev/null 2>&1 || fail "kind load $img"; pass "built and loaded $img"; fi
  done
done
