{{/* Name prefix of the Argo CD components (the official chart's fullnameOverride) */}}
{{- define "argocd-local.fullname" -}}
{{- index .Values "argo-cd" "fullnameOverride" | default "argocd" -}}
{{- end }}
