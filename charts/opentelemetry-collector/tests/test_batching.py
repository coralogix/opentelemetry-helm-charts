import unittest

from test_db_monitoring import render


class BatchingTests(unittest.TestCase):
    def test_debug_only_pipelines_have_no_batching_in_all_modes(self):
        for mode in ("daemonset", "deployment", "statefulset"):
            with self.subTest(mode=mode):
                config = render({"mode": mode, "presets": {
                    "batch": {"enabled": True, "sendBatchSize": 256, "sendBatchMaxSize": 512, "timeout": "60s"},
                    "otlpReceiver": {"enabled": True},
                }})
                self.assertEqual(config["exporters"], {"debug": {}})
                self.assertNotIn("batch", config["processors"])
                self.assertNotIn("queue_batch", config["processors"])
                self.assertEqual(config["service"]["pipelines"]["logs"]["processors"], ["memory_limiter"])

    def test_coralogix_keeps_byte_batching_as_the_only_stage(self):
        config = render({"mode": "deployment", "presets": {
            "otlpReceiver": {"enabled": True},
            "batch": {"enabled": True},
            "coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com"},
        }, "config": {"exporters": {"coralogix": {"protocol": "grpc"}}}})
        self.assertEqual(config["exporters"]["coralogix"]["sending_queue"]["batch"], {
            "sizer": "bytes", "min_size": 1048576, "max_size": 2097152, "flush_timeout": "250ms",
        })
        self.assertEqual(config["exporters"]["debug"], {})
        self.assertNotIn("queue_batch", config["processors"])
        self.assertEqual(config["service"]["pipelines"]["logs"]["processors"], ["memory_limiter"])

    def test_connector_forwards_unbatched_data_to_coralogix(self):
        config = render({"mode": "deployment", "presets": {
            "coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com", "pipelines": ["none"]},
        }, "config": {
            "receivers": {"otlp": {"protocols": {"grpc": {}}}},
            "connectors": {"forward": {}},
            "exporters": {"debug": {"verbosity": "detailed"}},
            "service": {"pipelines": {
                "logs": {"receivers": ["otlp"], "exporters": ["forward", "debug"]},
                "logs/forwarded": {"receivers": ["forward"], "exporters": ["coralogix"]},
                "traces": {"receivers": ["otlp"], "exporters": ["debug"]},
            }},
        }})
        self.assertEqual(config["exporters"]["debug"], {"verbosity": "detailed"})
        self.assertEqual(config["exporters"]["coralogix"]["sending_queue"]["batch"]["sizer"], "bytes")
        pipelines = config["service"]["pipelines"]
        self.assertEqual(pipelines["logs"]["exporters"], ["forward", "debug"])
        self.assertEqual(pipelines["logs"]["processors"], ["memory_limiter"])
        self.assertEqual(pipelines["traces"]["exporters"], ["debug"])
        self.assertEqual(pipelines["traces"]["processors"], ["memory_limiter"])
        self.assertEqual(pipelines["logs/forwarded"].get("processors", []), [])

    def test_coralogix_only_batches_after_head_sampling(self):
        config = render({"mode": "daemonset", "presets": {
            "otlpReceiver": {"enabled": True},
            "batch": {"enabled": True},
            "coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com"},
            "headSampling": {"enabled": True},
        }})
        traces = config["service"]["pipelines"]["traces/sampled"]
        self.assertEqual(traces["exporters"], ["coralogix"])
        self.assertEqual(traces["processors"], ["probabilistic_sampler"])
        self.assertEqual(config["exporters"]["coralogix"]["sending_queue"]["batch"]["max_size"], 2097152)

    def test_respects_disabled_exporter_queue_without_a_pipeline_fallback(self):
        config = render({"mode": "deployment", "presets": {
            "batch": {"enabled": True}, "otlpReceiver": {"enabled": True},
            "coralogixExporter": {"enabled": True, "domain": "eu2.coralogix.com", "sendingQueue": {"enabled": False}},
        }})
        self.assertFalse(config["exporters"]["coralogix"]["sending_queue"]["enabled"])
        self.assertEqual(config["exporters"]["debug"], {})
        self.assertEqual(config["service"]["pipelines"]["logs"]["processors"], ["memory_limiter"])

    def test_custom_exporter_and_processor_remain_as_configured(self):
        config = render({"mode": "deployment", "presets": {
            "otlpReceiver": {"enabled": True}, "batch": {"enabled": True},
        }, "config": {
            "exporters": {"otlp_grpc/custom": {"endpoint": "localhost:4317"}},
            "service": {"pipelines": {"logs": {
                "exporters": ["otlp_grpc/custom"], "processors": ["memory_limiter", "batch/manual"],
            }}},
            "processors": {"batch/manual": {"timeout": "${env:BATCH_TIMEOUT}"}},
        }})
        self.assertEqual(config["exporters"]["otlp_grpc/custom"], {"endpoint": "localhost:4317"})
        self.assertEqual(config["processors"]["batch/manual"], {"timeout": "${env:BATCH_TIMEOUT}"})
        self.assertEqual(config["service"]["pipelines"]["logs"]["processors"], ["memory_limiter", "batch/manual"])

    def test_load_balancing_preset_batches_on_the_original_exporter(self):
        config = render({"mode": "daemonset", "presets": {
            "otlpReceiver": {"enabled": True},
            "batch": {"enabled": True, "sendBatchSize": 512, "sendBatchMaxSize": 1024, "timeout": "60s"},
            "loadBalancing": {"enabled": True, "hostname": "localhost", "pipelines": ["metrics", "traces"]},
        }})
        self.assertEqual(set(config["exporters"]), {"loadbalancing", "debug"})
        self.assertEqual(config["exporters"]["loadbalancing"]["sending_queue"]["batch"], {
            "sizer": "items", "min_size": 512, "max_size": 1024, "flush_timeout": "60s",
        })
        for signal in ("metrics", "traces"):
            self.assertIn("loadbalancing", config["service"]["pipelines"][signal]["exporters"])

    def test_preserves_load_balancing_child_batching(self):
        downstream = {"batch": {"sizer": "items", "min_size": 100}}
        config = render({"mode": "daemonset", "presets": {
            "otlpReceiver": {"enabled": True}, "batch": {"enabled": True},
            "loadBalancing": {"enabled": True, "hostname": "localhost"},
        }, "config": {"exporters": {"loadbalancing": {"protocol": {"otlp": {"sending_queue": downstream}}}}}})
        exporter = config["exporters"]["loadbalancing"]
        self.assertNotIn("sending_queue", exporter)
        self.assertEqual(exporter["protocol"]["otlp"]["sending_queue"], downstream)

    def test_otlp_preset_batches_with_either_exporter_name(self):
        for rewrite, name in ((True, "otlp_grpc"), (False, "otlp")):
            with self.subTest(rewrite=rewrite):
                config = render({"mode": "deployment", "rewriteDeprecatedComponentNames": rewrite, "presets": {
                    "otlpReceiver": {"enabled": True},
                    "batch": {"enabled": True, "timeout": "0s"},
                    "otlpExporter": {"enabled": True, "endpoint": "localhost:4317", "pipelines": ["logs"]},
                }})
                self.assertEqual(set(config["exporters"]), {"debug", name})
                self.assertEqual(config["exporters"][name]["sending_queue"]["batch"], {
                    "sizer": "items", "min_size": 0, "max_size": 2048, "flush_timeout": "200ms",
                })
                self.assertIn(name, config["service"]["pipelines"]["logs"]["exporters"])

    def test_keeps_explicit_otlp_queue_override(self):
        for queue in ({"enabled": False}, {"batch": {"sizer": "bytes", "min_size": 100}}):
            with self.subTest(queue=queue):
                config = render({"mode": "deployment", "presets": {
                    "otlpReceiver": {"enabled": True}, "batch": {"enabled": True},
                    "otlpExporter": {"enabled": True, "endpoint": "localhost:4317", "pipelines": ["logs"]},
                }, "extraConfig": {
                    "exporters": {"otlp_grpc": {"sending_queue": queue}},
                    "service": {"pipelines": {}},
                }})
                self.assertEqual(config["exporters"]["otlp_grpc"]["sending_queue"], queue)

    def test_presets_default_to_byte_based_batching(self):
        config = render({"mode": "daemonset", "presets": {
            "profilesCollection": {"enabled": True}, "otlpReceiver": {"enabled": True},
            "loadBalancing": {"enabled": True, "hostname": "localhost"},
            "otlpExporter": {"enabled": True, "endpoint": "localhost:4317", "pipelines": ["profiles"]},
        }})
        self.assertEqual(config["service"]["pipelines"]["profiles"]["exporters"], ["otlp_grpc"])
        for exporter, num_consumers, queue_size in (
            ("loadbalancing", 20, 314572800),
            ("otlp_grpc", 10, 209715200),
        ):
            with self.subTest(exporter=exporter):
                self.assertEqual(config["exporters"][exporter]["sending_queue"], {
                    "enabled": True, "num_consumers": num_consumers, "sizer": "bytes", "queue_size": queue_size,
                    "batch": {"sizer": "bytes", "min_size": 1048576, "max_size": 2097152, "flush_timeout": "250ms"},
                })

    def test_preset_queues_can_override_defaults_independently(self):
        config = render({"mode": "deployment", "presets": {
            "otlpReceiver": {"enabled": True},
            "loadBalancing": {"enabled": True, "hostname": "localhost", "sendingQueue": {
                "numConsumers": 3, "sizer": "requests", "queueSize": 100,
                "batch": {"sizer": "items", "minSize": 4, "maxSize": 8, "flushTimeout": "100ms"},
            }},
            "otlpExporter": {"enabled": True, "endpoint": "localhost:4317", "sendingQueue": {
                "batch": None, "blockOnOverflow": True, "waitForResult": False, "storage": "file_storage",
            }},
        }})
        self.assertEqual(config["exporters"]["loadbalancing"]["sending_queue"], {
            "enabled": True, "num_consumers": 3, "sizer": "requests", "queue_size": 100,
            "batch": {"sizer": "items", "min_size": 4, "max_size": 8, "flush_timeout": "100ms"},
        })
        self.assertEqual(config["exporters"]["otlp_grpc"]["sending_queue"], {
            "enabled": True, "num_consumers": 10, "sizer": "bytes", "queue_size": 209715200,
            "batch": None, "block_on_overflow": True, "wait_for_result": False, "storage": "file_storage",
        })

    def test_preset_queue_can_be_disabled(self):
        config = render({"mode": "deployment", "presets": {
            "otlpReceiver": {"enabled": True},
            "loadBalancing": {"enabled": True, "hostname": "localhost", "sendingQueue": {"enabled": False}},
        }})
        self.assertEqual(config["exporters"]["loadbalancing"]["sending_queue"], {"enabled": False})
