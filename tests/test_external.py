import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from getalmix.skills import external_wrap
from getalmix.skills.external_wrap import (
    _format_selector,
    _friendly_failure,
    _progress_line,
    _progressive_selector,
    _yt_dlp_command,
)


def _completed(command, code=0, out="", err=""):
    return subprocess.CompletedProcess(command, code, out, err)


class ExternalWrapperTests(unittest.TestCase):
    def test_ffmpeg_command_is_progress_aware_and_no_shell(self):
        with tempfile.TemporaryDirectory() as directory:
            output_dir = Path(directory)
            commands = []

            def fake_execute(command, **kwargs):
                commands.append((command, kwargs))
                Path(command[-1]).write_bytes(b"media")
                return _completed(command)

            with patch.object(external_wrap.shutil, "which", return_value="/usr/bin/ffmpeg"), patch.object(
                external_wrap, "_execute", side_effect=fake_execute
            ):
                result = external_wrap.assemble(
                    "https://example.org/video.mp4",
                    output_dir=output_dir,
                    output_name="movie",
                    tool="ffmpeg",
                )

            command, kwargs = commands[0]
            self.assertEqual(kwargs["label"], "ffmpeg")
            self.assertEqual(kwargs["stall_timeout"], 30.0)
            self.assertEqual(command[-1], str((output_dir / "movie.mkv").resolve()))
            self.assertTrue(Path(command[-1]).is_absolute())
            self.assertIn("-progress", command)
            self.assertIn("pipe:1", command)
            self.assertIn("-nostdin", command)
            self.assertEqual(result["output"], str((output_dir / "movie.mkv").resolve()))

    def test_execute_runs_a_real_command_without_a_shell(self):
        completed = external_wrap._execute(
            [sys.executable, "-c", "import sys; print('hello'); print('world', file=sys.stderr)"],
            label="test",
            stall_timeout=10,
        )
        self.assertEqual(completed.returncode, 0)
        self.assertIn("hello", completed.stdout)
        self.assertIn("world", completed.stderr)

    def test_execute_stall_timeout_kills_a_silent_process(self):
        started = time.monotonic()
        with self.assertRaises(RuntimeError) as error:
            external_wrap._execute(
                [sys.executable, "-c", "import time; time.sleep(60)"],
                label="sleeper",
                stall_timeout=0.4,
            )
        self.assertLess(time.monotonic() - started, 10)
        self.assertIn("stalled", str(error.exception))

    def test_execute_forwards_lines_to_on_line(self):
        seen = []
        external_wrap._execute(
            [sys.executable, "-c", "print('line-one'); print('line-two')"],
            label="test",
            stall_timeout=10,
            on_line=seen.append,
        )
        self.assertEqual([line.strip() for line in seen], ["line-one", "line-two"])

    def test_yt_dlp_reported_output_is_used(self):
        with tempfile.TemporaryDirectory() as directory:
            output_dir = Path(directory)
            produced = output_dir / "movie.webm"

            def fake_execute(command, **kwargs):
                produced.write_bytes(b"media")
                return _completed(command, 0, str(produced) + "\n", "")

            with patch.object(external_wrap.shutil, "which", return_value="/usr/bin/yt-dlp"), patch.object(
                external_wrap, "_execute", side_effect=fake_execute
            ):
                result = external_wrap.assemble(
                    "https://example.org/video",
                    output_dir=output_dir,
                    output_name="movie",
                    tool="yt-dlp",
                )
            self.assertEqual(result["output"], str(produced.resolve()))

    def test_yt_dlp_command_is_magic(self):
        command = _yt_dlp_command(
            "/usr/bin/yt-dlp",
            "https://www.youtube.com/watch?v=x",
            Path("/tmp/out/video.%(ext)s"),
            None,
            None,
            mergeable=True,
            overwrite=False,
        )
        joined = " ".join(command)
        self.assertIn("--progress-template", command)
        self.assertIn(external_wrap._PROGRESS_MARKER + "%(progress)j", command)
        self.assertIn("--merge-output-format", command)
        self.assertIn("mp4", command)
        self.assertIn("--newline", command)
        self.assertIn("--no-quiet", command)
        self.assertNotIn("--no-progress", joined)
        self.assertEqual(command[-1], "https://www.youtube.com/watch?v=x")
        # Without FFmpeg nothing may require a merge.
        progressive = _yt_dlp_command(
            "/usr/bin/yt-dlp",
            "https://www.youtube.com/watch?v=x",
            Path("/tmp/out/video.%(ext)s"),
            None,
            None,
            mergeable=False,
            overwrite=True,
        )
        self.assertNotIn("--merge-output-format", progressive)
        self.assertIn("best[ext=mp4]/best", progressive)
        self.assertIn("--force-overwrites", progressive)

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

            def fake_execute(command, **kwargs):
                commands.append(command)
                produced.write_bytes(b"media")
                return _completed(command, 0, str(produced) + "\n", "")

            with patch.object(external_wrap.shutil, "which", return_value="/usr/bin/yt-dlp"), patch.object(
                external_wrap, "_execute", side_effect=fake_execute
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

            def fake_execute(command, **kwargs):
                return _completed(command, 1, "", "Cookie: session=secret-value")

            with patch.object(external_wrap.shutil, "which", return_value="/usr/bin/yt-dlp"), patch.object(
                external_wrap, "_execute", side_effect=fake_execute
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
        self.assertIn("height<=720", _progressive_selector("720p"))
        self.assertIn("[ext=mp4]", _progressive_selector("720p"))
        with self.assertRaises(ValueError):
            _format_selector("hd")

    def test_output_name_cannot_be_an_option(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(ValueError):
                external_wrap._output_path(Path(directory), "-i", "ffmpeg", False)

    def test_tool_selection_covers_every_kind_of_url(self):
        # Site pages → yt-dlp (the universal extractor).
        for url in (
            "https://www.youtube.com/watch?v=example",
            "https://www.facebook.com/watch/?v=1",
            "https://www.instagram.com/reel/xyz/",
            "https://www.tiktok.com/@user/video/1",
            "https://x.com/user/status/1",
            "https://stories.snapchat.com/s/xyz",
            "https://example.org/2026/my-wordpress-post/",
            "https://example.org/video",
        ):
            with self.subTest(url=url):
                self.assertEqual(external_wrap._choose_tool(url, None), "yt-dlp")
        # Direct media files → FFmpeg; Twitch → Streamlink.
        self.assertEqual(
            external_wrap._choose_tool("https://cdn.example.org/film.mp4", None), "ffmpeg"
        )
        self.assertEqual(
            external_wrap._choose_tool("https://cdn.example.org/list.m3u8", None), "ffmpeg"
        )
        self.assertEqual(
            external_wrap._choose_tool("https://example.org/track.mp3", None), "ffmpeg"
        )
        self.assertEqual(
            external_wrap._choose_tool("https://www.twitch.tv/videos/1", None), "streamlink"
        )

    def test_progress_line_parses_yt_dlp_json(self):
        line = (
            external_wrap._PROGRESS_MARKER
            + '{"status": "downloading", "downloaded_bytes": 2500, "_percent": 41.9}'
        )
        self.assertEqual(_progress_line(line), (42, 2500))
        self.assertIsNone(_progress_line("[download] 41.9% of 10MiB"))
        self.assertIsNone(_progress_line(external_wrap._PROGRESS_MARKER + "not-json"))

    def test_login_failure_explains_cookie_import(self):
        message = _friendly_failure(
            "ERROR: [tiktok] Login required: Sign in to confirm you're not a bot",
            tool="yt-dlp",
            cookies_provided=False,
        )
        self.assertIn("--cookies", message)
        self.assertIn("Netscape", message)

    def test_outdated_extractor_failure_suggests_update(self):
        message = _friendly_failure(
            "ERROR: [youtube] xyz: Signature extraction failed: Unable to extract "
            "signature. Please report this issue",
            tool="yt-dlp",
            cookies_provided=False,
        )
        self.assertIn("pip install -U yt-dlp", message)

    def test_rate_limit_and_geo_failures_get_hints(self):
        rate = _friendly_failure("ERROR: HTTP Error 429: Too Many Requests", tool="yt-dlp", cookies_provided=False)
        self.assertIn("rate-limiting", rate)
        geo = _friendly_failure(
            "ERROR: This video is not available in your country", tool="yt-dlp", cookies_provided=False
        )
        self.assertIn("region", geo)

    def test_authenticated_failure_stays_generic_without_hints_that_echo(self):
        message = _friendly_failure(
            "ERROR: boom Cookie: session=secret", tool="yt-dlp", cookies_provided=True
        )
        self.assertNotIn("secret", message)
        self.assertIn("cookie", message)


if __name__ == "__main__":
    unittest.main()
