<!DOCTYPE html>
<html lang="en">
  <head>
    <meta charset="utf-8">
    <title>{{ .Values.page.title | html }}</title>
    <link rel="stylesheet" href="/styles.css">
  </head>
  <body>
    {{- range $i, $subject := .Values.subjects }}
    <h1 class="c{{ mod $i (len $.Values.colors) }}">Hello {{ $subject | html }}</h1>
    {{- end }}
  </body>
</html>
