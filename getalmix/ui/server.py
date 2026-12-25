"""Loopback-only HTTP server for the getalmix local web UI."""

from __future__ import annotations

import ipaddress
import json
import socket
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from getalmix import __version__
from getalmix.core.consent import TERMS_VERSION, has_consent, record_consent
from getalmix.core.engine import assemble
from getalmix.core.guard import (
    GuardError,
    validate_output_name,
    validate_timeout,
    validate_url,
)
from getalmix.core.registry import get_registry


_MAX_BODY_BYTES = 64 * 1024
_INDEX = Path(__file__).with_name("index.html")
_SCRIPT = Path(__file__).with_name("app.js")
_TOOL_CHOICES = {"ffmpeg", "yt-dlp", "streamlink"}


def _loopback(host: str) -> bool:
    if not isinstance(host, str):
        return False
    if host.lower() == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


class JobManager:
    """Run local assembly jobs without blocking other HTTP requests."""

    def __init__(self) -> None:
        self._jobs: dict[str, dict[str, Any]] = {}
        self._lock = threading.Lock()

    def start(self, payload: dict[str, Any]) -> dict[str, Any]:
        job_id = uuid.uuid4().hex
        job = {"id": job_id, "status": "pending", "result": None, "error": None}
        with self._lock:
            self._jobs[job_id] = job
        thread = threading.Thread(target=self._run, args=(job_id, payload), daemon=True)
        thread.start()
        return self.get(job_id)  # type: ignore[return-value]

    def _run(self, job_id: str, payload: dict[str, Any]) -> None:
        self._update(job_id, status="running")
        try:
            result = assemble(**payload)
        except Exception as exc:  # job boundary: return a useful local error
            self._update(job_id, status="error", error=str(exc))
        else:
            self._update(job_id, status="done", result=result)

    def _update(self, job_id: str, **changes: Any) -> None:
        with self._lock:
            self._jobs[job_id].update(changes)

    def get(self, job_id: str) -> dict[str, Any] | None:
        with self._lock:
            job = self._jobs.get(job_id)
            return dict(job) if job else None


class GetalmixHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    server_version = "getalmix"
    sys_version = ""

    def __init__(self, address: tuple[str, int], *, consent_dir: str | Path | None = None):
        self.jobs = JobManager()
        self.consent_dir = consent_dir
        if ipaddress.ip_address(address[0]).version == 6:
            self.address_family = socket.AF_INET6
        super().__init__(address, UIRequestHandler)


