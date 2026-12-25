"""Broadcast-grade video & audio enhancement (Apple Silicon Metal + FFmpeg fallback)."""

from __future__ import annotations

import json
import os
import platform
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from getalmix.core.verifier import build_receipt, write_receipt

AUDIO_PRE_FILTER = (
    "highpass=f=75,"
    "afftdn=nf=-25:nt=w:om=o,"
    "equalizer=f=180:t=q:w=1.2:g=1.5,"
    "equalizer=f=3200:t=q:w=1.4:g=2.0,"
    "equalizer=f=7500:t=q:w=1.5:g=1.0,"
    "acompressor=threshold=-20dB:ratio=2.5:attack=10:release=120:makeup=2"
)


def _swift_source_path() -> Path:
    return Path(__file__).resolve().parent / "metal_enhancer.swift"


def _metal_binary_path() -> Path:
    cache_dir = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "getalmix"
    cache_dir.mkdir(parents=True, exist_ok=True)
    return cache_dir / "metal_enhancer"


def is_metal_available() -> bool:
    """Return True on macOS when swiftc and metal_enhancer.swift are available."""
    return (
        platform.system() == "Darwin"
        and shutil.which("swiftc") is not None
        and _swift_source_path().is_file()
    )


def ensure_metal_binary() -> Path:
    """Compile metal_enhancer.swift into cache if missing or outdated."""
    src = _swift_source_path()
    if not src.is_file():
        raise FileNotFoundError(f"Metal enhancer source not found: {src}")
    binary = _metal_binary_path()
    if not binary.is_file() or src.stat().st_mtime > binary.stat().st_mtime:
        subprocess.run(
            ["swiftc", "-O", "-suppress-warnings", str(src), "-o", str(binary)],
            check=True,
        )
    return binary


def measure_loudnorm_filter(input_path: Path, ffmpeg_bin: str = "ffmpeg") -> str:
    """Measure EBU R128 loudness stats and return a linear loudnorm filter string."""
    cmd = [
        ffmpeg_bin,
        "-y",
        "-i",
        str(input_path),
        "-vn",
        "-af",
        f"{AUDIO_PRE_FILTER},loudnorm=I=-16:TP=-1.5:LRA=7:print_format=json",
        "-f",
        "null",
        "-",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=True)
    combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
    matches = re.findall(r"\{[^{}]*input_i[^{}]*\}", combined, re.S)
    if not matches:
        return "loudnorm=I=-16:TP=-1.5:LRA=7"
    data = json.loads(matches[-1])
    return (
        "loudnorm=I=-16:TP=-1.5:LRA=7"
        f":measured_I={data['input_i']}"
        f":measured_TP={data['input_tp']}"
        f":measured_LRA={data['input_lra']}"
        f":measured_thresh={data['input_thresh']}"
        f":offset={data['target_offset']}"
        ":linear=true"
    )


