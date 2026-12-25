"""Safe wrappers around locally installed media command-line tools."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from getalmix.core.cookies import load_cookie_jar, validate_cookie_file
from getalmix.core.guard import (
    GuardError,
    validate_output_name,
    validate_timeout,
    validate_url,
)
from getalmix.core.pipeline import normalize_quality, quality_height


SKILL = {
    "name": "external_wrap",
    "description": "Delegate a URL to a locally installed FFmpeg, yt-dlp, or Streamlink.",
    "native": False,
}

_TOOLS = {"ffmpeg", "yt-dlp", "streamlink"}
_VIDEO_HOSTS = {
    "youtube.com",
    "www.youtube.com",
    "youtu.be",
    "vimeo.com",
    "www.vimeo.com",
    "dailymotion.com",
    "www.dailymotion.com",
    "tiktok.com",
    "www.tiktok.com",
}


def matches(url: str, content: str = "") -> bool:
    """Provide a fallback for valid HTTP(S) URLs not claimed by a native skill."""

    try:
        validate_url(url)
    except GuardError:
        return False
    return True


def _choose_tool(url: str, requested: str | None, *, cookies: bool = False) -> str:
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
    host = (urlsplit(url).hostname or "").lower()
    if host in _VIDEO_HOSTS or host.endswith(".youtube.com"):
        return "yt-dlp"
    if host == "twitch.tv" or host.endswith(".twitch.tv"):
        return "streamlink"
    return "ffmpeg"


def _format_selector(quality: str | None) -> str:
    """Translate a validated quality option into a yt-dlp format selector."""

    quality = normalize_quality(quality)
    if quality is None or quality == "best":
        return "bestvideo*+bestaudio/best"
    if quality == "worst":
        return "worstvideo*+worstaudio/worst"
    height = quality_height(quality)
    if height is None:  # pragma: no cover - normalized values are exhaustive
        raise ValueError("Invalid quality selection.")
    return (
        f"bestvideo[height<={height}]+bestaudio/"
        f"best[height<={height}]/best"
    )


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
    """Run a local external tool without a shell and return its output file."""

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

    if tool == "ffmpeg":
        command = [
            executable,
            "-hide_banner",
            "-loglevel",
            "error",
            "-i",
            url,
            "-c",
            "copy",
            "-y" if overwrite else "-n",
            str(destination),
        ]
    elif tool == "yt-dlp":
        command = [
            executable,
            "--no-playlist",
            "--no-part",
            "--no-progress",
            "--print",
            "after_move:filepath",
            "--force-overwrites" if overwrite else "--no-overwrites",
            "-f",
            _format_selector(quality),
        ]
        if cookie_path is not None:
            command.extend(["--cookies", str(cookie_path)])
        command.extend(["-o", str(destination), "--", url])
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
        if cookie_path is not None:
            # External tools can echo request headers in diagnostics. Do not
            # forward those diagnostics when authenticated cookies are in use.
            raise RuntimeError(f"{tool} failed; check the cookie file and your authorization.")
        detail = (completed.stderr or completed.stdout or "").strip()[-2000:]
        raise RuntimeError(f"{tool} failed: {detail or 'unknown error'}")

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
