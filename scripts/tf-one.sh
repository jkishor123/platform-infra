#!/usr/bin/env bash
# Run one terraform check in one directory; quiet on success, full output on failure. Used by `make validate|unit` via xargs -P.
# usage: tf-one.sh validate|test <dir>
set -uo pipefail
mode=$1; dir=$2; log=$(mktemp)
trap 'rm -f "$log"' EXIT
cd "$dir" || exit 1
if terraform init -backend=false -input=false >"$log" 2>&1 && terraform "$mode" -no-color >>"$log" 2>&1; then
  echo "ok   $mode $dir${mode:+ }$([ "$mode" = test ] && tail -1 "$log")"
else
  echo "FAIL $mode $dir"; head -60 "$log"; exit 1
fi
