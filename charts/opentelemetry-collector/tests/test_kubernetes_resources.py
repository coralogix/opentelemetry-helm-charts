import os
import unittest

from test_db_monitoring import collect_logs, render

DYNAMIC_RESOURCE_ALLOCATION = "k8sobjects/dynamic_resource_allocation"
KARPENTER = "k8sobjects/karpenter"
REMOVE_USER_DATA = "transform/remove_ec2nodeclass_user_data"


def resource_catalog(kubernetes_resources, pipeline_overrides=None):
    config = render({
        "mode": "deployment",
        "presets": {"kubernetesResources": {"enabled": True, **kubernetes_resources}},
        "config": {"service": {"pipelines": {"logs/resource_catalog": pipeline_overrides or {}}}},
    })
    return config["receivers"], config["service"]["pipelines"]["logs/resource_catalog"]


class KarpenterResourcesTests(unittest.TestCase):
    def test_karpenter_is_collected_by_default_without_user_data(self):
        receivers, pipeline = resource_catalog({})
        collected = [(o["name"], o["mode"]) for o in receivers[KARPENTER]["objects"]
                     if o["group"].startswith("karpenter.")]
        self.assertEqual(collected, [
            ("nodepools", "pull"), ("ec2nodeclasses", "pull"),
            ("nodepools", "watch"), ("ec2nodeclasses", "watch"),
        ])
        self.assertIn(KARPENTER, pipeline["receivers"])
        self.assertIn(REMOVE_USER_DATA, pipeline["processors"])

    def test_user_data_is_removed_with_custom_processors(self):
        _, pipeline = resource_catalog({}, {"processors": ["memory_limiter", "transform/entity-event"]})
        self.assertIn(KARPENTER, pipeline["receivers"])
        self.assertEqual(pipeline["processors"], ["memory_limiter", "transform/entity-event", REMOVE_USER_DATA])

    def test_karpenter_can_be_turned_off(self):
        receivers, pipeline = resource_catalog({"karpenter": {"enabled": False}})
        self.assertNotIn(KARPENTER, receivers)
        self.assertEqual(pipeline["receivers"], ["k8sobjects/resource_catalog"])
        self.assertNotIn(REMOVE_USER_DATA, pipeline["processors"])


class DynamicResourceAllocationTests(unittest.TestCase):
    def test_devices_and_claims_are_collected_when_turned_on(self):
        receivers, pipeline = resource_catalog({"dynamicResourceAllocation": {"enabled": True}})
        collected = [(o["name"], o["mode"]) for o in receivers[DYNAMIC_RESOURCE_ALLOCATION]["objects"]
                     if o["group"] == "resource.k8s.io"]
        self.assertEqual(collected, [
            ("deviceclasses", "pull"), ("resourceslices", "pull"), ("resourceclaims", "pull"),
            ("deviceclasses", "watch"), ("resourceslices", "watch"), ("resourceclaims", "watch"),
        ])
        self.assertIn(DYNAMIC_RESOURCE_ALLOCATION, pipeline["receivers"])

    def test_dynamic_resource_allocation_is_off_by_default(self):
        receivers, pipeline = resource_catalog({})
        self.assertNotIn(DYNAMIC_RESOURCE_ALLOCATION, receivers)
        self.assertNotIn(DYNAMIC_RESOURCE_ALLOCATION, pipeline["receivers"])


def pod(name, *, owner=None, resources=None, status=None, **spec):
    metadata = {"name": name}
    if owner:
        metadata["ownerReferences"] = [{"kind": owner, "name": "owner"}]
    return {"kind": "Pod", "metadata": metadata,
            "spec": {"containers": [{"name": "main", "resources": resources or {}}], **spec},
            "status": {"phase": "Running", **(status or {})}}


def pod_name(body):
    fields = {f["key"]: f["value"] for f in body["kvlistValue"]["values"]}
    if "object" in fields:
        return pod_name(fields["object"])
    metadata = {f["key"]: f["value"] for f in fields["metadata"]["kvlistValue"]["values"]}
    return metadata["name"]["stringValue"]


class PodFilterTests(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("OTELCOL_BINARY"), "Set OTELCOL_BINARY to the collector version in Chart.yaml")
    def test_pods_that_use_devices_are_kept_whatever_owns_them(self):
        kept = [
            pod("deployment", owner="ReplicaSet"),
            pod("nvidia", resources={"limits": {"cpu": "1", "nvidia.com/gpu": "1"}}),
            pod("nvidia-shared", resources={"limits": {"nvidia.com/gpu.shared": "1"}}),
            pod("nvidia-mig", resources={"requests": {"nvidia.com/mig-1g.10gb": "1"}}),
            pod("nvidia-virtual-machine", owner="VirtualMachineInstance",
                resources={"limits": {"nvidia.com/GA102GL_A10": "1"}}),
            pod("amd", owner="RayCluster", resources={"limits": {"amd.com/gpu": "1"}}),
            pod("intel", resources={"limits": {"gpu.intel.com/xe": "1"}}),
            pod("claim", owner="Workflow", resourceClaims=[{"name": "gpu", "resourceClaimName": "gpu"}]),
            pod("claim-by-class-name", resources={"limits": {"deviceclass.resource.kubernetes.io/gpu": "1"}}),
            pod("claim-by-custom-name", resources={"limits": {"example.com/gpu": "1"}},
                status={"extendedResourceClaimStatus": {"resourceClaimName": "gpu"}}),
        ]
        dropped = [
            pod("bare", resources={"limits": {"cpu": "1"}}),
            pod("workflow", owner="Workflow"),
            pod("other-device", resources={"limits": {"example.com/nic": "1"}}),
            pod("gpu-node-without-gpu", nodeSelector={"nvidia.com/gpu": "true"},
                tolerations=[{"key": "nvidia.com/gpu", "operator": "Exists"}]),
        ]
        for mode, wrap in [("pull", lambda p: p), ("watch", lambda p: {"type": "ADDED", "object": p})]:
            with self.subTest(mode=mode):
                config = render({"mode": "deployment", "presets": {"kubernetesResources": {"enabled": True}}})
                records = collect_logs(config, {"processors": ["filter/workflow"]},
                                       [wrap(p) for p in dropped + kept], [{"type": "json_parser", "parse_to": "body"}])
                self.assertEqual([pod_name(r["body"]) for r in records], [p["metadata"]["name"] for p in kept])


if __name__ == "__main__":
    unittest.main()
