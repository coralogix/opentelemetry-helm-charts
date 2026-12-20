"""Run with python3 -m unittest discover -s tests (requires Helm and PyYAML)."""

import copy
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
import unittest
import uuid

import yaml


CHART = Path(__file__).resolve().parents[1]
PREFIX = "db_monitoring_postgresql_"
TRACE_ID = "4bf92f3577b34da6a3ce929d0e0e4736"
SPAN_ID = "00f067aa0ba902b7"
TRACEPARENT = f"00-{TRACE_ID}-{SPAN_ID}-01"


def render(values):
    result = subprocess.run(
        ["helm", "template", "test", str(CHART), "-f", "-"],
        input=yaml.safe_dump(values), text=True, capture_output=True,
    )
    if result.returncode:
        raise ValueError(result.stderr)
    for document in yaml.safe_load_all(result.stdout):
        if document and document["kind"] == "ConfigMap" and "relay" in document.get("data", {}):
            return yaml.safe_load(document["data"]["relay"])
    raise AssertionError("No collector config found")


def flow(config, name):
    """A target pipeline as its data sees it: its processors, then those of the shared pipeline it forwards to."""
    pipelines = config["service"]["pipelines"]
    pipeline = copy.deepcopy(pipelines[name])
    signal = name.split("/")[0]
    exporters = []
    for exporter in pipeline["exporters"]:
        # A connector can serve several signals; data only reaches pipelines of the same signal.
        shared = [p for key, p in pipelines.items() if key.split("/")[0] == signal and exporter in p.get("receivers", [])]
        if shared:
            pipeline["processors"] += shared[0]["processors"]
            exporters += shared[0]["exporters"]
        else:
            exporters.append(exporter)
    pipeline["exporters"] = exporters
    return pipeline


def values(*targets):
    return {"mode": "deployment", "presets": {"dbMonitoring": {
        "enabled": True, "postgresql": list(targets),
    }}}


def target(name="orders", *, username="monitor", auth=None, **options):
    if auth is None:
        auth = {"password": f"${{env:{name.upper()}_PASSWORD}}"}
    return dict(name=name, host=f"{name}.example.com", username=username, auth=auth,
                instanceId=f"production/{name}", **options)


def render_documents(values):
    result = subprocess.run(
        ["helm", "template", "test", str(CHART), "-f", "-"],
        input=yaml.safe_dump(values), text=True, capture_output=True,
    )
    if result.returncode:
        raise ValueError(result.stderr)
    return result.stdout


def collector_args(values):
    for document in yaml.safe_load_all(render_documents(values)):
        if document and document["kind"] in ("Deployment", "StatefulSet", "DaemonSet"):
            for container in document["spec"]["template"]["spec"]["containers"]:
                if container["name"] == "opentelemetry-collector":
                    return container.get("command", []) + container.get("args", [])
    raise AssertionError("No collector container found")


def collect_metric_resources(config, pipeline, resources):
    """The resource attributes of each one-gauge resource after the pipeline's processors, in order."""
    with tempfile.TemporaryDirectory() as directory:
        directory = Path(directory)
        source = directory / "input.json"
        output = directory / "output.json"
        source.write_text(json.dumps({"resourceMetrics": [{
            "resource": {"attributes": [{"key": key, "value": {"stringValue": value}} for key, value in attributes.items()]},
            "scopeMetrics": [{"metrics": [{"name": "postgresql.index.size", "unit": "By", "gauge": {
                "dataPoints": [{"asInt": str(position), "timeUnixNano": "1700000000000000000"}]}}]}],
        } for position, attributes in enumerate(resources)]}) + "\n")
        config["receivers"] = {"otlpjsonfile": {"include": [str(source)], "start_at": "beginning"}}
        config["exporters"] = {"file": {"path": str(output)}}
        pipeline.update(receivers=["otlpjsonfile"], exporters=["file"])
        config["service"] = {"pipelines": {"metrics/test": pipeline}, "telemetry": {"metrics": {"level": "none"}}}
        path = directory / "config.yaml"
        path.write_text(yaml.safe_dump(config))
        with (directory / "collector.log").open("w+") as log:
            env = dict(os.environ, MY_POD_IP="127.0.0.1", ORDERS_PASSWORD="test", CORALOGIX_PRIVATE_KEY="test")
            process = subprocess.Popen([os.environ["OTELCOL_BINARY"], "--config", str(path)],
                                       env=env, stdout=log, stderr=log)
            try:
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline and process.poll() is None:
                    if output.exists() and output.stat().st_size:
                        break
                    time.sleep(0.1)
            finally:
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=5)
            log.seek(0)
            if not output.exists() or not output.stat().st_size:
                raise AssertionError(log.read())
        found = [resource for line in output.read_text().splitlines()
                 for resource in json.loads(line).get("resourceMetrics", [])]
        found.sort(key=lambda resource: int(resource["scopeMetrics"][0]["metrics"][0]["gauge"]["dataPoints"][0]["asInt"]))
        return [{a["key"]: a["value"]["stringValue"] for a in resource["resource"].get("attributes", [])} for resource in found]


def collect_logs(config, pipeline, inputs, operators, *, receiver_options=None, resources=False):
    with tempfile.TemporaryDirectory() as directory:
        directory = Path(directory)
        source = directory / "input.jsonl"
        output = directory / "output.jsonl"
        source.write_text(inputs if isinstance(inputs, str) else "".join(json.dumps(record) + "\n" for record in inputs))
        config["receivers"] = {"file_log": {
            **(receiver_options or {}),
            "include": [str(source)], "start_at": "beginning", "operators": operators,
        }}
        config["exporters"] = {"file": {"path": str(output), "flush_interval": "100ms"}}
        pipeline.update(receivers=["file_log"], exporters=["file"])
        config["service"] = {"pipelines": {"logs/test": pipeline}, "telemetry": {"metrics": {"level": "none"}}}
        path = directory / "config.yaml"
        path.write_text(yaml.safe_dump(config))
        with (directory / "collector.log").open("w+") as log:
            process = subprocess.Popen([os.environ["OTELCOL_BINARY"], "--config", str(path)],
                                       stdout=log, stderr=log)
            try:
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline and process.poll() is None:
                    if output.exists() and output.stat().st_size:
                        break
                    time.sleep(0.1)
            finally:
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=5)
            log.seek(0)
            if process.returncode != 0 or not output.exists():
                raise AssertionError(log.read())
        batches = [resource for line in output.read_text().splitlines()
                   for resource in json.loads(line).get("resourceLogs", [])]
        if resources:
            return [resource["resource"] for resource in batches]
        return [record for resource in batches
                for scope in resource["scopeLogs"] for record in scope["logRecords"]]


