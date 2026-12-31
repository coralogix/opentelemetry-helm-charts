{{/*
Default memory limiter configuration for OpenTelemetry Collector based on k8s resource limits.
*/}}
{{- define "opentelemetry-collector.memoryLimiter" -}}
# check_interval is the time between measurements of memory usage.
check_interval: 5s

# By default limit_mib is set to 80% of ".Values.resources.limits.memory"
limit_percentage: 80

# By default spike_limit_mib is set to 25% of ".Values.resources.limits.memory"
spike_limit_percentage: 25
{{- end }}

{{/*
Merge user supplied config into memory limiter config.
*/}}
{{- define "opentelemetry-collector.baseConfig" -}}
  {{- $processorsConfig := get .Values.config "processors" }}
  {{- if not $processorsConfig.memory_limiter }}
  {{-   $_ := set $processorsConfig "memory_limiter" (include "opentelemetry-collector.memoryLimiter" . | fromYaml) }}
  {{- end }}

  {{- if .Values.useGOMEMLIMIT }}
    {{- if (((.Values.config).service).extensions) }}
      {{- $_ := set .Values.config.service "extensions" (without .Values.config.service.extensions "memory_ballast") }}
    {{- end}}
    {{- $_ := unset (.Values.config.extensions) "memory_ballast" }}
  {{- else }}
    {{- $memoryBallastConfig := get .Values.config.extensions "memory_ballast" }}
    {{- if or (not $memoryBallastConfig) (not $memoryBallastConfig.size_in_percentage) }}
    {{-   $_ := set $memoryBallastConfig "size_in_percentage" 40 }}
    {{- end }}
  {{- end }}

  {{- /* Override health_check endpoint based on distribution */ -}}
  {{- $healthCheckConfig := get .Values.config.extensions "health_check" }}
  {{- if $healthCheckConfig }}
  {{-   $_ := set $healthCheckConfig "endpoint" (include "opentelemetry-collector.healthCheckEndpoint" .) }}
  {{- end }}

  {{- .Values.config | toYaml }}
{{- end }}

{{/*
Minimal collector config for the supervisor preset.
*/}}
{{- define "opentelemetry-collector.supervisorCollectorConfig" -}}
receivers:
  nop:
exporters:
  nop:
extensions:
  health_check:
    endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "13133" "context" .) | quote }}
service:
  extensions:
    - health_check
  telemetry:
    logs:
      encoding: json
  pipelines:
    traces:
      receivers: [nop]
      exporters: [nop]
    metrics:
      receivers: [nop]
      exporters: [nop]
    logs:
      receivers: [nop]
      exporters: [nop]

{{- end }}

{{/*
Calculate exporter suffix from endpoint configuration.
Returns the endpoint name if provided, otherwise sanitizes the domain.
*/}}
{{- define "opentelemetry-collector.getExporterSuffix" -}}
{{- if .name }}
{{- .name }}
{{- else }}
{{- .domain | replace "https://" "" | replace "http://" "" | replace ":" "_" | replace "/" "_" | replace "." "_" }}
{{- end }}
{{- end }}

{{/*
Build Coralogix distribution header value.
Usage: {{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" .Values.distribution "version" .Values.global.version) }}
*/}}
{{- define "opentelemetry-collector.coralogixDistribution" -}}
{{- $distribution := .distribution | default "" -}}
{{- $version := .version | default "" -}}
{{- $name := "helm-otel-integration" -}}
{{- if eq $distribution "ecs" -}}
  {{- $name = "ecs-ec2-integration" -}}
{{- else if eq $distribution "standalone" -}}
  {{- $name = "helm-otel-standalone" -}}
{{- else if eq $distribution "macos" -}}
  {{- $name = "helm-otel-macos" -}}
{{- end -}}
{{- printf "%s/%s" $name $version -}}
{{- end }}

{{/*
Infer cloud provider from distribution.
Returns: "aws", "azure", "gcp", "on-prem", or "" (empty string if no match)
Resolution order: topLevelProvider → explicitProvider (preset) → inferred from distribution
Usage: {{ include "opentelemetry-collector.inferProvider" (dict "distribution" .Values.distribution "topLevelProvider" .Values.provider "explicitProvider" .Values.presets.resourceDetection.provider) }}
*/}}
{{- define "opentelemetry-collector.inferProvider" -}}
{{- $distribution := .distribution | default "" }}
{{- $topLevelProvider := .topLevelProvider | default "" }}
{{- if eq $topLevelProvider "on_prem" }}
  {{- "on-prem" }}
{{- else }}
  {{- $inferredProvider := "" }}
  {{- if or (hasPrefix "eks" $distribution) (eq $distribution "ecs") }}
    {{- $inferredProvider = "aws" }}
  {{- else if hasPrefix "gke" $distribution }}
    {{- $inferredProvider = "gcp" }}
  {{- else if hasPrefix "aks" $distribution }}
    {{- $inferredProvider = "azure" }}
  {{- end }}
  {{- $explicitProvider := .explicitProvider | default "" }}
  {{- if ne $topLevelProvider "" }}
    {{- $topLevelProvider }}
  {{- else if ne $explicitProvider "" }}
    {{- $explicitProvider }}
  {{- else }}
    {{- $inferredProvider }}
  {{- end }}
{{- end }}
{{- end }}

