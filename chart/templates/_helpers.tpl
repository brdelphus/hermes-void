{{/* Chart name and version as used by the chart label. */}}
{{- define "hermes-void.name" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "hermes-void.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "hermes-void.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "hermes-void.labels" -}}
helm.sh/chart: {{ include "hermes-void.chart" . }}
{{ include "hermes-void.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: agent
{{- end -}}

{{- define "hermes-void.selectorLabels" -}}
app.kubernetes.io/name: {{ include "hermes-void.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
Selector for the agent workload only. The bundled backends (firecrawl,
ollama, ...) share name+instance, so a Service selecting just those two
matches every pod of the release and `kubectl port-forward svc/...` picks a
random one. Component keeps the selector unambiguous.
*/}}
{{- define "hermes-void.agentSelectorLabels" -}}
{{ include "hermes-void.selectorLabels" . }}
app.kubernetes.io/component: agent
{{- end -}}

{{- define "hermes-void.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "hermes-void.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{- define "hermes-void.secretName" -}}
{{- printf "%s-env" (include "hermes-void.fullname" .) -}}
{{- end -}}

{{- define "hermes-void.pvcName" -}}
{{- if .Values.persistence.existingClaim -}}
{{- .Values.persistence.existingClaim -}}
{{- else -}}
{{- printf "%s-data" (include "hermes-void.fullname" .) -}}
{{- end -}}
{{- end -}}

{{- define "hermes-void.configPvcName" -}}
{{- if .Values.configPersistence.existingClaim -}}
{{- .Values.configPersistence.existingClaim -}}
{{- else -}}
{{- printf "%s-config" (include "hermes-void.fullname" .) -}}
{{- end -}}
{{- end -}}

{{- define "hermes-void.skillsPvcName" -}}
{{- if .Values.skillsPersistence.existingClaim -}}
{{- .Values.skillsPersistence.existingClaim -}}
{{- else -}}
{{- printf "%s-skills" (include "hermes-void.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
ConfigMap holding a profile's config.yaml / SOUL.md.
Args: dict "root" $ "name" <profile>
*/}}
{{- define "hermes-void.configMapName" -}}
{{- if eq .name "default" -}}
{{- printf "%s-config-seed" (include "hermes-void.fullname" .root) -}}
{{- else -}}
{{- printf "%s-config-seed-%s" (include "hermes-void.fullname" .root) .name -}}
{{- end -}}
{{- end -}}

{{/* Chart-managed Secret carrying a profile's .env (from profiles.<name>.env). */}}
{{- define "hermes-void.profileSecretName" -}}
{{- if eq .name "default" -}}
{{- printf "%s-env" (include "hermes-void.fullname" .root) -}}
{{- else -}}
{{- printf "%s-env-%s" (include "hermes-void.fullname" .root) .name -}}
{{- end -}}
{{- end -}}

{{/* ConfigMap carrying the prepare initContainer's bootstrap.sh. */}}
{{- define "hermes-void.bootstrapName" -}}
{{- printf "%s-bootstrap" (include "hermes-void.fullname" .) -}}
{{- end -}}

{{/*
ConfigMap the config-publisher sidecar writes the sanitized live config into.
The chart does not render this object on purpose: it is owned by the pod, so
`helm upgrade` cannot reset it to the chart's seed. Args: dict "root" $ "name" <profile>
*/}}
{{- define "hermes-void.publishedConfigMapName" -}}
{{- $base := default (printf "%s-config-live" (include "hermes-void.fullname" .root)) .root.Values.configPublish.configMapName -}}
{{- if eq .name "default" -}}
{{- $base -}}
{{- else -}}
{{- printf "%s-%s" $base .name -}}
{{- end -}}
{{- end -}}

{{/*
Where a profile's live config.yaml lands inside the publisher sidecar.
Args: dict "root" $ "name" <profile>
*/}}
{{- define "hermes-void.publishConfigPath" -}}
{{- if .root.Values.configPersistence.enabled -}}
{{- printf "/config/%s/config.yaml" .name -}}
{{- else if eq .name "default" -}}
{{- printf "/data/config.yaml" -}}
{{- else -}}
{{- printf "/data/profiles/%s/config.yaml" .name -}}
{{- end -}}
{{- end -}}

{{/* Hermes home inside the container for a profile. Args: dict "name" <profile> */}}
{{- define "hermes-void.profileHome" -}}
{{- if eq .name "default" -}}
/opt/data
{{- else -}}
{{- printf "/opt/data/profiles/%s" .name -}}
{{- end -}}
{{- end -}}

{{/*
Webapp renderer bundle: the path HERMES_WEBAPP_DIST names. It lives inside the
checkout on the data volume — the same tree the prepare initContainer builds
into — so the gateway serves it as a packaged bundle and never tries to build
one in the pod.
*/}}
{{- define "hermes-void.webappDist" -}}
/opt/data/hermes/src/apps/desktop/dist-webapp
{{- end -}}

{{/*
Secret name that holds a profile's .env: the external one if declared, else the
chart-managed one when inline env is set, else empty.
Args: dict "root" $ "name" <profile> "profile" <profile values>
*/}}
{{- define "hermes-void.profileSecretRef" -}}
{{- if .profile.existingSecret -}}
{{- .profile.existingSecret -}}
{{- else if .profile.env -}}
{{- include "hermes-void.profileSecretName" (dict "root" .root "name" .name) -}}
{{- end -}}
{{- end -}}

{{/*
Checksum of everything that shapes the pod, so upgrades roll it: per-profile
config/soul/secret, image tag, args, secrets and the skills volume settings.
*/}}
{{- define "hermes-void.podChecksum" -}}
{{- $profiles := dict -}}
{{- range $name, $p := .Values.profiles -}}
{{- $_ := set $profiles $name (printf "%s|%s|%s|%s" (default "" $p.config) (default "" $p.soul) (default "" $p.existingSecret) (toString $p.reseed)) -}}
{{- end -}}
{{- printf "%s|%s|%s|%s|%s|%s|%s" (toJson $profiles) .Values.image.tag (toString .Values.args) (toString .Values.secrets) (toJson .Values.skillsPersistence) (toJson .Values.configPersistence) (toJson .Values.configPublish) | sha256sum -}}
{{- end -}}

{{/*
OpenAI-compatible embedder endpoint for the Hy-Memory sidecar: the explicit
hyMemory.embedder.baseUrl, or the Ollama Service this chart renders.
*/}}
{{- define "hermes-void.hyMemoryEmbedderUrl" -}}
{{- $url := .Values.hyMemory.embedder.baseUrl -}}
{{- if not $url -}}
{{- $url = printf "http://%s-ollama:11434" (include "hermes-void.fullname" .) -}}
{{- end -}}
{{- if hasSuffix "/v1" $url -}}
{{- $url -}}
{{- else -}}
{{- printf "%s/v1" $url -}}
{{- end -}}
{{- end -}}