class DbMonitoringTests(unittest.TestCase):
    def test_disabled_preset_does_not_change_config(self):
        configured = values(target())
        configured["presets"]["dbMonitoring"]["enabled"] = False
        self.assertEqual(render({}), render(configured))
        self.assertEqual(render({}), render(values()))

    def test_targets_keep_connections_and_identity_when_reordered(self):
        first = target(databases=["orders", "billing"])
        second = target("inventory", port=5433, connectDatabase="inventory",
                        resourceAttributes={"cloud.region": "eu-west-1"})
        config = render(values(first, second))
        self.assertEqual(config, render(values(second, first)))
        for item in [first, second]:
            pipeline = flow(config, f"metrics/{PREFIX}{item['name']}")
            for receiver in pipeline["receivers"]:
                connection = config["receivers"][receiver]
                self.assertEqual(connection["password"], item["auth"]["password"])
                if receiver.startswith("sql_query/"):
                    self.assertEqual(connection["host"], item["host"])
            identity = config["processors"][f"resource/{PREFIX}{item['name']}"]
            attributes = {a["key"]: a["value"] for a in identity["attributes"]}
            self.assertEqual(attributes["cx.db.instance.id"], item["instanceId"])
            self.assertEqual(attributes["server.address"], item["host"])
            self.assertFalse(any(p.startswith("resourcedetection/") for p in pipeline["processors"]))

    def test_features_are_independent_and_all_disabled_emits_nothing(self):
        switches = {key: {"enabled": False} for key in ["metrics", "querySamples", "activitySnapshots", "topQueries", "queryPlans", "catalog"]}
        self.assertEqual(render({}), render(values(target(**switches))))
        for feature in switches:
            with self.subTest(feature=feature):
                options = copy.deepcopy(switches)
                options[feature]["enabled"] = True
                config = render(values(target(**options)))
                pipelines = {k: v for k, v in config["service"]["pipelines"].items() if f"{PREFIX}orders" in k}
                self.assertEqual(len(pipelines), 1)
                if feature in ["querySamples", "topQueries"]:
                    receiver = config["receivers"][f"postgresql/{PREFIX}orders_queries"]
                    self.assertEqual(receiver["events"]["db.server.query_sample"]["enabled"], feature == "querySamples")
                    self.assertEqual(receiver["events"]["db.server.top_query"]["enabled"], feature == "topQueries")

    def test_resource_processors_are_conditional_and_user_overrides_win(self):
        switches = {key: {"enabled": False} for key in ["metrics", "querySamples", "activitySnapshots", "topQueries", "queryPlans", "catalog"]}
        for enabled, expected in [
            ("metrics", set()),
            ("activitySnapshots", {"resource/db_monitoring_activity", "resource/db_monitoring_statements"}),
            ("catalog", set()),
        ]:
            options = copy.deepcopy(switches)
            options[enabled]["enabled"] = True
            config = render(values(target(**options)))
            actual = {name for name in config["processors"] if name.startswith("resource/db_monitoring_") and name in {
                "resource/db_monitoring_activity", "resource/db_monitoring_statements", "resource/db_monitoring_catalog"}}
            self.assertEqual(actual, expected)

        configured = values(target())
        override = {"attributes": [{"key": "cx.source.integration.type", "value": "custom", "action": "upsert"}]}
        configured["config"] = {"processors": {"resource/db_monitoring_activity": override}}
        self.assertEqual(render(configured)["processors"]["resource/db_monitoring_activity"], override)

    def test_tls_applies_to_native_and_sql_receivers(self):
        for tls, mode in [({}, "verify-full"), ({"insecure": True}, "disable"),
                          ({"insecure_skip_verify": True}, "require"),
                          ({"ca_file": "/certs/ca.pem", "cert_file": "/certs/client.pem", "key_file": "/certs/key.pem"}, "verify-full")]:
            with self.subTest(tls=tls):
                config = render(values(target(tls=tls, catalog={"enabled": True})))
                for name, receiver in config["receivers"].items():
                    if name.startswith(f"sql_query/{PREFIX}"):
                        self.assertEqual(receiver["additional_params"]["sslmode"], mode)
                        if "ca_file" in tls:
                            self.assertEqual(receiver["additional_params"]["sslrootcert"], tls["ca_file"])
                            self.assertEqual(receiver["additional_params"]["sslcert"], tls["cert_file"])
                            self.assertEqual(receiver["additional_params"]["sslkey"], tls["key_file"])
                native = config["receivers"][f"postgresql/{PREFIX}orders_metrics"]
                self.assertEqual(native["tls"].get("insecure", False), tls.get("insecure", False))

    def test_ipv6_host_has_brackets_only_in_native_endpoint(self):
        item = target()
        item["host"] = "2001:db8::1"
        config = render(values(item))
        self.assertEqual(config["receivers"][f"postgresql/{PREFIX}orders_metrics"]["endpoint"], "[2001:db8::1]:5432")
        self.assertEqual(config["receivers"][f"sql_query/{PREFIX}orders_health"]["host"], item["host"])

    def test_database_pipelines_share_exporters_and_tag_resources(self):
        configured = values(target(resourceAttributes={"cx.source.integration.type": "incorrect"}))
        configured["presets"]["otlpReceiver"] = {"enabled": False}
        configured["presets"]["coralogixExporter"] = {
            "enabled": True, "domain": "example.com", "privateKey": "${env:CX_KEY}",
            "additionalEndpoints": [{"enabled": True, "name": "secondary", "domain": "other.example.com", "privateKey": "${env:SECOND_KEY}"}],
        }
        config = render(configured)
        for suffix, expected in [("queries", "db-statements"), ("plans", "db-statements"),
                                 ("activity", "db-activity")]:
            pipeline = flow(config, f"logs/{PREFIX}orders_{suffix}")
            self.assertCountEqual(pipeline["exporters"], ["debug", "coralogix", "coralogix/secondary"])
            processor = f"resource/db_monitoring_{'activity' if suffix == 'activity' else 'statements'}"
            self.assertIn(processor, pipeline["processors"])
            self.assertEqual(config["processors"][processor]["attributes"], [
                {"key": "cx.source.integration.type", "value": expected, "action": "upsert"}])
        catalog = flow(config, f"logs/{PREFIX}orders_catalog")
        self.assertNotIn("resource/db_monitoring_catalog", catalog["processors"])
        self.assertNotIn("resource/db_monitoring_catalog", config["processors"])
        for source in ["coralogix", "coralogix/secondary"]:
            exporter = f"coralogix/{source.split('/')[-1]}_db_monitoring_catalog"
            self.assertIn(exporter, catalog["exporters"])
            self.assertEqual(config["exporters"][exporter]["logs"]["headers"]["x-coralogix-ingress"], "metadata-as-otlp-logs/v1")
            self.assertIn("sending_queue", config["exporters"][source])
        self.assertNotIn("cx-source-integration-type", yaml.safe_dump(config["exporters"]))
        metrics = flow(config, f"metrics/{PREFIX}orders")
        self.assertNotIn("resource/db_monitoring_statements", metrics["processors"])
        self.assertNotIn("resource/db_monitoring_activity", metrics["processors"])

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_collector_sets_integration_type_on_resources(self):
        for suffix, expected in [("queries", "db-statements"), ("plans", "db-statements"),
                                 ("activity", "db-activity"),
                                 ("catalog", "incorrect")]:
            with self.subTest(pipeline=suffix):
                config = render(values(target(resourceAttributes={"cx.source.integration.type": "incorrect"})))
                pipeline = flow(config, f"logs/{PREFIX}orders_{suffix}")
                # Exercise identity and integration processors without the unrelated parsing transforms.
                pipeline["processors"] = [p for p in pipeline["processors"] if p.startswith("resource/")]
                resources = collect_logs(config, pipeline, [{"body": "test"}],
                                         [{"type": "json_parser", "parse_to": "attributes"}], resources=True)
                self.assertTrue(resources)
                attrs = {a["key"]: a["value"].get("stringValue") for a in resources[0].get("attributes", [])}
                self.assertEqual(attrs.get("cx.source.integration.type"), expected)

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_catalog_does_not_add_integration_type(self):
        config = render(values(target()))
        pipeline = flow(config, f"logs/{PREFIX}orders_catalog")
        pipeline["processors"] = [p for p in pipeline["processors"] if p.startswith("resource/")]
        resources = collect_logs(config, pipeline, [{"body": "test"}],
                                 [{"type": "json_parser", "parse_to": "attributes"}], resources=True)
        self.assertTrue(resources)
        self.assertNotIn("cx.source.integration.type", {a["key"] for a in resources[0].get("attributes", [])})

    def test_otlp_exporter_headers_are_preserved(self):
        configured = values(target())
        configured["presets"]["otlpReceiver"] = {"enabled": False}
        configured["presets"]["otlpExporter"] = {
            "enabled": True, "endpoint": "gateway.example.com:4317", "headers": {"x-existing": "grpc"},
        }
        configured["config"] = {
            "exporters": {"otlp_http/backup": {"endpoint": "https://backup.example.com", "headers": {"x-existing": "http"}}},
            "service": {"pipelines": {signal: {"exporters": ["debug", "otlp_http/backup"]} for signal in ["logs", "metrics"]}},
        }
        config = render(configured)
        for exporter, header in [("otlp_grpc", "grpc"), ("otlp_http/backup", "http")]:
            self.assertEqual(config["exporters"][exporter]["headers"], {"x-existing": header})

    def test_database_exporters_can_be_shared_with_other_telemetry(self):
        configured = yaml.safe_load((CHART / "examples/db-monitoring/values.yaml").read_text())
        configured["presets"]["hostMetrics"] = {"enabled": True}
        config = render(configured)
        self.assertIn("coralogix", config["service"]["pipelines"]["metrics"]["exporters"])
        self.assertNotIn("cx-source-integration-type", yaml.safe_dump(config["exporters"]))

    def test_receiver_schedules_can_be_set_independently(self):
        configured = values(target(
            databases=["orders", "billing"], collectionInterval="45s",
            querySamples={"enabled": True}, topQueries={"enabled": True}, queryPlans={"enabled": True},
            activitySnapshots={"enabled": True}, catalog={"enabled": True},
            receivers={
                "health": {"collectionInterval": "1m"},
                "tables": {"collectionInterval": "2m"},
                "querySamples": {"collectionInterval": "10s", "initialDelay": "0s"},
                "activitySnapshots": {"collectionInterval": "15s", "initialDelay": "2s", "timeout": "8s"},
                "topQueries": {"collectionInterval": "3m", "initialDelay": "30s", "timeout": "20s"},
                "queryPlans": {"collectionInterval": "10m", "initialDelay": "5s"},
                "runningQueryPlans": {"collectionInterval": "30s"},
                "details": {"collectionInterval": "15m", "initialDelay": "1m"},
                "schema": {"collectionInterval": "30m", "initialDelay": "4m"},
            },
        ))
        config = render(configured)
        receivers = config["receivers"]
        expected = {
            f"postgresql/{PREFIX}orders_metrics": "45s",
            f"postgresql/{PREFIX}orders_samples": "10s",
            f"postgresql/{PREFIX}orders_queries": "3m",
            f"sql_query/{PREFIX}orders_activity": "15s",
            f"sql_query/{PREFIX}orders_health": "1m",
            f"sql_query/{PREFIX}orders_details": "15m",
        }
        for database in ["orders", "billing"]:
            expected[f"sql_query/{PREFIX}orders_tables_{database}"] = "2m"
            expected[f"sql_query/{PREFIX}orders_schema_{database}"] = "30m"
            expected[f"sql_query/{PREFIX}orders_plans_{database}"] = "10m"
            expected[f"sql_query/{PREFIX}orders_running_plans_{database}"] = "30s"
            self.assertEqual(receivers[f"sql_query/{PREFIX}orders_schema_{database}"]["initial_delay"], "4m")
            self.assertEqual(receivers[f"sql_query/{PREFIX}orders_plans_{database}"]["initial_delay"], "5s")
        self.assertEqual({name: receivers[name]["collection_interval"] for name in expected}, expected)
        self.assertEqual(receivers[f"sql_query/{PREFIX}orders_details"]["initial_delay"], "1m")
        samples = receivers[f"postgresql/{PREFIX}orders_samples"]
        top = receivers[f"postgresql/{PREFIX}orders_queries"]
        self.assertEqual(samples["initial_delay"], "0s")
        self.assertEqual(top["initial_delay"], "30s")
        self.assertEqual(top["timeout"], "20s")
        activity = receivers[f"sql_query/{PREFIX}orders_activity"]
        self.assertEqual(activity["initial_delay"], "2s")
        self.assertEqual(activity["timeout"], "8s")
        self.assertEqual(top["top_query_collection"]["collection_interval"], "3m")
        self.assertNotIn("query_plan_cache_ttl", top["top_query_collection"])
        self.assertTrue(samples["events"]["db.server.query_sample"]["enabled"])
        self.assertFalse(samples["events"]["db.server.top_query"]["enabled"])
        self.assertFalse(top["events"]["db.server.query_sample"]["enabled"])
        self.assertTrue(top["events"]["db.server.top_query"]["enabled"])
        pipeline = flow(config, f"logs/{PREFIX}orders_queries")
        self.assertEqual(set(pipeline["receivers"]), {f"postgresql/{PREFIX}orders_queries", f"postgresql/{PREFIX}orders_samples"})

    def test_query_plans_call_explain_functions_in_each_database_and_share_the_queries_exporter(self):
        config = render({**values(), "presets": {
            "coralogixExporter": {"enabled": True, "pipelines": ["logs"], "domain": "coralogix.com"},
            "dbMonitoring": {"enabled": True, "postgresql": [
                target(databases=["orders", "billing"])]},
        }})
        receivers = config["receivers"]
        self.assertEqual(receivers[f"postgresql/{PREFIX}orders_queries"]["top_query_collection"]["max_explain_each_interval"], 0)
        plans = flow(config, f"logs/{PREFIX}orders_plans")
        queries = flow(config, f"logs/{PREFIX}orders_queries")
        self.assertEqual(plans["exporters"], queries["exporters"])
        self.assertIn("coralogix", plans["exporters"])
        self.assertEqual(plans["exporters"], flow(config, f"logs/{PREFIX}orders_queries")["exporters"])
        functions = {}
        for name in plans["receivers"]:
            receiver = receivers[name]
            self.assertEqual((receiver["host"], receiver["username"]), ("orders.example.com", "monitor"))
            functions[(receiver["database"], receiver["collection_interval"])] = re.search(r'FROM ("\w+"\."\w+"\(10\))', receiver["queries"][0]["sql"])[1]
        self.assertEqual(functions, {
            ("orders", "5m"): '"otel"."explain_top"(10)', ("billing", "5m"): '"otel"."explain_top"(10)',
            ("orders", "15s"): '"otel"."explain_running"(10)', ("billing", "15s"): '"otel"."explain_running"(10)',
        })
        self.assertNotIn(f"logs/{PREFIX}orders_plans", render(values(target(queryPlans={"enabled": False})))["service"]["pipelines"])

    def test_query_plans_call_the_configured_functions(self):
        config = render(values(target(databases=["orders"], queryPlans={
            "enabled": True, "topFunction": "dba.plan_top", "runningFunction": "dba.plan_running",
        })))
        for receiver, function in [("plans_orders", "plan_top"), ("running_plans_orders", "plan_running")]:
            with self.subTest(receiver=receiver):
                sql = config["receivers"][f"sql_query/{PREFIX}orders_{receiver}"]["queries"][0]["sql"]
                self.assertIn(f'FROM "dba"."{function}"(10)', sql)
                self.assertIn(f"WHERE n.nspname = 'dba' AND f.proname = '{function}'", sql)
                self.assertNotIn("otel", sql)
        for name in ["explain_top", "otel.explain.top", "Otel.explain_top", "otel.explain_top'; DROP TABLE x; --", 'otel."explain_top"']:
            with self.subTest(name=name), self.assertRaises(ValueError):
                render(values(target(queryPlans={"enabled": True, "topFunction": name})))

    @unittest.skipUnless(os.environ.get("DB_MONITORING_TEST_DSN"), "Set DB_MONITORING_TEST_DSN to a scratch PostgreSQL database")
    def test_query_plans_skip_functions_the_login_cannot_run_and_keep_text_exact(self):
        # "user" is a reserved word, so the custom names also prove the call quotes them.
        for schema, top, running in [("otel", "explain_top", "explain_running"), ("user", "plan_top", "plan_running")]:
            with self.subTest(schema=schema):
                config = render(values(target(queryPlans={
                    "enabled": True, "topFunction": f"{schema}.{top}", "runningFunction": f"{schema}.{running}",
                })))
                receivers = flow(config, f"logs/{PREFIX}orders_plans")["receivers"]
                queries = [config["receivers"][name]["queries"][0]["sql"] for name in receivers]
                reader = "dbm_plans_" + uuid.uuid4().hex
                rows = lambda: "".join(f"SELECT row_to_json(r) FROM ({query}) r;\n" for query in queries)
                as_reader = lambda: f"SET ROLE {reader};\n{rows()}RESET ROLE;\n"
                text = "SELECT 1 /* a\x01b ]]> & < \u00e9 */\r\n"
                stub = "RETURNS TABLE(queryid bigint, query text, plan text) LANGUAGE sql AS $$ SELECT 42::bigint, %s, '[{\"Plan\": {}}]' $$" % (
                    "E'" + "".join(f"\\x{ord(c):02x}" if ord(c) < 32 else c for c in text) + "'")
                script = (
                    f"BEGIN;\nCREATE ROLE {reader};\n"
                    + as_reader()  # no schema
                    + f'CREATE SCHEMA "{schema}";\nCREATE FUNCTION "{schema}".{top}(n int) {stub};\nCREATE FUNCTION "{schema}".{running}(n int) {stub};\n'
                    + f'REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA "{schema}" FROM PUBLIC;\n'
                    + as_reader()  # no USAGE on the schema
                    + f'GRANT USAGE ON SCHEMA "{schema}" TO {reader};\n'
                    + as_reader()  # no EXECUTE on the functions
                    + f'GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA "{schema}" TO {reader};\n'
                    + as_reader()
                    + "ROLLBACK;\n"
                )
                result = subprocess.run(["psql", os.environ["DB_MONITORING_TEST_DSN"], "-X", "-At", "-q", "-v", "ON_ERROR_STOP=1"],
                                        input=script, capture_output=True, text=True, check=True)
                self.assertEqual([json.loads(line) for line in result.stdout.splitlines()], [
                    {"event.name": "db.server.query_plan", "db.plan.source": source, "db.namespace": "postgres",
                     "postgresql.queryid": "42", "db.query.text": text, "postgresql.query_plan": '[{"Plan": {}}]', "body": body}
                    for source, body in [("statements", "estimated plan"), ("activity", "estimated plan of a running query")]
                ])

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_collector_shapes_query_plans_like_the_explain_functions_return_them(self):
        config = render(values(target(metrics={"enabled": False}, queryPlans={"enabled": True})))
        pipeline = flow(config, f"logs/{PREFIX}orders_plans")
        # A view's conditions reach the plan as literals, including quotes and backslashes.
        plan = json.dumps([{"Plan": {"Node Type": "Seq Scan", "Relation Name": "orders_2024",
                                     "Filter": "((email <> 'ceo@acme.example'::text) AND (tenant = 'it''s \\ acme'::text) AND (amount > 1000))"}}])
        masked = json.dumps([{"Plan": {"Node Type": "Seq Scan", "Relation Name": "orders_2024",
                                       "Filter": "((email <> '?'::text) AND (tenant = '?'::text) AND (amount > 1000))"}}])
        inputs = [{
            "body": "estimated plan", "event.name": "db.server.query_plan", "db.plan.source": "statements",
            "db.namespace": "orders", "postgresql.queryid": "-42", "postgresql.query_plan": plan,
            "db.query.text": f"SELECT * FROM orders WHERE email = 'secret' AND id = $1 /* traceparent='{TRACEPARENT}' */",
        }, {
            "body": "estimated plan of a running query", "event.name": "db.server.query_plan", "db.plan.source": "activity",
            "db.namespace": "orders", "postgresql.queryid": "7", "postgresql.query_plan": plan,
            "db.query.text": "SELECT " + "x" * 5000,
        }]
        records = collect_logs(config, pipeline, inputs, [
            {"type": "json_parser", "parse_to": "attributes"},
            {"type": "move", "from": "attributes.body", "to": "body"},
        ])
        by_source = {}
        for record in records:
            attributes = {a["key"]: next(iter(a["value"].values())) for a in record["attributes"]}
            by_source[attributes.pop("db.plan.source")] = (record, attributes)
        statements, attributes = by_source["statements"]
        self.assertEqual(statements["body"]["stringValue"], "estimated plan")
        self.assertEqual(attributes["db.query.text"], "SELECT * FROM orders WHERE email = ? AND id = ?")
        self.assertEqual(attributes["postgresql.query_plan"], masked)
        # The traceparent belongs to the statement's first execution, so the plan stays unlinked.
        self.assertNotIn("trace.id", attributes)
        self.assertFalse(statements.get("traceId"))
        self.assertNotIn("dbm.plan_body", attributes)
        running, attributes = by_source["activity"]
        self.assertEqual(running["body"]["stringValue"], "estimated plan of a running query")
        # Same order as the reference pipeline: cut first, then the sanitizer masks the 4 in the marker.
        self.assertEqual(attributes["db.query.text"], "SELECT " + "x" * 3993 + "... (cut at ? KB)")
        self.assertNotIn("trace.id", attributes)

    def test_top_queries_and_activity_snapshots_use_separate_default_schedules(self):
        config = render(values(target(collectionInterval="45s")))
        pipelines = config["service"]["pipelines"]
        queries = flow(config, f"logs/{PREFIX}orders_queries")
        snapshots = flow(config, f"logs/{PREFIX}orders_activity")
        top = config["receivers"][queries["receivers"][0]]
        activity = config["receivers"][snapshots["receivers"][0]]
        self.assertEqual(top["collection_interval"], "60s")
        self.assertEqual(top["top_query_collection"]["collection_interval"], "60s")
        self.assertEqual(top["top_query_collection"]["top_n_query"], 200)
        self.assertEqual(top["top_query_collection"]["max_rows_per_query"], 200)
        self.assertFalse(top["events"]["db.server.query_sample"]["enabled"])
        samples = config["receivers"][queries["receivers"][1]]
        self.assertEqual(samples["collection_interval"], "45s")
        self.assertTrue(samples["events"]["db.server.query_sample"]["enabled"])
        self.assertEqual(activity["collection_interval"], "10s")
        self.assertEqual(snapshots["exporters"], queries["exporters"])

    def test_postgresql_default_schedules_and_rds_database_exclusions(self):
        databases = ["postgres", "rdsadmin"]
        inventory = target("inventory", databases=databases)
        inventory["host"] = "inventory.example.us-east-1.rds.amazonaws.com"
        config = render(values(target(databases=databases), inventory))
        receivers = config["receivers"]
        for name, schema_delay in [("orders", "3m"), ("inventory", "30s")]:
            prefix = f"{PREFIX}{name}"
            expected = {
                f"postgresql/{prefix}_metrics": "60s",
                f"postgresql/{prefix}_queries": "60s",
                f"sql_query/{prefix}_health": "60s",
                f"sql_query/{prefix}_tables_postgres": "5m",
                f"sql_query/{prefix}_details": "5m",
                f"sql_query/{prefix}_schema_postgres": "5m",
            }
            self.assertEqual({key: receivers[key]["collection_interval"] for key in expected}, expected)
            self.assertEqual(receivers[f"sql_query/{prefix}_details"]["initial_delay"], "30s")
            self.assertEqual(receivers[f"sql_query/{prefix}_schema_postgres"]["initial_delay"], schema_delay)
            self.assertTrue(receivers[f"postgresql/{prefix}_queries"]["events"]["db.server.query_sample"]["enabled"])
            self.assertTrue(receivers[f"postgresql/{prefix}_queries"]["events"]["db.server.top_query"]["enabled"])

        for component in ["metrics", "queries"]:
            self.assertEqual(receivers[f"postgresql/{PREFIX}inventory_{component}"]["exclude_databases"], ["rdsadmin"])
            self.assertNotIn("exclude_databases", receivers[f"postgresql/{PREFIX}orders_{component}"])
        for component in ["tables", "schema"]:
            self.assertNotIn(f"sql_query/{PREFIX}inventory_{component}_rdsadmin", receivers)
            self.assertIn(f"sql_query/{PREFIX}orders_{component}_rdsadmin", receivers)

        inventory["excludeDatabases"] = []
        receivers = render(values(inventory))["receivers"]
        self.assertNotIn("exclude_databases", receivers[f"postgresql/{PREFIX}inventory_queries"])
        self.assertIn(f"sql_query/{PREFIX}inventory_schema_rdsadmin", receivers)

    def test_rds_targets_default_cloud_attributes(self):
        defaults = {"cloud.provider": "aws", "cloud.platform": "aws_rds"}
        overridden = {"cloud.provider": "custom-provider", "cloud.platform": "custom-platform",
                      "cloud.account.id": "987654321098"}
        iam = {"aws_iam": {"region": "eu-west-1"}}
        cases = [
            (target("iam", auth=iam), defaults),
            (dict(target("endpoint"), host="ORDERS.123456789012.EU-WEST-1.RDS.AMAZONAWS.COM."), defaults),
            (target("override", auth=iam, resourceAttributes=overridden), overridden),
            (target("self-hosted"), {}),
        ]
        config = render(values(*(item for item, _ in cases)))
        keys = {*defaults, "cloud.account.id"}
        for item, expected in cases:
            with self.subTest(target=item["name"]):
                processor = config["processors"][f"resource/{PREFIX}{item['name']}"]
                attributes = {entry["key"]: entry["value"] for entry in processor["attributes"] if entry["key"] in keys}
                self.assertEqual(attributes, expected)

    def test_iam_targets_derive_aws_identity_from_the_rds_endpoint(self):
        iam = {"aws_iam": {"region": "us-east-1"}}
        suffix = "abcdefghijkl.eu-west-1.rds.amazonaws.com"
        cases = {
            "instance": (f"orders-1.{suffix}", {"cloud.region": "eu-west-1", "aws.rds.db_instance_identifier": "orders-1"}),
            "writer": (f"orders.cluster-{suffix}", {"cloud.region": "eu-west-1", "aws.rds.db_cluster_identifier": "orders"}),
            "reader": (f"orders.cluster-ro-{suffix}", {"cloud.region": "eu-west-1", "aws.rds.db_cluster_identifier": "orders"}),
            # Custom and proxy endpoints name the endpoint, not the cluster or instance.
            "custom": (f"analytics.cluster-custom-{suffix}", {"cloud.region": "eu-west-1"}),
            "proxy": (f"orders.proxy-{suffix}", {"cloud.region": "eu-west-1"}),
            "password": (f"orders-1.{suffix}", {}),
        }
        configured = {"cloud.region": "eu-north-1", "aws.rds.db_instance_identifier": "configured", "cloud.account.id": "123456789012"}
        targets = [dict(target(name, auth=None if name == "password" else iam), host=host) for name, (host, _) in cases.items()]
        targets.append(dict(target("configured", auth=iam, resourceAttributes=configured), host=f"orders-1.{suffix}"))
        processors = render(values(*targets))["processors"]
        keys = {"cloud.region", "cloud.account.id", "aws.rds.db_instance_identifier", "aws.rds.db_cluster_identifier"}
        expected = {name: attributes for name, (_, attributes) in cases.items()}
        expected |= {"configured": configured}
        for name, attributes in expected.items():
            with self.subTest(target=name):
                processor = processors[f"resource/{PREFIX}{name}"]
                actual = {entry["key"]: entry["value"] for entry in processor["attributes"] if entry["key"] in keys}
                self.assertEqual(actual, attributes)

    def test_aws_catalog_lookup_only_runs_with_iam_auth(self):
        iam = target("iam", auth={"aws_iam": {"region": "us-east-1"}})
        iam["host"] = "inventory.cluster-abcdefghijkl.eu-west-1.rds.amazonaws.com"
        receivers = render(values(target(), iam))["receivers"]
        for kind in ["details", "schema_postgres"]:
            with self.subTest(kind=kind):
                password_query = receivers[f"sql_query/{PREFIX}orders_{kind}"]["queries"][0]["sql"]
                iam_query = receivers[f"sql_query/{PREFIX}iam_{kind}"]["queries"][0]["sql"]
                for function in ["aurora_db_instance_identifier()", "rds_tools.db_instance_identifier()",
                                 "aurora_global_db_instance_status()"]:
                    self.assertNotIn(function, password_query)
                    self.assertIn(function, iam_query)
                self.assertIn("'eu-west-1') AS rds_region", iam_query)
                self.assertNotIn("'us-east-1'", iam_query)
                self.assertNotIn("'inventory') AS rds_instance_identifier", iam_query)

    def test_structured_instance_id_derives_identity_and_attributes(self):
        account = "311141556446"
        rds = f"none-aurora-psql.cdqe8suqexjg.eu-west-1.rds.amazonaws.com"
        aws = {"cloud.provider": "aws", "cloud.platform": "aws_rds", "cloud.region": "eu-west-1",
               "cloud.account.id": account, "aws.rds.db_instance_identifier": "none-aurora-psql",
               "cx.db.instance.id": "none-aurora-psql"}
        kubernetes = {"k8s.cluster.name": "production", "k8s.namespace.name": "databases",
                      "k8s.statefulset.name": "orders-db", "cx.db.instance.id": "production/databases/orders-db"}
        cases = {
            "arn": ({"aws": {"enabled": True, "arn": f"arn:aws:rds:eu-west-1:{account}:db:none-aurora-psql"},
                     "kubernetes": {"enabled": False}}, "db.internal.example.com", aws),
            "endpoint-host": ({"aws": {"endpoint": {"account": account}}}, rds.upper() + ".", aws),
            "endpoint-value": ({"aws": {"endpoint": {"value": rds, "account": account}}}, "db.internal.example.com", aws),
            "attributes": ({"aws": {"attributes": {"region": "eu-west-1", "account": account, "resource.id": "none-aurora-psql"}}},
                           "db.internal.example.com", aws),
            "service": ({"kubernetes": {"enabled": True}}, "orders-db.databases.svc.cluster.local.", kubernetes),
            "short-service": ({"kubernetes": {}}, "orders-db.databases", kubernetes),
            "bare-service": ({"kubernetes": {"enabled": True}}, "orders-db",
                             kubernetes | {"k8s.namespace.name": "default", "cx.db.instance.id": "production/default/orders-db"}),
            "explicit": ({"kubernetes": {"attributes": {"k8s.cluster.name": "staging", "k8s.namespace.name": "data",
                                                        "k8s.deployment.name": "orders-postgresql"}}},
                         "10.0.0.5", {"k8s.cluster.name": "staging", "k8s.namespace.name": "data",
                                      "k8s.deployment.name": "orders-postgresql", "k8s.statefulset.name": None,
                                      "cx.db.instance.id": "staging/data/orders-postgresql"}),
        }
        targets = [dict(target(name), host=host, instanceId=instance) for name, (instance, host, _) in cases.items()]
        configured = values(*targets)
        configured["presets"]["metadata"] = {"clusterName": "production"}
        processors = render(configured)["processors"]
        for name, (_, _, expected) in cases.items():
            with self.subTest(target=name):
                attributes = {a["key"]: a["value"] for a in processors[f"resource/{PREFIX}{name}"]["attributes"]}
                self.assertEqual({key: attributes.get(key) for key in expected}, expected)

    def test_structured_instance_id_attributes_yield_to_resource_attributes(self):
        item = dict(target(resourceAttributes={"k8s.statefulset.name": "orders-primary", "cloud.region": "eu-west-1"}),
                    instanceId={"kubernetes": {"attributes": {"k8s.cluster.name": "production"}}})
        item["host"] = "orders-db.databases.svc"
        processor = render(values(item))["processors"][f"resource/{PREFIX}orders"]
        attributes = {a["key"]: a["value"] for a in processor["attributes"]}
        self.assertEqual(attributes["k8s.statefulset.name"], "orders-primary")
        self.assertEqual(attributes["cloud.region"], "eu-west-1")
        # The identity is derived from instanceId alone.
        self.assertEqual(attributes["cx.db.instance.id"], "production/databases/orders-db")

    def test_structured_aws_instance_id_enables_the_rds_catalog_lookup(self):
        aws = {"aws": {"attributes": {"region": "eu-west-1", "account": "311141556446", "resource.id": "orders-1"}}}
        item = dict(target(), host="orders.db.example.com", instanceId=aws)
        config = render(values(item))
        receivers = config["receivers"]
        details = receivers[f"sql_query/{PREFIX}orders_details"]["queries"][0]["sql"]
        self.assertIn("aurora_db_instance_identifier()", details)
        self.assertIn("'orders-1') AS rds_instance_identifier", details)
        self.assertIn("'eu-west-1') AS rds_region", details)
        self.assertEqual(receivers[f"postgresql/{PREFIX}orders_queries"]["exclude_databases"], ["rdsadmin"])
        identity = config["processors"][f"resource/{PREFIX}orders_catalog_identity"]["attributes"]
        self.assertEqual(identity, [{"key": "cx.db.instance.id", "value": "orders-1", "action": "upsert"}])

    def test_invalid_structured_instance_ids_fail_before_deploy(self):
        account = "311141556446"
        suffix = "abcdefghijkl.eu-west-1.rds.amazonaws.com"
        cases = {
            "empty": {},
            "neither enabled": {"aws": {"enabled": False, "arn": f"arn:aws:rds:eu-west-1:{account}:db:orders"}},
            "both enabled": {"aws": {"arn": f"arn:aws:rds:eu-west-1:{account}:db:orders"}, "kubernetes": {}},
            "no aws source": {"aws": {"enabled": True}},
            "two aws sources": {"aws": {"arn": f"arn:aws:rds:eu-west-1:{account}:db:orders",
                                        "endpoint": {"value": f"orders.{suffix}", "account": account}}},
            "cluster arn": {"aws": {"arn": f"arn:aws:rds:eu-west-1:{account}:cluster:orders"}},
            "cluster endpoint": {"aws": {"endpoint": {"value": f"orders.cluster-{suffix}", "account": account}}},
            "host is not an RDS endpoint": {"aws": {"endpoint": {"account": account}}},
            "numeric account": {"aws": {"endpoint": {"value": f"orders.{suffix}", "account": int(account)}}},
            "missing account": {"aws": {"endpoint": {"value": f"orders.{suffix}"}}},
            "partial attributes": {"aws": {"attributes": {"region": "eu-west-1", "account": account}}},
            "unknown kubernetes attribute": {"kubernetes": {"attributes": {"k8s.pod.name": "orders-0"}}},
            "no cluster name": {"kubernetes": {"attributes": {"k8s.namespace.name": "databases", "k8s.statefulset.name": "orders"}}},
            "two workloads": {"kubernetes": {"attributes": {"k8s.cluster.name": "production", "k8s.statefulset.name": "orders",
                                                            "k8s.deployment.name": "orders"}}},
            "non-semconv workload": {"kubernetes": {"attributes": {"k8s.cluster.name": "production", "k8s.workload.name": "orders"}}},
            "host without namespace": {"kubernetes": {"attributes": {"k8s.cluster.name": "production"}}},
        }
        for name, instance in cases.items():
            item = dict(target(), instanceId=instance)
            with self.subTest(case=name), self.assertRaises(ValueError):
                render(values(item))

    def test_structured_aws_identity_rejects_hosts_that_move_between_instances(self):
        account = "311141556446"
        suffix = "abcdefghij.eu-west-1.rds.amazonaws.com"
        identities = {
            "arn": {"aws": {"arn": f"arn:aws:rds:eu-west-1:{account}:db:orders-1"}},
            "attributes": {"aws": {"attributes": {"region": "eu-west-1", "account": account, "resource.id": "orders-1"}}},
            "endpoint value": {"aws": {"endpoint": {"value": f"orders-1.{suffix}", "account": account}}},
        }
        hosts = {
            "writer": f"orders.cluster-{suffix}",
            "reader": f"orders.cluster-ro-{suffix}",
            "custom": f"analytics.cluster-custom-{suffix}",
            "proxy": f"orders.proxy-{suffix}",
            "proxy endpoint": f"reads.endpoint.proxy-{suffix}",
            "another instance": f"orders-2.{suffix}",
        }
        for identity_name, instance in identities.items():
            for host_name, host in hosts.items():
                item = dict(target(), host=host, instanceId=instance)
                with self.subTest(identity=identity_name, host=host_name), self.assertRaises(ValueError):
                    render(values(item))
            # The instance's own endpoint and custom DNS names still work.
            for host in [f"orders-1.{suffix}".upper() + ".", "orders.db.example.com"]:
                with self.subTest(identity=identity_name, host=host):
                    item = dict(target(), host=host, instanceId=instance)
                    attributes = render(values(item))["processors"][f"resource/{PREFIX}orders"]["attributes"]
                    self.assertIn({"key": "cx.db.instance.id", "value": "orders-1", "action": "upsert"}, attributes)

    def test_structured_aws_catalog_fallbacks_follow_resource_attributes(self):
        overrides = {"cloud.region": "us-east-1", "aws.rds.db_instance_identifier": "orders-primary"}
        item = dict(target(resourceAttributes=overrides), host="orders-1.abcdefghij.eu-west-1.rds.amazonaws.com",
                    instanceId={"aws": {"endpoint": {"account": "311141556446"}}})
        config = render(values(item))
        attributes = {a["key"]: a["value"] for a in config["processors"][f"resource/{PREFIX}orders"]["attributes"]}
        self.assertEqual({key: attributes[key] for key in overrides}, overrides)
        self.assertEqual(attributes["cx.db.instance.id"], "orders-1")
        for kind in ["details", "schema_postgres"]:
            with self.subTest(kind=kind):
                sql = config["receivers"][f"sql_query/{PREFIX}orders_{kind}"]["queries"][0]["sql"]
                self.assertIn("'us-east-1') AS rds_region", sql)
                self.assertNotIn("'eu-west-1'", sql)
        details = config["receivers"][f"sql_query/{PREFIX}orders_details"]["queries"][0]["sql"]
        self.assertIn("'orders-primary') AS rds_instance_identifier", details)
        identity = config["processors"][f"resource/{PREFIX}orders_catalog_identity"]["attributes"]
        self.assertEqual(identity, [{"key": "cx.db.instance.id", "value": "orders-1", "action": "upsert"}])

    def test_catalog_fallbacks_escape_quotes_from_resource_attributes(self):
        item = dict(target(resourceAttributes={"aws.rds.db_instance_identifier": "order's"}),
                    host="orders.db.example.com",
                    instanceId={"aws": {"attributes": {"region": "eu-west-1", "account": "311141556446",
                                                       "resource.id": "orders-1"}}})
        details = render(values(item))["receivers"][f"sql_query/{PREFIX}orders_details"]["queries"][0]["sql"]
        self.assertIn("'order''s') AS rds_instance_identifier", details)

    def test_structured_aws_resource_id_must_be_an_instance_identifier(self):
        for resource_id in ["order's", "Orders", "1orders", "orders.db", ""]:
            instance = {"aws": {"attributes": {"region": "eu-west-1", "account": "311141556446", "resource.id": resource_id}}}
            item = dict(target(), host="orders.db.example.com", instanceId=instance)
            with self.subTest(resource_id=resource_id), self.assertRaises(ValueError):
                render(values(item))

    def test_kubernetes_identity_conflicts_with_an_iam_rds_instance_endpoint(self):
        iam = {"aws_iam": {"region": "eu-west-1"}}
        host = "orders.abcdefghij.eu-west-1.rds.amazonaws.com"
        kubernetes = {"kubernetes": {"attributes": {"k8s.cluster.name": "production", "k8s.namespace.name": "db",
                                                    "k8s.statefulset.name": "pg"}}}
        with self.assertRaises(ValueError):
            render(values(dict(target(auth=iam), host=host, instanceId=kubernetes)))
        # A string ID keeps the legacy catalog override, and password auth never had one.
        config = render(values(dict(target("legacy", auth=iam), host=host),
                               dict(target("password"), host=host, instanceId=kubernetes)))
        identity = config["processors"][f"resource/{PREFIX}legacy_catalog_identity"]["attributes"]
        self.assertEqual(identity, [{"key": "cx.db.instance.id", "value": "orders", "action": "upsert"}])
        self.assertNotIn(f"resource/{PREFIX}password_catalog_identity", config["processors"])

    def test_bare_service_host_uses_the_collector_namespace(self):
        item = dict(target(), host="orders", instanceId={"kubernetes": {"attributes": {"k8s.cluster.name": "production"}}})
        configured = values(item)
        configured["namespaceOverride"] = "database"
        attributes = {a["key"]: a["value"] for a in render(configured)["processors"][f"resource/{PREFIX}orders"]["attributes"]}
        self.assertEqual(attributes["k8s.namespace.name"], "database")
        self.assertEqual(attributes["cx.db.instance.id"], "production/database/orders")

    def test_auth_applies_to_every_receiver_for_each_target(self):
        features = {
            "querySamples": {"enabled": True}, "topQueries": {"enabled": True}, "catalog": {"enabled": True},
            "activitySnapshots": {"enabled": True},
            "receivers": {"querySamples": {"collectionInterval": "30s"}},
        }
        orders = target(**features)
        inventory = target("inventory", username="inventory_reader", auth={"aws_iam": {"region": "us-east-1"}}, **features)
        billing = target("billing", username="billing_reader", auth={"aws_iam": {"region": "us-west-2"}}, **features)
        config = render(values(orders, inventory, billing))
        east, west = "aws_iam_db_auth/us-east-1", "aws_iam_db_auth/us-west-2"
        self.assertEqual(config["extensions"][east]["region"], "us-east-1")
        self.assertEqual(config["extensions"][west]["region"], "us-west-2")
        self.assertEqual(config["service"]["extensions"].count(east), 1)
        self.assertEqual(config["service"]["extensions"].count(west), 1)
        self.assertIn("health_check", config["service"]["extensions"])
        for item, expected in [
            (orders, {"username": "monitor", "password": orders["auth"]["password"]}),
            (inventory, {"username": "inventory_reader", "db_auth": east}),
            (billing, {"username": "billing_reader", "db_auth": west}),
        ]:
            receiver_id = PREFIX + item["name"]
            receivers = [receiver for name, receiver in config["receivers"].items() if f"/{receiver_id}_" in name]
            self.assertEqual(len(receivers), 10)
            for receiver in receivers:
                self.assertEqual({key: receiver[key] for key in ["username", "password", "db_auth"] if key in receiver}, expected)
            conditions = config["processors"][f"filter/{receiver_id}_own_queries"]["logs"]["log_record"]
            self.assertIn(f'attributes["user.name"] == "{expected["username"]}"', conditions)

    def test_custom_query_exclusions_replace_defaults(self):
        filter_name = f"filter/{PREFIX}orders_own_queries"
        switches = {"metrics": {"enabled": False}, "querySamples": {"enabled": True}}
        config = render(values(target(excludeUsers=['custom"reader'], **switches)))
        self.assertEqual(config["processors"][filter_name]["logs"]["log_record"], [
            'attributes["postgresql.rolname"] == "custom\\"reader"',
            'attributes["user.name"] == "custom\\"reader"',
        ])
        config = render(values(target(excludeUsers=[], **switches)))
        self.assertNotIn(filter_name, config["processors"])
        self.assertNotIn(filter_name, flow(config, f"logs/{PREFIX}orders_queries")["processors"])

    def test_config_overrides_generated_receiver(self):
        configured = values(target())
        receiver = f"postgresql/{PREFIX}orders_metrics"
        configured["config"] = {"receivers": {receiver: {"collection_interval": "37s"}}}
        self.assertEqual(render(configured)["receivers"][receiver]["collection_interval"], "37s")

    def test_polling_only_inherits_exporters_and_keeps_self_metrics(self):
        for self_metrics in [False, True]:
            with self.subTest(self_metrics=self_metrics):
                configured = values(target(querySamples={"enabled": True}, catalog={"enabled": True}))
                configured["presets"].update({
                    "otlpReceiver": {"enabled": False},
                    "collectorMetrics": {"enabled": self_metrics},
                    "coralogixExporter": {"enabled": True, "domain": "example.com"},
                })
                configured["config"] = {"service": {"pipelines": {
                    signal: {"exporters": []} for signal in ["logs", "metrics", "traces"]
                }}}
                config = render(configured)
                pipelines = config["service"]["pipelines"]
                self.assertNotIn("logs", pipelines)
                self.assertNotIn("traces", pipelines)
                self.assertEqual("metrics" in pipelines, self_metrics)
                self.assertNotIn("otlp", config["receivers"])
                self.assertEqual(flow(config, f"metrics/{PREFIX}orders")["exporters"], ["coralogix"])
                self.assertEqual(flow(config, f"logs/{PREFIX}orders_queries")["exporters"],
                                 ["coralogix"])
                self.assertEqual(flow(config, f"logs/{PREFIX}orders_catalog")["exporters"],
                                 ["coralogix/coralogix_db_monitoring_catalog"])
                for pipeline in pipelines.values():
                    self.assertTrue(pipeline["receivers"])
                    self.assertTrue(pipeline["exporters"])

    def test_polling_only_preserves_other_log_inputs(self):
        configured = values(target(querySamples={"enabled": True}))
        configured["presets"]["otlpReceiver"] = {"enabled": False}
        configured["config"] = {
            "receivers": {"file_log/application": {"include": ["/var/log/application/*.log"]}},
            "service": {"pipelines": {"logs": {"receivers": ["file_log/application"]}}},
        }
        config = render(configured)
        self.assertEqual(config["service"]["pipelines"]["logs"]["receivers"], ["file_log/application"])
        self.assertIn(f"logs/{PREFIX}orders_queries", config["service"]["pipelines"])

    def test_rds_target_keeps_database_pipelines_without_cloudwatch(self):
        item = target(auth={"aws_iam": {"region": "us-east-1"}})
        item["host"] = "orders.abcdefghijkl.us-east-1.rds.amazonaws.com"
        config = render(values(item))
        self.assertIn("aws_iam_db_auth/us-east-1", config["extensions"])
        self.assertFalse(any(name.startswith("aws_cloudwatch/") for name in config["receivers"]))
        self.assertFalse(any("rds_plans" in name for name in config["service"]["pipelines"]))
        self.assertIn(f"logs/{PREFIX}orders_plans", config["service"]["pipelines"])
        self.assertIn(f"metrics/{PREFIX}orders", config["service"]["pipelines"])
        attrs = {a["key"]: a["value"] for a in config["processors"][f"resource/{PREFIX}orders"]["attributes"]}
        self.assertEqual(attrs["cloud.platform"], "aws_rds")
        self.assertEqual(attrs["aws.rds.db_instance_identifier"], "orders")

    def test_invalid_targets_fail_before_deploy(self):
        cases = [values(target(), target())]
        for field, value in [("port", 0), ("port", 65536), ("host", ""), ("name", "bad/name"),
                             ("databases", []), ("databases", ["orders", "orders"]), ("typo", True),
                             ("receivers", {"unknown": {}}), ("receivers", {"performance": {"collectionInterval": "never"}}),
                             ("receivers", {"health": {"dbAuth": "aws_iam"}}),
                             ("auth", {}), ("auth", {"basic": {"password": "test"}}), ("auth", {"aws_iam": {}}),
                             ("auth", {"aws_iam": {"username": "monitor", "region": "us-east-1"}}),
                             ("auth", {"password": "test", "aws_iam": {"region": "us-east-1"}})]:
            item = target()
            item[field] = value
            cases.append(values(item))
        for field in ["instanceId", "username", "auth"]:
            item = target()
            del item[field]
            cases.append(values(item))
        cases.append(values(target(auth={"aws_iam": {"region": "us-east-1"}}, tls={"insecure": True})))
        for configured in cases:
            with self.subTest(configured=configured), self.assertRaises(ValueError):
                render(configured)

    def test_daemonset_mode_is_rejected(self):
        configured = yaml.safe_load((CHART / "examples/db-monitoring/values.yaml").read_text())
        configured["mode"] = "daemonset"
        with self.assertRaises(ValueError) as raised:
            render(configured)
        self.assertIn("[ERROR] presets.dbMonitoring is not suitable for daemonset mode", str(raised.exception))

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_collector_accepts_examples_in_each_mode(self):
        env = dict(
            os.environ,
            MY_POD_IP="127.0.0.1",
            ORDERS_DB_PASSWORD="test",
            CORALOGIX_PRIVATE_KEY="test",
        )
        for example in ["db-monitoring", "db-monitoring-receivers"]:
            configured = yaml.safe_load((CHART / "examples" / example / "values.yaml").read_text())
            for mode in ["deployment", "statefulset"]:
                configured["mode"] = mode
                if mode != "deployment":
                    configured["rollout"] = {"strategy": "RollingUpdate"}
                config = render(configured)
                with self.subTest(example=example, mode=mode), \
                        tempfile.NamedTemporaryFile(mode="w", suffix=".yaml") as output:
                    yaml.safe_dump(config, output)
                    output.flush()
                    result = subprocess.run([os.environ["OTELCOL_BINARY"], "validate", "--config", output.name],
                                            env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)

    @unittest.skipUnless(os.environ.get("DB_MONITORING_TEST_DSN"), "Set DB_MONITORING_TEST_DSN to a scratch PostgreSQL database")
    def test_activity_snapshots_keep_recent_idle_transitions(self):
        receiver = f"sql_query/{PREFIX}orders_activity"
        configured = values(target(receivers={"activitySnapshots": {"collectionInterval": "10s"}}))
        configured["config"] = {"receivers": {receiver: {"collection_interval": "1m500ms500ms"}}}
        activity = render(configured)["receivers"][receiver]["queries"][0]["sql"]
        fixture = """
WITH pg_stat_activity AS (
    SELECT pid, 'client backend' AS backend_type, 'postgres' AS datname, 'app' AS usename,
           state, now() - age AS state_change, now() - interval '2 minutes' AS query_start,
           'SELECT 1' AS query, NULL::text AS wait_event_type, NULL::text AS wait_event,
           'test' AS application_name, NULL::inet AS client_addr, NULL::bigint AS query_id
    FROM (VALUES
        (100001, 'idle', interval '60.5 seconds'),
        (100002, 'idle', interval '62 seconds'),
        (100003, 'idle in transaction', interval '2 minutes'),
        (100004, 'active', interval '2 minutes'),
        (pg_backend_pid(), 'active', interval '0 seconds')
    ) AS sessions(pid, state, age)
)
"""
        result = subprocess.run(
            ["psql", os.environ["DB_MONITORING_TEST_DSN"], "-X", "-At", "-v", "ON_ERROR_STOP=1", "-c",
             f'{fixture} SELECT "postgresql.pid" FROM ({activity}) AS snapshot'],
            capture_output=True, text=True, check=True,
        )
        self.assertCountEqual(result.stdout.splitlines(), ["100001", "100003", "100004"])

    @unittest.skipUnless(os.environ.get("DB_MONITORING_TEST_DSN"), "Set DB_MONITORING_TEST_DSN to a scratch PostgreSQL database")
    def test_activity_snapshots_exclude_users_in_sql(self):
        receiver = f"sql_query/{PREFIX}orders_activity"
        fixture = """
WITH pg_stat_activity AS (
    SELECT pid, backend_type, 'postgres' AS datname, usename,
           'active' AS state, now() AS state_change, now() AS query_start,
           'SELECT 1' AS query, NULL::text AS wait_event_type, NULL::text AS wait_event,
           'test' AS application_name, NULL::inet AS client_addr, NULL::bigint AS query_id
    FROM (VALUES
        (100001, 'client backend', 'app'),
        (100002, 'client backend', 'o''brien'),
        (100003, 'client backend', 'otel'),
        (100004, 'autovacuum worker', NULL)
    ) AS sessions(pid, backend_type, usename)
)
"""
        for exclude, expected in [(None, ["100001", "100002", "100004"]),
                                  (["o'brien"], ["100001", "100003", "100004"]),
                                  ([], ["100001", "100002", "100003", "100004"])]:
            with self.subTest(exclude=exclude):
                options = {} if exclude is None else {"excludeUsers": exclude}
                activity = render(values(target(**options)))["receivers"][receiver]["queries"][0]["sql"]
                result = subprocess.run(
                    ["psql", os.environ["DB_MONITORING_TEST_DSN"], "-X", "-At", "-v", "ON_ERROR_STOP=1", "-c",
                     f'{fixture} SELECT "postgresql.pid" FROM ({activity}) AS snapshot'],
                    capture_output=True, text=True, check=True,
                )
                self.assertCountEqual(result.stdout.splitlines(), expected)

    @unittest.skipUnless(os.environ.get("DB_MONITORING_TEST_DSN"), "Set DB_MONITORING_TEST_DSN to a scratch PostgreSQL database")
    def test_connection_counts_group_client_backends_by_database_user_and_state(self):
        config = render(values(target()))
        health = config["receivers"][f"sql_query/{PREFIX}orders_health"]
        (query, metric), = [
            (query, metric)
            for query in health["queries"]
            for metric in query["metrics"]
            if metric["metric_name"] == "db.server.connection.count"
        ]
        self.assertEqual(metric["attribute_columns"], ["database", "user", "state"])
        fixture = """
WITH pg_stat_activity(backend_type, datname, usename, state) AS (VALUES
    ('client backend', 'orders', 'app', 'idle'),
    ('client backend', 'orders', 'app', 'idle'),
    ('client backend', 'orders', 'reporter', 'idle'),
    ('client backend', 'billing', 'app', 'idle'),
    ('client backend', 'orders', 'app', 'active'),
    ('client backend', 'orders', 'app', 'idle in transaction'),
    ('autovacuum worker', 'orders', 'app', 'idle')
)
"""
        result = subprocess.run(
            ["psql", os.environ["DB_MONITORING_TEST_DSN"], "-X", "-At", "-v", "ON_ERROR_STOP=1",
             "-c", fixture + query["sql"]],
            capture_output=True, text=True, check=True,
        )
        self.assertCountEqual(result.stdout.splitlines(), [
            "orders|app|idle|2", "orders|reporter|idle|1", "billing|app|idle|1",
            "orders|app|active|1", "orders|app|idle in transaction|1",
        ])

    @unittest.skipUnless(os.environ.get("DB_MONITORING_TEST_DSN"), "Set DB_MONITORING_TEST_DSN to a scratch PostgreSQL database")
    def test_queries_read_real_database_and_schema_hash_changes(self):
        def sql(statement):
            result = subprocess.run(["psql", os.environ["DB_MONITORING_TEST_DSN"], "-X", "-A", "-t", "-v", "ON_ERROR_STOP=1", "-c", statement],
                                    capture_output=True, text=True, check=True)
            return result.stdout.strip()

        schema = "dbm_test_" + uuid.uuid4().hex
        config = render(values(target(catalog={"enabled": True}, activitySnapshots={"enabled": True})))
        sql(f'CREATE SCHEMA "{schema}"; CREATE TABLE "{schema}".orders (id integer PRIMARY KEY, total numeric NOT NULL) WITH (fillfactor = 80);')
        try:
            for name, receiver in config["receivers"].items():
                if name.startswith("sql_query/"):
                    for query in receiver["queries"]:
                        sql(query["sql"])
            query = config["receivers"][f"sql_query/{PREFIX}orders_schema_postgres"]["queries"][0]["sql"]
            snapshot = lambda: json.loads(sql(f"SELECT row_to_json(result) FROM ({query.strip()}) result"))
            before = snapshot()
            self.assertEqual(before["schema_hash"], snapshot()["schema_hash"])
            tables = json.loads(before["schema_variants"])[0]["tables"]
            table = next(t for t in tables if t["schema"] == schema and t["name"] == "orders")
            self.assertEqual([c["name"] for c in table["columns"]], ["id", "total"])
            self.assertTrue(table["indexes"][0]["primary"])
            self.assertEqual(table["options"], ["fillfactor=80"])
            sql(f'ALTER TABLE "{schema}".orders SET (fillfactor = 90)')
            updated = snapshot()
            self.assertNotEqual(before["schema_hash"], updated["schema_hash"])
            sql(f'ALTER TABLE "{schema}".orders ADD COLUMN note text')
            self.assertNotEqual(updated["schema_hash"], snapshot()["schema_hash"])
        finally:
            sql(f'DROP SCHEMA "{schema}" CASCADE')

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_catalog_schema_records_use_the_instance_record_id(self):
        iam = {"aws_iam": {"region": "eu-west-1"}}
        for host, auth, expected_id in [
            ("inventory.abcdefghijkl.eu-west-1.rds.amazonaws.com", iam, "inventory"),
            ("inventory.cluster-ro-abcdefghijkl.eu-west-1.rds.amazonaws.com", iam, "production/orders"),
            ("inventory.proxy-abcdefghijkl.eu-west-1.rds.amazonaws.com", iam, "production/orders"),
            ("inventory.abcdefghijkl.eu-west-1.rds.amazonaws.com", None, "production/orders"),
        ]:
            with self.subTest(host=host, iam=bool(auth)):
                item = target(auth=auth, databases=["orders", "billing"])
                item["host"] = host
                config = render(values(item))
                pipeline = flow(config, f"logs/{PREFIX}orders_catalog")
                records = collect_logs(config, pipeline, [
                    {"kind": "db.instance", "rds_instance_identifier": "connected-instance", "databases": "[]",
                     "extensions": "[]", "replication_slots": "[]", "settings": "[]"},
                    {"kind": "db.schema", "datname": "orders", "schema_variants": "[]"},
                    {"kind": "db.schema", "datname": "billing", "schema_variants": "[]"},
                ], [
                    {"type": "json_parser", "parse_to": "attributes"},
                    {"type": "move", "from": "attributes.kind", "to": "body"},
                ])
                identities = []
                for record in records:
                    attrs = {entry["key"]: entry["value"] for entry in record["attributes"]}
                    identity = attrs["otel.entity.id"]["kvlistValue"]["values"]
                    identities.append({entry["key"]: entry["value"]["stringValue"] for entry in identity})
                self.assertCountEqual(identities, [
                    {"db.instance.id": expected_id},
                    {"db.schema.instance.id": expected_id, "db.namespace": "orders"},
                    {"db.schema.instance.id": expected_id, "db.namespace": "billing"},
                ])

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_catalog_uses_resource_attributes_as_fallbacks(self):
        fallbacks = {"cx.aws.rds.engine": "postgres", "cloud.region": "eu-west-1",
                     "aws.rds.db_instance_identifier": "configured-instance"}
        item = target(
            auth={"aws_iam": {"region": "eu-west-1"}},
            resourceAttributes={**fallbacks, "cloud.account.id": "123456789012"},
        )
        config = render(values(item))
        pipeline = flow(config, f"logs/{PREFIX}orders_catalog")
        instance = {"kind": "db.instance", "databases": "[]", "extensions": "[]", "replication_slots": "[]", "settings": "[]"}
        records = collect_logs(config, pipeline, [
            {**instance, "scenario": "discovered", "rds_engine": "aurora-postgresql", "rds_region": "eu-north-1",
             "rds_instance_identifier": "connected-instance"},
            {**instance, "scenario": "fallback", "rds_engine": "", "rds_region": "", "rds_instance_identifier": ""},
            {"kind": "db.schema", "scenario": "schema-discovered", "datname": "postgres", "schema_variants": "[]",
             "rds_region": "eu-north-1"},
            {"kind": "db.schema", "scenario": "schema-fallback", "datname": "postgres", "schema_variants": "[]",
             "rds_region": ""},
        ], [
            {"type": "json_parser", "parse_to": "attributes"},
            {"type": "move", "from": "attributes.kind", "to": "body"},
        ])
        expected = {
            "discovered": {"cx.aws.rds.engine": "aurora-postgresql", "cloud.region": "eu-north-1",
                           "aws.rds.db_instance_identifier": "connected-instance"},
            "fallback": fallbacks,
            "schema-discovered": {**fallbacks, "cloud.region": "eu-north-1"},
            "schema-fallback": fallbacks,
        }
        actual = {}
        identities = {}
        for record in records:
            attrs = {entry["key"]: entry["value"] for entry in record["attributes"]}
            self.assertTrue({"rds_engine", "rds_region", "rds_instance_identifier"}.isdisjoint(attrs))
            scenario = attrs["scenario"]["stringValue"]
            actual[scenario] = {key: attrs[key]["stringValue"] for key in fallbacks}
            identity_key = "db.schema.instance.id" if scenario.startswith("schema-") else "db.instance.id"
            identity = {entry["key"]: entry["value"]["stringValue"]
                        for entry in attrs["otel.entity.id"]["kvlistValue"]["values"]}
            identities[scenario] = (identity[identity_key], attrs["cloud.account.id"]["stringValue"],
                                    attrs["cloud.region"]["stringValue"])
        self.assertEqual(actual, expected)
        self.assertEqual(identities["discovered"], ("production/orders", "123456789012", "eu-north-1"))
        self.assertEqual(identities["schema-discovered"], identities["discovered"])
        self.assertEqual(identities["fallback"], ("production/orders", "123456789012", "eu-west-1"))
        self.assertEqual(identities["schema-fallback"], identities["fallback"])

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_catalog_events_report_their_receiver_interval(self):
        configured = values(target(
            metrics={"enabled": False}, databases=["orders", "billing"], catalog={"enabled": True},
            receivers={"details": {"collectionInterval": "7m"}, "schema": {"collectionInterval": "30m"}},
        ))
        configured["config"] = {"receivers": {
            f"sql_query/{PREFIX}orders_schema_billing": {"collection_interval": "12m"},
        }}
        config = render(configured)
        pipeline = flow(config, f"logs/{PREFIX}orders_catalog")
        records = collect_logs(config, pipeline, [
            {"kind": "db.instance", "databases": "[]", "extensions": "[]", "replication_slots": "[]", "settings": "[]"},
            {"kind": "db.schema", "datname": "orders", "schema_variants": "[]"},
            {"kind": "db.schema", "datname": "billing", "schema_variants": "[]"},
        ], [
            {"type": "json_parser", "parse_to": "attributes"},
            {"type": "move", "from": "attributes.kind", "to": "body"},
        ])
        intervals = {}
        for record in records:
            attributes = {a["key"]: a["value"] for a in record["attributes"]}
            key = attributes.get("db.namespace", record["body"])["stringValue"]
            intervals[key] = int(attributes["otel.entity.interval"]["intValue"])
        self.assertEqual(intervals, {"db.instance": 420_000, "orders": 1_800_000, "billing": 720_000})

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_collector_filters_both_query_user_fields(self):
        config = render(values(target(metrics={"enabled": False}, querySamples={"enabled": True})))
        pipeline = flow(config, f"logs/{PREFIX}orders_queries")
        inputs = [{field: user} for field in ["postgresql.rolname", "user.name"]
                  for user in ["monitor", "otel", "rdsadmin", "otel_catalog", "application"]]
        records = collect_logs(config, pipeline, inputs, [{"type": "json_parser", "parse_to": "attributes"}])
        self.assertEqual(len(records), 2)
        for record in records:
            attributes = {a["key"]: a["value"].get("stringValue") for a in record["attributes"]}
            self.assertEqual(attributes["user.name"], "application")

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_collector_normalizes_and_redacts_activity_snapshots(self):
        config = render(values(target(metrics={"enabled": False}, activitySnapshots={"enabled": True})))
        pipeline = flow(config, f"logs/{PREFIX}orders_activity")
        inputs = [
            {"user.name": user, "db.query.text": query, "postgresql.pid": str(pid),
             "postgresql.queryid": "101", "postgresql.state": "active", "postgresql.total_exec_time": "12",
             "dbm.traceparent": traceparent, "message": f"{pid} active"}
            for pid, user, query, traceparent in [
                (1, "app", f"SELECT * FROM orders WHERE id = 42 AND email = 'secret' /*traceparent='{TRACEPARENT}'*/", TRACEPARENT),
                (2, "app", "SELECT 'incomplete secret", ""),
                (3, "app", "SELECT order２ FROM orders", f"00-{'0' * 32}-{SPAN_ID}-01"),
            ]
        ]
        records = collect_logs(config, pipeline, inputs, [
            {"type": "json_parser", "parse_to": "attributes"},
            {"type": "move", "from": "attributes.message", "to": "body"},
        ])
        self.assertEqual(len(records), 3)
        queries = {}
        for record in records:
            attributes = {a["key"]: next(iter(a["value"].values())) for a in record["attributes"]}
            pid = attributes["postgresql.pid"]
            self.assertEqual(record["eventName"], "db.server.query_sample")
            self.assertEqual(attributes["event.name"], "db.server.query_sample")
            self.assertEqual(record["body"]["stringValue"], f"{pid} active")
            self.assertEqual(attributes["postgresql.queryid"], "101")
            self.assertEqual(attributes["postgresql.state"], "active")
            self.assertEqual(attributes["postgresql.total_exec_time"], "12")
            self.assertNotIn("db.event.kind", attributes)
            self.assertNotIn("db.query.id", attributes)
            self.assertNotIn("dbm.raw_query", attributes)
            self.assertNotIn("dbm.activity_body", attributes)
            self.assertNotIn("dbm.traceparent", attributes)
            if pid == "1":
                self.assertEqual(attributes["trace.id"], TRACE_ID)
                self.assertEqual(attributes["span.id"], SPAN_ID)
                self.assertEqual(record["traceId"], TRACE_ID)
                self.assertEqual(record["spanId"], SPAN_ID)
            else:
                self.assertNotIn("trace.id", attributes)
                self.assertNotIn("span.id", attributes)
            queries[pid] = attributes.get("db.query.text")
        self.assertEqual(queries, {
            "1": "SELECT * FROM orders WHERE id = ? AND email = ?",
            "2": "SELECT ?",
            "3": "SELECT order2 FROM orders",
        })

    def test_postgresql_targets_enable_the_separate_schema_gate(self):
        gate = "--feature-gates=+receiver.postgresql.separateSchemaAttr"
        self.assertIn(gate, collector_args(values(target())))
        self.assertNotIn(gate, collector_args({"mode": "deployment"}))
        self.assertNotIn(gate, collector_args({"mode": "deployment", "presets": {"dbMonitoring": {"enabled": True}}}))
        for chosen in ["--feature-gates=-receiver.postgresql.separateSchemaAttr",
                       "--feature-gates=+receiver.postgresql.useOTelSemconv"]:
            with self.subTest(chosen=chosen):
                args = collector_args({**values(target()), "command": {"extraArgs": [chosen]}})
                self.assertNotIn(gate, args)
                self.assertIn(chosen, args)

    def test_supervised_collector_gets_the_separate_schema_gate(self):
        configured = values(target())
        configured["presets"]["fleetManagement"] = {"enabled": True, "supervisor": {"enabled": True}}
        self.assertIn('"--feature-gates=+receiver.postgresql.separateSchemaAttr",', render_documents(configured))

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_collector_qualifies_table_and_index_series_with_their_schema(self):
        config = render(values(target()))
        resources = collect_metric_resources(config, flow(config, "metrics/db_monitoring_postgresql"), [
            # With separateSchemaAttr: a table, an index on it, and a function (schema without table).
            {"postgresql.database.name": "shop", "postgresql.schema.name": "app", "postgresql.table.name": "orders"},
            {"postgresql.database.name": "shop", "postgresql.schema.name": "app", "postgresql.table.name": "orders",
             "postgresql.index.name": "orders_pkey"},
            {"postgresql.database.name": "shop", "postgresql.schema.name": "app"},
            # Without it, the receiver already qualifies tables and leaves indexes bare.
            {"postgresql.database.name": "shop", "postgresql.table.name": "audit.orders"},
        ])
        self.assertEqual(resources, [
            {"db.namespace": "shop", "db.collection.name": "app.orders"},
            {"db.namespace": "shop", "db.collection.name": "app.orders", "postgresql.index.name": "orders_pkey"},
            {"db.namespace": "shop"},
            {"db.namespace": "shop", "db.collection.name": "audit.orders"},
        ])



