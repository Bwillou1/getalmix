"""Input validation and neutral technical safeguards for getalmix.

The guard handles untrusted URLs and playlists before they reach an HTTP
client or a subprocess. It uses technical signatures only; it does not
maintain a domain blocklist and does not attempt to bypass encryption or
authentication.
"""

from __future__ import annotations

import math
import re
from pathlib import Path
from urllib.parse import parse_qsl, urlsplit


class GuardError(ValueError):
    """Raised when an input is unsafe or unsupported."""


_MAX_URL_LENGTH = 8192
_KEY_START = re.compile(r"^#EXT-X-(?:SESSION-)?KEY\b", re.IGNORECASE)
_KEY_LINE = re.compile(r"^#EXT-X-(?:SESSION-)?KEY\s*:", re.IGNORECASE)
_XML_COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)

# These are structured manifest signatures, not hostname or URL filtering.
_DRM_TAG = re.compile(
    r"<(?:[A-Za-z_][\w.-]*:)?(?:ContentProtection|Widevine|PlayReady|FairPlay|Marlin|DRM)\b"
        r"|<(?:cenc|mspr|dashif|widevine|playready|fairplay|marlin):(?:pssh|pro|laurl)\b",
    re.IGNORECASE,
)
_AUTH_BYPASS_TAG = re.compile(
    r"<(?:[A-Za-z_][\w.-]*:)?(?:AuthenticationBypass|AuthBypass|SkipAuthentication|DisableAuthentication|NoAuth)\b",
    re.IGNORECASE,
)
_AUTH_BYPASS_DIRECTIVE = re.compile(
    r"(?:\bauth(?:entication)?[ _.-]*bypass\b|\bbypass[ _.-]*auth(?:entication)?\b|"
    r"\bdisable[ _.-]*auth(?:entication)?\b|\bskip[ _.-]*auth(?:entication)?\b|"
    r"\bno[ _.-]*auth(?:entication)?\b)"
    r"\s*[:=]\s*(?:true|yes|1|on|enabled|none|disabled)\b",
    re.IGNORECASE,
)
_AUTH_DISABLED_DIRECTIVE = re.compile(
    r"\bauth(?:entication)?\s*[:=]\s*(?:0|false|no|none|off|disabled)\b",
    re.IGNORECASE,
)

_AUTH_BYPASS_PARAMS = {
    "auth_bypass",
    "authentication_bypass",
    "bypass_auth",
    "bypass_authentication",
    "skip_auth",
    "skip_authentication",
    "disable_auth",
    "disable_authentication",
    "no_auth",
    "no_authentication",
    "noauth",
}
_AUTH_DISABLED_VALUES = {"0", "false", "no", "none", "off", "disabled"}
_AUTH_BYPASS_FALSE_VALUES = {"0", "false", "no", "off"}
# Compare compact names as well as separator-separated names so encoded or
# unusual spellings cannot turn an explicit bypass flag into an ignored one.
_AUTH_BYPASS_COMPACT_PARAMS = {name.replace("_", "") for name in _AUTH_BYPASS_PARAMS}


def _normalize_parameter_name(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "_", name.strip().lower()).strip("_")


def _check_auth_bypass_query(query: str) -> None:
    """Reject explicit authentication-bypass flags without inspecting hosts."""

    try:
        items = parse_qsl(query, keep_blank_values=True)
    except ValueError as exc:
        raise GuardError(f"Invalid URL query: {exc}") from exc
    for key, value in items:
        normalized_key = _normalize_parameter_name(key)
        normalized_value = value.strip().lower()
        if normalized_key.replace("_", "") in _AUTH_BYPASS_COMPACT_PARAMS:
            # A false value does not request a bypass; an empty or unknown
            # value is rejected conservatively because its meaning is unclear.
            if normalized_value not in _AUTH_BYPASS_FALSE_VALUES:
                raise GuardError("Authentication bypass parameters are not allowed in URLs.")
        if normalized_key in {"auth", "authentication"} and normalized_value in _AUTH_DISABLED_VALUES:
            raise GuardError("Authentication bypass parameters are not allowed in URLs.")


