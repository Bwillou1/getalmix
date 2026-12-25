import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import getalmix.core.engine as engine_module
from getalmix.core.ffmpeg import build_remux_command, probe_media, remux
from getalmix.core.formats import get_format, load_formats
from getalmix.core.pipeline import Cut, normalize_quality, parse_cut
from getalmix.core.engine import assemble


class PipelineOptionTests(unittest.TestCase):
    def test_cut_accepts_seconds_and_clock_notation(self):
        self.assertEqual(parse_cut("10-20"), Cut(10, 20))
        self.assertEqual(parse_cut("00:01:00-00:02:30"), Cut(60, 150))
        self.assertEqual(parse_cut("01:30-02:00").duration, 30)

    def test_cut_rejects_reversed_or_malformed_intervals(self):
        for value in ("20-10", "10-10", "1-2-3", "nan-2", "1:60-2:00", ""):
            with self.subTest(value=value), self.assertRaises(ValueError):
                parse_cut(value)

    def test_quality_is_normalized_and_validated(self):
        self.assertEqual(normalize_quality("720"), "720p")
        self.assertEqual(normalize_quality("BEST"), "best")
        for value in ("hd", "0p", "5000p", ""):
            with self.subTest(value=value), self.assertRaises(ValueError):
                normalize_quality(value)

    def test_formats_catalog_is_loaded_and_validated(self):
        formats = load_formats()
        self.assertEqual(get_format("mp4", formats).extension, ".mp4")
        self.assertIn("webm", formats)
        with self.assertRaises(ValueError):
            get_format("not-a-format", formats)


class FFmpegTests(unittest.TestCase):
    def test_command_is_deterministic_and_cut_forces_reencoding(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "input.ts"
            destination = Path(directory) / "output.mp4"
            source.write_bytes(b"input")
            command = build_remux_command(
                "/usr/bin/ffmpeg", source, destination, get_format("mp4"), cut=Cut(1, 3)
            )
            self.assertEqual(command[0], "/usr/bin/ffmpeg")
            self.assertIn("-ss", command)
            self.assertIn("libx264", command)
            self.assertNotIn(";", command)
            self.assertEqual(command[-1], str(destination.resolve()))
            self.assertEqual(
                command,
                build_remux_command(
                    "/usr/bin/ffmpeg", source, destination, get_format("mp4"), cut=Cut(1, 3)
                ),
            )

    def test_remux_validates_before_publishing(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "input.ts"
            destination = root / "output.mp4"
            source.write_bytes(b"input")
            commands = []

            def fake_run(command, timeout):
                commands.append(command)
                if command[0].endswith("ffmpeg"):
                    Path(command[-1]).write_bytes(b"assembled")
                    return subprocess.CompletedProcess(command, 0, "", "")
                return subprocess.CompletedProcess(
                    command,
                    0,
                    json.dumps({
                        "streams": [{"codec_type": "video", "codec_name": "h264"}],
                        "format": {"duration": "2.5", "format_name": "mov,mp4"},
                    }),
                    "",
                )

            with patch("getalmix.core.ffmpeg.shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), patch(
                "getalmix.core.ffmpeg._run", side_effect=fake_run
            ):
                result = remux(source, destination, get_format("mp4"), timeout=5)
            self.assertEqual(destination.read_bytes(), b"assembled")
            self.assertTrue(result["validation"]["ffprobe"])
            self.assertEqual(result["validation"]["duration_seconds"], 2.5)
            self.assertEqual(len(commands), 3)

    def test_remux_rejects_dropped_audio_track(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "input.mkv"
            destination = root / "output.mp4"
            source.write_bytes(b"input")

            def fake_run(command, timeout):
                if command[0].endswith("ffmpeg"):
                    Path(command[-1]).write_bytes(b"assembled")
                    return subprocess.CompletedProcess(command, 0, "", "")
                streams = [{"codec_type": "video"}]
                if Path(command[-1]) == source:
                    streams.append({"codec_type": "audio"})
                return subprocess.CompletedProcess(
                    command, 0, json.dumps({"streams": streams, "format": {}}), ""
                )

            with patch("getalmix.core.ffmpeg.shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), patch(
                "getalmix.core.ffmpeg._run", side_effect=fake_run
            ):
                with self.assertRaises(RuntimeError):
                    remux(source, destination, get_format("mp4"))
            self.assertFalse(destination.exists())

    def test_ffprobe_rejects_a_file_without_media_streams(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "bad.mp4"
            path.write_bytes(b"not media")
            completed = subprocess.CompletedProcess([], 0, json.dumps({"streams": []}), "")
            with patch("getalmix.core.ffmpeg.shutil.which", return_value="/usr/bin/ffprobe"), patch(
                "getalmix.core.ffmpeg._run", return_value=completed
            ):
                with self.assertRaises(RuntimeError):
                    probe_media(path)


class EnginePipelineTests(unittest.TestCase):
    def test_engine_uses_isolated_input_and_publishes_final_name(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            calls = []

            def fake_assemble(url, *, output_dir=".", output_name=None, **kwargs):
                calls.append((url, output_dir, output_name, kwargs))
                output = Path(output_dir) / ((output_name or "getalmix-output") + ".ts")
                output.write_bytes(b"raw media")
                return {"output": str(output), "sources": [url], "tracks": [], "metadata": {}}

            skill = SimpleNamespace(
                name="hls_stream", module=SimpleNamespace(assemble=fake_assemble)
            )
            registry = SimpleNamespace(detect=lambda url: skill, get=lambda name: skill)

            def fake_remux(source, destination, spec, **kwargs):
                Path(destination).write_bytes(Path(source).read_bytes())
                return {"output": str(destination), "validation": {"ffprobe": True}}

            with patch.object(engine_module, "get_registry", return_value=registry), patch.object(
                engine_module, "remux", side_effect=fake_remux
            ):
                result = assemble(
                    "https://example.org/master.m3u8",
                    output_dir=root / "out",
                    output_name="movie",
                    format="mp4",
                    cut="1-2",
                    receipt=False,
                )
            self.assertEqual(Path(result["output"]).name, "movie.mp4")
            self.assertTrue(Path(result["output"]).is_file())
            self.assertNotEqual(calls[0][1], str(root / "out"))
            self.assertEqual(result["validation"], {"ffprobe": True})


if __name__ == "__main__":
    unittest.main()