def _validate_video_output(path: Path) -> None:
    """Verify the staged output file exists, is non-empty, and has a valid video stream."""
    if not path.is_file() or path.stat().st_size == 0:
        raise RuntimeError(f"Staged output is empty or missing: {path}")
    ffprobe_bin = shutil.which("ffprobe")
    if ffprobe_bin is None:
        return
    proc = subprocess.run(
        [
            ffprobe_bin,
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=codec_name,width,height",
            "-of",
            "json",
            str(path),
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    info = json.loads(proc.stdout or "{}")
    streams = info.get("streams") or []
    if not streams or not streams[0].get("width") or not streams[0].get("height"):
        raise RuntimeError(f"Invalid video stream in staged output: {path}")


def _ffmpeg_video_args(res: str, codec: str, sharpness: float) -> tuple[str, list[str], list[str]]:
    """Build FFmpeg video filtergraph, video codec args, and audio codec args."""
    scale_map = {
        "1080p": "scale=1920:1080:force_original_aspect_ratio=decrease:flags=lanczos+accurate_rnd+full_chroma_int,scale=trunc(iw/2)*2:trunc(ih/2)*2,",
        "4k": "scale=3840:2160:force_original_aspect_ratio=decrease:flags=lanczos+accurate_rnd+full_chroma_int,scale=trunc(iw/2)*2:trunc(ih/2)*2,",
        "native": "scale=trunc(iw/2)*2:trunc(ih/2)*2,",
    }
    pix_fmt = "yuv422p10le" if codec == "prores" else "yuv420p"
    vf = (
        "deblock=filter=weak:block=4:alpha=0.06:beta=0.04,"
        "hqdn3d=luma_spatial=1.5:chroma_spatial=2.0:luma_tmp=1.5:chroma_tmp=2.0,"
        f"{scale_map[res]}"
        f"cas=strength={min(sharpness, 1.0):.2f},"
        "eq=contrast=1.03:brightness=0.005:saturation=1.05:gamma=1.02,"
        f"format={pix_fmt}"
    )

    if codec == "prores":
        vcodec_args = ["-c:v", "prores_ks", "-profile:v", "2", "-vendor", "apl0"]
        acodec_args = ["-c:a", "pcm_s24le"]
    elif codec == "hevc":
        vcodec_args = ["-c:v", "libx265", "-preset", "fast", "-crf", "20", "-tag:v", "hvc1"]
        acodec_args = ["-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2"]
    else:
        vcodec_args = [
            "-c:v",
            "libx264",
            "-preset",
            "fast",
            "-crf",
            "17",
            "-profile:v",
            "high",
            "-level:v",
            "4.1",
        ]
        acodec_args = ["-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2"]

    return vf, vcodec_args, acodec_args


def enhance_video(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str] | None = None,
    *,
    res: str = "1080p",
    codec: str = "hevc",
    sharpness: float = 0.65,
    backend: str = "auto",
    receipt: bool = False,
    overwrite: bool = False,
) -> dict[str, Any]:
    """Enhance a video with Apple Metal GPU + VideoToolbox (or FFmpeg fallback) atomically."""
    src = Path(input_path).expanduser().resolve()
    if not src.is_file():
        raise FileNotFoundError(f"Input file not found: {src}")
    if backend not in {"auto", "metal", "ffmpeg"}:
        raise ValueError(f"Unsupported backend: {backend}")
    if res not in {"1080p", "4k", "native"}:
        raise ValueError(f"Unsupported resolution preset: {res}")
    if codec not in {"h264", "hevc", "prores"}:
        raise ValueError(f"Unsupported codec: {codec}")
    if not (0.0 <= sharpness <= 2.0):
        raise ValueError("sharpness must be between 0.0 and 2.0")

    # Resolve and validate paths before requiring any external tool so pure
    # input errors stay fast and testable on machines without FFmpeg.
    ext = ".mov" if codec == "prores" else ".mp4"
    if output_path is None:
        dst = src.with_name(f"{src.stem}_enhanced{ext}")
    else:
        dst = Path(output_path).expanduser().resolve()

    if dst == src:
        raise ValueError(f"Input and output paths must differ: {dst}")
    if dst.exists() and not overwrite:
        raise FileExistsError(f"Output already exists (pass --overwrite): {dst}")

    ffmpeg_bin = shutil.which("ffmpeg")
    if ffmpeg_bin is None:
        raise RuntimeError("ffmpeg is required for audio cleanup and muxing.")
    dst.parent.mkdir(parents=True, exist_ok=True)

    use_metal = backend == "metal" or (backend == "auto" and is_metal_available())
    if backend == "metal" and not is_metal_available():
        raise RuntimeError("Metal backend requested, but macOS swiftc is unavailable.")

    ln_filter = measure_loudnorm_filter(src, ffmpeg_bin=ffmpeg_bin)
    audio_chain = f"{AUDIO_PRE_FILTER},{ln_filter}"
    res_map = {"1080p": (1920, 1080), "4k": (3840, 2160), "native": (0, 0)}
    out_w, out_h = res_map[res]

    with tempfile.TemporaryDirectory(dir=dst.parent, prefix=".getalmix_enh_") as tmpdir:
        tmp_dir = Path(tmpdir)
        staged_out = tmp_dir / f"staged{ext}"

        if use_metal:
            binary = ensure_metal_binary()
            tmp_video = tmp_dir / f"metal_video{ext}"
            audio_args = (
                ["-c:a", "pcm_s24le"]
                if codec == "prores"
                else ["-c:a", "aac_at", "-b:a", "192k", "-ar", "48000", "-ac", "2"]
            )
            subprocess.run(
                [str(binary), str(src), str(tmp_video), str(out_w), str(out_h), codec, str(sharpness)],
                check=True,
            )
            mux_cmd = [
                ffmpeg_bin,
                "-y",
                "-i",
                str(tmp_video),
                "-i",
                str(src),
                "-map",
                "0:v:0",
                "-map",
                "1:a:0?",
                "-c:v",
                "copy",
                "-color_primaries",
                "bt709",
                "-color_trc",
                "bt709",
                "-colorspace",
                "bt709",
                "-color_range",
                "tv",
                "-af",
                audio_chain,
                *audio_args,
            ]
            if ext == ".mp4":
                mux_cmd += ["-movflags", "+faststart"]
            mux_cmd.append(str(staged_out))
            subprocess.run(mux_cmd, check=True, capture_output=True)
            chosen_backend = f"metal-videotoolbox-{codec}"
        else:
            video_chain, vcodec_args, acodec_args = _ffmpeg_video_args(res, codec, sharpness)
            ff_cmd = [
                ffmpeg_bin,
                "-y",
                "-i",
                str(src),
                "-vf",
                video_chain,
                *vcodec_args,
                "-color_primaries",
                "bt709",
                "-color_trc",
                "bt709",
                "-colorspace",
                "bt709",
                "-color_range",
                "tv",
                "-af",
                audio_chain,
                *acodec_args,
            ]
            if ext == ".mp4":
                ff_cmd += ["-movflags", "+faststart"]
            ff_cmd.append(str(staged_out))
            subprocess.run(ff_cmd, check=True, capture_output=True)
            chosen_backend = f"ffmpeg-cpu-{codec}"

        _validate_video_output(staged_out)
        os.replace(staged_out, dst)

    result: dict[str, Any] = {
        "input": str(src),
        "output": str(dst),
        "backend": chosen_backend,
        "res": res,
        "codec": codec,
        "sharpness": sharpness,
    }
    if receipt:
        receipt_data = build_receipt(
            dst,
            sources=[str(src)],
            metadata={"skill": "enhance", "backend": chosen_backend, "res": res, "codec": codec, "sharpness": sharpness},
        )
        receipt_path = write_receipt(receipt_data)
        result["receipt"] = str(receipt_path)
        result["sha256"] = receipt_data["sha256"]
    return result
