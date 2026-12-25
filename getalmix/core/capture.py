"""Authorized live-HLS capture with local Streamlink and FFmpeg.

This module deliberately does not configure a VPN, proxy, browser headers, or
authentication-bypass flags. It invokes only locally installed tools and uses
no shell. The output is kept temporary until the capture has stopped cleanly
and ffprobe has validated it.
"""

from __future__ import annotations

import math
import os
import re
import shutil
import signal
import subprocess
import tempfile
import time
from dataclasses import dataclass
from datetime import datetime, time as datetime_time, timedelta
from pathlib import Path
from typing import Any, Callable

from getalmix.core.ffmpeg import probe_media, probe_summary
from getalmix.core.formats import FormatSpec, get_format
from getalmix.core.guard import validate_output_name, validate_timeout, validate_url
from getalmix.core.pipeline import normalize_quality
from getalmix.core.verifier import build_receipt, sha256_file, write_receipt


_CLOCK = re.compile(r"^(\d{1,2}):(\d{2})(?::(\d{2}(?:\.\d+)?))?$")


class CaptureError(RuntimeError):
    """A capture could not be finalized into a valid media file."""


@dataclass(frozen=True)
class CaptureSchedule:
    """An aware local start time and an optional aware stop time."""

    start_at: datetime
    stop_at: datetime | None = None


@dataclass(frozen=True)
class _RunStatus:
    """Why a capture ended, kept separate from tool return codes."""

    stop_requested: bool = False
    interrupted: bool = False
    source_failed: bool = False
    sink_early: bool = False
    eof_timeout: bool = False


def _local_now(value: datetime | None) -> datetime:
    if value is None:
        return datetime.now().astimezone()
    if value.tzinfo is None:
        return value.replace(tzinfo=datetime.now().astimezone().tzinfo)
    return value


def _clock_moment(value: str, reference: datetime) -> datetime | None:
    match = _CLOCK.fullmatch(value)
    if not match:
        return None
    hour = int(match.group(1))
    minute = int(match.group(2))
    seconds = float(match.group(3) or 0)
    if hour > 23 or minute > 59 or not math.isfinite(seconds) or seconds >= 60:
        raise ValueError("Invalid capture clock time.")
    second = int(seconds)
    microsecond = min(999999, int(round((seconds - second) * 1_000_000)))
    return datetime.combine(
        reference.date(),
        datetime_time(hour, minute, second, microsecond),
        tzinfo=reference.tzinfo,
    )


def _iso_moment(value: str, reference: datetime) -> datetime:
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        raise ValueError("Capture times must be ISO-8601 or HH:MM[:SS].") from exc
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=reference.tzinfo)
    return parsed.astimezone(reference.tzinfo)


def _parse_moment(value: str, reference: datetime) -> tuple[datetime, bool]:
    """Parse ISO-8601 or HH:MM[:SS], returning whether it was a clock value."""

    if not isinstance(value, str) or not value.strip():
        raise ValueError("Capture times must be ISO-8601 or HH:MM[:SS].")
    text = value.strip()
    clock = _clock_moment(text, reference)
    if clock is not None:
        return clock, True
    return _iso_moment(text, reference), False


def parse_schedule(
    start_at: str | None = None,
    stop_at: str | None = None,
    duration: float | None = None,
    *,
    now: datetime | None = None,
) -> CaptureSchedule:
    """Validate optional scheduling without starting any process.

    Clock-only values use the local timezone. A stop clock earlier than the
    start clock denotes an overnight capture. ISO-8601 values must identify a
    stop after the start; they are never silently moved to another day.
    """

    current = _local_now(now)
    if start_at is None:
        start = current
        start_clock = False
    else:
        start, start_clock = _parse_moment(start_at, current)
        if start_clock and start < current:
            start += timedelta(days=1)
        elif not start_clock and start < current:
            raise ValueError("Capture start time is in the past; use a future ISO-8601 time.")

    if duration is not None:
        if stop_at is not None:
            raise ValueError("Choose either --duration or --stop-at, not both.")
        if isinstance(duration, bool):
            raise ValueError("Capture duration must be a finite positive number of seconds.")
        try:
            seconds = float(duration)
        except (TypeError, ValueError) as exc:
            raise ValueError("Capture duration must be a finite positive number of seconds.") from exc
        if not math.isfinite(seconds) or seconds <= 0:
            raise ValueError("Capture duration must be a finite positive number of seconds.")
        stop = start + timedelta(seconds=seconds)
    elif stop_at is None:
        stop = None
    else:
        if not isinstance(stop_at, str) or not stop_at.strip():
            raise ValueError("Capture times must be ISO-8601 or HH:MM[:SS].")
        stop_text = stop_at.strip()
        stop_clock = _clock_moment(stop_text, start)
        if stop_clock is not None:
            stop = stop_clock
            if stop <= start:
                # A clock-only stop after midnight belongs to the next day.
                stop += timedelta(days=1)
        else:
            stop, _ = _parse_moment(stop_text, current)
            if stop <= start:
                raise ValueError("Capture stop time must be after its start time.")
        if stop_at is not None and start_at is None and stop <= current:
            raise ValueError("Capture stop time is in the past.")
    return CaptureSchedule(start_at=start, stop_at=stop)


