import json, pathlib, unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]


class TestRegistrySchemaConsistency(unittest.TestCase):
    def test_registry_json_providers_have_required_fields_and_examples(self):
        reg = json.loads((ROOT / "packages" / "python" / "open_ratelimit_registry" / "registry.json").read_text(encoding="utf-8"))
        providers = reg["providers"]
        self.assertGreaterEqual(len(providers), 25)
        for pid, spec in providers.items():
            with self.subTest(provider=pid):
                self.assertIn("examples", spec)
                self.assertGreaterEqual(len(spec["examples"]), 1)
                for ex in spec["examples"]:
                    self.assertIn("headers", ex)
                    self.assertIn("status", ex)
                    self.assertIn("expected", ex)
