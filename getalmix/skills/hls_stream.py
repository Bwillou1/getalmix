"""Native HLS/VOD downloader with variant and audio-track selection.

This module intentionally implements the authenticated, unencrypted HLS subset
with Python's standard library and optional user-supplied cookies. FFmpeg is
used only to mux a separately selected audio track; argument lists and
``shell=False`` are used for every subprocess.
"""

from __future__ import annotations

import math
import os
import re
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from http.cookiejar import CookieJar
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPCookieProcessor, HTTPRedirectHandler, Request, build_opener

from getalmix.core.cookies import load_cookie_jar
from getalmix.core.guard import (
    GuardError,
    check_playlist_content,
    validate_output_name,
    validate_timeout,
    validate_url,
)


SKILL = {
    "name": "hls_stream",
    "description": "Download and assemble an unencrypted HLS VOD playlist, optionally with user cookies.",
    "native": True,
}

_MAX_PLAYLIST_BYTES = 8 * 1024 * 1024
_USER_AGENT = "getalmix/0.1 (+local-first HLS)"
_ATTRIBUTE = re.compile(r"([A-Za-z0-9-]+)=(\"[^\"]*\"|[^,]*)")
_BYTE_RANGE = re.compile(r"^(\d+)(?:@(\d+))?$")


@dataclass(frozen=True)
class Segment:
    uri: str
    duration: float | None = None
    byte_range: str | None = None


@dataclass
class MediaPlaylist:
    url: str
    segments: list[Segment]
    init_segment: Segment | None = None
    ended: bool = False
    playlist_type: str | None = None
    partial_segments: int = 0

    @property
    def complete(self) -> bool:
        # A native assembly must never silently truncate a playlist.  VOD is
        # accepted only when the server explicitly marks its end as well.
        return self.ended


@dataclass(frozen=True)
class Variant:
    uri: str
    bandwidth: int | None = None
    resolution: str | None = None
    audio: str | None = None
    codecs: str | None = None


@dataclass(frozen=True)
class MediaTrack:
    uri: str | None
    kind: str
    language: str | None = None
    name: str | None = None
    default: bool = False


@dataclass
class MasterPlaylist:
    url: str
    variants: list[Variant]
    media: list[MediaTrack]


def matches(url: str, content: str = "") -> bool:
    """Recognize HLS URLs and playlist content supplied by a caller."""

    try:
        path = urlsplit(url).path.lower()
    except ValueError:
        return False
    return path.endswith(".m3u8") or content.lstrip("\ufeff").lstrip().startswith("#EXTM3U")


def parse_attributes(value: str) -> dict[str, str]:
    """Parse HLS attribute lists, including quoted URIs containing commas."""

    attributes: dict[str, str] = {}
    for match in _ATTRIBUTE.finditer(value):
        key = match.group(1).upper()
        raw_value = match.group(2).strip()
        if raw_value.startswith('"') and raw_value.endswith('"'):
            raw_value = raw_value[1:-1]
        attributes[key] = raw_value
    return attributes


def _integer(value: str | None) -> int | None:
    if value is None:
        return None
    try:
        return int(value)
    except ValueError:
        return None


def parse_master_playlist(text: str, url: str) -> MasterPlaylist:
    check_playlist_content(text)
    variants: list[Variant] = []
    media: list[MediaTrack] = []
    pending: dict[str, str] | None = None
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if line.upper().startswith("#EXT-X-STREAM-INF:"):
            pending = parse_attributes(line.split(":", 1)[1])
            continue
        if line.upper().startswith("#EXT-X-MEDIA:"):
            attributes = parse_attributes(line.split(":", 1)[1])
            kind = attributes.get("TYPE", "").upper()
            uri = attributes.get("URI")
            media.append(
                MediaTrack(
                    uri=urljoin(url, uri) if uri else None,
                    kind=kind,
                    language=attributes.get("LANGUAGE"),
                    name=attributes.get("NAME"),
                    default=attributes.get("DEFAULT", "").upper() == "YES",
                )
            )
            continue
        if line and not line.startswith("#") and pending is not None:
            variants.append(
                Variant(
                    uri=urljoin(url, line),
                    bandwidth=_integer(pending.get("BANDWIDTH")),
                    resolution=pending.get("RESOLUTION"),
                    audio=pending.get("AUDIO"),
                    codecs=pending.get("CODECS"),
                )
            )
            pending = None
    if pending is not None:
        raise GuardError("An HLS variant is declared without a URI.")
    return MasterPlaylist(url=url, variants=variants, media=media)


