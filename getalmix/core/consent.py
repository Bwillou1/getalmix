"""Versioned responsible-use consent for local getalmix interfaces.

Consent is stored locally as a small JSON record. It contains no source URLs,
media metadata, or personal information beyond a timestamp.
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path


TERMS_VERSION = "2"
_INTERFACES = {"cli", "ui"}
_TERMS_SCHEMA = "getalmix.consent.v1"
TERMS_PROMPT = (
    "getalmix is only for content you own or are authorized to access and reuse.\n"
    "You are responsible for copyright, source terms, privacy, and use of your cookies. "
    "Use only your own authorized sessions; cookie import does not bypass DRM or encryption. "
    "See DISCLAIMER.md and ETHICS.md."
)


class ConsentRequiredError(ValueError):
    """Raised when an assembly is attempted without explicit consent."""


def config_directory() -> Path:
    """Return the local configuration directory, honoring test overrides."""

    override = os.environ.get("GETALMIX_CONFIG_DIR")
    if override:
        return Path(override).expanduser()
    if os.name == "nt" and os.environ.get("APPDATA"):
        base = Path(os.environ["APPDATA"])
    else:
        base = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    return base / "getalmix"


def consent_path(interface: str, *, config_dir: str | os.PathLike[str] | None = None) -> Path:
    """Return the consent record path for a supported interface."""

    if interface not in _INTERFACES:
        raise ValueError(f"Unsupported consent interface: {interface}")
    base = Path(config_dir).expanduser() if config_dir is not None else config_directory()
    return base / f"{interface}-consent.json"


def has_consent(interface: str, *, config_dir: str | os.PathLike[str] | None = None) -> bool:
    """Return whether the current terms version was explicitly accepted."""

    path = consent_path(interface, config_dir=config_dir)
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError, TypeError):
        return False
    return (
        isinstance(data, dict)
        and data.get("schema") == _TERMS_SCHEMA
        and data.get("interface") == interface
        and data.get("terms_version") == TERMS_VERSION
        and data.get("accepted") is True
    )


def record_consent(interface: str, *, config_dir: str | os.PathLike[str] | None = None) -> Path:
    """Atomically record affirmative consent for the current terms version."""

    path = consent_path(interface, config_dir=config_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schema": _TERMS_SCHEMA,
        "interface": interface,
        "terms_version": TERMS_VERSION,
        "accepted": True,
        "accepted_at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
    }
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{path.name}.", dir=str(path.parent)
    )
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2, sort_keys=True)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()
    return path


def ensure_cli_consent(
    *,
    accept: bool = False,
    input_func=None,
    output_func=None,
    interactive: bool | None = None,
    config_dir: str | os.PathLike[str] | None = None,
) -> None:
    """Require explicit CLI consent before the first assembly.

    ``accept=True`` is the explicit non-interactive ``--accept-terms`` path.
    Interactive users must answer yes; declining never records consent.
    """

    if has_consent("cli", config_dir=config_dir):
        return
    output = output_func or print
    read_answer = input_func or input
    if accept:
        output(TERMS_PROMPT)
        record_consent("cli", config_dir=config_dir)
        return
    if interactive is None:
        interactive = sys.stdin.isatty()
    if not interactive:
        raise ConsentRequiredError(
            "Responsible-use terms must be accepted before the first assembly. "
            "Read DISCLAIMER.md and ETHICS.md, then use --accept-terms."
        )

    output(TERMS_PROMPT)
    try:
        answer = read_answer("Do you accept these responsible-use terms? [y/N] ")
    except EOFError as exc:
        raise ConsentRequiredError("Consent is required before assembly.") from exc
    if answer.strip().casefold() not in {"y", "yes"}:
        raise ConsentRequiredError("Consent is required before assembly.")
    record_consent("cli", config_dir=config_dir)
