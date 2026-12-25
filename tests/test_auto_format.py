"""Tests for the magic ``--format auto`` default and worker bounds."""

from __future__ import annotations

import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from getalmix.cli import main
from getalmix.core import engine
from getalmix.core.engine import assemble


def _fake_registry(skill_name: str = "hls_stream"):
    def fake_assemble(url, *, output_dir=".", output_name=None, **kwargs):
        stem = output_name or "getalmix-output"
        output = Path(output_dir) / (stem + ".ts")
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_bytes(b"raw media")
        return {"output": str(output), "sources": [url], "tracks": [], "metadata": {}}

    skill = SimpleNamespace(
        name=skill_name, module=SimpleNamespace(assemble=fake_assemble)
    )
    return SimpleNamespace(detect=lambda url: skill, get=lambda name: skill)


def _fake_remux(source, destination, spec, **kwargs):
    Path(destination).write_bytes(Path(source).read_bytes())
    return {"output": str(destination), "validation": {"ffprobe": True}}


class AutoFormatTests(unittest.TestCase):
    def test_auto_without_ffmpeg_keeps_native_output_with_warning(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(
                engine, "get_registry", return_value=_fake_registry()
            ), patch("getalmix.core.engine.shutil.which", return_value=None):
                result = assemble(
                    "https://example.org/media.m3u8",
                    output_dir=directory,
                    format="auto",
                    receipt=False,
                )
            self.assertTrue(result["output"].endswith(".ts"))
            self.assertIn("warnings", result)
            self.assertIn("FFmpeg", result["warnings"][0])

    def test_auto_with_ffmpeg_defaults_to_mp4(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(
                engine, "get_registry", return_value=_fake_registry()
            ), patch(
                "getalmix.core.engine.shutil.which",
                side_effect=lambda name: f"/usr/bin/{name}",
            ), patch.object(engine, "remux", side_effect=_fake_remux):
                result = assemble(
                    "https://example.org/media.m3u8",
                    output_dir=directory,
                    format="auto",
                    receipt=False,
                )
            self.assertTrue(result["output"].endswith(".mp4"))
            self.assertNotIn("warnings", result)
            self.assertEqual(result["metadata"]["pipeline"]["format"], "mp4")

    def test_auto_honors_an_explicit_output_extension(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(
                engine, "get_registry", return_value=_fake_registry()
            ), patch(
                "getalmix.core.engine.shutil.which",
                side_effect=lambda name: f"/usr/bin/{name}",
            ), patch.object(engine, "remux", side_effect=_fake_remux):
                result = assemble(
                    "https://example.org/media.m3u8",
                    output_dir=directory,
                    output_name="clip",
                    format="auto",
                    receipt=False,
                    cut="1-2",
                )
            # No suffix on the name: MP4 wins as the universal default.
            self.assertTrue(result["output"].endswith(".mp4"))
            self.assertEqual(result["metadata"]["pipeline"]["cut"]["start"], 1)

    def test_auto_honors_an_explicit_container_extension(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(
                engine, "get_registry", return_value=_fake_registry()
            ), patch(
                "getalmix.core.engine.shutil.which",
                side_effect=lambda name: f"/usr/bin/{name}",
            ), patch.object(engine, "remux", side_effect=_fake_remux):
                result = assemble(
                    "https://example.org/media.m3u8",
                    output_dir=directory,
                    output_name="clip.mkv",
                    format="auto",
                    receipt=False,
                )
            self.assertTrue(result["output"].endswith(".mkv"))
            self.assertEqual(result["metadata"]["pipeline"]["format"], "mkv")

    def test_auto_without_ffmpeg_honors_suffix_by_staying_native(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(
                engine, "get_registry", return_value=_fake_registry()
            ), patch("getalmix.core.engine.shutil.which", return_value=None):
                result = assemble(
                    "https://example.org/media.m3u8",
                    output_dir=directory,
                    output_name="demo.ts",
                    format="auto",
                    receipt=False,
                )
            self.assertTrue(result["output"].endswith(".ts"))
            self.assertIn("warnings", result)
            self.assertNotIn("pipeline", result["metadata"])

    def test_auto_leaves_iiif_archives_alone(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(
                engine, "get_registry", return_value=_fake_registry("iiif_archive")
            ):
                result = assemble(
                    "https://example.org/iiif/manifest",
                    output_dir=directory,
                    format="auto",
                    receipt=False,
                )
            self.assertTrue(result["output"].endswith(".ts"))
            self.assertNotIn("warnings", result)

    def test_native_alias_skips_the_pipeline(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(engine, "get_registry", return_value=_fake_registry()):
                result = assemble(
                    "https://example.org/media.m3u8",
                    output_dir=directory,
                    format="native",
                    receipt=False,
                )
            self.assertTrue(result["output"].endswith(".ts"))
            self.assertNotIn("pipeline", result["metadata"])

    def test_workers_must_be_bounded(self):
        for bad in (0, -3, 33, True, "8"):
            with self.subTest(workers=bad):
                with self.assertRaises(ValueError):
                    assemble(
                        "https://example.org/media.m3u8",
                        format="native",
                        workers=bad,
                    )


class MagicCLIDefaultsTests(unittest.TestCase):
    def run_cli(self, arguments):
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = main(arguments)
        return code, stdout.getvalue(), stderr.getvalue()

    def test_cli_defaults_to_auto_format_and_eight_workers(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble",
                return_value={"output": "/tmp/result.mp4", "sha256": "abc"},
            ) as assemble_mock, patch("sys.stdin.isatty", return_value=False):
                code, _, error = self.run_cli(
                    ["https://example.org/video", "--accept-terms"]
                )
            self.assertEqual(code, 0, error)
            self.assertEqual(assemble_mock.call_args.kwargs["format"], "auto")
            self.assertEqual(assemble_mock.call_args.kwargs["workers"], 8)

    def test_cli_forwards_workers_flag(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble",
                return_value={"output": "/tmp/result.mp4", "sha256": "abc"},
            ) as assemble_mock, patch("sys.stdin.isatty", return_value=False):
                code, _, error = self.run_cli(
                    [
                        "https://example.org/video",
                        "--accept-terms",
                        "--workers",
                        "4",
                        "--format",
                        "mkv",
                    ]
                )
            self.assertEqual(code, 0, error)
            self.assertEqual(assemble_mock.call_args.kwargs["workers"], 4)
            self.assertEqual(assemble_mock.call_args.kwargs["format"], "mkv")

    def test_assembly_warnings_reach_stderr_not_stdout_json(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.assemble",
                return_value={
                    "output": "/tmp/result.ts",
                    "sha256": "abc",
                    "warnings": ["FFmpeg not found — keeping the native output."],
                },
            ), patch("sys.stdin.isatty", return_value=False):
                code, stdout, error = self.run_cli(
                    ["https://example.org/video", "--accept-terms", "--json"]
                )
            self.assertEqual(code, 0)
            self.assertIn("warnings", json.loads(stdout))
            self.assertIn("FFmpeg not found", error)


if __name__ == "__main__":
    unittest.main()