class TestPostgresqlStderr(unittest.TestCase):
    def setUp(self):
        self.log_values = {
            "mode": "daemonset",
            "presets": {
                "logsCollection": {"enabled": True},
                "kubernetesAttributes": {"enabled": True},
            },
        }

    def test_default_preset_is_opt_in(self):
        config = render(self.log_values)
        self.assertNotIn("routing/postgresql", config.get("connectors", {}))
        self.assertEqual(config["service"]["pipelines"]["logs"]["exporters"], ["debug"])
        self.log_values["presets"]["logsCollection"]["postgresql"] = None
        self.assertEqual(render(self.log_values), config)

    def test_routes_after_enrichment_and_before_stream_is_removed(self):
        values = self.log_values
        values["presets"]["logsCollection"].update({
            "postgresql": {"enabled": True},
            "reduceLogAttributes": {"enabled": True},
        })
        values["config"] = {"processors": {"k8s_attributes": {"extract": {"annotations": [
            {"from": "pod", "key": "custom.io/example", "tag_name": "example"}
        ]}}}}
        config = render(values)
        annotations = config["processors"]["k8s_attributes"]["extract"]["annotations"]
        self.assertEqual(
            [rule["key"] for rule in annotations],
            ["custom.io/example", "coralogix.com/db-monitoring"],
        )
        connector = config["connectors"]["routing/postgresql"]
        self.assertEqual(connector["default_pipelines"], ["logs/postgresql_default"])
        self.assertEqual(connector["table"][0]["condition"],
                         'resource.attributes["dbm.engine"] == "postgresql" and log.attributes["log.iostream"] == "stderr"')
        pipelines = config["service"]["pipelines"]
        self.assertIn("k8s_attributes", pipelines["logs"]["processors"])
        self.assertNotIn("transform/reduce_log_attributes", pipelines["logs"]["processors"])
        self.assertEqual(pipelines["logs"]["exporters"], ["routing/postgresql"])
        self.assertEqual(pipelines["logs/postgresql"]["processors"],
                         ["transform/postgresql_stderr", "transform/reduce_log_attributes"])
        self.assertEqual(pipelines["logs/postgresql_default"]["processors"], ["transform/reduce_log_attributes"])
        for branch in ("logs/postgresql", "logs/postgresql_default"):
            self.assertEqual(pipelines[branch]["exporters"], ["debug"])

    def test_custom_multiline_rule_can_select_stderr(self):
        self.log_values["presets"]["logsCollection"].update({
            "postgresql": {"enabled": True},
            "multilineConfigs": [
                {"containerName": {"value": "db"}, "stream": "stderr", "firstEntryRegex": "^CUSTOM"},
                {"containerName": {"value": "app"}, "firstEntryRegex": "^APP"},
            ],
        })
        config = render(self.log_values)
        operators = config["receivers"]["file_log"]["operators"]
        routes = next(op["routes"] for op in operators if op.get("default") == "clean-up-log-record")
        self.assertEqual([route["output"] for route in routes], ["db_stderr", "app", "postgresql-stderr-recombine"])
        self.assertIn('(attributes["log.iostream"]) == "stderr"', routes[0]["expr"])
        self.assertNotIn("log.iostream", routes[1]["expr"])
        self.assertIn('attributes["log.iostream"] == "stderr"', routes[2]["expr"])

    def test_database_routing_attribute_is_scoped_to_postgresql_stderr(self):
        self.log_values["presets"]["logsCollection"]["postgresql"] = {"enabled": True}
        self.log_values["presets"]["coralogixExporter"] = {
            "enabled": True, "domain": "example.com", "privateKey": "${env:CX_KEY}",
        }
        config = render(self.log_values)
        pipelines = config["service"]["pipelines"]
        for branch in ("logs/postgresql", "logs/postgresql_default"):
            self.assertEqual(pipelines[branch]["exporters"], ["debug", "coralogix"])
        self.assertNotIn("cx-source-integration-type", config["exporters"]["coralogix"]["logs"]["headers"])
        processor = "transform/postgresql_stderr"
        self.assertIn(processor, pipelines["logs/postgresql"]["processors"])
        self.assertNotIn(processor, pipelines["logs/postgresql_default"]["processors"])
        self.assertIn('set(attributes["cx.source.integration.type"], "db-logs")',
                      config["processors"][processor]["log_statements"][0]["statements"])

    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_instance_id_uses_the_owning_workload_of_any_kind(self):
        self.log_values["presets"]["logsCollection"]["postgresql"] = {"enabled": True}
        self.log_values["presets"]["metadata"] = {"clusterName": "production"}
        rendered = render(self.log_values)
        # Only the stderr transform: the agent's other components need node env vars to validate.
        config = {"processors": {"transform/postgresql_stderr": rendered["processors"]["transform/postgresql_stderr"]}}
        cases = {
            "statefulset": ({"k8s.statefulset.name": "orders-db"}, "production/databases/orders-db"),
            "deployment": ({"k8s.deployment.name": "orders-db"}, "production/databases/orders-db"),
            "daemonset": ({"k8s.daemonset.name": "orders-db"}, "production/databases/orders-db"),
            "bare pod": ({}, None),
        }
        for name, (owner, expected) in cases.items():
            with self.subTest(case=name):
                resource = {"k8s.namespace.name": "databases"} | owner
                operators = [{"type": "add", "field": f'resource["{key}"]', "value": value}
                             for key, value in resource.items()]
                pipeline = {"processors": ["transform/postgresql_stderr"]}
                resources = collect_logs(copy.deepcopy(config), pipeline, [{"body": "test"}], operators, resources=True)
                attrs = {a["key"]: a["value"].get("stringValue") for a in resources[0].get("attributes", [])}
                self.assertEqual(attrs.get("cx.db.instance.id"), expected)
                self.assertNotIn("k8s.workload.name", attrs)

    def test_requires_daemonset_and_kubernetes_attributes(self):
        self.log_values["presets"]["logsCollection"]["postgresql"] = {"enabled": True}
        self.log_values["mode"] = "deployment"
        with self.assertRaisesRegex(ValueError, "postgresql requires daemonset mode"):
            render(self.log_values)
        self.log_values["mode"] = "daemonset"
        self.log_values["presets"]["kubernetesAttributes"]["enabled"] = False
        with self.assertRaisesRegex(ValueError, "requires presets.logsCollection.enabled, presets.kubernetesAttributes.enabled"):
            render(self.log_values)


if __name__ == "__main__":
    unittest.main()
