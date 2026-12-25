import hashlib
import io
import json
import signal
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

import getalmix.core.capture as capture_module
from getalmix.cli import main
from getalmix.core.capture import (
    CaptureError,
    _RunStatus,
    build_ffmpeg_command,
    build_streamlink_command,
    capture,
    parse_schedule,
    stop_processes,
)
from getalmix.core.formats import get_format


class FakeProcess:
    """Small PID/signal double; it never starts a real operating-system process."""

    def __init__(self, name, log, *, exit_on_signal=True, stdout=None):
        self.name = name
        self.log = log
        self.exit_on_signal = exit_on_signal
        self.returncode = None
        self.stdout = stdout
        self.signals = []

    def poll(self):
        return self.returncode

    def wait(self, timeout=None):
        if self.returncode is None:
            raise subprocess.TimeoutExpired(self.name, timeout)
        return self.returncode

    def send_signal(self, sig):
        self.signals.append(sig)
        self.log.append((self.name, sig))
        if self.exit_on_signal:
            self.returncode = -sig

    def terminate(self):
        self.send_signal(15)

    def kill(self):
        self.signals.append(9)
        self.log.append((self.name, 9))
        self.returncode = -9


class CaptureCommandTests(unittest.TestCase):
    def test_streamlink_uses_stdout_without_proxy_or_header_options(self):
        url = "https://example.org/live.m3u8"
        command = build_streamlink_command("/usr/bin/streamlink", url, "720")
        self.assertEqual(command, ["/usr/bin/streamlink", "-O", url, "720p"])
        self.assertFalse(any("proxy" in item or "header" in item for item in command))

    def test_ffmpeg_reads_media_from_stdin_without_interactive_commands(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "live.mp4"
            command = build_ffmpeg_command("/usr/bin/ffmpeg", output, get_format("mp4"))
        self.assertIn("-nostdin", command)
        self.assertEqual(command[command.index("-i") + 1], "pipe:0")
        self.assertEqual(command[command.index("-c") + 1], "copy")
        self.assertNotIn("shell", command)

    def test_live_capture_rejects_non_remux_container(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(ValueError):
                build_ffmpeg_command(
                    "/usr/bin/ffmpeg", Path(directory) / "live.webm", get_format("webm")
                )


class CaptureScheduleTests(unittest.TestCase):
    def test_clock_stop_can_cross_midnight(self):
        now = datetime(2026, 12, 24, 23, 30, tzinfo=timezone.utc)
        schedule = parse_schedule("23:45", "01:00", now=now)
        self.assertEqual(schedule.start_at, datetime(2026, 12, 24, 23, 45, tzinfo=timezone.utc))
        self.assertEqual(schedule.stop_at, datetime(2026, 12, 25, 1, 0, tzinfo=timezone.utc))

    def test_duration_and_invalid_intervals_are_validated(self):
        now = datetime(2026, 12, 24, 12, 0, tzinfo=timezone.utc)
        schedule = parse_schedule(duration=2.5, now=now)
        self.assertEqual(schedule.stop_at, now + timedelta(seconds=2.5))
        for kwargs in ({"duration": 0}, {"duration": float("nan")}, {"start_at": "bad"}):
            with self.subTest(kwargs=kwargs), self.assertRaises(ValueError):
                parse_schedule(now=now, **kwargs)
        with self.assertRaises(ValueError):
            parse_schedule(
                "2026-12-24T12:00:00+00:00",
                "2026-12-24T11:00:00+00:00",
                now=now,
            )


class CaptureProcessTests(unittest.TestCase):
    def test_stop_signals_only_source_then_sink(self):
        log = []
        source = FakeProcess("streamlink", log)
        sink = FakeProcess("ffmpeg", log)
        stop_processes(source, sink, timeout=0)
        self.assertEqual(log[0], ("streamlink", signal.SIGINT))
        self.assertEqual([item[0] for item in log], ["streamlink", "ffmpeg"])
        self.assertEqual(source.returncode, -signal.SIGINT)
        self.assertEqual(sink.returncode, -signal.SIGINT)

    def test_stop_waits_for_ffmpeg_eof_before_signaling_it(self):
        log = []
        source = FakeProcess("streamlink", log)
        sink = FakeProcess("ffmpeg", log)

        def wait_for_eof(timeout=None):
            if source.returncode is None:
                raise subprocess.TimeoutExpired("ffmpeg", timeout)
            sink.returncode = 0
            log.append(("ffmpeg", "eof"))
            return 0

        sink.wait = wait_for_eof
        stop_processes(source, sink, timeout=1)
        self.assertNotIn(("ffmpeg", signal.SIGINT), log)
        self.assertEqual(log[-1], ("ffmpeg", "eof"))

    def test_successful_capture_publishes_validated_file_and_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            commands = []
            processes = []

            class SuccessfulProcess(FakeProcess):
                def __init__(self, command, **kwargs):
                    super().__init__("process", [], stdout=io.BytesIO() if len(processes) == 0 else None)
                    self.command = command
                    self.returncode = 0
                    processes.append(self)
                    if len(processes) == 2:
                        Path(command[-1]).write_bytes(b"validated media")

            def fake_popen(command, **kwargs):
                commands.append((command, kwargs))
                return SuccessfulProcess(command, **kwargs)

            payload = {
                "streams": [{"codec_type": "video", "codec_name": "h264"}],
                "format": {"duration": "1.0", "format_name": "mov,mp4"},
            }
            with patch.object(capture_module.shutil, "which", side_effect=lambda name: f"/usr/bin/{name}"), patch.object(
                capture_module.subprocess, "Popen", side_effect=fake_popen
            ), patch.object(capture_module, "_wait_for_processes", return_value=_RunStatus()), patch.object(
                capture_module, "probe_media", return_value=payload
            ):
                result = capture(
                    "https://example.org/live.m3u8",
                    output_dir=root,
                    output_name="movie",
                    receipt=True,
                )
            output = root / "movie.mp4"
            self.assertEqual(output.read_bytes(), b"validated media")
            self.assertEqual(result["output"], str(output))
            self.assertEqual(result["sha256"], hashlib.sha256(b"validated media").hexdigest())
            self.assertTrue(Path(result["receipt"]).is_file())
            self.assertEqual(json.loads(Path(result["receipt"]).read_text())["sha256"], result["sha256"])
            self.assertTrue(all(kwargs["shell"] is False for _, kwargs in commands))
            self.assertIn("-O", commands[0][0])
            self.assertIn("-nostdin", commands[1][0])

    def test_invalid_output_is_not_published_and_partial_is_retained(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            class SuccessfulProcess(FakeProcess):
                def __init__(self, command, **kwargs):
                    is_source = command[0].endswith("streamlink")
                    super().__init__(
                        "process", [], stdout=io.BytesIO() if is_source else None
                    )
                    self.returncode = 0
                    if not is_source:
                        Path(command[-1]).write_bytes(b"incomplete")

            with patch.object(capture_module.shutil, "which", side_effect=lambda name: f"/usr/bin/{name}"), patch.object(
                capture_module.subprocess, "Popen", side_effect=lambda command, **kwargs: SuccessfulProcess(command, **kwargs)
            ), patch.object(capture_module, "_wait_for_processes", return_value=_RunStatus()), patch.object(
                capture_module, "probe_media", side_effect=RuntimeError("bad media")
            ):
                with self.assertRaises(CaptureError):
                    capture("https://example.org/live.m3u8", output_dir=root, receipt=False)
            self.assertFalse((root / "getalmix-output.mp4").exists())
            self.assertEqual(len(list(root.glob("*.partial*"))), 1)

    def test_capture_cli_forwards_schedule_and_json_result(self):
        result = {"output": "/tmp/live.mp4", "sha256": "abc", "interrupted": False}
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict("os.environ", {"GETALMIX_CONFIG_DIR": directory}), patch(
                "getalmix.cli.capture_live", return_value=result
            ) as capture_live, patch("sys.stdin.isatty", return_value=False):
                stdout = io.StringIO()
                stderr = io.StringIO()
                with patch("sys.stdout", stdout), patch("sys.stderr", stderr):
                    code = main([
                        "capture", "https://example.org/live.m3u8", "--accept-terms",
                        "--duration", "5", "--format", "mp4", "--json",
                    ])
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(stdout.getvalue())["sha256"], "abc")
            self.assertEqual(capture_live.call_args.kwargs["duration"], 5.0)


if __name__ == "__main__":
    unittest.main()
