import json
import os
import tempfile
import unittest

from getalmix.core.consent import (
    TERMS_VERSION,
    ConsentRequiredError,
    consent_path,
    ensure_cli_consent,
    has_consent,
    record_consent,
)


class ConsentTests(unittest.TestCase):
    def test_consent_is_persistent_versioned_and_interface_specific(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertFalse(has_consent("cli", config_dir=directory))
            path = record_consent("cli", config_dir=directory)
            self.assertTrue(has_consent("cli", config_dir=directory))
            self.assertFalse(has_consent("ui", config_dir=directory))
            payload = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(payload["terms_version"], TERMS_VERSION)
            self.assertTrue(payload["accepted"])
            self.assertTrue(payload["accepted_at"].endswith("Z"))

            payload["terms_version"] = "outdated"
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertFalse(has_consent("cli", config_dir=directory))

    def test_malformed_or_wrong_interface_records_do_not_grant_consent(self):
        with tempfile.TemporaryDirectory() as directory:
            path = consent_path("cli", config_dir=directory)
            path.parent.mkdir(parents=True, exist_ok=True)
            for content in ("not json", "[]", '{"accepted": true}'):
                with self.subTest(content=content):
                    path.write_text(content, encoding="utf-8")
                    self.assertFalse(has_consent("cli", config_dir=directory))
            record_consent("ui", config_dir=directory)
            self.assertFalse(has_consent("cli", config_dir=directory))

    def test_non_interactive_assembly_requires_explicit_acceptance(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(ConsentRequiredError):
                ensure_cli_consent(interactive=False, config_dir=directory)
            self.assertFalse(has_consent("cli", config_dir=directory))

            messages = []
            ensure_cli_consent(
                accept=True,
                interactive=False,
                output_func=messages.append,
                config_dir=directory,
            )
            self.assertTrue(has_consent("cli", config_dir=directory))
            self.assertEqual(len(messages), 1)

    def test_interactive_decline_does_not_write_a_record(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(ConsentRequiredError):
                ensure_cli_consent(
                    interactive=True,
                    input_func=lambda _: "no",
                    output_func=lambda _: None,
                    config_dir=directory,
                )
            self.assertFalse(consent_path("cli", config_dir=directory).exists())

    @unittest.skipIf(os.name == "nt", "POSIX permission bits are not available on Windows")
    def test_consent_record_is_not_world_readable_by_default(self):
        with tempfile.TemporaryDirectory() as directory:
            path = record_consent("cli", config_dir=directory)
            self.assertTrue(path.is_file())
            mode = path.stat().st_mode & 0o777
            self.assertEqual(mode & 0o044, 0)


if __name__ == "__main__":
    unittest.main()
