import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from getalmix.skills import external_wrap


class ExternalWrapperTests(unittest.TestCase):
    def test_ffmpeg_uses_absolute_output_and_no_shell(self):
        with tempfile.TemporaryDirectory() as directory:
            output_dir = Path(directory)
            commands = []

            def fake_run(command, **kwargs):
                commands.append((command, kwargs))
                Path(command[-1]).write_bytes(b"media")
                return subprocess.CompletedProcess(command, 0, "", "")

            with patch.object(external_wrap.shutil, "which", return_value="/usr/bin/ffmpeg"), patch.object(
                external_wrap.subprocess, "run", side_effect=fake_run
            ):
                result = external_wrap.assemble(
                    "https://example.org/video",
                    output_dir=output_dir,
                    output_name="movie",
                    tool="ffmpeg",
                )

            command, kwargs = commands[0]
            self.assertIs(kwargs["shell"], False)
            self.assertEqual(command[-1], str((output_dir / "movie.mkv").resolve()))
            self.assertTrue(Path(command[-1]).is_absolute())
            self.assertEqual(result["output"], str((output_dir / "movie.mkv").resolve()))

    def test_yt_dlp_reported_output_is_used(self):
        with tempfile.TemporaryDirectory() as directory:
            output_dir = Path(directory)
            produced = output_dir / "movie.webm"

            def fake_run(command, **kwargs):
                produced.write_bytes(b"media")
                return subprocess.CompletedProcess(command, 0, str(produced) + "\n", "")

            with patch.object(external_wrap.shutil, "which", return_value="/usr/bin/yt-dlp"), patch.object(
                external_wrap.subprocess, "run", side_effect=fake_run
            ):
                result = external_wrap.assemble(
                    "https://example.org/video",
                    output_dir=output_dir,
                    output_name="movie",
                    tool="yt-dlp",
                )
            self.assertEqual(result["output"], str(produced.resolve()))

    def test_output_name_cannot_be_an_option(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(ValueError):
                external_wrap._output_path(Path(directory), "-i", "ffmpeg", False)

    def test_tool_selection_uses_parsed_hostname(self):
        self.assertEqual(
            external_wrap._choose_tool("https://www.youtube.com/watch?v=example", None),
            "yt-dlp",
        )
        self.assertEqual(
            external_wrap._choose_tool("https://example.org/video", None), "ffmpeg"
        )


if __name__ == "__main__":
    unittest.main()