def validate_url(url: str, *, allowed_schemes: tuple[str, ...] = ("http", "https")) -> str:
    """Return *url* after validating the subset accepted by getalmix.

    Only HTTP(S) URLs are accepted for downloads. Credentials in URLs are
    rejected so they cannot accidentally be copied into a public manifest or
    process listing. Surrounding whitespace is trimmed; internal whitespace
    and control characters are rejected. Percent-encoded URL characters remain valid.
    Explicit authentication-bypass parameters are rejected. Hostnames are never
    compared with a blocklist.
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
    _check_auth_bypass_query(parsed.query)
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


def _hls_attributes(value: str) -> dict[str, str]:
    """Parse an HLS attribute list without looking inside quoted strings."""

    attributes: dict[str, str] = {}
    position = 0
    while position < len(value):
        while position < len(value) and value[position].isspace():
            position += 1
        if position >= len(value):
            break
        key_start = position
        while position < len(value) and (
            value[position].isalnum() or value[position] in "-_"
        ):
            position += 1
        if key_start == position:
            raise GuardError("Malformed HLS attribute list.")
        key = value[key_start:position].upper()
        while position < len(value) and value[position].isspace():
            position += 1
        if position >= len(value) or value[position] != "=":
            raise GuardError("Malformed HLS attribute list.")
        position += 1
        while position < len(value) and value[position].isspace():
            position += 1
        if position < len(value) and value[position] == '"':
            position += 1
            value_start = position
            while position < len(value) and value[position] != '"':
                position += 1
            if position >= len(value):
                raise GuardError("Unterminated quoted HLS attribute.")
            raw_value = value[value_start:position]
            position += 1
        else:
            value_start = position
            while position < len(value) and value[position] != ",":
                position += 1
            raw_value = value[value_start:position].strip()
        if key in attributes:
            raise GuardError(f"Duplicate HLS attribute: {key}.")
        attributes[key] = raw_value
        while position < len(value) and value[position].isspace():
            position += 1
        if position < len(value):
            if value[position] != ",":
                raise GuardError("Malformed HLS attribute list.")
            position += 1
            while position < len(value) and value[position].isspace():
                position += 1
            if position >= len(value):
                raise GuardError("Malformed HLS attribute list.")
    return attributes


def _check_hls_key_directives(content: str) -> None:
    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not _KEY_START.match(line):
            continue
        if not _KEY_LINE.match(line):
            raise GuardError("Malformed HLS key directive.")
        attributes = _hls_attributes(line.split(":", 1)[1])
        method = attributes.get("METHOD", "").strip().upper()
        if not method:
            raise GuardError("Malformed HLS key directive.")
        if method != "NONE":
            raise GuardError(
                f"Encrypted HLS playlist rejected (METHOD={method}). "
                "Use an unencrypted playlist."
            )
        key_format = attributes.get("KEYFORMAT", "").strip().lower()
        if key_format and key_format != "identity":
            raise GuardError("DRM-protected HLS key formats are not supported.")


def check_technical_content(content: str) -> None:
    """Reject explicit DRM, encryption, and authentication-bypass signatures.

    This is a conservative, best-effort check for textual HLS/DASH manifests.
    It does not attempt to identify rights holders, filter domains, or prove
    that content is lawful. Users can modify open-source code, so no technical
    guard can be tamper-proof.
    """

    if not isinstance(content, str):
        raise GuardError("Content must be text.")
    searchable = _XML_COMMENT.sub("", content)
    if _DRM_TAG.search(searchable):
        raise GuardError("DRM-protected content is not supported.")
    if (
        _AUTH_BYPASS_TAG.search(searchable)
        or _AUTH_BYPASS_DIRECTIVE.search(searchable)
        or _AUTH_DISABLED_DIRECTIVE.search(searchable)
    ):
        raise GuardError("Authentication bypass directives are not allowed.")
    _check_hls_key_directives(searchable)


def check_playlist_content(content: str) -> None:
    """Reject encrypted HLS playlists and explicit technical bypass signatures.

    ``METHOD=NONE`` is explicitly allowed when no non-identity key format is
    declared. Unknown key methods are rejected as well, rather than risking an
    attempt to interpret encrypted media.
    """

    if not isinstance(content, str):
        raise GuardError("Playlist content must be text.")
    check_technical_content(content)
