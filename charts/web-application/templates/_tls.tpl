{{/* Name of the TLS Secret nginx serves */}}
{{- define "argocd-task.tlsSecretName" -}}
{{- .Values.tls.secretName | default (printf "%s-tls" (include "argocd-task.fullname" .)) -}}
{{- end }}

{{/* The naming values, checked once: each must be a lowercase DNS label */}}
{{- define "argocd-task.naming" -}}
{{- range $key := list "project" "service" "site" "env" }}
{{- $v := required (printf "values: naming.%s is required" $key) (index $.Values.naming $key) | toString }}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $v) }}
{{- fail (printf "values: naming.%s=%q must be a lowercase DNS label (a-z, 0-9, \"-\")" $key $v) }}
{{- end }}
{{- end }}
{{- end }}

{{/* The namespace the convention expects: {project}-{service}-{site}-{env} */}}
{{- define "argocd-task.expectedNamespace" -}}
{{- include "argocd-task.naming" . }}
{{- with .Values.naming }}{{ .project }}-{{ .service }}-{{ .site }}-{{ .env }}{{ end }}
{{- end }}

{{/* The public hostname: {project}.{env}.{service}.{site}.localhost, without the env for prod */}}
{{- define "argocd-task.host" -}}
{{- include "argocd-task.naming" . }}
{{- with .Values.naming }}
{{- if eq (toString .env) "prod" }}{{ .project }}.{{ .service }}.{{ .site }}.localhost
{{- else }}{{ .project }}.{{ .env }}.{{ .service }}.{{ .site }}.localhost
{{- end }}
{{- end }}
{{- end }}

{{/* All public hostnames, space separated: the conventional one + extraHosts */}}
{{- define "argocd-task.hosts" -}}
{{- prepend (.Values.extraHosts | default list) (include "argocd-task.host" .) | uniq | join " " -}}
{{- end }}

{{/* Every DNS name this app answers to: the public hosts + all in-cluster Service names.
     nginx's server_name uses this, and scripts/issue-tls-cert.sh reads it from the
     rendered chart to build the certificate SANs, so they can never drift apart. */}}
{{- define "argocd-task.dnsNames" -}}
{{- $svc := include "argocd-task.fullname" . -}}
{{- $ns := .Release.Namespace -}}
{{ include "argocd-task.hosts" . }} {{ $svc }} {{ $svc }}.{{ $ns }} {{ $svc }}.{{ $ns }}.svc {{ $svc }}.{{ $ns }}.svc.cluster.local
{{- end }}
