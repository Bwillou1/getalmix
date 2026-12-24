"""Load user-supplied Netscape cookies without persisting their values.

The cookie file is an explicit local input. getalmix never reads a browser
profile automatically and never includes cookie values in receipts or logs.
"""

from __future__ import annotations

import http.cookiejar
import os
import time
import warnings
from pathlib import Path


_MAX_COOKIE_FILE_BYTES = 1024 * 1024


def validate_cookie_file(cookie_file: str | os.PathLike[str]) -> Path:
    """Return an absolute path after checking a local cookie file."""

    if not isinstance(cookie_file, (str, os.PathLike)):
        raise ValueError("The cookie file must be a local path.")
    if isinstance(cookie_file, str) and not cookie_file.strip():
        raise ValueError("The cookie file path is empty.")
    try:
        path = Path(cookie_file).expanduser()
        if any(char in str(path) for char in ("\x00", "\r", "\n")):
            raise ValueError("The cookie file path is invalid.")
        path = path.resolve()
    except (TypeError, ValueError, OSError, RuntimeError) as exc:
        raise ValueError("The cookie file path is invalid.") from exc
    try:
        if not path.is_file():
            raise ValueError(f"Cookie file is not a regular file: {path}")
        if path.stat().st_size > _MAX_COOKIE_FILE_BYTES:
            raise ValueError("Cookie file is too large.")
    except OSError as exc:
        raise ValueError(f"Cookie file is not readable: {path}") from exc
    return path


def load_cookie_jar(cookie_file: str | os.PathLike[str]) -> http.cookiejar.MozillaCookieJar:
    """Load a Netscape cookie file into an in-memory cookie jar.

    Session cookies are retained, while expired cookies are ignored. Parsing
    errors are deliberately sanitized: ``MozillaCookieJar`` can include the
    offending line, which may contain a session secret, in its exception.
    """

    path = validate_cookie_file(cookie_file)
    jar = http.cookiejar.MozillaCookieJar(str(path))
    try:
        # Some browser exporters use 0 for a session cookie. Load first, then
        # normalize that convention and remove genuinely expired cookies.
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            jar.load(ignore_discard=True, ignore_expires=True)
    except (http.cookiejar.LoadError, OSError, UnicodeError, ValueError) as exc:
        raise ValueError(f"Unable to parse Netscape cookie file: {path}") from exc
    now = time.time()
    for cookie in list(jar):
        if cookie.expires == 0:
            cookie.expires = None
            cookie.discard = True
        elif cookie.is_expired(now):
            jar.clear(cookie.domain, cookie.path, cookie.name)
    if not len(jar):
        raise ValueError("Cookie file contains no usable cookies.")
    for cookie in jar:
        name = cookie.name or ""
        value = cookie.value or ""
        if any(char in name + value for char in ("\r", "\n", "\x00")):
            raise ValueError("Cookie file contains invalid cookie data.")
    return jar


__all__ = ["load_cookie_jar", "validate_cookie_file"]
