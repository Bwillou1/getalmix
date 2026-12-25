"""Native IIIF Presentation API image-archive skill.

The skill understands Presentation API 3 canvases and the common Presentation
API 2 image shape.  It downloads only HTTP(S) image resources explicitly found
in the manifest, validates every URL, and writes a deterministic ZIP archive.
"""

from __future__ import annotations

import json
import os
import tempfile
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from getalmix.core.cookies import load_cookie_jar
from getalmix.core.guard import (
    GuardError,
    check_technical_content,
    validate_output_name,
    validate_timeout,
    validate_url,
)
from getalmix.core.http import fetch_text as _fetch_text, open_url as _open_url


SKILL = {
    "name": "iiif_archive",
    "description": "Download images from an authorized IIIF Presentation manifest.",
    "native": True,
}

_MAX_IMAGES = 5000
_MAX_IMAGE_BYTES = 100 * 1024 * 1024
_IMAGE_EXTENSIONS = {".gif", ".jpeg", ".jpg", ".png", ".tif", ".tiff", ".webp"}


@dataclass(frozen=True)
class IIIFImage:
    """One normalized image resource from a manifest canvas."""

    url: str
    canvas_id: str
    label: str
    index: int
    width: int | None = None
    height: int | None = None


def _is_manifest(document: Any) -> bool:
    if not isinstance(document, dict):
        return False
    if document.get("type") == "Manifest" or document.get("@type") == "sc:Manifest":
        return True
    context = document.get("@context", "")
    return isinstance(context, str) and "iiif.io/api/presentation" in context


def matches(url: str, content: str = "") -> bool:
    """Recognize IIIF manifests without claiming HLS or ordinary video URLs."""

    try:
        validate_url(url)
    except GuardError:
        return False
    if content:
        try:
            return _is_manifest(json.loads(content))
        except (TypeError, json.JSONDecodeError):
            return False
    try:
        path = urlsplit(url).path.lower()
    except ValueError:
        return False
    return (
        path.endswith((".json", ".manifest"))
        or path.endswith("/manifest")
        or "/iiif/" in path
    )


def _label(value: Any) -> str:
    if isinstance(value, str):
        return value
    if isinstance(value, dict):
        for language_values in value.values():
            if isinstance(language_values, str):
                return language_values
            if isinstance(language_values, list) and language_values:
                first = language_values[0]
                if isinstance(first, str):
                    return first
    return ""


def _integer(value: Any) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 0 else None


def _resource_url(resource: Any) -> str | None:
    if not isinstance(resource, dict):
        return None
    value = resource.get("id") or resource.get("url") or resource.get("@id")
    return value if isinstance(value, str) and value else None


def _append_image(
    images: list[IIIFImage],
    seen: set[tuple[str, str]],
    *,
    resource: Any,
    canvas_id: str,
    label: str,
    index: int,
    width: Any = None,
    height: Any = None,
) -> None:
    raw_url = _resource_url(resource)
    if raw_url is None:
        return
    url = validate_url(raw_url)
    key = (canvas_id, url)
    if key in seen:
        return
    resource_type = None
    if isinstance(resource, dict):
        resource_type = resource.get("type") or resource.get("@type")
    if resource_type not in {None, "Image", "image", "dctypes:Image"}:
        return
    seen.add(key)
    images.append(
        IIIFImage(
            url=url,
            canvas_id=canvas_id,
            label=label,
            index=index,
            width=_integer(width),
            height=_integer(height),
        )
    )


def parse_manifest(document: str | dict[str, Any], source_url: str) -> list[IIIFImage]:
    """Normalize IIIF v3 canvases, with a small v2 compatibility path."""

    if isinstance(document, str):
        try:
            document = json.loads(document)
        except json.JSONDecodeError as exc:
            raise GuardError("IIIF manifest is not valid JSON.") from exc
    if isinstance(document, dict):
        check_technical_content(json.dumps(document, ensure_ascii=False))
    if not _is_manifest(document):
        raise GuardError("The JSON document is not a IIIF Manifest.")
    validate_url(source_url)
    images: list[IIIFImage] = []
    seen: set[tuple[str, str]] = set()

    if document.get("type") == "Manifest":
        canvases = document.get("items")
        if not isinstance(canvases, list) or not canvases:
            raise GuardError("IIIF Manifest must contain at least one Canvas.")
        for canvas_index, canvas in enumerate(canvases, start=1):
            if not isinstance(canvas, dict):
                raise GuardError("IIIF Canvas must be a JSON object.")
            canvas_id = str(canvas.get("id") or f"canvas-{canvas_index}")
            label = _label(canvas.get("label"))
            pages = canvas.get("items") or []
            if not isinstance(pages, list):
                raise GuardError("IIIF Canvas items must be an array.")
            for page in pages:
                if not isinstance(page, dict) or not isinstance(page.get("items"), list):
                    continue
                for annotation in page["items"]:
                    if not isinstance(annotation, dict):
                        continue
                    motivation = annotation.get("motivation")
                    motivations = motivation if isinstance(motivation, list) else [motivation]
                    if "painting" not in motivations and None not in motivations:
                        continue
                    bodies = annotation.get("body") or []
                    if isinstance(bodies, dict):
                        bodies = [bodies]
                    if not isinstance(bodies, list):
                        continue
                    for body in bodies:
                        _append_image(
                            images,
                            seen,
                            resource=body,
                            canvas_id=canvas_id,
                            label=label,
                            index=canvas_index,
                            width=body.get("width") if isinstance(body, dict) else None,
                            height=body.get("height") if isinstance(body, dict) else None,
                        )
    else:
        # Presentation API 2 used sequences/canvases/images/resource.
        sequences = document.get("sequences") or []
        if not isinstance(sequences, list):
            raise GuardError("IIIF sequences must be an array.")
        canvas_index = 0
        for sequence in sequences:
            if not isinstance(sequence, dict) or not isinstance(sequence.get("canvases"), list):
                continue
            for canvas in sequence["canvases"]:
                canvas_index += 1
                if not isinstance(canvas, dict):
                    continue
                canvas_id = str(canvas.get("@id") or canvas.get("id") or f"canvas-{canvas_index}")
                label = _label(canvas.get("label"))
                for annotation in canvas.get("images") or []:
                    if not isinstance(annotation, dict):
                        continue
                    _append_image(
                        images,
                        seen,
                        resource=annotation.get("resource"),
                        canvas_id=canvas_id,
                        label=label,
                        index=canvas_index,
                        width=annotation.get("width"),
                        height=annotation.get("height"),
                    )
    if not images:
        raise GuardError("IIIF Manifest contains no downloadable painting images.")
    if len(images) > _MAX_IMAGES:
        raise GuardError(f"IIIF Manifest exceeds the {_MAX_IMAGES}-image limit.")
    return images


