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

{{/* All public hostnames of this site, space separated: the conventional one + extraHosts */}}
{{- define "argocd-task.hosts" -}}
{{- prepend (.Values.extraHosts | default list) (include "argocd-task.host" .) | uniq | join " " -}}
{{- end }}

{{/* The site-less hostname: {project}.{env}.{service}.localhost, without the env for prod.
     Only the active site routes it; see "argocd-task.routeHosts" */}}
{{- define "argocd-task.globalHost" -}}
{{- include "argocd-task.naming" . }}
{{- with .Values.naming }}
{{- if eq (toString .env) "prod" }}{{ .project }}.{{ .service }}.localhost
{{- else }}{{ .project }}.{{ .env }}.{{ .service }}.localhost
{{- end }}
{{- end }}
{{- end }}

{{/* "true" when this site is the active one (activeSite = naming.site) */}}
{{- define "argocd-task.isActive" -}}
{{- $a := required "values: activeSite is required (the site that serves the site-less hostname)" .Values.activeSite | toString }}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $a) }}
{{- fail (printf "values: activeSite=%q must be a lowercase DNS label (a-z, 0-9, \"-\")" $a) }}
{{- end }}
{{- eq $a (toString .Values.naming.site) }}
{{- end }}

{{/* Every public hostname nginx serves and the certificate covers: this site's hosts + the
     site-less one. Every site has the site-less one, active or not, so switching the active
     site only moves the Traefik route: no new certificate, no pod restart. */}}
{{- define "argocd-task.servedHosts" -}}
{{- include "argocd-task.hosts" . }} {{ include "argocd-task.globalHost" . }}
{{- end }}

{{/* The hostnames Traefik routes to this site: its own hosts, + the site-less one when active */}}
{{- define "argocd-task.routeHosts" -}}
{{- if eq (include "argocd-task.isActive" .) "true" }}
{{- include "argocd-task.servedHosts" . }}
{{- else }}
{{- include "argocd-task.hosts" . }}
{{- end }}
{{- end }}

{{/* Every DNS name this app answers to: the served public hosts + all in-cluster Service names.
     nginx's server_name uses this, and scripts/issue-tls-cert.sh reads it from the
     rendered chart to build the certificate SANs, so they can never drift apart. */}}
{{- define "argocd-task.dnsNames" -}}
{{- $svc := include "argocd-task.fullname" . -}}
{{- $ns := .Release.Namespace -}}
{{ include "argocd-task.servedHosts" . }} {{ $svc }} {{ $svc }}.{{ $ns }} {{ $svc }}.{{ $ns }}.svc {{ $svc }}.{{ $ns }}.svc.cluster.local
{{- end }}
