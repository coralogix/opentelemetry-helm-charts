import unittest

from test_db_monitoring import render

FILTER = "filter/profiles_host_processes"


def profiles_values(**host_process_filter):
    return {"mode": "daemonset", "presets": {
        "profilesCollection": {"enabled": True},
        "profilesK8sAttributes": {"enabled": True},
        **({"profilesHostProcessFilter": host_process_filter} if host_process_filter else {}),
        "coralogixExporter": {"enabled": True, "pipeline": "all", "privateKey": "x"},
    }}


class ProfilesHostProcessesTests(unittest.TestCase):
    def test_host_processes_are_dropped_by_default_before_k8s_lookups(self):
        config = render(profiles_values())
        processors = config["service"]["pipelines"]["profiles"]["processors"]
        self.assertEqual(processors[:2], ["memory_limiter", FILTER])
        self.assertLess(processors.index(FILTER), processors.index("k8s_attributes/profiles"))
        self.assertEqual(config["processors"][FILTER]["profiles"]["profile"], [
            'instrumentation_scope.name == "go.opentelemetry.io/ebpf-profiler"'
            ' and resource.attributes["container.id"] == nil',
        ])

    def test_disabled_filter_keeps_host_processes(self):
        config = render(profiles_values(enabled=False))
        self.assertNotIn(FILTER, config["processors"])
        self.assertNotIn(FILTER, config["service"]["pipelines"]["profiles"]["processors"])

    def test_hosts_without_k8s_attributes_are_not_filtered(self):
        values = profiles_values()
        values["presets"]["profilesK8sAttributes"] = {"enabled": False}
        config = render(values)
        self.assertNotIn(FILTER, config["processors"])
        self.assertNotIn(FILTER, config["service"]["pipelines"]["profiles"]["processors"])

    def test_user_pinned_pipeline_gets_the_filter_once(self):
        values = profiles_values()
        values["config"] = {"service": {"pipelines": {"profiles": {
            "receivers": ["otlp"],
            "processors": ["memory_limiter", FILTER, "k8sattributes/profiles"],
            "exporters": ["coralogix"],
        }}}}
        processors = render(values)["service"]["pipelines"]["profiles"]["processors"]
        self.assertEqual(processors.count(FILTER), 1)


if __name__ == "__main__":
    unittest.main()
