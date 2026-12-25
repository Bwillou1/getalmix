"""Command-line interface for getalmix."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import Sequence

from getalmix import __version__
from getalmix.core.consent import ensure_cli_consent
from getalmix.core.engine import assemble
from getalmix.core.enhancer import enhance_video
from getalmix.core.guard import GuardError
from getalmix.core.registry import SkillNotFoundError, get_registry
from getalmix.core.verifier import receipt_path_for, sha256_file, verify_digest


def _assemble_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="getalmix",
        description="Assemble open streams and archives locally with a SHA-256 receipt.",
    )
    parser.add_argument("url", help="HTTP(S) URL of the stream or playlist")
    parser.add_argument("-o", "--output-dir", default=".", help="Output directory (default: .)")
    parser.add_argument("-n", "--output-name", help="Output filename")
    parser.add_argument("-s", "--skill", help="Explicit skill name")
    parser.add_argument("--language", help="HLS audio track language (e.g. fr)")
    parser.add_argument("--variant", help="HLS variant: index, URI, or BANDWIDTH")
    parser.add_argument("--tool", choices=("ffmpeg", "yt-dlp", "streamlink"), help="External tool to use")
    parser.add_argument(
        "--cookies",
        "--cookie-file",
        dest="cookie_file",
        metavar="FILE",
        help="Netscape cookie file for an authorized authenticated download",
    )
    parser.add_argument("--timeout", type=float, default=30.0, help="Timeout in seconds (default: 30)")
    parser.add_argument("--overwrite", action="store_true", help="Replace an existing output")
    parser.add_argument("--no-receipt", action="store_true", help="Do not write the JSON receipt")
    parser.add_argument(
        "--accept-terms",
        action="store_true",
        help="Accept and save the responsible-use terms before assembly",
    )
    parser.add_argument("--json", action="store_true", dest="json_output", help="Output the result as JSON")
    return parser


def _ui_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="getalmix ui", description="Start the local web interface.")
    parser.add_argument("--host", default="127.0.0.1", help="Loopback address (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8080, help="Local port (default: 8080)")
    return parser


def _print_skills(as_json: bool = False) -> int:
    skills = [
        {
            "name": skill.name,
            "native": skill.native,
            "description": skill.description,
        }
        for skill in get_registry().list()
    ]
    if as_json:
        print(json.dumps(skills, ensure_ascii=False, indent=2))
    else:
        for skill in skills:
            kind = "native" if skill["native"] else "external"
            print(f"{skill['name']} [{kind}] - {skill['description']}")
    return 0


def _verify(arguments: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(prog="getalmix verify")
    parser.add_argument("file", help="File to verify")
    parser.add_argument("expected", nargs="?", help="Expected SHA-256 digest")
    parser.add_argument("--json", action="store_true", dest="json_output")
    args = parser.parse_args(list(arguments))
    path = Path(args.file)
    expected = args.expected
    if expected is None:
        sidecar = receipt_path_for(path)
        if not sidecar.is_file():
            raise ValueError(
                f"No digest provided and no receipt found next to the file: {sidecar}"
            )
        try:
            receipt = json.loads(sidecar.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise ValueError(f"Unreadable JSON receipt: {sidecar}") from exc
        if not isinstance(receipt, dict) or not isinstance(receipt.get("sha256"), str):
            raise ValueError(f"Invalid JSON receipt (missing 'sha256' field): {sidecar}")
        expected = receipt["sha256"]

    # Hash once so verification and reporting cannot disagree or do duplicate I/O.
    actual = sha256_file(path)
    valid = verify_digest(actual, expected)
    result = {"file": str(path), "sha256": actual, "valid": valid}
    if args.json_output:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(f"{'OK' if valid else 'FAILED'} : {path}")
        print(actual)
    return 0 if valid else 1


def _read_json_consent(prompt: str) -> str:
    """Read an interactive answer without polluting JSON on stdout."""

    print(prompt, end="", file=sys.stderr, flush=True)
    answer = sys.stdin.readline()
    if answer == "":
        raise EOFError
    return answer.rstrip("\r\n")


def _write_json_consent(text: str) -> None:
    print(text, file=sys.stderr)


def _enhance(arguments: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="getalmix enhance",
        description="Enhance a local video (Apple Metal GPU + VideoToolbox or FFmpeg fallback).",
    )
    parser.add_argument("input", help="Input video file")
    parser.add_argument("-o", "--output", help="Output path (default: <input>_enhanced.mp4/.mov)")
    parser.add_argument("--res", choices=("1080p", "4k", "native"), default="1080p")
    parser.add_argument("--codec", choices=("h264", "hevc", "prores"), default="hevc")
    parser.add_argument("--sharpness", type=float, default=0.65, help="CAS sharpness (default: 0.65)")
    parser.add_argument("--backend", choices=("auto", "metal", "ffmpeg"), default="auto")
    parser.add_argument("--overwrite", action="store_true", help="Replace an existing output")
    parser.add_argument("--receipt", action="store_true", help="Write a SHA-256 JSON receipt")
    parser.add_argument("--json", action="store_true", dest="json_output", help="Output result as JSON")
    args = parser.parse_args(list(arguments))
    result = enhance_video(
        args.input,
        args.output,
        res=args.res,
        codec=args.codec,
        sharpness=args.sharpness,
        backend=args.backend,
        receipt=args.receipt,
        overwrite=args.overwrite,
    )
    if args.json_output:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(f"Output: {result['output']} ({result['backend']})")
        if result.get("sha256"):
            print(f"SHA-256: {result['sha256']}")
        if result.get("receipt"):
            print(f"Receipt: {result['receipt']}")
    return 0


def _assemble(arguments: Sequence[str]) -> int:
    args = _assemble_parser().parse_args(list(arguments))
    consent_options = {}
    if args.json_output:
        consent_options = {
            "input_func": _read_json_consent,
            "output_func": _write_json_consent,
        }
    ensure_cli_consent(accept=args.accept_terms, **consent_options)
    result = assemble(
        args.url,
        output_dir=args.output_dir,
        output_name=args.output_name,
        skill=args.skill,
        language=args.language,
        variant=args.variant,
        timeout=args.timeout,
        overwrite=args.overwrite,
        tool=args.tool,
        receipt=not args.no_receipt,
        cookie_file=args.cookie_file,
    )
    if args.json_output:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(f"Output: {result['output']}")
        if result.get("sha256"):
            print(f"SHA-256: {result['sha256']}")
        if result.get("receipt"):
            print(f"Receipt: {result['receipt']}")
    return 0


def main(argv: Sequence[str] | None = None) -> int:
    arguments = list(sys.argv[1:] if argv is None else argv)
    if not arguments:
        _assemble_parser().print_help()
        return 2

    try:
        command = arguments[0]
        if command in {"-h", "--help", "help"}:
            _assemble_parser().print_help()
            return 0
        if command in {"-V", "--version"}:
            print(__version__)
            return 0
        if command in {"skills", "list-skills"}:
            return _print_skills(as_json="--json" in arguments[1:])
        if command == "verify":
            return _verify(arguments[1:])
        if command == "enhance":
            return _enhance(arguments[1:])
        if command in {"ui", "serve"}:
            args = _ui_parser().parse_args(arguments[1:])
            try:
                from getalmix.ui.server import serve

                serve(host=args.host, port=args.port)
            except KeyboardInterrupt:
                return 0
            return 0
        if command == "assemble":
            arguments = arguments[1:]
        return _assemble(arguments)
    except (
        GuardError,
        SkillNotFoundError,
        RuntimeError,
        ValueError,
        OSError,
        KeyError,
        TypeError,
        subprocess.CalledProcessError,
    ) as exc:
        # Expected user/input/tool failures are concise CLI errors, not tracebacks.
        print(f"getalmix: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
