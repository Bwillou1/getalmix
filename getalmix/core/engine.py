"""High-level assembly orchestration shared by the CLI and local UI."""

from __future__ import annotations

import inspect
import os
import shutil
import tempfile
from pathlib import Path
from typing import Any

from getalmix.core.ffmpeg import remux
from getalmix.core.formats import FormatSpec, format_for_extension, get_format, load_formats
from getalmix.core.guard import validate_output_name, validate_timeout, validate_url
from getalmix.core.pipeline import normalize_quality, parse_cut
from getalmix.core.progress import progress
from getalmix.core.registry import get_registry
from getalmix.core.verifier import build_receipt, sha256_file, write_receipt

_MAX_WORKERS = 32


def _resolve_auto_format(
    skill_name: str, output_name: str | None
) -> tuple[FormatSpec | None, list[str]]:
    """Choose the magic default container for ``--format auto``.

    An explicit output extension wins, IIIF archives stay archives, MP4 is
    the universal default when FFmpeg is available, and without FFmpeg the
    native output is kept with a clear warning instead of failing.
    """

    if skill_name == "iiif_archive":
        return None, []
    formats = load_formats()
    tools_ready = bool(shutil.which("ffmpeg") and shutil.which("ffprobe"))
    warning = [
        "FFmpeg not found — keeping the native output. "
        "Install FFmpeg for automatic validation and universal MP4 playback."
    ]
    suffix = Path(output_name).suffix if output_name else ""
    if suffix:
        spec = format_for_extension(suffix, formats)
        # An unknown explicit extension belongs to the user: stay native
        # rather than renaming their file or raising a mismatch error.
        if spec is None:
            return None, []
        # The requested container still needs an FFmpeg pass; without the
        # tools the native bytes are the honest best effort.
        return (spec, []) if tools_ready else (None, list(warning))
    if tools_ready:
        return get_format("mp4", formats), []
    return None, warning


def _invoke_skill(skill: Any, url: str, options: dict[str, Any]) -> dict[str, Any]:
    """Call a skill while keeping optional arguments backward compatible."""

    function = skill.module.assemble
    try:
        signature = inspect.signature(function)
    except (TypeError, ValueError):  # pragma: no cover - unusual callables
        signature = None
    if signature is not None and not any(
        parameter.kind == inspect.Parameter.VAR_KEYWORD
        for parameter in signature.parameters.values()
    ):
        if options.get("cookie_file") is not None and "cookie_file" not in signature.parameters:
            raise ValueError(f"Skill {skill.name} does not support cookie import.")
        if options.get("quality") is not None and "quality" not in signature.parameters:
            raise ValueError(f"Skill {skill.name} does not support quality selection.")
        options = {key: value for key, value in options.items() if key in signature.parameters}
    result = function(url, **options)
    if not isinstance(result, dict):
        raise TypeError(f"Skill {skill.name} must return a dictionary.")
    return result


def _check_format_filename(output_name: str | None, spec: FormatSpec) -> None:
    if output_name is None:
        return
    if not isinstance(output_name, str):
        raise ValueError("Output name must be a string or null.")
    suffix = Path(output_name).suffix
    if suffix and suffix.lower() != spec.extension:
        raise ValueError(
            f"Output filename extension {suffix!r} does not match --format {spec.name!r}."
        )


def _final_name(raw_output: Path, output_name: str | None, spec: FormatSpec) -> str:
    if output_name is None:
        return validate_output_name(raw_output.stem or "getalmix-output", spec.extension)
    return validate_output_name(output_name, spec.extension)


def _cut_target_spec(
    raw_output: Path,
    output_name: str | None,
    formats: dict[str, FormatSpec],
) -> FormatSpec:
    """Choose the container for a cut when --format was not supplied."""

    extension = Path(output_name).suffix if output_name and Path(output_name).suffix else raw_output.suffix
    spec = format_for_extension(extension, formats)
    if spec is None:
        raise ValueError("Use --format with a catalog format when cutting this output type.")
    return spec


