# OpenTelemetry Collector Helm Chart

The helm chart installs [OpenTelemetry Collector](https://github.com/open-telemetry/opentelemetry-collector)
in kubernetes cluster.

## Prerequisites

- Kubernetes 1.24+
- Helm 3.9+

## Installing the Chart

Add OpenTelemetry Helm repository:

```console
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
```

To install the chart with the release name my-opentelemetry-collector, run the following command:

```console
helm install my-opentelemetry-collector open-telemetry/opentelemetry-collector --set mode=<value>
```

Where the `mode` value needs to be set to one of `daemonset`, `deployment` or `statefulset`.

For an in-depth walk through getting started in Kubernetes using this helm chart, see [OpenTelemetry Kubernetes Getting Started](https://opentelemetry.io/docs/kubernetes/getting-started/).

## Upgrading

See [UPGRADING.md](UPGRADING.md).

Starting with `0.143.14`, DB monitoring targets also collect query samples, top
queries, catalog snapshots, and PostgreSQL activity snapshots by default. To
keep a metrics-only target, set `querySamples.enabled`, `topQueries.enabled`,
and `catalog.enabled` to `false` on that target. For PostgreSQL, also set
`activitySnapshots.enabled: false`. Leave server log collection disabled.

## Target Allocator StatefulSet pool

Set `targetAllocator.collectionMode: statefulset` on a Helm-managed Linux
DaemonSet release to move allocated Prometheus targets to a separate
metrics-only Collector StatefulSet. The allocator uses `least-weighted` and
selects only pool pods. The agent continues to run its configured local
receivers, including its self-scrape.

This example uses a Secret named `coralogix` with a
`CORALOGIX_PRIVATE_KEY` key in the release namespace.

```yaml
mode: daemonset
extraEnvsFrom:
  - secretRef:
      name: coralogix
targetAllocator:
  enabled: true
  collectionMode: statefulset
  image:
    repository: ghcr.io/open-telemetry/opentelemetry-operator/target-allocator
    tag: v0.153.0
  prometheusCR:
    enabled: true
  pool:
    resources:
      requests:
        cpu: 250m
        memory: 256Mi
      limits:
        memory: 512Mi
    extraEnvsFrom:
      - secretRef:
          name: coralogix
global:
  domain: eu2.coralogix.com
  defaultApplicationName: kubernetes
  defaultSubsystemName: prometheus
presets:
  coralogixExporter:
    enabled: true
autoscaling:
  enabled: true
  minReplicas: 2
  maxReplicas: 10
```

The pool can use the Coralogix or OTLP exporter preset for metrics. Supply its
credentials and any exporter environment variables via
`targetAllocator.pool.extraEnvs` or `targetAllocator.pool.extraEnvsFrom`.
Configure the agent's credentials at the chart root. Set `targetAllocator.pool.replicaCount` for fixed
sizing or use `autoscaling` with pool resource requests for an HPA. The
Prometheus Operator CRDs must be installed to use `prometheusCR`. Custom
Collector images must support the Prometheus receiver and health check
extension and run as a nonroot user.

For custom routing, define exporters and select them under
`targetAllocator.pool.config.service.pipelines.metrics.exporters`. The pool
config is independent of the agent's `config`, `extraConfig`, node-local
presets, scheduling rules and volumes. Put pool-specific processing in the
pool config. Keep the `prometheus` receiver in the metrics pipeline
for the allocator and retain the pool's health and metrics endpoints. Pool
exporters use in-memory queues. A persistent queue configured on the agent
continues to use the agent's existing storage.

Set `targetAllocator.collectionMode: daemonset` to return allocated scraping
to the agents. Changes to collection mode roll the allocator and agents, so
targets may miss scrapes while collectors are reassigned.

## Security Considerations

OpenTelemetry Collector recommends to bind receivers' servers to addresses that limit connections to authorized users.
For this reason, by default the chart binds all the Collector's endpoints to the pod's IP.

More info is available in the [Security Best Practices docummentation](https://github.com/open-telemetry/opentelemetry-collector/blob/main/docs/security-best-practices.md#safeguards-against-denial-of-service-attacks)

Some care must be taken when using `hostNetwork: true`, as then OpenTelemetry Collector will listen on all the addresses in the host network namespace.

By default the chart configures endpoints for IPv4 addresses. When deploying in an IPv6 environment set `networkMode: ipv6` so the endpoints use bracket notation around IP variables.

## Configuration

### Default configuration

By default this chart will deploy an OpenTelemetry Collector with three pipelines (logs, metrics and traces)
and debug exporter enabled by default. The collector can be installed either as daemonset (agent), deployment or stateful set.

*Example*: Install collector as a deployment.

```yaml
mode: deployment
```

By default collector has the following receivers enabled:

- **metrics**: OTLP and prometheus. Prometheus is configured only for scraping collector's own metrics.
- **traces**: OTLP, zipkin and jaeger (thrift and grpc).
- **logs**: OTLP (to enable container logs, see [Configuration for Kubernetes container logs](#configuration-for-kubernetes-container-logs)).

### Basic Top Level Configuration

The Collector's configuration is set via the `config` section. Default components can be removed with `null`. Remember that lists in helm are not merged, so if you want to modify any default list you must specify all items, including any default items you want to keep.

*Example*: Disable metrics and logging pipelines and non-otlp receivers:

```yaml
config:
  receivers:
    jaeger: null
    prometheus: null
    zipkin: null
  service:
    pipelines:
      traces:
        receivers:
          - otlp
      metrics: null
      logs: null
```

The chart also provides several presets, detailed below, to help configure importantKubernetes components. For more details on each component, see [Kubernetes Collector Components](https://opentelemetry.io/docs/kubernetes/collector/components/).

### Database monitoring

> [!WARNING]
> Database monitoring is a beta feature. It may introduce breaking changes.

Use `presets.dbMonitoring` to monitor PostgreSQL targets. Each target creates its own
pipelines. Use one collector replica to avoid collecting the same database more than once.
Once you enable the preset, each target collects metrics, query samples, top queries, estimated
plans, catalog snapshots, and activity snapshots by default.
Set `enabled: false` in a target's collection settings to turn that collection off.
For a dedicated DB collector, disable OTLP and autoscaling. Use `rollout.strategy: Recreate`
to avoid overlapping collectors during upgrades. Upgrades will have a short collection gap.
Helm fails to render when a DB monitoring exporter could tag other telemetry with the DB
monitoring header. The Collector's built-in self-scrape can share that exporter.
The PostgreSQL preset supports password and AWS IAM database authentication.

#### PostgreSQL

##### Requirements

| Feature | Needs |
| --- | --- |
| Metrics, top queries, catalog | `CONNECT` on each selected database and the `pg_monitor` role |
| WAL size metric | `EXECUTE` on `pg_catalog.pg_ls_waldir()` |
| Top queries | `pg_stat_statements` loaded on the server and created in `connectDatabase` |
| Query samples and activity snapshots | PostgreSQL 14 or later |
| Estimated plans | PostgreSQL 16 or later, `pg_stat_statements` created in each selected database, and the plan functions installed (step 2) |

A database administrator must grant these permissions. The chart does not change the
database. See the [PostgreSQL receiver prerequisites](https://github.com/open-telemetry/opentelemetry-collector-contrib/blob/v0.165.0/receiver/postgresqlreceiver/README.md).

##### Install

**Step 1. Create the monitoring role.** As a database administrator, create the
collector's login and grant it `pg_monitor` and `CONNECT` on each database you want
to monitor. For example:

```sql
CREATE ROLE otel LOGIN PASSWORD '...';
GRANT pg_monitor TO otel;
GRANT CONNECT ON DATABASE orders TO otel;
GRANT EXECUTE ON FUNCTION pg_catalog.pg_ls_waldir() TO otel;  -- optional, for the WAL size metric
```

Top queries and plans read `pg_stat_statements`. Add it to `shared_preload_libraries`
on the server, then create it in `connectDatabase` and in each database that should get
plans:

```sql
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
```

For RDS or Aurora with IAM authentication, also grant `rds_iam` to the role. See
[AWS RDS and Aurora](#aws-rds-and-aurora).

**Step 2. Install the plan functions (optional).** Estimated plans are on by default.
To get them, run [`config/db-monitoring/postgresql-explain.sql`](config/db-monitoring/postgresql-explain.sql)
once in each database listed in the target's `databases`:

```bash
psql -v owner=app -v monitor=otel -d orders -f postgresql-explain.sql
```

| Variable | Required | Meaning |
| --- | --- | --- |
| `owner` | Yes | The role that owns the application tables. The functions plan as this role. |
| `monitor` | Yes | The collector's login (the target's `username`). |
| `schemas` | No | The schemas where the application finds unqualified table names, in `search_path` order. Default: `public`. Example: `-v schemas='shop, public'`. List only schemas that untrusted roles cannot create objects in. |

Run the script as a role that is a member of `owner` and can grant `pg_read_all_stats`,
for example a superuser. The script grants `pg_read_all_stats` to `owner`, so the
functions can see statements that other roles run. To update the functions, run the
script again. If you skip this step, the collector sends no plans and logs no errors.
To install the functions under other names, see [Plans](#plans).

The functions read `pg_stat_statements` from the schema where its extension is installed,
even if `schemas` does not list that schema. When `owner` lacks `USAGE` on that schema,
the script grants it. If the extension is not created in the database, the script stops
with an error before it creates anything. Create the extension (step 1) and run the
script again. If you move or recreate the extension, also run the script again.

**Step 3. Store the password in a Secret.** Create the Secret before you deploy the
chart. With IAM authentication, skip this step.

```bash
kubectl create secret generic db-monitoring --from-literal=orders-password='...'
```

The password stays as an environment variable reference in the collector ConfigMap.
Do not put a real password in chart values.

**Step 4. Configure the chart.**

```yaml
mode: deployment
replicaCount: 1
presets:
  otlpReceiver:
    enabled: false
  dbMonitoring:
    enabled: true
    postgresql:
      - name: orders
        host: orders-db.example.com
        username: otel
        auth:
          password: ${env:ORDERS_DB_PASSWORD}
        instanceId: production/orders
        databases: [orders, billing]
extraEnvs:
  - name: ORDERS_DB_PASSWORD
    valueFrom:
      secretKeyRef:
        name: db-monitoring
        key: orders-password
```

For a complete dedicated collector, see [the example](examples/db-monitoring/values.yaml).
It disables the OTLP receiver, Service, and OTLP ports, and uses one replica with
`Recreate` updates.

##### Target settings

- **`name`**: unique within `postgresql`. Use lowercase letters, digits, and hyphens.
  Names form the receiver and pipeline IDs. Reordering targets does not change those IDs.
- **`instanceId`**: a stable database identity. It is the default value for
  `cx.db.instance.id` and the fallback for catalog IDs. Set a string, or let the
  preset derive the identity and its resource attributes, as described in
  [Instance identity](#instance-identity).
- **`port`**: defaults to `5432`.
- **`connectDatabase`**: defaults to `postgres`.
- **`databases`**: the databases whose metrics, schemas, and plans you want to collect.
  Defaults to `[connectDatabase]`. Native query receivers collect across the instance and
  honor `excludeDatabases`. Instance health and settings can include other databases.
- **`username` and `auth`**: each target needs a `username` and one method under `auth`:
  `auth.password` or `auth.aws_iam`. All receivers for the target use that login.
- **`tls`**: TLS is on and verifies the server certificate and name by default. Use
  `tls.ca_file` for a private CA, and `tls.cert_file` and `tls.key_file` for client
  certificates. Mount certificate files with `extraVolumes` and `extraVolumeMounts`.
  Set `tls.insecure: true` only for a connection that does not use TLS. The settings apply
  to both native PostgreSQL and SQL receivers.
- **`resourceAttributes`**: metadata that describes the database, such as
  `k8s.cluster.name`, `k8s.namespace.name`, `k8s.statefulset.name`, or cloud attributes.
  Database pipelines do not use the collector's host enrichment processors. The preset
  sets `db.system.name`, `server.address`, `server.port`, and `cx.db.instance.id` from
  the connection and identity fields.

##### Instance identity

Instead of a string, `instanceId` can enable exactly one of `aws` or `kubernetes`. A
block is enabled when it is present, unless it sets `enabled: false`. The preset derives
`cx.db.instance.id` and resource attributes from it, so you do not need to repeat them
in `resourceAttributes`. Values in `resourceAttributes` still take precedence.

**AWS RDS.** Set exactly one of `arn`, `endpoint`, or `attributes`:

```yaml
instanceId:
  aws:
    arn: arn:aws:rds:eu-west-1:123456789012:db:orders
    # endpoint:
    #   value: orders.abcdefghijkl.eu-west-1.rds.amazonaws.com  # Default: the target's host.
    #   account: "123456789012"
    # attributes:
    #   region: eu-west-1
    #   account: "123456789012"
    #   resource.id: orders
```

- `cx.db.instance.id` and `aws.rds.db_instance_identifier` are the RDS instance identifier.
- `cloud.provider`, `cloud.platform`, `cloud.region`, and `cloud.account.id` are set from
  the same source.
- `endpoint` and `arn` must name a DB instance. Infrastructure Explorer shows one entity
  per instance, and finds the data by `cx.db.instance.id`. `attributes.resource.id` must
  be an instance identifier: lowercase letters, digits, and hyphens, starting with a letter.
- `host` must reach that instance. The chart rejects an RDS cluster, proxy, or custom
  endpoint, or another instance's endpoint, for every source. Your own DNS names, such
  as a CNAME to the instance endpoint, are accepted.
- **RDS for PostgreSQL:** one target per DB instance, with its endpoint. A Multi-AZ
  instance deployment fails over behind the same endpoint and instance identifier, so
  the target stays correct.
- **Aurora, and RDS Multi-AZ DB clusters:** add one target per instance, with its
  instance endpoint (for example `orders-1.abcdefghijkl.eu-west-1.rds.amazonaws.com`).
  Do not use a cluster writer or reader endpoint: it moves to another instance on
  failover or load balancing, while the identity stays fixed, so data would be reported
  under the wrong instance.

For example, an Aurora PostgreSQL cluster `orders` with a writer `orders-1` and a reader
`orders-2`:

```yaml
presets:
  dbMonitoring:
    enabled: true
    postgresql:
      - name: orders-1
        host: orders-1.abcdefghijkl.eu-west-1.rds.amazonaws.com  # Instance endpoint, not orders.cluster-...
        username: otel
        auth:
          aws_iam:
            region: eu-west-1
        instanceId:
          aws:
            endpoint:
              account: "123456789012"  # Region and instance ID come from host.
        databases: [orders]
        tls:
          ca_file: /etc/rds-certs/global-bundle.pem
      - name: orders-2
        host: orders-2.abcdefghijkl.eu-west-1.rds.amazonaws.com
        username: otel
        auth:
          aws_iam:
            region: eu-west-1
        instanceId:
          aws:
            endpoint:
              account: "123456789012"
        databases: [orders]
        tls:
          ca_file: /etc/rds-certs/global-bundle.pem
```

Each instance shows as its own database in Infrastructure Explorer, and its data stays
with it after a failover. When you add or remove a reader, add or remove its target.
- The catalog looks up the AWS instance ID and engine as it does for `auth.aws_iam`
  targets. When the lookup finds no region or instance, it falls back to the target's
  `cloud.region` and `aws.rds.db_instance_identifier`, including any `resourceAttributes`
  override, while `cx.db.instance.id` stays the configured instance. Password
  authentication works too.

**Kubernetes.** The identity is `<cluster>/<namespace>/<workload>`, the same form that
the [PostgreSQL stderr logs](#postgresql-server-logs) use, so logs and DB monitoring
data link to one instance. The workload is a StatefulSet, Deployment, or DaemonSet, set
with its standard attribute. Each attribute is optional, and at most one workload
attribute can be set:

```yaml
host: orders-db.databases.svc.cluster.local
instanceId:
  kubernetes:
    attributes:
      k8s.cluster.name: production   # Default: presets.metadata.clusterName, then global.clusterName.
      k8s.namespace.name: databases  # Default: from host.
      k8s.statefulset.name: orders-db  # Default: the host's <service>, as a StatefulSet.
      # k8s.deployment.name: orders-db
      # k8s.daemonset.name: orders-db
```

- A host of the form `<service>.<namespace>`, `<service>.<namespace>.svc`, or
  `<service>.<namespace>.svc.<domain>` gives the namespace, and the Service name is
  taken as the StatefulSet name. A bare `<service>` host uses the collector's namespace
  (`namespaceOverride`, or else the release namespace).
- The ID links to the logs only when it names the pod's real workload. Set the
  workload attribute when the Service is named differently from the workload, for
  example a headless Service or an operator's `-primary` or `-rw` Service, or when the
  workload is a Deployment or DaemonSet.
- For other hosts, such as an IP address or a pod DNS name, set
  `k8s.namespace.name` and a workload attribute.
- The preset sets `k8s.cluster.name`, `k8s.namespace.name`, and the workload attribute.
- For an `auth.aws_iam` target on an RDS instance endpoint, use `aws`. The chart rejects
  `kubernetes` there, because the catalog would identify the target as the RDS instance.

##### Collection and schedules

Configure schedules under `receivers` on each target.

| Receiver setting | Collection | Default interval | Enabled by |
| --- | --- | --- | --- |
| `receivers.performance` | Native PostgreSQL metrics | `60s` | `metrics.enabled` (on by default) |
| `receivers.health` | Connection counts and database health metrics | `60s` | `metrics.enabled` |
| `receivers.tables` | Table metrics in each selected database | `5m` | `metrics.enabled` |
| `receivers.querySamples` | Native query samples (up to 20 per run) | `60s` | `querySamples.enabled` |
| `receivers.activitySnapshots` | Session snapshots from `pg_stat_activity` | `10s` | `activitySnapshots.enabled` |
| `receivers.topQueries` | Up to 200 top queries per run | `60s` | `topQueries.enabled` |
| `receivers.queryPlans` | Estimated plans of the 10 statements with the most total execution time in each selected database | `5m` | `queryPlans.enabled` |
| `receivers.runningQueryPlans` | Estimated plans of up to 10 running statements in each selected database | `15s` | `queryPlans.enabled` |
| `receivers.details` | Instance settings snapshot | `5m` | `catalog.enabled` |
| `receivers.schema` | Schema snapshot in each selected database | `5m` | `catalog.enabled` |

- Each receiver accepts `collectionInterval`, `initialDelay`, and `timeout`. The
  [receivers example](examples/db-monitoring-receivers/values.yaml) sets all of them
  for every PostgreSQL receiver.
- The target's `collectionInterval` overrides the defaults for performance, health,
  tables, and native query samples. Per-receiver settings take precedence.
- The instance snapshot starts after `30s`. Schema snapshots start after `3m` for
  self-hosted PostgreSQL and `30s` for RDS or Aurora. Catalog events report their
  receiver's collection interval.
- Plans of top statements start after `2m`. Plans of running statements start at the
  first `15s` run that finds an active statement.
- Activity snapshots run independently of native query samples and top queries. They
  include idle sessions whose state changed within the activity collection interval.
  Activity snapshots and native query samples need access to session details, which
  `pg_monitor` provides.

The health receiver reports open client connections, including monitoring connections,
in `db.server.connection.count`, labeled with `database`, `user`, and `state`. Sum the
series with `state="idle"` for the idle total, or all series for the open total on an
instance. For PostgreSQL, `database` is the connected database, and `state` keeps
PostgreSQL values such as `idle in transaction`. The `pg_monitor` role lets the receiver
read session states for all users.

##### Plans

The collector does not run EXPLAIN itself. By default, it calls the `otel.explain_top` and
`otel.explain_running` functions in each selected database (see step 2 of
[Install](#install)) and sends each plan as a `db.server.query_plan` event.

- **Safe by design.** The functions plan as the table owner, so the monitoring role needs
  no access to application tables. They never execute a statement: they run
  `EXPLAIN (GENERIC_PLAN)` without `ANALYZE` in a read-only transaction.
- **What gets planned.** `SELECT`, `TABLE`, `INSERT`, `UPDATE`, `DELETE`, `MERGE`, `WITH`,
  and `VALUES` statements. Text that does not parse, such as `interval $1` or
  `EXTRACT($1 FROM x)`, is repaired before planning. Running statements are planned from
  their normalized text in `pg_stat_statements`, so their plans contain no values.
- **What gets skipped.** A statement whose table is locked for more than `1s`, and the
  statements of the target login and of every role it can switch to with `SET ROLE`.
  Plans carry no user, so `excludeUsers` does not apply to them.
- **Plan content.** Quoted values, for example from a view's conditions, are masked as
  `'?'`. Plans longer than 24 KB are cut. Plans carry no trace link, because
  `pg_stat_statements` keeps only the text of the first execution.
- **Not installed yet.** The collector calls a function only when it exists and the
  target's `username` can run it. Until then, the collector sends no plans, and neither
  the collector nor the database logs errors.

Plan events set `db.plan.source` to `statements` or `activity`. To turn plans off, set
`queryPlans.enabled: false` on the target.

**Other function names.** By default, the collector calls `otel.explain_top` and
`otel.explain_running`. If a DBA installs the functions under other names, set them on
the target:

```yaml
queryPlans:
  enabled: true
  topFunction: dba.plan_top          # Default: otel.explain_top
  runningFunction: dba.plan_running  # Default: otel.explain_running
```

- Each name is `schema.function`, in lowercase letters, digits, and `_`.
- Each function must take one `int` argument, the number of plans, and return
  `(queryid bigint, query text, plan text)`, like the functions in the install script.
  The target's `username` needs `USAGE` on the schema and `EXECUTE` on the functions.
- The install script always creates the `otel` functions. To use other names, change the
  names in a copy of the script, or move the functions with `ALTER FUNCTION ... RENAME TO`
  or `ALTER FUNCTION ... SET SCHEMA` after you install them.

##### AWS RDS and Aurora

**IAM authentication.** Set the database user in `username` and the AWS region in
`auth.aws_iam.region`. Use the RDS endpoint and TLS. Give the collector workload's IAM
identity `rds-db:connect`, and grant the database user `rds_iam`. See the
[AWS IAM database auth extension](https://github.com/open-telemetry/opentelemetry-collector-contrib/blob/v0.165.0/extension/dbauth/awsiamdbauthextension/README.md).

**Resource attributes.** For detected RDS or Aurora targets, the preset defaults
`cloud.provider` to `aws` and `cloud.platform` to `aws_rds`. Supply the database's
`cloud.account.id` through `resourceAttributes`. For `auth.aws_iam` targets with an RDS
endpoint, all of the target's telemetry also gets:

- `cloud.region` from the endpoint;
- `aws.rds.db_instance_identifier` from an instance endpoint, or
  `aws.rds.db_cluster_identifier` from a cluster writer or reader endpoint.

Proxy and custom endpoints give only the region. `resourceAttributes` override these values.

**Catalog identity.** For `auth.aws_iam` targets, the catalog derives these values:

- **Catalog IDs.** Direct RDS and Aurora instance endpoints supply the ID for both
  `db.instance.id` and `db.schema.instance.id`. Other targets, including cluster
  and proxy endpoints, use `instanceId` for both fields.
- **AWS instance ID.** `aws.rds.db_instance_identifier` comes from
  `aurora_db_instance_identifier()` or `rds_tools.db_instance_identifier()`. On
  standard RDS, the lookup needs `rds_tools` 1.2 or later and permission to call
  the function. A direct AWS instance endpoint supplies the fallback ID.
- **AWS engine.** `cx.aws.rds.engine` is `aurora-postgresql` when the database
  exposes an Aurora-only function. If the catalog finds `rds_tools` and no
  Aurora function, it uses `postgres`.
- **Region.** `cloud.region` comes from Aurora replication data when it gives one
  region for the connected instance. A regional AWS endpoint supplies the fallback.

The catalog uses the same discovered region on `db.instance` and `db.schema`, and
reports the discovered AWS instance ID and engine on `db.instance`. Inventory uses the
region, AWS account, and catalog ID to link the records. Put fallback values in the
target's `resourceAttributes`, for example when `host` is a custom DNS name instead of
an RDS endpoint:

```yaml
# Settings on a PostgreSQL target
username: otel
auth:
  aws_iam:
    region: us-east-1
resourceAttributes:
  cloud.account.id: "123456789012"
  cx.aws.rds.engine: postgres
  cloud.region: us-east-1
```

**RDS logs.** Configure the separate CloudWatch integration to send RDS logs,
including `auto_explain` output. The DB monitoring preset no longer reads CloudWatch
logs or extracts plans from them. Verify the separate integration's handling of
`auto_explain` for your requirements. SQL-based estimated plans remain available.

##### Filtering users and databases

- **Users.** By default, the preset filters out query events and activity snapshots
  for the target login, `otel`, `rdsadmin`, and `otel_catalog`. Set
  `excludeUsers` to replace the list, or `excludeUsers: []` to turn user filtering off.
  The filter runs after collection, so those users can still count toward the receiver's
  query limits.
- **Databases.** Set `excludeDatabases` to exclude logical databases from native metrics,
  top queries, native samples, and per-database table and schema receivers. The default
  excludes `rdsadmin` for targets with an RDS endpoint, IAM database auth, or
  `cloud.platform: aws_rds`. Set `excludeDatabases: []` to clear it.

##### Catalog

Catalog collection opens a direct connection to each selected database. It does not
need `dblink`. It emits one `db.instance` entity per target and one `db.schema` entity
per database. Schema entity IDs include both the instance ID and `db.namespace`.
Each schema snapshot contains at most 300 tables or views and reports truncation.
Schemas from different databases remain separate, even when their definitions match.

##### Exporters and events

- Metrics use the exporters from `config.service.pipelines.metrics`. Query events use
  the exporters from `config.service.pipelines.logs`. Keep those base pipelines
  configured for the features you enable, even when OTLP is disabled. After the DB
  pipelines inherit their exporters, the chart removes pipelines without receivers or
  exporters. This keeps the DB pipelines and any collector self metrics without an
  unused OTLP receiver.
- Activity records carry the resource attribute `cx.source.integration.type: db-activity`.
  Query samples, top queries, and SQL-based estimated plans carry
  `cx.source.integration.type: db-statements`. They share the configured log exporters
  and their queues. The catalog pipeline does not set or remove this attribute, so
  any existing value is preserved. Catalog events use application `resource`, subsystem
  `catalog`, and the metadata ingress header for Coralogix.
  Other configured exporters receive catalog events as logs.
- Query events use `event.name` and `postgresql.queryid`. Plan events carry the plan in
  `postgresql.query_plan`, with `db.plan.source`, `db.namespace`, and `db.query.text`.
  Top query events carry no plan. Sample events with SQLCommenter trace context include
  `trace.id` and `span.id`. Plan events have no trace link.

##### Overrides

Use `config` to override a generated receiver or pipeline. For example, the metrics
receiver for target `orders` is `postgresql/db_monitoring_postgresql_orders_metrics`.
The [receivers example](examples/db-monitoring-receivers/values.yaml) changes metric,
query sample, and top query options of the native receivers this way.

If you enable Fleet Management with Supervisor, set
`presets.fleetManagement.supervisor.minimalCollectorConfig: false` to keep the DB preset
in the generated configuration. Minimal mode replaces all collection presets.

To check this preset, run `python3 -m unittest discover -s tests -v` with Helm and PyYAML
installed. Set `OTELCOL_BINARY` to the collector version in `Chart.yaml` to validate all three modes.
Set `DB_MONITORING_TEST_DSN` to a scratch PostgreSQL database to run the SQL checks.
That test creates and removes a uniquely named schema. Its database role needs
`CREATE`, `pg_monitor`, and access to `pg_ls_waldir()`.

### Configuration for Resource Detection

The resource detection preset can add infrastructure metadata such as the host ID and cloud provider attributes to your telemetry. To enable it, set `presets.resourceDetection.enabled` to `true`.

You can control which detectors are enabled by configuring the `presets.resourceDetection.detectors` block. The `env` list defaults to the chart's built-in environment detectors, while the optional `cloud` list lets you restrict cloud detectors to the platforms you run on. When `cloud` is omitted or left empty, the chart falls back to its default detector list for the selected distribution. The example below demonstrates narrowing the environment detectors to only the `env` detector and limiting cloud detection to GCP and Azure.

Here is an example `values.yaml`:

```yaml
presets:
  resourceDetection:
    enabled: true
    detectors:
      env:
        - env
      cloud:
        - gcp
        - azure
```

### Cloud Provider Configuration

The `provider` field allows you to explicitly specify your cloud provider. When set, the chart uses only the detectors relevant to that provider instead of trying all cloud providers.

```yaml
provider: aws  # Options: aws, gcp, azure, on-prem, "" (auto-infer from distribution)
distribution: eks
```

When `provider` is empty (default), the chart infers the provider from the `distribution` setting:
- `eks`, `eks/fargate` → `aws`
- `gke`, `gke/autopilot` → `gcp`
- `aks` → `azure`
- Empty distribution → backward compatibility (tries all cloud providers)

#### AWS EKS and IMDS Access

On AWS EKS clusters, the EC2 Instance Metadata Service (IMDS) is used to detect cloud attributes like `cloud.region`, `cloud.account.id`, and `host.id`. Per [AWS EKS Best Practices](https://docs.aws.amazon.com/eks/latest/best-practices/identity-and-access-management.html#_identities_and_credentials_for_eks_pods_recommendations), `HttpPutResponseHopLimit = 1` is the recommended default to prevent pods from inheriting EC2 instance profile permissions.

When `provider: aws` is set, the chart automatically handles IMDS restrictions:

- **DaemonSets**: Use `ec2` + `eks` detectors (IMDS accessible via `hostNetwork: true`, which bypasses hop limit)
- **Deployments/StatefulSets**: Use `env` detector only with `cloud.provider` and `cloud.platform` injected via environment variables (works without IMDS access)

This default behavior is secure and compatible with `HttpPutResponseHopLimit = 1`.

### Configuration for Kubernetes Container Logs

The collector can be used to collect logs sent to standard output by Kubernetes containers.
This feature is disabled by default. It has the following requirements:

- It needs agent collector to be deployed.
- It requires the [Filelog receiver](https://opentelemetry.io/docs/kubernetes/collector/components/#filelog-receiver) to be included in the collector, such as [contrib](https://github.com/open-telemetry/opentelemetry-collector-releases/tree/main/distributions/otelcol-contrib) version of the collector image.

To enable this feature, set the  `presets.logsCollection.enabled` property to `true`.
Here is an example `values.yaml`:

```yaml
mode: daemonset

presets:
  logsCollection:
    enabled: true
    includeCollectorLogs: true
```

The way this feature works is it adds a `filelog` receiver on the `logs` pipeline. This receiver is preconfigured
to read the files where Kubernetes container runtime writes all containers' console output to.

#### :warning: Warning: Risk of looping the exported logs back into the receiver, causing "log explosion"

The container logs pipeline uses the `debug` exporter by default.
Paired with the default `filelog` receiver that receives all containers' console output,
it is easy to accidentally feed the exported logs back into the receiver.

Also note that using the `--verbosity=detailed` option for the `debug` exporter causes it to output
multiple lines per single received log, which when looped, would amplify the logs exponentially.

To prevent the looping, the default configuration of the receiver excludes logs from the collector's containers.

If you want to include the collector's logs, make sure to replace the `debug` exporter
with an exporter that does not send logs to collector's standard output.

Here's an example `values.yaml` file that replaces the default `debug` exporter on the `logs` pipeline
with an `otlphttp` exporter that sends the container logs to `https://example.com:55681` endpoint.
It also clears the `filelog` receiver's `exclude` property, for collector logs to be included in the pipeline.

```yaml
mode: daemonset

presets:
  logsCollection:
    enabled: true
    includeCollectorLogs: true

config:
  exporters:
    otlphttp:
      endpoint: https://example.com:55681
  service:
    pipelines:
      logs:
        exporters:
          - otlphttp
```

#### PostgreSQL server logs

Enable the PostgreSQL option on the Collector DaemonSet that reads Kubernetes container logs.
Both branches use the configured logs exporters. The PostgreSQL branch sets
the `cx.source.integration.type` resource attribute to `db-logs`.

```yaml
mode: daemonset
presets:
  logsCollection:
    enabled: true
    postgresql:
      enabled: true
  kubernetesAttributes:
    enabled: true
  metadata:
    enabled: true
    clusterName: production
```

Configure PostgreSQL to write to container stderr with the supported prefix. If PostgreSQL
currently collects its logs in files, changing `logging_collector` requires a database restart.

```ini
logging_collector = off
log_destination = 'stderr'
log_line_prefix = '%m [%p] %e %q%u@%d %h %Q '
compute_query_id = on
```

`%h` adds the client host or IP address to the prefix. Set
`log_connections = on` to log successful connections. On PostgreSQL 18 and later,
use `log_connections = 'authorization'` to log only successful authorizations
among connection events.

Add the annotation to the PostgreSQL workload's pod template.

```yaml
spec:
  template:
    metadata:
      annotations:
        coralogix.com/db-monitoring: postgresql
```

The annotation routes stderr from all containers in the pod, including sidecars.
The built-in multiline rule matches containers named `postgres`. For a different
container name or first-line pattern, add a scoped rule under
`presets.logsCollection.multilineConfigs`. For example, a container named `db`
with the supported PostgreSQL prefix uses this rule.

```yaml
presets:
  logsCollection:
    multilineConfigs:
      - namespaceName:
          value: databases
        containerName:
          value: db
        stream: stderr
        firstEntryRegex: '^\d{4}-\d{2}-\d{2} .* \[\d+\] '
```

The receiver applies multiline rules before Kubernetes annotation enrichment.
The processing pipeline preserves the recombined message body and parses
severity, SQLSTATE and query ID when the prefix matches. It adds
`cx.db.instance.id` in the form `<cluster>/<namespace>/<workload>` when the cluster
name is available, where the workload is the pod's StatefulSet, Deployment, or
DaemonSet. Use
`instanceId.kubernetes` on the corresponding database monitoring target to get
the same value. A pod without one of these owners, such as a pod an operator
creates directly, gets no `cx.db.instance.id`.

Use the existing **maxRecombineLogSize** and **maxBatchSize** values under
**presets.logsCollection** to control how much data the Collector recombines in
one record. Coralogix EU2 returned large plans truncated to 32,000 bytes in the
end-to-end test, even though the Collector sent the full plans.

### Configuration for ECS container attributes

The `ecsAttributesContainerLogs` preset adds `ecsattributes/container-logs` to logs, traces,
and profiles pipelines when those pipelines exist. This behavior is unchanged from previous releases.

You can also enable profiles `service.name` fallback mapping from ECS resource attributes:

- `aws.ecs.task.definition.family`
- `aws.ecs.container.name`

This mapping only applies to the existing `profiles` pipeline and does not create a new pipeline.

```yaml
presets:
  ecsAttributesContainerLogs:
    enabled: true
    profilesServiceName:
      enabled: true
```

### Configuration for Journald Logs

The collector can read logs directly from the systemd journal by enabling the
`journaldReceiver` preset. When enabled, the chart mounts the host's journal
directory (default `/run/log/journal`) into the collector pod and adds the
`journald` receiver to the logs pipeline.

This feature is disabled by default and requires Linux nodes with access to the
systemd journal. For clusters where hostPath volumes are restricted (such as
managed serverless offerings), ensure the required permissions are granted
before enabling the preset.

Optional fields allow further filtering:

- `directory`: Override the journal directory to mount and read from.
- `units`: Limit collection to specific systemd units.
- `matches`: Provide additional journald matchers for fine-grained selection.

Here is an example `values.yaml`:

```yaml
mode: daemonset

presets:
  journaldReceiver:
    enabled: true
    directory: /run/log/journal
    units:
      - ssh
      - kubelet
      - docker
    matches:
      - _SYSTEMD_UNIT: kubelet.service
      - _SYSTEMD_UNIT: ssh.service
        _UID: "1000"
```

### Configuration for macOS System Logs

The collector can tail the macOS system log file by enabling the
`macosSystemLogs` preset. When enabled, the chart adds a dedicated
`filelog/macos-system-log` receiver to the logs pipeline. The receiver reads
from `/var/log/system.log` by default and normalizes each entry into the log
body using a macOS-specific `regex_parser` (with `[\s\S]*` message capture) so
multiline stack-trace continuations grouped by `filelog` multiline stay intact.
Timestamps are parsed with `location: Local` so they match the local macOS
timezone.

This preset is disabled by default and is intended for standalone macOS nodes
where the collector already has local access to `/var/log/system.log`. The
chart does not add hostPath mounts for Kubernetes workloads; clusters that need
this data should mount the log file themselves and expose it through
`extraVolumes` and `extraVolumeMounts` or a custom preset.

Here is an example `values.yaml`:

```yaml
presets:
  macosSystemLogs:
    enabled: true
    includePaths:
      - /var/log/system.log
```

### Configuration for Kubernetes Attributes Processor

The collector can be configured to add Kubernetes metadata, such as pod name and namespace name, as resource attributes to incoming logs, metrics and traces.

This feature is disabled by default. It has the following requirements:

- It requires the [Kubernetes Attributes processor](https://opentelemetry.io/docs/kubernetes/collector/components/#kubernetes-attributes-processor) to be included in the collector, such as [contrib](https://github.com/open-telemetry/opentelemetry-collector-releases/tree/main/distributions/otelcol-contrib) version of the collector image.

To enable this feature, set the  `presets.kubernetesAttributes.enabled` property to `true`.
Here is an example `values.yaml`:

```yaml
mode: daemonset
presets:
  kubernetesAttributes:
    enabled: true
    # You can also configure the preset to add all of the associated pod's labels and annotations to you telemetry.
    # The label/annotation name will become the resource attribute's key.
    extractAllPodLabels: true
    extractAllPodAnnotations: true
    podUid:
      enabled: true
    podStartTime:
      enabled: true
    # When enabled adds a node_from_env_var filter and sets the K8S_NODE_NAME
    # environment variable automatically when required.
    nodeFilter:
      enabled: true
```

### Configuration for Retrieving Kubelet Metrics

The collector can be configured to collect node, pod, and container metrics from the API server on a kubelet.

This feature is disabled by default. It has the following requirements:

- It requires the [Kubeletstats receiver](https://opentelemetry.io/docs/kubernetes/collector/components/#kubeletstats-receiver) to be included in the collector, such as [contrib](https://github.com/open-telemetry/opentelemetry-collector-releases/tree/main/distributions/otelcol-contrib) version of the collector image.

To enable this feature, set the  `presets.kubeletMetrics.enabled` property to `true`.
Here is an example `values.yaml`:

```yaml
mode: daemonset
presets:
  kubeletMetrics:
    enabled: true
```

### Configuration for Retrieving Kubelet Prometheus Metrics

The collector can be configured to scrape the kubelet's own Prometheus endpoint (`/metrics`) on the local node. This covers kubelet health metrics such as running pods and containers, PLEG and runtime operation latencies, evictions, certificate TTLs, and volume stats. It complements `kubeletMetrics` (`/stats/summary`) and `kubernetesExtraMetrics` (`/metrics/cadvisor`).

This feature is disabled by default. By default only a curated set of kubelet health metrics is kept; set `scrapeAll: true` to keep every metric the kubelet exposes. Kubelet labels are mapped to OpenTelemetry semantic conventions (for example `namespace` → `k8s.namespace.name`, `pod` → `k8s.pod.name`, `persistentvolumeclaim` → `k8s.persistentvolumeclaim.name`). Set `semconv: false` to keep the raw Prometheus label names. `k8s.node.name` is always added to the resource.

```yaml
mode: daemonset
presets:
  kubeletPrometheusMetrics:
    enabled: true
    scrapeAll: false
    semconv: true
```

### Configuration for Retrieving Control Plane Metrics

The collector can scrape the self-managed Kubernetes control plane: kube-controller-manager, kube-scheduler, kube-proxy, DNS (CoreDNS, and optionally the NodeLocal DNSCache addon) and etcd. It complements `kubernetesApiServerMetrics`: apiserver coverage lives in `kubernetesApiServerMetrics`, so it is deliberately not scraped twice.

This feature is disabled by default and has hard requirements, checked when the chart renders:

- `mode: daemonset`. Targets are node-local: each agent scrapes only the control plane pods running on its own node.
- `hostNetwork: true` (for the loopback components: controllerManager, scheduler, proxy, etcd). kubeadm binds the controller-manager, scheduler, kube-proxy and etcd metrics endpoints to `127.0.0.1`, so the agent scrapes `127.0.0.1:<port>` from the host network namespace.
- A toleration for the control-plane taint, so an agent runs on the control-plane nodes. The preset does not add it, see `examples/daemonset-control-plane-metrics`.

Enabling the preset activates controller-manager, scheduler, kube-proxy and DNS. etcd is opt-in (`etcd.enabled: true`), and NodeLocal DNSCache is opt-in too (`dns.nodeLocal.enabled: true`). Each component accepts `enabled`; etcd also takes `port`/`skipVerify`/`secret`; dns takes `nodeLocal.enabled`. The preset ships every metric a component exposes (no filtering; expect a few hundred series per enabled component per node). Control-plane labels are mapped to OpenTelemetry semantic conventions (for example `namespace` → `k8s.namespace.name`, `pod` → `k8s.pod.name`, `node` → `k8s.node.name`), matching the `kubeletPrometheusMetrics` preset; set `semconv: false` to keep the raw Prometheus label names. By default etcd is scraped over plain http on `127.0.0.1:2381` (loopback-only on kubeadm, no Secret needed); set `etcd.secret` to the name of an existing Secret (plus the key names of the client certificate, key and CA inside it) to scrape `:2379` over mTLS. **Warning:** on kubeadm the commonly suggested `healthcheck-client` certificate is cluster-admin equivalent (etcd has no RBAC, so it can read and write every Secret); prefer the plain-http listener, or use a least-privilege client certificate.

Targets, ports and pod label rules are not configurable through values. To change them (for example kube-proxy pods without the `k8s-app` label, which some kops configurations use, or etcd-manager on kops), deep-merge your own entry for the same receiver (such as `prometheus/proxy`) into `config.receivers["receiver_creator/control_plane"].receivers`. CoreDNS is also scraped by `prometheusAnnotationDiscovery` when service rules are enabled, because the kubeadm kube-dns Service carries `prometheus.io/scrape`: disable `dns` here in that case (see the note in `values.yaml`).

controller-manager and scheduler are scraped over https with the ServiceAccount token, which the chart's ClusterRole authorizes through `nonResourceURLs: ["/metrics"]`. If a component shows no data, the failure mode tells where to look: connection refused means the component is not on loopback or `hostNetwork` is off, a TLS failure means the scheme or certificate is wrong, 401 means the token was not accepted, 403 means the RBAC grant is missing. On managed control planes (EKS, GKE, AKS) controller-manager, scheduler and etcd are hidden: no pod matches and they stay silent (the chart prints a warning in NOTES), while kube-proxy and DNS work. k3s and RKE2 embed the control plane and are not supported. On OpenShift this preset finds nothing (no kube-system kube-proxy/CoreDNS; controller-manager, scheduler and etcd metrics require operator-reserved TLS client certificates); API server coverage is `kubernetesApiServerMetrics`, and hostNetwork DaemonSets need the `hostnetwork` SCC. The support matrix is documented in `values.yaml`.

```yaml
mode: daemonset
hostNetwork: true
tolerations:
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
presets:
  k8sControlPlaneMetrics:
    enabled: true
```

### Configuration for Kubernetes Cluster Metrics

The collector can be configured to collects cluster-level metrics from the Kubernetes API server. A single instance of this receiver can be used to monitor a cluster.

This feature is disabled by default. It has the following requirements:

- It requires the [Kubernetes Cluster receiver](https://opentelemetry.io/docs/kubernetes/collector/components/#kubernetes-cluster-receiver) to be included in the collector, such as [contrib](https://github.com/open-telemetry/opentelemetry-collector-releases/tree/main/distributions/otelcol-contrib) version of the collector image.
- It requires statefulset or deployment mode with a single replica.

To enable this feature, set the  `presets.clusterMetrics.enabled` property to `true`.

Here is an example `values.yaml`:

```yaml
mode: deployment
replicaCount: 1
presets:
  clusterMetrics:
    enabled: true
    # Optional custom metrics for Kubernetes dashboard compatibility
    customMetrics:
      enabled: true
    # Optional container status reasons (nine series per container)
    containerStatusReason:
      enabled: true
    # collectionInterval: 30s
```

The `containerStatusReason` option is disabled by default. When enabled, the `k8s_cluster` receiver emits `k8s.container.status.reason` for the supported container status reasons. It emits one series per supported reason for each container (nine series per container), so enable it with the resulting metric cardinality in mind.

### Configuration for Retrieving Kubernetes Events

The collector can be configured to collect Kubernetes events.

This feature is disabled by default. It has the following requirements:

- It requires [Kubernetes Objects receiver](https://opentelemetry.io/docs/kubernetes/collector/components/#kubernetes-objects-receiver) to be included in the collector, such as [contrib](https://github.com/open-telemetry/opentelemetry-collector-releases/tree/main/distributions/otelcol-contrib) version of the collector image.

To enable this feature, set the  `presets.kubernetesEvents.enabled` property to `true`.
Here is an example `values.yaml`:

```yaml
mode: deployment
replicaCount: 1
presets:
  kubernetesEvents:
    enabled: true
    # Optional cluster name attribute for events
    clusterName: "production"
```

### Configuration for Host Metrics

The collector can be configured to collect host metrics for Kubernetes nodes.

This feature is disabled by default. It has the following requirements:

- It requires [Host Metrics receiver](https://opentelemetry.io/docs/kubernetes/collector/components/#host-metrics-receiver) to be included in the collector, such as [contrib](https://github.com/open-telemetry/opentelemetry-collector-releases/tree/main/distributions/otelcol-contrib) version of the collector image.

To enable this feature, set the  `presets.hostMetrics.enabled` property to `true`.
Here is an example `values.yaml`:

```yaml
mode: daemonset
presets:
  hostMetrics:
    enabled: true
```

#### Hardened mode

By default, the preset mounts the host root at `/hostfs`. This keeps the existing
chart behavior. To reduce host access on Linux, enable hardened mode:

```yaml
mode: daemonset
presets:
  hostMetrics:
    enabled: true
  hardenedMode:
    enabled: true
```

For a standard Linux Kubernetes deployment, hardened mode mounts only the host
paths used by the configured scrapers: `/dev`, `/proc`, `/run/udev/data`, and
`/sys`. It does not mount the host root or the host `/etc` directory.

In this mode the filesystem scraper is disabled by default. The `/hostfs`
directory is not host-backed anymore. Only its children, like `/hostfs/proc`
and so on are mounts. The filesystem scraper would end up getting container overlay
filesystem information when trying to inspect `/hostfs` instead of the host filesystem.

To collect a host filesystem, mount it at the same path below `/hostfs` and enable
the filesystem scraper. For example, to collect `/data`:

```yaml
mode: daemonset

presets:
  hostMetrics:
    enabled: true
  hardenedMode:
    enabled: true

extraVolumes:
  - name: host-data
    hostPath:
      path: /data

extraVolumeMounts:
  - name: host-data
    mountPath: /hostfs/data
    readOnly: true

config:
  receivers:
    host_metrics:
      scrapers:
        filesystem:
          include_mount_points:
            match_type: strict
            mount_points:
              - /data
```

The value under `extraVolumeMounts.mountPath` must be `/hostfs` followed by the
host mount point. Add each extra host filesystem to both the volume configuration
and `include_mount_points`.

By default, the preset includes the `cpu` and `state` attributes on `system.cpu.time` and
`system.cpu.utilization`. This preserves one metric series per logical CPU. To use the
Collector v0.157.0 and later default that aggregates metrics across logical CPUs, configure:

```yaml
presets:
  hostMetrics:
    enabled: true
    cpuAttributes:
      - state
```

### Configuration for Prometheus Multi-Target Scraping

The Prometheus multi-target preset lets the collector scrape metrics from a list of arbitrary endpoints using a single
`prometheus` receiver instance. Each target is scraped at the same interval and is automatically annotated with
`cx.application.name` and `cx.subsystem.name` labels derived from the provided target metadata.

To enable this feature, set the `presets.prometheusMulti.enabled` property to `true` and provide at least one target in
`presets.prometheusMulti.targets`.

Here is an example `values.yaml`:

```yaml
presets:
  prometheusMulti:
    enabled: true
    scrapeInterval: 15s
    targets:
      - name: mysql
        applicationName: mysql
        subsystemName: mysql
        port: 9101
      - name: backend
        port: 9102
        extraLabels:
          env: prod
```

When rendered for a release named `demo`, this configuration produces Prometheus jobs similar to the following:

```yaml
receivers:
  prometheus/multi:
    config:
      scrape_configs:
        - job_name: mysql
          scrape_interval: 15s
          static_configs:
            - targets: ["127.0.0.1:9101"]
              labels:
                cx.application.name: mysql
                cx.subsystem.name: mysql
        - job_name: backend
          scrape_interval: 15s
          static_configs:
            - targets: ["127.0.0.1:9102"]
              labels:
                env: prod
```

### Configuration for Multiple Filelog Receivers

The `filelogMulti` preset wires additional filelog receivers into the logs pipeline. Each receiver watches its own set of files and automatically annotates collected log records with `cx.application.name` and `cx.subsystem.name` resource attributes. Static values can be supplied through `applicationName` and `subsystemName`, while the `applicationNameAttribute` and `subsystemNameAttribute` options copy resource attributes after any `extraOperators` run (for example, once JSON parsing has promoted values into the resource scope). Receivers may also fine-tune ingestion with `forceFlushPeriod`, `startAt`, and an optional `multiline` block that mirrors the ECS logs preset behavior.

Enable the preset and define at least one receiver:

```yaml
presets:
  filelogMulti:
    enabled: true
    receivers:
      - name: backend-logs
        include:
          - /var/log/messages
        multiline:
          lineStartPattern: "^\\{"
          omitPattern: true
        applicationName: backend
        subsystemName: payments
        extraOperators:
          - type: json_parser
            parse_from: body
        applicationNameAttribute: service.namespace
        subsystemNameAttribute: service.name
```

This configuration renders the following collector snippet:

```yaml
receivers:
  filelog/backend-logs:
    include:
      - /var/log/messages
    multiline:
      line_start_pattern: "^\\{"
      omit_pattern: true
    operators:
      - type: add
        field: resource["cx.application.name"]
        value: "backend"
      - type: add
        field: resource["cx.subsystem.name"]
        value: "payments"
      - type: json_parser
        parse_from: body
      - type: copy
        from: resource["service.namespace"]
        to: resource["cx.application.name"]
      - type: copy
        from: resource["service.name"]
        to: resource["cx.subsystem.name"]
service:
  pipelines:
    logs:
      receivers:
        - filelog/backend-logs
```

The chart only emits the CX labels when the target explicitly defines the corresponding field or sets it through
`extraLabels`. The scrape host defaults to `127.0.0.1` when the `ip` field is omitted.

### Configuration for ZPages

The collector can expose [zPages](https://opentelemetry.io/docs/collector/monitoring/) for debugging.

This feature is disabled by default.

To enable this feature, set the `presets.zpages.enabled` property to `true`.
Here is an example `values.yaml`:

```yaml
presets:
  zpages:
    enabled: true
```

The HTTP endpoint can be configured via `presets.zpages.endpoint`.

### Configuration for Pprof

The collector can expose [pprof](https://github.com/google/pprof) for profiling.

This feature is disabled by default.

To enable this feature, set the `presets.pprof.enabled` property to `true`.
Here is an example `values.yaml`:

```yaml
presets:
  pprof:
    enabled: true
```

The HTTP endpoint can be configured via `presets.pprof.endpoint`.

### Configuration for the pprof receiver preset

The `presets.pprofReceiver` preset wraps the upstream contrib
[`pprofreceiver`](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/receiver/pprofreceiver)
(alpha) and ingests pprof profiles into the profiles pipeline. Three independent
modes can be enabled together:

- `pull` — discover pods annotated with `pprof.coralogix.com/scrape: "true"`
  via `k8s_observer` and scrape their `/debug/pprof/<type>` endpoints. By
  default `nodeLocal: true`, so each daemonset pod scrapes only its
  co-located pods; set `nodeLocal: false` and run as deployment/statefulset
  for cluster-wide discovery.
- `push` — expose an HTTP server accepting `POST /v1/pprof`. When
  `push.service.enabled` is true the port is added to the chart-managed
  Service so the listener is reachable inside the cluster.
- `self` — profile the collector process itself and ship profiles through
  the profiles pipeline.

Requires `presets.profilesCollection.enabled: true`, which sets up the
profiles pipeline, `k8sattributes/profiles` enrichment, and the
`service.name` fallback chain.

```yaml
mode: daemonset
presets:
  profilesCollection:
    enabled: true
  coralogixExporter:
    enabled: true
    pipelines: ["all"]
  pprofReceiver:
    pull:
      enabled: true
      defaultProfileTypes:
        - type: profile
          seconds: 30
        - type: heap
    push:
      enabled: true
    self:
      enabled: true
```

Pods opt in to scraping with annotations (all but `scrape` are optional and
fall back to the preset defaults):

```yaml
metadata:
  annotations:
    pprof.coralogix.com/scrape: "true"
    pprof.coralogix.com/port: "6060"
    pprof.coralogix.com/path: "/debug/pprof"
    pprof.coralogix.com/types: "heap,profile,goroutine"
    pprof.coralogix.com/profile-seconds: "10"
```

The `annotationPrefix` value rewrites every annotation key consistently, so
existing schemes like `pyroscope.io/*` or `parca.dev/*` can be reused
without re-annotating workloads.

### Configuration for eBPF profiler preset

Set `presets.ebpfProfiler.enabled` to `true` to use the eBPF profiler distribution.
Use the `otlpExporter` preset to forward profiles to a node-local agent at
`${env:K8S_NODE_IP}:4317`. This keeps Kubernetes attribute enrichment and profile
`service.name` mapping in the standard agent collector, where components such as
`k8sattributes` and `transform` are available, instead of rendering that logic in
the eBPF profiler distribution.

You can optionally set `presets.ebpfProfiler.samplesPerSecond` to render
`receivers.profiling.samples_per_second` in the generated collector config. When
`presets.ebpfProfiler.samplesPerSecond` is not set, the chart omits
`samples_per_second` so the receiver keeps its upstream default.

```yaml
presets:
  ebpfProfiler:
    enabled: true
    samplesPerSecond: 77
  otlpExporter:
    enabled: true
    endpoint: ${env:K8S_NODE_IP}:4317
    pipelines: ["profiles"]
    tls:
      insecure: true
```

Configure the receiving agent with a profiles pipeline, Kubernetes profile
enrichment, and the OTLP receiver:

```yaml
mode: daemonset

presets:
  profilesCollection:
    enabled: true
  otlpReceiver:
    enabled: true
```

Configure the receiving agent with a profiles pipeline, Kubernetes profile
enrichment, and the OTLP receiver:

```yaml
mode: daemonset

presets:
  profilesCollection:
    enabled: true
  otlpReceiver:
    enabled: true
```

### Configuration for the profiles annotation filter preset

The `presets.profilesAnnotationFilter` preset selects which workloads are
profiled, based on the Kubernetes Pod annotations extracted onto each
profile. Two modes:

- `include` (default) — only Pods carrying **every** configured annotation
  are profiled (opt-in). With the default annotations, a Pod must carry
  `profiling.coralogix.com/enabled: "true"` to be profiled.
- `exclude` — Pods carrying **any** of the annotations are dropped
  (opt-out). With the default annotations, a Pod carrying
  `profiling.coralogix.com/enabled: "false"` is not profiled; everything
  else passes.

Every condition is scoped to the eBPF profiler's instrumentation scope
(`go.opentelemetry.io/ebpf-profiler` by default, configurable via
`scopeName`), so profiles from SDK profilers on the same pipeline are never
filtered. A Pod missing the annotation never matches: in `include` mode its
profiles are dropped (only annotated Pods are profiled), and in `exclude`
mode its profiles are kept (only annotated-`false` Pods are dropped).

Requires `presets.profilesCollection.enabled: true` and
`presets.profilesK8sAttributes.enabled: true` (both enforced with a render
error). The filter is appended last on the profiles pipeline, after
Kubernetes enrichment.

```yaml
mode: daemonset
presets:
  profilesCollection:
    enabled: true
  profilesK8sAttributes:
    enabled: true
  profilesAnnotationFilter:
    enabled: true
    mode: include
    annotations:
      profiling.coralogix.com/enabled: "true"
  coralogixExporter:
    enabled: true
    pipelines: ["profiles"]
    domain: <your-domain>.coralogix.com
```

### Configuration for standalone distribution

The standalone distribution is intended for Linux hosts where the collector runs without
an orchestrator-provided pod IP or `/hostfs` mount. Set the `distribution` value to
`"standalone"` to enable the following behaviours:

- Prometheus receivers bind to `0.0.0.0` instead of a pod IP so that they accept
  connections on any interface.
- Host metrics scrape the real root filesystem at `/` rather than the Kubernetes
  `/hostfs` mount.

Here is an example `values.yaml`:

```yaml
distribution: "standalone"
```

### Configuration for macOS distribution

Set the `distribution` value to `"macos"` when running the collector directly on macOS.
This mode mirrors the non-Kubernetes networking behaviour of the ECS distribution and
avoids Linux-only host metrics configuration:

- Collector endpoints bind to `0.0.0.0` so you do not need to provide a pod IP.
- Host metrics avoid setting a `root_path`, preventing the Linux-only validation error
  from the `hostmetrics` receiver.

Here is an example `values.yaml`:

```yaml
distribution: "macos"
```

### Configuration for GKE autopilot distribution

GKE Autopilot has limited access to host filesystems and host ports, due to this some features of OpenTelemetry Collector doesn't work.
More information about limitations is available in [GKE Autopilot security capabilities document](https://cloud.google.com/kubernetes-engine/docs/concepts/autopilot-security)

To deploy into GKE Autopilot you need to configuration "gke/autopilot" distribution.
Here is an example `values.yaml`:
```yaml
distribution: "gke/autopilot"
```

This setting will:
- disable `/var/lib/docker` mount
- disable allocating host ports.

Note due to limited access, these options will not work:
- `presets.hostMetrics`
- `presets.logsCollection.storeCheckpoints`

### Configuration for EKS Fargate distribution

AWS EKS Fargate is a serverless compute engine for Kubernetes that removes the need to provision and manage EC2 instances. Since Fargate pods run in an isolated environment, some collector features require special configuration.

To deploy into EKS Fargate, set the `distribution` value to `"eks/fargate"`:

```yaml
distribution: "eks/fargate"
```

This setting automatically applies Fargate-specific configurations:

- Adds the node selector `eks.amazonaws.com/compute-type: fargate` to ensure pods run on Fargate
- Disables hostPath volume mounts (not supported in Fargate)
- Configures receiver creator for kubelet stats collection from Fargate nodes
- Adds `eks` detector to resource detection for EKS-specific metadata

#### EKS Fargate Preset Configuration

The `presets.eksFargate` section provides additional configuration options:

```yaml
presets:
  eksFargate:
    # Set to true when deploying a central monitoring collector that collects
    # kubelet stats from all Fargate nodes. Set to false when deploying
    # per-namespace collectors on Fargate.
    monitoringCollector: false
    kubeletStats:
      # Collection interval for kubelet stats metrics
      collectionInterval: "30s"
```

#### Deployment Modes

There are two primary deployment patterns for EKS Fargate:

1. **Per-namespace collector** (`monitoringCollector: false`): Deploy the OpenTelemetry Collector as a StatefulSet in each Fargate namespace where your applications run. This collector will collect your application's telemetry data (traces, metrics, and logs) and also gather kubelet stats metrics from its own Fargate node. This is the recommended approach when you want to deploy the collector alongside your applications in Fargate.

2. **Centralized monitoring collector** (`monitoringCollector: true`): Deploy a dedicated OpenTelemetry Collector as a Deployment that acts as a centralized infrastructure monitoring component. This collector automatically discovers all Fargate nodes in the cluster and collects kubelet stats metrics from each of them. It uses the receiver creator to dynamically discover kubelet endpoints and filters metrics to only collect from Fargate nodes. This pattern is useful when you want to monitor the infrastructure separately from application telemetry, or when you want a single collector to gather node-level metrics across all Fargate pods in the cluster.

#### Required Environment Variables

When using EKS Fargate, you must configure the `K8S_NODE_NAME` environment variable:

```yaml
extraEnvs:
  - name: K8S_NODE_NAME
    valueFrom:
      fieldRef:
        fieldPath: spec.nodeName
```

This variable is used by the resource detection processor to identify the node and by the receiver creator to collect kubelet stats.

#### Examples

See the following example configurations:

- [EKS Fargate per-namespace collector](examples/eks-fargate)
- [EKS Fargate centralized monitoring collector](examples/eks-fargate-monitoring)

Note: Due to Fargate limitations, these options will not work:
- `presets.hostMetrics`
- `presets.logsCollection` (container log collection via hostPath mounts)

### Configuration for Fleet Management

When the the Supervisor preset is enabled (`presets.fleetManagement.supervisor.enabled` is `true`), by default
the chart will deploy a minimal Collector configuration that connects to the Coralogix Fleet Manager. This
configuration will not include any other enabled preset, processors, exporters, etc.

To override this behavior and retain the Collector configuration according to the enabled presets, set the
`presets.fleetManagement.supervisor.minimalCollectorConfig` to `false`.

The Supervisor enables raw configuration reporting for both minimal and full Collector configurations.

When supervisor mode is enabled, `command.extraArgs` is passed to the managed Collector via the supervisor
configuration's `agent.args` field instead of being appended to the `opampsupervisor` container command.

Supervisor-managed Collectors accept Fleet Management restart commands by default. For a direct Collector-to-Fleet-Management connection, restart commands remain disabled unless explicitly enabled:

```yaml
presets:
  fleetManagement:
    acceptsRestartCommand: true
```

The Supervisor has both the `AcceptsPackages` and `ReportsPackageStatuses` OpAMP capabilities enabled
by default. This allows Collector upgrades to be triggered remotely via the Fleet Management.
To disable both capabilities, set:

```yaml
presets:
  fleetManagement:
    supervisor:
      collectorUpgrades: false
```

#### Initial fallback configuration

Whenever a new Collector starts and it cannot reach the Fleet Manager to receive remote configuration, the Supervisor can optionally provide an initial fallback configuration to the Collector to ensure that it has a valid configuration to start from. When connection to the Fleet Manager is restored, this configuration will be dropped in favor of the remote configuration received from the Fleet Manager, even if such remote configuration is empty.

To enable this behavior, set `presets.fleetManagement.supervisor.initialFallbackConfigs` to valid Collector configuration paths. By default, few different configuration providers are enabled for files, environment variables, and multiple object storage vendors. Here's a few examples on how to configure them:

- Files: can be used with an explicit `file:` prefix (i.e. `file:/etc/otel/configs:prod.yaml`) or with the path directly (i.e. `/etc/otel/configs.prod.yaml` or `./config.prod.yaml`).
- Environment variables: can be used with an explicit `env:` prefix (i.e. `env:CONFIG_PATH`).
- S3: can be used with an explicit `s3://` prefix (i.e. `s3://my-bucket/configs/prod.yaml`). It uses the same environment variables as the AWS CLI to authenticate and access the bucket.
- Objstore: a special provider created by Coralogix based on the Thanos Objstore. It offers access to many different object storage providers. It can be used with the explicit `objstore:` prefix (i.e. `objstore:my-config`). It accepts a `type` query parameter to specify the underlying object storage provider (i.e. `objstore:my-config?type=GCS`). Further configuration can be provided through a ConfigMap, as described in the next section.

#### Objstore provider configuration

The Collector Objstore confmap provider can read object-store settings from a mounted Thanos Objstore configuration file. This file is not created by default. To create it, enable `presets.fleetManagement.supervisor.objstoreConfig`; the chart writes the ConfigMap, mounts it into the Collector container, and sets `OBJSTORE_CONFIG_PATH` to the mounted file path.

```yaml
presets:
  fleetManagement:
    enabled: true
    supervisor:
      enabled: true
      objstoreConfig:
        enabled: true
        config:
          type: GCS
          config:
            bucket: my-bucket
```

For a full reference of the Thanos Objstore configuration that can be customized in the `presets.fleetManagement.supervisor.objstoreConfig.config` key, please refer to the [Thanos Objstore supported providers documentation](https://github.com/thanos-io/objstore#supported-providers-clients).

### Configuration for Coralogix exporter keepalive

The chart can pass shared gRPC keepalive settings to the Coralogix exporter by setting
`presets.coralogixExporter.keepalive`. Keepalive is enabled by default with the chart's standard
values, and you can override any of those fields explicitly. Set `keepalive.enabled: false` to
force the block to stay disabled.

```yaml
presets:
  coralogixExporter:
    enabled: true
```

The default values rendered are:

```yaml
time: 30s
timeout: 10s
permit_without_stream: false
```

You can still override individual fields, for example:

```yaml
presets:
  coralogixExporter:
    enabled: true
    keepalive:
      time: 30s
      timeout: 10s
      permit_without_stream: false
```

## CRDs

At this time, Prometheus CRDs are supported but other CRDs are not.

### Other configuration options

The [values.yaml](./values.yaml) file contains information about all other configuration
options for this chart.

For more examples see [Examples](examples).
