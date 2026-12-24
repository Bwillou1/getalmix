"""SHA-256 hashing and lightweight integrity receipts."""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable, Mapping

from getalmix import __version__


_CHUNK_SIZE = 1024 * 1024


def sha256_file(path: str | os.PathLike[str], chunk_size: int = _CHUNK_SIZE) -> str:
    """Compute the SHA-256 digest of a file without loading it all in RAM."""

    if chunk_size <= 0:
        raise ValueError("chunk_size must be strictly positive.")
    digest = hashlib.sha256()
    with Path(path).open("rb") as handle:
        while True:
            chunk = handle.read(chunk_size)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def sha256_bytes(content: bytes) -> str:
    """Compute a SHA-256 digest for in-memory test fixtures and small data."""

    return hashlib.sha256(content).hexdigest()


def normalize_sha256(expected: str) -> str:
    """Validate and normalize a hexadecimal SHA-256 digest."""

    if not isinstance(expected, str) or not re_full_hex(expected):
        raise ValueError("Expected digest must be a hexadecimal SHA-256 value.")
    return expected.lower()


def verify_digest(actual: str, expected: str) -> bool:
    """Compare an already computed digest with an expected digest."""

    return hmac.compare_digest(actual, normalize_sha256(expected))


def verify_file(path: str | os.PathLike[str], expected: str) -> bool:
    """Compare a file digest with an expected hexadecimal digest."""

    return verify_digest(sha256_file(path), expected)


def re_full_hex(value: str) -> bool:
    """Small local helper kept private to avoid another public dependency."""

    return len(value) == 64 and all(char in "0123456789abcdefABCDEF" for char in value)


def receipt_path_for(output: str | os.PathLike[str]) -> Path:
    """Return the sidecar receipt path associated with an output file."""

    output = Path(output)
    return output.with_name(output.name + ".getalmix.json")


def build_receipt(
    output: str | os.PathLike[str],
    *,
    sources: Iterable[str] = (),
    tracks: Iterable[Mapping[str, Any]] = (),
    metadata: Mapping[str, Any] | None = None,
) -> dict[str, Any]:
    """Build a JSON-serializable receipt for an assembled output file."""

    output = Path(output)
    if not output.is_file():
        raise FileNotFoundError(f"Output file not found: {output}")
    receipt: dict[str, Any] = {
        "schema": "getalmix.receipt.v1",
        "file": output.name,
        "path": str(output),
        "sha256": sha256_file(output),
        "size_bytes": output.stat().st_size,
        "sources": [str(source) for source in sources],
        "tracks": [dict(track) for track in tracks],
        "created_at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
        "generator": {"name": "getalmix", "version": __version__},
    }
    if metadata:
        receipt["metadata"] = dict(metadata)
    return receipt


def _json_default(value: Any) -> Any:
    if isinstance(value, Path):
        return str(value)
    if isinstance(value, datetime):
        return value.isoformat()
    raise TypeError(f"Type is not JSON serializable in receipt: {type(value).__name__}")


def write_receipt(
    receipt: Mapping[str, Any], destination: str | os.PathLike[str] | None = None
) -> Path:
    """Atomically write a receipt as UTF-8 JSON and return its path."""

    if destination is None:
        try:
            destination = receipt_path_for(receipt["path"])  # type: ignore[index]
        except KeyError as exc:
            raise ValueError("A receipt destination is required when 'path' is missing.") from exc
    destination = Path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(
        dict(receipt), ensure_ascii=False, indent=2, sort_keys=True, default=_json_default
    ) + "\n"
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", dir=str(destination.parent)
    )
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, destination)
    finally:
        if temporary.exists():
            temporary.unlink()
    return destination