def parse_media_playlist(text: str, url: str) -> MediaPlaylist:
    check_playlist_content(text)
    segments: list[Segment] = []
    init_segment: Segment | None = None
    ended = False
    playlist_type: str | None = None
    partial_segments = 0
    pending_duration: float | None = None
    pending_range: str | None = None

    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line == "#EXTM3U":
            continue
        upper = line.upper()
        if upper == "#EXT-X-MAP" or upper.startswith("#EXT-X-MAP:"):
            if init_segment is not None or segments:
                raise GuardError("HLS map changes are not supported.")
            if upper == "#EXT-X-MAP":
                raise GuardError("Malformed EXT-X-MAP directive.")
            attributes = parse_attributes(line.split(":", 1)[1])
            uri = attributes.get("URI")
            if not uri:
                raise GuardError("An HLS map must include a URI.")
            init_segment = Segment(
                uri=urljoin(url, uri), byte_range=attributes.get("BYTERANGE")
            )
        elif upper.startswith("#EXT-X-PLAYLIST-TYPE:"):
            playlist_type = line.split(":", 1)[1].strip().upper()
        elif upper.startswith("#EXTINF:"):
            value = line.split(":", 1)[1].split(",", 1)[0].strip()
            try:
                pending_duration = float(value)
            except ValueError as exc:
                raise GuardError(f"Invalid HLS duration: {value!r}.") from exc
            if not math.isfinite(pending_duration) or pending_duration < 0:
                raise GuardError(f"Invalid HLS duration: {value!r}.")
        elif upper.startswith("#EXT-X-BYTERANGE:"):
            pending_range = line.split(":", 1)[1].strip()
        elif upper.startswith("#EXT-X-PART:"):
            partial_segments += 1
        elif upper == "#EXT-X-ENDLIST":
            ended = True
        elif line.startswith("#"):
            continue
        else:
            if pending_duration is None:
                raise GuardError("An HLS segment must be preceded by a valid EXTINF.")
            segments.append(
                Segment(
                    uri=urljoin(url, line),
                    duration=pending_duration,
                    byte_range=pending_range,
                )
            )
            pending_duration = None
            pending_range = None

    if not segments:
        raise GuardError("The HLS playlist contains no segments.")
    return MediaPlaylist(
        url=url,
        segments=segments,
        init_segment=init_segment,
        ended=ended,
        playlist_type=playlist_type,
        partial_segments=partial_segments,
    )


def parse_playlist(text: str, url: str) -> MasterPlaylist | MediaPlaylist:
    """Parse either a master or media playlist after applying the guard."""

    if not text.lstrip("\ufeff").lstrip().startswith("#EXTM3U"):
        raise GuardError("The document is not an HLS playlist (#EXTM3U expected).")
    check_playlist_content(text)
    if any(
        line.strip().upper().startswith("#EXT-X-STREAM-INF:")
        for line in text.splitlines()
    ):
        master = parse_master_playlist(text, url)
        if not master.variants:
            raise GuardError("The HLS master playlist contains no variants.")
        return master
    return parse_media_playlist(text, url)


def _origin(url: str) -> tuple[str, str, int | None]:
    parsed = urlsplit(url)
    try:
        port = parsed.port
    except ValueError:
        port = None
    return parsed.scheme.lower(), (parsed.hostname or "").lower(), port


