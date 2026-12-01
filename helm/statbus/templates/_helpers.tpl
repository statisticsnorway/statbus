{{- define "statbus.image" -}}
{{ .root.Values.registry }}/statbus-{{ .name }}:{{ required "commitShort is required" .root.Values.commitShort }}
{{- end }}
{{- define "statbus.labels" -}}
app.kubernetes.io/part-of: statbus
app.kubernetes.io/component: {{ .name }}
{{- end }}
