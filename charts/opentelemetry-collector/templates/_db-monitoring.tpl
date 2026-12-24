{{/* Database pipelines use target metadata, rather than collector host metadata. */}}
{{- define "opentelemetry-collector.applyDbMonitoringConfig" -}}
{{- $root := .root }}
{{- $config := .config }}
{{- $generated := dict "receivers" dict "processors" dict "exporters" dict "connectors" dict "extensions" dict "service" (dict "pipelines" dict) }}
{{- $names := dict }}
{{- $resourceProcessors := dict "logs" false }}
{{- $postgresql := $root.Files.Get "config/db-monitoring/postgresql.yaml" | fromYaml }}
{{- $defaults := dict
    "port" 5432
    "connectDatabase" "postgres"
    "receivers" dict
    "tls" (dict "insecure" false "insecure_skip_verify" false)
    "metrics" (dict "enabled" true)
    "querySamples" (dict "enabled" true)
    "activitySnapshots" (dict "enabled" true)
    "topQueries" (dict "enabled" true)
    "queryPlans" (dict "enabled" true "topFunction" "otel.explain_top" "runningFunction" "otel.explain_running" "runningLimit" 10)
    "catalog" (dict "enabled" true)
}}
{{- range $target := $root.Values.presets.dbMonitoring.postgresql }}
{{- if hasKey $names $target.name }}
{{- fail (printf "dbMonitoring.postgresql: duplicate target name %q" $target.name) }}
{{- end }}
{{- $_ := set $names $target.name true }}
{{- $target = mustMergeOverwrite (deepCopy $defaults) (deepCopy $target) }}
{{- $queryLogs := or $target.querySamples.enabled $target.activitySnapshots.enabled $target.topQueries.enabled $target.queryPlans.enabled }}
{{- if not (or $target.metrics.enabled $queryLogs $target.catalog.enabled) }}
{{- continue }}
{{- end }}
{{- $instance := include "opentelemetry-collector.dbMonitoringInstanceIdentity" (dict "root" $root "target" $target) | fromYaml }}
{{- /* Attributes derived from a structured instanceId are defaults; the target's resourceAttributes win. */}}
{{- $resourceAttributes := mustMergeOverwrite (deepCopy $instance.attributes) ($target.resourceAttributes | default dict) }}
{{- $endpoint := trimSuffix "." (lower $target.host) }}
{{- $lookup := include "opentelemetry-collector.dbMonitoringAwsEndpoint" (dict "awsIAM" (hasKey $target.auth "aws_iam") "endpoint" $endpoint) | fromYaml }}
{{- if and (eq $instance.kind "kubernetes") $lookup.endpointInstance }}
{{- fail (printf "[ERROR] presets.dbMonitoring.postgresql %q: instanceId.kubernetes conflicts with auth.aws_iam on the RDS instance endpoint %q, because the catalog would identify it as RDS instance %q; use instanceId.aws for RDS targets" $target.name $target.host $lookup.endpointInstance) }}
{{- end }}
{{- $rds := or (not (empty $instance.aws)) (hasKey $target.auth "aws_iam") (eq (toString (get $resourceAttributes "cloud.platform")) "aws_rds") (regexMatch `\.rds\.amazonaws\.com(\.cn)?$` $endpoint) }}
{{- if $rds }}
{{- $resourceAttributes = mustMergeOverwrite (include "opentelemetry-collector.dbMonitoringAwsResource" $lookup | fromYaml) $resourceAttributes }}
{{- end }}
{{- /* Legacy IAM targets on an instance endpoint report the catalog under that instance. */}}
{{- $catalogInstanceId := $lookup.endpointInstance }}
{{- if $instance.aws }}
{{- /* A structured AWS identity names the instance: run the catalog's AWS lookup and fall back to the target's
       final attributes, so the catalog agrees with the resource processor; cx.db.instance.id stays the instanceId. */}}
{{- $_ := set $lookup "awsIAM" true }}
{{- $_ := set $lookup "endpointInstance" (get $resourceAttributes "aws.rds.db_instance_identifier" | default "" | toString) }}
{{- $_ := set $lookup "endpointCluster" "" }}
{{- $_ := set $lookup "endpointRegion" (get $resourceAttributes "cloud.region" | default "" | toString) }}
{{- $catalogInstanceId = $instance.id }}
{{- end }}
{{- $intervals := dict }}
{{- $interval := $target.collectionInterval | default "60s" }}
{{- if $target.metrics.enabled }}
{{- $intervals = dict "performance" $interval "health" $interval "tables" ($target.collectionInterval | default "5m") }}
{{- end }}
{{- if $target.querySamples.enabled }}
{{- $_ := set $intervals "querySamples" $interval }}
{{- end }}
{{- if $target.activitySnapshots.enabled }}
{{- $_ := set $intervals "activitySnapshots" $postgresql.receivers.activity.collection_interval }}
{{- end }}
{{- if $target.topQueries.enabled }}
{{- $_ := set $intervals "topQueries" $postgresql.receivers.queries.top_query_collection.collection_interval }}
{{- end }}
{{- if $target.queryPlans.enabled }}
{{- $_ := set $intervals "queryPlans" "5m" }}
{{- $_ := set $intervals "runningQueryPlans" "15s" }}
{{- end }}
{{- if $target.catalog.enabled }}
{{- $_ := set $intervals "details" "5m" }}
{{- $_ := set $intervals "schema" "5m" }}
{{- end }}
{{- $options := dict }}
{{- range $receiver, $interval := $intervals }}
{{- $settings := get $target.receivers $receiver | default dict }}
{{- $timing := dict "collection_interval" ($settings.collectionInterval | default $interval) }}
{{- with $settings.initialDelay }}
{{- $_ := set $timing "initial_delay" . }}
{{- end }}
{{- with $settings.timeout }}
{{- $_ := set $timing "timeout" . }}
{{- end }}
{{- $_ := set $options $receiver $timing }}
{{- end }}
{{- $credentials := dict "username" $target.username }}
{{- if hasKey $target.auth "password" }}
{{- $_ := set $credentials "password" $target.auth.password }}
{{- else if $intervals }}
{{- $iam := $target.auth.aws_iam }}
{{- if $target.tls.insecure }}
{{- fail (printf "dbMonitoring.postgresql %q: AWS IAM authentication requires TLS" $target.name) }}
{{- end }}
{{- $extension := printf "aws_iam_db_auth/%s" $iam.region }}
{{- $_ := set $generated.extensions $extension (dict "region" $iam.region) }}
{{- $_ := set $credentials "db_auth" $extension }}
{{- end }}
{{- $id := printf "db_monitoring_postgresql_%s" $target.name }}
{{- $identity := printf "resource/%s" $id }}
{{- $attributes := mustMergeOverwrite (deepCopy $resourceAttributes) (dict "db.system.name" "postgresql" "server.address" $target.host "server.port" $target.port "cx.db.instance.id" $instance.id) }}
{{- $resource := list }}
{{- range $key, $value := $attributes }}
{{- $resource = append $resource (dict "key" $key "value" $value "action" "upsert") }}
{{- end }}
{{- $_ := set $generated.processors $identity (dict "attributes" $resource) }}
{{- $semconv := "transform/db_monitoring_postgresql" }}
{{- $_ := set $generated.processors $semconv $postgresql.processors.semconv }}
{{- $databases := $target.databases | default (list $target.connectDatabase) }}
{{- $host := $target.host }}
{{- if contains ":" $host }}
{{- $host = printf "[%s]" $host }}
{{- end }}
{{- $native := mustMergeOverwrite (dict "endpoint" (printf "%s:%v" $host $target.port) "connect_database" $target.connectDatabase "databases" $databases "tls" $target.tls) $credentials }}
{{- $excludedDatabases := list }}
{{- if hasKey $target "excludeDatabases" }}
{{- $excludedDatabases = $target.excludeDatabases }}
{{- else if $rds }}
{{- $excludedDatabases = list "rdsadmin" }}
{{- end }}
{{- if $excludedDatabases }}
{{- $_ := set $native "exclude_databases" $excludedDatabases }}
{{- end }}
{{- range $excludedDatabases }}
{{- $databases = without $databases . }}
{{- end }}
{{- $sslmode := "verify-full" }}
{{- if $target.tls.insecure }}
{{- $sslmode = "disable" }}
{{- else if $target.tls.insecure_skip_verify }}
{{- $sslmode = "require" }}
{{- end }}
{{- $params := dict "sslmode" $sslmode }}
{{- range $nativeKey, $sqlKey := dict "ca_file" "sslrootcert" "cert_file" "sslcert" "key_file" "sslkey" }}
{{- with index $target.tls $nativeKey }}
{{- $_ := set $params $sqlKey . }}
{{- end }}
{{- end }}
{{- $sql := mustMergeOverwrite (dict "driver" "postgres" "host" $target.host "port" $target.port "database" $target.connectDatabase "additional_params" $params) $credentials }}
{{- if $target.metrics.enabled }}
{{- $receiver := printf "postgresql/%s_metrics" $id }}
{{- $_ := set $generated.receivers $receiver (mustMergeOverwrite (deepCopy $postgresql.receivers.performance) $native $options.performance) }}
{{- $health := printf "sql_query/%s_health" $id }}
{{- $_ := set $generated.receivers $health (mustMergeOverwrite (deepCopy $postgresql.receivers.health) $sql $options.health) }}
{{- $receivers := list $receiver $health }}
{{- range $database := $databases }}
{{- $tables := printf "sql_query/%s_tables_%s" $id $database }}
{{- $_ := set $generated.receivers $tables (mustMergeOverwrite (deepCopy $postgresql.receivers.tables) $sql $options.tables (dict "database" $database)) }}
{{- $receivers = append $receivers $tables }}
{{- end }}
{{- $base := required "dbMonitoring metrics requires config.service.pipelines.metrics" $config.service.pipelines.metrics }}
{{- /* forward keeps each signal apart, so metrics and query logs share this connector. */}}
{{- $forward := "forward/db_monitoring_postgresql" }}
{{- $_ := set $generated.connectors $forward dict }}
{{- $_ := set $generated.service.pipelines (printf "metrics/%s" $id) (dict "receivers" $receivers "processors" (list "memory_limiter" $identity) "exporters" (list $forward)) }}
{{- $_ := set $generated.service.pipelines "metrics/db_monitoring_postgresql" (dict "receivers" (list $forward) "processors" (list $semconv) "exporters" $base.exporters) }}
{{- end }}
{{- if $queryLogs }}
{{- $users := list $credentials.username "otel" "rdsadmin" "otel_catalog" }}
{{- if hasKey $target "excludeUsers" }}
{{- $users = $target.excludeUsers }}
{{- end }}
{{- /* Activity SQL excludes these users itself, and plan records carry no user; query samples and top queries need a filter. */}}
{{- $ownQueries := list $identity }}
{{- if and $users (or $target.querySamples.enabled $target.topQueries.enabled) }}
{{- $conditions := list }}
{{- range $user := uniq $users }}
{{- $conditions = append $conditions (printf "attributes[\"postgresql.rolname\"] == %s" (toJson $user)) }}
{{- $conditions = append $conditions (printf "attributes[\"user.name\"] == %s" (toJson $user)) }}
{{- end }}
{{- $filter := printf "filter/%s_own_queries" $id }}
{{- $_ := set $generated.processors $filter (dict "error_mode" "ignore" "logs" (dict "log_record" $conditions)) }}
{{- $ownQueries = list $filter $identity }}
{{- end }}
{{- /* Per-target pipelines filter and tag; shared pipelines behind forward connectors run the rest once. */}}
{{- $exporters := (required "dbMonitoring logs requires config.service.pipelines.logs" $config.service.pipelines.logs).exporters }}
{{- $_ := set $resourceProcessors "logs" true }}
{{- if or $target.querySamples.enabled $target.topQueries.enabled }}
{{- $receiver := printf "postgresql/%s_queries" $id }}
{{- $receivers := list $receiver }}
{{- $separateSamples := and $target.querySamples.enabled $target.topQueries.enabled (not (deepEqual $options.querySamples $options.topQueries)) }}
{{- $events := dict
    "db.server.query_sample" (dict "enabled" (and $target.querySamples.enabled (not $separateSamples)))
    "db.server.top_query" (dict "enabled" $target.topQueries.enabled) }}
{{- $queries := mustMergeOverwrite (deepCopy $postgresql.receivers.queries) $native ($options.topQueries | default $options.querySamples) (dict "events" $events) }}
{{- if $target.topQueries.enabled }}
{{- $_ := set $queries.top_query_collection "collection_interval" $options.topQueries.collection_interval }}
{{- end }}
{{- $_ := set $generated.receivers $receiver $queries }}
{{- if $separateSamples }}
{{- $sampleReceiver := printf "postgresql/%s_samples" $id }}
{{- $sampleEvents := dict "db.server.query_sample" (dict "enabled" true) "db.server.top_query" (dict "enabled" false) }}
{{- $_ := set $generated.receivers $sampleReceiver (mustMergeOverwrite (deepCopy $postgresql.receivers.queries) $native $options.querySamples (dict "events" $sampleEvents)) }}
{{- $receivers = append $receivers $sampleReceiver }}
{{- end }}
{{- $forward := "forward/db_monitoring_postgresql" }}
{{- $_ := set $generated.connectors $forward dict }}
{{- $_ := set $generated.service.pipelines (printf "logs/%s_queries" $id) (dict "receivers" $receivers "processors" (concat (list "memory_limiter") $ownQueries) "exporters" (list $forward)) }}
{{- $_ := set $generated.service.pipelines "logs/db_monitoring_postgresql_queries" (dict "receivers" (list $forward) "processors" (list $semconv "resource/db_monitoring_statements") "exporters" $exporters) }}
{{- end }}
{{- if $target.activitySnapshots.enabled }}
{{- $receiver := printf "sql_query/%s_activity" $id }}
{{- $activity := mustMergeOverwrite (deepCopy $postgresql.receivers.activity) $sql $options.activitySnapshots }}
{{- $interval := dig $receiver "collection_interval" $activity.collection_interval ($config.receivers | default dict) }}
{{- $intervalLiteral := $interval | toString | replace "\\" "\\\\" | replace "'" "''" | squote }}
{{- $query := first $activity.queries }}
{{- $excludedUsers := list }}
{{- range uniq $users }}
{{- $excludedUsers = append $excludedUsers (. | replace "'" "''" | squote) }}
{{- end }}
{{- $_ := set $query "sql" (tpl $query.sql (dict "Template" $root.Template "activityInterval" $intervalLiteral "excludedUsers" (join ", " $excludedUsers))) }}
{{- $_ := set $generated.receivers $receiver $activity }}
{{- $prepare := "transform/db_monitoring_activity" }}
{{- $redact := "redaction/db_monitoring_activity" }}
{{- $clean := "transform/db_monitoring_activity_clean" }}
{{- $_ := set $generated.processors $prepare $postgresql.processors.activity }}
{{- $_ := set $generated.processors $redact $postgresql.processors.redactQueryText }}
{{- $_ := set $generated.processors $clean $postgresql.processors.cleanActivity }}
{{- $forward := "forward/db_monitoring_postgresql_activity" }}
{{- $_ := set $generated.connectors $forward dict }}
{{- $_ := set $generated.service.pipelines (printf "logs/%s_activity" $id) (dict "receivers" (list $receiver) "processors" (list "memory_limiter" $identity) "exporters" (list $forward)) }}
{{- $_ := set $generated.service.pipelines "logs/db_monitoring_postgresql_activity" (dict "receivers" (list $forward) "processors" (list $prepare $redact $clean $semconv "resource/db_monitoring_activity") "exporters" $exporters) }}
{{- end }}
{{- if $target.queryPlans.enabled }}
{{- $receivers := list }}
{{- /* The schema allows only lowercase schema.function names, so they are safe inside the SQL quotes. */}}
{{- $top := splitList "." $target.queryPlans.topFunction }}
{{- $running := splitList "." $target.queryPlans.runningFunction }}
{{- $topCall := dict "Template" $root.Template "schema" (first $top) "function" (last $top) }}
{{- $runningCall := dict "Template" $root.Template "schema" (first $running) "function" (last $running) "limit" (int $target.queryPlans.runningLimit) }}
{{- range $database := $databases }}
{{- $plans := printf "sql_query/%s_plans_%s" $id $database }}
{{- $receiver := mustMergeOverwrite (deepCopy $postgresql.receivers.plans) $sql $options.queryPlans (dict "database" $database) }}
{{- $query := first $receiver.queries }}
{{- $_ := set $query "sql" (tpl $query.sql $topCall) }}
{{- $_ := set $generated.receivers $plans $receiver }}
{{- $runningPlans := printf "sql_query/%s_running_plans_%s" $id $database }}
{{- $receiver = mustMergeOverwrite (deepCopy $postgresql.receivers.runningPlans) $sql $options.runningQueryPlans (dict "database" $database) }}
{{- $query = first $receiver.queries }}
{{- $_ := set $query "sql" (tpl $query.sql $runningCall) }}
{{- $_ := set $generated.receivers $runningPlans $receiver }}
{{- $receivers = concat $receivers (list $plans $runningPlans) }}
{{- end }}
{{- $prepare := "transform/db_monitoring_plans" }}
{{- $redact := "redaction/db_monitoring_plans" }}
{{- $restore := "transform/db_monitoring_plans_restore" }}
{{- $_ := set $generated.processors $prepare $postgresql.processors.plans }}
{{- $_ := set $generated.processors $redact $postgresql.processors.redactQueryText }}
{{- $_ := set $generated.processors $restore $postgresql.processors.restorePlans }}
{{- $forward := "forward/db_monitoring_postgresql_plans" }}
{{- $_ := set $generated.connectors $forward dict }}
{{- $_ := set $generated.service.pipelines (printf "logs/%s_plans" $id) (dict "receivers" $receivers "processors" (list "memory_limiter" $identity) "exporters" (list $forward)) }}
{{- $_ := set $generated.service.pipelines "logs/db_monitoring_postgresql_plans" (dict "receivers" (list $forward) "processors" (list $semconv $prepare $redact $restore "resource/db_monitoring_statements") "exporters" $exporters) }}
{{- end }}
{{- end }}
{{- if $target.catalog.enabled }}
{{- $details := printf "sql_query/%s_details" $id }}
{{- $detailsConfig := deepCopy $postgresql.receivers.details }}
{{- $query := first $detailsConfig.queries }}
{{- $queryContext := merge (dict "Template" $root.Template "awsIdentity" $postgresql.awsIdentity) $lookup }}
{{- $_ := set $query "sql" (tpl $query.sql $queryContext | trimPrefix "\n") }}
{{- $_ := set $generated.receivers $details (mustMergeOverwrite $detailsConfig $sql $options.details) }}
{{- $receivers := list $details }}
{{- $receiverOverrides := $config.receivers | default dict }}
{{- $detailsInterval := dig $details "collection_interval" $options.details.collection_interval $receiverOverrides }}
{{- $setInterval := "set(attributes[\"otel.entity.interval\"], Milliseconds(Duration(%s))) where %s" }}
{{- $intervalStatements := list (printf $setInterval (toJson $detailsInterval) `body == "db.instance"`) }}
{{- $schemaDefaults := deepCopy $postgresql.receivers.schema }}
{{- $schemaQuery := first $schemaDefaults.queries }}
{{- $_ := set $schemaQuery "sql" (tpl $schemaQuery.sql $queryContext) }}
{{- if $rds }}
{{- $_ := set $schemaDefaults "initial_delay" "30s" }}
{{- end }}
{{- range $database := $databases }}
{{- $schema := printf "sql_query/%s_schema_%s" $id $database }}
{{- $_ := set $generated.receivers $schema (mustMergeOverwrite (deepCopy $schemaDefaults) $sql $options.schema (dict "database" $database)) }}
{{- $receivers = append $receivers $schema }}
{{- $schemaInterval := dig $schema "collection_interval" $options.schema.collection_interval $receiverOverrides }}
{{- $intervalStatements = append $intervalStatements (printf $setInterval (toJson $schemaInterval) (printf `body == "db.schema" and attributes["datname"] == %s` (toJson $database))) }}
{{- end }}
{{- $catalog := "transform/db_monitoring_catalog" }}
{{- $_ := set $generated.processors $catalog $postgresql.processors.catalog }}
{{- $catalogInterval := printf "transform/%s_catalog_interval" $id }}
{{- $_ := set $generated.processors $catalogInterval (dict "log_statements" (list (dict "context" "log" "statements" $intervalStatements))) }}
{{- $catalogProcessors := list "memory_limiter" $identity }}
{{- with $catalogInstanceId }}
{{- $catalogIdentity := printf "resource/%s_catalog_identity" $id }}
{{- $_ := set $generated.processors $catalogIdentity (dict "attributes" (list (dict "key" "cx.db.instance.id" "value" . "action" "upsert"))) }}
{{- $catalogProcessors = append $catalogProcessors $catalogIdentity }}
{{- end }}
{{- $exporters := include "opentelemetry-collector.dbMonitoringExporters" (dict "config" $config "generated" $generated.exporters "kind" "catalog") | fromYamlArray }}
{{- $forward := "forward/db_monitoring_postgresql_catalog" }}
{{- $_ := set $generated.connectors $forward dict }}
{{- $_ := set $generated.service.pipelines (printf "logs/%s_catalog" $id) (dict "receivers" $receivers "processors" (append $catalogProcessors $catalogInterval) "exporters" (list $forward)) }}
{{- $_ := set $generated.service.pipelines "logs/db_monitoring_postgresql_catalog" (dict "receivers" (list $forward) "processors" (list $catalog) "exporters" $exporters) }}
{{- end }}
{{- end }}
{{- if $resourceProcessors.logs }}
{{- $processors := include "opentelemetry-collector.dbMonitoringResourceProcessors" $resourceProcessors | fromYaml }}
{{- $_ := mustMergeOverwrite $generated.processors $processors }}
{{- end }}
{{- $iamExtensions := keys $generated.extensions | sortAlpha }}
{{- if not $generated.connectors }}
{{- $_ := unset $generated "connectors" }}
{{- end }}
{{- $result := mustMergeOverwrite $generated $config }}
{{- if $iamExtensions }}
{{- $_ := set $result.service "extensions" (concat ($result.service.extensions | default list) $iamExtensions | uniq) }}
{{- end }}
{{- $result | toYaml }}
{{- end }}