class _ValidatingRedirectHandler(HTTPRedirectHandler):
    """Validate redirects and never forward credentials to another origin."""

    def __init__(self, cookie_jar: CookieJar | None = None):
        self.cookie_jar = cookie_jar

    @staticmethod
    def _remove_headers(request: Request, names: set[str]) -> None:
        for container in (request.headers, request.unredirected_hdrs):
            for name in list(container):
                if name.lower() in names:
                    del container[name]

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        validate_url(newurl)
        redirected = super().redirect_request(req, fp, code, msg, headers, newurl)
        if redirected is None:
            return None
        cross_origin = _origin(req.full_url) != _origin(newurl)
        if self.cookie_jar is not None or cross_origin:
            sensitive = {"cookie", "cookie2"}
            if cross_origin:
                sensitive.update({"authorization", "proxy-authorization"})
            self._remove_headers(redirected, sensitive)
        if self.cookie_jar is not None:
            # Recompute cookies for the redirect target instead of copying the
            # original Cookie header. This also handles same-origin redirects.
            self.cookie_jar.add_cookie_header(redirected)
        return redirected


def _open_url(
    url: str,
    timeout: float,
    headers: dict[str, str] | None = None,
    cookie_jar: CookieJar | None = None,
):
    url = validate_url(url)
    request_headers = {"User-Agent": _USER_AGENT, "Accept": "*/*"}
    if headers:
        request_headers.update(headers)
    request = Request(url, headers=request_headers)
    handlers = [_ValidatingRedirectHandler(cookie_jar)]
    if cookie_jar is not None:
        handlers.append(HTTPCookieProcessor(cookie_jar))
    try:
        response = build_opener(*handlers).open(request, timeout=timeout)
    except GuardError:
        raise
    except HTTPError as exc:
        location = exc.headers.get("Location") if exc.headers else None
        if exc.code in {301, 302, 303, 307, 308} and location:
            try:
                validate_url(urljoin(url, location))
            except GuardError as guard_exc:
                raise GuardError("The redirect leads to a disallowed URL.") from guard_exc
        raise RuntimeError(f"Unable to download {url}: {exc}") from exc
    except (URLError, OSError) as exc:
        raise RuntimeError(f"Unable to download {url}: {exc}") from exc
    try:
        validate_url(response.geturl())
    except GuardError as exc:
        response.close()
        raise GuardError("The redirect leads to a disallowed URL.") from exc
    return response


def _fetch_text(url: str, timeout: float, cookie_jar: CookieJar | None = None) -> str:
    with _open_url(url, timeout, cookie_jar=cookie_jar) as response:
        data = response.read(_MAX_PLAYLIST_BYTES + 1)
    if len(data) > _MAX_PLAYLIST_BYTES:
        raise GuardError("The HLS playlist exceeds the maximum allowed size.")
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        raise GuardError("The HLS playlist is not valid UTF-8 text.") from exc


def _safe_output_name(name: str | None, default_extension: str) -> str:
    return validate_output_name(name, default_extension)


def _range_header(segment: Segment, positions: dict[str, int]) -> str | None:
    if not segment.byte_range:
        return None
    match = _BYTE_RANGE.match(segment.byte_range.strip())
    if not match:
        raise GuardError(f"Invalid HLS byte range: {segment.byte_range!r}.")
    length = int(match.group(1))
    if length <= 0:
        raise GuardError("The byte range length must be positive.")
    if match.group(2) is not None:
        start = int(match.group(2))
    else:
        start = positions.get(segment.uri, 0)
    positions[segment.uri] = start + length
    return f"bytes={start}-{start + length - 1}"


def _download_segment(
    segment: Segment,
    handle: Any,
    timeout: float,
    positions: dict[str, int],
    cookie_jar: CookieJar | None = None,
) -> None:
    range_header = _range_header(segment, positions)
    headers = {"Range": range_header} if range_header else None
    with _open_url(segment.uri, timeout, headers, cookie_jar=cookie_jar) as response:
        status = getattr(response, "status", None)
        if range_header and status is not None and status != 206:
            raise RuntimeError(
                f"The server did not honor the byte range for {segment.uri}."
            )
        shutil.copyfileobj(response, handle, length=1024 * 1024)