def sleep_until(
    deadline: datetime | None,
    *,
    sleep_func: Callable[[float], None] = time.sleep,
) -> None:
    """Sleep until an aware deadline; no-op for an immediate/past deadline."""

    if deadline is None:
        return
    delay = (deadline - datetime.now(deadline.tzinfo)).total_seconds()
    if delay > 0:
        sleep_func(delay)


def build_streamlink_command(executable: str, url: str, quality: str | None) -> list[str]:
    """Build the stdout capture command without proxy/header overrides."""

    if not isinstance(executable, str) or not executable:
        raise ValueError("Streamlink executable is required.")
    normalized_quality = normalize_quality(quality) or "best"
    # Streamlink's -O writes only the selected media stream to stdout. Keep
    # diagnostics on stderr and never add proxy or HTTP-header options.
    return [executable, "-O", validate_url(url), normalized_quality]


def build_ffmpeg_command(
    executable: str,
    output_path: str | os.PathLike[str],
    spec: FormatSpec,
    *,
    overwrite: bool = False,
) -> list[str]:
    """Build a stream-copy FFmpeg command reading Streamlink from pipe:0."""

    if not isinstance(executable, str) or not executable:
        raise ValueError("FFmpeg executable is required.")
    if spec.name == "webm" or not spec.remux:
        raise ValueError("Live stream copy requires an MP4, MKV, or TS output format.")
    command = [
        executable,
        "-hide_banner",
        "-loglevel",
        "error",
        # stdin carries media, not FFmpeg's interactive commands.
        "-nostdin",
        "-i",
        "pipe:0",
        "-map",
        "0:v:0?",
        "-map",
        "0:a:0?",
        "-c",
        "copy",
    ]
    if spec.name == "mp4":
        command.extend(["-movflags", "+faststart", "-video_track_timescale", "90000"])
    command.extend(
        [
            "-map_metadata",
            "-1",
            "-avoid_negative_ts",
            "make_zero",
            "-y" if overwrite else "-n",
            str(Path(output_path).resolve()),
        ]
    )
    return command


def _signal_process(process: subprocess.Popen[Any], sig: int) -> None:
    if process.poll() is not None:
        return
    try:
        if os.name == "posix":
            process.send_signal(sig)
        else:
            process.terminate()
    except OSError:
        # The process may have exited between poll() and send_signal().
        pass


def _wait_process(process: subprocess.Popen[Any], timeout: float) -> bool:
    try:
        process.wait(timeout=max(0, timeout))
        return True
    except subprocess.TimeoutExpired:
        return False


def _kill_process(process: subprocess.Popen[Any]) -> None:
    if process.poll() is not None:
        return
    try:
        process.kill()
    except OSError:
        pass
    _wait_process(process, 2)


def _stop_one(process: subprocess.Popen[Any], timeout: float, *, interrupt: bool = True) -> None:
    if process.poll() is not None:
        return
    _signal_process(process, signal.SIGINT if interrupt else signal.SIGTERM)
    if _wait_process(process, timeout):
        return
    _signal_process(process, signal.SIGTERM)
    if _wait_process(process, min(timeout, 2)):
        return
    _kill_process(process)


def stop_processes(
    streamlink_process: subprocess.Popen[Any] | None,
    ffmpeg_process: subprocess.Popen[Any] | None,
    *,
    timeout: float = 10.0,
) -> None:
    """Stop only the two child PIDs, giving FFmpeg time to finalize MP4.

    Streamlink is stopped first so FFmpeg receives EOF. FFmpeg is then allowed
    to write its index and fast-start metadata before any forced signal. No
    process-name-based kill (`pkill`, `killall`, etc.) is used.
    """

    try:
        timeout = float(timeout)
    except (TypeError, ValueError) as exc:
        raise ValueError("Process stop timeout must be a finite non-negative number.") from exc
    if not math.isfinite(timeout) or timeout < 0:
        raise ValueError("Process stop timeout must be a finite non-negative number.")
    if streamlink_process is not None:
        _stop_one(streamlink_process, timeout)
    elif ffmpeg_process is not None:
        # Without a source there is no EOF to wait for.
        _stop_one(ffmpeg_process, timeout)
        return
    if ffmpeg_process is not None:
        if not _wait_process(ffmpeg_process, timeout):
            _stop_one(ffmpeg_process, timeout)


