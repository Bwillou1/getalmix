"""Input validation and technical safeguards for getalmix.

The guard deliberately handles untrusted URLs and playlists before they reach
an HTTP client or a subprocess. It does not attempt to bypass encryption.
"""

from __future__ import annotations

import math
import re
from pathlib import Path
from urllib.parse import urlsplit


class GuardError(ValueError):
    """Raised when an input is unsafe or unsupported."""


_MAX_URL_LENGTH = 8192
_KEY_START = re.compile(r"^#EXT-X-(?:SESSION-)?KEY\b", re.IGNORECASE)
_KEY_LINE = re.compile(r"^#EXT-X-(?:SESSION-)?KEY\s*:", re.IGNORECASE)
_METHOD = re.compile(r"(?:^|,)METHOD=([^,]+)", re.IGNORECASE)


def validate_url(url: str, *, allowed_schemes: tuple[str, ...] = ("http", "https")) -> str:
    """Return *url* after validating the subset accepted by getalmix.

    Only HTTP(S) URLs are accepted for downloads. Credentials in URLs are
    rejected so they cannot accidentally be copied into a public manifest or
    process listing. Surrounding whitespace is trimmed; internal whitespace
    and control characters are rejected. Percent-encoded URL characters remain valid.
    """

    if not isinstance(url, str) or not url.strip():
        raise GuardError("URL is empty or is not a string.")
    url = url.strip()
    if len(url) > _MAX_URL_LENGTH:
        raise GuardError("URL is too long.")
    if any(char.isspace() or ord(char) < 32 or ord(char) == 127 for char in url):
        raise GuardError("URL contains whitespace or control characters.")

    try:
        parsed = urlsplit(url)
        # Accessing these properties also validates malformed ports/brackets.
        hostname = parsed.hostname
        parsed.port
    except ValueError as exc:
        raise GuardError(f"Invalid URL: {exc}") from exc

    scheme = parsed.scheme.lower()
    if scheme not in {item.lower() for item in allowed_schemes}:
        raise GuardError(f"URL scheme is not allowed: {scheme or '(none)'}.")
    if not parsed.netloc or not hostname:
        raise GuardError("URL must include a host.")
    if parsed.username is not None or parsed.password is not None:
        raise GuardError("Credentials in URLs are not accepted.")
    return url


def validate_timeout(timeout: float) -> float:
    """Return a finite positive timeout or raise a user-facing error."""

    if isinstance(timeout, bool):
        raise ValueError("timeout must be a finite, strictly positive number.")
    try:
        value = float(timeout)
    except (TypeError, ValueError) as exc:
        raise ValueError("timeout must be a finite, strictly positive number.") from exc
    if not math.isfinite(value) or value <= 0:
        raise ValueError("timeout must be a finite, strictly positive number.")
    return value


def validate_output_name(name: str | None, default_extension: str) -> str:
    """Validate a single output filename and return it with its extension.

    Output names are values, never paths. Both slash styles are rejected so
    the rule is consistent on POSIX and Windows. Names beginning with a dash
    are also rejected: they can otherwise be parsed as tool options when a
    relative path is passed to a media command.
    """

    if name is None:
        return "getalmix-output" + default_extension
    if not isinstance(name, str) or not name.strip():
        raise ValueError("Output name is empty.")
    name = name.strip()
    if name in {".", ".."} or name.startswith("-"):
        raise ValueError("Output name is invalid.")
    if any(char in name for char in ("/", "\\", "\x00", ":")) or any(
        ord(char) < 32 or ord(char) == 127 for char in name
    ):
        raise ValueError("Output name must be a filename, not a path.")
    if name.endswith((" ", ".")):
        raise ValueError("Output name must not end with a space or a period.")
    if Path(name).name != name:
        raise ValueError("Output name must be a filename, not a path.")
    if not Path(name).suffix:
        name += default_extension
    return name


def check_playlist_content(content: str) -> None:
    """Reject encrypted HLS playlists before any segment is downloaded.

    ``METHOD=NONE`` is explicitly allowed. Unknown key methods are rejected
    as well, rather than risking an attempt to interpret encrypted media.
    """

    if not isinstance(content, str):
        raise GuardError("Playlist content must be text.")

    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not _KEY_START.match(line):
            continue
        if not _KEY_LINE.match(line):
            raise GuardError("Malformed HLS key directive.")
        attributes = line.split(":", 1)[1]
        match = _METHOD.search(attributes)
        method = match.group(1).strip().strip('"').upper() if match else ""
        if not method:
            raise GuardError("Malformed HLS key directive.")
        if method != "NONE":
            raise GuardError(
                f"Encrypted HLS playlist rejected (METHOD={method}). "
                "Use an unencrypted playlist."
            )
