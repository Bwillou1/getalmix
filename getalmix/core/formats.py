"""Load the output-format catalog from ``FORMATS.txt``."""

from __future__ import annotations

import configparser
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping


_NAME = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
_EXTENSION = re.compile(r"^\.[a-z0-9][a-z0-9+_-]*$")
_CODEC = re.compile(r"^[A-Za-z0-9_+][A-Za-z0-9_+.-]*$")


@dataclass(frozen=True)
class FormatSpec:
    """A container and the codecs used for remux or re-encoding."""

    name: str
    extension: str
    description: str = ""
    remux: bool = True
    video_codec: str = "copy"
    audio_codec: str = "copy"
    reencode_video: str = "libx264"
    reencode_audio: str = "aac"


def default_formats_path() -> Path:
    """Find the catalog in a source checkout or an installed data directory."""

    candidates = [
        Path(__file__).resolve().parent.parent / "FORMATS.txt",
        Path.cwd() / "FORMATS.txt",
        Path(sys.prefix) / "share" / "getalmix" / "FORMATS.txt",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    return candidates[0]


def _codec(parser: configparser.ConfigParser, section: str, key: str, default: str) -> str:
    value = parser.get(section, key, fallback=default).strip()
    if not value or not _CODEC.fullmatch(value):
        raise ValueError(f"Invalid {key} for format {section!r}.")
    return value


def load_formats(path: str | Path | None = None) -> dict[str, FormatSpec]:
    """Read and validate the INI-style format catalog.

    Each section is a format name.  The file is data, not executable Python;
    unknown keys are ignored so older catalogs remain forward compatible.
    """

    catalog = Path(path).expanduser() if path is not None else default_formats_path()
    parser = configparser.ConfigParser(interpolation=None)
    parser.optionxform = str.lower
    try:
        with catalog.open("r", encoding="utf-8") as handle:
            parser.read_file(handle)
    except (OSError, UnicodeError, configparser.Error) as exc:
        raise ValueError(f"Unable to read formats catalog {catalog}: {exc}") from exc
    if not parser.sections():
        raise ValueError(f"Formats catalog {catalog} contains no formats.")

    result: dict[str, FormatSpec] = {}
    for raw_name in parser.sections():
        name = raw_name.strip().lower()
        if not _NAME.fullmatch(name) or name in result:
            raise ValueError(f"Invalid or duplicate format name: {raw_name!r}.")
        extension = parser.get(raw_name, "extension", fallback="").strip().lower()
        if not _EXTENSION.fullmatch(extension):
            raise ValueError(f"Format {name!r} needs a safe extension such as .mp4.")
        try:
            remux = parser.getboolean(raw_name, "remux", fallback=True)
        except ValueError as exc:
            raise ValueError(f"Invalid remux value for format {name!r}.") from exc
        result[name] = FormatSpec(
            name=name,
            extension=extension,
            description=parser.get(raw_name, "description", fallback=name).strip(),
            remux=remux,
            video_codec=_codec(parser, raw_name, "video_codec", "copy"),
            audio_codec=_codec(parser, raw_name, "audio_codec", "copy"),
            reencode_video=_codec(parser, raw_name, "reencode_video", "libx264"),
            reencode_audio=_codec(parser, raw_name, "reencode_audio", "aac"),
        )
    return result


def get_format(name: str, formats: Mapping[str, FormatSpec] | None = None) -> FormatSpec:
    """Return a named format or raise a concise user-facing error."""

    if not isinstance(name, str) or not name.strip():
        raise ValueError("Format name cannot be empty.")
    normalized = name.strip().lower()
    catalog = dict(formats) if formats is not None else load_formats()
    try:
        return catalog[normalized]
    except KeyError as exc:
        available = ", ".join(sorted(catalog))
        raise ValueError(f"Unsupported format {name!r}. Choose from: {available}.") from exc


def format_for_extension(extension: str, formats: Mapping[str, FormatSpec]) -> FormatSpec | None:
    """Find a catalog entry by filename extension."""

    normalized = extension.lower()
    if not normalized.startswith("."):
        normalized = "." + normalized
    return next((item for item in formats.values() if item.extension == normalized), None)