{{- define "opentelemetry-collector.dbMonitoringResourceProcessors" -}}
{{- if .logs }}
resource/db_monitoring_statements:
  attributes:
    - key: cx.source.integration.type
      value: db-statements
      action: upsert
resource/db_monitoring_activity:
  attributes:
    - key: cx.source.integration.type
      value: db-activity
      action: upsert
{{- end }}
{{- end }}

{{- /*
Resolve a target's instanceId into its cx.db.instance.id (id), default resource attributes, and the
AWS instance the catalog falls back to. A string is used as is; a structured instanceId enables
exactly one of aws or kubernetes.
*/}}
{{- define "opentelemetry-collector.dbMonitoringInstanceIdentity" -}}
{{- $target := .target }}
{{- if kindIs "string" $target.instanceId }}
kind: string
id: {{ $target.instanceId | quote }}
attributes: {}
aws: {}
{{- else }}
{{- $error := printf "[ERROR] presets.dbMonitoring.postgresql %q: instanceId" $target.name }}
{{- $aws := $target.instanceId.aws | default dict }}
{{- $kubernetes := $target.instanceId.kubernetes | default dict }}
{{- /* A block is enabled when present, unless it sets enabled: false. */}}
{{- $awsEnabled := and (hasKey $target.instanceId "aws") (ne (toString (dig "enabled" true $aws)) "false") }}
{{- $kubernetesEnabled := and (hasKey $target.instanceId "kubernetes") (ne (toString (dig "enabled" true $kubernetes)) "false") }}
{{- if eq $awsEnabled $kubernetesEnabled }}
{{- fail (printf "%s must enable exactly one of aws or kubernetes" $error) }}
{{- end }}
{{- if $awsEnabled }}
{{- if ne (len (pick $aws "arn" "endpoint" "attributes")) 1 }}
{{- fail (printf "%s.aws must set exactly one of arn, endpoint or attributes" $error) }}
{{- end }}
{{- /* RDS DB instance identifiers, the same form as in an instance ARN. They reach the catalog SQL. */}}
{{- $identifier := `^[a-z][a-z0-9-]*$` }}
{{- $region := "" }}
{{- $account := "" }}
{{- $instance := "" }}
{{- if hasKey $aws "arn" }}
{{- /* arn:<partition>:rds:<region>:<account>:db:<instance> */}}
{{- if not (regexMatch `^arn:aws(-cn|-us-gov)?:rds:[a-z0-9-]+:[0-9]{12}:db:[a-z][a-z0-9-]*$` $aws.arn) }}
{{- fail (printf "%s.aws.arn must be an RDS DB instance ARN (arn:aws:rds:<region>:<account>:db:<instance>), got %q; for Aurora and Multi-AZ DB clusters, add one target per instance" $error $aws.arn) }}
{{- end }}
{{- $parts := splitList ":" $aws.arn }}
{{- $region = index $parts 3 }}
{{- $account = index $parts 4 }}
{{- $instance = index $parts 6 }}
{{- else if hasKey $aws "endpoint" }}
{{- $value := trimSuffix "." (lower ($aws.endpoint.value | default $target.host)) }}
{{- /* Cluster, proxy and custom endpoints do not name an instance. */}}
{{- $parsed := include "opentelemetry-collector.dbMonitoringRdsEndpoint" $value | fromYaml }}
{{- if not (and (eq $parsed.kind "instance") (regexMatch $identifier $parsed.instance)) }}
{{- fail (printf "%s.aws.endpoint must be an RDS DB instance endpoint, got %q; for Aurora and Multi-AZ DB clusters, add one target per instance endpoint, because a cluster endpoint moves between instances" $error $value) }}
{{- end }}
{{- $region = $parsed.region }}
{{- $account = $aws.endpoint.account }}
{{- $instance = $parsed.instance }}
{{- else }}
{{- $region = $aws.attributes.region }}
{{- $account = $aws.attributes.account }}
{{- $instance = index $aws.attributes "resource.id" }}
{{- if not (regexMatch $identifier (toString $instance)) }}
{{- fail (printf "%s.aws.attributes.resource.id must be an RDS DB instance identifier (lowercase letters, digits and hyphens, starting with a letter), got %q" $error (toString $instance)) }}
{{- end }}
{{- if not (regexMatch `^[a-z0-9-]+$` (toString $region)) }}
{{- fail (printf "%s.aws.attributes.region must be an AWS region, got %q" $error (toString $region)) }}
{{- end }}
{{- end }}
{{- /* The identity is fixed, so the connection must reach that instance: an RDS cluster, proxy or custom endpoint
       moves between instances, and another instance's endpoint is another database. Custom DNS names still work. */}}
{{- $host := include "opentelemetry-collector.dbMonitoringRdsEndpoint" (trimSuffix "." (lower $target.host)) | fromYaml }}
{{- if and $host.rds (ne $host.kind "instance") }}
{{- fail (printf "%s.aws names RDS instance %q, but host %q is not an RDS DB instance endpoint and can move between instances; connect to the instance endpoint, and for Aurora and Multi-AZ DB clusters add one target per instance" $error $instance $target.host) }}
{{- end }}
{{- if and $host.rds (ne $host.instance $instance) }}
{{- fail (printf "%s.aws names RDS instance %q, but host %q is the endpoint of instance %q" $error $instance $target.host $host.instance) }}
{{- end }}
kind: aws
id: {{ $instance | quote }}
attributes:
  cloud.provider: aws
  cloud.platform: aws_rds
  cloud.region: {{ $region | quote }}
  cloud.account.id: {{ $account | quote }}
  aws.rds.db_instance_identifier: {{ $instance | quote }}
