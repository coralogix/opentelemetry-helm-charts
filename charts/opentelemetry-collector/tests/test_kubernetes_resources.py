import unittest

from test_db_monitoring import render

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


if __name__ == "__main__":
    unittest.main()