class UIRequestHandler(BaseHTTPRequestHandler):
    server: GetalmixHTTPServer
    protocol_version = "HTTP/1.1"
    server_version = "getalmix"
    sys_version = ""

    def _headers(self, content_type: str, length: int) -> None:
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(length))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
            "connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'; "
            "base-uri 'none'; form-action 'self'",
        )

    def _json(self, status: int, payload: dict[str, Any], *, close: bool = False) -> None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        if close:
            # Do not parse an unread request body as the next keep-alive request.
            self.close_connection = True
        self.send_response(status)
        self._headers("application/json; charset=utf-8", len(data))
        if close:
            self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def _static(self, path: Path, content_type: str) -> None:
        try:
            data = path.read_bytes()
        except OSError as exc:
            self._json(500, {"error": f"Local file not found: {exc}"})
            return
        self.send_response(200)
        self._headers(content_type, len(data))
        self.end_headers()
        self.wfile.write(data)

    def _read_json_body(self) -> Any:
        length = int(self.headers.get("Content-Length", "0"))
        if length <= 0 or length > _MAX_BODY_BYTES:
            raise ValueError("Request body is empty or too large.")
        return json.loads(self.rfile.read(length).decode("utf-8"))

    def _host_allowed(self) -> bool:
        """Reject DNS-rebinding style Host headers and unexpected ports."""

        raw_host = self.headers.get("Host")
        if not raw_host:
            return False
        try:
            parsed = urlsplit("//" + raw_host)
            if (
                parsed.username is not None
                or parsed.password is not None
                or parsed.path
                or parsed.query
                or parsed.fragment
            ):
                return False
            hostname = parsed.hostname
            port = parsed.port
        except ValueError:
            return False
        if not hostname or not _loopback(hostname):
            return False

        expected_host = self.server.server_address[0]
        if hostname.lower() == "localhost":
            # localhost is a convenient alias for the loopback bind address.
            pass
        elif hostname.lower() != expected_host.lower():
            return False
        if port is None:
            port = 80
        return port == self.server.server_address[1]

    def _origin_allowed(self) -> bool:
        """Allow same-origin browser requests only; non-browser clients may omit Origin."""

        origin = self.headers.get("Origin")
        if origin is None:
            return True
        if origin.lower() == "null":
            return False
        try:
            parsed = urlsplit(origin)
            host = urlsplit("//" + self.headers.get("Host", ""))
            if (
                parsed.scheme not in {"http", "https"}
                or not parsed.hostname
                or not host.hostname
                or parsed.username is not None
                or parsed.password is not None
                or parsed.path
                or parsed.query
                or parsed.fragment
            ):
                return False
            origin_port = parsed.port or (80 if parsed.scheme == "http" else 443)
            host_port = host.port or 80
        except ValueError:
            return False
        return parsed.hostname.lower() == host.hostname.lower() and origin_port == host_port

    def _request_allowed(self) -> bool:
        if self._host_allowed() and self._origin_allowed():
            return True
        self._json(403, {"error": "Local request is not allowed."}, close=True)
        return False

    def _consent_status(self) -> dict[str, Any]:
        return {
            "accepted": has_consent("ui", config_dir=self.server.consent_dir),
            "terms_version": TERMS_VERSION,
        }

    def do_GET(self) -> None:  # noqa: N802 - stdlib handler API
        if not self._request_allowed():
            return
        try:
            path = urlsplit(self.path).path
        except ValueError:
            self._json(400, {"error": "Invalid request path."})
            return
        if path in {"/", "/index.html"}:
            self._static(_INDEX, "text/html; charset=utf-8")
            return
        if path == "/app.js":
            self._static(_SCRIPT, "text/javascript; charset=utf-8")
            return
        if path == "/api/health":
            self._json(200, {"status": "ok", "version": __version__, "local": True})
            return
        if path == "/api/consent":
            self._json(200, self._consent_status())
            return
        if path == "/api/skills":
            self._json(
                200,
                {
                    "skills": [
                        {"name": skill.name, "native": skill.native, "description": skill.description}
                        for skill in get_registry().list()
                    ]
                },
            )
            return
        if path.startswith("/api/jobs/"):
            job_id = path.rsplit("/", 1)[-1]
            job = self.server.jobs.get(job_id)
            if job is None:
                self._json(404, {"error": "Job not found."})
            else:
                self._json(200, job)
            return
        self._json(404, {"error": "Endpoint not found."})

    @staticmethod
    def _validate_payload(payload: Any) -> dict[str, Any]:
        if not isinstance(payload, dict):
            raise ValueError("Request body must be a JSON object.")
        allowed = {
            "url",
            "output_dir",
            "output_name",
            "skill",
            "language",
            "variant",
            "quality",
            "format",
            "cut",
            "lang",
            "timeout",
            "overwrite",
            "tool",
            "receipt",
            "cookie_file",
        }
        unknown = set(payload) - allowed
        if unknown:
            raise ValueError(f"Unknown fields: {', '.join(sorted(unknown))}.")
        if not isinstance(payload.get("url"), str):
            raise ValueError("The 'url' field is required.")
        payload["url"] = validate_url(payload["url"])

        payload.setdefault("output_dir", "./getalmix-output")
        if (
            not isinstance(payload["output_dir"], str)
            or not payload["output_dir"].strip()
            or "\x00" in payload["output_dir"]
        ):
            raise ValueError("The 'output_dir' field must be a valid local directory.")

        for key in (
            "output_name",
            "skill",
            "language",
            "lang",
            "variant",
            "quality",
            "format",
            "cut",
            "tool",
            "cookie_file",
        ):
            value = payload.get(key)
            if value is not None and (not isinstance(value, str) or not value.strip()):
                raise ValueError(f"The '{key}' field must be a non-empty string or null.")
        if payload.get("cookie_file") is not None and any(
            char in payload["cookie_file"] for char in ("\x00", "\r", "\n")
        ):
            raise ValueError("The 'cookie_file' field must be a valid local path.")
        if payload.get("output_name") is not None:
            # Validate the path shape now; the selected skill adds its extension.
            validate_output_name(payload["output_name"], "")
        if payload.get("tool") is not None and payload["tool"] not in _TOOL_CHOICES:
            raise ValueError("Unsupported external tool.")

        if "timeout" in payload:
            payload["timeout"] = validate_timeout(payload["timeout"])
        for key in ("overwrite", "receipt"):
            if key in payload and not isinstance(payload[key], bool):
                raise ValueError(f"The '{key}' field must be a boolean.")
        return payload

    @staticmethod
    def _validate_consent_payload(payload: Any) -> dict[str, Any]:
        if not isinstance(payload, dict):
            raise ValueError("Request body must be a JSON object.")
        unknown = set(payload) - {"accepted", "terms_version"}
        if unknown:
            raise ValueError(f"Unknown fields: {', '.join(sorted(unknown))}.")
        if payload.get("accepted") is not True:
            raise ValueError("Explicit acceptance of the responsible-use terms is required.")
        if payload.get("terms_version") != TERMS_VERSION:
            raise ValueError("The terms version is missing or outdated.")
        return payload

    def do_POST(self) -> None:  # noqa: N802 - stdlib handler API
        if not self._request_allowed():
            return
        try:
            path = urlsplit(self.path).path
        except ValueError:
            self._json(400, {"error": "Invalid request path."}, close=True)
            return
        if path not in {"/api/assemble", "/api/consent"}:
            self._json(404, {"error": "Endpoint not found."}, close=True)
            return
        if self.headers.get_content_type() != "application/json":
            self._json(415, {"error": "Content-Type application/json is required."}, close=True)
            return
        try:
            payload = self._read_json_body()
            if path == "/api/consent":
                payload = self._validate_consent_payload(payload)
            else:
                payload = self._validate_payload(payload)
        except (ValueError, TypeError, json.JSONDecodeError, GuardError) as exc:
            self._json(400, {"error": str(exc)}, close=True)
            return

        if path == "/api/consent":
            try:
                record_consent("ui", config_dir=self.server.consent_dir)
            except OSError as exc:
                self._json(500, {"error": f"Unable to save consent: {exc}"}, close=True)
                return
            self._json(200, {"accepted": True, "terms_version": TERMS_VERSION})
            return

        if not has_consent("ui", config_dir=self.server.consent_dir):
            self._json(
                403,
                {
                    "error": "Responsible-use terms must be accepted before assembly.",
                    "consent_required": True,
                },
                close=True,
            )
            return
        try:
            job = self.server.jobs.start(payload)
        except (RuntimeError, OSError) as exc:
            self._json(500, {"error": f"Unable to start job: {exc}"}, close=True)
            return
        self._json(202, job)


def create_server(
    host: str = "127.0.0.1", port: int = 8080, *, consent_dir: str | Path | None = None
) -> GetalmixHTTPServer:
    """Create a loopback-only server; port 0 and consent_dir support tests."""

    if not isinstance(host, str) or not _loopback(host):
        raise ValueError("The web interface must remain on a loopback address.")
    if host.lower() == "localhost":
        host = "127.0.0.1"
    if isinstance(port, bool) or not isinstance(port, int) or not 0 <= port <= 65535:
        raise ValueError("Invalid port.")
    return GetalmixHTTPServer((host, port), consent_dir=consent_dir)


def serve(host: str = "127.0.0.1", port: int = 8080) -> None:
    server = create_server(host, port)
    actual_host, actual_port = server.server_address[:2]
    display_host = f"[{actual_host}]" if ":" in actual_host else actual_host
    print(f"getalmix UI : http://{display_host}:{actual_port} (loopback only)")
    try:
        server.serve_forever()
    finally:
        server.server_close()