aws:
  instance: {{ $instance | quote }}
  region: {{ $region | quote }}
{{- else }}
{{- $root := .root }}
{{- $attributes := $kubernetes.attributes | default dict }}
{{- $workloads := pick $attributes "k8s.statefulset.name" "k8s.deployment.name" "k8s.daemonset.name" }}
{{- if gt (len $workloads) 1 }}
{{- fail (printf "%s.kubernetes sets more than one of k8s.statefulset.name, k8s.deployment.name and k8s.daemonset.name" $error) }}
{{- end }}
{{- $host := trimSuffix "." (lower $target.host) }}
{{- $service := "" }}
{{- $namespace := "" }}
{{- if regexMatch `^[a-z]([a-z0-9-]*[a-z0-9])?$` $host }}
{{- /* A bare service name resolves in the collector's namespace. */}}
{{- $service = $host }}
{{- $namespace = include "opentelemetry-collector.namespace" $root }}
{{- else if regexMatch `^[a-z]([a-z0-9-]*[a-z0-9])?\.[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.svc(\.[a-z0-9-]+)*)?$` $host }}
{{- $labels := splitList "." $host }}
{{- $service = index $labels 0 }}
{{- $namespace = index $labels 1 }}
{{- end }}
{{- $cluster := index $attributes "k8s.cluster.name" | default (tpl ($root.Values.presets.metadata.clusterName | default $root.Values.global.clusterName | default "") $root) }}
{{- $namespace = index $attributes "k8s.namespace.name" | default $namespace }}
{{- /* Without a workload attribute, the Service name is taken as the StatefulSet name. */}}
{{- $workloadKey := "k8s.statefulset.name" }}
{{- $workload := $service }}
{{- range $key, $name := $workloads }}
{{- $workloadKey = $key }}
{{- $workload = $name }}
{{- end }}
{{- if not $cluster }}
{{- fail (printf "%s.kubernetes needs k8s.cluster.name; set it in attributes or in presets.metadata.clusterName" $error) }}
{{- end }}
{{- if not (and $namespace $workload) }}
{{- fail (printf "%s.kubernetes cannot derive the namespace and workload from host %q; set k8s.namespace.name and one of k8s.statefulset.name, k8s.deployment.name or k8s.daemonset.name in attributes" $error $target.host) }}
{{- end }}
kind: kubernetes
id: {{ printf "%s/%s/%s" $cluster $namespace $workload | quote }}
attributes:
  k8s.cluster.name: {{ $cluster | quote }}
  k8s.namespace.name: {{ $namespace | quote }}
  {{ $workloadKey }}: {{ $workload | quote }}
