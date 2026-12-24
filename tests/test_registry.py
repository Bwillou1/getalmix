import unittest
from unittest.mock import patch

from getalmix.core.registry import SkillRegistry


class RegistryTests(unittest.TestCase):
    def test_discovers_and_prefers_native_hls(self):
        registry = SkillRegistry(auto_discover=True)
        names = {skill.name for skill in registry.list()}
        self.assertIn("hls_stream", names)
        self.assertIn("external_wrap", names)
        selected = registry.detect("https://example.org/live.m3u8")
        self.assertEqual(selected.name, "hls_stream")
        self.assertTrue(selected.native)

    def test_falls_back_to_external_wrapper(self):
        registry = SkillRegistry(auto_discover=True)
        selected = registry.detect("https://example.org/movie")
        self.assertEqual(selected.name, "external_wrap")

    @patch("getalmix.core.registry.importlib.metadata.entry_points")
    def test_third_party_plugins_are_not_loaded_by_default(self, entry_points):
        SkillRegistry(auto_discover=True)
        entry_points.assert_not_called()


if __name__ == "__main__":
    unittest.main()
