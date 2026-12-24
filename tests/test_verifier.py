import hashlib
import json
import tempfile
import unittest
from pathlib import Path

from getalmix.core.verifier import (
    build_receipt,
    receipt_path_for,
    sha256_file,
    verify_file,
    write_receipt,
)


class VerifierTests(unittest.TestCase):
    def test_hash_receipt_and_verification(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "movie.ts"
            output.write_bytes(b"getalmix test payload")
            expected = hashlib.sha256(output.read_bytes()).hexdigest()
            self.assertEqual(sha256_file(output), expected)
            self.assertTrue(verify_file(output, expected.upper()))
            self.assertFalse(verify_file(output, "0" * 64))

            receipt = build_receipt(
                output,
                sources=["https://example.org/source.m3u8"],
                tracks=[{"type": "video", "segments": 2}],
            )
            destination = write_receipt(receipt)
            self.assertEqual(destination, receipt_path_for(output))
            saved = json.loads(destination.read_text(encoding="utf-8"))
            self.assertEqual(saved["sha256"], expected)
            self.assertEqual(saved["size_bytes"], len(b"getalmix test payload"))
            self.assertTrue(saved["created_at"].endswith("Z"))

    def test_rejects_malformed_expected_hash(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "file"
            output.write_bytes(b"data")
            with self.assertRaises(ValueError):
                verify_file(output, "not-a-hash")


if __name__ == "__main__":
    unittest.main()
