"""Tests for the broadcast video/audio enhancer module and CLI subcommand."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
from unittest import mock

import pytest

from getalmix.cli import main
from getalmix.core import enhancer


def test_enhance_rejects_missing_input(tmp_path: Path) -> None:
    with pytest.raises(FileNotFoundError):
        enhancer.enhance_video(tmp_path / "missing.mp4")


def test_enhance_rejects_same_input_and_output(tmp_path: Path) -> None:
    src = tmp_path / "clip.mp4"
    src.write_bytes(b"fake")
    with pytest.raises(ValueError, match="must differ"):
        enhancer.enhance_video(src, src, overwrite=True)


def test_enhance_rejects_invalid_sharpness(tmp_path: Path) -> None:
    src = tmp_path / "in.mp4"
    src.write_bytes(b"fake")
    with pytest.raises(ValueError):
        enhancer.enhance_video(src, sharpness=3.0)


def test_enhance_ffmpeg_fallback_respects_4k_prores_and_writes_receipt(tmp_path: Path) -> None:
    src = tmp_path / "clip.mp4"
    src.write_bytes(b"fake-input")
    dst = tmp_path / "clip_4k.mov"
    recorded_cmds: list[list[str]] = []

    def fake_run(cmd: list[str], **kwargs):
        recorded_cmds.append(cmd)
        if "-f" in cmd and "null" in cmd:
            return mock.Mock(
                stdout="",
                stderr='{"input_i":"-23.7","input_tp":"-10.5","input_lra":"3.6","input_thresh":"-33.8","target_offset":"0.6"}',
            )
        if "ffprobe" in cmd[0]:
            return mock.Mock(stdout='{"streams":[{"codec_name":"prores","width":3840,"height":2160}]}', stderr="")
        Path(cmd[-1]).write_bytes(b"enhanced-prores-bytes")
        return mock.Mock(stdout="", stderr="")

    with (
        mock.patch("getalmix.core.enhancer.shutil.which", side_effect=lambda x: f"/usr/bin/{x}"),
        mock.patch("getalmix.core.enhancer.subprocess.run", side_effect=fake_run),
    ):
        result = enhancer.enhance_video(src, dst, res="4k", codec="prores", backend="ffmpeg", receipt=True)

    assert result["backend"] == "ffmpeg-cpu-prores"
    assert Path(result["output"]) == dst.resolve()
    encode_cmd = recorded_cmds[1]
    assert "prores_ks" in encode_cmd
    assert "pcm_s24le" in encode_cmd
    vf_arg = encode_cmd[encode_cmd.index("-vf") + 1]
    assert "3840:2160" in vf_arg
    assert Path(result["receipt"]).is_file()
    receipt_data = json.loads(Path(result["receipt"]).read_text(encoding="utf-8"))
    assert receipt_data["sha256"] == result["sha256"]


def test_enhance_atomic_failure_leaves_no_partial_output(tmp_path: Path) -> None:
    src = tmp_path / "clip.mp4"
    src.write_bytes(b"fake-input")
    dst = tmp_path / "clip_out.mp4"

    def fake_run(cmd: list[str], **kwargs):
        if "-f" in cmd and "null" in cmd:
            return mock.Mock(stdout="", stderr="{}")
        Path(cmd[-1]).write_bytes(b"partial-corrupt")
        raise subprocess.CalledProcessError(1, cmd, stderr=b"encode boom")

    with (
        mock.patch("getalmix.core.enhancer.shutil.which", return_value="/usr/bin/ffmpeg"),
        mock.patch("getalmix.core.enhancer.subprocess.run", side_effect=fake_run),
        pytest.raises(subprocess.CalledProcessError),
    ):
        enhancer.enhance_video(src, dst, backend="ffmpeg")

    assert not dst.exists()


def test_cli_catches_called_process_error_cleanly(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    src = tmp_path / "in.mp4"
    src.write_bytes(b"fake")
    with mock.patch(
        "getalmix.cli.enhance_video",
        side_effect=subprocess.CalledProcessError(1, ["ffmpeg"]),
    ):
        rc = main(["enhance", str(src)])
    assert rc == 1
    assert "getalmix:" in capsys.readouterr().err