def _extension(url: str) -> str:
    suffix = Path(urlsplit(url).path).suffix.lower()
    return suffix if suffix in _IMAGE_EXTENSIONS else ".img"


def _download_image(
    image: IIIFImage,
    destination: Path,
    *,
    timeout: float,
    cookie_jar: Any,
) -> None:
    with _open_url(image.url, timeout, cookie_jar=cookie_jar) as response:
        total = 0
        with destination.open("wb") as handle:
            while True:
                chunk = response.read(1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > _MAX_IMAGE_BYTES:
                    raise GuardError(f"IIIF image exceeds the {_MAX_IMAGE_BYTES}-byte limit.")
                handle.write(chunk)
    if total == 0:
        raise GuardError("IIIF image response is empty.")


def _zip_info(name: str) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
    info.compress_type = zipfile.ZIP_DEFLATED
    info.external_attr = 0o600 << 16
    return info


def assemble(
    url: str,
    *,
    output_dir: str | os.PathLike[str] = ".",
    output_name: str | None = None,
    timeout: float = 30.0,
    overwrite: bool = False,
    cookie_file: str | os.PathLike[str] | None = None,
    **_: Any,
) -> dict[str, Any]:
    """Download a IIIF manifest into a deterministic, verified ZIP archive."""

    url = validate_url(url)
    timeout = validate_timeout(timeout)
    cookie_jar = load_cookie_jar(cookie_file) if cookie_file is not None else None
    output_root = Path(output_dir).expanduser().resolve()
    output_root.mkdir(parents=True, exist_ok=True)
    filename = validate_output_name(output_name, ".zip")
    if Path(filename).suffix.lower() != ".zip":
        raise ValueError("IIIF archive output must use the .zip extension.")
    destination = (output_root / filename).resolve()
    if destination.exists() and not overwrite:
        raise FileExistsError(f"File already exists: {destination}")

    manifest_text = _fetch_text(
        url, timeout, cookie_jar=cookie_jar, label="IIIF manifest"
    )
    images = parse_manifest(manifest_text, url)
    with tempfile.TemporaryDirectory(prefix=".getalmix-iiif-", dir=str(output_root)) as temporary_dir:
        temporary_root = Path(temporary_dir)
        image_dir = temporary_root / "images"
        image_dir.mkdir()
        downloaded: list[tuple[IIIFImage, Path]] = []
        for image in images:
            # Sequential names are unique even when canvases share an index
            # or resource extension; canvas metadata remains in the JSON index.
            path = image_dir / f"image-{len(downloaded) + 1:04d}{_extension(image.url)}"
            _download_image(image, path, timeout=timeout, cookie_jar=cookie_jar)
            downloaded.append((image, path))

        descriptor, archive_name = tempfile.mkstemp(
            prefix=".getalmix-iiif-", suffix=".zip", dir=str(output_root)
        )
        os.close(descriptor)
        archive_path = Path(archive_name)
        try:
            with zipfile.ZipFile(archive_path, "w") as archive:
                for image, path in downloaded:
                    archive.writestr(_zip_info(f"images/{path.name}"), path.read_bytes())
                normalized = {
                    "schema": "getalmix.iiif.v1",
                    "source": url,
                    "images": [
                        {
                            "index": image.index,
                            "canvas": image.canvas_id,
                            "label": image.label,
                            "url": image.url,
                            "width": image.width,
                            "height": image.height,
                            "file": f"images/{path.name}",
                        }
                        for image, path in downloaded
                    ],
                }
                archive.writestr(
                    _zip_info("iiif-manifest.json"),
                    (json.dumps(normalized, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8"),
                )
            if destination.exists() and not overwrite:
                raise FileExistsError(f"File already exists: {destination}")
            os.replace(archive_path, destination)
        finally:
            if archive_path.exists():
                archive_path.unlink()

    return {
        "output": str(destination),
        "sources": [url] + [image.url for image in images],
        "tracks": [
            {
                "type": "image",
                "index": image.index,
                "uri": image.url,
                "width": image.width,
                "height": image.height,
            }
            for image in images
        ],
        "metadata": {"images": len(images), "format": "iiif-presentation"},
    }