{{/*
Build config file for daemonset OpenTelemetry Collector
*/}}
{{- define "opentelemetry-collector.daemonsetConfig" -}}
{{- $values := deepCopy .Values }}
{{- $data := dict "Values" $values | mustMergeOverwrite (deepCopy .) }}
{{- $config := include "opentelemetry-collector.baseConfig" $data | fromYaml }}
{{- if .Values.presets.ecsLogsCollection.enabled }}
{{- $config = (include "opentelemetry-collector.applyEcsLogsCollectionConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.logsCollection.enabled }}
{{- $config = (include "opentelemetry-collector.applyLogsCollectionConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- if .Values.presets.logsCollection.reduceLogAttributes.enabled }}
{{- $config = (include "opentelemetry-collector.applyLogsCollectionReduceAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- end }}
{{- if .Values.presets.macosSystemLogs.enabled }}
{{- $config = (include "opentelemetry-collector.applyMacosSystemLogsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.filelogMulti.enabled }}
{{- $config = (include "opentelemetry-collector.applyFilelogMultiConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.mysql.metrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyMysqlConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.hostMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyHostMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubeletMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubeletMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubernetesAttributes.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubernetesExtraMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesExtraMetrics" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubernetesApiServerMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesApiServerMetrics" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubeletPrometheusMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubeletPrometheusMetrics" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.k8sControlPlaneMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyK8sControlPlaneMetrics" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.clusterMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyClusterMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.deltaToCumulative.enabled }}
{{- $config = (include "opentelemetry-collector.applyDeltaToCumulativeConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.metadata.enabled }}
{{- $config = (include "opentelemetry-collector.applyMetadataConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.spanMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applySpanMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.targetAllocator.enabled }}
{{- $config = (include "opentelemetry-collector.applyTargetAllocatorConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.spanMetricsMulti.enabled }}
{{- $config = (include "opentelemetry-collector.applySpanMetricsMultiConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- $config = (include "opentelemetry-collector.applySpanMetricsSanitizationIfEnabled" (dict "Values" $data "config" $config) | fromYaml) }}
{{- if .Values.presets.kubernetesResources.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesResourcesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.hostEntityEvents.enabled }}
{{- $config = (include "opentelemetry-collector.applyHostEntityEventsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.reduceResourceAttributes.enabled }}
{{- $config = (include "opentelemetry-collector.applyReduceResourceAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if and (.Values.presets.fleetManagement.enabled) (not .Values.presets.fleetManagement.supervisor.enabled) }}
{{- $config = (include "opentelemetry-collector.applyFleetManagementConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if and (.Values.presets.k8sResourceAttributes.enabled) }}
{{- $config = (include "opentelemetry-collector.applyK8sResourceAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.semconv.enabled }}
{{- $config = (include "opentelemetry-collector.applySemconvConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.dbSemConv.enabled }}
{{- $config = (include "opentelemetry-collector.applyDbSemConvConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.transactions.enabled }}
{{- $config = (include "opentelemetry-collector.applyTransactionsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.extraConfig }}
{{- $config = (include "opentelemetry-collector.applyExtraConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.collectorMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyCollectorMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.prometheusMulti.enabled }}
{{- $config = (include "opentelemetry-collector.applyPrometheusMultiConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.prometheusAnnotationDiscovery.enabled }}
{{- $config = (include "opentelemetry-collector.applyPrometheusAnnotationDiscoveryConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.jaegerReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyJaegerReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.zipkinReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyZipkinReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.awsecscontainermetricsdReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyAwsecsContainerMetricsdReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.journaldReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyJournaldReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.windowsEventLog.enabled }}
{{- $config = (include "opentelemetry-collector.applyWindowsEventLogReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.iisReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyIisReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.iisLogs.enabled }}
{{- $config = (include "opentelemetry-collector.applyIisLogsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.systemdReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applySystemdReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.profilesCollection.enabled }}
{{- $config = (include "opentelemetry-collector.applyProfilesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if or .Values.presets.pprofReceiver.pull.enabled .Values.presets.pprofReceiver.push.enabled .Values.presets.pprofReceiver.self.enabled }}
{{- $config = (include "opentelemetry-collector.applyPprofReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.ebpfProfiler.enabled }}
{{- $config = (include "opentelemetry-collector.applyEbpfProfilerConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.ecsAttributesContainerLogs.enabled }}
{{- $config = (include "opentelemetry-collector.applyEcsAttributesContainerLogsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if and (.Values.presets.profilesK8sAttributes.enabled) (.Values.presets.profilesCollection.enabled) }}
{{- $config = (include "opentelemetry-collector.applyProfilesK8sAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.profilesAnnotationFilter.enabled }}
{{- $config = (include "opentelemetry-collector.applyProfilesAnnotationFilterConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.resourceDetection.enabled }}
{{- $config = (include "opentelemetry-collector.applyResourceDetectionConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- /* Apply load balancing after profiles so profiles pipeline exists when wiring exporters */ -}}
{{- if .Values.presets.loadBalancing.enabled }}
{{- $config = (include "opentelemetry-collector.applyLoadBalancingConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.coralogixExporter.enabled }}
{{- $config = (include "opentelemetry-collector.applyCoralogixExporterConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.otlpExporter.enabled }}
{{- $config = (include "opentelemetry-collector.applyOtlpExporterConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.otlpReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyOtlpReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.awsecscontainermetricsdReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyAwsecsContainerMetricsdReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.journaldReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyJournaldReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.windowsEventLog.enabled }}
{{- $config = (include "opentelemetry-collector.applyWindowsEventLogReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.iisReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyIisReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.iisLogs.enabled }}
{{- $config = (include "opentelemetry-collector.applyIisLogsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.systemdReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applySystemdReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.statsdReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyStatsdReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.zpages.enabled }}
{{- $config = (include "opentelemetry-collector.applyZpagesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.pprof.enabled }}
{{- $config = (include "opentelemetry-collector.applyPprofConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.headSampling.enabled }}
{{- $config = (include "opentelemetry-collector.applyHeadSamplingConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if eq .Values.distribution "eks/fargate" }}
{{- $config = (include "opentelemetry-collector.applyEksFargateConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- $config = (include "opentelemetry-collector.applyRoutingProcessorAsLast" (dict "Values" $data "config" $config) | fromYaml) }}
{{- $config = (include "opentelemetry-collector.applyMemoryLimiterProcessorAsFirst" (dict "Values" $data "config" $config) | fromYaml) }}
{{- if (.Values.presets.logsCollection.postgresql | default dict).enabled }}
{{- $config = include "opentelemetry-collector.applyPostgresqlStderrConfig" (dict "root" . "config" $config) | fromYaml }}
{{- end }}
{{- $config = (include "opentelemetry-collector.assertProfilesExporter" (dict "Values" $data "config" $config) | fromYaml) }}
{{- $config = (include "opentelemetry-collector.removeEmptyPipelines" (dict "config" $config) | fromYaml) }}
{{- $supervisorEnabled := and (.Values.presets.fleetManagement.enabled) (.Values.presets.fleetManagement.supervisor.enabled) }}
{{- if and ($supervisorEnabled) (.Values.presets.fleetManagement.supervisor.minimalCollectorConfig) }}
{{- $config = include "opentelemetry-collector.supervisorCollectorConfig" . | fromYaml }}
{{- end }}
{{- if .Values.rewriteDeprecatedComponentNames }}
{{- $config = (include "opentelemetry-collector.rewriteDeprecatedComponentNames" (dict "config" $config "root" .) | fromYaml) }}
{{- end }}
{{- tpl (toYaml $config) . }}
{{- end }}

{{/*
Build config file for deployment OpenTelemetry Collector
*/}}
{{- define "opentelemetry-collector.deploymentConfig" -}}
{{- $values := deepCopy .Values }}
{{- $data := dict "Values" $values | mustMergeOverwrite (deepCopy .) }}
{{- $config := include "opentelemetry-collector.baseConfig" $data | fromYaml }}
{{- if eq .Values.distribution "eks/fargate" }}
{{- $config = (include "opentelemetry-collector.applyEksFargateConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.ecsLogsCollection.enabled }}
{{- $config = (include "opentelemetry-collector.applyEcsLogsCollectionConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.logsCollection.enabled }}
{{- $config = (include "opentelemetry-collector.applyLogsCollectionConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- if .Values.presets.logsCollection.reduceLogAttributes.enabled }}
{{- $config = (include "opentelemetry-collector.applyLogsCollectionReduceAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- end }}
{{- if .Values.presets.macosSystemLogs.enabled }}
{{- $config = (include "opentelemetry-collector.applyMacosSystemLogsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.filelogMulti.enabled }}
{{- $config = (include "opentelemetry-collector.applyFilelogMultiConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.mysql.metrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyMysqlConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.hostMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyHostMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubeletMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubeletMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubernetesAttributes.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.profilesCollection.enabled }}
{{- $config = (include "opentelemetry-collector.applyProfilesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if or .Values.presets.pprofReceiver.pull.enabled .Values.presets.pprofReceiver.push.enabled .Values.presets.pprofReceiver.self.enabled }}
{{- $config = (include "opentelemetry-collector.applyPprofReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.ebpfProfiler.enabled }}
{{- $config = (include "opentelemetry-collector.applyEbpfProfilerConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if and (.Values.presets.profilesK8sAttributes.enabled) (.Values.presets.profilesCollection.enabled) }}
{{- $config = (include "opentelemetry-collector.applyProfilesK8sAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.profilesAnnotationFilter.enabled }}
{{- $config = (include "opentelemetry-collector.applyProfilesAnnotationFilterConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.resourceDetection.enabled }}
{{- $config = (include "opentelemetry-collector.applyResourceDetectionConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubernetesEvents.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesEventsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.clusterMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyClusterMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubernetesExtraMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesExtraMetrics" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubernetesApiServerMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesApiServerMetrics" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.kubeletPrometheusMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubeletPrometheusMetrics" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.metadata.enabled }}
{{- $config = (include "opentelemetry-collector.applyMetadataConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.spanMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applySpanMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.loadBalancing.enabled }}
{{- $config = (include "opentelemetry-collector.applyLoadBalancingConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.coralogixExporter.enabled }}
{{- $config = (include "opentelemetry-collector.applyCoralogixExporterConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.otlpExporter.enabled }}
{{- $config = (include "opentelemetry-collector.applyOtlpExporterConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.targetAllocator.enabled }}
{{- $config = (include "opentelemetry-collector.applyTargetAllocatorConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.spanMetricsMulti.enabled }}
{{- $config = (include "opentelemetry-collector.applySpanMetricsMultiConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- $config = (include "opentelemetry-collector.applySpanMetricsSanitizationIfEnabled" (dict "Values" $data "config" $config) | fromYaml) }}
{{- if .Values.presets.kubernetesResources.enabled }}
{{- $config = (include "opentelemetry-collector.applyKubernetesResourcesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.hostEntityEvents.enabled }}
{{- $config = (include "opentelemetry-collector.applyHostEntityEventsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.reduceResourceAttributes.enabled }}
{{- $config = (include "opentelemetry-collector.applyReduceResourceAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if and (.Values.presets.fleetManagement.enabled) (not .Values.presets.fleetManagement.supervisor.enabled) }}
{{- $config = (include "opentelemetry-collector.applyFleetManagementConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.k8sResourceAttributes.enabled }}
{{- $config = (include "opentelemetry-collector.applyK8sResourceAttributesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.semconv.enabled }}
{{- $config = (include "opentelemetry-collector.applySemconvConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.dbSemConv.enabled }}
{{- $config = (include "opentelemetry-collector.applyDbSemConvConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.transactions.enabled }}
{{- $config = (include "opentelemetry-collector.applyTransactionsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.dbMonitoring.enabled }}
{{- $config = (include "opentelemetry-collector.applyDbMonitoringConfig" (dict "root" . "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.extraConfig }}
{{- $config = (include "opentelemetry-collector.applyExtraConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.headSampling.enabled }}
{{- $config = (include "opentelemetry-collector.applyHeadSamplingConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.collectorMetrics.enabled }}
{{- $config = (include "opentelemetry-collector.applyCollectorMetricsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.prometheusMulti.enabled }}
{{- $config = (include "opentelemetry-collector.applyPrometheusMultiConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.prometheusAnnotationDiscovery.enabled }}
{{- $config = (include "opentelemetry-collector.applyPrometheusAnnotationDiscoveryConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.jaegerReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyJaegerReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.zipkinReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyZipkinReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.journaldReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyJournaldReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.windowsEventLog.enabled }}
{{- $config = (include "opentelemetry-collector.applyWindowsEventLogReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.iisReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyIisReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.iisLogs.enabled }}
{{- $config = (include "opentelemetry-collector.applyIisLogsConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.systemdReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applySystemdReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.otlpReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyOtlpReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.statsdReceiver.enabled }}
{{- $config = (include "opentelemetry-collector.applyStatsdReceiverConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.zpages.enabled }}
{{- $config = (include "opentelemetry-collector.applyZpagesConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- if .Values.presets.pprof.enabled }}
{{- $config = (include "opentelemetry-collector.applyPprofConfig" (dict "Values" $data "config" $config) | fromYaml) }}
{{- end }}
{{- $config = (include "opentelemetry-collector.applyRoutingProcessorAsLast" (dict "Values" $data "config" $config) | fromYaml) }}
{{- $config = (include "opentelemetry-collector.applyMemoryLimiterProcessorAsFirst" (dict "Values" $data "config" $config) | fromYaml) }}
{{- $config = (include "opentelemetry-collector.assertProfilesExporter" (dict "Values" $data "config" $config) | fromYaml) }}
{{- $config = (include "opentelemetry-collector.removeEmptyPipelines" (dict "config" $config) | fromYaml) }}
{{- $supervisorEnabled := and (.Values.presets.fleetManagement.enabled) (.Values.presets.fleetManagement.supervisor.enabled) }}
{{- if and ($supervisorEnabled) (.Values.presets.fleetManagement.supervisor.minimalCollectorConfig) }}
{{- $config = include "opentelemetry-collector.supervisorCollectorConfig" .  | fromYaml }}
{{- end }}
{{- if .Values.rewriteDeprecatedComponentNames }}
{{- $config = (include "opentelemetry-collector.rewriteDeprecatedComponentNames" (dict "config" $config "root" .) | fromYaml) }}
{{- end }}
{{- tpl (toYaml $config) . }}
{{- end }}

{{/* Remove pipelines with no input or output after all presets and extraConfig are applied. */}}
{{- define "opentelemetry-collector.assertProfilesExporter" -}}
{{- if and .Values.Values.presets.profilesAnnotationFilter.enabled .Values.Values.presets.profilesCollection.enabled }}
{{- $profilesPipeline := index .config.service.pipelines "profiles" }}
{{- if or (not $profilesPipeline) (not (index $profilesPipeline "exporters")) }}
{{- fail "[ERROR] presets.profilesAnnotationFilter: the profiles pipeline has no exporter. Enable an exporter for the profiles signal (e.g. presets.coralogixExporter with profiles in its pipelines), otherwise the filter would be silently dropped" }}
{{- end }}
{{- end }}
{{- .config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.removeEmptyPipelines" -}}
{{- $config := deepCopy .config -}}
{{- if and $config.service $config.service.pipelines }}
  {{- $pipelinesToRemove := list }}
  {{- range $pipelineName, $pipeline := $config.service.pipelines }}
    {{- $exporters := default (list) $pipeline.exporters }}
    {{- $receivers := default (list) $pipeline.receivers }}
    {{- if or (eq (len $exporters) 0) (eq (len $receivers) 0) }}
      {{- $pipelinesToRemove = append $pipelinesToRemove $pipelineName }}
    {{- end }}
  {{- end }}
  {{- range $pipelineName := $pipelinesToRemove }}
    {{- $_ := unset $config.service.pipelines $pipelineName }}
  {{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyRoutingProcessorAsLast" -}}
{{- $config := .config }}
{{- if and ($config.service.pipelines.logs) (has "routing" $config.service.pipelines.logs.processors) }}
{{- $_ := set $config.service.pipelines.logs "processors" (without $config.service.pipelines.logs.processors "routing" | uniq)  }}
{{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "routing" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.metrics) (has "routing" $config.service.pipelines.metrics.processors) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (without $config.service.pipelines.metrics.processors "routing" | uniq)  }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "routing" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.traces) (has "routing" $config.service.pipelines.traces.processors) }}
{{- $_ := set $config.service.pipelines.traces "processors" (without $config.service.pipelines.traces.processors "routing" | uniq)  }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "routing" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.profiles) (has "routing" $config.service.pipelines.profiles.processors) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (without $config.service.pipelines.profiles.processors "routing" | uniq)  }}
{{- $_ := set $config.service.pipelines.profiles "processors" (append $config.service.pipelines.profiles.processors "routing" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyMemoryLimiterProcessorAsFirst" -}}
{{- $config := .config }}
{{- if and ($config.service.pipelines.logs) (has "memory_limiter" $config.service.pipelines.logs.processors) }}
{{- $_ := set $config.service.pipelines.logs "processors" (without $config.service.pipelines.logs.processors "memory_limiter" | uniq)  }}
{{- $_ := set $config.service.pipelines.logs "processors" (prepend $config.service.pipelines.logs.processors "memory_limiter" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.metrics) (has "memory_limiter" $config.service.pipelines.metrics.processors) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (without $config.service.pipelines.metrics.processors "memory_limiter" | uniq)  }}
{{- $_ := set $config.service.pipelines.metrics "processors" (prepend $config.service.pipelines.metrics.processors "memory_limiter" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.traces) (has "memory_limiter" $config.service.pipelines.traces.processors) }}
{{- $_ := set $config.service.pipelines.traces "processors" (without $config.service.pipelines.traces.processors "memory_limiter" | uniq)  }}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "memory_limiter" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.profiles) (has "memory_limiter" $config.service.pipelines.profiles.processors) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (without $config.service.pipelines.profiles.processors "memory_limiter" | uniq)  }}
{{- $_ := set $config.service.pipelines.profiles "processors" (prepend $config.service.pipelines.profiles.processors "memory_limiter" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyTargetAllocatorConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.targetAllocatorConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "prometheus" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.targetAllocatorConfig" -}}
receivers:
  prometheus:
    config:
      scrape_configs:
      - job_name: opentelemetry-collector
        scrape_interval: 30s
        static_configs:
          - targets:
              - {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "8888" "context" $) | quote }}
    target_allocator:
      endpoint: http://{{ include "opentelemetry-collector.fullname" . }}-targetallocator
      interval: 30s
      collector_id: ${env:MY_POD_NAME}
{{- end }}

{{- define "opentelemetry-collector.applyHostMetricsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.hostMetricsConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "hostmetrics" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyExtraConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.extraConfig" .Values | fromYaml) .config }}

{{- range $pipelineType, $pipeline := .Values.Values.extraConfig.service.pipelines }}
  {{- range $componentType, $components := $pipeline }}
    {{- if $config.service.pipelines }}
      {{- if not (hasKey $config.service.pipelines $pipelineType) }}
        {{- fail (printf "Cannot create new pipeline %q with extraConfig please use config.service.pipelines" $pipelineType) }}
      {{- end }}
      {{- $pipeline := index $config.service.pipelines $pipelineType }}
      {{- $existingComponents := index $pipeline $componentType | default list }}
      {{- range $component := $components }}
        {{- if has $component $existingComponents }}
          {{- fail (printf "Pipeline %q already contains component %q of type %q" $pipelineType $component $componentType) }}
        {{- end }}
      {{- end }}
      {{- $_ := set $pipeline $componentType (concat $existingComponents $components) }}
    {{- end }}
  {{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.extraConfig" -}}
{{- $extraReceivers := .Values.extraConfig.receivers }}
{{- $extraProcessors := .Values.extraConfig.processors }}
{{- $extraExporters := .Values.extraConfig.exporters }}
{{- $extraConnectors := .Values.extraConfig.connectors }}

{{- if $extraProcessors }}
processors:
{{- $extraProcessors | toYaml | nindent 2 }}
{{- end }}

{{- if $extraExporters }}
exporters:
{{- $extraExporters | toYaml | nindent 2 }}
{{- end }}

{{- if $extraReceivers }}
receivers:
{{- $extraReceivers | toYaml | nindent 2 }}
{{- end }}

{{- if $extraConnectors }}
connectors:
{{- $extraConnectors | toYaml | nindent 2 }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.hostMetricsConfig" -}}
{{- $usesSelectiveHostMounts := and .Values.presets.hardenedMode.enabled (not .Values.isWindows) (ne .Values.distribution "ecs") (ne .Values.distribution "standalone") (ne .Values.distribution "macos") -}}
receivers:
  hostmetrics:
    {{- if and (not .Values.isWindows) (ne .Values.distribution "macos") }}
    {{- if or (eq .Values.distribution "ecs") (eq .Values.distribution "standalone") }}
    root_path: /
    {{- else }}
    root_path: /hostfs
    {{- end }}
    {{- end }}
    {{- if .Values.presets.hostMetrics.collectionInterval }}
    collection_interval: "{{ .Values.presets.hostMetrics.collectionInterval }}"
    {{- else }}
    collection_interval: 10s
    {{- end }}
    scrapers:
        cpu:
          metrics:
            system.cpu.time:
              attributes: {{ .Values.presets.hostMetrics.cpuAttributes | toJson }}
            system.cpu.utilization:
              enabled: true
              attributes: {{ .Values.presets.hostMetrics.cpuAttributes | toJson }}
        {{- if not .Values.isWindows }}
        load:
        {{- end }}
        memory:
          metrics:
            system.memory.utilization:
              enabled: true
        disk:
        {{- if not $usesSelectiveHostMounts }}
        filesystem:
          {{- if .Values.isWindows }}
          exclude_mount_points:
            mount_points:
              - ""
            match_type: strict
          {{- else }}
          exclude_mount_points:
            mount_points:
              - /dev/*
              - /proc/*
              - /sys/*
              - /run/k3s/containerd/*
              - /run/containerd/runc/*
              - /var/lib/docker/*
              - /var/lib/kubelet/*
              - /snap/*
            match_type: regexp
          exclude_fs_types:
            fs_types:
              - autofs
              - binfmt_misc
              - bpf
              - cgroup2
              - configfs
              - debugfs
              - devpts
              - devtmpfs
              - fusectl
              - hugetlbfs
              - iso9660
              - mqueue
              - nsfs
              - overlay
              - proc
              - procfs
              - pstore
              - rpc_pipefs
              - securityfs
              - selinuxfs
              - squashfs
              - sysfs
              - tracefs
            match_type: strict
          {{- end }}
        {{- end }}
        network:
        {{- if .Values.isWindows }}
        paging:
        {{- end }}
        {{- if .Values.presets.hostMetrics.process.enabled }}
        process:
          {{- if .Values.isWindows }}
          # On Windows, mute all errors from system processes (PID 0, 4, etc.) that can't be read
          mute_process_all_errors: true
          {{- else }}
          # mutes "error reading username for process \"pause\" /etc/passwd", errors
          mute_process_user_error: true
          mute_process_exe_error: true
          # fleeting processes cause these errors
          mute_process_name_error: true
          {{- end }}
          metrics:
            process.cpu.utilization:
              enabled: true
            process.threads:
              enabled: true
            process.memory.utilization:
              enabled: true
        {{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyClusterMetricsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.clusterMetricsConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "k8s_cluster" | uniq)  }}
{{- if .Values.Values.presets.clusterMetrics.customMetrics.enabled }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "metricstransform/k8s-dashboard" | uniq)  }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/k8s-dashboard" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.clusterMetricsConfig" -}}
receivers:
  k8s_cluster:
    allocatable_types_to_report: [cpu, memory, pods, nvidia.com/gpu, amd.com/gpu, gpu.intel.com/i915, gpu.intel.com/xe]
    {{- if and .Values.presets.clusterMetrics .Values.presets.clusterMetrics.collectionInterval }}
    collection_interval: "{{ .Values.presets.clusterMetrics.collectionInterval }}"
    {{- else }}
    collection_interval: 10s
    {{- end }}
    {{- if and .Values.presets.clusterMetrics .Values.presets.clusterMetrics.customMetrics .Values.presets.clusterMetrics.customMetrics.enabled }}
    resource_attributes:
      k8s.kubelet.version:
        enabled: true
      k8s.pod.qos_class:
        enabled: true
      k8s.container.status.last_terminated_reason:
        enabled: true
    {{- end }}
    {{- if or (and .Values.presets.clusterMetrics.customMetrics .Values.presets.clusterMetrics.customMetrics.enabled) (and .Values.presets.clusterMetrics.containerStatusReason .Values.presets.clusterMetrics.containerStatusReason.enabled) }}
    metrics:
      {{- if and .Values.presets.clusterMetrics.customMetrics .Values.presets.clusterMetrics.customMetrics.enabled }}
      k8s.pod.status_reason:
        enabled: true
      {{- end }}
      {{- if and .Values.presets.clusterMetrics.containerStatusReason .Values.presets.clusterMetrics.containerStatusReason.enabled }}
      k8s.container.status.reason:
        enabled: true
      {{- end }}
    {{- end }}
processors:
  {{- if  .Values.presets.clusterMetrics.customMetrics.enabled }}
  metricstransform/k8s-dashboard:
    transforms:
      - include: k8s.pod.phase
        match_type: strict
        action: insert
        new_name: kube_pod_status_qos_class
      - include: k8s.pod.status_reason
        match_type: strict
        action: insert
        new_name: kube_pod_status_reason
      - include: k8s.node.allocatable_cpu
        match_type: strict
        action: insert
        new_name: kube_node_info
      - include: k8s.container.ready
        match_type: strict
        action: insert
        new_name: k8s.container.status.last_terminated_reason
  transform/k8s-dashboard:
    error_mode: ignore
    metric_statements:
      - context: metric
        statements:
          - set(metric.unit, "1") where metric.name == "k8s.pod.phase"
          - set(metric.unit, "") where metric.name == "kube_node_info"
          - set(metric.unit, "") where metric.name == "k8s.container.status.last_terminated_reason"
      - context: datapoint
        statements:
          - set(datapoint.value_int, 1) where metric.name == "kube_pod_status_qos_class"
          - set(datapoint.attributes["qos_class"], resource.attributes["k8s.pod.qos_class"]) where metric.name == "kube_pod_status_qos_class"
          - set(datapoint.attributes["pod"], resource.attributes["k8s.pod.name"]) where metric.name == "kube_pod_status_reason"
          - set(datapoint.attributes["reason"], "Evicted") where metric.name == "kube_pod_status_reason" and datapoint.value_int == 1
          - set(datapoint.attributes["reason"], "NodeAffinity") where metric.name == "kube_pod_status_reason" and datapoint.value_int == 2
          - set(datapoint.attributes["reason"], "NodeLost") where metric.name == "kube_pod_status_reason" and datapoint.value_int == 3
          - set(datapoint.attributes["reason"], "Shutdown") where metric.name == "kube_pod_status_reason" and datapoint.value_int == 4
          - set(datapoint.attributes["reason"], "UnexpectedAdmissionError") where metric.name == "kube_pod_status_reason" and datapoint.value_int == 5
          - set(datapoint.value_int, 0) where metric.name == "kube_pod_status_reason" and datapoint.value_int == 6
          - set(datapoint.value_int, 1) where metric.name == "kube_pod_status_reason" and datapoint.value_int != 0
          - set(datapoint.value_int, 1) where metric.name == "kube_node_info"
          - set(datapoint.attributes["kubelet_version"], resource.attributes["k8s.kubelet.version"]) where metric.name == "kube_node_info"
          - set(datapoint.value_int, 1) where metric.name == "k8s.container.status.last_terminated_reason"
          - set(datapoint.attributes["reason"], "") where metric.name == "k8s.container.status.last_terminated_reason"
          - set(datapoint.attributes["reason"], resource.attributes["k8s.container.status.last_terminated_reason"]) where metric.name == "k8s.container.status.last_terminated_reason"
      - context: resource
        statements:
          - delete_key(resource.attributes, "k8s.container.status.last_terminated_reason")
          - delete_key(resource.attributes, "k8s.pod.qos_class")
          - delete_key(resource.attributes, "k8s.kubelet.version")
  {{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyKubeletMetricsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.kubeletMetricsConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "kubeletstats" | uniq)  }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/kubeletstatscpu" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.kubeletMetricsConfig" -}}
receivers:
  kubeletstats:
    {{- if .Values.presets.kubeletMetrics.collectionInterval }}
    collection_interval: "{{ .Values.presets.kubeletMetrics.collectionInterval }}"
    {{- else }}
    collection_interval: 20s
    {{- end }}
    insecure_skip_verify: true
    auth_type: "serviceAccount"
    endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "K8S_NODE_IP" "port" "10250" "context" $) | quote }}
    collect_all_network_interfaces:
      pod: true
      node: true
processors:
  transform/kubeletstatscpu:
    error_mode: ignore
    metric_statements:
      - context: metric
        statements:
          - set(metric.unit, "1") where metric.name == "container.cpu.usage"
          - set(metric.name, "container.cpu.utilization") where metric.name == "container.cpu.usage"
          - set(metric.unit, "1") where metric.name == "k8s.pod.cpu.usage"
          - set(metric.name, "k8s.pod.cpu.utilization") where metric.name == "k8s.pod.cpu.usage"
          - set(metric.unit, "1") where metric.name == "k8s.node.cpu.usage"
          - set(metric.name, "k8s.node.cpu.utilization") where metric.name == "k8s.node.cpu.usage"
{{- end }}

{{- define "opentelemetry-collector.applyLogsCollectionConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.logsCollectionConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers "filelog" | uniq)  }}
{{- if and (.Values.Values.presets.logsCollection.includeCollectorLogs) (.Values.Values.presets.fleetManagement.enabled) (.Values.Values.presets.fleetManagement.supervisor.enabled) ($config.service.pipelines.logs) (not (has "transform/unwrap_supervisor_collector_logs" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "transform/unwrap_supervisor_collector_logs" | uniq)  }}
{{- end }}
{{- if .Values.Values.presets.logsCollection.storeCheckpoints}}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "file_storage" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyMacosSystemLogsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.macosSystemLogsConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.logs) (not (has "filelog/macos-system-log" $config.service.pipelines.logs.receivers)) }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers "filelog/macos-system-log" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyFilelogMultiConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.filelogMultiConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.logs) (.Values.Values.presets.filelogMulti.receivers) }}
{{- range .Values.Values.presets.filelogMulti.receivers }}
{{- $receiverName := printf "filelog/%s" .name }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers $receiverName | uniq) }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyProfilesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.profilesCollectionConfig" .Values | fromYaml) .config }}
{{- $metadataEnabled := and (hasKey .Values.Values.presets "metadata") .Values.Values.presets.metadata.enabled }}
{{- $userDefinesMetadata := and (hasKey .config.processors "resource/metadata") (index .config.processors "resource/metadata") }}
{{- /* drop the preset-injected resource/metadata reference only when the metadata preset is off
       AND the user has not explicitly configured their own resource/metadata processor
       (user configuration wins over preset defaults) */}}
{{- if and (not $metadataEnabled) (not $userDefinesMetadata) }}
{{- $pp := $config.service.pipelines.profiles }}
{{- $_ := set $pp "processors" (without ($pp.processors | default (list)) "resource/metadata") }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyProfilesK8sAttributesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.profilesK8sAttributesConfig" .Values | fromYaml) .config }}
{{- if $config.service.pipelines.profiles }}
{{- $profilesProcessors := $config.service.pipelines.profiles.processors | default (list) }}
{{- if not (has "k8sattributes/profiles" $profilesProcessors) }}
{{- $profilesProcessors = append $profilesProcessors "k8sattributes/profiles" }}
{{- end }}
{{- if not (has "transform/profiles" $profilesProcessors) }}
{{- $profilesProcessors = append $profilesProcessors "transform/profiles" }}
{{- end }}
{{- $_ := set $config.service.pipelines.profiles "processors" ($profilesProcessors | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{/*
Resolves the annotations the profiles annotation filter matches on, defaulting per mode.
*/}}
{{- define "opentelemetry-collector.profilesAnnotationFilterAnnotations" -}}
{{- $filter := .presets.profilesAnnotationFilter }}
{{- if $filter.annotations }}
{{- $filter.annotations | toYaml }}
{{- else }}
profiling.coralogix.com/enabled: {{ ternary "true" "false" (eq $filter.mode "include") | quote }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.profilesAnnotationFilterConfig" -}}
{{- $filter := .Values.presets.profilesAnnotationFilter }}
{{- $annotations := include "opentelemetry-collector.profilesAnnotationFilterAnnotations" .Values | fromYaml }}
processors:
  filter/profiles_annotations:
    error_mode: ignore
    profiles:
      profile:
        {{- range $key, $value := $annotations }}
        {{- /* Two escaping layers: the OTTL string literal (double-quoted; escape backslash
               then double quote) inside a YAML single-quoted scalar (which only escapes
               single quotes, so the OTTL-level backslashes survive verbatim). */}}
        {{- $scopeName := $filter.scopeName | replace "\\" "\\\\" | replace "\"" "\\\"" }}
        {{- $attribute := printf "k8s.annotation.%s" $key | replace "\\" "\\\\" | replace "\"" "\\\"" }}
        {{- $escapedValue := $value | replace "\\" "\\\\" | replace "\"" "\\\"" }}
        {{- /* YAML single-quoted scalars escape apostrophes by doubling */}}
        {{- $scopeName = $scopeName | replace "'" "''" }}
        {{- $attribute = $attribute | replace "'" "''" }}
        {{- $escapedValue = $escapedValue | replace "'" "''" }}
        {{- if eq $filter.mode "include" }}
        - 'instrumentation_scope.name == "{{ $scopeName }}" and resource.attributes["{{ $attribute }}"] != "{{ $escapedValue }}"'
        {{- else }}
        - 'instrumentation_scope.name == "{{ $scopeName }}" and resource.attributes["{{ $attribute }}"] == "{{ $escapedValue }}"'
        {{- end }}
        {{- end }}
{{- end }}

{{/*
Extract-annotation entries the profiles annotation filter needs on k8sattributes/profiles:
the user's existing entries first, then the profilesK8sAttributes serviceAnnotations
entries, then the filter's matched annotations — deduped by tag_name, first entry wins.
*/}}
{{- define "opentelemetry-collector.profilesAnnotationFilterExtractAnnotations" -}}
{{- $annotations := include "opentelemetry-collector.profilesAnnotationFilterAnnotations" .Values | fromYaml }}
{{- $seenTagNames := list }}
{{- /* user entries: emit the whole map verbatim (preserves key_regex etc., and
       entries that omit tag_name — the collector derives their tag names) */}}
{{- range $entry := .userExtractAnnotations | default (list) }}
{{- if $entry }}
{{- if $entry.tag_name }}
{{- $seenTagNames = append $seenTagNames $entry.tag_name }}
{{- end }}
{{- toYaml (list $entry) | trimSuffix "\n" }}
{{ "\n" }}
{{- end }}
{{- end }}
{{- range $entry := .Values.presets.profilesK8sAttributes.serviceAnnotations | default (list) }}
{{- if and $entry $entry.tag_name }}
{{- if not (has $entry.tag_name $seenTagNames) }}
{{- $seenTagNames = append $seenTagNames $entry.tag_name }}
{{- toYaml (list $entry) | trimSuffix "\n" }}
{{ "\n" }}
{{- end }}
{{- end }}
{{- end }}
{{- range $key, $value := $annotations }}
{{- $tagName := printf "k8s.annotation.%s" $key }}
{{- if not (has $tagName $seenTagNames) }}
{{- $seenTagNames = append $seenTagNames $tagName }}
- tag_name: {{ $tagName | quote }}
  key: {{ $key | quote }}
  from: pod
{{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyProfilesAnnotationFilterConfig" -}}
{{- $filter := .Values.Values.presets.profilesAnnotationFilter }}
{{- if not (has $filter.mode (list "include" "exclude")) }}
{{- fail (printf "[ERROR] presets.profilesAnnotationFilter.mode must be \"include\" or \"exclude\", got %q" $filter.mode) }}
{{- end }}
{{- if not .Values.Values.presets.profilesK8sAttributes.enabled }}
{{- fail "[ERROR] presets.profilesAnnotationFilter requires presets.profilesK8sAttributes.enabled, which extracts the Pod annotations it matches on" }}
{{- end }}
{{- if not .Values.Values.presets.profilesCollection.enabled }}
{{- fail "[ERROR] presets.profilesAnnotationFilter requires presets.profilesCollection.enabled, which creates the profiles pipeline" }}
{{- end }}

{{- $k8sattributes := index .config.processors "k8sattributes/profiles" }}
{{- $userExtractAnnotations := list }}
{{- if and $k8sattributes $k8sattributes.extract }}
{{- $userExtractAnnotations = $k8sattributes.extract.annotations | default (list) }}
{{- end }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.profilesAnnotationFilterConfig" (dict "Values" .Values.Values) | fromYaml) .config }}
{{- $combinedExtractAnnotations := include "opentelemetry-collector.profilesAnnotationFilterExtractAnnotations" (dict "Values" .Values.Values "userExtractAnnotations" $userExtractAnnotations) | fromYamlArray }}
{{- if not $combinedExtractAnnotations }}
{{- fail "[ERROR] presets.profilesAnnotationFilter requires the k8sattributes/profiles processor with an extract block, which presets.profilesK8sAttributes provides; remove any override that nulls it (config.processors.k8sattributes/profiles)" }}
{{- end }}
{{- $mergedK8sattributes := index $config.processors "k8sattributes/profiles" }}
{{- if or (not $mergedK8sattributes) (not $mergedK8sattributes.extract) }}
{{- fail "[ERROR] presets.profilesAnnotationFilter requires the k8sattributes/profiles processor with an extract block, which presets.profilesK8sAttributes provides; remove any override that nulls it (config.processors.k8sattributes/profiles)" }}
{{- end }}
{{- /* The combined list wins the annotations key: every entry it carries comes from the
       user's config, profilesK8sAttributes, or this preset, with the user's entry
       winning tag_name conflicts — so replacing .config's list loses nothing. */}}
{{- $_ := set $mergedK8sattributes.extract "annotations" $combinedExtractAnnotations }}
{{- if $config.service.pipelines.profiles }}
{{- $profilesProcessors := $config.service.pipelines.profiles.processors | default (list) }}
{{- if has "filter/profiles_annotations" $profilesProcessors }}
{{- /* user pre-wired the filter: strip and re-append so it runs AFTER k8sattributes extraction */}}
{{- $profilesProcessors = without $profilesProcessors "filter/profiles_annotations" }}
{{- end }}
{{- $_ := set $config.service.pipelines.profiles "processors" (append $profilesProcessors "filter/profiles_annotations" | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyEbpfProfilerConfig" -}}
{{- $config := .config }}
{{- $config = mustMergeOverwrite (include "opentelemetry-collector.ebpfProfilerConfig" .Values | fromYaml) $config }}
{{- if $config.service.pipelines.profiles }}
{{- $profilesReceivers := $config.service.pipelines.profiles.receivers | default (list) }}
{{- if not (has "profiling" $profilesReceivers) }}
{{- $_ := set $config.service.pipelines.profiles "receivers" (append $profilesReceivers "profiling" | uniq)  }}
{{- end }}
{{- end }}
{{- if $config.service.pipelines }}
{{- $profilesPipeline := dict }}
{{- if $config.service.pipelines.profiles }}
{{- $_ := set $profilesPipeline "profiles" $config.service.pipelines.profiles }}
{{- end }}
{{- $_ := set $config.service "pipelines" $profilesPipeline }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.logsCollectionConfig" -}}
{{- if .Values.presets.logsCollection.storeCheckpoints }}
extensions:
  file_storage:
    directory: /var/lib/otelcol
{{- end }}

receivers:
  filelog:
    {{- if .Values.isWindows }}
    include: ["C:\\var\\log\\pods\\*\\*\\*.log", "C:\\var\\log\\pods\\*\\*\\*.log.*"]
    {{- else }}
    include: [ /var/log/pods/*/*/*.log, /var/log/pods/*/*/*.log.* ]
    {{- end }}
    exclude:
    {{- if .Values.isWindows }}
      - "C:\\var\\log\\pods\\*\\*\\*.gz"
      - "C:\\var\\log\\pods\\*\\*\\*.tmp"
    {{- if not .Values.presets.logsCollection.includeCollectorLogs }}
      - "C:\\var\\log\\pods\\{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}*_*\\{{ include "opentelemetry-collector.lowercase_chartname" . }}\\*.log*"
    {{- end }}
    {{- else }}
      - /var/log/pods/*/*/*.gz
      - /var/log/pods/*/*/*.tmp
    {{- if not .Values.presets.logsCollection.includeCollectorLogs }}
      # Exclude active and rotated collector logs to avoid ingesting our own output.
      - /var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}*_*/{{ include "opentelemetry-collector.lowercase_chartname" . }}/*.log*
    {{- end }}
    {{- end }}
    start_at: beginning
    retry_on_failure:
        enabled: true
    {{- if .Values.presets.logsCollection.storeCheckpoints}}
    storage: file_storage
    {{- end }}
    force_flush_period: {{ $.Values.presets.logsCollection.forceFlushPeriod }}
    include_file_path: true
    include_file_name: false
    operators:
      # Find out which format is used by kubernetes
      - type: router
        id: get-format
        routes:
          - output: parser-docker
            expr: 'body matches "^\\{"'
          - output: parser-crio
            expr: 'body matches "^[^ Z]+ "'
          - output: parser-containerd
            expr: 'body matches "^[^ Z]+Z"'
      # Parse CRI-O format
      - type: regex_parser
        id: parser-crio
        regex: '^(?P<time>[^ Z]+) (?P<stream>stdout|stderr) (?P<logtag>[^ ]*) ?(?P<log>.*)$'
        timestamp:
          parse_from: attributes.time
          layout_type: gotime
          layout: '2006-01-02T15:04:05.999999999Z07:00'
      - type: recombine
        id: crio-recombine
        output: handle_empty_log
        combine_field: attributes.log
        source_identifier: attributes["log.file.path"]
        is_last_entry: "attributes.logtag == 'F'"
        combine_with: ""
        max_log_size: {{ $.Values.presets.logsCollection.maxRecombineLogSize }}
        max_batch_size: {{ $.Values.presets.logsCollection.maxBatchSize }}
      # Parse CRI-Containerd format
      - type: regex_parser
        id: parser-containerd
        regex: '^(?P<time>[^ ^Z]+Z) (?P<stream>stdout|stderr) (?P<logtag>[^ ]*) ?(?P<log>.*)$'
        timestamp:
          parse_from: attributes.time
          layout: '%Y-%m-%dT%H:%M:%S.%LZ'
      - type: recombine
        id: containerd-recombine
        output: handle_empty_log
        combine_field: attributes.log
        source_identifier: attributes["log.file.path"]
        is_last_entry: "attributes.logtag == 'F'"
        combine_with: ""
        max_log_size: {{ $.Values.presets.logsCollection.maxRecombineLogSize }}
        max_batch_size: {{ $.Values.presets.logsCollection.maxBatchSize }}
      # Parse Docker format
      - type: json_parser
        id: parser-docker
        timestamp:
          parse_from: attributes.time
          layout: '%Y-%m-%dT%H:%M:%S.%LZ'
      - type: recombine
        id: docker-recombine
        output: handle_empty_log
        combine_field: attributes.log
        source_identifier: attributes["log.file.path"]
        is_last_entry: attributes.log endsWith "\n"
        combine_with: ""
        max_log_size: {{ $.Values.presets.logsCollection.maxRecombineLogSize }}
        max_batch_size: {{ $.Values.presets.logsCollection.maxBatchSize }}
      - type: add
        id: handle_empty_log
        if: attributes.log == nil
        field: attributes.log
        value: ""
      # Extract metadata from file path
      - type: regex_parser
        {{- if .Values.isWindows }}
        regex: '^C:\\var\\log\\pods\\(?P<namespace>[^_]+)_(?P<pod_name>[^_]+)_(?P<uid>[^\/]+)\\(?P<container_name>[^\._]+)\\(?P<restart_count>\d+)\.log(\.\d{8}-\d{6})?$'
        {{- else }}
        regex: '^.*\/(?P<namespace>[^_]+)_(?P<pod_name>[^_]+)_(?P<uid>[a-f0-9\-]+)\/(?P<container_name>[^\._]+)\/(?P<restart_count>\d+)\.log(\.\d{8}-\d{6})?$'
        {{- end }}
        parse_from: attributes["log.file.path"]
      # Rename attributes
      - type: move
        from: attributes.stream
        to: attributes["log.iostream"]
      - type: move
        from: attributes.container_name
        to: resource["k8s.container.name"]
      - type: move
        from: attributes.namespace
        to: resource["k8s.namespace.name"]
      - type: move
        from: attributes.pod_name
        to: resource["k8s.pod.name"]
      - type: move
        from: attributes.restart_count
        to: resource["k8s.container.restart_count"]
      - type: move
        from: attributes.uid
        to: resource["k8s.pod.uid"]
      {{- $postgresql := (.Values.presets.logsCollection.postgresql | default dict).enabled }}
      {{- if or .Values.presets.logsCollection.multilineConfigs $postgresql }}
      - type: router
        routes:
        {{- range $.Values.presets.logsCollection.multilineConfigs }}
          - output: {{ include "opentelemetry-collector.newlineKey" . | quote }}
            expr: {{ include "opentelemetry-collector.newlineExpr" . | quote }}
        {{- end }}
        {{- if $postgresql }}
          - output: postgresql-stderr-recombine
            expr: 'resource["k8s.container.name"] == "postgres" && attributes["log.iostream"] == "stderr"'
        {{- end }}
        default: clean-up-log-record
      {{- range $.Values.presets.logsCollection.multilineConfigs }}
      - type: recombine
        id: {{ include "opentelemetry-collector.newlineKey" . | quote}}
        output: clean-up-log-record
        combine_field: attributes.log
        source_identifier: attributes["log.file.path"]
        is_first_entry: '(attributes.log) matches {{ .firstEntryRegex | quote }}'
        max_log_size: {{ $.Values.presets.logsCollection.maxRecombineLogSize }}
        max_unmatched_batch_size: {{ $.Values.presets.logsCollection.maxUnmatchedBatchSize }}
        max_batch_size: {{ $.Values.presets.logsCollection.maxBatchSize }}
        {{- if hasKey . "combineWith" }}
        combine_with: {{ .combineWith | quote }}
        {{- end }}
      {{- end }}
      {{- if $postgresql }}
      # Default PostgreSQL prefix. User-supplied multiline rules take precedence.
      - type: recombine
        id: postgresql-stderr-recombine
        output: clean-up-log-record
        combine_field: attributes.log
        source_identifier: attributes["log.file.path"]
        is_first_entry: 'attributes.log matches "^\\d{4}-\\d{2}-\\d{2} .* \\[\\d+\\] "'
        max_log_size: {{ .Values.presets.logsCollection.maxRecombineLogSize }}
        max_unmatched_batch_size: {{ .Values.presets.logsCollection.maxUnmatchedBatchSize }}
        max_batch_size: {{ .Values.presets.logsCollection.maxBatchSize }}
      {{- end }}
      {{- end }}
      # Clean up log body
      - type: move
        id: clean-up-log-record
        from: attributes.log
        to: body
      {{- if .Values.presets.logsCollection.includeCollectorLogs }}
      # Recombine collector's JSON logs with stack traces (non-JSON continuation lines)
      # This handles the case where zap JSON logs with stack traces are split across multiple lines
      - type: router
        default: skip-collector-logs-recombine
        routes:
          - expr: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/{{ include "opentelemetry-collector.lowercase_chartname" . }}/.*.log")'
            output: collector-logs-recombine
      - type: recombine
        id: collector-logs-recombine
        combine_field: body
        source_identifier: attributes["log.file.path"]
        is_first_entry: 'body matches "^\\{"'
        combine_with: "\n"
        max_log_size: {{ $.Values.presets.logsCollection.maxRecombineLogSize }}
        max_batch_size: {{ $.Values.presets.logsCollection.maxBatchSize }}
      - type: noop
        id: skip-collector-logs-recombine
      # Fold continuation lines into the stacktrace JSON field
      - type: regex_replace
        field: body
        regex: (?s)("stacktrace":"[^"]*)"}\n(.*)$
        replace_with: $${1}\\n$${2}"}
        if: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/{{ include "opentelemetry-collector.lowercase_chartname" . }}/.*.log")'
      # Filter out the collector logs that contain logRecord or ResourceLog
      # This is the typical output of debug / logging exporters
      # This prevents the collector from looping over its own logs
      - type: filter
        drop_ratio: 1.0
        expr: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/{{ include "opentelemetry-collector.lowercase_chartname" . }}/.*.log") and ((body contains "logRecord") or (body contains "ResourceLog"))'
      # The operators below should only apply to the logs of our own Collector and are necessary
      # to get the `resource` field from them into the resource attributes that are emitted.
      # This logic should encompass logs of all agents.
      # We do an additional check to ensure the log body has the `resource` field to avoid wasting
      # time and resources on operators that would simply fail.
      - type: router
        routes:
          - output: parse-body
            expr: '(body matches "\"resource\":{.*?},?") and not (body matches "\"logger\":\"supervisor\\.collector\"")'
        default: logs-collection-continue
      - type: json_parser
        id: parse-body
        parse_to: attributes["parsed_body_tmp"]
        if: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/.*/.*.log") and not (body matches "\"logger\":\"supervisor\\.collector\"")'
        on_error: send_quiet
      - type: regex_replace
        field: body
        regex: \"resource\":{.*?},?
        replace_with: ""
        if: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/.*/.*.log") and not (body matches "\"logger\":\"supervisor\\.collector\"")'
        on_error: send_quiet
      - type: move
        from: attributes["parsed_body_tmp"]["resource"]
        to: resource["attributes_tmp"]
        if: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/.*/.*.log") and not (body matches "\"logger\":\"supervisor\\.collector\"")'
        on_error: send_quiet
      - type: remove
        field: attributes["parsed_body_tmp"]
        if: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/.*/.*.log") and not (body matches "\"logger\":\"supervisor\\.collector\"")'
        on_error: send_quiet
      - type: flatten
        id: flatten-resource
        if: '(attributes["log.file.path"] matches "/var/log/pods/{{ .Release.Namespace }}_{{ include "opentelemetry-collector.fullname" . }}.*_.*/.*/.*.log") and not (body matches "\"logger\":\"supervisor\\.collector\"")'
        field: resource["attributes_tmp"]
        on_error: send_quiet
      {{- end }}
      - type: noop
        id: logs-collection-continue
      {{- if .Values.presets.logsCollection.extraFilelogOperators }}
      {{- .Values.presets.logsCollection.extraFilelogOperators | toYaml | nindent 6 }}
      {{- end }}
{{- if and .Values.presets.logsCollection.includeCollectorLogs .Values.presets.fleetManagement.enabled .Values.presets.fleetManagement.supervisor.enabled }}
processors:
  # The supervisor forwards the managed collector logs through its own logger.
  # Those records arrive as a JSON log whose `msg` field contains another JSON
  # collector log. This transform unwraps the nested collector log back into a
  # first-class log record so it looks like the direct collector case.
  transform/unwrap_supervisor_collector_logs:
    error_mode: silent
    log_statements:
      - context: log
        statements:
          - set(log.cache["supervisor_outer"], ParseJSON(log.body)) where IsString(log.body) and IsMatch(log.body, "^\\{.*\"logger\":\"supervisor\\.collector\"")
          - set(log.cache["supervisor_inner"], ParseJSON(log.cache["supervisor_outer"]["msg"])) where IsMap(log.cache["supervisor_outer"]) and log.cache["supervisor_outer"]["logger"] == "supervisor.collector" and IsString(log.cache["supervisor_outer"]["msg"]) and IsMatch(log.cache["supervisor_outer"]["msg"], "^\\{")
          - set(log.time, Time(log.cache["supervisor_inner"]["ts"], "%Y-%m-%dT%H:%M:%S.%fZ")) where IsMap(log.cache["supervisor_inner"]) and log.cache["supervisor_inner"]["ts"] != nil
          - merge_maps(log.attributes, log.cache["supervisor_inner"], "upsert") where IsMap(log.cache["supervisor_inner"])
          - merge_maps(resource.attributes, log.attributes["resource"], "upsert") where IsMap(log.attributes["resource"])
          - set(log.body, log.attributes["msg"]) where IsMap(log.cache["supervisor_inner"]) and log.attributes["msg"] != nil
          - set(log.attributes["supervisor.logger"], log.cache["supervisor_outer"]["logger"]) where IsMap(log.cache["supervisor_outer"])
          - delete_key(log.attributes, "resource") where IsMap(log.cache["supervisor_inner"])
          - delete_key(log.attributes, "ts") where IsMap(log.cache["supervisor_inner"])
          - delete_key(log.attributes, "level") where IsMap(log.cache["supervisor_inner"])
          - delete_key(log.attributes, "msg") where IsMap(log.cache["supervisor_inner"])
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.macosSystemLogsConfig" -}}
receivers:
  filelog/macos-system-log:
    include:
{{- range .Values.presets.macosSystemLogs.includePaths }}
      - {{ . | quote }}
{{- end }}
    start_at: beginning
    multiline:
      line_start_pattern: '^[A-Z][a-z]{2}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2}'
    operators:
      - type: regex_parser
        regex: '^(?P<timestamp>[A-Z][a-z]{2}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\s+(?P<host>[^\s]+)\s+(?P<app>[A-Za-z0-9._-]+)(?:\[(?P<proc_id>\d+)\])?:\s+(?P<msg>[\s\S]*)$'
      - type: time_parser
        parse_from: attributes.timestamp
        layout_type: gotime
        layout: 'Jan _2 15:04:05'
        location: Local
      - type: move
        from: attributes.host
        to: resource["host.name"]
      - type: move
        from: attributes.app
        to: resource["app"]
      {{- if .Values.presets.macosSystemLogs.dynamicSubsystemName }}
      - type: copy
        from: resource["app"]
        to: resource["service.name"]
      {{- end }}
      - type: remove
        field: attributes.proc_id
        if: 'attributes.proc_id == ""'
      - type: remove
        field: attributes.timestamp
      - type: move
        from: attributes.msg
        to: body
{{- end }}

{{- define "opentelemetry-collector.filelogMultiConfig" -}}
{{- $receivers := .Values.presets.filelogMulti.receivers }}
{{- if $receivers }}
receivers:
{{- range $receiver := $receivers }}
  filelog/{{ $receiver.name }}:
    {{- with $receiver.include }}
    include:
{{ toYaml . | indent 6 }}
    {{- end }}
    {{- with $receiver.exclude }}
    exclude:
{{ toYaml . | indent 6 }}
    {{- end }}
    {{- with $receiver.startAt }}
    start_at: {{ . | quote }}
    {{- end }}
    {{- with $receiver.forceFlushPeriod }}
    force_flush_period: {{ . | quote }}
    {{- end }}
    {{- with $receiver.multiline }}
    multiline:
      {{- if .lineStartPattern }}
      line_start_pattern: {{ .lineStartPattern | quote }}
      {{- end }}
      {{- if .lineEndPattern }}
      line_end_pattern: {{ .lineEndPattern | quote }}
      {{- end }}
      {{- if hasKey . "omitPattern" }}
      omit_pattern: {{ .omitPattern }}
      {{- end }}
    {{- end }}
    {{- $extraOperators := default (list) $receiver.extraOperators }}
    {{- $hasApp := and $receiver.applicationName (ne $receiver.applicationName "") }}
    {{- $hasSubsystem := and $receiver.subsystemName (ne $receiver.subsystemName "") }}
    {{- $hasAppAttribute := and $receiver.applicationNameAttribute (ne $receiver.applicationNameAttribute "") }}
    {{- $hasSubsystemAttribute := and $receiver.subsystemNameAttribute (ne $receiver.subsystemNameAttribute "") }}
    {{- $hasExtraOperators := gt (len $extraOperators) 0 }}
    {{- if or $hasApp (or $hasSubsystem (or $hasExtraOperators (or $hasAppAttribute $hasSubsystemAttribute))) }}
    operators:
      {{- if $hasApp }}
      - type: add
        field: resource["cx.application.name"]
        value: {{ $receiver.applicationName | quote }}
      {{- end }}
      {{- if $hasSubsystem }}
      - type: add
        field: resource["cx.subsystem.name"]
        value: {{ $receiver.subsystemName | quote }}
      {{- end }}
      {{- if $hasExtraOperators }}
{{ toYaml $extraOperators | indent 6 }}
      {{- end }}
      {{- if $hasAppAttribute }}
      - type: copy
        from: resource[{{ $receiver.applicationNameAttribute | quote }}]
        to: resource["cx.application.name"]
      {{- end }}
      {{- if $hasSubsystemAttribute }}
      - type: copy
        from: resource[{{ $receiver.subsystemNameAttribute | quote }}]
        to: resource["cx.subsystem.name"]
      {{- end }}
    {{- else }}
    operators: []
    {{- end }}
{{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyLogsCollectionReduceAttributesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.logsCollectionReduceAttributesConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "transform/reduce_log_attributes" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.logsCollectionReduceAttributesConfig" -}}
processors:
  transform/reduce_log_attributes:
    error_mode: silent
    log_statements:
      - context: log
        statements:
{{- range .Values.presets.logsCollection.reduceLogAttributes.denylist }}
          - delete_key(log.attributes, "{{ . }}")
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.profilesCollectionConfig" -}}
service:
  pipelines:
    profiles:
      receivers: []
      processors:
        - memory_limiter
        - resource/metadata
      exporters: []
{{- end }}

{{- define "opentelemetry-collector.profilesK8sAttributesConfig" -}}
processors:
  transform/profiles:
    profile_statements:
    # prioritized by
    # https://opentelemetry.io/docs/specs/semconv/non-normative/k8s-attributes/#how-servicename-should-be-calculated
     {{- range $index, $serviceAnnotation := .Values.presets.profilesK8sAttributes.serviceAnnotations }}
      - set(resource.attributes["service.name"], resource.attributes[{{ $serviceAnnotation.tag_name | quote }}])
        where resource.attributes["service.name"] == nil and resource.attributes[{{ $serviceAnnotation.tag_name | quote }}] != nil

    {{- end }}
    {{- range $index, $serviceLabel := .Values.presets.profilesK8sAttributes.serviceLabels }}
      - set(resource.attributes["service.name"], resource.attributes[{{ $serviceLabel.tag_name  | quote }}])
        where resource.attributes["service.name"] == nil and resource.attributes[{{ $serviceLabel.tag_name | quote }}] != nil

    {{- end }}
      - set(resource.attributes["service.name"], resource.attributes["k8s.label.instance"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.label.instance"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.label.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.label.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.deployment.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.deployment.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.replicaset.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.replicaset.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.statefulset.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.statefulset.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.daemonset.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.daemonset.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.cronjob.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.cronjob.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.job.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.job.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.pod.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.pod.name"] != nil

      - set(resource.attributes["service.name"], resource.attributes["k8s.container.name"])
        where resource.attributes["service.name"] == nil and resource.attributes["k8s.container.name"] != nil

  k8sattributes/profiles:
    {{- if or (eq .Values.mode "daemonset") .Values.presets.kubernetesAttributes.nodeFilter.enabled }}
    filter:
      node_from_env_var: K8S_NODE_NAME
    {{- end }}
    extract:
      metadata:
        - k8s.namespace.name
        - k8s.replicaset.name
        - k8s.statefulset.name
        - k8s.daemonset.name
        - k8s.deployment.name
        - k8s.cronjob.name
        - k8s.job.name
        - k8s.pod.name
        - k8s.node.name
        - container.id
        - k8s.container.name
        - service.version
      labels:
        - tag_name: k8s.label.name
          key: app.kubernetes.io/name
          from: pod
        - tag_name: k8s.label.instance
          key: app.kubernetes.io/instance
          from: pod
      {{- range $index, $serviceLabel := .Values.presets.profilesK8sAttributes.serviceLabels }}
        - tag_name: {{ $serviceLabel.tag_name | quote }}
          key: {{ $serviceLabel.key | quote }}
          from: {{ $serviceLabel.from | default "pod" | quote }}
      {{- end }}

      {{- if .Values.presets.profilesK8sAttributes.serviceAnnotations }}
      annotations:
          {{- range $index, $serviceAnnotation := .Values.presets.profilesK8sAttributes.serviceAnnotations }}
        - tag_name: {{ $serviceAnnotation.tag_name | quote }}
          key: {{ $serviceAnnotation.key | quote }}
          from:  {{ $serviceAnnotation.from | default "pod" | quote }}
          {{- end }}
      {{- end }}
      otel_annotations: true

    passthrough: false
    pod_association:
      - sources:
          - from: resource_attribute
            name: container.id
      - sources:
          - from: resource_attribute
            name: k8s.pod.uid
      - sources:
          - from: connection
{{- end }}

{{- define "opentelemetry-collector.ebpfProfilerConfig" -}}
receivers:
  profiling:
    reporter_interval: {{ .Values.presets.ebpfProfiler.reporterInterval | quote }}
    probabilistic_interval: {{ .Values.presets.ebpfProfiler.probabilisticInterval | quote }}
    probabilistic_threshold: {{ .Values.presets.ebpfProfiler.probabilisticThreshold }}
    verbose_mode: {{ .Values.presets.ebpfProfiler.verboseMode }}
    {{- with .Values.presets.ebpfProfiler.samplesPerSecond }}
    samples_per_second: {{ . }}
    {{- end }}
    {{- with .Values.presets.ebpfProfiler.interpreters }}
    interpreters:
      {{- toYaml . | nindent 6 }}
    {{- end }}
service:
  pipelines:
    profiles:
      receivers: []
      processors:
        - memory_limiter
      exporters: []
{{- end }}

{{- define "opentelemetry-collector.applyKubernetesExtraMetrics" -}}
{{- $scrapeAll := .Values.Values.presets.kubernetesExtraMetrics.scrapeAll | default false }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.kubernetesExtraMetricsConfig" (dict "Values" .Values.Values "scrapeAll" $scrapeAll) | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "prometheus/k8s_extra_metrics" | uniq)  }}
{{- if not $scrapeAll }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "filter/k8s_extra_metrics" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.kubernetesExtraMetricsConfig" -}}
receivers:
  prometheus/k8s_extra_metrics:
    config:
      scrape_configs:
      {{- if .Values.presets.kubernetesExtraMetrics.perNode }}
      - job_name: kubernetes-cadvisor
        honor_timestamps: true
        metrics_path: /metrics/cadvisor
        scheme: https
        bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
        static_configs:
          - targets: [ {{ include "opentelemetry-collector.envEndpoint" (dict "env" "K8S_NODE_IP" "port" "10250" "context" $) | quote }} ]
        tls_config:
          ca_file: /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
          insecure_skip_verify: true
      {{- else }}
      - job_name: kubernetes-cadvisor
        honor_timestamps: true
        metrics_path: /metrics/cadvisor
        scheme: https
        bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
        tls_config:
          ca_file: /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
          insecure_skip_verify: true
        kubernetes_sd_configs:
        - role: node
        relabel_configs:
          - action: labelmap
            regex: __meta_kubernetes_node_label_(.+)
      {{- end }}
{{- $scrapeAll := default false .scrapeAll }}
{{- if not $scrapeAll }}
processors:
  filter/k8s_extra_metrics:
    metrics:
      metric:
        - 'resource.attributes["service.name"] == "kubernetes-cadvisor" and
          (metric.name != "container_fs_writes_total" and metric.name != "container_fs_reads_total" and
          metric.name != "container_fs_writes_bytes_total" and metric.name != "container_fs_reads_bytes_total" and
          metric.name != "container_fs_usage_bytes" and metric.name != "container_cpu_cfs_throttled_periods_total" and
          metric.name != "container_cpu_cfs_periods_total")'
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyKubeletPrometheusMetrics" -}}
{{- $scrapeAll := .Values.Values.presets.kubeletPrometheusMetrics.scrapeAll | default false }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.kubeletPrometheusMetricsConfig" (dict "Values" .Values.Values "scrapeAll" $scrapeAll) | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "prometheus/kubelet_metrics" | uniq)  }}
{{- if not $scrapeAll }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "filter/kubelet_metrics" | uniq)  }}
{{- end }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/kubelet_metrics" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.kubeletPrometheusMetricsConfig" -}}
receivers:
  prometheus/kubelet_metrics:
    config:
      scrape_configs:
      - job_name: kubernetes-kubelet
        honor_timestamps: true
        metrics_path: /metrics
        scheme: https
        bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
        static_configs:
          - targets: [ {{ include "opentelemetry-collector.envEndpoint" (dict "env" "K8S_NODE_IP" "port" "10250" "context" $) | quote }} ]
        tls_config:
          ca_file: /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
          insecure_skip_verify: true
processors:
  transform/kubelet_metrics:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(resource.attributes["k8s.node.name"], "${env:K8S_NODE_NAME}") where resource.attributes["service.name"] == "kubernetes-kubelet" and resource.attributes["k8s.node.name"] == nil
      {{- if .Values.presets.kubeletPrometheusMetrics.semconv }}
      # Map kubelet Prometheus labels to OpenTelemetry semantic conventions.
      - context: datapoint
        statements:
          {{- range $from, $to := dict "namespace" "k8s.namespace.name" "pod" "k8s.pod.name" "uid" "k8s.pod.uid" "container" "k8s.container.name" "persistentvolumeclaim" "k8s.persistentvolumeclaim.name" "node" "k8s.node.name" }}
          - set(datapoint.attributes[{{ $to | quote }}], datapoint.attributes[{{ $from | quote }}]) where resource.attributes["service.name"] == "kubernetes-kubelet" and datapoint.attributes[{{ $from | quote }}] != nil
          - delete_key(datapoint.attributes, {{ $from | quote }}) where resource.attributes["service.name"] == "kubernetes-kubelet"
          {{- end }}
      {{- end }}
{{- $scrapeAll := default false .scrapeAll }}
{{- if not $scrapeAll }}
  filter/kubelet_metrics:
    metrics:
      metric:
        - 'resource.attributes["service.name"] == "kubernetes-kubelet" and
          not IsMatch(metric.name, "^(kubelet_running_pods|kubelet_running_containers|kubelet_running_pod_count|kubelet_running_container_count|kubelet_pleg_relist_duration_seconds|kubelet_pleg_relist_interval_seconds|kubelet_pod_start_duration_seconds|kubelet_pod_worker_duration_seconds|kubelet_cgroup_manager_duration_seconds|kubelet_runtime_operations_total|kubelet_runtime_operations_errors_total|kubelet_evictions|kubelet_certificate_manager_client_ttl_seconds|kubelet_certificate_manager_client_expiration_renew_errors|kubelet_certificate_manager_server_ttl_seconds|kubelet_server_expiration_renew_errors|kubelet_volume_stats_.*|volume_manager_total_volumes|storage_operation_duration_seconds|rest_client_requests_total|kubernetes_build_info|process_cpu_seconds_total|process_resident_memory_bytes|go_goroutines|up)$")'
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyKubernetesApiServerMetrics" -}}
{{- $scrapeAll := .Values.Values.presets.kubernetesApiServerMetrics.scrapeAll | default false }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.kubernetesApiServerMetricsConfig" (dict "Values" .Values.Values "scrapeAll" $scrapeAll) | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "prometheus/k8s_apiserver_metrics" | uniq)  }}
{{- if not $scrapeAll }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "filter/k8s_apiserver_metrics" | uniq)  }}
{{- end }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "k8s_observer" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.kubernetesApiServerMetricsConfig" -}}
extensions:
  k8s_observer:
    auth_type: serviceAccount
{{- if eq .Values.mode "daemonset" }}
    node: ${env:K8S_NODE_NAME}
{{- end }}
    observe_pods: true
receivers:
  prometheus/k8s_apiserver_metrics:
    config:
      scrape_configs:
      - job_name: kubernetes-apiserver
        honor_timestamps: true
        scheme: https
        bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
        tls_config:
          ca_file: /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
          insecure_skip_verify: true
        kubernetes_sd_configs:
        - role: endpoints
        relabel_configs:
          - source_labels:
              [
                __meta_kubernetes_namespace,
                __meta_kubernetes_service_name,
                __meta_kubernetes_endpoint_port_name,
              ]
            action: keep
            regex: default;kubernetes;https
{{- $scrapeAll := default false .scrapeAll }}
{{- if not $scrapeAll }}
processors:
  filter/k8s_apiserver_metrics:
    metrics:
      metric:
        - 'resource.attributes["service.name"] == "kubernetes-apiserver" and metric.name != "kubernetes_build_info"'
{{- end }}
{{- end }}

{{/*
k8sControlPlaneMetrics — scrapes kube-controller-manager, kube-scheduler, kube-proxy, DNS and etcd.
Receives the chart values (.Values), not the preset subtree.
Fails unless the agent can actually reach the targets: daemonset mode (node-local targets) and,
for the components scraped on 127.0.0.1, hostNetwork.
Called from clusterrole.yaml, which always renders with the preset, so it also runs when configMap.create is false.
*/}}
{{- define "opentelemetry-collector.validateK8sControlPlaneMetrics" -}}
{{- $cp := .presets.k8sControlPlaneMetrics -}}
{{- if ne .mode "daemonset" -}}
{{- fail (printf "[ERROR] presets.k8sControlPlaneMetrics requires mode: daemonset (found mode: %s). The control plane targets are node-local, so every node needs its own agent." .mode) -}}
{{- end -}}
{{- if not (or $cp.controllerManager.enabled $cp.scheduler.enabled $cp.proxy.enabled $cp.dns.enabled $cp.etcd.enabled) -}}
{{- fail "[ERROR] presets.k8sControlPlaneMetrics.enabled is true but every component (controllerManager, scheduler, proxy, dns, etcd) is disabled. Enable at least one component or disable the preset." -}}
{{- end -}}
{{- if and $cp.dns.nodeLocal.enabled (not $cp.dns.enabled) -}}
{{- fail "[ERROR] presets.k8sControlPlaneMetrics.dns.nodeLocal.enabled requires presets.k8sControlPlaneMetrics.dns.enabled: true, otherwise NodeLocal DNSCache is silently not scraped." -}}
{{- end -}}
{{- if or $cp.controllerManager.enabled $cp.scheduler.enabled $cp.proxy.enabled $cp.etcd.enabled -}}
{{- if not .hostNetwork -}}
{{- fail "[ERROR] presets.k8sControlPlaneMetrics scrapes controllerManager, scheduler, proxy and etcd on 127.0.0.1, which needs hostNetwork: true. Set hostNetwork: true or disable those components." -}}
{{- end -}}
{{- end -}}
{{- if and $cp.etcd.enabled $cp.etcd.secret.name -}}
{{- if not (and $cp.etcd.secret.clientCert $cp.etcd.secret.clientKey) -}}
{{- fail "[ERROR] presets.k8sControlPlaneMetrics.etcd.secret.name requires presets.k8sControlPlaneMetrics.etcd.secret.clientCert and presets.k8sControlPlaneMetrics.etcd.secret.clientKey (key names inside the existing Secret)." -}}
{{- end -}}
{{- if and (not $cp.etcd.skipVerify) (not $cp.etcd.secret.caFile) -}}
{{- fail "[ERROR] presets.k8sControlPlaneMetrics.etcd.skipVerify is false, which requires presets.k8sControlPlaneMetrics.etcd.secret.caFile." -}}
{{- end -}}
{{- end -}}
{{- end }}

{{- define "opentelemetry-collector.applyK8sControlPlaneMetrics" -}}
{{- $values := .Values.Values }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.k8sControlPlaneMetricsConfig" $values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "receiver_creator/control_plane" | uniq) }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "k8s_observer/control_plane" | uniq) }}
{{- if $values.presets.k8sControlPlaneMetrics.semconv }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/control_plane_metrics" | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{/*
One literal receiver_creator sub-receiver per component: a prometheus receiver with an explicit job_name (it becomes
service.name). Rules are always `type == "pod"` in kube-system: kubeadm static pods declare no containerPorts, so a
`type == "port"` rule would match nothing.
*/}}
{{- define "opentelemetry-collector.k8sControlPlaneMetricsConfig" -}}
{{- $cp := .presets.k8sControlPlaneMetrics -}}
{{- $podHost := ternary "[`endpoint`]" "`endpoint`" (eq .networkMode "ipv6") -}}
extensions:
  k8s_observer/control_plane:
    auth_type: serviceAccount
    node: ${env:K8S_NODE_NAME}
    observe_pods: true
    observe_services: false
receivers:
  receiver_creator/control_plane:
    watch_observers: [k8s_observer/control_plane]
    receivers:
      {{- if $cp.scheduler.enabled }}
      # kube-scheduler: kubeadm static pod, https on 127.0.0.1:10259 (needs hostNetwork)
      prometheus/scheduler:
        rule: 'type == "pod" && namespace == "kube-system" && ((labels["component"] == "kube-scheduler" && labels["tier"] == "control-plane") || labels["k8s-app"] == "kube-scheduler")'
        config:
          config:
            scrape_configs:
              - job_name: kubernetes-scheduler
                metrics_path: /metrics
                scheme: https
                scrape_interval: {{ $cp.scrapeInterval | default "30s" | quote }}
                bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
                tls_config:
                  insecure_skip_verify: true
                static_configs:
                  - targets: ["127.0.0.1:10259"]
        resource_attributes:
          k8s.pod.name: '`name`'
          k8s.pod.uid: '`uid`'
          k8s.namespace.name: '`namespace`'
      {{- end }}
      {{- if $cp.controllerManager.enabled }}
      # kube-controller-manager: kubeadm static pod, https on 127.0.0.1:10257 (needs hostNetwork)
      prometheus/controller_manager:
        rule: 'type == "pod" && namespace == "kube-system" && ((labels["component"] == "kube-controller-manager" && labels["tier"] == "control-plane") || labels["k8s-app"] == "kube-controller-manager")'
        config:
          config:
            scrape_configs:
              - job_name: kubernetes-controller-manager
                metrics_path: /metrics
                scheme: https
                scrape_interval: {{ $cp.scrapeInterval | default "30s" | quote }}
                bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
                tls_config:
                  insecure_skip_verify: true
                static_configs:
                  - targets: ["127.0.0.1:10257"]
        resource_attributes:
          k8s.pod.name: '`name`'
          k8s.pod.uid: '`uid`'
          k8s.namespace.name: '`namespace`'
      {{- end }}
      {{- if $cp.proxy.enabled }}
      # kube-proxy: DaemonSet, plain http on 127.0.0.1:10249 (needs hostNetwork)
      prometheus/proxy:
        rule: 'type == "pod" && namespace == "kube-system" && labels["k8s-app"] == "kube-proxy"'
        config:
          config:
            scrape_configs:
              - job_name: kubernetes-proxy
                metrics_path: /metrics
                scheme: http
                scrape_interval: {{ $cp.scrapeInterval | default "30s" | quote }}
                static_configs:
                  - targets: ["127.0.0.1:10249"]
        resource_attributes:
          k8s.pod.name: '`name`'
          k8s.pod.uid: '`uid`'
          k8s.namespace.name: '`namespace`'
      {{- end }}
      {{- if $cp.dns.enabled }}
      # CoreDNS binds the metrics port on the pod IP (no host port): scraped through `endpoint`.
      prometheus/coredns:
        rule: 'type == "pod" && namespace == "kube-system" && labels["k8s-app"] == "kube-dns"'
        config:
          config:
            scrape_configs:
              - job_name: kubernetes-coredns
                metrics_path: /metrics
                scheme: http
                scrape_interval: {{ $cp.scrapeInterval | default "30s" | quote }}
                static_configs:
                  - targets: ["{{ $podHost }}:9153"]
        resource_attributes:
          k8s.pod.name: '`name`'
          k8s.pod.uid: '`uid`'
          k8s.namespace.name: '`namespace`'
      {{- if $cp.dns.nodeLocal.enabled }}
      # NodeLocal DNSCache addon: metrics on the pod IP, port 9253.
      prometheus/node_local_dns:
        rule: 'type == "pod" && namespace == "kube-system" && labels["k8s-app"] == "node-local-dns"'
        config:
          config:
            scrape_configs:
              - job_name: kubernetes-node-local-dns
                metrics_path: /metrics
                scheme: http
                scrape_interval: {{ $cp.scrapeInterval | default "30s" | quote }}
                static_configs:
                  - targets: ["{{ $podHost }}:9253"]
        resource_attributes:
          k8s.pod.name: '`name`'
          k8s.pod.uid: '`uid`'
          k8s.namespace.name: '`namespace`'
      {{- end }}
      {{- end }}
      {{- if $cp.etcd.enabled }}
      # etcd: plain http on 127.0.0.1:2381 (kubeadm default), or mTLS on 127.0.0.1:2379 with `secret.name`.
      prometheus/etcd:
        rule: 'type == "pod" && namespace == "kube-system" && labels["component"] == "etcd" && labels["tier"] == "control-plane"'
        config:
          config:
            scrape_configs:
              - job_name: kubernetes-etcd
                metrics_path: /metrics
                scrape_interval: {{ $cp.scrapeInterval | default "30s" | quote }}
                {{- if $cp.etcd.secret.name }}
                scheme: https
                tls_config:
                  cert_file: "/etc/otelcol/control-plane-etcd/{{ $cp.etcd.secret.clientCert }}"
                  key_file: "/etc/otelcol/control-plane-etcd/{{ $cp.etcd.secret.clientKey }}"
                  insecure_skip_verify: {{ $cp.etcd.skipVerify }}
                  {{- if $cp.etcd.secret.caFile }}
                  ca_file: "/etc/otelcol/control-plane-etcd/{{ $cp.etcd.secret.caFile }}"
                  {{- end }}
                static_configs:
                  - targets: ["127.0.0.1:{{ $cp.etcd.port | default 2379 }}"]
                {{- else }}
                scheme: http
                static_configs:
                  - targets: ["127.0.0.1:{{ $cp.etcd.port | default 2381 }}"]
                {{- end }}
        resource_attributes:
          k8s.pod.name: '`name`'
          k8s.pod.uid: '`uid`'
          k8s.namespace.name: '`namespace`'
      {{- end }}
{{- if $cp.semconv }}
processors:
  transform/control_plane_metrics:
    error_mode: ignore
    metric_statements:
      - context: datapoint
        statements:
          # Map raw Prometheus labels on control-plane datapoints to OpenTelemetry semantic conventions.
          {{- range $from, $to := dict "namespace" "k8s.namespace.name" "pod" "k8s.pod.name" "uid" "k8s.pod.uid" "container" "k8s.container.name" "persistentvolumeclaim" "k8s.persistentvolumeclaim.name" "node" "k8s.node.name" }}
          - set(datapoint.attributes[{{ $to | quote }}], datapoint.attributes[{{ $from | quote }}]) where IsMatch(resource.attributes["service.name"], "^kubernetes-(controller-manager|scheduler|proxy|coredns|node-local-dns|etcd)$") and datapoint.attributes[{{ $from | quote }}] != nil
          - delete_key(datapoint.attributes, {{ $from | quote }}) where IsMatch(resource.attributes["service.name"], "^kubernetes-(controller-manager|scheduler|proxy|coredns|node-local-dns|etcd)$")
          {{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyMysqlConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.mysqlConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "receiver_creator/mysql" | uniq)  }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "k8s_observer" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.mysqlConfig" -}}
{{- $instances := deepCopy .Values.presets.mysql.metrics.instances }}
{{- range $key, $instance := $instances }}
extensions:
  k8s_observer:
    auth_type: serviceAccount
    node: ${env:K8S_NODE_NAME}
    observe_pods: true
receivers:
  receiver_creator/mysql:
    watch_observers: [k8s_observer]
    receivers:
      mysql:
        rule: type == "port" && port == {{ $instance.port | default 3306 }} {{- range $name, $value := $instance.labelSelectors }} && pod.labels["{{ $name }}"] == "{{ $value }}" {{- end }}
        config:
          username: {{ $instance.username }}
          password: {{ $instance.password }}
          {{- if $instance.collectionInterval }}
          collection_interval: "{{ $instance.collectionInterval }}"
          {{- else }}
          collection_interval: 10s
          {{- end }}
          statement_events:
            digest_text_limit: 120
            time_limit: 24h
            limit: 250
          metrics:
            mysql.query.count:
              enabled: true
            mysql.query.slow.count:
              enabled: true
            mysql.joins:
              enabled: true
            mysql.sorts:
              enabled: true
            mysql.connection.errors:
              enabled: true
            mysql.commands:
              enabled: true
            mysql.client.network.io:
              enabled: true
            mysql.table_open_cache:
              enabled: true

{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyKubernetesAttributesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.kubernetesAttributesConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.logs) (not (has "k8sattributes" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (prepend $config.service.pipelines.logs.processors "k8sattributes" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.metrics) (not (has "k8sattributes" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (prepend $config.service.pipelines.metrics.processors "k8sattributes" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.traces) (not (has "k8sattributes" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "k8sattributes" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyDeltaToCumulativeConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.deltaToCumulativeConfig" .Values | fromYaml) .config }}
  {{- $_ := set $config.service.pipelines.metrics "processors" (prepend $config.service.pipelines.metrics.processors "deltatocumulative" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.deltaToCumulativeConfig" -}}
processors:
  deltatocumulative:
{{- if or .Values.presets.deltaToCumulative.maxStale .Values.presets.deltaToCumulative.maxStreams }}
    {{- if .Values.presets.deltaToCumulative.maxStale }}
    max_stale: {{ .Values.presets.deltaToCumulative.maxStale }}
    {{- end }}
    {{- if .Values.presets.deltaToCumulative.maxStreams }}
    max_streams: {{ .Values.presets.deltaToCumulative.maxStreams }}
    {{- end }}
{{- else }} {}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyMetadataConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.metadataConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.logs) (not (has "resource/metadata" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (prepend $config.service.pipelines.logs.processors "resource/metadata" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.metrics) (not (has "resource/metadata" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (prepend $config.service.pipelines.metrics.processors "resource/metadata" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.traces) (not (has "resource/metadata" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "resource/metadata" | uniq)  }}
{{- end }}
{{- if $config.service.pipelines.profiles }}
{{- $profilesProcessors := $config.service.pipelines.profiles.processors | default (list) }}
{{- if not (has "resource/metadata" $profilesProcessors) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (prepend $profilesProcessors "resource/metadata" | uniq)  }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.metadataConfig" -}}
processors:
  resource/metadata:
    attributes:
      {{- if .Values.presets.metadata.clusterName }}
      - key: k8s.cluster.name
        value: "{{ .Values.presets.metadata.clusterName }}"
        action: upsert
      {{- end }}
      {{- if .Values.presets.metadata.integrationName }}
      - key: cx.otel_integration.name
        value: "{{ .Values.presets.metadata.integrationName }}"
        action: upsert
      {{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyReduceResourceAttributesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.reduceResourceAttributesConfig" .Values | fromYaml) .config }}
{{- $pipelines := .Values.Values.presets.reduceResourceAttributes.pipelines }}
{{- if or (has "metrics" $pipelines) (has "all" $pipelines) }}
  {{- if and ($config.service.pipelines.metrics) (not (has "transform/reduce" $config.service.pipelines.metrics.processors)) }}
  {{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/reduce" | uniq)  }}
  {{- end }}
{{- end }}
{{- if or (has "traces" $pipelines) (has "all" $pipelines) }}
  {{- if and ($config.service.pipelines.traces) (not (has "transform/reduce" $config.service.pipelines.traces.processors)) }}
  {{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "transform/reduce" | uniq)  }}
  {{- end }}
{{- end }}
{{- if or (has "logs" $pipelines) (has "all" $pipelines) }}
  {{- if and ($config.service.pipelines.logs) (not (has "transform/reduce" $config.service.pipelines.logs.processors)) }}
  {{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "transform/reduce" | uniq)  }}
  {{- end }}
{{- end }}
{{- if or (has "profiles" $pipelines) (has "all" $pipelines) }}
  {{- if and ($config.service.pipelines.profiles) (not (has "transform/reduce" $config.service.pipelines.profiles.processors)) }}
  {{- $_ := set $config.service.pipelines.profiles "processors" (append $config.service.pipelines.profiles.processors "transform/reduce" | uniq)  }}
  {{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.reduceResourceAttributesConfig" -}}
{{- $pipelines := .Values.presets.reduceResourceAttributes.pipelines }}
{{- $distribution := .Values.distribution | default "" }}

{{/* Infer provider from distribution if not explicitly set */}}
{{- $provider := include "opentelemetry-collector.inferProvider" (dict "distribution" $distribution "topLevelProvider" .Values.provider "explicitProvider" .Values.presets.reduceResourceAttributes.provider) }}

{{/* Determine context based on distribution */}}
{{- $isK8s := and (ne $distribution "standalone") (ne $distribution "ecs") (ne $distribution "macos") }}
{{- $isEcs := eq $distribution "ecs" }}

{{/* Define attribute lists per provider */}}
{{- $awsCloudAttrs := list "cloud.account.id" "cloud.availability_zone" "cloud.platform" "cloud.provider" "cloud.region" }}
{{- $azureCloudAttrs := list "azure.resourcegroup.name" "azure.vm.name" "azure.vm.scaleset.name" "azure.vm.size" "cloud.account.id" "cloud.availability_zone" "cloud.platform" "cloud.provider" "cloud.region" }}
{{- $gcpCloudAttrs := list "gcp.cloud_run.job.execution" "gcp.cloud_run.job.task_index" "gcp.gce.instance_group_manager.name" "gcp.gce.instance_group_manager.region" "gcp.gce.instance_group_manager.zone" "cloud.account.id" "cloud.availability_zone" "cloud.platform" "cloud.provider" "cloud.region" }}

{{/* Context-specific attributes */}}
{{- $k8sAttrs := list "k8s.cronjob.uid" "k8s.container.restart_count" "k8s.daemonset.uid" "k8s.deployment.uid" "k8s.hpa.uid" "k8s.job.uid" "k8s.namespace.uid" "k8s.node.uid" "k8s.pod.start_time" "k8s.pod.uid" "k8s.replicaset.uid" "k8s.statefulset.uid" }}
{{- $ecsAttrs := list "aws.ecs.task.definition.version" "aws.ecs.task.known.status" }}

{{/* Cloud-specific attributes - only deleted for cloud providers */}}
{{- $hostCloudAttrs := list "host.image.id" "host.type" }}
{{- $faasAttrs := list "faas.id" "faas.instance" "faas.name" "faas.version" }}

{{/* Common attributes - always deleted regardless of provider/distribution */}}
{{- $osAttrs := list "os.type" "os.version" }}
{{- $containerAttrs := list "container.id" }}
{{- $networkAttrs := list "net.host.name" "net.host.port" }}
{{- $telemetryAttrs := list "telemetry.distro.name" "telemetry.distro.version" "telemetry.sdk.language" "telemetry.sdk.name" "telemetry.sdk.version" "cx.otel_integration.name" }}
{{- $traceTelemetryAttrs := list "telemetry.distro.name" "telemetry.distro.version" "cx.otel_integration.name" }}
{{- $processAttrs := list "process.command" "process.command_line" "process.command_args" "process.executable.name" "process.executable.path" "process.owner" "process.pid" "process.parent_pid" "process.runtime.description" "process.runtime.name" "process.runtime.version" }}

{{/* Determine if this is a cloud provider */}}
{{- $isCloud := or (eq $provider "aws") (eq $provider "azure") (eq $provider "gcp") }}

{{/* Build the combined list based on provider */}}
{{- $cloudAttrs := list }}
{{- if eq $provider "aws" }}
  {{- $cloudAttrs = $awsCloudAttrs }}
{{- else if eq $provider "azure" }}
  {{- $cloudAttrs = $azureCloudAttrs }}
{{- else if eq $provider "gcp" }}
  {{- $cloudAttrs = $gcpCloudAttrs }}
{{- else if eq $provider "on-prem" }}
  {{- $cloudAttrs = list }}
{{- else }}
  {{/* Backward compatibility: no provider set = use denylist from values */}}
{{- end }}

{{/* Build base attributes list */}}
{{- $baseAttrs := list }}
{{- $traceBaseAttrs := list }}
{{- if $provider }}
  {{/* Provider-based mode: build smart attribute list based on environment */}}
  {{/* Start with common attrs for all providers */}}
  {{- $baseAttrs = concat $osAttrs $containerAttrs $telemetryAttrs }}
  {{- $traceBaseAttrs = concat $osAttrs $containerAttrs $traceTelemetryAttrs }}
  {{/* Add cloud-specific attrs only for cloud providers */}}
  {{- if $isCloud }}
    {{- $baseAttrs = concat $baseAttrs $cloudAttrs $hostCloudAttrs $faasAttrs }}
    {{- $traceBaseAttrs = concat $traceBaseAttrs $cloudAttrs $hostCloudAttrs $faasAttrs }}
  {{- end }}
  {{- if $isK8s }}
    {{- $baseAttrs = concat $baseAttrs $k8sAttrs }}
    {{- $traceBaseAttrs = concat $traceBaseAttrs $k8sAttrs }}
  {{- end }}
  {{- if $isEcs }}
    {{- $baseAttrs = concat $baseAttrs $ecsAttrs }}
    {{- $traceBaseAttrs = concat $traceBaseAttrs $ecsAttrs }}
  {{- end }}
  {{/* Note: Denylist is only applied when no provider is set */}}
{{- end }}

{{/* Get custom denylist for additional attrs */}}
{{- $customDenylist := .Values.presets.reduceResourceAttributes.denylist | default dict }}

processors:
  transform/reduce:
    error_mode: silent
{{- if or (has "metrics" $pipelines) (has "all" $pipelines) }}
    metric_statements:
      - context: metric
        statements:
        {{- if $provider }}
        {{/* Provider-based mode: use computed attribute lists */}}
        {{- range $attr := $baseAttrs | uniq }}
        - delete_key(resource.attributes, "{{ $attr }}")
        {{- end }}
        {{/* Add process attrs with condition for metrics */}}
        {{- range $attr := $processAttrs }}
        - delete_key(resource.attributes, "{{ $attr }}") where not IsMatch(metric.name, "^process\\.")
        {{- end }}
        {{/* Add network attrs for metrics */}}
        {{- range $attr := $networkAttrs }}
        - delete_key(resource.attributes, "{{ $attr }}")
        {{- end }}
        {{- end }}
        {{- if not $provider }}
        {{/* Denylist-only mode (backward compatibility) */}}
        {{- range $index, $pattern := (index $customDenylist "metrics" | default list) }}
        {{- if kindIs "string" $pattern }}
        - delete_key(resource.attributes, "{{ $pattern }}")
        {{- else if kindIs "map" $pattern }}
        {{- $key := required "Reduce resource attributes metrics denylist entries of type object must set `key`." (index $pattern "key") }}
        - delete_key(resource.attributes, "{{ $key }}"){{- with index $pattern "condition" }} where {{ . }}{{- end }}
        {{- else }}
        {{- fail (printf "Reduce resource attributes metrics denylist entries must be either strings or objects with `key` and optional `condition`, got %s" (kindOf $pattern)) }}
        {{- end }}
        {{- end }}
        {{- end }}
{{- end }}
{{- if or (has "traces" $pipelines) (has "all" $pipelines) }}
    trace_statements:
      - context: span
        statements:
        {{- if $provider }}
        {{/* Provider-based mode: use computed attribute lists */}}
        {{- range $attr := $traceBaseAttrs | uniq }}
        - delete_key(resource.attributes, "{{ $attr }}")
        {{- end }}
        {{/* Add process attrs without condition for traces */}}
        {{- range $attr := $processAttrs }}
        - delete_key(resource.attributes, "{{ $attr }}")
        {{- end }}
        {{- end }}
        {{- if not $provider }}
        {{/* Denylist-only mode (backward compatibility) */}}
        {{- range $index, $pattern := (index $customDenylist "traces" | default list) }}
        {{- if kindIs "string" $pattern }}
        - delete_key(resource.attributes, "{{ $pattern }}")
        {{- else if kindIs "map" $pattern }}
        {{- $key := required "Reduce resource attributes traces denylist entries of type object must set `key`." (index $pattern "key") }}
        - delete_key(resource.attributes, "{{ $key }}"){{- with index $pattern "condition" }} where {{ . }}{{- end }}
        {{- else }}
        {{- fail (printf "Reduce resource attributes traces denylist entries must be either strings or objects with `key` and optional `condition`, got %s" (kindOf $pattern)) }}
        {{- end }}
        {{- end }}
        {{- end }}
{{- end }}
{{- if or (has "logs" $pipelines) (has "all" $pipelines) }}
    log_statements:
      - context: log
        statements:
        {{- if $provider }}
        {{/* Provider-based mode: use computed attribute lists */}}
        {{- range $attr := $baseAttrs | uniq }}
        - delete_key(resource.attributes, "{{ $attr }}")
        {{- end }}
        {{/* Add process attrs without condition for logs */}}
        {{- range $attr := $processAttrs }}
        - delete_key(resource.attributes, "{{ $attr }}")
        {{- end }}
        {{- end }}
        {{- if not $provider }}
        {{/* Denylist-only mode (backward compatibility) */}}
        {{- range $index, $pattern := (index $customDenylist "logs" | default list) }}
        {{- if kindIs "string" $pattern }}
        - delete_key(resource.attributes, "{{ $pattern }}")
        {{- else if kindIs "map" $pattern }}
        {{- $key := required "Reduce resource attributes logs denylist entries of type object must set `key`." (index $pattern "key") }}
        - delete_key(resource.attributes, "{{ $key }}"){{- with index $pattern "condition" }} where {{ . }}{{- end }}
        {{- else }}
        {{- fail (printf "Reduce resource attributes logs denylist entries must be either strings or objects with `key` and optional `condition`, got %s" (kindOf $pattern)) }}
        {{- end }}
        {{- end }}
        {{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applySemconvConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.semconvConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.traces) (not (has "transform/semconv" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "transform/semconv" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.semconvConfig" -}}
processors:
  transform/semconv:
    error_mode: ignore
    trace_statements:
      - context: span
        statements:
          - set(span.attributes["http.method"], span.attributes["http.request.method"]) where span.attributes["http.request.method"] != nil
          - set(span.attributes["http.response.status_code"], span.attributes["http.status_code"]) where span.attributes["http.response.status_code"] == nil and span.attributes["http.status_code"] != nil
          - set(span.cache["rpc_status"], span.attributes["rpc.response.status_code"]) where span.attributes["rpc.response.status_code"] != nil
          - set(span.cache["rpc_status"], span.attributes["rpc.status_code"]) where span.attributes["rpc.status_code"] != nil
          - 'set(span.cache["grpc_codes"], {"OK": 0, "CANCELLED": 1, "UNKNOWN": 2, "INVALID_ARGUMENT": 3, "DEADLINE_EXCEEDED": 4, "NOT_FOUND": 5, "ALREADY_EXISTS": 6, "PERMISSION_DENIED": 7, "RESOURCE_EXHAUSTED": 8, "FAILED_PRECONDITION": 9, "ABORTED": 10, "OUT_OF_RANGE": 11, "UNIMPLEMENTED": 12, "INTERNAL": 13, "UNAVAILABLE": 14, "DATA_LOSS": 15, "UNAUTHENTICATED": 16}) where span.cache["rpc_status"] != nil'
          - set(span.attributes["rpc.grpc.status_code"], span.cache["grpc_codes"][span.cache["rpc_status"]]) where span.attributes["rpc.grpc.status_code"] == nil and span.cache["rpc_status"] != nil and (span.attributes["rpc.system"] == "grpc" or span.attributes["rpc.system.name"] == "grpc") and span.cache["grpc_codes"][span.cache["rpc_status"]] != nil
{{- end }}

{{- define "opentelemetry-collector.applyDbSemConvConfig" -}}
{{- $config := .config }}
{{- if or .Values.Values.presets.dbSemConv.dbNamespace.enabled .Values.Values.presets.dbSemConv.dbCollection.enabled .Values.Values.presets.dbSemConv.dbOperation.enabled }}
{{- $config = mustMergeOverwrite (include "opentelemetry-collector.dbSemConvConfig" .Values | fromYaml) $config }}
{{- if and ($config.service.pipelines.traces) (not (has "transform/db_semconv" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "transform/db_semconv" | uniq) }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.dbSemConvConfig" -}}
processors:
  transform/db_semconv:
    error_mode: ignore
    trace_statements:
      - context: span
        statements:
{{- if .Values.presets.dbSemConv.dbNamespace.enabled }}
          - set(attributes["db.namespace"], String(attributes["db.redis.database_index"])) where attributes["db.namespace"] == nil and attributes["db.redis.database_index"] != nil
          - set(attributes["db.namespace"], Concat([attributes["db.mssql.instance_name"], attributes["db.name"]], "|")) where attributes["db.namespace"] == nil and IsString(attributes["db.mssql.instance_name"]) and attributes["db.mssql.instance_name"] != "" and ConvertCase(attributes["db.mssql.instance_name"], "upper") != "MSSQLSERVER" and IsString(attributes["db.name"]) and attributes["db.name"] != ""
          - set(attributes["db.namespace"], attributes["db.mssql.instance_name"]) where attributes["db.namespace"] == nil and IsString(attributes["db.mssql.instance_name"]) and attributes["db.mssql.instance_name"] != "" and ConvertCase(attributes["db.mssql.instance_name"], "upper") != "MSSQLSERVER"
          - set(attributes["db.namespace"], attributes["db.elasticsearch.cluster.name"]) where attributes["db.namespace"] == nil and IsString(attributes["db.elasticsearch.cluster.name"]) and attributes["db.elasticsearch.cluster.name"] != ""
          - set(attributes["db.namespace"], attributes["db.name"]) where attributes["db.namespace"] == nil
          - set(attributes["db.namespace"], attributes["server.address"]) where attributes["db.namespace"] == nil and (attributes["db.system"] != nil or attributes["db.system.name"] != nil)
          - set(attributes["db.namespace"], attributes["network.peer.name"]) where attributes["db.namespace"] == nil and (attributes["db.system"] != nil or attributes["db.system.name"] != nil)
          - set(attributes["db.namespace"], attributes["net.peer.name"]) where attributes["db.namespace"] == nil and (attributes["db.system"] != nil or attributes["db.system.name"] != nil)
          - set(attributes["db.namespace"], attributes["db.system.name"]) where attributes["db.namespace"] == nil and attributes["db.system.name"] != nil
          - set(attributes["db.namespace"], attributes["db.system"]) where attributes["db.namespace"] == nil and attributes["db.system"] != nil
{{- end }}
{{- if .Values.presets.dbSemConv.dbCollection.enabled }}
          - set(attributes["db.collection.name"], attributes["db.sql.table"]) where attributes["db.collection.name"] == nil
          - set(attributes["db.collection.name"], attributes["db.cassandra.table"]) where attributes["db.collection.name"] == nil
          - set(attributes["db.collection.name"], attributes["db.mongodb.collection"]) where attributes["db.collection.name"] == nil
          - set(attributes["db.collection.name"], attributes["db.elasticsearch.path_parts.index"]) where attributes["db.collection.name"] == nil
          - set(attributes["db.collection.name"], attributes["db.cosmosdb.container"]) where attributes["db.collection.name"] == nil
          - set(attributes["db.collection.name"], attributes["aws.dynamodb.table_names"][0]) where attributes["db.collection.name"] == nil and IsList(attributes["aws.dynamodb.table_names"]) and Len(attributes["aws.dynamodb.table_names"]) == 1
{{- end }}
{{- if .Values.presets.dbSemConv.dbOperation.enabled }}
          - set(attributes["db.operation.name"], attributes["db.operation"]) where attributes["db.operation.name"] == nil
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyFleetManagementConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.fleetManagementConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.extensions) (not (has "opamp" $config.service.extensions)) }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "opamp" | uniq) }}
{{- end }}
{{- /* Add additional opamp extensions for each enabled endpoint */ -}}
{{- if .Values.Values.global.additionalEndpoints }}
{{- range $endpoint := .Values.Values.global.additionalEndpoints }}
  {{- if eq $endpoint.enabled true }}
    {{- $exporterSuffix := include "opentelemetry-collector.getExporterSuffix" $endpoint }}
    {{- $extensionName := printf "opamp/%s" $exporterSuffix }}
    {{- if and ($config.service.extensions) (not (has $extensionName $config.service.extensions)) }}
      {{- $_ := set $config.service "extensions" (append $config.service.extensions $extensionName | uniq) }}
    {{- end }}
  {{- end }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.fleetManagementConfig" -}}
extensions:
    opamp:
      reports_raw_config: true
      server:
        http:
          endpoint: "https://ingress.{{.Values.global.domain}}/opamp/v1"
          polling_interval: 2m
          headers:
            Authorization: "Bearer ${env:CORALOGIX_PRIVATE_KEY}"
      capabilities:
        accepts_restart_command: {{ .Values.presets.fleetManagement.acceptsRestartCommand }}
      agent_description:
        include_resource_attributes: true
        non_identifying_attributes:
        {{- include "opentelemetry-collector.fleetAttributes" . | nindent 10 -}}
        {{- include "opentelemetry-collector.chartMetadataAttributes" . | nindent 10 -}}
{{- if .Values.global.additionalEndpoints }}
{{- range $endpoint := .Values.global.additionalEndpoints }}
  {{- if eq $endpoint.enabled true }}
    {{- $exporterSuffix := include "opentelemetry-collector.getExporterSuffix" $endpoint }}
    opamp/{{ $exporterSuffix }}:
      reports_raw_config: true
      server:
        http:
          endpoint: "https://ingress.{{ $endpoint.domain }}/opamp/v1"
          polling_interval: 2m
          headers:
            Authorization: "Bearer {{ $endpoint.privateKey }}"
      capabilities:
        accepts_restart_command: {{ $.Values.presets.fleetManagement.acceptsRestartCommand }}
      agent_description:
        include_resource_attributes: true
        non_identifying_attributes:
        {{- include "opentelemetry-collector.fleetAttributes" $ | nindent 10 -}}
        {{- include "opentelemetry-collector.chartMetadataAttributes" $ | nindent 10 -}}
  {{- end }}
{{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyK8sResourceAttributesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.k8sResourceAttributesConfig" .Values | fromYaml) .config }}
{{- $config | toYaml }}
{{- end -}}

{{- define "opentelemetry-collector.k8sResourceAttributesConfig" -}}
service:
  telemetry:
    resource:
      service.name: "opentelemetry-collector"
{{- include "opentelemetry-collector.k8sResourceAttributes" . | nindent 6 -}}
{{- end -}}

{{- define "opentelemetry-collector.k8sResourceAttributes" -}}
{{- $root := $ -}}
{{- if eq $root.Values.mode "daemonset" -}}
k8s.daemonset.name: "{{ include "opentelemetry-collector.fullname" . }}"
{{- else if eq $root.Values.mode "statefulset" -}}
k8s.statefulset.name: "{{ include "opentelemetry-collector.fullname" . }}"
{{- else -}}
k8s.deployment.name: "{{ include "opentelemetry-collector.fullname" . }}"
{{- end }}
k8s.namespace.name: "{{ .Release.Namespace }}"
k8s.node.name: ${env:KUBE_NODE_NAME}
k8s.pod.name: ${env:KUBE_POD_NAME}
{{- end -}}

{{- define "opentelemetry-collector.fleetAttributes" -}}
{{- if or .Values.presets.fleetManagement.agentType .Values.presets.k8sResourceAttributes.agentType }}
cx.agent.type: "{{.Values.presets.fleetManagement.agentType | default .Values.presets.k8sResourceAttributes.agentType}}"
{{- end }}
{{- if .Values.presets.fleetManagement.clusterName }}
cx.cluster.name: "{{.Values.presets.fleetManagement.clusterName}}"
{{- end }}
{{- if .Values.presets.fleetManagement.integrationID }}
cx.integrationID: "{{ .Values.presets.fleetManagement.integrationID }}"
{{- end }}
{{- $provider := include "opentelemetry-collector.inferProvider" (dict "distribution" .Values.distribution "topLevelProvider" .Values.provider "explicitProvider" .Values.presets.resourceDetection.provider) }}
{{- if $provider }}
cx.provider.name: {{ $provider | quote }}
{{- end }}
{{- if .Values.presets.fleetManagement.customAttributes }}
{{- range $key, $value := .Values.presets.fleetManagement.customAttributes }}
{{ $key }}: "{{ $value }}"
{{- end }}
{{- end }}
{{- end -}}

{{- define "opentelemetry-collector.applySpanMetricsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.spanMetricsConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.traces) (not (has "spanmetrics" $config.service.pipelines.traces.exporters)) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters "spanmetrics" | uniq)  }}
{{- end }}
{{- if .Values.Values.presets.spanMetrics.dbMetrics.enabled}}
{{- if and ($config.service.pipelines.traces) (not (has "forward/db" $config.service.pipelines.traces.exporters)) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters "forward/db" | uniq)  }}
{{- end }}
{{- end }}
{{- if .Values.Values.presets.spanMetrics.compactMetrics.enabled}}
{{- if and ($config.service.pipelines.traces) (not (has "forward/compact" $config.service.pipelines.traces.exporters)) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters "forward/compact" | uniq)  }}
{{- end }}
{{- end }}
{{- if .Values.Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled}}
{{- if and ($config.service.pipelines.traces) (not (has "forward/db_compact" $config.service.pipelines.traces.exporters)) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters "forward/db_compact" | uniq)  }}
{{- end }}
{{- end }}
{{- if or (.Values.Values.presets.spanMetrics.enabled) (.Values.Values.presets.spanMetrics.transformStatements) }}
{{- if and ($config.service.pipelines.traces) (not (has "transform/spanmetrics" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "transform/spanmetrics" | uniq)  }}
{{- end }}
{{- end }}
{{- if .Values.Values.presets.spanMetrics.enabled }}
{{- if and ($config.service.pipelines.metrics) (not (has "transform/spanmetrics" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/spanmetrics" | uniq)  }}
{{- end }}
{{- end }}
{{- if .Values.Values.presets.spanMetrics.spanNameReplacePattern}}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "transform/span_name" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.metrics) (not (has "spanmetrics" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "spanmetrics" | uniq)  }}
{{- end }}
{{- if .Values.Values.presets.spanMetrics.dbMetrics.enabled}}
{{- if and ($config.service.pipelines.metrics) (not (has "spanmetrics/db" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "spanmetrics/db" | uniq)  }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.spanMetrics.extraDimensions" }}
{{- if .Values.presets.spanMetrics.extraDimensions }}
{{- .Values.presets.spanMetrics.extraDimensions | toYaml }}
{{- end }}
{{- if .Values.presets.spanMetrics.errorTracking.enabled }}
- name: http.response.status_code
- name: rpc.grpc.status_code
{{- end }}
{{- if .Values.presets.spanMetrics.serviceVersion.enabled }}
- name: service.version
{{- end }}
{{- if .Values.presets.spanMetrics.messagingDimensions.enabled }}
{{- include "opentelemetry-collector.spanMetrics.messagingDimensions" . }}
{{- end }}
{{- if .Values.presets.spanMetrics.tenant.enabled }}
- name: cx.tenant.name
{{- end }}
{{- end}}

{{- define "opentelemetry-collector.spanMetrics.messagingDimensions" }}
- name: messaging.system
- name: messaging.destination.name
- name: messaging.operation.type
- name: messaging.consumer.group.name
{{- end }}

{{/*
Resource statements for spans feeding span metrics:
- service.namespace falls back to k8s.namespace.name when unset.
- cx.cluster.name is set from the first available cluster attribute (k8s, then ECS), falling back to the configured cluster name.
*/}}
{{- define "opentelemetry-collector.spanMetrics.resourceStatements" -}}
- set(resource.attributes["service.namespace"], resource.attributes["k8s.namespace.name"]) where resource.attributes["service.namespace"] == nil and resource.attributes["k8s.namespace.name"] != nil
- set(resource.attributes["cx.cluster.name"], resource.attributes["k8s.cluster.name"]) where resource.attributes["cx.cluster.name"] == nil and resource.attributes["k8s.cluster.name"] != nil
- set(resource.attributes["cx.cluster.name"], resource.attributes["aws.ecs.cluster.name"]) where resource.attributes["cx.cluster.name"] == nil and resource.attributes["aws.ecs.cluster.name"] != nil
- set(resource.attributes["cx.cluster.name"], resource.attributes["aws.ecs.cluster.arn"]) where resource.attributes["cx.cluster.name"] == nil and resource.attributes["aws.ecs.cluster.arn"] != nil
{{- $clusterName := tpl (.Values.presets.metadata.clusterName | default .Values.global.clusterName | default "") . }}
{{- if $clusterName }}
- set(resource.attributes["cx.cluster.name"], {{ $clusterName | quote }}) where resource.attributes["cx.cluster.name"] == nil
{{- end }}
{{- end }}

{{/* Resource attributes kept on spans feeding compact span metrics; each becomes a metric label. */}}
{{- define "opentelemetry-collector.spanMetrics.compactResourceKeys" -}}
{{- $keys := list "service.name" "service.namespace" "cx.cluster.name" "k8s.cluster.name" "host.name" "deployment.environment.name" "deployment.environment.type" -}}
{{- if .tenant -}}
{{- $keys = append $keys "cx.tenant.name" -}}
{{- end -}}
{{- $keys | toJson -}}
{{- end }}

{{- define "opentelemetry-collector.spanMetricsConfig" -}}
connectors:
  spanmetrics:
{{- if .Values.presets.spanMetrics.namespace }}
    namespace: "{{ .Values.presets.spanMetrics.namespace }}"
{{- else }}
    namespace: ""
{{- end }}
    aggregation_cardinality_limit: {{ .Values.presets.spanMetrics.aggregationCardinalityLimit }}
    add_resource_attributes: true
    exclude_dimensions:
    - collector.instance.id
{{- if .Values.presets.spanMetrics.histogramBuckets }}
    histogram:
      unit: ms
      explicit:
        buckets: {{ .Values.presets.spanMetrics.histogramBuckets | toYaml | nindent 12 }}
{{- end }}
{{- $extraDimensions := include "opentelemetry-collector.spanMetrics.extraDimensions" . }}
{{- if and $extraDimensions (gt (len $extraDimensions) 0) }}
    dimensions:
{{- $extraDimensions |  nindent 10 }}
{{- end }}
{{- if .Values.presets.spanMetrics.collectionInterval }}
    metrics_flush_interval: "{{ .Values.presets.spanMetrics.collectionInterval }}"
{{- else }}
    metrics_flush_interval: 15s
{{- end }}
{{- if .Values.presets.spanMetrics.metricsExpiration }}
    metrics_expiration: "{{ .Values.presets.spanMetrics.metricsExpiration }}"
{{- else }}
    metrics_expiration: 0
{{- end }}
{{- if .Values.presets.spanMetrics.seriesExpiration }}
    series_expiration: "{{ .Values.presets.spanMetrics.seriesExpiration }}"
{{- end }}
{{- if .Values.presets.spanMetrics.dbMetrics.enabled }}
  spanmetrics/db:
    namespace: "db"
    aggregation_cardinality_limit: {{ .Values.presets.spanMetrics.aggregationCardinalityLimit }}
    add_resource_attributes: true
    exclude_dimensions:
    - collector.instance.id
    histogram:
      unit: ms
      explicit:
        buckets: {{ (.Values.presets.spanMetrics.dbMetrics.histogramBuckets | default .Values.presets.spanMetrics.histogramBuckets) | toYaml | nindent 12 }}
    dimensions:
      - name: db.namespace
      - name: db.operation.name
      - name: db.collection.name
      - name: db.system
      {{- if .Values.presets.spanMetrics.dbMetrics.serviceVersion.enabled }}
      - name: service.version
      {{- end }}
      {{- if .Values.presets.spanMetrics.dbMetrics.extraDimensions }}
      {{- .Values.presets.spanMetrics.dbMetrics.extraDimensions | toYaml | nindent 6 }}
      {{- end }}
      {{- if .Values.presets.spanMetrics.tenant.enabled }}
      - name: cx.tenant.name
      {{- end }}
{{- if .Values.presets.spanMetrics.metricsExpiration }}
    metrics_expiration: "{{ .Values.presets.spanMetrics.metricsExpiration }}"
{{- else }}
    metrics_expiration: 0
{{- end }}
{{- if .Values.presets.spanMetrics.seriesExpiration }}
    series_expiration: "{{ .Values.presets.spanMetrics.seriesExpiration }}"
{{- end }}
{{- if .Values.presets.spanMetrics.collectionInterval }}
    metrics_flush_interval: "{{ .Values.presets.spanMetrics.collectionInterval }}"
{{- else }}
    metrics_flush_interval: 15s
{{- end }}
  forward/db: {}
{{- end }}
{{- if .Values.presets.spanMetrics.compactMetrics.enabled }}
  forward/compact: {}
  spanmetrics/compact:
    aggregation_cardinality_limit: {{ .Values.presets.spanMetrics.aggregationCardinalityLimit }}
    add_resource_attributes: true
{{- if .Values.presets.spanMetrics.tenant.enabled }}
    dimensions:
      - name: cx.tenant.name
{{- end }}
    exclude_dimensions:
    - collector.instance.id
    - span.name
{{- if .Values.presets.spanMetrics.histogramBuckets }}
    histogram:
      unit: ms
      explicit:
        buckets: {{ .Values.presets.spanMetrics.histogramBuckets | toYaml | nindent 12 }}
{{- end }}
{{- if .Values.presets.spanMetrics.metricsExpiration }}
    metrics_expiration: "{{ .Values.presets.spanMetrics.metricsExpiration }}"
{{- else }}
    metrics_expiration: 0
{{- end }}
{{- if .Values.presets.spanMetrics.seriesExpiration }}
    series_expiration: "{{ .Values.presets.spanMetrics.seriesExpiration }}"
{{- end }}
{{- if .Values.presets.spanMetrics.collectionInterval }}
    metrics_flush_interval: "{{ .Values.presets.spanMetrics.collectionInterval }}"
{{- else }}
    metrics_flush_interval: 15s
{{- end }}
    namespace: compact
{{- end }}
{{- if .Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled }}
  forward/db_compact: {}
  spanmetrics/db_compact:
    aggregation_cardinality_limit: {{ .Values.presets.spanMetrics.aggregationCardinalityLimit }}
    add_resource_attributes: true
    dimensions:
      - name: db.namespace
      - name: db.system
      {{- if .Values.presets.spanMetrics.tenant.enabled }}
      - name: cx.tenant.name
      {{- end }}
    exclude_dimensions:
    - collector.instance.id
    - span.name
    - span.kind
{{- if (.Values.presets.spanMetrics.dbMetrics.histogramBuckets | default .Values.presets.spanMetrics.histogramBuckets) }}
    histogram:
      unit: ms
      explicit:
        buckets: {{ (.Values.presets.spanMetrics.dbMetrics.histogramBuckets | default .Values.presets.spanMetrics.histogramBuckets) | toYaml | nindent 12 }}
{{- end }}
{{- if .Values.presets.spanMetrics.metricsExpiration }}
    metrics_expiration: "{{ .Values.presets.spanMetrics.metricsExpiration }}"
{{- else }}
    metrics_expiration: 0
{{- end }}
{{- if .Values.presets.spanMetrics.seriesExpiration }}
    series_expiration: "{{ .Values.presets.spanMetrics.seriesExpiration }}"
{{- end }}
{{- if .Values.presets.spanMetrics.collectionInterval }}
    metrics_flush_interval: "{{ .Values.presets.spanMetrics.collectionInterval }}"
{{- else }}
    metrics_flush_interval: 15s
{{- end }}
    namespace: db_compact
{{- end }}
{{- if or (.Values.presets.spanMetrics.enabled) (.Values.presets.spanMetrics.spanNameReplacePattern) (.Values.presets.spanMetrics.dbMetrics.enabled) (.Values.presets.spanMetrics.transformStatements) (.Values.presets.spanMetrics.compactMetrics.enabled) (.Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled) (.Values.presets.spanMetricsMulti.enabled) }}
processors:
{{- end}}
{{- if .Values.presets.spanMetrics.spanNameReplacePattern }}
  transform/span_name:
    trace_statements:
      - context: span
        statements:
        {{- range $index, $pattern := .Values.presets.spanMetrics.spanNameReplacePattern }}
        - replace_pattern(span.name, "{{ $pattern.regex }}", "{{ $pattern.replacement }}")
        {{- end}}
{{- end }}
{{- if .Values.presets.spanMetrics.dbMetrics.enabled }}
  filter/db_spanmetrics:
    traces:
      span:
        - 'span.attributes["db.system"] == nil and span.attributes["db.system.name"] == nil'
{{- end }}
{{- if .Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled }}
  filter/db_compact_spanmetrics:
    traces:
      span:
        - 'span.kind != SPAN_KIND_CLIENT or span.attributes["db.namespace"] == nil or (span.attributes["db.system"] == nil and span.attributes["db.system.name"] == nil)'
{{- end }}
{{- if .Values.presets.spanMetrics.enabled }}
  transform/spanmetrics:
    error_mode: silent
    metric_statements:
      - context: datapoint
        statements:
        {{- include "opentelemetry-collector.spanMetricsStatusCodeStatements" . | nindent 8 }}
    trace_statements:
      - context: resource
        statements:
        {{- include "opentelemetry-collector.spanMetrics.resourceStatements" . | nindent 8 }}
      - context: span
        statements:
        # Current DB semantic conventions set only db.system.name; the spanmetrics dimension is db.system, as in transform/db.
        - set(span.attributes["db.system"], span.attributes["db.system.name"]) where span.attributes["db.system.name"] != nil and span.attributes["db.system"] == nil
        {{- range $index, $pattern := .Values.presets.spanMetrics.transformStatements }}
        - {{ $pattern }}
        {{- end}}
        {{- if .Values.presets.spanMetrics.tenant.enabled }}
        {{- range .Values.presets.spanMetrics.tenant.sourceAttributes }}
        - set(span.attributes["cx.tenant.name"], span.attributes["{{ . }}"]) where span.attributes["cx.tenant.name"] == nil and span.attributes["{{ . }}"] != nil and span.attributes["{{ . }}"] != ""
        - set(span.attributes["cx.tenant.name"], resource.attributes["{{ . }}"]) where span.attributes["cx.tenant.name"] == nil and resource.attributes["{{ . }}"] != nil and resource.attributes["{{ . }}"] != ""
        {{- end }}
        {{- end }}
{{- end }}
{{- if .Values.presets.spanMetrics.dbMetrics.enabled }}
  transform/db:
    error_mode: silent
    trace_statements:
      - context: span
        statements:
        - set(attributes["db.system"], attributes["db.system.name"]) where attributes["db.system.name"] != nil and attributes["db.system"] == nil
        {{- range $index, $pattern := .Values.presets.spanMetrics.dbMetrics.transformStatements }}
        - {{ $pattern }}
        {{- end}}
{{- end }}
{{- if .Values.presets.spanMetrics.compactMetrics.enabled }}
  transform/compact:
    trace_statements:
      - context: resource
        statements:
          - keep_keys(resource.attributes, {{ include "opentelemetry-collector.spanMetrics.compactResourceKeys" (dict "tenant" .Values.presets.spanMetrics.tenant.enabled) }})
{{- end }}
{{- if .Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled }}
  transform/db_compact:
    trace_statements:
      - context: resource
        statements:
          - keep_keys(resource.attributes, {{ include "opentelemetry-collector.spanMetrics.compactResourceKeys" (dict "tenant" .Values.presets.spanMetrics.tenant.enabled) }})
      - context: span
        statements:
          - set(attributes["db.system"], attributes["db.system.name"]) where attributes["db.system.name"] != nil and attributes["db.system"] == nil
          - keep_keys(span.attributes, ["db.namespace", "db.system"{{ if .Values.presets.spanMetrics.tenant.enabled }}, "cx.tenant.name"{{ end }}])
{{- end }}
{{- if and (.Values.presets.spanMetrics.compactMetrics.enabled) (.Values.presets.spanMetrics.compactMetrics.dropHistogram) }}
  transform/compact_histogram:
    metric_statements:
      - context: metric
        statements:
          - extract_sum_metric(false, ".sum") where metric.name == "compact.duration"
          - extract_count_metric(false, ".count") where metric.name == "compact.duration"
          - set(metric.unit, "") where metric.name == "compact.duration.sum"
          - set(metric.unit, "") where metric.name == "compact.duration.count"
          - set(metric.name, "compact.duration.ms.sum") where metric.name == "compact.duration.sum"
          - set(metric.name, "compact.duration.ms.count") where metric.name == "compact.duration.count"
  filter/drop_histogram:
    metrics:
      metric:
        - 'metric.name == "compact.duration"'
{{- end }}
{{- if and (.Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled) (.Values.presets.spanMetrics.dbMetrics.compactMetrics.dropHistogram) }}
  transform/db_compact_histogram:
    metric_statements:
      - context: metric
        statements:
          - extract_sum_metric(false, ".sum") where metric.name == "db_compact.duration"
          - extract_count_metric(false, ".count") where metric.name == "db_compact.duration"
          - set(metric.unit, "") where metric.name == "db_compact.duration.sum"
          - set(metric.unit, "") where metric.name == "db_compact.duration.count"
          - set(metric.name, "db_compact.duration.ms.sum") where metric.name == "db_compact.duration.sum"
          - set(metric.name, "db_compact.duration.ms.count") where metric.name == "db_compact.duration.count"
  filter/drop_db_compact_histogram:
    metrics:
      metric:
        - 'metric.name == "db_compact.duration"'
{{- end }}
{{- if or (.Values.presets.spanMetrics.dbMetrics.enabled) (.Values.presets.spanMetrics.compactMetrics.enabled) (.Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled) }}
service:
  pipelines:
{{- if .Values.presets.spanMetrics.dbMetrics.enabled }}
    traces/db:
      exporters:
      - spanmetrics/db
      processors:
      - filter/db_spanmetrics
      - transform/db
      receivers:
      - forward/db
{{- end }}
{{- if .Values.presets.spanMetrics.compactMetrics.enabled }}
    traces/compact:
      exporters:
      - spanmetrics/compact
      processors:
      - transform/compact
      receivers:
      - forward/compact
    metrics/compact:
      receivers:
      - spanmetrics/compact
      processors:
      - memory_limiter
      - transform/spanmetrics
      {{- if .Values.presets.spanMetrics.compactMetrics.dropHistogram }}
      - transform/compact_histogram
      - filter/drop_histogram
      {{- end }}
      exporters:
      - coralogix
{{- end }}
{{- if .Values.presets.spanMetrics.dbMetrics.compactMetrics.enabled }}
    traces/db_compact:
      exporters:
      - spanmetrics/db_compact
      processors:
      - filter/db_compact_spanmetrics
      - transform/db_compact
      receivers:
      - forward/db_compact
    metrics/db_compact:
      receivers:
      - spanmetrics/db_compact
      processors:
      - memory_limiter
      - transform/spanmetrics
      {{- if .Values.presets.spanMetrics.dbMetrics.compactMetrics.dropHistogram }}
      - transform/db_compact_histogram
      - filter/drop_db_compact_histogram
      {{- end }}
      exporters:
      - coralogix
{{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.spanMetricsMulti.extraDimensions" -}}
{{- $extra := .Values.presets.spanMetricsMulti.extraDimensions | default list -}}
{{- $extraNames := list -}}
{{- range $extra -}}
{{- $extraNames = append $extraNames .name -}}
{{- end -}}
{{- if $extra }}
{{- $extra | toYaml }}
{{- end }}
{{- $multiErrorTracking := .Values.presets.spanMetricsMulti.errorTracking -}}
{{- $errorTrackingEnabled := false -}}
{{- if and $multiErrorTracking (hasKey $multiErrorTracking "enabled") -}}
{{- $errorTrackingEnabled = $multiErrorTracking.enabled -}}
{{- else -}}
{{- $errorTrackingEnabled = .Values.presets.spanMetrics.errorTracking.enabled -}}
{{- end -}}
{{- $generatedNames := list -}}
{{- if $errorTrackingEnabled }}
{{- $generatedNames = concat $generatedNames (list "http.response.status_code" "rpc.grpc.status_code") -}}
{{- end }}
{{- $multiServiceVersion := .Values.presets.spanMetricsMulti.serviceVersion -}}
{{- if and $multiServiceVersion $multiServiceVersion.enabled }}
{{- $generatedNames = append $generatedNames "service.version" -}}
{{- end }}
{{- $multiMessaging := .Values.presets.spanMetricsMulti.messagingDimensions -}}
{{- $messagingEnabled := .Values.presets.spanMetrics.messagingDimensions.enabled -}}
{{- if and $multiMessaging (hasKey $multiMessaging "enabled") -}}
{{- $messagingEnabled = $multiMessaging.enabled -}}
{{- end -}}
{{- if $messagingEnabled }}
{{- $generatedNames = concat $generatedNames (list "messaging.system" "messaging.destination.name" "messaging.operation.type" "messaging.consumer.group.name") -}}
{{- end }}
{{- range ($generatedNames | uniq) }}
{{- if not (has . $extraNames) }}
- name: {{ . }}
{{- end }}
{{- end }}
{{- end}}

{{- define "opentelemetry-collector.applySpanMetricsMultiConfig" -}}
{{- $sm := mergeOverwrite (dict "dbMetrics" (dict "enabled" false "compactMetrics" (dict "enabled" false)) "compactMetrics" (dict "enabled" false)) .Values.Values.presets.spanMetricsMulti }}
{{- $hasSpanNameReplacePattern := and $sm.spanNameReplacePattern (gt (len $sm.spanNameReplacePattern) 0) }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.spanMetricsMultiConfig" .Values | fromYaml) .config }}
{{- $tracesPipeline := deepCopy $config.service.pipelines.traces }}
{{- $_ := set $tracesPipeline "processors" (list) }}
{{- $_ := set $tracesPipeline "receivers" (list "routing") }}
{{- range $index, $cfg := $sm.configs }}
{{- $pipeline := deepCopy $tracesPipeline}}
{{- $pipelineKey := (printf "traces/%d" $index) }}
{{- $_ := set $pipeline "exporters" (append $pipeline.exporters (printf "spanmetrics/%d" $index) ) }}
{{- $_ := merge $config.service.pipelines (dict $pipelineKey $pipeline )  }}
{{- end }}
{{- $pipeline := deepCopy $tracesPipeline}}
{{- $_ := set $pipeline "exporters" (append $pipeline.exporters "spanmetrics/default" ) }}
{{- $_ := merge $config.service.pipelines (dict "traces/default" $pipeline )  }}
{{- if $config.service.pipelines.traces }}
{{- $tracesExporters := list "routing" }}
{{- if $sm.dbMetrics.enabled }}
{{- $tracesExporters = append $tracesExporters "forward/db" | uniq }}
{{- end }}
{{- if $sm.compactMetrics.enabled }}
{{- $tracesExporters = append $tracesExporters "forward/compact" | uniq }}
{{- end }}
{{- if $sm.dbMetrics.compactMetrics.enabled }}
{{- $tracesExporters = append $tracesExporters "forward/db_compact" | uniq }}
{{- end }}
{{- $_ := set $config.service.pipelines.traces "exporters" $tracesExporters }}
{{- if not (has "transform/spanmetricsmulti" $config.service.pipelines.traces.processors) }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "transform/spanmetricsmulti" | uniq) }}
{{- end }}
{{- if $hasSpanNameReplacePattern }}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "transform/span_name" | uniq) }}
{{- end }}
{{- end }}
{{- if $config.service.pipelines.metrics }}
{{- $metricsExporters := $config.service.pipelines.metrics.exporters | default (list "coralogix") }}
{{- range $index, $cfg := $sm.configs }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers (printf "spanmetrics/%d" $index))  }}
{{- end }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "spanmetrics/default")  }}
{{- if $sm.dbMetrics.enabled }}
{{- if not (has "spanmetrics/db" $config.service.pipelines.metrics.receivers) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "spanmetrics/db" | uniq) }}
{{- end }}
{{- end }}
{{- if and ($config.service.pipelines.metrics) (not (has "transform/spanmetricsmulti" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/spanmetricsmulti" | uniq)  }}
{{- end }}
{{- if index $config.service.pipelines "metrics/compact" }}
{{- $_ := set (index $config.service.pipelines "metrics/compact") "exporters" $metricsExporters }}
{{- end }}
{{- if index $config.service.pipelines "metrics/db_compact" }}
{{- $_ := set (index $config.service.pipelines "metrics/db_compact") "exporters" $metricsExporters }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.spanMetricsMultiConfig" -}}
{{- $sm := mergeOverwrite (dict "dbMetrics" (dict "enabled" false "compactMetrics" (dict "enabled" false)) "compactMetrics" (dict "enabled" false)) .Values.presets.spanMetricsMulti }}
connectors:
  routing:
    default_pipelines: [traces/default]
    error_mode: ignore
    table:
      {{- range $index, $cfg := .Values.presets.spanMetricsMulti.configs }}
      - statement: {{ $cfg.selector | toYaml }}
        pipelines: [traces/{{- $index }}]
      {{- end }}
  spanmetrics/default:
{{- if .Values.presets.spanMetricsMulti.namespace }}
    namespace: "{{ .Values.presets.spanMetricsMulti.namespace }}"
{{- else if .Values.presets.spanMetrics.namespace }}
    namespace: "{{ .Values.presets.spanMetrics.namespace }}"
{{- else }}
    namespace: ""
{{- end }}
    aggregation_cardinality_limit: {{ .Values.presets.spanMetricsMulti.aggregationCardinalityLimit }}
    add_resource_attributes: true
    histogram:
      unit: ms
      explicit:
        buckets: {{ .Values.presets.spanMetricsMulti.defaultHistogramBuckets | toYaml | nindent 12 }}
    {{- if .Values.presets.spanMetricsMulti.collectionInterval }}
    metrics_flush_interval: "{{ .Values.presets.spanMetricsMulti.collectionInterval }}"
    {{- else }}
    metrics_flush_interval: 15s
    {{- end }}
    {{- if .Values.presets.spanMetricsMulti.metricsExpiration }}
    metrics_expiration: "{{ .Values.presets.spanMetricsMulti.metricsExpiration }}"
    {{- else }}
    metrics_expiration: 0
    {{- end }}
    {{- if .Values.presets.spanMetricsMulti.seriesExpiration }}
    series_expiration: "{{ .Values.presets.spanMetricsMulti.seriesExpiration }}"
    {{- end }}
    {{- $extraDimensions := include "opentelemetry-collector.spanMetricsMulti.extraDimensions" . }}
    {{- if and $extraDimensions (gt (len $extraDimensions) 0) }}
    dimensions:
    {{- $extraDimensions |  nindent 10 }}
    {{- end }}
  {{- $root := . }}
  {{- range $index, $cfg := .Values.presets.spanMetricsMulti.configs }}
  spanmetrics/{{- $index -}}:
    {{- if $root.Values.presets.spanMetricsMulti.namespace }}
    namespace: "{{ $root.Values.presets.spanMetricsMulti.namespace }}"
    {{- else }}
    namespace: ""
    {{- end }}
    aggregation_cardinality_limit: {{ $root.Values.presets.spanMetricsMulti.aggregationCardinalityLimit }}
    add_resource_attributes: true
    histogram:
      unit: ms
      explicit:
        buckets: {{ $cfg.histogramBuckets | toYaml | nindent 12 }}
    {{- if $root.Values.presets.spanMetricsMulti.collectionInterval }}
    metrics_flush_interval: "{{ $root.Values.presets.spanMetricsMulti.collectionInterval }}"
    {{- else }}
    metrics_flush_interval: 15s
    {{- end }}
    {{- if $root.Values.presets.spanMetricsMulti.metricsExpiration }}
    metrics_expiration: "{{ $root.Values.presets.spanMetricsMulti.metricsExpiration }}"
    {{- else }}
    metrics_expiration: 0
    {{- end }}
    {{- if $root.Values.presets.spanMetricsMulti.seriesExpiration }}
    series_expiration: "{{ $root.Values.presets.spanMetricsMulti.seriesExpiration }}"
    {{- end }}
    {{- $extraDimensions := include "opentelemetry-collector.spanMetricsMulti.extraDimensions" $root }}
    {{- if and $extraDimensions (gt (len $extraDimensions) 0) }}
    dimensions:
    {{- $extraDimensions | nindent 10 }}
    {{- end }}
  {{- end }}
{{- include "opentelemetry-collector.spanMetricsMultiExtras.connectors" (dict "preset" $sm "histogramBuckets" .Values.presets.spanMetricsMulti.defaultHistogramBuckets) }}
{{- if or (include "opentelemetry-collector.spanMetricsMultiExtrasEnabled" $sm) true }}
processors:
{{- end }}
  transform/spanmetricsmulti:
    error_mode: silent
    metric_statements:
      - context: datapoint
        statements:
        {{- include "opentelemetry-collector.spanMetricsStatusCodeStatements" . | nindent 8 }}
    trace_statements:
      - context: resource
        statements:
        {{- include "opentelemetry-collector.spanMetrics.resourceStatements" . | nindent 8 }}
      - context: span
        statements:
        # Current DB semantic conventions set only db.system.name; the spanmetrics dimension is db.system, as in transform/db.
        - set(span.attributes["db.system"], span.attributes["db.system.name"]) where span.attributes["db.system.name"] != nil and span.attributes["db.system"] == nil
        {{- range $index, $pattern := .Values.presets.spanMetricsMulti.transformStatements }}
        - {{ $pattern }}
        {{- end }}
{{- include "opentelemetry-collector.spanMetricsMultiExtras.processors" (dict "preset" $sm) }}
{{- include "opentelemetry-collector.spanMetricsMultiExtras.service" (dict "preset" $sm "transformProcessor" "transform/spanmetricsmulti") }}
{{- end }}

{{- define "opentelemetry-collector.applyKubernetesResourcesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.kubernetesResourcesConfig" .Values | fromYaml) .config }}
{{- if .Values.Values.presets.kubernetesResources.karpenter.enabled }}
{{- /* Added after the merge, so that a custom processors list can't leave it out and export user data. */}}
{{- with index $config.service.pipelines "logs/resource_catalog" }}
{{- $_ := set . "processors" (append (.processors | default list) "transform/remove_ec2nodeclass_user_data" | uniq) }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.kubernetesResourcesConfig" -}}
{{- $distribution := .Values.distribution | default "" }}
{{- $provider := include "opentelemetry-collector.inferProvider" (dict "distribution" $distribution "topLevelProvider" .Values.provider "explicitProvider" .Values.presets.resourceDetection.provider) }}
{{- $isK8s := and (ne $distribution "standalone") (ne $distribution "ecs") (ne $distribution "macos") }}

{{/* Determine cloud detectors for resource catalog based on provider */}}
{{/* First check if user explicitly set cloud detectors - if so, use those */}}
{{- $catalogDetectors := .Values.presets.resourceDetection.detectors.cloud }}
{{- $resourceDetectionEnabled := .Values.presets.resourceDetection.enabled }}
{{- if not $catalogDetectors }}
{{- if eq $provider "aws" }}
  {{- $awsCatalogStr := include "opentelemetry-collector.awsCloudDetectors" (dict "distribution" $distribution "mode" .Values.mode "isK8s" $isK8s "provider" $provider "resourceDetectionEnabled" $resourceDetectionEnabled) }}
  {{- $catalogDetectors = list }}
  {{- if ne $awsCatalogStr "" }}
  {{- range split "," $awsCatalogStr }}
  {{- $catalogDetectors = append $catalogDetectors (trim .) }}
  {{- end }}
  {{- end }}
{{- else if eq $provider "azure" }}
  {{- if $isK8s }}
    {{- $catalogDetectors = (list "azure" "aks") }}
  {{- else }}
    {{- $catalogDetectors = (list "azure") }}
  {{- end }}
{{- else if eq $provider "gcp" }}
  {{- $catalogDetectors = (list "gcp") }}
{{- else if eq $provider "on-prem" }}
  {{- if $isK8s }}
    {{- $catalogDetectors = (list "k8snode") }}
  {{- else }}
    {{- $catalogDetectors = (list) }}
  {{- end }}
{{- else }}
  {{/* Backward compatibility: no provider set = try all cloud providers (match resourcedetection/region) */}}
  {{- if $isK8s }}
    {{- $catalogDetectors = (list "gcp" "ec2" "azure" "eks") }}
  {{- else }}
    {{- $catalogDetectors = (list "gcp" "ec2" "azure") }}
  {{- end }}
{{- end }}
{{- end }}

processors:
  {{- if .Values.presets.kubernetesResources.filterWorkflows.enabled }}
  filter/workflow:
    error_mode: silent
    logs:
      log_record:
        # Keeps pods that use a GPU or a claim. extendedResourceClaimStatus covers claims made through any resource name.
        - 'log.body["object"]["kind"] == "Pod" and not IsMatch(String(log.body["object"]["metadata"]["ownerReferences"]), ".*StatefulSet.*|.*ReplicaSet.*|.*Job.*|.*DaemonSet.*") and not IsMatch(String(log.body["object"]["spec"]), "\"(requests|limits)\":{[^}]*\"(nvidia[.]com|amd[.]com|gpu[.]intel[.]com|deviceclass[.]resource[.]kubernetes[.]io)/|\"resourceClaims\":[[]") and log.body["object"]["status"]["extendedResourceClaimStatus"] == nil'
        - 'log.body["kind"] == "Pod" and not IsMatch(String(log.body["metadata"]["ownerReferences"]), ".*StatefulSet.*|.*ReplicaSet.*|.*Job.*|.*DaemonSet.*") and not IsMatch(String(log.body["spec"]), "\"(requests|limits)\":{[^}]*\"(nvidia[.]com|amd[.]com|gpu[.]intel[.]com|deviceclass[.]resource[.]kubernetes[.]io)/|\"resourceClaims\":[[]") and log.body["status"]["extendedResourceClaimStatus"] == nil'
  {{- end }}
  {{- if .Values.presets.kubernetesResources.filterStatements }}
  filter/workflow-custom:
    error_mode: silent
    logs:
      log_record:
        {{- range $index, $stmt := .Values.presets.kubernetesResources.filterStatements }}
        - {{ $stmt }}
        {{- end }}
  {{- end }}
  transform/entity-event:
    error_mode: silent
    log_statements:
      - context: log
        statements:
          - set(log.attributes["otel.entity.interval"], Milliseconds(Duration("1h")))
  {{- if .Values.presets.kubernetesResources.dropManagedFields.enabled }}
  transform/remove_managed_fields:
    error_mode: silent
    log_statements:
      - context: log
        statements:
          - delete_key(log.body["object"]["metadata"], "managedFields")
          - delete_key(log.body["metadata"], "managedFields")
  {{- end }}
  {{- if .Values.presets.kubernetesResources.karpenter.enabled }}
  # EC2NodeClass userData can hold secrets. kubectl apply and similar tools copy it into annotations.
  # propagate: drop the data rather than export it if a statement fails.
  transform/remove_ec2nodeclass_user_data:
    error_mode: propagate
    log_statements:
      - context: log
        conditions:
          - log.body["object"]["kind"] == "EC2NodeClass"
        statements:
          - delete_key(log.body["object"]["spec"], "userData") where IsMap(log.body["object"]["spec"])
          - delete_key(log.body["object"]["metadata"], "annotations") where IsMap(log.body["object"]["metadata"])
      - context: log
        conditions:
          - log.body["kind"] == "EC2NodeClass"
        statements:
          - delete_key(log.body["spec"], "userData") where IsMap(log.body["spec"])
          - delete_key(log.body["metadata"], "annotations") where IsMap(log.body["metadata"])
  {{- end }}
  {{- if .Values.presets.kubernetesResources.transformStatements }}
  transform/kubernetes_transform:
    error_mode: silent
    log_statements:
      {{- range $index, $stmt := .Values.presets.kubernetesResources.transformStatements }}
      - {{ $stmt }}
      {{- end }}
  {{- end }}
  {{- if gt (len $catalogDetectors) 0 }}
  resourcedetection/resource_catalog:
    detectors: {{ $catalogDetectors | toJson }}
    override: true
    timeout: 2s
    {{- if has "eks" $catalogDetectors }}
    eks:
      node_from_env_var: K8S_NODE_NAME
    {{- end }}
    {{- if has "ec2" $catalogDetectors }}
    ec2:
      resource_attributes:
        host.name:
          enabled: false
        host.id:
          enabled: false
        host.image.id:
          enabled: false
        host.type:
          enabled: false
    {{- end }}
    {{- if has "azure" $catalogDetectors }}
    azure:
      resource_attributes:
        host.name:
          enabled: false
        host.id:
          enabled: false
        azure.vm.name:
          enabled: false
        azure.vm.scaleset.name:
          enabled: false
        azure.resourcegroup.name:
          enabled: false
        azure.vm.size:
          enabled: false
    {{- end }}
    {{- if has "gcp" $catalogDetectors }}
    gcp:
      resource_attributes:
        host.id:
          enabled: false
        host.name:
          enabled: false
        host.type:
          enabled: false
        k8s.cluster.name:
          enabled: false
    {{- end }}
    {{- if has "k8snode" $catalogDetectors }}
    k8snode:
      node_from_env_var: K8S_NODE_NAME
    {{- end }}
  {{- end }}
exporters:
  coralogix/resource_catalog:
    timeout: "30s"
    private_key: "${CORALOGIX_PRIVATE_KEY}"
    domain: "{{.Values.global.domain}}"
    application_name: "resource"
    subsystem_name: "catalog"
    logs:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" .Values.distribution "version" .Values.global.version) }}"
        x-coralogix-ingress: "metadata-as-otlp-logs/v1"
    {{ include "opentelemetry-collector.sendingQueueConfig" .Values.presets.coralogixResourceCatalogExporter.sendingQueue | nindent 4 }}
{{- if .Values.global.additionalEndpoints }}
{{- range $endpoint := .Values.global.additionalEndpoints }}
  {{- if eq $endpoint.enabled true }}
  {{- $exporterSuffix := include "opentelemetry-collector.getExporterSuffix" $endpoint }}
  {{- $exporterName := printf "coralogix/resource_catalog_%s" $exporterSuffix }}
  {{ $exporterName }}:
    timeout: "30s"
    private_key: "{{ $endpoint.privateKey }}"
    domain: "{{ $endpoint.domain }}"
    application_name: "{{ $endpoint.applicationName | default "resource" }}"
    subsystem_name: "{{ $endpoint.subsystemName | default "catalog" }}"
    logs:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" $.Values.distribution "version" $.Values.global.version) }}"
        x-coralogix-ingress: "{{ $endpoint.ingress | default "metadata-as-otlp-logs/v1" }}"
    {{ include "opentelemetry-collector.sendingQueueConfig" $.Values.presets.coralogixResourceCatalogExporter.sendingQueue | nindent 4 }}
  {{- end }}
{{- end }}
{{- end }}

receivers:
  k8sobjects/resource_catalog:
    objects:
      {{- if .Values.presets.kubernetesResources.periodicCollection.enabled }}
      - name: namespaces
        mode: "pull"
        group: ""
        initial_delay: "0s"
      - name: nodes
        mode: "pull"
        group: ""
        initial_delay: "5s"
      - name: persistentvolumeclaims
        mode: "pull"
        group: ""
        initial_delay: "10s"
      - name: persistentvolumes
        mode: "pull"
        group: ""
        initial_delay: "15s"
      - name: pods
        mode: "pull"
        group: ""
        initial_delay: "20s"
      - name: services
        mode: "pull"
        group: ""
        initial_delay: "25s"
      - name: daemonsets
        mode: "pull"
        group: "apps"
        initial_delay: "30s"
      - name: deployments
        mode: "pull"
        group: "apps"
        initial_delay: "35s"
      - name: replicasets
        mode: "pull"
        group: "apps"
        initial_delay: "40s"
      - name: statefulsets
        mode: "pull"
        group: "apps"
        initial_delay: "45s"
      - name: horizontalpodautoscalers
        mode: "pull"
        group: "autoscaling"
        initial_delay: "50s"
      - name: cronjobs
        mode: "pull"
        group: "batch"
        initial_delay: "55s"
      - name: jobs
        mode: "pull"
        group: "batch"
        initial_delay: "60s"
      - name: ingresses
        mode: "pull"
        group: "extensions"
        initial_delay: "65s"
      - name: ingresses
        mode: "pull"
        group: "networking.k8s.io"
        initial_delay: "65s"
      - name: poddisruptionbudgets
        mode: "pull"
        group: "policy"
        initial_delay: "70s"
      - name: clusterrolebindings
        mode: "pull"
        group: "rbac.authorization.k8s.io"
        initial_delay: "75s"
      - name: clusterroles
        mode: "pull"
        group: "rbac.authorization.k8s.io"
        initial_delay: "80s"
      - name: rolebindings
        mode: "pull"
        group: "rbac.authorization.k8s.io"
        initial_delay: "85s"
      - name: roles
        mode: "pull"
        group: "rbac.authorization.k8s.io"
        initial_delay: "90s"
      {{- end }}
      - name: namespaces
        mode: "watch"
        group: ""
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: nodes
        mode: "watch"
        group: ""
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: persistentvolumeclaims
        mode: "watch"
        group: ""
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: persistentvolumes
        mode: "watch"
        group: ""
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: pods
        mode: "watch"
        group: ""
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: daemonsets
        mode: "watch"
        group: "apps"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: deployments
        mode: "watch"
        group: "apps"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: replicasets
        mode: "watch"
        group: "apps"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: statefulsets
        mode: "watch"
        group: "apps"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: horizontalpodautoscalers
        mode: "watch"
        group: "autoscaling"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: cronjobs
        mode: "watch"
        group: "batch"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: jobs
        mode: "watch"
        group: "batch"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: ingresses
        mode: "watch"
        group: "extensions"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: ingresses
        mode: "watch"
        group: "networking.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: poddisruptionbudgets
        mode: "watch"
        group: "policy"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: clusterrolebindings
        mode: "watch"
        group: "rbac.authorization.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: clusterroles
        mode: "watch"
        group: "rbac.authorization.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: rolebindings
        mode: "watch"
        group: "rbac.authorization.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: roles
        mode: "watch"
        group: "rbac.authorization.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
  {{- if .Values.presets.kubernetesResources.karpenter.enabled }}
  # Separate from resource_catalog, so that only Karpenter resources are skipped when missing.
  k8sobjects/karpenter:
    error_mode: ignore
    objects:
      # Matches nothing. The receiver fails to start if the cluster has none of its resources.
      - name: namespaces
        mode: "pull"
        group: ""
        field_selector: "metadata.name=does-not-exist"
        interval: "24h"
      {{- if .Values.presets.kubernetesResources.periodicCollection.enabled }}
      - name: nodepools
        mode: "pull"
        group: "karpenter.sh"
        initial_delay: "95s"
      - name: ec2nodeclasses
        mode: "pull"
        group: "karpenter.k8s.aws"
        initial_delay: "100s"
      {{- end }}
      - name: nodepools
        mode: "watch"
        group: "karpenter.sh"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: ec2nodeclasses
        mode: "watch"
        group: "karpenter.k8s.aws"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
  {{- end }}
  {{- if .Values.presets.kubernetesResources.dynamicResourceAllocation.enabled }}
  # Separate from resource_catalog, so that only these resources are skipped when missing.
  k8sobjects/dynamic_resource_allocation:
    error_mode: ignore
    objects:
      # Matches nothing. The receiver fails to start if the cluster has none of its resources.
      - name: namespaces
        mode: "pull"
        group: ""
        field_selector: "metadata.name=does-not-exist"
        interval: "24h"
      {{- if .Values.presets.kubernetesResources.periodicCollection.enabled }}
      - name: deviceclasses
        mode: "pull"
        group: "resource.k8s.io"
        initial_delay: "105s"
      - name: resourceslices
        mode: "pull"
        group: "resource.k8s.io"
        initial_delay: "110s"
      - name: resourceclaims
        mode: "pull"
        group: "resource.k8s.io"
        initial_delay: "115s"
      {{- end }}
      - name: deviceclasses
        mode: "watch"
        group: "resource.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: resourceslices
        mode: "watch"
        group: "resource.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
      - name: resourceclaims
        mode: "watch"
        group: "resource.k8s.io"
        exclude_watch_type: ["BOOKMARK", "ERROR"]
  {{- end }}
service:
  pipelines:
    logs/resource_catalog:
      exporters:
        - coralogix/resource_catalog
        {{- if .Values.global.additionalEndpoints }}
        {{- range $endpoint := .Values.global.additionalEndpoints }}
        {{- if eq $endpoint.enabled true }}
        {{- $exporterSuffix := include "opentelemetry-collector.getExporterSuffix" $endpoint }}
        - coralogix/resource_catalog_{{ $exporterSuffix }}
        {{- end }}
        {{- end }}
        {{- end }}
      processors:
        - memory_limiter
        {{- if gt (len $catalogDetectors) 0 }}
        - resourcedetection/resource_catalog
        {{- end }}
        - transform/entity-event
        {{- if .Values.presets.kubernetesResources.dropManagedFields.enabled }}
        - transform/remove_managed_fields
        {{- end }}
        {{- if .Values.presets.kubernetesResources.filterWorkflows.enabled }}
        - filter/workflow
        {{- end }}
        {{- if .Values.presets.kubernetesResources.filterStatements }}
        - filter/workflow-custom
        {{- end }}
        - resource/metadata
        {{- if .Values.presets.kubernetesResources.transformStatements }}
        - transform/kubernetes_transform
        {{- end }}
      receivers:
        - k8sobjects/resource_catalog
        {{- if .Values.presets.kubernetesResources.karpenter.enabled }}
        - k8sobjects/karpenter
        {{- end }}
        {{- if .Values.presets.kubernetesResources.dynamicResourceAllocation.enabled }}
        - k8sobjects/dynamic_resource_allocation
        {{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyHostEntityEventsConfig" -}}
{{- if not .Values.Values.presets.hostMetrics.enabled }}
{{- fail "hostEntityEvents preset requires hostMetrics preset to be enabled" }}
{{- end }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.hostEntityEventsConfig" .Values | fromYaml) .config }}
{{- if not (hasKey $config.processors "k8sattributes") }}
{{- $rcPipeline := index $config.service.pipelines "logs/resource_catalog" }}
{{- $_ := set $rcPipeline "processors" (without $rcPipeline.processors "k8sattributes" | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.hostEntityEventsConfig" -}}
{{- /* Infer provider to determine if region detection should be included */ -}}
{{- $distribution := .Values.distribution | default "" }}
{{- $provider := include "opentelemetry-collector.inferProvider" (dict "distribution" $distribution "topLevelProvider" .Values.provider "explicitProvider" .Values.presets.resourceDetection.provider) }}
{{- /* Determine if cloud tags should be collected for infra explorer */ -}}
{{- $useEc2 := and (eq $provider "aws") (ne $distribution "eks/fargate") }}
{{- $useAzure := eq $provider "azure" }}
{{- $useGcp := eq $provider "gcp" }}
exporters:
  coralogix/resource_catalog:
    timeout: "30s"
    private_key: "${CORALOGIX_PRIVATE_KEY}"
    domain: "{{.Values.global.domain}}"
    application_name: "resource"
    subsystem_name: "catalog"
    logs:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" .Values.distribution "version" .Values.global.version) }}"
        x-coralogix-ingress: "metadata-as-otlp-logs/v1"
    {{ include "opentelemetry-collector.sendingQueueConfig" .Values.presets.coralogixResourceCatalogExporter.sendingQueue | nindent 4 }}
{{- if .Values.global.additionalEndpoints }}
{{- range $endpoint := .Values.global.additionalEndpoints }}
  {{- if eq $endpoint.enabled true }}
  {{- $exporterSuffix := include "opentelemetry-collector.getExporterSuffix" $endpoint }}
  {{- $exporterName := printf "coralogix/resource_catalog_%s" $exporterSuffix }}
  {{ $exporterName }}:
    timeout: "30s"
    private_key: "{{ $endpoint.privateKey }}"
    domain: "{{ $endpoint.domain }}"
    application_name: "resource"
    subsystem_name: "catalog"
    logs:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" $.Values.distribution "version" $.Values.global.version) }}"
        x-coralogix-ingress: "metadata-as-otlp-logs/v1"
    {{ include "opentelemetry-collector.sendingQueueConfig" $.Values.presets.coralogixResourceCatalogExporter.sendingQueue | nindent 4 }}
  {{- end }}
{{- end }}
{{- end }}

processors:
  resourcedetection/entity:
    detectors:
      - system
      - env
{{- if $useEc2 }}
      - ec2
{{- end }}
{{- if $useAzure }}
      - azure
{{- end }}
{{- if $useGcp }}
      - gcp
{{- end }}
    timeout: 2s
    override: false
    system:
      resource_attributes:
        host.id:
          enabled: true
        host.cpu.cache.l2.size:
          enabled: true
        host.cpu.stepping:
          enabled: true
        host.cpu.model.name:
          enabled: true
        host.cpu.model.id:
          enabled: true
        host.cpu.family:
          enabled: true
        host.cpu.vendor.id:
          enabled: true
        host.mac:
          enabled: true
        host.ip:
          enabled: true
        os.description:
          enabled: true
{{- if $useEc2 }}
    ec2:
      tags:
        - ".*"
{{- end }}
{{- if $useAzure }}
    azure:
      tags:
        - ".*"
{{- end }}
{{- if $useGcp }}
    gcp:
      # host.type on GKE is fetched from the Compute API (requires compute.instances.get).
      # Without permission the attribute is skipped; labels use the same permission.
      labels:
        - ".*"
{{- end }}
  transform/entity-event:
    error_mode: silent
    log_statements:
      - context: log
        statements:
          - set(log.attributes["otel.entity.id"]["host.id"], resource.attributes["host.id"])
          - merge_maps(log.attributes, resource.attributes, "insert")
      - context: resource
        statements:
          - keep_keys(resource.attributes, [""])
{{- if eq $provider "azure" }}
  transform/azure-host-attributes:
    error_mode: silent
    log_statements:
      - context: log
        statements:
          - set(resource.attributes["host.type"], resource.attributes["azure.vm.size"]) where resource.attributes["azure.vm.size"] != nil and resource.attributes["host.type"] == nil
          - set(resource.attributes["host.name"], resource.attributes["azure.vm.name"]) where resource.attributes["azure.vm.name"] != nil and (resource.attributes["host.name"] == nil or resource.attributes["host.name"] == "")
{{- end }}
service:
  pipelines:
    logs/resource_catalog:
      exporters:
        - coralogix/resource_catalog
        {{- if .Values.global.additionalEndpoints }}
        {{- range $endpoint := .Values.global.additionalEndpoints }}
        {{- if eq $endpoint.enabled true }}
        {{- $exporterSuffix := include "opentelemetry-collector.getExporterSuffix" $endpoint }}
        - coralogix/resource_catalog_{{ $exporterSuffix }}
        {{- end }}
        {{- end }}
        {{- end }}
      processors:
        - memory_limiter
        {{- if .Values.presets.metadata.enabled }}
        - resource/metadata
        {{- end }}
        {{- if .Values.presets.kubernetesAttributes.enabled }}
        - k8sattributes
        {{- end}}
        - resourcedetection/entity
        {{- if and .Values.presets.resourceDetection.enabled .Values.presets.resourceDetection.region.enabled (ne $provider "on-prem") }}
        - resourcedetection/region
        {{- end }}
        {{- if eq $provider "azure" }}
        - transform/azure-host-attributes
        {{- end }}
        - transform/entity-event
      receivers:
        - hostmetrics
{{- end }}


{{- define "opentelemetry-collector.applyLoadBalancingConfig" -}}
{{- $queueConfig := include "opentelemetry-collector.presetSendingQueueConfig" (dict "root" .Values "config" .config "names" (list "loadbalancing") "queue" .Values.Values.presets.loadBalancing.sendingQueue) }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.loadBalancingConfig" (dict "Values" .Values.Values "queueConfig" $queueConfig) | fromYaml) .config }}
{{- $pipelines := list "traces" }}
{{- if .Values.Values.presets.loadBalancing.pipelines }}
  {{- $pipelines = .Values.Values.presets.loadBalancing.pipelines }}
{{- end }}
{{- $includeLogs := has "logs" $pipelines }}
{{- $includeMetrics := has "metrics" $pipelines }}
{{- $includeTraces := has "traces" $pipelines }}
{{- $includeProfiles := has "profiles" $pipelines }}

{{- if and $includeLogs ($config.service.pipelines.logs) (not (has "loadbalancing" $config.service.pipelines.logs.exporters)) }}
{{- $_ := set $config.service.pipelines.logs "exporters" (append $config.service.pipelines.logs.exporters "loadbalancing" | uniq)  }}
{{- end }}
{{- if and $includeMetrics ($config.service.pipelines.metrics) (not (has "loadbalancing" $config.service.pipelines.metrics.exporters)) }}
{{- $_ := set $config.service.pipelines.metrics "exporters" (append $config.service.pipelines.metrics.exporters "loadbalancing" | uniq)  }}
{{- end }}
{{- if and $includeTraces ($config.service.pipelines.traces) (not (has "loadbalancing" $config.service.pipelines.traces.exporters)) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters "loadbalancing" | uniq)  }}
{{- end }}
{{- if and $includeProfiles ($config.service.pipelines.profiles) (not (has "loadbalancing" $config.service.pipelines.profiles.exporters)) }}
{{- $_ := set $config.service.pipelines.profiles "exporters" (append $config.service.pipelines.profiles.exporters "loadbalancing" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.loadBalancingConfig" -}}
exporters:
  loadbalancing:
    routing_key: "{{ .Values.presets.loadBalancing.routingKey }}"
    {{- with .queueConfig }}
    {{- . | nindent 4 }}
    {{- end }}
    protocol:
      otlp:
        tls:
          insecure: true
    resolver:
      {{- if .Values.presets.loadBalancing.k8s.enabled }}
      k8s:
        {{- if .Values.presets.loadBalancing.k8s.service }}
        service: {{ .Values.presets.loadBalancing.k8s.service | quote }}
        {{- end }}
        {{- if .Values.presets.loadBalancing.k8s.ports }}
        ports:
          {{- range .Values.presets.loadBalancing.k8s.ports }}
          - {{ . }}
          {{- end }}
        {{- end }}
        {{- if .Values.presets.loadBalancing.k8s.timeout }}
        timeout: {{ .Values.presets.loadBalancing.k8s.timeout | quote }}
        {{- end }}
      {{- else if and (.Values.presets.loadBalancing.awsCloudMap) (.Values.presets.loadBalancing.awsCloudMap.enabled) }}
      aws_cloud_map:
        namespace: "{{ .Values.presets.loadBalancing.awsCloudMap.namespace }}"
        service_name: "{{ .Values.presets.loadBalancing.awsCloudMap.serviceName }}"
        {{- if .Values.presets.loadBalancing.awsCloudMap.interval }}
        interval: "{{ .Values.presets.loadBalancing.awsCloudMap.interval }}"
        {{- end }}
        {{- if .Values.presets.loadBalancing.awsCloudMap.port }}
        port: {{ .Values.presets.loadBalancing.awsCloudMap.port }}
        {{- end }}
      {{- else }}
      dns:
        hostname: "{{ .Values.presets.loadBalancing.hostname }}"
        {{- if .Values.presets.loadBalancing.dnsResolverInterval }}
        interval: "{{ .Values.presets.loadBalancing.dnsResolverInterval }}"
        {{- end }}
        {{- if .Values.presets.loadBalancing.dnsResolverTimeout }}
        timeout: "{{ .Values.presets.loadBalancing.dnsResolverTimeout }}"
        {{- end }}
      {{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyOtlpExporterConfig" -}}
{{- $pipelines := list "all" }}
{{- if .Values.Values.presets.otlpExporter.pipelines }}
  {{- $pipelines = .Values.Values.presets.otlpExporter.pipelines }}
{{- end }}
{{- $includeLogs := or (has "all" $pipelines) (has "logs" $pipelines) }}
{{- $includeMetrics := or (has "all" $pipelines) (has "metrics" $pipelines) }}
{{- $includeTraces := or (has "all" $pipelines) (has "traces" $pipelines) }}
{{- $includeProfiles := or (has "all" $pipelines) (has "profiles" $pipelines) }}
{{- $names := ternary (list "otlp" "otlp_grpc") (list "otlp") .Values.Values.rewriteDeprecatedComponentNames }}
{{- $queueConfig := include "opentelemetry-collector.presetSendingQueueConfig" (dict "root" .Values "config" .config "names" $names "queue" .Values.Values.presets.otlpExporter.sendingQueue) }}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.otlpExporterConfig" (dict "Values" .Values.Values "queueConfig" $queueConfig) | fromYaml) .config }}

{{- if and $includeLogs ($config.service.pipelines.logs) (not (has "otlp" $config.service.pipelines.logs.exporters)) }}
{{- $_ := set $config.service.pipelines.logs "exporters" (append $config.service.pipelines.logs.exporters "otlp" | uniq)  }}
{{- end }}
{{- if and $includeMetrics ($config.service.pipelines.metrics) (not (has "otlp" $config.service.pipelines.metrics.exporters)) }}
{{- $_ := set $config.service.pipelines.metrics "exporters" (append $config.service.pipelines.metrics.exporters "otlp" | uniq)  }}
{{- end }}
{{- if and $includeTraces ($config.service.pipelines.traces) (not (has "otlp" $config.service.pipelines.traces.exporters)) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters "otlp" | uniq)  }}
{{- end }}
{{- if and $includeProfiles ($config.service.pipelines.profiles) (not (has "otlp" $config.service.pipelines.profiles.exporters)) }}
{{- $_ := set $config.service.pipelines.profiles "exporters" (append $config.service.pipelines.profiles.exporters "otlp" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.sendingQueueConfig" -}}
{{- with . }}
sending_queue:
  {{- if hasKey . "enabled" }}
  enabled: {{ .enabled }}
  {{- end }}
  {{- if hasKey . "numConsumers" }}
  num_consumers: {{ .numConsumers }}
  {{- end }}
  {{- if hasKey . "waitForResult" }}
  wait_for_result: {{ .waitForResult }}
  {{- end }}
  {{- if hasKey . "blockOnOverflow" }}
  block_on_overflow: {{ .blockOnOverflow }}
  {{- end }}
  {{- if .sizer }}
  sizer: {{ .sizer | quote }}
  {{- end }}
  {{- if hasKey . "queueSize" }}
  queue_size: {{ .queueSize }}
  {{- end }}
  {{- if .storage }}
  storage: {{ .storage | quote }}
  {{- end }}
  {{- with .batch }}
  batch:
    {{- if .flushTimeout }}
    flush_timeout: {{ .flushTimeout | quote }}
    {{- end }}
    {{- if hasKey . "minSize" }}
    min_size: {{ .minSize }}
    {{- end }}
    {{- if hasKey . "maxSize" }}
    max_size: {{ .maxSize }}
    {{- end }}
    {{- if hasKey . "sizer" }}
    sizer: {{ .sizer | quote }}
    {{- end }}
  {{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.otlpExporterConfig" -}}
{{- $endpoint := required "presets.otlpExporter.endpoint must be set when the otlpExporter preset is enabled." .Values.presets.otlpExporter.endpoint }}
exporters:
  otlp:
    endpoint: {{ $endpoint | quote }}
    {{- with .queueConfig }}
    {{- . | nindent 4 }}
    {{- end }}
    {{- with .Values.presets.otlpExporter.headers }}
    headers:
{{ toYaml . | nindent 6 }}
    {{- end }}
    {{- with .Values.presets.otlpExporter.tls }}
    tls:
{{ toYaml . | nindent 6 }}
    {{- end }}
{{- end }}

{{- define "opentelemetry-collector.presetSendingQueueConfig" -}}
{{- if .queue }}
  {{- $values := .root.Values }}
  {{- $exporter := dict }}
  {{- $exporters := .config.exporters | default dict }}
  {{- $extraExporters := $values.extraConfig.exporters | default dict }}
  {{- range .names }}
    {{- $exporter = mustMergeOverwrite $exporter (deepCopy (get $extraExporters . | default dict)) (deepCopy (get $exporters . | default dict)) }}
  {{- end }}
  {{- $endpoint := get ($exporter.protocol | default dict) "otlp" | default dict }}
  {{- /* Keep raw queue settings and existing per-backend batching. */}}
  {{- if not (hasKey $exporter "sending_queue") }}
    {{- if not .queue.enabled }}
sending_queue:
  enabled: false
    {{- else if not (hasKey ($endpoint.sending_queue | default dict) "batch") }}
      {{- include "opentelemetry-collector.sendingQueueConfig" .queue }}
      {{- if not .queue.batch }}
  batch: null
      {{- end }}
    {{- end }}
  {{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyCoralogixExporterConfig" -}}
{{- $coralogixConfig := include "opentelemetry-collector.coralogixExporterConfig" .Values | fromYaml -}}
{{- $config := .config -}}
{{- $pipeline := list "all" }}
{{- if .Values.Values.presets.coralogixExporter.pipelines }}
  {{- $pipeline = .Values.Values.presets.coralogixExporter.pipelines }}
{{- else if .Values.Values.presets.coralogixExporter.pipeline }}
  {{- $pipeline = list .Values.Values.presets.coralogixExporter.pipeline }}
{{- end }}

{{- $includeLogs := or (has "all" $pipeline) (has "logs" $pipeline) }}
{{- $includeMetrics := or (has "all" $pipeline) (has "metrics" $pipeline) }}
{{- $includeTraces := or (has "all" $pipeline) (has "traces" $pipeline) }}
{{- $includeProfiles := or (has "all" $pipeline) (has "profiles" $pipeline) }}

{{- /* Extract exporter names BEFORE merge, since mustMergeOverwrite modifies first argument in-place */ -}}
{{- $exporterNames := keys $coralogixConfig | sortAlpha }}
{{- /* Merge coralogix exporters into the existing exporters section */ -}}
{{- $_ := set $config "exporters" (mustMergeOverwrite $coralogixConfig $config.exporters) -}}

{{- range $exporterName := $exporterNames }}
  {{- if and $includeLogs ($config.service.pipelines.logs) (not (has $exporterName $config.service.pipelines.logs.exporters)) }}
  {{- $_ := set $config.service.pipelines.logs "exporters" (append $config.service.pipelines.logs.exporters $exporterName | uniq) }}
  {{- end }}
  {{- if and $includeMetrics ($config.service.pipelines.metrics) (not (has $exporterName $config.service.pipelines.metrics.exporters)) }}
  {{- $_ := set $config.service.pipelines.metrics "exporters" (append $config.service.pipelines.metrics.exporters $exporterName | uniq) }}
  {{- end }}
  {{- if and $includeTraces ($config.service.pipelines.traces) (not (has $exporterName $config.service.pipelines.traces.exporters)) }}
  {{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters $exporterName | uniq) }}
  {{- end }}
  {{- if and $includeProfiles ($config.service.pipelines.profiles) (not (has $exporterName $config.service.pipelines.profiles.exporters)) }}
  {{- $_ := set $config.service.pipelines.profiles "exporters" (append $config.service.pipelines.profiles.exporters $exporterName | uniq) }}
  {{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.coralogixExporterConfig" -}}
{{- $endpoints := list }}
{{- $mainEndpoint := dict
    "name" "coralogix"
    "domain" (.Values.presets.coralogixExporter.domain | default .Values.global.domain)
    "privateKey" .Values.presets.coralogixExporter.privateKey
    "version" (.Values.presets.coralogixExporter.version | default .Values.global.version)
    "defaultApplicationName" (.Values.presets.coralogixExporter.defaultApplicationName | default .Values.global.defaultApplicationName)
    "defaultSubsystemName" (.Values.presets.coralogixExporter.defaultSubsystemName | default .Values.global.defaultSubsystemName)
}}
{{- $endpoints = append $endpoints $mainEndpoint }}
{{- if .Values.presets.coralogixExporter.additionalEndpoints | default .Values.global.additionalEndpoints }}
  {{- range $idx, $endpoint := (.Values.presets.coralogixExporter.additionalEndpoints | default .Values.global.additionalEndpoints) }}
    {{- if eq $endpoint.enabled true }}
      {{- /* Use custom name if provided, otherwise sanitize domain to create valid YAML key */ -}}
      {{- $exporterName := "" }}
      {{- if $endpoint.name }}
        {{- $exporterName = printf "coralogix/%s" $endpoint.name }}
      {{- else }}
        {{- $sanitizedDomain := $endpoint.domain | replace "https://" "" | replace "http://" "" | replace ":" "_" | replace "/" "_" | replace "." "_" }}
        {{- $exporterName = printf "coralogix/%s" $sanitizedDomain }}
      {{- end }}
      {{- $endpointConfig := dict
          "name" $exporterName
          "domain" $endpoint.domain
          "privateKey" $endpoint.privateKey
          "version" (default $.Values.global.version)
          "defaultApplicationName" (default $.Values.global.defaultApplicationName )
          "defaultSubsystemName" (default $.Values.global.defaultSubsystemName)
      }}
      {{- $endpoints = append $endpoints $endpointConfig }}
    {{- end }}
  {{- end }}
{{- end }}
{{- range $endpoint := $endpoints }}
  {{ $endpoint.name }}:
    timeout: "30s"
    private_key: "{{ $endpoint.privateKey }}"
    domain: "{{ $endpoint.domain }}"
    {{- with $.Values.presets.coralogixExporter.keepalive }}
    domain_settings:
      keepalive:
{{ toYaml . | nindent 8 }}
    {{- end }}
    logs:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" $.Values.distribution "version" $endpoint.version) }}"
    metrics:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" $.Values.distribution "version" $endpoint.version) }}"
    traces:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" $.Values.distribution "version" $endpoint.version) }}"
    profiles:
      headers:
        X-Coralogix-Distribution: "{{ include "opentelemetry-collector.coralogixDistribution" (dict "distribution" $.Values.distribution "version" $endpoint.version) }}"
        x-coralogix-ingress: "otlp/v1.10.0"
    application_name: "{{ $endpoint.defaultApplicationName }}"
    subsystem_name: "{{ $endpoint.defaultSubsystemName }}"
    application_name_attributes:
      {{- if eq $.Values.distribution "ecs" }}
      - "aws.ecs.cluster.name"
      - "aws.ecs.task.definition.family"
      {{- else if or (eq $.Values.distribution "standalone") (eq $.Values.distribution "macos") }}
      - "cx.application.name"
      - "service.namespace"
      {{- else }}
      - "k8s.namespace.name"
      - "service.namespace"
      {{- end }}
    subsystem_name_attributes:
      {{- if eq $.Values.distribution "ecs" }}
      - "aws.ecs.container.name"
      - "aws.ecs.docker.name"
      - "docker.name"
      {{- else if or (eq $.Values.distribution "standalone") (eq $.Values.distribution "macos") }}
      - "cx.subsystem.name"
      - "service.name"
      {{- else }}
      - "k8s.deployment.name"
      - "k8s.statefulset.name"
      - "k8s.daemonset.name"
      - "k8s.cronjob.name"
      {{- if eq $.Values.distribution "eks/fargate" }}
      - "k8s.job.name"
      - "k8s.container.name"
      - "k8s.node.name"
      {{- end }}
      - "service.name"
      {{- end }}
    {{- with $.Values.presets.coralogixExporter.retryOnFailure }}
    retry_on_failure:
      {{- if hasKey . "enabled" }}
      enabled: {{ .enabled }}
      {{- end }}
      {{- if .initialInterval }}
      initial_interval: "{{ .initialInterval }}"
      {{- end }}
      {{- if .maxInterval }}
      max_interval: "{{ .maxInterval }}"
      {{- end }}
      {{- if hasKey . "maxElapsedTime" }}
      max_elapsed_time: "{{ .maxElapsedTime }}"
      {{- end }}
      {{- if hasKey . "multiplier" }}
      multiplier: {{ .multiplier }}
      {{- end }}
    {{- end }}
    {{ include "opentelemetry-collector.sendingQueueConfig" $.Values.presets.coralogixExporter.sendingQueue | nindent 4 }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.kubernetesAttributesConfig" -}}
processors:
  k8sattributes:
  {{- if or (eq .Values.mode "daemonset") .Values.presets.kubernetesAttributes.nodeFilter.enabled }}
    filter:
      node_from_env_var: K8S_NODE_NAME
  {{- end }}
    passthrough: false
    pod_association:
    - sources:
      - from: resource_attribute
        name: k8s.pod.ip
    - sources:
      - from: resource_attribute
        name: k8s.pod.uid
    - sources:
      - from: connection
    - sources:
      - from: resource_attribute
        name: k8s.job.name
    extract:
      metadata:
        - "k8s.namespace.name"
        - "k8s.deployment.name"
        - "k8s.statefulset.name"
        - "k8s.daemonset.name"
        - "k8s.cronjob.name"
        - "k8s.job.name"
        - "k8s.node.name"
        - "k8s.pod.name"
        {{- if .Values.presets.kubernetesAttributes.podUid.enabled }}
        - "k8s.pod.uid"
        {{- end }}
        {{- if .Values.presets.kubernetesAttributes.podStartTime.enabled }}
        - "k8s.pod.start_time"
        {{- end }}
      {{- if .Values.presets.kubernetesAttributes.extractAllPodLabels }}
      labels:
        - tag_name: $$1
          key_regex: (.*)
          from: pod
      {{- end }}
      {{- if .Values.presets.kubernetesAttributes.extractAllPodAnnotations }}
      annotations:
        - tag_name: $$1
          key_regex: (.*)
          from: pod
      {{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyEcsAttributesContainerLogsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.ecsAttributesContainerLogsConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.logs) (not (has "ecsattributes/container-logs" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (prepend $config.service.pipelines.logs.processors "ecsattributes/container-logs" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.traces) (not (has "ecsattributes/container-logs" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "ecsattributes/container-logs" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.profiles) (not (has "ecsattributes/container-logs" $config.service.pipelines.profiles.processors)) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (prepend $config.service.pipelines.profiles.processors "ecsattributes/container-logs" | uniq)  }}
{{- end }}
{{- if and .Values.Values.presets.ecsAttributesContainerLogs.profilesServiceName.enabled ($config.service.pipelines.profiles) }}
{{- $config = mustMergeOverwrite (include "opentelemetry-collector.ecsAttributesContainerLogsProfilesServiceNameConfig" .Values | fromYaml) $config }}
{{- if not (has "transform/profiles-ecs-service-name" $config.service.pipelines.profiles.processors) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (append $config.service.pipelines.profiles.processors "transform/profiles-ecs-service-name" | uniq)  }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.ecsAttributesContainerLogsConfig" -}}
processors:
  ecsattributes/container-logs:
    container_id:
      sources:
        - "log.file.path"
        - "container.id"
{{- end }}

{{- define "opentelemetry-collector.ecsAttributesContainerLogsProfilesServiceNameConfig" -}}
processors:
  transform/profiles-ecs-service-name:
    profile_statements:
      - context: resource
        statements:
          - set(resource.attributes["service.name"], resource.attributes["aws.ecs.task.definition.family"]) where (resource.attributes["service.name"] == nil or resource.attributes["service.name"] == "") and resource.attributes["aws.ecs.task.definition.family"] != nil and resource.attributes["aws.ecs.task.definition.family"] != ""
          - set(resource.attributes["service.name"], resource.attributes["aws.ecs.container.name"]) where (resource.attributes["service.name"] == nil or resource.attributes["service.name"] == "") and resource.attributes["aws.ecs.container.name"] != nil and resource.attributes["aws.ecs.container.name"] != ""
{{- end }}

{{- define "opentelemetry-collector.applyResourceDetectionConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.resourceDetectionConfig" .Values | fromYaml) .config }}
{{- $pipeline := "all" }}
{{- with .Values.Values.presets.resourceDetection.pipeline }}
{{- $pipeline = . }}
{{- end }}
{{- $regionEnabled := .Values.Values.presets.resourceDetection.region.enabled }}
{{- /* Infer provider to match processor creation logic */ -}}
{{- $distribution := .Values.Values.distribution | default "" }}
{{- $provider := include "opentelemetry-collector.inferProvider" (dict "distribution" $distribution "topLevelProvider" .Values.Values.provider "explicitProvider" .Values.Values.presets.resourceDetection.provider) }}
{{- $includeLogs := eq $pipeline "all" }}
{{- $includeMetrics := or (eq $pipeline "all") (eq $pipeline "metrics") }}
{{- $includeTraces := or (eq $pipeline "all") (eq $pipeline "traces") }}
{{- $includeProfiles := or (eq $pipeline "all") (eq $pipeline "profiles") }}
{{- if and $includeLogs ($config.service.pipelines.logs) (not (has "resourcedetection/env" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (prepend $config.service.pipelines.logs.processors "resourcedetection/env" | uniq)  }}
{{- end }}
{{- if and $regionEnabled (ne $provider "on-prem") $includeLogs ($config.service.pipelines.logs) (not (has "resourcedetection/region" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (prepend $config.service.pipelines.logs.processors "resourcedetection/region" | uniq)  }}
{{- end }}
{{- if and $includeMetrics ($config.service.pipelines.metrics) (not (has "resourcedetection/env" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (prepend $config.service.pipelines.metrics.processors "resourcedetection/env" | uniq)  }}
{{- end }}
{{- if and $regionEnabled (ne $provider "on-prem") $includeMetrics ($config.service.pipelines.metrics) (not (has "resourcedetection/region" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (prepend $config.service.pipelines.metrics.processors "resourcedetection/region" | uniq)  }}
{{- end }}
{{- if and $includeTraces ($config.service.pipelines.traces) (not (has "resourcedetection/env" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "resourcedetection/env" | uniq)  }}
{{- end }}
{{- if and $regionEnabled (ne $provider "on-prem") $includeTraces ($config.service.pipelines.traces) (not (has "resourcedetection/region" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (prepend $config.service.pipelines.traces.processors "resourcedetection/region" | uniq)  }}
{{- end }}
{{- if and $includeProfiles ($config.service.pipelines.profiles) (not (has "resourcedetection/env" $config.service.pipelines.profiles.processors)) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (prepend $config.service.pipelines.profiles.processors "resourcedetection/env" | uniq)  }}
{{- end }}
{{- if and $regionEnabled (ne $provider "on-prem") $includeProfiles ($config.service.pipelines.profiles) (not (has "resourcedetection/region" $config.service.pipelines.profiles.processors)) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (prepend $config.service.pipelines.profiles.processors "resourcedetection/region" | uniq)  }}
{{- end }}
{{- /* Azure-specific: add transform/azure-host-name after resourcedetection processors */ -}}
{{- if eq $provider "azure" }}
{{- if and $includeLogs ($config.service.pipelines.logs) (not (has "transform/azure-host-name" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "transform/azure-host-name" | uniq)  }}
{{- end }}
{{- if and $includeMetrics ($config.service.pipelines.metrics) (not (has "transform/azure-host-name" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/azure-host-name" | uniq)  }}
{{- end }}
{{- if and $includeTraces ($config.service.pipelines.traces) (not (has "transform/azure-host-name" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "transform/azure-host-name" | uniq)  }}
{{- end }}
{{- if and $includeProfiles ($config.service.pipelines.profiles) (not (has "transform/azure-host-name" $config.service.pipelines.profiles.processors)) }}
{{- $_ := set $config.service.pipelines.profiles "processors" (append $config.service.pipelines.profiles.processors "transform/azure-host-name" | uniq)  }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{/*
Rewrite deprecated component names in the generated config, both the
component section keys (including named variants like `<old>/...`) and the
references in every service pipeline, plus the `detectors:` lists inside any
`resourcedetection` processor. The rename table lives in
opentelemetry-collector.deprecatedComponentRenames.
*/}}
{{- define "opentelemetry-collector.rewriteDeprecatedComponentNames" -}}
{{- $config := .config }}
{{- $root := .root }}
{{- $renames := include "opentelemetry-collector.deprecatedComponentRenames" . | fromYaml }}
{{- range $kind, $table := (dig "components" dict $renames) }}
  {{- $section := index $config $kind }}
  {{- range $old, $new := $table }}
    {{- if $section }}
      {{- range $key, $val := $section }}
        {{- if or (eq $key $old) (hasPrefix (printf "%s/" $old) $key) }}
          {{- $newKey := $new }}
          {{- if hasPrefix (printf "%s/" $old) $key }}
            {{- $newKey = printf "%s/%s" $new (trimPrefix (printf "%s/" $old) $key) }}
          {{- end }}
          {{- $existing := index $section $newKey | default dict }}
          {{- $_ := set $section $newKey (mustMergeOverwrite ($val | default dict) $existing) }}
          {{- $_ := unset $section $key }}
        {{- end }}
      {{- end }}
    {{- end }}
    {{- range $signal, $pipeline := $config.service.pipelines }}
      {{- $refs := index $pipeline $kind }}
      {{- if and $pipeline $refs }}
        {{- $newRefs := list }}
        {{- range $refs }}
          {{- $ref := . }}
          {{- if and $root (contains "{{" $ref) }}
          {{- $ref = tpl $ref $root }}
          {{- end }}
          {{- if eq $ref $old }}
            {{- $newRefs = append $newRefs $new }}
          {{- else if hasPrefix (printf "%s/" $old) $ref }}
            {{- $newRefs = append $newRefs (printf "%s/%s" $new (trimPrefix (printf "%s/" $old) $ref)) }}
          {{- else }}
            {{- $newRefs = append $newRefs $ref }}
          {{- end }}
        {{- end }}
        {{- $_ := set $pipeline $kind ($newRefs | uniq) }}
      {{- end }}
    {{- end }}
  {{- end }}
{{- end }}
{{- $detectorRenames := dig "detectors" dict $renames }}
{{- if $detectorRenames }}
  {{- range $key, $proc := (index $config "processors") }}
    {{- if and $proc (or (eq $key "resourcedetection") (hasPrefix "resourcedetection/" $key)) (index $proc "detectors") }}
      {{- $newDetectors := list }}
      {{- range (index $proc "detectors") }}
        {{- $name := . }}
        {{- range $old, $new := $detectorRenames }}
          {{- if eq $name $old }}
            {{- $name = $new }}
          {{- end }}
        {{- end }}
        {{- $newDetectors = append $newDetectors $name }}
      {{- end }}
      {{- $_ := set $proc "detectors" ($newDetectors | uniq) }}
      {{- /* Fork: the chart also emits per-detector config blocks (e.g. k8snode.node_from_env_var) inside resourcedetection processors — rename those keys too, else the rewritten detectors list would point at k8s_api while its config stays under the deprecated k8snode key. */}}
      {{- range $oldDetector, $newDetector := $detectorRenames }}
        {{- if hasKey $proc $oldDetector }}
          {{- $detectorCfg := index $proc $oldDetector }}
          {{- $merged := mustMergeOverwrite ($detectorCfg | default dict) (index $proc $newDetector | default dict) }}
          {{- $_ := unset $proc $oldDetector }}
          {{- $_ := set $proc $newDetector $merged }}
        {{- end }}
      {{- end }}
    {{- end }}
  {{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end -}}

{{- define "opentelemetry-collector.resourceDetectionConfig" -}}
{{- $distribution := .Values.distribution | default "" }}

{{/* Infer provider from distribution if not explicitly set */}}
{{- $provider := include "opentelemetry-collector.inferProvider" (dict "distribution" $distribution "topLevelProvider" .Values.provider "explicitProvider" .Values.presets.resourceDetection.provider) }}

{{/* Determine context based on distribution */}}
{{- $isK8s := and (ne $distribution "standalone") (ne $distribution "ecs") (ne $distribution "macos") }}

processors:
  {{- $defaultEnvDetectors := list "system" "env" }}
  {{- if and (eq $provider "on-prem") $isK8s }}
    {{- $defaultEnvDetectors = list "env" "k8snode" "system" }}
  {{- end }}
  {{/* Distinguish "unset" (nil) from "explicitly empty" so users can opt out via env: []. */}}
  {{- $envDetectors := .Values.presets.resourceDetection.detectors.env }}
  {{- if kindIs "invalid" $envDetectors }}
    {{- $envDetectors = $defaultEnvDetectors }}
  {{- end }}
  {{/* Determine cloud detectors based on provider */}}
  {{- $cloudDetectors := .Values.presets.resourceDetection.detectors.cloud }}
  {{- if not $cloudDetectors }}
    {{- if eq $provider "aws" }}
      {{- $awsDetectorsStr := include "opentelemetry-collector.awsCloudDetectors" (dict "distribution" $distribution "mode" .Values.mode "isK8s" $isK8s "provider" $provider "resourceDetectionEnabled" true) }}
      {{- $cloudDetectors = list }}
      {{- if ne $awsDetectorsStr "" }}
      {{- range split "," $awsDetectorsStr }}
      {{- $cloudDetectors = append $cloudDetectors (trim .) }}
      {{- end }}
      {{- end }}
    {{- else if eq $provider "azure" }}
      {{/* Azure provider: use azure, add aks for K8s contexts */}}
      {{- if $isK8s }}
        {{- $cloudDetectors = (list "azure" "aks") }}
      {{- else }}
        {{- $cloudDetectors = (list "azure") }}
      {{- end }}
    {{- else if eq $provider "gcp" }}
      {{/* GCP provider: use gcp detector (works for both GCP and GKE) */}}
      {{- $cloudDetectors = (list "gcp") }}
    {{- else if eq $provider "on-prem" }}
      {{/* On-prem: no cloud detectors */}}
      {{- $cloudDetectors = (list) }}
    {{- else }}
      {{/* Backward compatibility: no provider set = try all cloud providers */}}
      {{- if or (eq $distribution "ecs") (eq $distribution "macos") (eq $distribution "standalone") }}
        {{- $cloudDetectors = (list "gcp" "ec2" "azure") }}
      {{- else }}
        {{- $cloudDetectors = (list "gcp" "ec2" "azure" "eks") }}
      {{- end }}
    {{- end }}
  {{- end }}
  resourcedetection/env:
    detectors: {{ $envDetectors | toJson }}
    timeout: 2s
    override: false
    {{- if has "k8snode" $envDetectors }}
    k8snode:
      node_from_env_var: K8S_NODE_NAME
    {{- end }}
    system:
      resource_attributes:
        host.id:
          enabled: true
  {{- /* Skip region detection for on-prem deployments */ -}}
  {{- if and .Values.presets.resourceDetection.region.enabled (ne $provider "on-prem") }}
  {{- $cloudDetectorsStr := join "," $cloudDetectors -}}
  {{- if gt (len $cloudDetectors) 0 }}
  resourcedetection/region:
    detectors: {{ $cloudDetectors | toJson }}
    timeout: 2s
    override: true
    {{- if and (ne $distribution "ecs") (ne $distribution "standalone") (contains "eks" $cloudDetectorsStr) }}
    eks:
      node_from_env_var: K8S_NODE_NAME
    {{- end }}
    {{- if contains "aks" $cloudDetectorsStr }}
    aks:
      resource_attributes:
        cloud.provider:
          enabled: true
        cloud.platform:
          enabled: true
    {{- end }}
  {{- end }}
  {{- end }}
  {{- /* Azure-specific transform: set host.name from azure.vm.name if empty */ -}}
  {{- if eq $provider "azure" }}
  transform/azure-host-name:
    error_mode: silent
    metric_statements:
      - context: resource
        statements:
          - set(resource.attributes["host.name"], resource.attributes["azure.vm.name"]) where resource.attributes["azure.vm.name"] != nil and (resource.attributes["host.name"] == nil or resource.attributes["host.name"] == "")
    trace_statements:
      - context: resource
        statements:
          - set(resource.attributes["host.name"], resource.attributes["azure.vm.name"]) where resource.attributes["azure.vm.name"] != nil and (resource.attributes["host.name"] == nil or resource.attributes["host.name"] == "")
    log_statements:
      - context: resource
        statements:
          - set(resource.attributes["host.name"], resource.attributes["azure.vm.name"]) where resource.attributes["azure.vm.name"] != nil and (resource.attributes["host.name"] == nil or resource.attributes["host.name"] == "")
    profile_statements:
      - context: resource
        statements:
          - set(resource.attributes["host.name"], resource.attributes["azure.vm.name"]) where resource.attributes["azure.vm.name"] != nil and (resource.attributes["host.name"] == nil or resource.attributes["host.name"] == "")
  {{- end }}
{{- end }}

{{/* Build the list of port for service */}}
{{- define "opentelemetry-collector.servicePortsConfig" -}}
{{- $ports := deepCopy .Values.ports }}
{{- if and .Values.presets.pprofReceiver.push.enabled .Values.presets.pprofReceiver.push.service.enabled }}
  {{- if not (hasKey $ports "pprof-push") }}
  {{- $_ := set $ports "pprof-push" (dict "enabled" true "containerPort" (int .Values.presets.pprofReceiver.push.port) "servicePort" (int .Values.presets.pprofReceiver.push.port) "protocol" "TCP") }}
  {{- end }}
{{- end }}
{{- range $key, $port := $ports }}
{{- if $port.enabled }}
- name: {{ $key }}
  port: {{ $port.servicePort }}
  targetPort: {{ $port.containerPort }}
  protocol: {{ $port.protocol }}
  {{- if $port.appProtocol }}
  appProtocol: {{ $port.appProtocol }}
  {{- end }}
{{- if $port.nodePort }}
  nodePort: {{ $port.nodePort }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/* Build the list of port for pod */}}
{{- define "opentelemetry-collector.podPortsConfig" -}}
{{- $ports := deepCopy .Values.ports }}
{{- $distribution := .Values.distribution }}
{{- if .Values.presets.jaegerReceiver.enabled }}
  {{/* Add Jaeger ports only if they don't already exist */}}
  {{- if not (hasKey $ports "jaeger-grpc") }}
  {{- $_ := set $ports "jaeger-grpc" (dict "enabled" true "containerPort" 14250 "servicePort" 14250 "hostPort" 14250 "protocol" "TCP") }}
  {{- end }}
  {{- if not (hasKey $ports "jaeger-thrift") }}
  {{- $_ := set $ports "jaeger-thrift" (dict "enabled" true "containerPort" 14268 "servicePort" 14268 "hostPort" 14268 "protocol" "TCP") }}
  {{- end }}
  {{- if not (hasKey $ports "jaeger-compact") }}
  {{- $_ := set $ports "jaeger-compact" (dict "enabled" true "containerPort" 6831 "servicePort" 6831 "hostPort" 6831 "protocol" "UDP") }}
  {{- end }}
  {{- if not (hasKey $ports "jaeger-binary") }}
  {{- $_ := set $ports "jaeger-binary" (dict "enabled" true "containerPort" 6832 "servicePort" 6832 "hostPort" 6832 "protocol" "TCP") }}
  {{- end }}
{{- end }}
{{- if .Values.presets.zipkinReceiver.enabled }}
  {{/* Add Zipkin port only if it doesn't already exist */}}
  {{- if not (hasKey $ports "zipkin") }}
  {{- $_ := set $ports "zipkin" (dict "enabled" true "containerPort" 9411 "servicePort" 9411 "hostPort" 9411 "protocol" "TCP") }}
  {{- end }}
{{- end }}
{{- if .Values.presets.statsdReceiver.enabled }}
  {{/* Add StatsD port only if it doesn't already exist */}}
  {{- if not (hasKey $ports "statsd") }}
  {{- $_ := set $ports "statsd" (dict "enabled" true "containerPort" 8125 "servicePort" 8125 "hostPort" 8125 "protocol" "UDP") }}
  {{- end }}
{{- end }}
{{- if .Values.presets.otlpReceiver.enabled }}
  {{/* Add OTLP ports only if they don't already exist */}}
  {{- if not (hasKey $ports "otlp") }}
  {{- $_ := set $ports "otlp" (dict "enabled" true "containerPort" 4317 "servicePort" 4317 "hostPort" 4317 "protocol" "TCP" "appProtocol" "grpc") }}
  {{- end }}
  {{- if not (hasKey $ports "otlp-http") }}
  {{- $_ := set $ports "otlp-http" (dict "enabled" true "containerPort" 4318 "servicePort" 4318 "hostPort" 4318 "protocol" "TCP") }}
  {{- end }}
{{- end }}
{{- if .Values.presets.pprofReceiver.push.enabled }}
  {{- if not (hasKey $ports "pprof-push") }}
  {{- $_ := set $ports "pprof-push" (dict "enabled" true "containerPort" (int .Values.presets.pprofReceiver.push.port) "servicePort" (int .Values.presets.pprofReceiver.push.port) "hostPort" (int .Values.presets.pprofReceiver.push.port) "protocol" "TCP") }}
  {{- end }}
{{- end }}
{{- range $key, $port := $ports }}
{{- if $port.enabled }}
- name: {{ $key }}
  containerPort: {{ $port.containerPort }}
  protocol: {{ $port.protocol }}
  {{- if and $.isAgent $port.hostPort (ne $distribution "gke/autopilot") }}
  hostPort: {{ $port.hostPort }}
  {{- end }}
{{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyKubernetesEventsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.kubernetesEventsConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers "k8sobjects" | uniq)  }}
{{- if and ($config.service.pipelines.logs) (not (has "resource/kube-events" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (prepend $config.service.pipelines.logs.processors "resource/kube-events" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.logs) (not (has "transform/kube-events" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "transform/kube-events" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.kubernetesEventsConfig" -}}
receivers:
  k8sobjects:
    objects:
      - name: events
        mode: "watch"
        group: "events.k8s.io"
        exclude_watch_type:
          - "DELETED"
processors:
  resource/kube-events:
    attributes:
      - key: service.name
        value: "kube-events"
        action: upsert
      {{- if or .Values.presets.kubernetesEvents.clusterName .Values.global.clusterName }}
      - key: k8s.cluster.name
        value: "{{ .Values.presets.kubernetesEvents.clusterName | default .Values.global.clusterName }}"
        action: upsert
      {{- end }}
  transform/kube-events:
    log_statements:
      - context: log
        statements:
          - keep_keys(log.body["object"], ["type", "eventTime", "reason", "regarding", "note", "metadata", "deprecatedFirstTimestamp", "deprecatedLastTimestamp"]) where IsMap(log.body) and IsMap(log.body["object"])
          - keep_keys(log.body["object"]["metadata"], ["creationTimestamp"]) where IsMap(log.body) and IsMap(log.body["object"]) and IsMap(log.body["object"]["metadata"])
          - keep_keys(log.body["object"]["regarding"], ["kind", "name", "namespace"]) where IsMap(log.body) and IsMap(log.body["object"]) and IsMap(log.body["object"]["regarding"])
{{- end }}

{{- define "opentelemetry-collector.applyHeadSamplingConfig" -}}
{{- $exporterName := "coralogix" }}
{{- if and (.Values.Values.presets.loadBalancing) (.Values.Values.presets.loadBalancing.enabled) }}
{{- $exporterName = "loadbalancing" }}
{{- end }}

{{- $config := mustMergeOverwrite (include "opentelemetry-collector.headSamplingConfig" (dict "Values" .Values "exporterName" $exporterName) | fromYaml) .config }}

{{- if and ($config.service.pipelines.traces) (has "coralogix" $config.service.pipelines.traces.exporters) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (without $config.service.pipelines.traces.exporters "coralogix")  }}
{{- end }}
{{- if and ($config.service.pipelines.traces) (has "loadbalancing" $config.service.pipelines.traces.exporters) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (without $config.service.pipelines.traces.exporters "loadbalancing")  }}
{{- end }}

{{- if and ($config.service.pipelines.traces) (not (has "forward/sampled" $config.service.pipelines.traces.exporters)) }}
{{- $_ := set $config.service.pipelines.traces "exporters" (append $config.service.pipelines.traces.exporters "forward/sampled" | uniq)  }}
{{- end }}

{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.headSamplingConfig" -}}
{{- $exporterName := .exporterName | default "coralogix" }}
processors:
  probabilistic_sampler:
    sampling_percentage: {{ .Values.Values.presets.headSampling.percentage }}
    mode: {{ .Values.Values.presets.headSampling.mode }}
connectors:
  forward/sampled: {}
service:
  pipelines:
    traces/sampled:
      receivers:
         - forward/sampled
      processors:
        - probabilistic_sampler
      exporters:
        - {{ $exporterName }}
{{- end }}

{{- define "opentelemetry-collector.applyCollectorMetricsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.collectorMetricsConfig" .Values | fromYaml) .config }}
{{- $pipeline := "metrics" }}
{{- with .Values.Values.presets.collectorMetrics.pipeline }}
{{- $pipeline = . }}
{{- end }}
{{- $includeMetrics := eq $pipeline "metrics" }}
{{- $monitorsEnabled := or .Values.Values.podMonitor.enabled .Values.Values.serviceMonitor.enabled }}
{{- $disablePrometheusReceiver := .Values.Values.presets.collectorMetrics.disablePrometheusReceiver }}
{{- if and $includeMetrics (not $disablePrometheusReceiver) (not $monitorsEnabled) ($config.service.pipelines.metrics) (not (has "prometheus" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "prometheus" | uniq)  }}
{{- end }}
{{- if and $includeMetrics (not $disablePrometheusReceiver) ($config.service.pipelines.metrics) (not (has "transform/prometheus" $config.service.pipelines.metrics.processors)) }}
{{- $_ := set $config.service.pipelines.metrics "processors" (append $config.service.pipelines.metrics.processors "transform/prometheus" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.collectorMetricsConfig" -}}
{{- $monitorsEnabled := or .Values.podMonitor.enabled .Values.serviceMonitor.enabled }}
{{- $disablePrometheusReceiver := .Values.presets.collectorMetrics.disablePrometheusReceiver }}
{{- if and (not $monitorsEnabled) (not $disablePrometheusReceiver) }}
receivers:
  prometheus:
    config:
      scrape_configs:
        - job_name: opentelemetry-collector
          {{- if .Values.presets.collectorMetrics.scrapeInterval }}
          scrape_interval: "{{ .Values.presets.collectorMetrics.scrapeInterval }}"
          {{- else }}
          scrape_interval: 30s
          {{- end }}
          static_configs:
            - targets:
                - {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "8888" "context" $) | quote }}
{{- end }}

{{- if not $disablePrometheusReceiver }}
processors:
  transform/prometheus:
    error_mode: ignore
    metric_statements:
      - context: metric
        statements:
          - replace_pattern(metric.name, "_total$", "") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_process_cpu_seconds_seconds$", "otelcol_process_cpu_seconds") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_process_runtime_heap_alloc_bytes_bytes$", "otelcol_process_runtime_heap_alloc_bytes") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_process_runtime_total_alloc_bytes_bytes$", "otelcol_process_runtime_total_alloc_bytes") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_process_runtime_total_sys_memory_bytes_bytes$", "otelcol_process_runtime_total_sys_memory_bytes") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_fileconsumer_open_files$", "otelcol_fileconsumer_open_files_ratio") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_fileconsumer_reading_files$", "otelcol_fileconsumer_reading_files_ratio") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_otelsvc_k8s_ip_lookup_miss$", "otelcol_otelsvc_k8s_ip_lookup_miss_ratio") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_otelsvc_k8s_pod_added$", "otelcol_otelsvc_k8s_pod_added_ratio") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_otelsvc_k8s_pod_updated$", "otelcol_otelsvc_k8s_pod_updated_ratio") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_otelsvc_k8s_pod_deleted$", "otelcol_otelsvc_k8s_pod_deleted_ratio") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_processor_memory_limiter_accepted_log_records$", "otelcol_processor_accepted_log_records") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_processor_memory_limiter_accepted_metric_points$", "otelcol_processor_accepted_metric_points") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_processor_memory_limiter_accepted_spans$", "otelcol_processor_accepted_spans") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_processor_memory_limiter_refused_log_records$", "otelcol_processor_refused_log_records") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_processor_memory_limiter_refused_metric_points$", "otelcol_processor_refused_metric_points") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_processor_memory_limiter_refused_spans$", "otelcol_processor_refused_spans") where resource.attributes["service.name"] == "opentelemetry-collector"
          - replace_pattern(metric.name, "^otelcol_processor_filter_spans\\.filtered$", "otelcol_processor_filter_spans.filtered_ratio") where resource.attributes["service.name"] == "opentelemetry-collector"
      - context: resource
        statements:
          - set(resource.attributes["k8s.pod.ip"], resource.attributes["net.host.name"]) where resource.attributes["service.name"] == "opentelemetry-collector"
          - delete_key(resource.attributes, "service_name") where resource.attributes["service.name"] == "opentelemetry-collector"
      - context: datapoint
        statements:
          - delete_key(datapoint.attributes, "service_name") where resource.attributes["service.name"] == "opentelemetry-collector"
          - delete_key(datapoint.attributes, "otel_scope_name") where datapoint.attributes["service.name"] == "opentelemetry-collector"
{{- end }}

service:
  telemetry:
    metrics:
      readers:
        - pull:
            exporter:
              prometheus:
                host: {{ include "opentelemetry-collector.envHost" (dict "env" "MY_POD_IP" "context" $) | quote }}
                port: 8888
                without_scope_info: false
                without_type_suffix: false
                without_units: false
{{- end }}

{{- define "opentelemetry-collector.applyJaegerReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.jaegerReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.traces) (not (has "jaeger" $config.service.pipelines.traces.receivers)) }}
{{- $_ := set $config.service.pipelines.traces "receivers" (append $config.service.pipelines.traces.receivers "jaeger" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.jaegerReceiverConfig" -}}
receivers:
  jaeger:
    protocols:
      grpc:
        endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "14250" "context" $) | quote }}
      thrift_http:
        endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "14268" "context" $) | quote }}
      thrift_compact:
        endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "6831" "context" $) | quote }}
      thrift_binary:
        endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "6832" "context" $) | quote }}
{{- end }}

{{- define "opentelemetry-collector.applyZipkinReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.zipkinReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.traces) (not (has "zipkin" $config.service.pipelines.traces.receivers)) }}
{{- $_ := set $config.service.pipelines.traces "receivers" (append $config.service.pipelines.traces.receivers "zipkin" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.zipkinReceiverConfig" -}}
receivers:
  zipkin:
    endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "9411" "context" $) | quote }}
{{- end }}

{{- define "opentelemetry-collector.applyStatsdReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.statsdReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.metrics) (not (has "statsd" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "statsd" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyJournaldReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.journaldReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.logs) (not (has "journald" $config.service.pipelines.logs.receivers)) }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers "journald" | uniq)  }}
{{- end }}
{{- if .Values.Values.presets.journaldReceiver.dynamicSubsystemName }}
{{- if and ($config.service.pipelines.logs) (not (has "transform/journald" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "transform/journald" | uniq)  }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.journaldReceiverConfig" -}}
{{- $receiver := dict }}
{{- with .Values.presets.journaldReceiver.directory }}
{{- $_ := set $receiver "directory" . }}
{{- end }}
{{- with .Values.presets.journaldReceiver.units }}
{{- if . }}
{{- $_ := set $receiver "units" . }}
{{- end }}
{{- end }}

{{- with .Values.presets.journaldReceiver.matches }}
{{- if . }}
{{- $_ := set $receiver "matches" . }}
{{- end }}
{{- end }}
receivers:
  journald:{{- if $receiver }}
{{ toYaml $receiver | indent 4 }}
{{- else }} {}
{{- end }}
{{- if .Values.presets.journaldReceiver.dynamicSubsystemName }}
processors:
  transform/journald:
    error_mode: ignore
    log_statements:
      - context: log
        statements:
          # Extract systemd unit name from _SYSTEMD_UNIT or SYSLOG_IDENTIFIER (e.g., "ssh.service" -> "ssh")
          - set(resource.attributes["service.name"], log.body["_SYSTEMD_UNIT"]) where log.body["_SYSTEMD_UNIT"] != nil and log.body["_SYSTEMD_UNIT"] != ""
          - set(resource.attributes["service.name"], log.body["SYSLOG_IDENTIFIER"]) where log.body["_SYSTEMD_UNIT"] == nil and log.body["SYSLOG_IDENTIFIER"] != nil and log.body["SYSLOG_IDENTIFIER"] != ""
          - replace_pattern(resource.attributes["service.name"], "\\.service$", "") where resource.attributes["service.name"] != nil and resource.attributes["service.name"] != ""
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyWindowsEventLogReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.windowsEventLogReceiverConfig" .Values | fromYaml) .config }}
{{- $channels := .Values.Values.presets.windowsEventLog.channels | default (list "System" "Application" "Security") }}
{{- range $channel := $channels }}
{{- $receiverName := printf "windowseventlog/%s" (lower $channel) }}
{{- if and ($config.service.pipelines.logs) (not (has $receiverName $config.service.pipelines.logs.receivers)) }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers $receiverName | uniq)  }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.windowsEventLogReceiverConfig" -}}
{{- $channels := .Values.presets.windowsEventLog.channels | default (list "System" "Application" "Security") }}
receivers:
{{- range $channel := $channels }}
  windowseventlog/{{ lower $channel }}:
    channel: {{ $channel }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyIisReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.iisReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.metrics) (not (has "iis" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "iis" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.iisReceiverConfig" -}}
receivers:
  iis:
    collection_interval: {{ .Values.presets.iisReceiver.collectionInterval | default "30s" }}
{{- end }}

{{- define "opentelemetry-collector.applyIisLogsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.iisLogsConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.logs) (not (has "filelog/iis" $config.service.pipelines.logs.receivers)) }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers "filelog/iis" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.logs) (not (has "transform/iis" $config.service.pipelines.logs.processors)) }}
{{- $_ := set $config.service.pipelines.logs "processors" (append $config.service.pipelines.logs.processors "transform/iis" | uniq)  }}
{{- end }}
{{- /* Add file_storage extension to service.extensions when storeCheckpoints is enabled */ -}}
{{- if .Values.Values.presets.iisLogs.storeCheckpoints }}
{{- $extensions := $config.service.extensions | default (list) }}
{{- if not (has "file_storage" $extensions) }}
{{- $_ := set $config.service "extensions" (append $extensions "file_storage" | uniq) }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.iisLogsConfig" -}}
{{- /* NOTE: This preset requires the feature gate: --feature-gates=filelog.allowHeaderMetadataParsing */ -}}
{{- if .Values.presets.iisLogs.storeCheckpoints }}
extensions:
  file_storage:
    directory: {{ .Values.presets.iisLogs.storagePath | default "C:\\ProgramData\\OpenTelemetry\\Collector\\storage" | quote }}
    create_directory: true
{{- end }}
receivers:
  filelog/iis:
    {{- if .Values.presets.iisLogs.include }}
    include:
      {{- range .Values.presets.iisLogs.include }}
      - {{ . | quote }}
      {{- end }}
    {{- else }}
    include: ["C:\\inetpub\\logs\\LogFiles\\W3SVC*\\*.log"]
    {{- end }}
    include_file_name: true
    include_file_path: false
    # start_at must be "beginning" for header metadata parsing
    start_at: beginning
    {{- if .Values.presets.iisLogs.storeCheckpoints }}
    storage: file_storage
    {{- end }}
    header:
      pattern: '^#.*$'
      metadata_operators:
        - type: regex_parser
          if: 'body matches "^#Fields:"'
          parse_from: body
          regex: '^#Fields:\s+(?P<csv_header>.+)$'
    operators:
      - type: csv_parser
        id: iis_csv_parser
        if: 'body != nil and body not matches "^#"'
        header_attribute: csv_header
        delimiter: " "
        trim_space: true
processors:
  transform/iis:
    error_mode: ignore
    log_statements:
      - context: log
        statements:
          # Map IIS fields to OTel semantic conventions
          - set(log.attributes["client.address"], log.attributes["c-ip"]) where log.attributes["c-ip"] != nil
          - set(log.attributes["http.request.method"], log.attributes["cs-method"]) where log.attributes["cs-method"] != nil
          - set(log.attributes["http.response.status_code"], log.attributes["sc-status"]) where log.attributes["sc-status"] != nil
          - set(log.attributes["user_agent.original"], log.attributes["cs(User-Agent)"]) where log.attributes["cs(User-Agent)"] != nil
          - set(log.attributes["url.path"], log.attributes["cs-uri-stem"]) where log.attributes["cs-uri-stem"] != nil
          - set(log.attributes["url.query"], log.attributes["cs-uri-query"]) where log.attributes["cs-uri-query"] != nil
          # Map referrer and duration to descriptive custom attributes (not in official semantic conventions)
          - set(log.attributes["http.request.header.referer"], [log.attributes["cs(Referer)"]]) where log.attributes["cs(Referer)"] != nil
          - set(log.attributes["http.server.request.duration_ms"], Int(log.attributes["time-taken"])) where log.attributes["time-taken"] != nil
          # Cleanup raw IIS attributes
          - delete_key(log.attributes, "c-ip")
          - delete_key(log.attributes, "cs-method")
          - delete_key(log.attributes, "sc-status")
          - delete_key(log.attributes, "cs(User-Agent)")
          - delete_key(log.attributes, "cs-uri-stem")
          - delete_key(log.attributes, "cs-uri-query")
          - delete_key(log.attributes, "cs(Referer)")
          - delete_key(log.attributes, "time-taken")
          - delete_key(log.attributes, "sc-win32-status")
          - delete_key(log.attributes, "s-port")
{{- end }}

{{- define "opentelemetry-collector.applySystemdReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.systemdReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.metrics) (not (has "systemd" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "systemd" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.systemdReceiverConfig" -}}
receivers:
  systemd:
    {{- if .Values.presets.systemdReceiver.collectionInterval }}
    collection_interval: "{{ .Values.presets.systemdReceiver.collectionInterval }}"
    {{- else }}
    collection_interval: 1m
    {{- end }}
    {{- if .Values.presets.systemdReceiver.scope }}
    scope: "{{ .Values.presets.systemdReceiver.scope }}"
    {{- else }}
    scope: system
    {{- end }}
{{- with .Values.presets.systemdReceiver.units }}
{{- if . }}
    units:
{{ toYaml . | indent 6 }}
{{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyPrometheusMultiConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.prometheusMultiConfig" .Values | fromYaml) .config }}
{{- if $config.service.pipelines.metrics }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "prometheus/multi" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.applyPrometheusAnnotationDiscoveryConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.prometheusAnnotationDiscoveryConfig" .Values | fromYaml) .config }}
{{- if $config.service.pipelines.metrics }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "receiver_creator" | uniq)  }}
{{- end }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "k8s_observer" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.prometheusMultiConfig" -}}
{{- $targets := .Values.presets.prometheusMulti.targets }}
{{- $scrapeInterval := default "15s" .Values.presets.prometheusMulti.scrapeInterval }}
receivers:
  prometheus/multi:
    config:
{{- if $targets }}
      scrape_configs:
{{- range $index, $target := $targets }}
        - job_name: {{ $target.name | quote }}
          scrape_interval: {{ $scrapeInterval | quote }}
          static_configs:
            - targets:
                - {{ printf "%s:%v" (default "127.0.0.1" $target.ip) $target.port | quote }}
{{- $labels := dict }}
{{- if $target.applicationName }}
{{- $_ := set $labels "cx.application.name" $target.applicationName }}
{{- end }}
{{- if $target.subsystemName }}
{{- $_ := set $labels "cx.subsystem.name" $target.subsystemName }}
{{- end }}
{{- if $target.extraLabels }}
{{- range $labelKey, $labelValue := $target.extraLabels }}
{{- $_ := set $labels $labelKey $labelValue }}
{{- end }}
{{- end }}
{{- if gt (len $labels) 0 }}
              labels:
{{ toYaml $labels | indent 16 }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.prometheusAnnotationDiscoveryConfig" -}}
extensions:
  k8s_observer:
    auth_type: serviceAccount
    observe_pods: {{ .Values.presets.prometheusAnnotationDiscovery.observePods }}
    observe_services: {{ .Values.presets.prometheusAnnotationDiscovery.observeServices }}
receivers:
  receiver_creator:
    watch_observers: [k8s_observer]
    receivers:
      prometheus_simple/pod_annotations:
        rule: type == "pod" && annotations["prometheus.io/scrape"] == "true"
        config:
          metrics_path: '`"prometheus.io/path" in annotations ? annotations["prometheus.io/path"] : "/metrics"`'
          endpoint: '`endpoint`:`"prometheus.io/port" in annotations ? annotations["prometheus.io/port"] : 9090`'
          collection_interval: "{{ .Values.presets.prometheusAnnotationDiscovery.scrapeInterval | default "30s" }}"
      {{ if .Values.presets.prometheusAnnotationDiscovery.enableServiceRule }}
      prometheus_simple/service_annotations:
        rule: type == "k8s.service" && annotations["prometheus.io/scrape"] == "true"
        config:
          metrics_path: '`"prometheus.io/path" in annotations ? annotations["prometheus.io/path"] : "/metrics"`'
          endpoint: '`endpoint`:`"prometheus.io/port" in annotations ? annotations["prometheus.io/port"] : 9090`'
          collection_interval: "{{ .Values.presets.prometheusAnnotationDiscovery.scrapeInterval | default "30s" }}"
      {{ end }}
{{- end }}

{{- define "opentelemetry-collector.statsdReceiverConfig" -}}
receivers:
  statsd:
    endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "8125" "context" $) | quote }}
{{- end }}

{{- define "opentelemetry-collector.applyAwsecsContainerMetricsdReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.awsecsContainerMetricsdReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.metrics) (not (has "awsecscontainermetricsd" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "awsecscontainermetricsd" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.awsecsContainerMetricsdReceiverConfig" -}}
receivers:
  awsecscontainermetricsd: {}
{{- end }}

{{- define "opentelemetry-collector.applyOtlpReceiverConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.otlpReceiverConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.traces) (not (has "otlp" $config.service.pipelines.traces.receivers)) }}
{{- $_ := set $config.service.pipelines.traces "receivers" (append $config.service.pipelines.traces.receivers "otlp" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.metrics) (not (has "otlp" $config.service.pipelines.metrics.receivers)) }}
{{- $_ := set $config.service.pipelines.metrics "receivers" (append $config.service.pipelines.metrics.receivers "otlp" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.logs) (not (has "otlp" $config.service.pipelines.logs.receivers)) }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers "otlp" | uniq)  }}
{{- end }}
{{- if and ($config.service.pipelines.profiles) (not (has "otlp" $config.service.pipelines.profiles.receivers)) }}
{{- $_ := set $config.service.pipelines.profiles "receivers" (append $config.service.pipelines.profiles.receivers "otlp" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.otlpReceiverConfig" -}}
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "4317" "context" $) | quote }}
        # Default otlp grpc server message size limit is 4mib, which might be too low.
        max_recv_msg_size_mib: {{ .Values.presets.otlpReceiver.maxRecvMsgSizeMiB }}
      http:
        endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" "4318" "context" $) | quote }}
{{- end }}

{{- define "opentelemetry-collector.applyZpagesConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.zpagesConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.extensions) (not (has "zpages" $config.service.extensions)) }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "zpages" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.zpagesConfig" -}}
extensions:
  zpages:
    endpoint: {{ .Values.presets.zpages.endpoint }}
{{- end }}

{{- define "opentelemetry-collector.applyPprofConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.pprofConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.extensions) (not (has "pprof" $config.service.extensions)) }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "pprof" | uniq)  }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.pprofConfig" -}}
extensions:
  pprof:
    endpoint: {{ .Values.presets.pprof.endpoint }}
{{- end }}

{{/*
pprofReceiver — three independent modes (pull / push / self) feeding the
profiles pipeline. The pipeline itself is created by `profilesCollection`,
which is a hard dependency.
*/}}
{{- define "opentelemetry-collector.applyPprofReceiverConfig" -}}
{{- $values := .Values -}}
{{- $config := .config -}}
{{- if not $config.service.pipelines.profiles }}
{{- fail "[ERROR] presets.pprofReceiver requires presets.profilesCollection.enabled = true (to create the profiles pipeline)." }}
{{- end }}
{{- if $values.Values.presets.pprofReceiver.pull.enabled }}
{{- $config = (include "opentelemetry-collector.applyPprofReceiverPullConfig" (dict "Values" $values "config" $config) | fromYaml) }}
{{- end }}
{{- if $values.Values.presets.pprofReceiver.push.enabled }}
{{- $config = (include "opentelemetry-collector.applyPprofReceiverPushConfig" (dict "Values" $values "config" $config) | fromYaml) }}
{{- end }}
{{- if $values.Values.presets.pprofReceiver.self.enabled }}
{{- $config = (include "opentelemetry-collector.applyPprofReceiverSelfConfig" (dict "Values" $values "config" $config) | fromYaml) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{/*
Pull mode: receiver_creator/pprof + a dedicated k8s_observer/pprof instance.
One rule per profile type in defaultProfileTypes. Each rule fires for any pod
annotated `<prefix>/scrape: "true"` whose `<prefix>/types` annotation either
is absent or contains the rule's profile type.
*/}}
{{- define "opentelemetry-collector.applyPprofReceiverPullConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.pprofReceiverPullConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.profiles) (not (has "receiver_creator/pprof" $config.service.pipelines.profiles.receivers)) }}
{{- $_ := set $config.service.pipelines.profiles "receivers" (append $config.service.pipelines.profiles.receivers "receiver_creator/pprof" | uniq) }}
{{- end }}
{{- if not (has "k8s_observer/pprof" $config.service.extensions) }}
{{- $_ := set $config.service "extensions" (append $config.service.extensions "k8s_observer/pprof" | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.pprofReceiverPullConfig" -}}
{{- $prefix := .Values.presets.pprofReceiver.pull.annotationPrefix -}}
{{- $interval := .Values.presets.pprofReceiver.pull.collectionInterval -}}
{{- $nodeLocal := .Values.presets.pprofReceiver.pull.nodeLocal -}}
{{- /* Types where `seconds` is mandatory (sampled profiles). Other types accept
       `seconds` too — it switches them to a delta over the interval — but only get
       the query when the user opts in. */ -}}
{{- $secondsRequired := list "profile" "trace" -}}
extensions:
  k8s_observer/pprof:
    auth_type: serviceAccount
    observe_pods: true
    observe_services: false
    {{- if $nodeLocal }}
    node: ${env:K8S_NODE_NAME}
    {{- end }}
receivers:
  receiver_creator/pprof:
    watch_observers: [k8s_observer/pprof]
    receivers:
      {{- range $entry := .Values.presets.pprofReceiver.pull.defaultProfileTypes }}
      {{- $type := $entry.type }}
      {{- $required := has $type $secondsRequired }}
      {{- $emitSeconds := or $required (hasKey $entry "seconds") }}
      {{- $defaultSeconds := $entry.seconds | default 30 }}
      pprof/{{ $type }}:
        rule: type == "pod" && annotations["{{ $prefix }}/scrape"] == "true" && ("{{ $prefix }}/types" not in annotations || annotations["{{ $prefix }}/types"] contains "{{ $type }}")
        config:
          remote:
            endpoint: 'http://`endpoint`:`"{{ $prefix }}/port" in annotations ? annotations["{{ $prefix }}/port"] : "6060"``"{{ $prefix }}/path" in annotations ? annotations["{{ $prefix }}/path"] : "/debug/pprof"`/{{ $type }}{{- if $emitSeconds }}?seconds=`"{{ $prefix }}/profile-seconds" in annotations ? annotations["{{ $prefix }}/profile-seconds"] : "{{ $defaultSeconds }}"`{{- end }}'
            collection_interval: {{ $interval | quote }}
        resource_attributes:
          k8s.pod.uid: '`uid`'
          pprof.profile.type: {{ $type | quote }}
      {{- end }}
{{- end }}

{{/*
Push mode: pprofreceiver.server accepting POST /v1/pprof.
*/}}
{{- define "opentelemetry-collector.applyPprofReceiverPushConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.pprofReceiverPushConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.profiles) (not (has "pprof/server" $config.service.pipelines.profiles.receivers)) }}
{{- $_ := set $config.service.pipelines.profiles "receivers" (append $config.service.pipelines.profiles.receivers "pprof/server" | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.pprofReceiverPushConfig" -}}
receivers:
  pprof/server:
    server:
      endpoint: {{ include "opentelemetry-collector.envEndpoint" (dict "env" "MY_POD_IP" "port" (.Values.presets.pprofReceiver.push.port | toString) "context" $) | quote }}
{{- end }}

{{/*
Self mode: pprofreceiver.self profiles the collector in-process.
*/}}
{{- define "opentelemetry-collector.applyPprofReceiverSelfConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.pprofReceiverSelfConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.profiles) (not (has "pprof/self" $config.service.pipelines.profiles.receivers)) }}
{{- $_ := set $config.service.pipelines.profiles "receivers" (append $config.service.pipelines.profiles.receivers "pprof/self" | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.pprofReceiverSelfConfig" -}}
receivers:
  pprof/self:
    self:
      collection_interval: {{ .Values.presets.pprofReceiver.self.collectionInterval | quote }}
      block_profile_fraction: {{ .Values.presets.pprofReceiver.self.blockProfileFraction }}
      mutex_profile_fraction: {{ .Values.presets.pprofReceiver.self.mutexProfileFraction }}
{{- end }}

{{- define "opentelemetry-collector.applyTransactionsConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.transactionsConfig" .Values | fromYaml) .config }}
{{- if and ($config.service.pipelines.traces) (not (has "groupbytrace/transactions" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "groupbytrace/transactions" | uniq) }}
{{- end }}
{{- if and ($config.service.pipelines.traces) (not (has "coralogix" $config.service.pipelines.traces.processors)) }}
{{- $_ := set $config.service.pipelines.traces "processors" (append $config.service.pipelines.traces.processors "coralogix" | uniq) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.transactionsConfig" -}}
processors:
  groupbytrace/transactions:
    wait_duration: {{ .Values.presets.transactions.waitDuration }}
  coralogix:
    transactions:
      enabled: true
{{- end }}

{{- define "opentelemetry-collector.chartMetadataAttributes" -}}
helm.chart.{{ .Chart.Name }}.version: "{{ .Chart.Version }}"
{{- end }}

{{/*
Apply EKS Fargate configuration
*/}}
{{- define "opentelemetry-collector.applyEksFargateConfig" -}}
{{- $config := .config }}
{{- $eksFargateConfig := include "opentelemetry-collector.eksFargateConfig" .Values | fromYaml }}
{{- $config = mergeOverwrite $config $eksFargateConfig }}

{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.eksFargateConfig" -}}
extensions:
  k8s_observer:
    auth_type: serviceAccount
    observe_pods: true
    observe_nodes: true

receivers:
  receiver_creator:
    watch_observers: [k8s_observer]
    receivers:
      kubeletstats:
        config:
          auth_type: serviceAccount
          collection_interval: "{{ .Values.presets.eksFargate.kubeletStats.collectionInterval }}"
          endpoint: "`endpoint`:`kubelet_endpoint_port`"
          insecure_skip_verify: true
          extra_metadata_labels:
          - container.id
          metric_groups:
          - container
          - pod
          - node
        {{- if .Values.presets.eksFargate.monitoringCollector }}
        rule: type == "k8s.node" && labels["OTEL-collector-node"] == "true"
        {{- else }}
        rule: type == "k8s.node" && name contains "fargate" && name != "${env:K8S_NODE_NAME}"
        {{- end }}

service:
  pipelines:
    {{- if not .Values.presets.eksFargate.monitoringCollector }}
    metrics/kubeletstats:
      receivers: [receiver_creator]
      processors:
        - memory_limiter
        - resource/metadata
        {{- if .Values.presets.resourceDetection.enabled }}
        - resourcedetection/region
        - resourcedetection/env
        {{- end }}
        {{- if .Values.presets.kubernetesAttributes.enabled }}
        - k8sattributes
        {{- end }}
      exporters: [coralogix]
    {{- end }}
    metrics/colmon:
      receivers: [receiver_creator]
      processors:
        - memory_limiter
        - resource/metadata
        {{- if .Values.presets.resourceDetection.enabled }}
        - resourcedetection/region
        - resourcedetection/env
        {{- end }}
        {{- if .Values.presets.kubernetesAttributes.enabled }}
        - k8sattributes
        {{- end }}
      exporters: [coralogix]
  extensions: [health_check, k8s_observer]
{{- end }}

{{- define "opentelemetry-collector.applyEcsLogsCollectionConfig" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.ecsLogsCollectionConfig" .Values | fromYaml) .config }}
{{- $_ := set $config.service.pipelines.logs "receivers" (append $config.service.pipelines.logs.receivers "filelog" | uniq)  }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.ecsLogsCollectionConfig" -}}
receivers:
  filelog:
    include: [ /hostfs/var/lib/docker/containers/*/*.log ]
    include_file_name: false
    include_file_path: true
    start_at: end
    force_flush_period: {{ $.Values.presets.ecsLogsCollection.forceFlushPeriod }}
    {{- with $.Values.presets.ecsLogsCollection.multiline }}
    multiline:
      {{- if .lineStartPattern }}
      line_start_pattern: {{ .lineStartPattern | quote }}
      {{- end }}
      {{- if .lineEndPattern }}
      line_end_pattern: {{ .lineEndPattern | quote }}
      {{- end }}
      {{- if hasKey . "omitPattern" }}
      omit_pattern: {{ .omitPattern }}
      {{- end }}
    {{- end }}
    operators:
      - type: router
        id: docker_log_json_parser
        routes:
          - output: json_parser
            expr: 'body matches "^\\{\"log\".*\\}"'
        default: move_log_file_path
      - type: json_parser
        parse_from: body
        parse_to: body
        output: recombine
        timestamp:
          parse_from: body.time
          layout: '%Y-%m-%dT%H:%M:%S.%fZ'
      - type: recombine
        id: recombine
        output: move_log_file_path
        combine_field: body.log
        source_identifier: attributes["log.file.path"]
        is_last_entry: body.log endsWith "\n"
        force_flush_period: 10s
        on_error: send
        combine_with: ""
      - type: move
        id: move_log_file_path
        from: attributes["log.file.path"]
        to: resource["log.file.path"]
{{- end }}

{{- define "opentelemetry-collector.applySpanMetricsSanitizationIfEnabled" -}}
{{- $values := default .Values (.Values.Values) }}
{{- $config := .config }}
{{- $presets := $values.presets }}
{{- $sanitizationPreset := and $presets $presets.spanMetricsSanitization }}
{{- if not (and $presets $sanitizationPreset) }}
{{- $config | toYaml }}
{{- else }}
{{- $spanSanitizationSetting := $sanitizationPreset.enabled }}
{{- $spanSanitizationAuto := or (default false (and $presets.spanMetrics $presets.spanMetrics.enabled)) (default false (and $presets.spanMetricsMulti $presets.spanMetricsMulti.enabled)) }}
{{- $spanSanitizationEnabled := false }}
{{- if eq $spanSanitizationSetting nil }}
{{- $spanSanitizationEnabled = $spanSanitizationAuto }}
{{- else if kindIs "bool" $spanSanitizationSetting }}
{{- $spanSanitizationEnabled = $spanSanitizationSetting }}
{{- else if kindIs "string" $spanSanitizationSetting }}
{{- $normalized := trim (lower $spanSanitizationSetting) }}
{{- if eq $normalized "auto" }}
{{- $spanSanitizationEnabled = $spanSanitizationAuto }}
{{- else if eq $normalized "true" }}
{{- $spanSanitizationEnabled = true }}
{{- else if eq $normalized "false" }}
{{- $spanSanitizationEnabled = false }}
{{- else }}
{{- fail (printf "Unsupported value for presets.spanMetricsSanitization.enabled: %s. Expected boolean or \"auto\"." $spanSanitizationSetting) }}
{{- end }}
{{- else }}
{{- fail (printf "Unsupported type for presets.spanMetricsSanitization.enabled: %s" (kindOf $spanSanitizationSetting)) }}
{{- end }}
{{- if $spanSanitizationEnabled }}
{{- $config = (include "opentelemetry-collector.applySpanMetricsSanitization" (dict "Values" (dict "presets" $presets) "config" $config) | fromYaml) }}
{{- end }}
{{- $config | toYaml }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applySpanMetricsSanitization" -}}
{{- $config := mustMergeOverwrite (include "opentelemetry-collector.spanMetricsSanitizationConfig" . | fromYaml) .config }}
{{- with $config.service }}
{{- range $name, $_ := .pipelines }}
{{- if hasPrefix $name "traces" }}
{{- $pipeline := index $config.service.pipelines $name }}
{{- $existing := $pipeline.processors | default (list) }}
{{- $withRedaction := append $existing "redaction/spanname" }}
{{- $_ := set (index $config.service.pipelines $name) "processors" (uniq $withRedaction) }}
{{- end }}
{{- end }}
{{- end }}
{{- $config | toYaml }}
{{- end }}



{{/* spanMetricsMulti optional db/compact/transform helpers (used only by spanMetricsMulti preset) */}}

{{- define "opentelemetry-collector.spanMetricsMultiExtras.connectors" -}}
{{- $p := .preset -}}
{{- $histogramBuckets := .histogramBuckets -}}
{{- $dbMetrics := $p.dbMetrics | default dict -}}
{{- $compactMetrics := $p.compactMetrics | default dict -}}
{{- $dbCompactMetrics := $dbMetrics.compactMetrics | default dict -}}
{{- $dbHistogramBuckets := $dbMetrics.histogramBuckets | default $histogramBuckets -}}
{{- if $dbMetrics.enabled }}
  spanmetrics/db:
    namespace: "db"
    aggregation_cardinality_limit: {{ $p.aggregationCardinalityLimit }}
    add_resource_attributes: true
    exclude_dimensions:
    - collector.instance.id
    histogram:
      unit: ms
      explicit:
        buckets: {{ $dbHistogramBuckets | toYaml | nindent 12 }}
    dimensions:
      - name: db.namespace
      - name: db.operation.name
      - name: db.collection.name
      - name: db.system
      {{- $dbServiceVersion := $dbMetrics.serviceVersion | default dict -}}
      {{- if and $dbServiceVersion $dbServiceVersion.enabled }}
      - name: service.version
      {{- end }}
      {{- if $dbMetrics.extraDimensions }}
      {{- $dbMetrics.extraDimensions | toYaml | nindent 6 }}
      {{- end }}
{{- if $p.metricsExpiration }}
    metrics_expiration: "{{ $p.metricsExpiration }}"
{{- else }}
    metrics_expiration: 0
{{- end }}
{{- if $p.seriesExpiration }}
    series_expiration: "{{ $p.seriesExpiration }}"
{{- end }}
{{- if $p.collectionInterval }}
    metrics_flush_interval: "{{ $p.collectionInterval }}"
{{- else }}
    metrics_flush_interval: 15s
{{- end }}
  forward/db: {}
{{- end }}
{{- if $compactMetrics.enabled }}
  forward/compact: {}
  spanmetrics/compact:
    aggregation_cardinality_limit: {{ $p.aggregationCardinalityLimit }}
    add_resource_attributes: true
    exclude_dimensions:
    - collector.instance.id
    - span.name
{{- if $histogramBuckets }}
    histogram:
      unit: ms
      explicit:
        buckets: {{ $histogramBuckets | toYaml | nindent 12 }}
{{- end }}
{{- if $p.metricsExpiration }}
    metrics_expiration: "{{ $p.metricsExpiration }}"
{{- else }}
    metrics_expiration: 0
{{- end }}
{{- if $p.seriesExpiration }}
    series_expiration: "{{ $p.seriesExpiration }}"
{{- end }}
{{- if $p.collectionInterval }}
    metrics_flush_interval: "{{ $p.collectionInterval }}"
{{- else }}
    metrics_flush_interval: 15s
{{- end }}
    namespace: compact
{{- end }}
{{- if $dbCompactMetrics.enabled }}
  forward/db_compact: {}
  spanmetrics/db_compact:
    aggregation_cardinality_limit: {{ $p.aggregationCardinalityLimit }}
    add_resource_attributes: true
    dimensions:
      - name: db.namespace
      - name: db.system
    exclude_dimensions:
    - collector.instance.id
    - span.name
    - span.kind
{{- if $dbHistogramBuckets }}
    histogram:
      unit: ms
      explicit:
        buckets: {{ $dbHistogramBuckets | toYaml | nindent 12 }}
{{- end }}
{{- if $p.metricsExpiration }}
    metrics_expiration: "{{ $p.metricsExpiration }}"
{{- else }}
    metrics_expiration: 0
{{- end }}
{{- if $p.seriesExpiration }}
    series_expiration: "{{ $p.seriesExpiration }}"
{{- end }}
{{- if $p.collectionInterval }}
    metrics_flush_interval: "{{ $p.collectionInterval }}"
{{- else }}
    metrics_flush_interval: 15s
{{- end }}
    namespace: db_compact
{{- end }}
{{- end -}}

{{- define "opentelemetry-collector.spanMetricsMultiExtras.processors" -}}
{{- $p := .preset -}}
{{- $dbMetrics := $p.dbMetrics | default dict -}}
{{- $compactMetrics := $p.compactMetrics | default dict -}}
{{- $dbCompactMetrics := $dbMetrics.compactMetrics | default dict -}}
{{- if and $p.spanNameReplacePattern (gt (len $p.spanNameReplacePattern) 0) }}
  transform/span_name:
    trace_statements:
      - context: span
        statements:
        {{- range $index, $pattern := $p.spanNameReplacePattern }}
        - replace_pattern(span.name, "{{ $pattern.regex }}", "{{ $pattern.replacement }}")
        {{- end}}
{{- end }}
{{- if $dbMetrics.enabled }}
  filter/db_spanmetrics:
    traces:
      span:
        - 'span.attributes["db.system"] == nil and span.attributes["db.system.name"] == nil'
{{- end }}
{{- if $dbCompactMetrics.enabled }}
  filter/db_compact_spanmetrics:
    traces:
      span:
        - 'span.kind != SPAN_KIND_CLIENT or span.attributes["db.namespace"] == nil or (span.attributes["db.system"] == nil and span.attributes["db.system.name"] == nil)'
{{- end }}
{{- if $dbMetrics.enabled }}
  transform/db:
    error_mode: silent
    trace_statements:
      - context: span
        statements:
        - set(attributes["db.system"], attributes["db.system.name"]) where attributes["db.system.name"] != nil and attributes["db.system"] == nil
        {{- range $index, $pattern := $dbMetrics.transformStatements }}
        - {{ $pattern }}
        {{- end}}
{{- end }}
{{- if $compactMetrics.enabled }}
  transform/compact:
    trace_statements:
      - context: resource
        statements:
          - keep_keys(resource.attributes, {{ include "opentelemetry-collector.spanMetrics.compactResourceKeys" (dict "tenant" false) }})
{{- end }}
{{- if $dbCompactMetrics.enabled }}
  transform/db_compact:
    trace_statements:
      - context: resource
        statements:
          - keep_keys(resource.attributes, {{ include "opentelemetry-collector.spanMetrics.compactResourceKeys" (dict "tenant" false) }})
      - context: span
        statements:
          - set(attributes["db.system"], attributes["db.system.name"]) where attributes["db.system.name"] != nil and attributes["db.system"] == nil
          - keep_keys(span.attributes, ["db.namespace", "db.system"])
{{- end }}
{{- if and ($compactMetrics.enabled) ($compactMetrics.dropHistogram) }}
  transform/compact_histogram:
    metric_statements:
      - context: metric
        statements:
          - extract_sum_metric(false, ".sum") where metric.name == "compact.duration"
          - extract_count_metric(false, ".count") where metric.name == "compact.duration"
          - set(metric.unit, "") where metric.name == "compact.duration.sum"
          - set(metric.unit, "") where metric.name == "compact.duration.count"
          - set(metric.name, "compact.duration.ms.sum") where metric.name == "compact.duration.sum"
          - set(metric.name, "compact.duration.ms.count") where metric.name == "compact.duration.count"
  filter/drop_histogram:
    metrics:
      metric:
        - 'metric.name == "compact.duration"'
{{- end }}
{{- if and ($dbCompactMetrics.enabled) ($dbCompactMetrics.dropHistogram) }}
  transform/db_compact_histogram:
    metric_statements:
      - context: metric
        statements:
          - extract_sum_metric(false, ".sum") where metric.name == "db_compact.duration"
          - extract_count_metric(false, ".count") where metric.name == "db_compact.duration"
          - set(metric.unit, "") where metric.name == "db_compact.duration.sum"
          - set(metric.unit, "") where metric.name == "db_compact.duration.count"
          - set(metric.name, "db_compact.duration.ms.sum") where metric.name == "db_compact.duration.sum"
          - set(metric.name, "db_compact.duration.ms.count") where metric.name == "db_compact.duration.count"
  filter/drop_db_compact_histogram:
    metrics:
      metric:
        - 'metric.name == "db_compact.duration"'
{{- end }}
{{- end -}}

{{- define "opentelemetry-collector.spanMetricsMultiExtras.service" -}}
{{- $p := .preset -}}
{{- $dbMetrics := $p.dbMetrics | default dict -}}
{{- $compactMetrics := $p.compactMetrics | default dict -}}
{{- $dbCompactMetrics := $dbMetrics.compactMetrics | default dict -}}
{{- $transformProcessor := .transformProcessor -}}
{{- $compactMetricsExporters := .compactMetricsExporters | default (list "coralogix") -}}
{{- if or ($dbMetrics.enabled) ($compactMetrics.enabled) ($dbCompactMetrics.enabled) }}
service:
  pipelines:
{{- if $dbMetrics.enabled }}
    traces/db:
      exporters:
      - spanmetrics/db
      processors:
      - filter/db_spanmetrics
      - transform/db
      receivers:
      - forward/db
{{- end }}
{{- if $compactMetrics.enabled }}
    traces/compact:
      exporters:
      - spanmetrics/compact
      processors:
      - transform/compact
      receivers:
      - forward/compact
    metrics/compact:
      receivers:
      - spanmetrics/compact
      processors:
      - memory_limiter
      - {{ $transformProcessor }}
      {{- if $compactMetrics.dropHistogram }}
      - transform/compact_histogram
      - filter/drop_histogram
      {{- end }}
      exporters:
      {{- $compactMetricsExporters | toYaml | nindent 6 }}
{{- end }}
{{- if $dbCompactMetrics.enabled }}
    traces/db_compact:
      exporters:
      - spanmetrics/db_compact
      processors:
      - filter/db_compact_spanmetrics
      - transform/db_compact
      receivers:
      - forward/db_compact
    metrics/db_compact:
      receivers:
      - spanmetrics/db_compact
      processors:
      - memory_limiter
      - {{ $transformProcessor }}
      {{- if $dbCompactMetrics.dropHistogram }}
      - transform/db_compact_histogram
      - filter/drop_db_compact_histogram
      {{- end }}
      exporters:
      {{- $compactMetricsExporters | toYaml | nindent 6 }}
{{- end }}
{{- end }}
{{- end -}}

{{- define "opentelemetry-collector.spanMetricsMultiExtrasEnabled" -}}
{{- $p := . -}}
{{- $dbMetrics := $p.dbMetrics | default dict -}}
{{- $compactMetrics := $p.compactMetrics | default dict -}}
{{- $dbCompactMetrics := $dbMetrics.compactMetrics | default dict -}}
{{- or (and $p.spanNameReplacePattern (gt (len $p.spanNameReplacePattern) 0)) ($dbMetrics.enabled) (and $p.transformStatements (gt (len $p.transformStatements) 0)) ($compactMetrics.enabled) ($dbCompactMetrics.enabled) -}}
{{- end -}}

{{- define "opentelemetry-collector.spanMetricsSanitizationConfig" -}}
processors:
  redaction/spanname:
    allow_all_keys: true
    url_sanitizer:
      enabled: {{ .Values.presets.spanMetricsSanitization.sanitize_url }}
    db_sanitizer:
{{- $sanitizedDBs := .Values.presets.spanMetricsSanitization.sanitizeDatabases }}
{{- if has "sql" $sanitizedDBs }}
      sql:
        enabled: true
        attributes: ["db.statement", "db.query"]
{{- end }}
{{- if has "redis" $sanitizedDBs }}
      redis:
        enabled: true
        attributes: ["db.statement", "redis.command"]
{{- end }}
{{- if has "memcached" $sanitizedDBs }}
      memcached:
        enabled: true
        attributes: ["db.statement", "memcached.command"]
{{- end }}
{{- if has "mongo" $sanitizedDBs }}
      mongo:
        enabled: true
        attributes: ["db.statement", "mongodb.query"]
{{- end }}
{{- if has "opensearch" $sanitizedDBs }}
      opensearch:
        enabled: true
        attributes: ["db.statement", "opensearch.body"]
{{- end }}
{{- if has "es" $sanitizedDBs }}
      es:
        enabled: true
        attributes: ["db.statement", "elasticsearch.body"]
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.applyPostgresqlStderrConfig" -}}
{{- $logs := .config.service.pipelines.logs }}
{{- if not $logs.exporters }}
{{- fail "[ERROR] presets.logsCollection.postgresql requires an exporter in the logs pipeline." }}
{{- end }}
{{- /* Route before reducing log attributes or running the legacy routing processor. */}}
{{- $processors := $logs.processors | default list }}
{{- $split := len $processors }}
{{- range $index, $processor := $processors }}
{{- if or (eq $processor "transform/reduce_log_attributes") (eq $processor "routing") (hasPrefix "routing/" $processor) }}
{{- $split = $index }}
{{- break }}
{{- end }}
{{- end }}
{{- $generated := include "opentelemetry-collector.postgresqlStderrConfig" (dict "root" .root "exporters" $logs.exporters "processors" (slice $processors $split)) | fromYaml }}
{{- $annotationRules := $generated.processors.k8sattributes.extract.annotations }}
{{- $config := mustMergeOverwrite $generated .config }}
{{- $extract := $config.processors.k8sattributes.extract }}
{{- $renamedExtract := dig "processors" "k8s_attributes" "extract" (dict) .config }}
{{- if and .root.Values.rewriteDeprecatedComponentNames (hasKey $renamedExtract "annotations") }}
{{- $extract = $renamedExtract }}
{{- end }}
{{- $_ := set $extract "annotations" (concat ($extract.annotations | default list) $annotationRules | uniq) }}
{{- $_ := set $config.service.pipelines.logs "processors" (slice $processors 0 $split) }}
{{- $_ := set $config.service.pipelines.logs "exporters" (list "routing/postgresql") }}
{{- $config | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.postgresqlStderrConfig" -}}
{{- $cluster := tpl (.root.Values.presets.metadata.clusterName | default .root.Values.global.clusterName | default "") .root }}
processors:
  k8sattributes:
    extract:
      annotations:
        - from: pod
          key: coralogix.com/db-monitoring
          tag_name: dbm.engine
  # Parse the expected PostgreSQL prefix while keeping the full message and plan.
  transform/postgresql_stderr:
    error_mode: ignore
    log_statements:
      - context: resource
        statements:
          - set(attributes["db.system.name"], "postgresql")
          - set(attributes["cx.source.integration.type"], "db-logs")
          - set(cache["cluster"], Coalesce([attributes["k8s.cluster.name"], {{ $cluster | quote }}]))
          # The pod's owning workload, whatever its kind.
          - >-
            set(cache["workload"], Coalesce([attributes["k8s.statefulset.name"], attributes["k8s.deployment.name"],
            attributes["k8s.daemonset.name"]]))
          - >-
            set(attributes["cx.db.instance.id"], Concat([cache["cluster"], attributes["k8s.namespace.name"], cache["workload"]], "/"))
            where attributes["cx.db.instance.id"] == nil and cache["cluster"] != "" and
            attributes["k8s.namespace.name"] != nil and cache["workload"] != nil
      - context: log
        statements:
          - 'merge_maps(log.cache, ExtractPatterns(log.body, "^\\d{4}-\\d{2}-\\d{2} \\S+ \\S+ \\[\\d+\\] (?P<sqlstate>[0-9A-Z]{5}) (?:.*? (?P<queryid>-?\\d+) )?(?P<severity>[A-Z]+):"), "upsert") where IsString(log.body)'
          - set(log.attributes["postgresql.sqlstate"], log.cache["sqlstate"]) where log.cache["sqlstate"] != nil
          - set(log.attributes["postgresql.queryid"], log.cache["queryid"]) where log.cache["queryid"] != nil and log.cache["queryid"] != "0"
          - set(log.severity_text, log.cache["severity"]) where log.cache["severity"] != nil
          - set(log.severity_number, SEVERITY_NUMBER_ERROR) where log.severity_text == "ERROR"
          - set(log.severity_number, SEVERITY_NUMBER_FATAL) where log.severity_text == "FATAL" or log.severity_text == "PANIC"
          - set(log.severity_number, SEVERITY_NUMBER_WARN) where log.severity_text == "WARNING"
          - set(log.severity_number, SEVERITY_NUMBER_INFO) where log.severity_text == "LOG" or log.severity_text == "INFO" or log.severity_text == "NOTICE"
connectors:
  # Send opted-in PostgreSQL stderr to PostgreSQL processing.
  routing/postgresql:
    error_mode: ignore
    default_pipelines: [logs/postgresql_default]
    table:
      - condition: >-
          resource.attributes["dbm.engine"] == "postgresql" and
          log.attributes["log.iostream"] == "stderr"
        pipelines: [logs/postgresql]
service:
  pipelines:
    logs/postgresql:
      receivers: [routing/postgresql]
      processors: {{ prepend .processors "transform/postgresql_stderr" | toJson }}
      exporters: {{ .exporters | toJson }}
    logs/postgresql_default:
      receivers: [routing/postgresql]
      processors: {{ .processors | toJson }}
      exporters: {{ .exporters | toJson }}
{{- end }}
