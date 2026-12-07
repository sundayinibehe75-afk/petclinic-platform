{{/*
=============================================================================
Template helpers for petclinic-service (PETPLAT-107).
=============================================================================

WHY A "services:" MAP (petclinic.values)
---------------------------------------
Every release is installed with two values files:

  helm upgrade --install customers-service helm/petclinic-service/ \
    -f helm-values/customers-service.yaml \
    -f helm-values/prod.yaml

Helm merges them in order, so prod.yaml wins over the service file. But
prod.yaml is the SAME file for all 8 services, so a top-level key in it
(e.g. replicaCount: 2) would apply to every service alike. Prod needs
different settings per service (api-gateway HPA 2-6, customers 2-4,
genai 1-3; 2 replicas for six services, 1 for genai/admin; PDB on six).

So the env file carries a map keyed by service name:

  services:
    api-gateway:
      replicaCount: 2
      autoscaling: {enabled: true, minReplicas: 2, maxReplicas: 6}

"petclinic.values" takes the normal merged .Values and lays
.Values.services.<name> (where <name> is this release's .Values.name) on
top of it. Only the entry for this service is used; the rest are ignored.
Every template starts with:

  {{- $v := include "petclinic.values" . | fromYaml }}

and reads $v instead of .Values.

Result: values.yaml < {service}.yaml < {env}.yaml < {env}.yaml services.<name>

Limitation: mergeOverwrite does not copy "empty" values (false, 0, "") over
non-empty ones. An entry in services: can turn something ON or set a
number, not turn it OFF. So the env file keeps features off at the top
level (autoscaling.enabled: false) and switches them on per service.
Lists (env, secrets, initContainers) are replaced, not appended.
*/}}
{{- define "petclinic.values" -}}
{{- $override := get (.Values.services | default dict) (.Values.name | toString) | default dict -}}
{{- $merged := mergeOverwrite (deepCopy .Values) (deepCopy $override) -}}
{{- toYaml $merged -}}
{{- end -}}

{{/*
Service name: used for all resource names, the selector and in-cluster DNS
(config-server:8888 ...). Comes from .Values.name, not the release name,
because ArgoCD names releases "{service}-{env}".
Called with the merged values ($v).
*/}}
{{- define "petclinic.name" -}}
{{- required "values: name (the service name) is required" .name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Namespace: .Values.namespace from the env file, else the release namespace.
Called with (dict "v" $v "root" $).
*/}}
{{- define "petclinic.namespace" -}}
{{- .v.namespace | default .root.Release.Namespace -}}
{{- end -}}

{{/*
Selector labels. Only app.kubernetes.io/name, exactly as in the pre-Helm
manifests (k8s/base/): selectors are immutable, so keeping them identical
lets the existing Deployments be updated in place.
Called with the merged values ($v).
*/}}
{{- define "petclinic.selectorLabels" -}}
app.kubernetes.io/name: {{ include "petclinic.name" . }}
{{- end -}}

{{/*
Kubernetes recommended labels (app.kubernetes.io/*) plus helm.sh/chart.
Called with (dict "v" $v "root" $).
*/}}
{{- define "petclinic.labels" -}}
{{ include "petclinic.selectorLabels" .v }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/version: {{ .v.image.tag | toString | trunc 63 | quote }}
app.kubernetes.io/component: {{ .v.component }}
app.kubernetes.io/part-of: petclinic
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .root.Chart.Name .root.Chart.Version | replace "+" "_" }}
{{- end -}}

{{/*
Full image reference: {registry}/{name}:{tag}
registry comes from helm-values/{env}.yaml, name and tag from
helm-values/{service}.yaml.
Called with the merged values ($v).
*/}}
{{- define "petclinic.image" -}}
{{- $registry := required "values: image.registry is required (set it in helm-values/{env}.yaml)" .image.registry -}}
{{- $name := required "values: image.name is required (set it in helm-values/{service}.yaml)" .image.name -}}
{{- printf "%s/%s:%s" $registry $name (.image.tag | toString) -}}
{{- end -}}

{{/*
HTTP probe block. Called with a probe map (path, periodSeconds, ...).
initialDelaySeconds is rendered only when set.
*/}}
{{- define "petclinic.probe" -}}
httpGet:
  path: {{ .path }}
  port: http
{{- with .initialDelaySeconds }}
initialDelaySeconds: {{ . }}
{{- end }}
periodSeconds: {{ .periodSeconds }}
timeoutSeconds: {{ .timeoutSeconds }}
failureThreshold: {{ .failureThreshold }}
{{- end -}}
