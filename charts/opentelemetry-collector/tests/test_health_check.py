"""Render health check endpoints and Kubernetes probes with Helm."""
import subprocess
import unittest

import yaml

from test_db_monitoring import CHART


def render(values):
    result = subprocess.run(
        ["helm", "template", "test", str(CHART), "-f", "-"],
        input=yaml.safe_dump(values), text=True, capture_output=True, check=True,
    )
    docs = list(yaml.safe_load_all(result.stdout))
    configmap = next(d for d in docs if d and d["kind"] == "ConfigMap" and "relay" in d.get("data", {}))
    workload = next(d for d in docs if d and d["kind"] == "DaemonSet")
    return yaml.safe_load(configmap["data"]["relay"]), workload["spec"]["template"]["spec"]["containers"][0]


class HealthCheckTests(unittest.TestCase):
    def test_distribution_hosts_and_custom_port(self):
        for extra, expected in [
            ({}, "${env:MY_POD_IP}:13131"),
            ({"networkMode": "ipv6"}, "[${env:MY_POD_IP}]:13131"),
            ({"distribution": "standalone"}, "${env:OTEL_LISTEN_INTERFACE:-127.0.0.1}:13131"),
            ({"distribution": "macos"}, "${env:OTEL_LISTEN_INTERFACE:-127.0.0.1}:13131"),
        ]:
            with self.subTest(extra=extra):
                values = {"mode": "daemonset", **extra,
                          "config": {"extensions": {"health_check": {"endpoint": "${env:MY_POD_IP}:13131"}}},
                          **{probe: {"httpGet": {"port": 13131}} for probe in ("startupProbe", "livenessProbe", "readinessProbe")}}
                config, container = render(values)
                self.assertEqual(config["extensions"]["health_check"]["endpoint"], expected)
                for probe in ("startupProbe", "livenessProbe", "readinessProbe"):
                    self.assertEqual(container[probe]["httpGet"]["port"], 13131)

    def test_default_and_non_numeric_endpoints(self):
        config, container = render({"mode": "daemonset"})
        self.assertEqual(config["extensions"]["health_check"]["endpoint"], "${env:MY_POD_IP}:13133")
        self.assertEqual(container["livenessProbe"]["httpGet"]["port"], 13133)
        config, _ = render({"mode": "daemonset", "config": {"extensions": {"health_check": {"endpoint": "${env:HEALTH_ENDPOINT}"}}}})
        self.assertEqual(config["extensions"]["health_check"]["endpoint"], "${env:HEALTH_ENDPOINT}")

    def test_explicit_probe_ports_remain_unchanged(self):
        config, container = render({"mode": "daemonset", "config": {"extensions": {"health_check": {"endpoint": ":13131"}}},
                                    "livenessProbe": {"httpGet": {"port": 14000}}})
        self.assertEqual(config["extensions"]["health_check"]["endpoint"], "${env:MY_POD_IP}:13131")
        self.assertEqual(container["livenessProbe"]["httpGet"]["port"], 14000)
        self.assertEqual(container["readinessProbe"]["httpGet"]["port"], 13133)
