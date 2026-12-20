# Vendored JSON schemas for `kubeconform`

So that `make gitops-check` needs no network. Integrity is checked by `scripts/check_gitops.py` against `SHA256SUMS`.

- `k8s/v1.37.0-standalone-strict/`: built-in kinds, copied from <https://github.com/yannh/kubernetes-json-schema> (path `v1.37.0-standalone-strict/`). Only the kinds the chart and the platform manifests use.
- `crds/`: Argo CD, External Secrets, Kyverno and (ServiceMonitor, for the optional `metrics.serviceMonitor` of the chart) Prometheus Operator kinds, copied from <https://github.com/datreeio/CRDs-catalog> at commit `3b743852b824013b4c6f16fbe7668882adb3e9af`.

Limits: these are third-party generated schemas of a CRD version; a newer operator release can add fields they reject (the failure is loud, the fix is to refresh the file and its checksum in a reviewed change). They are structural checks, not admission: a schema-valid object can still be refused by a real API server or by Kyverno.
To refresh: re-download the same paths, run `find . -name '*.json' | sort | xargs shasum -a 256 > SHA256SUMS`, and review the diff.
