import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import patch

from getalmix.cli import main


class FormatsCLITests(unittest.TestCase):
    def run_cli(self, arguments):
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = main(arguments)
        return code, stdout.getvalue(), stderr.getvalue()

    def test_formats_command_does_not_require_assembly_consent(self):
        code, stdout, error = self.run_cli(["formats", "--json"])
        self.assertEqual(code, 0, error)
        payload = json.loads(stdout)
        self.assertIn("mp4", {item["name"] for item in payload})

    def test_new_pipeline_flags_are_forwarded(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble",
                return_value={"output": "/tmp/result.mp4", "sha256": "abc"},
            ) as assemble, patch("sys.stdin.isatty", return_value=False):
                code, _, error = self.run_cli([
                    "https://example.org/video",
                    "--accept-terms",
                    "--format", "mp4",
                    "--quality", "720p",
                    "--cut", "1-2",
                    "--lang", "fr",
                ])
            self.assertEqual(code, 0, error)
            self.assertEqual(assemble.call_args.kwargs["format"], "mp4")
            self.assertEqual(assemble.call_args.kwargs["quality"], "720p")
            self.assertEqual(assemble.call_args.kwargs["cut"], "1-2")
            self.assertEqual(assemble.call_args.kwargs["language"], "fr")

    def test_browser_cookie_aliases_are_not_silently_supported(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble"
            ) as assemble:
                code, _, error = self.run_cli([
                    "https://example.org/video", "--accept-terms", "--cookies", "chrome"
                ])
            self.assertEqual(code, 1)
            self.assertIn("explicit Netscape", error)
            assemble.assert_not_called()


if __name__ == "__main__":
    unittest.main()
