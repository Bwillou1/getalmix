"""Deterministic FFmpeg remuxing and ffprobe validation."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from getalmix.core.formats import FormatSpec
from getalmix.core.guard import validate_timeout
from getalmix.core.pipeline import Cut, quality_height, seconds_argument


def _run(command: list[str], timeout: float) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            command,
            shell=False,
            check=False,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError(f"Media tool failed: {exc}") from exc


def _error_detail(completed: subprocess.CompletedProcess[str]) -> str:
    return (completed.stderr or completed.stdout or "").strip()[-2000:]


def build_remux_command(
    executable: str,
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str],
    spec: FormatSpec,
    *,
    cut: Cut | None = None,
    quality: str | None = None,
    overwrite: bool = False,
) -> list[str]:
    """Build an argument vector; never interpolate a shell command."""

    if not isinstance(executable, str) or not executable:
        raise ValueError("FFmpeg executable is required.")
    command = [
        executable,
        "-hide_banner",
        "-loglevel",
        "error",
        "-nostdin",
        "-y" if overwrite else "-n",
        "-i",
        str(Path(input_path).resolve()),
    ]
    if cut is not None:
        # Cutting after -i and re-encoding avoids keyframe-only, inaccurate
        # cuts.  The output interval is explicit and deterministic.
        command.extend(["-ss", seconds_argument(cut.start), "-t", seconds_argument(cut.duration)])
    height = quality_height(quality)
    if height is not None:
        command.extend(["-vf", f"scale=-2:{height}"])
    command.extend(["-map", "0:v:0?", "-map", "0:a:0?"])
    needs_reencode = cut is not None or height is not None or not spec.remux
    if needs_reencode:
        command.extend(["-c:v", spec.reencode_video, "-c:a", spec.reencode_audio])
    else:
        command.extend(["-c:v", spec.video_codec, "-c:a", spec.audio_codec])
    if spec.name == "mp4":
        command.extend(["-movflags", "+faststart", "-video_track_timescale", "90000"])
    if spec.name == "webm" and needs_reencode:
        command.extend(["-crf", "30", "-b:v", "0", "-b:a", "128k"])
    command.extend(
        [
            "-map_metadata",
            "-1",
            "-avoid_negative_ts",
            "make_zero",
            str(Path(output_path).resolve()),
        ]
    )
    return command


def probe_media(path: str | os.PathLike[str], *, timeout: float = 30.0) -> dict[str, Any]:
    """Run ffprobe and require a readable media stream."""

    media = Path(path).resolve()
    if not media.is_file() or media.stat().st_size == 0:
        raise RuntimeError(f"Media output is missing or empty: {media.name}")
    executable = shutil.which("ffprobe")
    if not executable:
        raise RuntimeError("ffprobe is required to validate the assembled output.")
    timeout = validate_timeout(timeout)
    completed = _run(
        [
            executable,
            "-v",
            "error",
            "-show_format",
            "-show_streams",
            "-of",
            "json",
            str(media),
        ],
        timeout,
    )
    if completed.returncode != 0:
        raise RuntimeError(f"ffprobe rejected the output: {_error_detail(completed) or 'unknown error'}")
    try:
        payload = json.loads(completed.stdout)
    except (TypeError, json.JSONDecodeError) as exc:
        raise RuntimeError("ffprobe returned invalid JSON.") from exc
    if not isinstance(payload, dict) or not isinstance(payload.get("streams"), list):
        raise RuntimeError("ffprobe returned no usable stream description.")
    if not any(
        isinstance(stream, dict) and stream.get("codec_type") in {"video", "audio"}
        for stream in payload["streams"]
    ):
        raise RuntimeError("ffprobe found no video or audio stream in the output.")
    return payload


def probe_summary(payload: dict[str, Any]) -> dict[str, Any]:
    """Keep validation evidence without copying potentially private tags."""

    streams = []
    for stream in payload.get("streams", []):
        if not isinstance(stream, dict):
            continue
        item = {
            key: stream[key]
            for key in (
                "index",
                "codec_type",
                "codec_name",
                "width",
                "height",
                "sample_rate",
                "channels",
                "start_time",
                "duration",
                "time_base",
            )
            if key in stream
        }
        streams.append(item)
    duration = payload.get("format", {}).get("duration") if isinstance(payload.get("format"), dict) else None
    try:
        duration_seconds = float(duration) if duration is not None else None
    except (TypeError, ValueError):
        duration_seconds = None
    return {
        "ffprobe": True,
        "format_name": payload.get("format", {}).get("format_name") if isinstance(payload.get("format"), dict) else None,
        "duration_seconds": duration_seconds,
        "streams": streams,
    }


def remux(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str],
    spec: FormatSpec,
    *,
    cut: Cut | None = None,
    quality: str | None = None,
    overwrite: bool = False,
    timeout: float = 30.0,
) -> dict[str, Any]:
    """Remux atomically, validate with ffprobe, then publish the output."""

    source = Path(input_path).resolve()
    destination = Path(output_path).resolve()
    if not source.is_file():
        raise RuntimeError(f"Input media does not exist: {source.name}")
    if destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")
    ffmpeg_executable = shutil.which("ffmpeg")
    if not ffmpeg_executable:
        raise RuntimeError("FFmpeg is required for format conversion, cutting, or remuxing.")
    if not shutil.which("ffprobe"):
        raise RuntimeError("ffprobe is required to validate the assembled output.")
    timeout = validate_timeout(timeout)
    source_validation = probe_summary(probe_media(source, timeout=timeout))
    destination.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=".getalmix-remux-", suffix=spec.extension, dir=str(destination.parent)
    )
    os.close(descriptor)
    temporary = Path(temporary_name)
    temporary.unlink()  # FFmpeg creates the file and honors -n/-y itself.
    try:
        command = build_remux_command(
            ffmpeg_executable,
            source,
            temporary,
            spec,
            cut=cut,
            quality=quality,
            overwrite=overwrite,
        )
        completed = _run(command, timeout)
        if completed.returncode != 0:
            raise RuntimeError(f"FFmpeg failed: {_error_detail(completed) or 'unknown error'}")
        output_payload = probe_media(temporary, timeout=timeout)
        validation = probe_summary(output_payload)
        required_types = {
            stream.get("codec_type")
            for stream in output_payload.get("streams", [])
            if isinstance(stream, dict)
        }
        # Re-read the source probe's normalized stream list, rather than
        # trusting FFmpeg's exit code alone, to catch dropped tracks.
        source_types = {
            stream.get("codec_type")
            for stream in source_validation["streams"]
            if isinstance(stream, dict)
        }
        missing = {
            kind for kind in source_types if kind in {"video", "audio"}
        } - required_types
        if missing:
            raise RuntimeError(f"FFmpeg dropped required media streams: {', '.join(sorted(missing))}")
        validation["source"] = source_validation
        validation["preserved_stream_types"] = sorted(
            kind for kind in source_types if kind in {"video", "audio"}
        )
        if destination.exists() and not overwrite:
            raise FileExistsError(f"File already exists: {destination}")
        os.replace(temporary, destination)
    finally:
        if temporary.exists():
            temporary.unlink()
    return {"output": str(destination), "validation": validation}
