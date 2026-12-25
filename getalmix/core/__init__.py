"""Core engine: guard, cookies, consent, registry, verifier."""

from getalmix.core.cookies import load_cookie_jar, validate_cookie_file
from getalmix.core.consent import (
    ConsentRequiredError,
    ensure_cli_consent,
    has_consent,
    record_consent,
)
from getalmix.core.formats import FormatSpec, get_format, load_formats
from getalmix.core.pipeline import Cut, normalize_quality, parse_cut
from getalmix.core.guard import (
    GuardError,
    validate_url,
    validate_output_name,
    validate_timeout,
    check_playlist_content,
    check_technical_content,
)
from getalmix.core.registry import SkillRegistry, get_registry
from getalmix.core.verifier import (
    sha256_file,
    build_receipt,
    write_receipt,
    normalize_sha256,
    verify_digest,
    verify_file,
)

__all__ = [
    "GuardError",
    "FormatSpec",
    "get_format",
    "load_formats",
    "Cut",
    "normalize_quality",
    "parse_cut",
    "validate_url",
    "validate_output_name",
    "validate_timeout",
    "check_playlist_content",
    "check_technical_content",
    "load_cookie_jar",
    "validate_cookie_file",
    "ConsentRequiredError",
    "ensure_cli_consent",
    "has_consent",
    "record_consent",
    "SkillRegistry",
    "get_registry",
    "sha256_file",
    "build_receipt",
    "write_receipt",
    "normalize_sha256",
    "verify_digest",
    "verify_file",
]
