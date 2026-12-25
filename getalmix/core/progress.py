"""Terminal progress reporting for local assembly (stderr, opt-in).

The singleton is disabled by default so tests, the web UI, JSON output, and
non-interactive runs never see progress lines.  The CLI enables it for
interactive terminals.  Rendering is throttled and thread-safe: parallel
segment workers call :meth:`Progress.advance` concurrently.
"""

from __future__ import annotations

import os
import sys
import threading
import time
from typing import IO

_REFRESH_INTERVAL = 0.08  # seconds between redraws (~12 Hz)
_BAR_WIDTH = 24

_RESET = "\x1b[0m"
_BOLD = "\x1b[1m"
_CYAN = "\x1b[36m"
_GREEN = "\x1b[32m"


def human_bytes(count: float) -> str:
    step = 1024.0
    value = float(count)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < step or unit == "TB":
            if unit == "B":
                return f"{int(value)} {unit}"
            return f"{value:.1f} {unit}"
        value /= step
    return f"{value:.1f} TB"  # pragma: no cover - unreachable


def _human_rate(bytes_per_second: float) -> str:
    return human_bytes(bytes_per_second) + "/s"


def _human_eta(seconds: float) -> str:
    seconds = max(0, int(seconds))
    minutes, secs = divmod(seconds, 60)
    hours, minutes = divmod(minutes, 60)
    if hours:
        return f"{hours:d}:{minutes:02d}:{secs:02d}"
    return f"{minutes:02d}:{secs:02d}"


class Progress:
    """A single-line, thread-safe progress display for stderr."""

    def __init__(self, refresh_interval: float = _REFRESH_INTERVAL) -> None:
        self._lock = threading.Lock()
        self._enabled = False
        self._stream: IO[str] | None = None
        self._color = False
        self._phase = ""
        self._total = 0
        self._done = 0
        self._bytes = 0
        self._percent = False
        self._started_at = 0.0
        self._last_render = 0.0
        self._on_screen = False
        self._refresh_interval = max(0.0, float(refresh_interval))

    # -- lifecycle ---------------------------------------------------------

    def enable(self, stream: IO[str] | None = None) -> None:
        """Enable rendering on *stream* (default: stderr)."""
        with self._lock:
            self._stream = stream if stream is not None else sys.stderr
            self._color = self._wants_color(self._stream)
            self._enabled = True

    def disable(self) -> None:
        """Disable rendering and erase any line currently on screen."""
        with self._lock:
            self._erase_locked()
            self._enabled = False
            self._stream = None

    @property
    def enabled(self) -> bool:
        with self._lock:
            return self._enabled

    @staticmethod
    def _wants_color(stream: IO[str]) -> bool:
        if os.environ.get("NO_COLOR") is not None:
            return False
        isatty = getattr(stream, "isatty", None)
        return bool(isatty and isatty())

    # -- reporting ---------------------------------------------------------

    def phase(self, label: str) -> None:
        """Start a new phase (e.g. Downloading, Remuxing, Hashing)."""
        with self._lock:
            if not self._enabled:
                return
            self._erase_locked()
            self._phase = label
            self._total = 0
            self._done = 0
            self._bytes = 0
            self._percent = False
            self._started_at = time.monotonic()
            self._last_render = 0.0
            self._render_locked(force=True)

    def set_total(self, total: int, *, percent: bool = False) -> None:
        """Declare the work units for the current phase.

        ``percent=True`` switches the unit display to ``45%`` instead of
        ``45/100`` — used by tools that report their own percentages.
        """
        with self._lock:
            if not self._enabled:
                return
            self._total = max(0, int(total))
            self._percent = bool(percent)
            self._render_locked(force=True)

    def set_progress(self, units: int, byte_count: int = 0) -> None:
        """Set absolute progress for tools that report their own position."""
        with self._lock:
            if not self._enabled:
                return
            self._done = max(0, int(units))
            self._bytes = max(0, int(byte_count))
            complete = 0 < self._total <= self._done
            self._render_locked(force=complete)

    def advance(self, units: int = 1, byte_count: int = 0) -> None:
        """Record completed work units and bytes; redraw when due."""
        with self._lock:
            if not self._enabled:
                return
            self._done += max(0, int(units))
            self._bytes += max(0, int(byte_count))
            # Always draw the final unit so the bar never freezes at 99%.
            complete = 0 < self._total <= self._done
            self._render_locked(force=complete)

    def note(self, message: str) -> None:
        """Erase the bar and leave *message* as a static line."""
        with self._lock:
            if not self._enabled:
                return
            self._erase_locked()
            self._stream.write(message + "\n")  # type: ignore[union-attr]
            self._stream.flush()  # type: ignore[union-attr]

    def finish(self) -> None:
        """Erase the current line so following output starts clean."""
        with self._lock:
            if not self._enabled:
                return
            self._erase_locked()

    # -- rendering ---------------------------------------------------------

    def _render_locked(self, force: bool = False) -> None:
        if self._stream is None:
            return
        now = time.monotonic()
        if not force and now - self._last_render < self._refresh_interval:
            return
        self._last_render = now
        line = self._line_locked(now)
        self._stream.write("\r\x1b[2K" + line)
        self._stream.flush()
        self._on_screen = True

    def _line_locked(self, now: float) -> str:
        phase = self._phase or "Working"
        if self._color:
            phase = f"{_BOLD}{_CYAN}{phase}{_RESET}"
        parts = [phase]
        elapsed = max(now - self._started_at, 1e-6) if self._started_at else 0.0
        if self._total > 0:
            done = min(self._done, self._total)
            filled = int(_BAR_WIDTH * done / self._total)
            if self._color:
                bar = (
                    f"{_GREEN}{'=' * filled}{'>' if filled < _BAR_WIDTH else ''}"
                    f"{'-' * (_BAR_WIDTH - filled - (1 if filled < _BAR_WIDTH else 0))}{_RESET}"
                )
            else:
                bar = (
                    "=" * filled
                    + (">" if filled < _BAR_WIDTH else "")
                    + "-" * (_BAR_WIDTH - filled - (1 if filled < _BAR_WIDTH else 0))
                )
            parts.append(f"[{bar}]")
            if self._percent:
                parts.append(f"{done}%")
            else:
                parts.append(f"{done}/{self._total}")
        if self._bytes:
            parts.append(human_bytes(self._bytes))
        if elapsed > 0 and self._done:
            rate = self._bytes / elapsed if self._bytes else 0.0
            if rate > 0:
                parts.append(_human_rate(rate))
            if self._total > self._done:
                per_unit = elapsed / self._done
                parts.append(f"eta {_human_eta((self._total - self._done) * per_unit)}")
        return "  ".join(parts)

    def _erase_locked(self) -> None:
        if self._stream is not None and self._on_screen:
            self._stream.write("\r\x1b[2K")
            self._stream.flush()
            self._on_screen = False


#: Shared instance used by the engine and skills.
progress = Progress()

__all__ = ["Progress", "human_bytes", "progress"]
