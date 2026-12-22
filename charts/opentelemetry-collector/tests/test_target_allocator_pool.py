"""Render Target Allocator modes and check collector isolation."""
import subprocess
import unittest

import yaml

from test_db_monitoring import CHART


def render(values, *, check=True, release="test"):
    return subprocess.run(
        ["helm", "template", release, str(CHART), "-f", "-"],
        input=yaml.safe_dump(values), text=True, capture_output=True, check=check,
    )


def resources(rendered, kind):
    return [doc for doc in yaml.safe_load_all(rendered.stdout) if doc and doc["kind"] == kind]


class TargetAllocatorPoolTests(unittest.TestCase):
    def test_pool_preserves_agent_queue_and_uses_independent_exporters(self):
        rendered = render({
            "targetAllocator": {"enabled": True, "collectionMode": "statefulset",
                                "allocationStrategy": "per-node"},
            "presets": {"otlpExporter": {"enabled": True, "endpoint": "backend:4317"}},
            "hostNetwork": True,
            "extraVolumes": [{"name": "queue", "hostPath": {"path": "/var/lib/otel-queue"}}],
            "extraVolumeMounts": [{"name": "queue", "mountPath": "/var/lib/otel-queue"}],
            "config": {
                "extensions": {"file_storage": {"directory": "/var/lib/otel-queue"}},
                "exporters": {"otlp": {"sending_queue": {"storage": "file_storage"}}},
                "service": {"extensions": ["health_check", "file_storage"]},
            },
        })
        maps = [cm["data"] for cm in resources(rendered, "ConfigMap")]
        agent = yaml.safe_load(next(data["relay"] for data in maps if "relay" in data
                                    and "file_storage" in data["relay"]))
        pool = yaml.safe_load(next(data["relay"] for data in maps if "relay" in data
                                   and "target_allocator:" in data["relay"]))
        allocator = yaml.safe_load(next(data["targetallocator.yaml"] for data in maps
                                        if "targetallocator.yaml" in data))
        pod = resources(rendered, "StatefulSet")[0]["spec"]["template"]
        self.assertEqual(allocator["allocation_strategy"], "least-weighted")
        self.assertEqual(allocator["collector_selector"]["matchlabels"], pod["metadata"]["labels"])
        self.assertNotIn("target_allocator", agent["receivers"]["prometheus"])
        self.assertEqual(agent["exporters"]["otlp_grpc"]["sending_queue"]["storage"], "file_storage")
        self.assertEqual(pool["receivers"]["prometheus"]["target_allocator"]["collector_id"], "${env:MY_POD_NAME}")
        self.assertEqual(set(pool["service"]["pipelines"]), {"metrics"})
        self.assertNotIn("file_storage", pool["extensions"])
        self.assertNotIn("storage", pool["exporters"]["otlp_grpc"]["sending_queue"])
        self.assertFalse(pod["spec"].get("hostNetwork", False))
        self.assertTrue(all("configMap" in volume for volume in pod["spec"]["volumes"]))

    def test_pool_ignores_exporter_presets_for_other_signals(self):
        for coralogix_selection in ({"pipelines": ["logs"]}, {"pipelines": [], "pipeline": "logs"}):
            with self.subTest(coralogix_selection=coralogix_selection):
                rendered = render({
                    "targetAllocator": {"enabled": True, "collectionMode": "statefulset"},
                    "presets": {
                        "coralogixExporter": {
                            "enabled": True, "domain": "eu2.coralogix.com", **coralogix_selection,
                        },
                        "otlpExporter": {"enabled": True, "endpoint": "backend:4317", "pipelines": ["metrics"]},
                    },
                })
                configs = [cm["data"]["relay"] for cm in resources(rendered, "ConfigMap")
                           if cm["metadata"]["name"].endswith("-ta-pool")]
                pool = yaml.safe_load(configs[0])
                self.assertEqual(set(pool["exporters"]), {"otlp_grpc"})
                self.assertEqual(pool["service"]["pipelines"]["metrics"]["exporters"], ["otlp_grpc"])

    def test_hpa_and_monitor_target_the_pool(self):
        rendered = render({
            "targetAllocator": {"enabled": True, "collectionMode": "statefulset",
                                "pool": {"resources": {"limits": {"cpu": "250m"}}}},
            "autoscaling": {"enabled": True, "minReplicas": 3},
            "presets": {"coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com"}},
            "podMonitor": {"enabled": True},
            "ports": {"metrics": {"enabled": True}},
            "networkPolicy": {"enabled": True},
        })
        workload = resources(rendered, "StatefulSet")[0]
        hpa = resources(rendered, "HorizontalPodAutoscaler")[0]["spec"]
        self.assertEqual(hpa["scaleTargetRef"]["name"], workload["metadata"]["name"])
        self.assertEqual(hpa["scaleTargetRef"]["kind"], "StatefulSet")
        self.assertEqual(hpa["minReplicas"], 3)
        self.assertEqual(len(resources(rendered, "NetworkPolicy")), 2)
        self.assertEqual(len(resources(rendered, "PodMonitor")), 2)
        for cm in resources(rendered, "ConfigMap"):
            if "relay" in cm["data"]:
                receivers = yaml.safe_load(cm["data"]["relay"])["receivers"]
                if cm["metadata"]["name"].endswith("-agent"):
                    self.assertNotIn("prometheus", receivers)
                else:
                    self.assertNotIn("prometheus/self", receivers)

    def test_agent_retains_explicit_self_scrape_with_pod_monitor(self):
        for receiver in ("prometheus", "${env:SCRAPE_RECEIVER}"):
            with self.subTest(receiver=receiver):
                rendered = render({
                    "targetAllocator": {"enabled": True, "collectionMode": "statefulset"},
                    "presets": {
                        "coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com"},
                        "collectorMetrics": {"enabled": False},
                    },
                    "podMonitor": {"enabled": True},
                    "ports": {"metrics": {"enabled": True}},
                    "config": {"service": {"pipelines": {
                        "metrics/custom": {"receivers": [receiver], "exporters": ["debug"]},
                    }}},
                })
                agents = [cm["data"]["relay"] for cm in resources(rendered, "ConfigMap")
                          if cm["metadata"]["name"].endswith("-agent")]
                agent = yaml.safe_load(agents[0])
                self.assertIn("config", agent["receivers"]["prometheus"])
                self.assertNotIn("target_allocator", agent["receivers"]["prometheus"])
                self.assertNotIn("prometheus", agent["service"]["pipelines"]["metrics"]["receivers"])
                self.assertEqual(agent["service"]["pipelines"]["metrics/custom"]["receivers"], [receiver])

    def test_pool_name_leaves_space_for_ordinals(self):
        values = {
            "targetAllocator": {"enabled": True, "collectionMode": "statefulset"},
            "presets": {"coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com"}},
        }
        names = []
        for suffix in ("a", "b"):
            rendered = render(values, release="long-release-name-for-target-allocator-review-" + suffix)
            pool = resources(rendered, "StatefulSet")[0]
            name = pool["metadata"]["name"]
            self.assertLessEqual(len(name + "-2147483647"), 63)
            self.assertEqual(pool["spec"]["serviceName"], name)
            self.assertIn(name, [service["metadata"]["name"] for service in resources(rendered, "Service")])
            names.append(name)
        self.assertNotEqual(*names)

    def test_pool_monitor_ports_follow_monitor_type_and_precedence(self):
        for monitor, endpoint, valid in (
            ("podMonitor", {"portNumber": 8888}, True),
            ("serviceMonitor", {"portNumber": 8888}, False),
            ("podMonitor", {"targetPort": "metrics"}, True),
            ("serviceMonitor", {"targetPort": "metrics"}, True),
            ("serviceMonitor", {"targetPort": "8888"}, False),
            ("serviceMonitor", {"port": "wrong", "targetPort": 8888}, False),
        ):
            with self.subTest(monitor=monitor, endpoint=endpoint):
                rendered = render({
                    "targetAllocator": {"enabled": True, "collectionMode": "statefulset"},
                    "presets": {"coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com"}},
                    monitor: {"enabled": True, "metricsEndpoints": [endpoint]},
                }, check=False)
                self.assertEqual(rendered.returncode == 0, valid, rendered.stderr)

    def test_legacy_and_disabled_modes(self):
        for allocator in ({"enabled": True}, {"enabled": False, "collectionMode": "statefulset"}):
            with self.subTest(allocator=allocator):
                rendered = render({"targetAllocator": allocator, "resources": None})
                self.assertEqual(resources(rendered, "StatefulSet"), [])
                data = [cm["data"] for cm in resources(rendered, "ConfigMap") if "relay" in cm["data"]]
                self.assertEqual("target_allocator:" in data[0]["relay"], allocator["enabled"])

    def test_rejects_external_agent_config(self):
        rendered = render({
            "targetAllocator": {"enabled": True, "collectionMode": "statefulset"},
            "configMap": {"create": False, "existingName": "external"},
        }, check=False)
        self.assertNotEqual(rendered.returncode, 0)
        self.assertIn("requires configMap.create", rendered.stderr)


if __name__ == "__main__":
    unittest.main()
