/* One color per entry in values.yaml `colors` (classes, not inline style="", so the strict CSP allows them) */
{{- range $i, $c := .Values.colors }}
.c{{ $i }} { color: {{ $c }}; }
{{- end }}