aws: {}
{{- end }}
{{- end }}
{{- end }}

{{- /*
Parse a lowercase hostname as an RDS endpoint, <name>.<type><hash>.<region>.rds.amazonaws.com[.cn]:
rds is whether it is under rds.amazonaws.com; kind is instance, cluster (writer or reader), custom or proxy,
or empty when the form is not recognized; instance or cluster is the ID that the first label names.
*/}}
{{- define "opentelemetry-collector.dbMonitoringRdsEndpoint" -}}
{{- $parsed := dict "rds" (regexMatch `\.rds\.amazonaws\.com(\.cn)?$` .) "kind" "" "instance" "" "cluster" "" "region" "" }}
{{- if regexMatch `^[a-z0-9-]+\.[a-z0-9-]+\.[a-z]+(-[a-z0-9]+)+-[0-9]+\.rds\.amazonaws\.com(\.cn)?$` . }}
{{- $labels := splitList "." . }}
{{- $_ := set $parsed "region" (index $labels 2) }}
{{- /* Cluster, custom and proxy endpoints have a type prefix in the second label. */}}
{{- $type := index $labels 1 }}
{{- if regexMatch `^[a-z0-9]+$` $type }}
{{- $_ := set $parsed "kind" "instance" }}
{{- $_ := set $parsed "instance" (index $labels 0) }}
{{- else if regexMatch `^cluster-(ro-)?[a-z0-9]+$` $type }}
{{- $_ := set $parsed "kind" "cluster" }}
{{- $_ := set $parsed "cluster" (index $labels 0) }}
{{- else if hasPrefix "cluster-custom-" $type }}
{{- $_ := set $parsed "kind" "custom" }}
{{- else if hasPrefix "proxy-" $type }}
{{- $_ := set $parsed "kind" "proxy" }}
{{- end }}
{{- end }}
{{- $parsed | toYaml }}
{{- end }}

