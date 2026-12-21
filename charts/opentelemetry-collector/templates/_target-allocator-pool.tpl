{{- define "opentelemetry-collector.targetAllocatorPoolEnabled" -}}
{{- and .Values.targetAllocator.enabled (eq .Values.targetAllocator.collectionMode "statefulset") -}}
{{- end }}

{{- define "opentelemetry-collector.targetAllocatorPoolName" -}}
{{- $fullname := include "opentelemetry-collector.fullname" . -}}
{{- /* Reserve 11 characters for the pod's hyphen and numeric ordinal. */ -}}
{{- if gt (len $fullname) 44 -}}
  {{- $hash := printf "%s/%s" .Release.Name $fullname | sha256sum | trunc 8 -}}
  {{- $fullname = printf "%s-%s" ($fullname | trunc 35 | trimSuffix "-") $hash -}}
{{- end -}}
{{- printf "%s-ta-pool" $fullname -}}
{{- end }}

{{- define "opentelemetry-collector.targetAllocatorPoolSelector" -}}
app.kubernetes.io/name: {{ printf "%s-ta-pool" (include "opentelemetry-collector.name" . | trunc 55 | trimSuffix "-") }}
app.kubernetes.io/instance: {{ .Release.Name }}
component: statefulset-collector
opentelemetry.io/target-allocator-pool: "true"
{{- end }}

{{- define "opentelemetry-collector.targetAllocatorPoolBaseConfig" -}}
receivers:
  prometheus:
    target_allocator:
      endpoint: http://{{ include "opentelemetry-collector.fullname" . }}-targetallocator
      interval: 30s
      collector_id: ${env:MY_POD_NAME}
  {{- if ne (include "opentelemetry-collector.targetAllocatorPoolMonitored" .) "true" }}
  prometheus/self:
    config:
      scrape_configs:
        - job_name: opentelemetry-collector
          scrape_interval: {{ .Values.presets.collectorMetrics.scrapeInterval | default "30s" | quote }}
          static_configs:
            - targets:
                - {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "8888" "context" .) | quote }}
  {{- end }}
extensions:
  health_check:
    endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "13133" "context" .) | quote }}
processors:
  memory_limiter:
    {{- include "opentelemetry-collector.memoryLimiter" . | nindent 4 }}
service:
  extensions: [health_check]
  telemetry:
    logs:
      encoding: json
    metrics:
      readers:
        - pull:
            exporter:
              prometheus:
                host: ${env:MY_POD_IP}
                port: 8888
  pipelines:
    metrics:
      receivers:
        - prometheus
        {{- if ne (include "opentelemetry-collector.targetAllocatorPoolMonitored" .) "true" }}
        - prometheus/self
        {{- end }}
      processors: [memory_limiter]
      exporters: []
exporters: {}
{{- end }}

{{- define "opentelemetry-collector.targetAllocatorPoolConfig" -}}
{{- if or (ne .Values.mode "daemonset") .Values.collectorCRD.generate .Values.isWindows }}
  {{- fail "[ERROR] targetAllocator.collectionMode: statefulset requires a Helm-managed Linux DaemonSet." }}
{{- end }}
{{- if not .Values.configMap.create }}
  {{- fail "[ERROR] targetAllocator.collectionMode: statefulset requires configMap.create so Helm can remove Target Allocator integration from the agent." }}
{{- end }}
{{- if .Values.presets.kubernetesEvents.enabled }}
  {{- fail "[ERROR] Kubernetes events require a separate Deployment or StatefulSet. The Target Allocator pool collects metrics only." }}
{{- end }}
{{- $pool := .Values.targetAllocator.pool }}
{{- $base := include "opentelemetry-collector.targetAllocatorPoolBaseConfig" . | fromYaml }}
{{- $config := mustMergeOverwrite (deepCopy $base) (deepCopy ($pool.config | default dict)) }}
{{- if not $config.service.pipelines.metrics.exporters }}
  {{- $coralogix := .Values.presets.coralogixExporter }}
  {{- $coralogixPipelines := $coralogix.pipelines | default (list ($coralogix.pipeline | default "all")) }}
  {{- if and $coralogix.enabled (or (has "all" $coralogixPipelines) (has "metrics" $coralogixPipelines)) }}
    {{- $config = include "opentelemetry-collector.applyCoralogixExporterConfig" (dict "Values" . "config" $config) | fromYaml }}
  {{- end }}
  {{- $otlp := .Values.presets.otlpExporter }}
  {{- $otlpPipelines := $otlp.pipelines | default (list "all") }}
  {{- if and $otlp.enabled (or (has "all" $otlpPipelines) (has "metrics" $otlpPipelines)) }}
    {{- $values := deepCopy .Values }}
    {{- $_ := set $values "extraConfig" dict }}
    {{- $config = include "opentelemetry-collector.applyOtlpExporterConfig" (dict "Values" (dict "Values" $values) "config" $config) | fromYaml }}
  {{- end }}
{{- end }}
{{- if .Values.presets.deltaToCumulative.enabled }}
  {{- $config = include "opentelemetry-collector.applyDeltaToCumulativeConfig" (dict "Values" . "config" $config) | fromYaml }}
  {{- $config = include "opentelemetry-collector.applyMemoryLimiterProcessorAsFirst" (dict "config" $config) | fromYaml }}
{{- end }}
{{- if not $config.service.pipelines.metrics.exporters }}
  {{- fail "[ERROR] Configure metrics exporters with targetAllocator.pool.config or enable a metrics exporter preset." }}
{{- end }}
{{- range $name := keys $config.service.pipelines }}
  {{- if and (ne $name "metrics") (not (hasPrefix "metrics/" $name)) }}
    {{- fail (printf "[ERROR] targetAllocator.pool.config only supports metrics pipelines, got %s." $name) }}
  {{- end }}
{{- end }}
{{- range $name, $exporter := $config.exporters }}
  {{- if and (kindIs "map" $exporter) (kindIs "map" $exporter.sending_queue) $exporter.sending_queue.storage }}
    {{- fail (printf "[ERROR] Target Allocator pool exporter %s uses persistent queue storage. Configure an independent in-memory exporter under targetAllocator.pool.config." $name) }}
  {{- end }}
{{- end }}
{{- if not (has "prometheus" $config.service.pipelines.metrics.receivers) }}
  {{- fail "[ERROR] targetAllocator.pool.config.service.pipelines.metrics.receivers must include prometheus." }}
{{- end }}
{{- $_ := set $config.receivers.prometheus "target_allocator" $base.receivers.prometheus.target_allocator }}
{{- $_ := set $config.extensions "health_check" $base.extensions.health_check }}
{{- $_ := set $config.service "extensions" (prepend ($config.service.extensions | default list) "health_check" | uniq) }}
{{- if .Values.rewriteDeprecatedComponentNames }}
  {{- $config = include "opentelemetry-collector.rewriteDeprecatedComponentNames" (dict "config" $config "root" .) | fromYaml }}
{{- end }}
{{- tpl (toYaml $config) . }}
{{- end }}
