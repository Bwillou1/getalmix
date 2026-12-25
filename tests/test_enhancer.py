"""Tests for the broadcast video/audio enhancer module and CLI subcommand."""

from __future__ import annotations

import json
from pathlib import Path
from unittest import mock

import pytest

from getalmix.cli import main
from getalmix.core import enhancer


def test_enhance_rejects_missing_input(tmp_path: Path) -> None:
    with pytest.raises(FileNotFoundError):
        enhancer.enhance_video(tmp_path / "missing.mp4")


def test_enhance_rejects_invalid_sharpness(tmp_path: Path) -> None:
    src = tmp_path / "in.mp4"
    src.write_bytes(b"fake")
    with pytest.raises(ValueError):
        enhancer.enhance_video(src, sharpness=3.0)


def test_enhance_ffmpeg_fallback_writes_sha256_receipt(tmp_path: Path) -> None:
    src = tmp_path / "clip.mp4"
    src.write_bytes(b"fake-input")
    dst = tmp_path / "clip_out.mp4"

    def fake_run(cmd: list[str], **kwargs):
        if "-f" in cmd and "null" in cmd:
            return mock.Mock(
                stdout="",
                stderr='{"input_i":"-23.7","input_tp":"-10.5","input_lra":"3.6","input_thresh":"-33.8","target_offset":"0.6"}',
            )
        dst.write_bytes(b"enhanced-mp4-bytes")
        return mock.Mock(stdout="", stderr="")

    with (
        mock.patch("getalmix.core.enhancer.shutil.which", return_value="/usr/bin/ffmpeg"),
        mock.patch("getalmix.core.enhancer.subprocess.run", side_effect=fake_run),
    ):
        result = enhancer.enhance_video(src, dst, backend="ffmpeg", receipt=True)

    assert result["backend"] == "ffmpeg-cpu"
    assert Path(result["output"]) == dst.resolve()
    assert Path(result["receipt"]).is_file()
    receipt_data = json.loads(Path(result["receipt"]).read_text(encoding="utf-8"))
    assert receipt_data["sha256"] == result["sha256"]
    assert receipt_data["metadata"]["skill"] == "enhance"


def test_cli_enhance_json_output(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    src = tmp_path / "in.mp4"
    src.write_bytes(b"fake")
    out = tmp_path / "out.mp4"
    fake_res = {
        "input": str(src),
        "output": str(out),
        "backend": "metal-videotoolbox",
        "sharpness": 0.65,
        "sha256": "abc123",
    }
    with mock.patch("getalmix.cli.enhance_video", return_value=fake_res):
        rc = main(["enhance", str(src), "-o", str(out), "--json"])
    assert rc == 0
    captured = json.loads(capsys.readouterr().out)
    assert captured["backend"] == "metal-videotoolbox"
    assert captured["sha256"] == "abc123"