def _wait_for_processes(
    streamlink_process: subprocess.Popen[Any],
    ffmpeg_process: subprocess.Popen[Any],
    stop_at: datetime | None,
    *,
    eof_timeout: float = 10.0,
) -> _RunStatus:
    """Wait for source completion, a scheduled stop, or Ctrl+C."""

    status = _RunStatus()
    try:
        while True:
            remaining: float | None = None
            if stop_at is not None:
                remaining = (stop_at - datetime.now(stop_at.tzinfo)).total_seconds()
                if remaining <= 0:
                    return _RunStatus(stop_requested=True)
            source_code = streamlink_process.poll()
            sink_code = ffmpeg_process.poll()
            if source_code is not None:
                if source_code != 0:
                    return _RunStatus(stop_requested=True, source_failed=True)
                # A normal playlist/source EOF should let FFmpeg finish by
                # itself. Do not leave a live capture hanging forever.
                if not _wait_process(ffmpeg_process, eof_timeout):
                    return _RunStatus(stop_requested=True, eof_timeout=True)
                return status
            if sink_code is not None:
                if streamlink_process.poll() is None:
                    return _RunStatus(stop_requested=True, sink_early=True)
                return status
            time.sleep(0.2 if remaining is None else min(0.2, max(0, remaining)))
    except KeyboardInterrupt:
        return _RunStatus(stop_requested=True, interrupted=True)


def _error_text(handle: Any) -> str:
    try:
        handle.flush()
        handle.seek(0)
        return handle.read().decode("utf-8", "replace")[-2000:].strip()
    except (OSError, AttributeError):
        return ""


def _preserve_partial(path: Path) -> Path | None:
    """Move an incomplete output aside without overwriting an earlier partial."""

    if not path.exists():
        return None
    base = path.with_name(path.name + ".partial")
    partial = base
    counter = 1
    while partial.exists():
        partial = path.with_name(f"{path.name}.partial.{counter}")
        counter += 1
    os.replace(path, partial)
    return partial


def _validate_capture_output(
    temporary_output: Path,
    destination: Path,
    *,
    overwrite: bool,
    timeout: float,
) -> dict[str, Any]:
    validation = probe_summary(probe_media(temporary_output, timeout=timeout))
    if destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")
    os.replace(temporary_output, destination)
    return validation