def _write_media(
    playlist: MediaPlaylist,
    destination: Path,
    *,
    timeout: float,
    overwrite: bool,
    cookie_jar: CookieJar | None = None,
) -> list[str]:
    """Concatenate a media playlist into *destination* atomically."""

    if destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=".getalmix-", dir=str(destination.parent)
    )
    temporary = Path(temporary_name)
    positions: dict[str, int] = {}
    sources = [playlist.url]
    try:
        with os.fdopen(descriptor, "wb") as handle:
            if playlist.init_segment:
                sources.append(playlist.init_segment.uri)
                _download_segment(
                    playlist.init_segment, handle, timeout, positions, cookie_jar=cookie_jar
                )
            for segment in playlist.segments:
                sources.append(segment.uri)
                _download_segment(segment, handle, timeout, positions, cookie_jar=cookie_jar)
            handle.flush()
            os.fsync(handle.fileno())
        if destination.exists() and not overwrite:
            raise FileExistsError(f"File already exists: {destination}")
        os.replace(temporary, destination)
    finally:
        if temporary.exists():
            temporary.unlink()
    return sources


def _select_variant(master: MasterPlaylist, requested: str | None) -> Variant:
    if requested is not None:
        for index, variant in enumerate(master.variants):
            if requested in {str(index), variant.uri, str(variant.bandwidth)}:
                return variant
        raise ValueError(
            "Variant not found. Use its index, URI, or BANDWIDTH."
        )

    def resolution_score(variant: Variant) -> int:
        if not variant.resolution:
            return 0
        match = re.match(r"^(\d+)x(\d+)$", variant.resolution)
        return int(match.group(1)) * int(match.group(2)) if match else 0

    return max(
        master.variants,
        key=lambda variant: (variant.bandwidth or 0, resolution_score(variant)),
    )


def _select_audio(tracks: list[MediaTrack], language: str) -> MediaTrack:
    audio = [track for track in tracks if track.kind == "AUDIO" and track.uri]
    if language.lower() == "default":
        selected = next((track for track in audio if track.default), None)
        if selected is None and audio:
            selected = audio[0]
    else:
        wanted = language.casefold()
        selected = next(
            (
                track
                for track in audio
                if (track.language or "").casefold() == wanted
                or (track.language or "").casefold().startswith(wanted + "-")
            ),
            None,
        )
    if selected is None:
        available = ", ".join(track.language or track.name or "unknown" for track in audio)
        raise ValueError(f"Audio track {language!r} not found. Available: {available or 'none'}.")
    return selected


def _mux(video: Path, audio: Path, destination: Path, timeout: float, overwrite: bool) -> None:
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError(
            "FFmpeg is required to mux a separate audio track. "
            "Install FFmpeg or assemble a playlist without a separate audio track."
        )
    command = [
        ffmpeg,
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        str(video),
        "-i",
        str(audio),
        "-map",
        "0:v:0?",
        "-map",
        "1:a:0?",
        "-c",
        "copy",
    ]
    if destination.suffix.lower() == ".mp4":
        command.extend(["-movflags", "+faststart"])
    command.extend(["-y" if overwrite else "-n", str(destination)])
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
        raise RuntimeError(f"FFmpeg failed: {exc}") from exc
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout or "").strip()[-2000:]
        raise RuntimeError(f"FFmpeg rejected the mux: {detail or 'unknown error'}")


def _move_final(source: Path, destination: Path, overwrite: bool) -> None:
    if destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")
    os.replace(source, destination)


