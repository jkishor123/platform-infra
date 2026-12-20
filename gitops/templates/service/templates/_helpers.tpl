{{/* Selector labels: stable for the life of the Deployment. */}}
{{- define "service.selectorLabels" -}}
app.kubernetes.io/name: {{ .Values.service }}
app.kubernetes.io/instance: {{ .Values.service }}
{{- end }}

{{/* Common labels. `team` is required by the Kyverno policy `require-team-label`. */}}
{{- define "service.labels" -}}
{{ include "service.selectorLabels" . }}
team: {{ .Values.team | quote }}
app.kubernetes.io/part-of: {{ .Values.team | quote }}
app.kubernetes.io/managed-by: argocd
environment: {{ .Values.environment | quote }}
{{- end }}

{{/* The catalog convention for published connection details: /<team>/<service>/<environment>/<resource>/<attribute>.
     Catalog modules write it (their `ssm_prefix` local plus the attribute); scripts/check_gitops.py checks both sides agree. */}}
{{- define "service.ssmPath" -}}
{{- printf "/%s/%s/%s/%s/%s" .root.Values.team .root.Values.service .root.Values.environment .item.resource .item.attribute -}}
{{- end }}