def capture(
    url: str,
    *,
    output_dir: str | os.PathLike[str] = ".",
    output_name: str | None = None,
    format: str = "mp4",
    quality: str = "best",
    start_at: str | None = None,
    stop_at: str | None = None,
    duration: float | None = None,
    overwrite: bool = False,
    timeout: float = 30.0,
    receipt: bool = True,
) -> dict[str, Any]:
    """Capture an authorized live HLS URL and return a verified local result."""

    url = validate_url(url)
    timeout = validate_timeout(timeout)
    quality = normalize_quality(quality) or "best"
    schedule = parse_schedule(start_at, stop_at, duration)
    spec = get_format(format or "mp4")
    if spec.name == "webm" or not spec.remux:
        raise ValueError("Live stream copy requires an MP4, MKV, or TS output format.")
    if output_name is not None:
        if not isinstance(output_name, str):
            raise ValueError("Output name must be a string or null.")
        suffix = Path(output_name).suffix
        if suffix and suffix.lower() != spec.extension:
            raise ValueError(f"Output filename extension does not match --format {spec.name!r}.")
    filename = validate_output_name(output_name, spec.extension)
    output_root = Path(output_dir).expanduser().resolve()
    output_root.mkdir(parents=True, exist_ok=True)
    # Keep the final path beneath the resolved output directory. Resolving a
    # pre-existing symlink here could redirect a broken-link replacement
    # outside that directory.
    destination = output_root / filename
    if destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")

    streamlink_executable = shutil.which("streamlink")
    ffmpeg_executable = shutil.which("ffmpeg")
    if not streamlink_executable or not ffmpeg_executable:
        raise RuntimeError("Streamlink and FFmpeg must be installed locally for live capture.")
    if not shutil.which("ffprobe"):
        raise RuntimeError("ffprobe is required to validate a live capture.")

    sleep_until(schedule.start_at)
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=".getalmix-capture-", suffix=spec.extension, dir=str(output_root)
    )
    os.close(descriptor)
    temporary_output = Path(temporary_name)
    temporary_output.unlink()
    streamlink_stderr = tempfile.TemporaryFile()
    ffmpeg_stderr = tempfile.TemporaryFile()
    streamlink_process: subprocess.Popen[Any] | None = None
    ffmpeg_process: subprocess.Popen[Any] | None = None
    status = _RunStatus()
    try:
        streamlink_process = subprocess.Popen(
            build_streamlink_command(streamlink_executable, url, quality),
            stdout=subprocess.PIPE,
            stderr=streamlink_stderr,
            shell=False,
        )
        ffmpeg_process = subprocess.Popen(
            build_ffmpeg_command(
                ffmpeg_executable, temporary_output, spec, overwrite=overwrite
            ),
            stdin=streamlink_process.stdout,
            stdout=subprocess.DEVNULL,
            stderr=ffmpeg_stderr,
            shell=False,
        )
        # The parent must close its copy so FFmpeg receives EOF at source end.
        if streamlink_process.stdout is not None:
            streamlink_process.stdout.close()
        status = _wait_for_processes(
            streamlink_process, ffmpeg_process, schedule.stop_at, eof_timeout=timeout
        )
        if status.stop_requested:
            # The monitor only reports why it stopped. Perform the graceful
            # sequence here once, then inspect the finalized return codes.
            stop_processes(streamlink_process, ffmpeg_process)
        source_code = streamlink_process.returncode
        sink_code = ffmpeg_process.returncode
        source_sigpipe = getattr(signal, "SIGPIPE", 13)
        allowed_source_stops = {0, -signal.SIGINT, -signal.SIGTERM, -source_sigpipe}
        if status.stop_requested:
            # Streamlink can report Ctrl+C as 128 + signal rather than as a
            # negative Popen return code. These codes are accepted only when
            # this capture requested the stop; an ordinary source error fails.
            allowed_source_stops.update(
                {128 + signal.SIGINT, 128 + signal.SIGTERM, 128 + source_sigpipe}
            )
        if status.source_failed:
            detail = _error_text(streamlink_stderr) or _error_text(ffmpeg_stderr)
            raise CaptureError(f"Streamlink capture failed: {detail or 'unknown error'}")
        if status.sink_early and not status.interrupted:
            raise CaptureError("FFmpeg stopped before Streamlink; the capture is incomplete.")
        if status.eof_timeout and not status.interrupted:
            raise CaptureError("FFmpeg did not finish after Streamlink closed its input.")
        if sink_code != 0:
            detail = _error_text(ffmpeg_stderr) or _error_text(streamlink_stderr)
            raise CaptureError(f"FFmpeg capture failed: {detail or 'unknown error'}")
        # A scheduled or interrupted stop may terminate Streamlink with one
        # of the expected signals, but an ordinary source error is never
        # hidden by the fact that FFmpeg produced a file.
        if source_code not in allowed_source_stops:
            detail = _error_text(streamlink_stderr) or _error_text(ffmpeg_stderr)
            raise CaptureError(f"Streamlink capture failed: {detail or 'unknown error'}")
        validation = _validate_capture_output(
            temporary_output, destination, overwrite=overwrite, timeout=timeout
        )
    except Exception as exc:
        partial = _preserve_partial(temporary_output)
        if partial is not None and isinstance(exc, (RuntimeError, OSError, ValueError)):
            raise CaptureError(f"{exc} Partial capture retained at {partial}.") from exc
        raise
    finally:
        # This also covers exceptions while starting either child and Ctrl+C
        # outside the monitor. Close the parent's pipe first: if FFmpeg could
        # not start, Streamlink must not remain blocked writing to a full pipe.
        for process in (streamlink_process, ffmpeg_process):
            if process is not None and process.stdout is not None and not process.stdout.closed:
                process.stdout.close()
        # Only the exact child PIDs are signaled; never use a process-name kill.
        if streamlink_process is not None or ffmpeg_process is not None:
            stop_processes(streamlink_process, ffmpeg_process)
        streamlink_stderr.close()
        ffmpeg_stderr.close()

    metadata = {
        "capture": "live-hls",
        "tools": ["streamlink", "ffmpeg"],
        "quality": quality,
        "format": spec.name,
        "interrupted": status.interrupted,
    }
    tracks = validation["streams"]
    result: dict[str, Any] = {
        "output": str(destination),
        "sources": [url],
        "tracks": tracks,
        "metadata": metadata,
        "validation": validation,
        "interrupted": status.interrupted,
    }
    if receipt:
        receipt_data = build_receipt(destination, sources=[url], tracks=tracks, metadata=metadata)
        result["receipt"] = str(write_receipt(receipt_data))
        result["sha256"] = receipt_data["sha256"]
    else:
        result["sha256"] = sha256_file(destination)
    return result
