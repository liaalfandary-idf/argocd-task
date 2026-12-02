{{/*
Expand the name of the chart.
*/}}
{{- define "argocd-task.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "argocd-task.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "argocd-task.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "argocd-task.labels" -}}
helm.sh/chart: {{ include "argocd-task.chart" . }}
{{ include "argocd-task.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "argocd-task.selectorLabels" -}}
app.kubernetes.io/name: {{ include "argocd-task.name" . }}
app.kubernetes.io/instance: {{ include "argocd-task.fullname" . }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "argocd-task.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "argocd-task.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Template context for one site, so each template renders once per entry in .Values.sites.
Usage: {{- $ctx := dict }}{{- include "argocd-task.site" (list $ $name $site $ctx) }}
Fills $ctx like the root context, except .Values = top-level values merged with the
site's own values, and fullnameOverride = the site key (all resource names derive from it).
*/}}
{{- define "argocd-task.site" -}}
{{- $root := index . 0 }}{{- $name := index . 1 }}{{- $site := index . 2 }}{{- $ctx := index . 3 }}
{{- $values := mergeOverwrite (omit (deepCopy $root.Values) "sites") (deepCopy (default dict $site)) (dict "fullnameOverride" $name) }}
{{- $_ := set $ctx "Values" $values }}
{{- range $k := list "Release" "Chart" "Files" "Template" "Capabilities" }}
{{- $_ := set $ctx $k (index $root $k) }}
{{- end }}
{{- end }}
