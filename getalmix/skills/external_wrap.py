"""Safe wrappers around locally installed media command-line tools.

Routing rules — the magic behind ``getalmix "URL"`` for any site:

* page URLs (YouTube, Facebook, Instagram, TikTok, X, Snapchat, WordPress
  embeds, …) go to the locally installed **yt-dlp** (1800+ extractors);
* direct media files (``.mp4``, ``.m3u8``, ``.mp3``, …) go to **FFmpeg**;
* Twitch goes to **Streamlink**.

Every tool runs without a shell, yt-dlp progress feeds the shared
progress bar, downloads are guarded by a stall timeout (no output for
``timeout`` seconds means a hung connection), and failures are translated
into actionable messages — cookie hints for session-gated sources and an
update hint when the local yt-dlp extractor looks outdated.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Callable
from urllib.parse import urlsplit

from getalmix.core.cookies import load_cookie_jar, validate_cookie_file
from getalmix.core.guard import (
    GuardError,
    validate_output_name,
    validate_timeout,
    validate_url,
)
from getalmix.core.pipeline import normalize_quality, quality_height
from getalmix.core.progress import progress


SKILL = {
    "name": "external_wrap",
    "description": "Delegate a URL to a locally installed yt-dlp, FFmpeg, or Streamlink.",
    "native": False,
}

_TOOLS = {"ffmpeg", "yt-dlp", "streamlink"}

#: URLs whose path is a media file itself: no site extractor needed.
_DIRECT_MEDIA_SUFFIXES = (
    ".mp4", ".m4v", ".m4a", ".webm", ".mkv", ".mov", ".flv", ".avi",
    ".ts", ".m2ts", ".mts", ".m4s", ".m3u8", ".mpd",
    ".mp3", ".aac", ".ogg", ".oga", ".opus", ".wav", ".flac",
)

#: Marker line prefix for machine-readable yt-dlp progress (real tab).
_PROGRESS_MARKER = "GETALMIX\t"

_LOGIN_RE = re.compile(
    r"sign in to confirm|confirm you'?re not a bot|log ?in required|"
    r"requires? (?:you to )?log ?in|use --cookies|cookies? (?:file|from)|"
    r"this video is private|private video|members?[- ]only|"
    r"age[- ]restricted|sign in to your|join this channel|not a bot",
    re.IGNORECASE,
)
_UPDATE_RE = re.compile(
    r"signature extraction failed|unable to extract|please report this issue|"
    r"extract(?:or)? failed|is out of date|--update",
    re.IGNORECASE,
)
_RATE_RE = re.compile(
    r"HTTP Error 429|rate[- ]limit|too many requests", re.IGNORECASE
)
_GEO_RE = re.compile(
    r"not available in your (?:country|region)|geo(?:-| )?restrict|"
    r"blocked in your (?:country|region)",
    re.IGNORECASE,
)


def matches(url: str, content: str = "") -> bool:
    """Provide a fallback for valid HTTP(S) URLs not claimed by a native skill."""

    try:
        validate_url(url)
    except GuardError:
        return False
    return True


def _choose_tool(url: str, requested: str | None, *, cookies: bool = False) -> str:
    """Pick the tool for a URL: direct media → FFmpeg, Twitch → Streamlink,
    everything else (any site page) → yt-dlp."""

    if requested is not None:
        if not isinstance(requested, str):
            raise ValueError("The external tool must be specified as a string.")
        tool = requested.lower()
        if tool not in _TOOLS:
            raise ValueError(
                f"Unsupported tool: {requested}. Choose from {', '.join(sorted(_TOOLS))}."
            )
        if cookies and tool != "yt-dlp":
            raise ValueError("Cookie import requires --tool yt-dlp in the external wrapper.")
        return tool
    if cookies:
        return "yt-dlp"
    try:
        path = urlsplit(url).path.lower()
        host = (urlsplit(url).hostname or "").lower()
    except ValueError:
        path, host = "", ""
    if host == "twitch.tv" or host.endswith(".twitch.tv"):
        return "streamlink"
    if any(path.endswith(suffix) for suffix in _DIRECT_MEDIA_SUFFIXES):
        return "ffmpeg"
    # Any other URL is a page: let the local yt-dlp extractor figure it out.
    return "yt-dlp"


def _format_selector(quality: str | None) -> str:
    """Translate a validated quality option into a yt-dlp merge selector."""

    quality = normalize_quality(quality)
    if quality is None or quality == "best":
        return "bestvideo*+bestaudio/best"
    if quality == "worst":
        return "worstvideo*+bestaudio/worst"
    height = quality_height(quality)
    if height is None:  # pragma: no cover - normalized values are exhaustive
        raise ValueError("Invalid quality selection.")
    return (
        f"bestvideo[height<={height}]+bestaudio/"
        f"best[height<={height}]/best"
    )


def _progressive_selector(quality: str | None) -> str:
    """Selector for machines without FFmpeg: progressive files only."""

    quality = normalize_quality(quality)
    if quality is None or quality == "best":
        return "best[ext=mp4]/best"
    if quality == "worst":
        return "worst[ext=mp4]/worst"
    height = quality_height(quality)
    if height is None:  # pragma: no cover - normalized values are exhaustive
        raise ValueError("Invalid quality selection.")
    return f"best[height<={height}][ext=mp4]/best[height<={height}]/best"


def _output_path(
    output_dir: Path, output_name: str | None, tool: str, overwrite: bool
) -> Path:
    default_extension = ".%(ext)s" if tool == "yt-dlp" else (".ts" if tool == "streamlink" else ".mkv")
    name = validate_output_name(output_name, default_extension)
    destination = (output_dir / name).resolve()
    if "%(ext)s" not in name and destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")
    return destination


def _reported_yt_dlp_output(stdout: str, output_dir: Path) -> Path | None:
    """Return a reported yt-dlp output only if it stays in output_dir."""

    for line in reversed(stdout.splitlines()):
        if not line.strip():
            continue
        candidate = Path(line.strip())
        if not candidate.is_absolute():
            candidate = output_dir / candidate
        try:
            candidate = candidate.resolve()
        except OSError:
            continue
        if candidate.parent == output_dir and candidate.is_file():
            return candidate
    return None


def _progress_line(line: str) -> tuple[int, int] | None:
    """Parse one ``GETALMIX<TAB>{json}`` progress line from yt-dlp."""

    if not line.startswith(_PROGRESS_MARKER):
        return None
    try:
        payload = json.loads(line[len(_PROGRESS_MARKER):])
    except ValueError:
        return None
    if not isinstance(payload, dict):
        return None
    percent = payload.get("_percent")
    if percent is None:
        return None
    downloaded = payload.get("downloaded_bytes") or 0
    try:
        return max(0, min(100, int(round(float(percent))))), max(0, int(downloaded))
    except (TypeError, ValueError):
        return None


def _friendly_failure(stderr: str, *, tool: str, cookies_provided: bool) -> str:
    """Turn raw tool diagnostics into an actionable, leak-free message."""

    if cookies_provided:
        # Never echo diagnostics while authenticated: they may carry headers.
        if _LOGIN_RE.search(stderr):
            return (
                f"{tool} failed; your cookie session was rejected or expired. "
                "Re-export cookies from your browser to the Netscape file."
            )
        return f"{tool} failed; check the cookie file and your authorization."

    error_line = next(
        (line.strip() for line in stderr.splitlines() if "ERROR" in line.upper()),
        "",
    )
    hints: list[str] = []
    if _LOGIN_RE.search(stderr):
        hints.append(
            "this source needs an authorized session; if it is yours, export "
            "cookies to a Netscape file and pass --cookies FILE "
            "(never use someone else's cookies)"
        )
    if _RATE_RE.search(stderr):
        hints.append("the site is rate-limiting requests; wait a moment and retry")
    if _GEO_RE.search(stderr):
        hints.append("the content is not available from your region")
    if tool == "yt-dlp" and _UPDATE_RE.search(stderr):
        hints.append("yt-dlp may be out of date; run: python -m pip install -U yt-dlp")

    message = f"{tool} failed"
    if error_line:
        message += f": {error_line[:400]}"
    if hints:
        message += " — " + "; ".join(hints)
    return message


def _execute(
    command: list[str],
    *,
    label: str,
    stall_timeout: float | None = None,
    on_line: Callable[[str], None] | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run *command* without a shell, streaming output line by line.

    ``stall_timeout`` kills the process when neither stdout nor stderr
    produced anything for that many seconds — download tools emit
    progress continuously, so silence means a hung connection.  Lines are
    also forwarded to ``on_line`` (used for progress rendering).
    """

    process = subprocess.Popen(
        command,
        shell=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
        encoding="utf-8",
        errors="replace",
    )
    stdout_lines: list[str] = []
    stderr_lines: list[str] = []
    state = {"last": time.monotonic()}

    def reader(stream: Any, sink: list[str]) -> None:
        try:
            for line in stream:
                sink.append(line)
                state["last"] = time.monotonic()
                if on_line is not None:
                    try:
                        on_line(line)
                    except Exception:  # noqa: BLE001 - progress must never kill a download
                        pass
        except (ValueError, OSError):
            pass

    readers = [
        threading.Thread(target=reader, args=(process.stdout, stdout_lines), daemon=True),
        threading.Thread(target=reader, args=(process.stderr, stderr_lines), daemon=True),
    ]
    for thread in readers:
        thread.start()
    try:
        while process.poll() is None:
            if stall_timeout is not None and time.monotonic() - state["last"] > stall_timeout:
                process.kill()
                process.wait()
                raise RuntimeError(
                    f"{label} stalled: no data for {stall_timeout:g} seconds "
                    "(hung connection or tool freeze)"
                )
            time.sleep(0.05)
    finally:
        for thread in readers:
            thread.join(timeout=2)
    return subprocess.CompletedProcess(
        command,
        process.returncode,
        "".join(stdout_lines),
        "".join(stderr_lines),
    )