{{- /* The RDS endpoint of an IAM target: region, and the instance or cluster ID its first label names. */}}
{{- define "opentelemetry-collector.dbMonitoringAwsEndpoint" -}}
{{- $lookup := dict "awsIAM" .awsIAM "endpointInstance" "" "endpointCluster" "" "endpointRegion" "" }}
{{- if .awsIAM }}
{{- $parsed := include "opentelemetry-collector.dbMonitoringRdsEndpoint" .endpoint | fromYaml }}
{{- $_ := set $lookup "endpointRegion" $parsed.region }}
{{- $_ := set $lookup "endpointInstance" $parsed.instance }}
{{- $_ := set $lookup "endpointCluster" $parsed.cluster }}
{{- end }}
{{- $lookup | toYaml }}
{{- end }}

{{- /* Default AWS resource attributes of an RDS target; the target's resourceAttributes override them. */}}
{{- define "opentelemetry-collector.dbMonitoringAwsResource" -}}
cloud.provider: aws
cloud.platform: aws_rds
{{- with .endpointRegion }}
cloud.region: {{ . | quote }}
{{- end }}
{{- with .endpointInstance }}
aws.rds.db_instance_identifier: {{ . | quote }}
{{- end }}
{{- with .endpointCluster }}
aws.rds.db_cluster_identifier: {{ . | quote }}
{{- end }}
{{- end }}

{{- define "opentelemetry-collector.dbMonitoringExporters" -}}
{{- $base := required (printf "dbMonitoring %s requires config.service.pipelines.logs" .kind) .config.service.pipelines.logs }}
{{- $exporters := list }}
{{- range $exporter := $base.exporters }}
{{- if eq (first (splitList "/" $exporter)) "coralogix" }}
{{- $name := printf "coralogix/%s_db_monitoring_%s" (last (splitList "/" $exporter)) $.kind }}
{{- $settings := deepCopy (index $.config.exporters $exporter) }}
{{- $_ := set $settings "subsystem_name_attributes" list }}
{{- $settings = mustMergeOverwrite $settings (dict "application_name" "resource" "subsystem_name" "catalog" "logs" (dict "headers" (dict "x-coralogix-ingress" "metadata-as-otlp-logs/v1"))) }}
{{- $_ := set $settings "application_name_attributes" list }}
{{- $_ := set $.generated $name $settings }}
{{- $exporters = append $exporters $name }}
{{- else }}
{{- $exporters = append $exporters $exporter }}
{{- end }}
{{- end }}
{{- toYaml $exporters }}
{{- end }}
