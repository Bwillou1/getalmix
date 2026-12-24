"""High-level assembly orchestration shared by the CLI and local UI."""

from __future__ import annotations

import inspect
import os
from pathlib import Path
from typing import Any

from getalmix.core.guard import validate_timeout, validate_url
from getalmix.core.registry import get_registry
from getalmix.core.verifier import build_receipt, sha256_file, write_receipt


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
        options = {key: value for key, value in options.items() if key in signature.parameters}
    result = function(url, **options)
    if not isinstance(result, dict):
        raise TypeError(f"Skill {skill.name} must return a dictionary.")
    return result


def assemble(
    url: str,
    *,
    output_dir: str | os.PathLike[str] = ".",
    output_name: str | None = None,
    skill: str | None = None,
    language: str | None = None,
    variant: str | None = None,
    timeout: float = 30.0,
    overwrite: bool = False,
    tool: str | None = None,
    receipt: bool = True,
    cookie_file: str | os.PathLike[str] | None = None,
) -> dict[str, Any]:
    """Assemble a URL, verify the result and optionally write its receipt."""

    url = validate_url(url)
    timeout = validate_timeout(timeout)
    registry = get_registry()
    selected = registry.get(skill) if skill else registry.detect(url)
    options = {
        "output_dir": output_dir,
        "output_name": output_name,
        "language": language,
        "variant": variant,
        "timeout": timeout,
        "overwrite": overwrite,
        "tool": tool,
        "cookie_file": cookie_file,
    }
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
    if receipt:
        receipt_data = build_receipt(
            output, sources=result["sources"], tracks=result["tracks"], metadata=metadata
        )
        receipt_path = write_receipt(receipt_data)
        result["receipt"] = str(receipt_path)
        result["sha256"] = receipt_data["sha256"]
    else:
        result["sha256"] = sha256_file(output)
    return result
