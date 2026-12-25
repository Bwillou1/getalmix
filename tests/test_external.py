import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from getalmix.skills import external_wrap
from getalmix.skills.external_wrap import _format_selector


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

    def test_cookie_file_is_passed_to_yt_dlp_without_exposing_values(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            output_dir = root / "output"
            cookie_file = root / "cookies.txt"
            cookie_file.write_text(
                "# Netscape HTTP Cookie File\n"
                "example.org\tFALSE\t/\tFALSE\t0\tsession\tsecret-value\n",
                encoding="utf-8",
            )
            produced = output_dir / "movie.webm"
            commands = []

            def fake_run(command, **kwargs):
                commands.append(command)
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
                    cookie_file=cookie_file,
                )

            command = commands[0]
            cookie_index = command.index("--cookies")
            self.assertEqual(command[cookie_index + 1], str(cookie_file.resolve()))
            self.assertNotIn("secret-value", " ".join(command))
            self.assertEqual(result["output"], str(produced.resolve()))

    def test_cookie_import_selects_yt_dlp_and_rejects_incompatible_tools(self):
        self.assertEqual(
            external_wrap._choose_tool("https://example.org/video", None, cookies=True),
            "yt-dlp",
        )
        with self.assertRaises(ValueError):
            external_wrap._choose_tool("https://example.org/video", "ffmpeg", cookies=True)

    def test_authenticated_tool_errors_do_not_echo_cookie_values(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cookie_file = root / "cookies.txt"
            cookie_file.write_text(
                "# Netscape HTTP Cookie File\n"
                "example.org\tFALSE\t/\tFALSE\t0\tsession\tsecret-value\n",
                encoding="utf-8",
            )

            def fake_run(command, **kwargs):
                return subprocess.CompletedProcess(command, 1, "", "Cookie: session=secret-value")

            with patch.object(external_wrap.shutil, "which", return_value="/usr/bin/yt-dlp"), patch.object(
                external_wrap.subprocess, "run", side_effect=fake_run
            ):
                with self.assertRaises(RuntimeError) as error:
                    external_wrap.assemble(
                        "https://example.org/video",
                        output_dir=root / "output",
                        tool="yt-dlp",
                        cookie_file=cookie_file,
                    )
            self.assertNotIn("secret-value", str(error.exception))

    def test_quality_selector_is_validated(self):
        self.assertIn("height<=720", _format_selector("720p"))
        self.assertEqual(_format_selector("best"), "bestvideo*+bestaudio/best")
        with self.assertRaises(ValueError):
            _format_selector("hd")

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
