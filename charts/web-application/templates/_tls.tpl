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

{{/* Every public hostname the certificate covers: this site's hosts + the site-less one.
     Every site's certificate has the site-less one, active or not, so switching the active
     site never needs a new certificate. */}}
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

{{/* The in-cluster names of the Service: <svc>, <svc>.<ns>, <svc>.<ns>.svc, <svc>.<ns>.svc.cluster.local */}}
{{- define "argocd-task.serviceNames" -}}
{{- $svc := include "argocd-task.fullname" . -}}
{{- $ns := .Release.Namespace -}}
{{ $svc }} {{ $svc }}.{{ $ns }} {{ $svc }}.{{ $ns }}.svc {{ $svc }}.{{ $ns }}.svc.cluster.local
{{- end }}

{{/* Every DNS name the certificate covers: the served public hosts + the in-cluster Service names */}}
{{- define "argocd-task.dnsNames" -}}
{{ include "argocd-task.servedHosts" . }} {{ include "argocd-task.serviceNames" . }}
{{- end }}

{{/* nginx's server_name: the same names Traefik routes here + the in-cluster Service names.
     The site-less hostname is only here on the active site, so a standby site answers it
     with 421 (catch-all server). After a switch, a browser that still has an HTTP/2
     connection open to the old site (Traefik passthrough only routes new connections) gets
     421 and retries on a new connection, which Traefik routes to the new active site.
     scripts/issue-tls-cert.sh renders the chart as the active site, so this list equals dnsNames. */}}
{{- define "argocd-task.serverNames" -}}
{{ include "argocd-task.routeHosts" . }} {{ include "argocd-task.serviceNames" . }}
{{- end }}
