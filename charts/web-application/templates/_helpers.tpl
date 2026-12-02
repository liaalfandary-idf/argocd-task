{{/*
Expand the name of the chart.
*/}}
{{- define "argocd-task.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Name of every resource: fullnameOverride, or naming.service ("nginx"). The namespace already
carries project, site and env, so the short service name is unique inside it.
Truncated at 63 chars because some Kubernetes name fields are limited to this (DNS naming spec).
*/}}
{{- define "argocd-task.fullname" -}}
{{- .Values.fullnameOverride | default .Values.naming.service | trunc 63 | trimSuffix "-" }}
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
app.kubernetes.io/instance: {{ .Release.Name }}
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
