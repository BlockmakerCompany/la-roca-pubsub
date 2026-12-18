{{/*
Expand the name of the chart.
*/}}
{{- define "la-roca-pubsub.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create a default fully qualified app name.

We deliberately return the release name (matching the pre-existing resource
names) so that chart upgrades remain non-breaking.
*/}}
{{- define "la-roca-pubsub.fullname" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Common labels
*/}}
{{- define "la-roca-pubsub.labels" -}}
helm.sh/chart: {{ include "la-roca-pubsub.name" . }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ include "la-roca-pubsub.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}
