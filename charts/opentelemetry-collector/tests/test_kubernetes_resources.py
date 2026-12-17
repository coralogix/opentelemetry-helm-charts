import unittest

from test_db_monitoring import render

REMOVE_USER_DATA = "transform/remove_ec2nodeclass_user_data"


def karpenter_collection(kubernetes_resources):
    config = render({"mode": "deployment", "presets": {
        "kubernetesResources": {"enabled": True, **kubernetes_resources},
    }})
    objects = config["receivers"]["k8sobjects/karpenter"]["objects"]
    collected = [(o["name"], o["mode"]) for o in objects if o["group"].startswith("karpenter.")]
    return collected, config["service"]["pipelines"]["logs/resource_catalog"]["processors"]


class KarpenterResourcesTests(unittest.TestCase):
    def test_node_pools_are_collected_by_default(self):
        collected, processors = karpenter_collection({})
        self.assertEqual(collected, [("nodepools", "pull"), ("nodepools", "watch")])
        self.assertNotIn(REMOVE_USER_DATA, processors)

    def test_ec2_node_classes_are_opt_in_and_lose_their_user_data(self):
        collected, processors = karpenter_collection({"ec2NodeClasses": {"enabled": True}})
        self.assertEqual(collected, [
            ("nodepools", "pull"), ("ec2nodeclasses", "pull"),
            ("nodepools", "watch"), ("ec2nodeclasses", "watch"),
        ])
        self.assertIn(REMOVE_USER_DATA, processors)


if __name__ == "__main__":
    unittest.main()