def assemble(
    url: str,
    *,
    output_dir: str | os.PathLike[str] = ".",
    output_name: str | None = None,
    language: str | None = None,
    variant: str | None = None,
    timeout: float = 30.0,
    overwrite: bool = False,
    cookie_file: str | os.PathLike[str] | None = None,
    **_: Any,
) -> dict[str, Any]:
    """Download a complete HLS VOD playlist and return an assembly result.

    A master playlist selects its highest-bandwidth variant by default.  When
    ``language`` is supplied, a separate audio rendition is downloaded and
    muxed with FFmpeg.  Live and LL-HLS playlists without ``ENDLIST`` are
    rejected: downloading only their current segments would not be a complete
    assembly.
    """

    url = validate_url(url)
    timeout = validate_timeout(timeout)
    cookie_jar = load_cookie_jar(cookie_file) if cookie_file is not None else None
    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    playlist = parse_playlist(_fetch_text(url, timeout, cookie_jar=cookie_jar), url)
    audio_track: MediaTrack | None = None
    selected_variant: Variant | None = None

    if isinstance(playlist, MasterPlaylist):
        selected_variant = _select_variant(playlist, variant)
        media_url = selected_variant.uri
        media_playlist = parse_playlist(
            _fetch_text(media_url, timeout, cookie_jar=cookie_jar), media_url
        )
        if not isinstance(media_playlist, MediaPlaylist):
            raise GuardError("The selected variant is not a media playlist.")
        if language:
            audio_track = _select_audio(playlist.media, language)
            if not shutil.which("ffmpeg"):
                raise RuntimeError(
                    "FFmpeg is required to mux the requested audio track."
                )
    else:
        media_playlist = playlist
        if variant is not None:
            raise ValueError("The --variant option requires a master playlist.")
        if language:
            raise ValueError(
                "The --language option requires a master playlist with audio tracks."
            )

    if media_playlist.partial_segments:
        raise RuntimeError(
            "LL-HLS playlists with partial segments are not natively supported."
        )
    if not media_playlist.complete:
        raise RuntimeError(
            "This HLS playlist is live or incomplete. Add #EXT-X-ENDLIST "
            "for a completed VOD; getalmix does not truncate playlists."
        )

    default_extension = ".mp4" if media_playlist.init_segment or audio_track else ".ts"
    destination = output_dir / _safe_output_name(output_name, default_extension)
    if destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")

    sources: list[str] = []
    if audio_track is None:
        sources = _write_media(
            media_playlist,
            destination,
            timeout=timeout,
            overwrite=overwrite,
            cookie_jar=cookie_jar,
        )
    else:
        if not audio_track.uri:
            raise ValueError("The selected audio track has no URI.")
        audio_text = _fetch_text(audio_track.uri, timeout, cookie_jar=cookie_jar)
        audio_playlist = parse_playlist(audio_text, audio_track.uri)
        if not isinstance(audio_playlist, MediaPlaylist):
            raise GuardError("The selected audio track is not a media playlist.")
        if audio_playlist.partial_segments or not audio_playlist.complete:
            raise RuntimeError("The audio playlist is live, incomplete, or LL-HLS.")
        with tempfile.TemporaryDirectory(prefix=".getalmix-", dir=str(output_dir)) as temporary_dir:
            temporary = Path(temporary_dir)
            video_extension = ".mp4" if media_playlist.init_segment else ".ts"
            video_path = temporary / ("video" + video_extension)
            audio_path = temporary / ("audio" + (".mp4" if audio_playlist.init_segment else ".ts"))
            sources = _write_media(
                media_playlist,
                video_path,
                timeout=timeout,
                overwrite=True,
                cookie_jar=cookie_jar,
            )
            sources.extend(
                _write_media(
                    audio_playlist,
                    audio_path,
                    timeout=timeout,
                    overwrite=True,
                    cookie_jar=cookie_jar,
                )
            )
            mixed = temporary / ("mixed" + destination.suffix)
            _mux(video_path, audio_path, mixed, timeout, overwrite=True)
            _move_final(mixed, destination, overwrite)

    tracks: list[dict[str, Any]] = [
        {
            "type": "video" if selected_variant else "media",
            "uri": media_playlist.url,
            "segments": len(media_playlist.segments),
        }
    ]
    if selected_variant:
        tracks[0].update(
            {
                "bandwidth": selected_variant.bandwidth,
                "resolution": selected_variant.resolution,
                "codecs": selected_variant.codecs,
            }
        )
    if audio_track:
        tracks.append(
            {
                "type": "audio",
                "language": audio_track.language,
                "name": audio_track.name,
                "uri": audio_track.uri,
                "segments": len(audio_playlist.segments),
            }
        )
    return {
        "output": str(destination.resolve()),
        "sources": sources,
        "tracks": tracks,
        "metadata": {
            "variant": selected_variant.uri if selected_variant else None,
            "audio_language": audio_track.language if audio_track else None,
        },
    }