def _yt_dlp_command(
    executable: str,
    url: str,
    destination: Path,
    quality: str | None,
    cookie_path: Path | None,
    *,
    mergeable: bool,
    overwrite: bool,
) -> list[str]:
    command = [
        executable,
        "--no-playlist",
        "--no-part",
        "--newline",
        "--progress",
        "--progress-template",
        _PROGRESS_MARKER + "%(progress)j",
        "--print",
        "after_move:filepath",
        "--no-quiet",
        "--force-overwrites" if overwrite else "--no-overwrites",
        "-f",
        _format_selector(quality) if mergeable else _progressive_selector(quality),
    ]
    if mergeable:
        # Universal container: the engine's --format auto keeps it MP4.
        command.extend(["--merge-output-format", "mp4"])
    if cookie_path is not None:
        command.extend(["--cookies", str(cookie_path)])
    command.extend(["-o", str(destination), "--", url])
    return command


def assemble(
    url: str,
    *,
    output_dir: str | os.PathLike[str] = ".",
    output_name: str | None = None,
    timeout: float = 30.0,
    overwrite: bool = False,
    tool: str | None = None,
    quality: str | None = None,
    cookie_file: str | os.PathLike[str] | None = None,
    **_: Any,
) -> dict[str, Any]:
    """Run a local external tool without a shell and return its output file.

    ``timeout`` is a stall timeout for yt-dlp/FFmpeg (maximum silence
    before the tool is considered hung) and a total timeout for Streamlink.
    """

    url = validate_url(url)
    timeout = validate_timeout(timeout)
    quality = normalize_quality(quality)
    cookie_path = validate_cookie_file(cookie_file) if cookie_file is not None else None
    if cookie_path is not None:
        # Validate the format before handing the path to yt-dlp. Cookie values
        # remain in the user's file and are never added to the command line.
        load_cookie_jar(cookie_path)
    tool = _choose_tool(url, tool, cookies=cookie_path is not None)
    if tool != "yt-dlp" and quality not in {None, "best"}:
        raise ValueError("Quality selection requires yt-dlp or the native HLS skill.")
    executable = shutil.which(tool)
    if not executable:
        raise RuntimeError(
            f"Tool {tool!r} was not found in PATH. Install it locally or choose another skill."
        )
    output_dir = Path(output_dir).expanduser().resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    destination = _output_path(output_dir, output_name, tool, overwrite)
    has_ffmpeg = shutil.which("ffmpeg") is not None

    if tool == "ffmpeg":
        command = [
            executable,
            "-hide_banner",
            "-loglevel",
            "error",
            "-nostdin",
            "-progress",
            "pipe:1",
            "-nostats",
            "-i",
            url,
            "-c",
            "copy",
            "-y" if overwrite else "-n",
            str(destination),
        ]
        completed = _execute(command, label="ffmpeg", stall_timeout=timeout)
    elif tool == "yt-dlp":
        command = _yt_dlp_command(
            executable,
            url,
            destination,
            quality,
            cookie_path,
            mergeable=has_ffmpeg,
            overwrite=overwrite,
        )
        progress.set_total(100, percent=True)

        def on_line(line: str) -> None:
            parsed = _progress_line(line)
            if parsed is not None:
                progress.set_progress(*parsed)

        completed = _execute(
            command, label="yt-dlp", stall_timeout=timeout, on_line=on_line
        )
    else:
        if destination.exists() and not overwrite:
            raise FileExistsError(f"File already exists: {destination}")
        command = [executable, url, "best", "-o", str(destination)]
        try:
            completed = subprocess.run(
                command,
                shell=False,
                check=False,
                capture_output=True,
                text=True,
                timeout=timeout,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise RuntimeError(f"{tool} failed: {exc}") from exc

    if completed.returncode != 0:
        raise RuntimeError(
            _friendly_failure(
                completed.stderr or completed.stdout or "",
                tool=tool,
                cookies_provided=cookie_path is not None,
            )
        )

    if tool == "yt-dlp":
        output = _reported_yt_dlp_output(completed.stdout or "", output_dir)
    else:
        output = destination
    if output is None or not output.is_file():
        if cookie_path is not None:
            raise RuntimeError(
                f"{tool} did not produce a usable output file; check the cookie file and authorization."
            )
        detail = (completed.stderr or completed.stdout or "").strip()[-1000:]
        raise RuntimeError(f"{tool} did not produce a usable output file. {detail}")
    return {
        "output": str(output.resolve()),
        "sources": [url],
        "tracks": [],
        "metadata": {"tool": tool, "quality": quality},
    }


__all__ = ["assemble", "matches"]
