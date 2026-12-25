import hashlib
import io
import json
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

from getalmix.cli import main
from getalmix.core.consent import consent_path, has_consent
from getalmix.core.verifier import receipt_path_for


class CLITests(unittest.TestCase):
    def run_cli(self, arguments):
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = main(arguments)
        return code, stdout.getvalue(), stderr.getvalue()

    def test_missing_verify_file_is_a_clean_error(self):
        with tempfile.TemporaryDirectory() as directory:
            missing = Path(directory) / "missing.ts"
            code, _, error = self.run_cli(["verify", str(missing)])
        self.assertEqual(code, 1)
        self.assertIn("getalmix:", error)
        self.assertNotIn("Traceback", error)

    def test_corrupt_receipt_is_a_clean_error(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "movie.ts"
            output.write_bytes(b"data")
            receipt_path_for(output).write_text("not json", encoding="utf-8")
            code, _, error = self.run_cli(["verify", str(output)])
        self.assertEqual(code, 1)
        self.assertIn("Unreadable JSON receipt", error)
        self.assertNotIn("Traceback", error)

    def test_verify_uses_sidecar_and_reports_one_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "movie.ts"
            payload = b"verified payload"
            output.write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()
            receipt_path_for(output).write_text(
                json.dumps({"sha256": digest}), encoding="utf-8"
            )
            code, stdout, error = self.run_cli(["verify", str(output), "--json"])
        self.assertEqual(code, 0, error)
        self.assertTrue(json.loads(stdout)["valid"])
        self.assertEqual(json.loads(stdout)["sha256"], digest)

    def test_invalid_explicit_digest_returns_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "movie.ts"
            output.write_bytes(b"data")
            code, _, _ = self.run_cli(["verify", str(output), "0" * 64])
            self.assertEqual(code, 1)

    def test_verify_prints_provenance_card_on_tty(self):
        class TTYBuffer(io.StringIO):
            def isatty(self):
                return True

        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "movie.ts"
            payload = b"card payload"
            output.write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()
            receipt_path_for(output).write_text(
                json.dumps({"sha256": digest, "created_at": "2026-12-25T00:00:00Z"}),
                encoding="utf-8",
            )
            stdout = TTYBuffer()
            stderr = io.StringIO()
            with redirect_stdout(stdout), redirect_stderr(stderr):
                code = main(["verify", str(output)])
            text = stdout.getvalue()
        self.assertEqual(code, 0, stderr.getvalue())
        self.assertIn("getalmix verify", text)
        self.assertIn("AUTHENTIC", text)
        self.assertIn(digest, text)
        self.assertIn("2026-12-25T00:00:00Z", text)

    def test_verify_card_reports_mismatch_with_failure_exit(self):
        class TTYBuffer(io.StringIO):
            def isatty(self):
                return True

        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "movie.ts"
            output.write_bytes(b"data")
            stdout = TTYBuffer()
            with redirect_stdout(stdout), redirect_stderr(io.StringIO()):
                code = main(["verify", str(output), "0" * 64])
            text = stdout.getvalue()
        self.assertEqual(code, 1)
        self.assertIn("MISMATCH", text)

    def test_verify_keeps_plain_output_for_pipes(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "movie.ts"
            payload = b"plain payload"
            output.write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()
            code, stdout, _ = self.run_cli(["verify", str(output), digest])
        self.assertEqual(code, 0)
        self.assertIn(f"OK : {output}", stdout)
        self.assertIn(digest, stdout)

    def test_sites_summarizes_local_extractors(self):
        listing = subprocess.CompletedProcess(
            [], 0, "youtube\nfacebook\nfacebook:reel\ninstagram\n", ""
        )
        with patch("getalmix.cli.shutil.which", return_value="/usr/bin/yt-dlp"), patch(
            "getalmix.cli.subprocess.run", return_value=listing
        ):
            code, stdout, error = self.run_cli(["sites"])
        self.assertEqual(code, 0, error)
        self.assertIn("4 extractors", stdout)
        self.assertIn("Facebook", stdout)

    def test_sites_filters_by_query(self):
        listing = subprocess.CompletedProcess(
            [], 0, "youtube\nfacebook\nfacebook:reel\ninstagram\n", ""
        )
        with patch("getalmix.cli.shutil.which", return_value="/usr/bin/yt-dlp"), patch(
            "getalmix.cli.subprocess.run", return_value=listing
        ):
            code, stdout, error = self.run_cli(["sites", "facebook"])
        self.assertEqual(code, 0, error)
        self.assertIn("facebook", stdout)
        self.assertIn("facebook:reel", stdout)
        self.assertNotIn("youtube", stdout)

    def test_sites_without_yt_dlp_is_a_clean_error(self):
        with patch("getalmix.cli.shutil.which", return_value=None):
            code, _, error = self.run_cli(["sites"])
        self.assertEqual(code, 1)
        self.assertIn("yt-dlp", error)
        self.assertNotIn("Traceback", error)

    def test_first_assembly_requires_explicit_consent(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble"
            ) as assemble, patch("sys.stdin.isatty", return_value=False):
                code, _, error = self.run_cli(["https://example.org/media.m3u8"])
                self.assertEqual(code, 1)
                self.assertIn("--accept-terms", error)
                assemble.assert_not_called()
                self.assertFalse(has_consent("cli", config_dir=directory))

                assemble.return_value = {"output": "/tmp/result.ts", "sha256": "abc"}
                code, _, error = self.run_cli(
                    ["https://example.org/media.m3u8", "--accept-terms"]
                )
                self.assertEqual(code, 0, error)
                assemble.assert_called_once()
                self.assertTrue(has_consent("cli", config_dir=directory))
                self.assertTrue(consent_path("cli", config_dir=directory).is_file())

    def test_interactive_consent_can_be_declined(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble"
            ) as assemble, patch("sys.stdin.isatty", return_value=True), patch(
                "builtins.input", return_value="no"
            ):
                code, _, error = self.run_cli(["https://example.org/media.m3u8"])
                self.assertEqual(code, 1)
                self.assertIn("Consent is required", error)
                assemble.assert_not_called()
                self.assertFalse(has_consent("cli", config_dir=directory))

    def test_interactive_json_consent_keeps_stdout_machine_readable(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble",
                return_value={"output": "/tmp/result.ts", "sha256": "abc"},
            ), patch("sys.stdin.isatty", return_value=True), patch(
                "sys.stdin.readline", return_value="yes\n"
            ):
                code, stdout, _ = self.run_cli(
                    ["https://example.org/media.m3u8", "--json"]
                )
                self.assertEqual(code, 0)
                self.assertEqual(json.loads(stdout)["sha256"], "abc")

    def test_cookie_file_option_is_forwarded(self):
        with tempfile.TemporaryDirectory() as directory:
            cookie_file = Path(directory) / "cookies.txt"
            cookie_file.write_text("# Netscape HTTP Cookie File\n", encoding="utf-8")
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble",
                return_value={"output": "/tmp/result.ts", "sha256": "abc"},
            ) as assemble, patch("sys.stdin.isatty", return_value=False):
                code, _, error = self.run_cli(
                    [
                        "https://example.org/video",
                        "--accept-terms",
                        "--cookie-file",
                        str(cookie_file),
                    ]
                )
            self.assertEqual(code, 0, error)
            self.assertEqual(assemble.call_args.kwargs["cookie_file"], str(cookie_file))


if __name__ == "__main__":
    unittest.main()
