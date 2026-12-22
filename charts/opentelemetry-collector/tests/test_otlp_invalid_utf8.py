from pathlib import Path
import subprocess
import unittest

import yaml


CHART = Path(__file__).resolve().parents[1]
SANITIZE_GATE = "+receiver.otlp.sanitizeInvalidUTF8"
REJECT_GATE = "+receiver.otlp.rejectInvalidUTF8"
PROFILES_GATE = "+service.profilesSupport"
POLICY = "presets.otlpReceiver.invalidUTF8"


def render(*settings):
    return subprocess.run(
        ["helm", "template", "test", str(CHART), "--set", "mode=deployment", *settings],
        capture_output=True, text=True,
    )


class OTLPInvalidUTF8Tests(unittest.TestCase):
    def test_operator_feature_gate_matches_policy(self):
        for policy, profiles_enabled, gates in (
            (None, False, None),
            ("none", False, None),
            (None, True, PROFILES_GATE),
            ("none", True, PROFILES_GATE),
            ("sanitize", False, SANITIZE_GATE),
            ("reject", False, REJECT_GATE),
            ("sanitize", True, SANITIZE_GATE + "," + PROFILES_GATE),
            ("reject", True, REJECT_GATE + "," + PROFILES_GATE),
        ):
            with self.subTest(policy=policy, profiles_enabled=profiles_enabled):
                args = ["--set", "collectorCRD.generate=true"]
                if policy:
                    args += ["--set", f"{POLICY}={policy}"]
                if profiles_enabled:
                    args += [
                        "--set", "presets.profilesCollection.enabled=true,presets.otlpReceiver.enabled=true",
                        "--set", "config.service.pipelines.profiles.exporters[0]=debug",
                    ]
                result = render(*args)
                self.assertEqual(result.returncode, 0, result.stderr)
                spec = next(
                    document["spec"]
                    for document in yaml.safe_load_all(result.stdout)
                    if document and document["kind"] == "OpenTelemetryCollector"
                )
                if profiles_enabled:
                    profiles = spec["config"]["service"]["pipelines"]["profiles"]
                    self.assertEqual(profiles["receivers"], ["otlp"])
                    self.assertEqual(profiles["exporters"], ["debug"])
                if gates:
                    self.assertEqual(spec.get("args", {}).get("feature-gates"), gates)
                else:
                    self.assertNotIn("args", spec)

    def test_preserves_custom_gate_order_with_manual_receiver(self):
        custom = "--feature-gates=-receiver.otlp.sanitizeInvalidUTF8,+receiver.otlp.rejectInvalidUTF8"
        result = render(
            "--set", f"{POLICY}=sanitize,presets.otlpReceiver.enabled=false",
            "--set", "config.receivers.otlp/manual.protocols.grpc.endpoint=0.0.0.0:4317",
            "--set", "config.service.pipelines.logs.receivers[0]=otlp/manual",
            "--set-string", "command.extraArgs[0]=" + custom.replace(",", r"\,"),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        workload = next(
            document for document in yaml.safe_load_all(result.stdout)
            if document and document["kind"] == "Deployment"
        )
        command = workload["spec"]["template"]["spec"]["containers"][0]["command"]
        self.assertEqual(command[-2:], ["--feature-gates=" + SANITIZE_GATE, custom])

    def test_supervised_policy_changes_update_workload_checksum(self):
        for mode, kind in (
            ("daemonset", "DaemonSet"),
            ("deployment", "Deployment"),
            ("statefulset", "StatefulSet"),
        ):
            checksums = set()
            for policy, gate in (("none", None), ("sanitize", SANITIZE_GATE), ("reject", REJECT_GATE)):
                with self.subTest(mode=mode, policy=policy):
                    result = render(
                        "--set", f"mode={mode},{POLICY}={policy}",
                        "--set", "presets.fleetManagement.enabled=true,presets.fleetManagement.supervisor.enabled=true",
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    docs = [doc for doc in yaml.safe_load_all(result.stdout) if doc]
                    workload = next(doc for doc in docs if doc["kind"] == kind)
                    annotations = workload["spec"]["template"]["metadata"]["annotations"]
                    checksums.add(annotations["checksum/supervisor-config"])
                    supervisor = next(
                        doc["data"]["supervisor.yaml"]
                        for doc in docs
                        if doc["kind"] == "ConfigMap" and "supervisor.yaml" in doc.get("data", {})
                    )
                    args = yaml.safe_load(supervisor)["agent"]["args"]
                    self.assertEqual("--feature-gates=" + SANITIZE_GATE in args, gate == SANITIZE_GATE)
                    self.assertEqual("--feature-gates=" + REJECT_GATE in args, gate == REJECT_GATE)
            self.assertEqual(len(checksums), 3, mode)

    def test_rejects_invalid_policy(self):
        result = render("--set", f"{POLICY}=drop")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalidUTF8", result.stderr)
        self.assertIn("must be one of", result.stderr)