def assemble(
    url: str,
    *,
    output_dir: str | os.PathLike[str] = ".",
    output_name: str | None = None,
    skill: str | None = None,
    language: str | None = None,
    lang: str | None = None,
    variant: str | None = None,
    quality: str | None = None,
    timeout: float = 30.0,
    overwrite: bool = False,
    tool: str | None = None,
    receipt: bool = True,
    cookie_file: str | os.PathLike[str] | None = None,
    format: str | None = None,
    cut: str | None = None,
    workers: int = 8,
) -> dict[str, Any]:
    """Analyze, assemble, optionally remux, validate, and verify a result.

    ``format`` accepts a catalog name, ``native``/``none`` to keep the raw
    skill output, or ``auto`` (the magic default used by the CLI): a
    recognized output extension wins, otherwise MP4 is chosen when FFmpeg is
    available.  ``cut`` uses the native FFmpeg pipeline.  Quality is a
    source-selection option for HLS and yt-dlp; it is not silently ignored by
    a skill that cannot implement it.  Cookie import remains an explicit
    local Netscape file, never an automatic browser-profile read.
    """

    url = validate_url(url)
    timeout = validate_timeout(timeout)
    if lang is not None:
        if language is not None and language != lang:
            raise ValueError("Use either --language or --lang, not both with different values.")
        language = lang
    quality = normalize_quality(quality)
    if variant is not None and quality is not None:
        raise ValueError("Choose either --variant or --quality, not both.")
    cut_interval = parse_cut(cut)
    if not isinstance(workers, int) or isinstance(workers, bool) or not 1 <= workers <= _MAX_WORKERS:
        raise ValueError(f"workers must be an integer between 1 and {_MAX_WORKERS}.")

    if format is not None and not isinstance(format, str):
        raise ValueError("Format must be a string or null.")
    normalized_format = (
        format.strip().lower() if isinstance(format, str) and format.strip() else None
    )
    if normalized_format in {"native", "none"}:
        normalized_format = None
    auto_format = normalized_format == "auto"
    formats: dict[str, FormatSpec] | None = None
    format_spec: FormatSpec | None = None
    if normalized_format is not None and not auto_format:
        formats = load_formats()
        format_spec = get_format(normalized_format, formats)
        _check_format_filename(output_name, format_spec)

    registry = get_registry()
    selected = registry.get(skill) if skill else registry.detect(url)
    if selected.name == "iiif_archive" and (
        format_spec is not None or cut_interval is not None or quality is not None
    ):
        raise ValueError("IIIF image archives do not support media format, cut, or quality options.")

    warnings: list[str] = []
    if auto_format and format_spec is None:
        format_spec, auto_warnings = _resolve_auto_format(selected.name, output_name)
        warnings.extend(auto_warnings)
        if format_spec is not None and formats is None:
            formats = load_formats()
    if format_spec is not None:
        _check_format_filename(output_name, format_spec)

    options = {
        "output_dir": output_dir,
        "output_name": output_name,
        "language": language,
        "variant": variant,
        "quality": quality,
        "timeout": timeout,
        "overwrite": overwrite,
        "tool": tool,
        "cookie_file": cookie_file,
        "workers": workers,
    }
    postprocess = format_spec is not None or cut_interval is not None
    validation: dict[str, Any] | None = None

    if postprocess:
        # Skills write into an isolated directory.  The user-visible output is
        # created only after FFmpeg and ffprobe both succeed.
        output_root = Path(output_dir).expanduser().resolve()
        output_root.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(
            prefix=".getalmix-pipeline-", dir=str(output_root)
        ) as temporary_directory:
            options["output_dir"] = temporary_directory
            progress.phase("Downloading")
            result = _invoke_skill(selected, url, options)
            if "output" not in result:
                raise RuntimeError(f"Skill {selected.name} did not specify an output file.")
            raw_output = Path(result["output"])
            if not raw_output.is_absolute():
                raw_output = Path(temporary_directory) / raw_output
            raw_output = raw_output.resolve()
            if not raw_output.is_file():
                raise RuntimeError(f"Output file does not exist: {raw_output}")
            target_spec = format_spec or _cut_target_spec(raw_output, output_name, formats or {})
            final_name = _final_name(raw_output, output_name, target_spec)
            destination = (output_root / final_name).resolve()
            if destination.exists() and not overwrite:
                raise FileExistsError(f"File already exists: {destination}")
            progress.phase("Remuxing with FFmpeg")
            converted = remux(
                raw_output,
                destination,
                target_spec,
                cut=cut_interval,
                overwrite=overwrite,
                timeout=timeout,
            )
            result["output"] = converted["output"]
            validation = converted["validation"]
            result.pop("receipt", None)
            result.pop("sha256", None)
    else:
        progress.phase("Downloading")
        result = _invoke_skill(selected, url, options)

    if "output" not in result:
        raise RuntimeError(f"Skill {selected.name} did not specify an output file.")
    output = Path(result["output"])
    if not output.is_absolute():
        output = Path.cwd() / output
    output = output.resolve()
    if not output.is_file():
        raise RuntimeError(f"Output file does not exist: {output}")
    result["output"] = str(output)
    result["skill"] = selected.name
    sources = result.get("sources", [url])
    if isinstance(sources, (str, os.PathLike)):
        sources = [sources]
    result["sources"] = [str(source) for source in sources]
    result["tracks"] = list(result.get("tracks") or [])
    metadata = dict(result.get("metadata") or {})
    metadata["skill"] = selected.name
    if quality is not None:
        metadata["quality"] = quality
    if validation is not None:
        metadata["validation"] = validation
        result["validation"] = validation
    if format_spec is not None or cut_interval is not None:
        metadata["pipeline"] = {
            "format": format_spec.name if format_spec is not None else output.suffix.lstrip("."),
            "cut": (
                {"start": cut_interval.start, "end": cut_interval.end}
                if cut_interval is not None
                else None
            ),
        }
    result["metadata"] = metadata
    progress.phase("Hashing SHA-256")
    if receipt:
        receipt_data = build_receipt(
            output, sources=result["sources"], tracks=result["tracks"], metadata=metadata
        )
        receipt_path = write_receipt(receipt_data)
        result["receipt"] = str(receipt_path)
        result["sha256"] = receipt_data["sha256"]
    else:
        result["sha256"] = sha256_file(output)
    if warnings:
        result["warnings"] = warnings
    return result
