"""Shared, validating HTTP helpers for native skills.

All remote resources use HTTP(S), validated redirects, and optional cookies
from an explicitly supplied local jar.  Sensitive headers are never forwarded
to a different origin.
"""

from __future__ import annotations

import threading
from http.cookiejar import CookieJar
from urllib.error import HTTPError, URLError
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPCookieProcessor, HTTPRedirectHandler, Request, build_opener

from getalmix.core.guard import GuardError, validate_url


_MAX_TEXT_BYTES = 8 * 1024 * 1024
_USER_AGENT = "getalmix/0.1 (+native assembly)"

_AUTH_HINT = (
    "The source requires an authorized session. If this is your own session, "
    "export cookies to a Netscape file and pass --cookies FILE."
)


class DownloadError(RuntimeError):
    """A remote resource could not be downloaded.

    ``retryable`` marks transient failures (network errors, timeouts, 5xx,
    429) that segment downloads may retry.  ``status`` carries the HTTP
    status when one exists.
    """

    def __init__(
        self,
        message: str,
        *,
        status: int | None = None,
        retryable: bool = False,
    ) -> None:
        super().__init__(message)
        self.status = status
        self.retryable = retryable


class LockedCookieJar:
    """Serialize CookieJar access so parallel workers can share one jar.

    ``HTTPCookieProcessor`` only calls ``add_cookie_header`` and
    ``extract_cookies``; both are guarded so concurrent segment downloads
    never mutate the jar mid-read.
    """

    def __init__(self, jar: CookieJar) -> None:
        self._jar = jar
        self._lock = threading.Lock()

    def add_cookie_header(self, request) -> None:
        with self._lock:
            self._jar.add_cookie_header(request)

    def extract_cookies(self, response, request) -> None:
        with self._lock:
            self._jar.extract_cookies(response, request)

    def __getattr__(self, name: str):
        return getattr(self._jar, name)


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


def open_url(
    url: str,
    timeout: float,
    headers: dict[str, str] | None = None,
    cookie_jar: CookieJar | None = None,
):
    """Open a validated URL with the shared redirect/cookie policy."""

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
        message = f"Unable to download {url}: HTTP {exc.code}"
        if exc.code in {401, 403}:
            message = f"{message}. {_AUTH_HINT}"
        raise DownloadError(
            message,
            status=exc.code,
            retryable=exc.code in {408, 425, 429} or 500 <= exc.code < 600,
        ) from exc
    except (URLError, OSError) as exc:
        raise DownloadError(
            f"Unable to download {url}: {exc}",
            retryable=True,
        ) from exc
    try:
        validate_url(response.geturl())
    except GuardError as exc:
        response.close()
        raise GuardError("The redirect leads to a disallowed URL.") from exc
    return response


def fetch_text(
    url: str,
    timeout: float,
    cookie_jar: CookieJar | None = None,
    *,
    max_bytes: int = _MAX_TEXT_BYTES,
    label: str = "document",
) -> str:
    """Fetch a bounded UTF-8 text resource."""

    with open_url(url, timeout, cookie_jar=cookie_jar) as response:
        data = response.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise GuardError(f"The {label} exceeds the maximum allowed size.")
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        raise GuardError(f"The {label} is not valid UTF-8 text.") from exc
