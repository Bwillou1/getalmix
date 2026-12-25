"""Command-line interface for getalmix."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Sequence

from getalmix import __version__
from getalmix.core.capture import capture as capture_live
from getalmix.core.consent import ensure_cli_consent
from getalmix.core.engine import assemble
from getalmix.core.enhancer import enhance_video
from getalmix.core.formats import load_formats
from getalmix.core.guard import GuardError
from getalmix.core.progress import human_bytes, progress
from getalmix.core.registry import SkillNotFoundError, get_registry
from getalmix.core.verifier import receipt_path_for, sha256_file, verify_digest


def _assemble_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="getalmix",
        description="Assemble open streams and archives locally with a SHA-256 receipt.",
        epilog="Additional commands: capture, formats, sites, verify, skills, ui/serve.",
    )
    parser.add_argument("url", help="HTTP(S) URL of the stream or playlist")
    parser.add_argument("-o", "--output-dir", default=".", help="Output directory (default: .)")
    parser.add_argument("-n", "--output-name", help="Output filename")
    parser.add_argument("-s", "--skill", help="Explicit skill name")
    parser.add_argument("--language", "--lang", dest="language", help="Audio track language (e.g. fr)")
    parser.add_argument("--variant", help="HLS variant: index, URI, or BANDWIDTH")
    parser.add_argument("--quality", help="Source quality: best, worst, or a height such as 720p")
    parser.add_argument(
        "--format",
        help=(
            "Output container: auto (default: honors your output extension, "
            "else MP4 when FFmpeg is available), native/none for the raw "
            "skill output, or a name from `getalmix formats`"
        ),
    )
    parser.add_argument(
        "--workers",
        type=int,
        default=8,
        metavar="N",
        help="Parallel segment downloads, 1-32 (default: 8)",
    )
    parser.add_argument("--cut", metavar="DEBUT-FIN", help="Output interval, e.g. 00:00:10-00:01:30")
    parser.add_argument("--tool", choices=("ffmpeg", "yt-dlp", "streamlink"), help="External tool to use")
    parser.add_argument(
        "--cookies",
        "--cookie-file",
        dest="cookie_file",
        metavar="FILE|none",
        help="Explicit local Netscape cookie file, or none (no browser-profile extraction)",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=30.0,
        help="Stall timeout in seconds: silence longer than this aborts (default: 30)",
    )
    parser.add_argument("--overwrite", action="store_true", help="Replace an existing output")
    parser.add_argument("--no-receipt", action="store_true", help="Do not write the JSON receipt")
    parser.add_argument(
        "--accept-terms",
        action="store_true",
        help="Accept and save the responsible-use terms before assembly",
    )
    parser.add_argument(
        "--interactive",
        action="store_true",
        help="Explicitly request the consent prompt; consent is still required",
    )
    parser.add_argument("--json", action="store_true", dest="json_output", help="Output the result as JSON")
    return parser


def _capture_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="getalmix capture",
        description="Capture an authorized live HLS stream with local Streamlink and FFmpeg.",
    )
    parser.add_argument("url", help="HTTP(S) URL of an authorized live HLS stream")
    parser.add_argument("-o", "--output-dir", default=".", help="Output directory (default: .)")
    parser.add_argument("-n", "--output-name", help="Output filename")
    parser.add_argument("--format", default="mp4", help="MP4, MKV, or TS (default: mp4)")
    parser.add_argument("--quality", default="best", help="Streamlink quality (default: best)")
    parser.add_argument(
        "--start-at",
        "--start",
        dest="start_at",
        help="Start at an ISO-8601 datetime or local HH:MM[:SS]",
    )
    parser.add_argument(
        "--stop-at",
        "--end",
        dest="stop_at",
        help="Stop at an ISO-8601 datetime or local HH:MM[:SS]",
    )
    parser.add_argument("--duration", type=float, help="Capture duration in seconds")
    parser.add_argument("--timeout", type=float, default=30.0, help="Validation/tool timeout (default: 30)")
    parser.add_argument("--overwrite", action="store_true", help="Replace an existing output")
    parser.add_argument("--no-receipt", action="store_true", help="Do not write the JSON receipt")
    parser.add_argument("--accept-terms", action="store_true", help="Accept and save responsible-use terms")
    parser.add_argument(
        "--interactive",
        action="store_true",
        help="Explicitly request the consent prompt; consent is still required",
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


def _formats_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="getalmix formats", description="List supported output containers.")
    parser.add_argument("--formats-file", help="Alternative FORMATS.txt catalog")
    parser.add_argument("--json", action="store_true", dest="json_output", help="Output the catalog as JSON")
    return parser


def _print_formats(arguments: Sequence[str]) -> int:
    args = _formats_parser().parse_args(list(arguments))
    formats = load_formats(args.formats_file)
    payload = [
        {
            "name": spec.name,
            "extension": spec.extension,
            "description": spec.description,
            "remux": spec.remux,
        }
        for spec in formats.values()
    ]
    if args.json_output:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        name_width = max(len(item["name"]) for item in payload)
        ext_width = max(len(item["extension"]) for item in payload)
        header = (
            f"{'NAME'.ljust(name_width)}  {'EXT'.ljust(ext_width)}  "
            f"{'REMUX'}  DESCRIPTION"
        )
        print(header)
        print("-" * len(header))
        for item in payload:
            remux = "yes" if item["remux"] else "re-encode"
            print(
                f"{item['name'].ljust(name_width)}  "
                f"{item['extension'].ljust(ext_width)}  "
                f"{remux.ljust(8)}  {item['description']}"
            )
        print()
        print(
            "Tip: --format auto (the default) honors your output extension and "
            "otherwise picks MP4 when FFmpeg is available."
        )
    return 0


def _print_verify_card(
    path: Path, actual: str, valid: bool, receipt: dict | None
) -> None:
    """Print a human-first provenance card for an interactive terminal."""

    try:
        status = "\u2714 AUTHENTIC" if valid else "\u2716 MISMATCH"
        rows = [
            ("Status", status),
            ("File", path.name),
            ("Size", human_bytes(path.stat().st_size)),
            ("SHA-256", actual),
            (
                "Receipt",
                receipt_path_for(path).name if receipt_path_for(path).is_file() else "\u2014",
            ),
        ]
        if isinstance(receipt, dict) and receipt.get("created_at"):
            rows.append(("Created", str(receipt["created_at"])))
        width = 76
        color = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None
        if color:
            mark, reset = ("\x1b[32m", "\x1b[0m") if valid else ("\x1b[31m", "\x1b[0m")
            rows[0] = ("Status", f"{mark}{status}{reset}")

        def line(content: str) -> str:
            return "\u2502" + content.ljust(width)[:width] + "\u2502"

        print("\u250c" + "\u2500" * width + "\u2510")
        print(line(" getalmix verify ".ljust(width, "\u2500")))
        for label, value in rows:
            print(line(f" {label:<10}{value}"))
        print("\u2514" + "\u2500" * width + "\u2518")
    except (UnicodeEncodeError, OSError):
        # Non-UTF-8 or vanished file: fall back to the plain report.
        print(f"{'OK' if valid else 'FAILED'} : {path}")
        print(actual)


def _sites(arguments: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="getalmix sites",
        description="List the sites the local yt-dlp knows how to download.",
    )
    parser.add_argument("query", nargs="?", help="Case-insensitive filter, e.g. facebook")
    parser.add_argument("--json", action="store_true", dest="json_output", help="Output as JSON")
    args = parser.parse_args(list(arguments))
    executable = shutil.which("yt-dlp")
    if not executable:
        raise RuntimeError(
            "The site list comes from your local yt-dlp. "
            "Install it with: python -m pip install yt-dlp"
        )
    try:
        completed = subprocess.run(
            [executable, "--list-extractors"],
            shell=False,
            check=False,
            capture_output=True,
            text=True,
            timeout=120,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError(f"yt-dlp failed: {exc}") from exc
    if completed.returncode != 0:
        raise RuntimeError(
            "yt-dlp --list-extractors failed: "
            + (completed.stderr or completed.stdout or "").strip()[-500:]
        )
    names = [line.strip() for line in completed.stdout.splitlines() if line.strip()]
    if args.query:
        needle = args.query.casefold()
        found = [name for name in names if needle in name.casefold()]
        if args.json_output:
            print(json.dumps(found, ensure_ascii=False, indent=2))
        elif found:
            for name in found[:200]:
                print(name)
            if len(found) > 200:
                print(f"... and {len(found) - 200} more (refine your query)")
        else:
            print(
                f"No dedicated extractor matches {args.query!r} — the generic "
                'extractor may still handle it. Just try: getalmix "URL"'
            )
        return 0
    if args.json_output:
        print(
            json.dumps(
                {
                    "extractors": len(names),
                    "via": "yt-dlp",
                    "hint": 'getalmix sites <query> to filter, getalmix "URL" to download',
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0
    print(f"Your local yt-dlp provides {len(names)} extractors — 1800+ sites.")
    print(
        "YouTube · Facebook · Instagram · TikTok · X · Snapchat · Reddit · "
        "Twitch · Vimeo · Dailymotion · Pinterest · Tumblr · VK · Bilibili · "
        "SoundCloud · WordPress embeds · and every page with a video player."
    )
    print()
    print("  getalmix sites facebook     # filter the list")
    print('  getalmix "URL"              # download from any of them')
    return 0


def _verify(arguments: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(prog="getalmix verify")
    parser.add_argument("file", help="File to verify")
    parser.add_argument("expected", nargs="?", help="Expected SHA-256 digest")
    parser.add_argument("--json", action="store_true", dest="json_output")
    args = parser.parse_args(list(arguments))
    path = Path(args.file)
    expected = args.expected
    receipt: dict | None = None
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
    elif sys.stdout.isatty():
        _print_verify_card(path, actual, valid, receipt)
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


def _ensure_consent(args: argparse.Namespace) -> None:
    consent_options = {}
    if args.json_output:
        consent_options = {
            "input_func": _read_json_consent,
            "output_func": _write_json_consent,
        }
    ensure_cli_consent(
        accept=args.accept_terms,
        interactive=True if args.interactive else None,
        **consent_options,
    )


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
    cookie_file = args.cookie_file
    if cookie_file is not None:
        normalized_cookie = cookie_file.strip().lower()
        if normalized_cookie in {"auto", "chrome", "chromium", "safari", "firefox"}:
            raise ValueError(
                "Automatic browser cookie extraction is not supported; "
                "use --cookies FILE with your own explicit Netscape export."
            )
        cookie_file = None if normalized_cookie == "none" else cookie_file
    _ensure_consent(args)
    interactive = not args.json_output and sys.stderr.isatty()
    if interactive:
        progress.enable(sys.stderr)
    try:
        result = assemble(
            args.url,
            output_dir=args.output_dir,
            output_name=args.output_name,
            skill=args.skill,
            language=args.language,
            variant=args.variant,
            quality=args.quality,
            format=args.format or "auto",
            cut=args.cut,
            timeout=args.timeout,
            overwrite=args.overwrite,
            tool=args.tool,
            receipt=not args.no_receipt,
            cookie_file=cookie_file,
            workers=args.workers,
        )
    finally:
        progress.finish()
        if interactive:
            progress.disable()
    for warning in result.get("warnings") or []:
        print(f"warning: {warning}", file=sys.stderr)
    if args.json_output:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        size = ""
        try:
            size = f" ({human_bytes(Path(result['output']).stat().st_size)})"
        except OSError:
            pass
        print(f"Output:  {result['output']}{size}")
        if result.get("sha256"):
            print(f"SHA-256: {result['sha256']}")
        if result.get("receipt"):
            print(f"Receipt: {result['receipt']}")
        print(f'Verify:  getalmix verify "{result["output"]}"')
    return 0


def _capture(arguments: Sequence[str]) -> int:
    args = _capture_parser().parse_args(list(arguments))
    _ensure_consent(args)
    result = capture_live(
        args.url,
        output_dir=args.output_dir,
        output_name=args.output_name,
        format=args.format,
        quality=args.quality,
        start_at=args.start_at,
        stop_at=args.stop_at,
        duration=args.duration,
        timeout=args.timeout,
        overwrite=args.overwrite,
        receipt=not args.no_receipt,
    )
    if args.json_output:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(f"Output: {result['output']}")
        if result.get("sha256"):
            print(f"SHA-256: {result['sha256']}")
        if result.get("receipt"):
            print(f"Receipt: {result['receipt']}")
    if result.get("interrupted"):
        print("Capture interrupted; the finalized file was validated.", file=sys.stderr)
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
        if command == "formats":
            return _print_formats(arguments[1:])
        if command == "sites":
            return _sites(arguments[1:])
        if command in {"capture", "record"}:
            return _capture(arguments[1:])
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
    except KeyboardInterrupt:
        print("getalmix: interrupted", file=sys.stderr)
        return 130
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
