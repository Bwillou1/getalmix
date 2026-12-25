"""Validated options shared by the native assembly pipeline.

The pipeline deliberately keeps option parsing separate from network and
subprocess code.  This makes invalid values fail before a download starts and
keeps command construction deterministic.
"""

from __future__ import annotations

import math
import re
from dataclasses import dataclass


_NUMBER = re.compile(r"^(?:\d+(?:\.\d*)?|\.\d+)$")
_QUALITY = re.compile(r"^(\d{3,4})p?$")


@dataclass(frozen=True)
class Cut:
    """A half-open time interval, expressed in seconds."""

    start: float
    end: float

    def __post_init__(self) -> None:
        if not math.isfinite(self.start) or not math.isfinite(self.end):
            raise ValueError("Cut times must be finite.")
        if self.start < 0 or self.end <= self.start:
            raise ValueError("Cut must have a non-negative start and an end after the start.")

    @property
    def duration(self) -> float:
        return self.end - self.start


def _seconds(value: str) -> float:
    """Parse seconds, MM:SS, or HH:MM:SS without accepting NaN/infinity."""

    value = value.strip()
    if not value:
        raise ValueError("Cut times cannot be empty.")
    if _NUMBER.fullmatch(value):
        result = float(value)
    else:
        parts = value.split(":")
        if len(parts) not in {2, 3} or not all(parts):
            raise ValueError("Cut times must be seconds, MM:SS, or HH:MM:SS.")
        if len(parts) == 2:
            hours = 0
            minutes_text, seconds_text = parts
        else:
            hours_text, minutes_text, seconds_text = parts
            if not hours_text.isdigit():
                raise ValueError("Invalid hours in cut time.")
            hours = int(hours_text)
        if not minutes_text.isdigit() or not _NUMBER.fullmatch(seconds_text):
            raise ValueError("Invalid minutes or seconds in cut time.")
        minutes = int(minutes_text)
        seconds = float(seconds_text)
        if minutes >= 60 or seconds >= 60:
            # MM:SS allows minutes greater than 59, but the final seconds
            # component must always be below 60.  HH:MM:SS has the same rule
            # for its minutes component.
            if len(parts) == 3 or seconds >= 60:
                raise ValueError("Cut minutes and seconds must be below 60.")
        result = hours * 3600 + minutes * 60 + seconds
    if not math.isfinite(result) or result < 0:
        raise ValueError("Cut times must be finite and non-negative.")
    return result


def parse_cut(value: str | None) -> Cut | None:
    """Return a validated ``DEBUT-FIN`` interval."""

    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError("Cut must be a DEBUT-FIN string.")
    parts = value.split("-")
    if len(parts) != 2:
        raise ValueError("Cut must use the DEBUT-FIN form.")
    start = _seconds(parts[0])
    end = _seconds(parts[1])
    return Cut(start=start, end=end)


def normalize_quality(value: str | None) -> str | None:
    """Normalize ``best``, ``worst``, or a vertical resolution such as 720p."""

    if value is None:
        return None
    if not isinstance(value, str) or not value.strip():
        raise ValueError("Quality must be best, worst, or a resolution such as 720p.")
    quality = value.strip().lower()
    if quality in {"best", "worst"}:
        return quality
    match = _QUALITY.fullmatch(quality)
    if not match:
        raise ValueError("Quality must be best, worst, or a resolution such as 720p.")
    height = int(match.group(1))
    if not 16 <= height <= 4320:
        raise ValueError("Quality resolution is outside the supported range.")
    return f"{height}p"


def quality_height(value: str | None) -> int | None:
    """Return the requested height, or None for best/worst/unspecified."""

    quality = normalize_quality(value)
    if quality is None or quality in {"best", "worst"}:
        return None
    return int(quality[:-1])


def seconds_argument(value: float) -> str:
    """Format a time for FFmpeg with stable, non-scientific notation."""

    if not math.isfinite(value) or value < 0:
        raise ValueError("FFmpeg times must be finite and non-negative.")
    return f"{value:.6f}".rstrip("0").rstrip(".") or "0"
