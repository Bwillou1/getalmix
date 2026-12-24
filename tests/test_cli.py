import hashlib
import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

from getalmix.cli import main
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


if __name__ == "__main__":
    unittest.main()
