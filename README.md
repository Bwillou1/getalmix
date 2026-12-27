# getalmix

**Native. Faster. Local.**

**getalmix** evolves into a **100% native Apple Silicon (M1–M4) video & media engine** — powered by [`silicon-video-engine` (`sve`)](silicon-video-engine/README.md) with **zero external FFmpeg calls** on macOS, plus the classic cross-platform local-first Python CLI & web UI below.

| Engine (`1080p60 → 4K60 HEVC`, 180 frames on Apple M4) | Pipeline | Time | Speed |
| :--- | :--- | :---: | :---: |
| **FFmpeg 9.1** | `lanczos` 4K + `unsharp` + `eq` + `hevc_videotoolbox` | `8.09 s` | `22.2 FPS` |
| **getalmix `sve enhance`** | Zero-copy **MetalFX 4K** + **3D LUT `kodak2383`** + **ACES Filmic** + **CAS** + **Bloom** | **`4.95 s`** | **`36.3 FPS` (+63%)** |
| **getalmix `sve turbo --workers 4`** | 4 parallel MetalFX 4K + 3D LUT workers + lossless passthrough stitch | **`5.07 s`** | **`35.5 FPS`** |
| **getalmix `sve automaster`** | Hardware **ML Temporal Denoise** (`44.3 FPS`) → **MetalFX 4K + LUT + ACES + CAS** (`33.7 FPS`) | **`9.49 s`** | **2 hardware passes** |

Full reproducible logs and hardware specs: **[`silicon-video-engine/BENCHMARKS.md`](silicon-video-engine/BENCHMARKS.md)**.

### Ultra-Simple Quick Start (Mac M1–M4)

**Install with Homebrew:**

```bash
brew tap Bwillou1/getalmix https://github.com/Bwillou1/getalmix.git
brew install --HEAD Bwillou1/getalmix/sve
```

**Or build from source:**

```bash
cd silicon-video-engine
swift build -c release

# 1. Interactive arrow-key menu (easiest way)
brew install gum && ./sve-menu.sh

# 2. Talk directly to Apple Intelligence inside your Terminal (local & free)
.build/release/sve ask "What is HDR in 2 sentences?"
.build/release/sve chat

# 3. Turn any video into a denoised cinema 4K master
.build/release/sve automaster --in video.mp4 --out master_4k.mp4

# 4. Turn any horizontal video into a 9:16 Short/Reel with subtitles & AI title
.build/release/sve shorts --in video.mp4 --out short.mp4 --meta
```

See [`silicon-video-engine/README.md`](silicon-video-engine/README.md) for all advanced commands (`enhance`, `turbo`, `interpolate`, `superres`, `motionblur`, `denoise-ml`, `assemble`, `master-audio`, `cut`, `autocut-silence`, `burn-subs`, `smartcrop`, `captions`, `ai`, `ai-auto`, `capture`, `stream`, `fetch`).

---

## Classic Python Archiver CLI

getalmix also includes the cross-platform Python CLI for HLS streams, IIIF deep-zoom archives, and local `yt-dlp`/Streamlink workflows — all on your machine, with no servers and no telemetry.

[![CI](https://github.com/Bwillou1/getalmix/actions/workflows/ci.yml/badge.svg)](https://github.com/Bwillou1/getalmix/actions/workflows/ci.yml)
[![Python 3.10+](https://img.shields.io/badge/python-3.10%2B-3776AB?logo=python&logoColor=white)](https://www.python.org/)
[![AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-green)](LICENSE)
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/Bwillou1/getalmix)

![getalmix magic command and verification card](docs/demo.svg)

## Install

Python 3.10 or newer is required.

```bash
python -m pip install .
# Development installation
python -m pip install -e '.[dev]'
```

The package exposes the `getalmix` command. FFmpeg unlocks automatic MP4 remuxing and validation (without it, getalmix keeps the native output and tells you). yt-dlp and Streamlink are optional local dependencies used by the external wrapper and the live-capture command.

### LinuxOnTab (`next.linuxontab.com`, WASM)

In [next.linuxontab.com](https://next.linuxontab.com/) (`wasm32-linux-musl`), `apk` uses a custom WASM package index and `fork`/`exec` (`subprocess`) is not implemented (`Errno 38`), so `pip install` and external `ffmpeg` subprocesses cannot run. Pure-Python `getalmix` commands (`--version`, `skills`, `verify`, native HLS, `ui`) work directly from the tarball:

```sh
apk add python3 curl && \
curl -sL https://github.com/Bwillou1/getalmix/archive/refs/heads/main.tar.gz | tar -xz -C /tmp && \
PYTHONPATH=/tmp/getalmix-main python3 -m getalmix --version
```

*(On standard Linux/macOS/Windows, `pip install .` and `getalmix enhance` work normally; on macOS Apple Silicon, `getalmix enhance` uses the hardware Metal + VideoToolbox backend.)*

## The magic command

```bash
# Everything: best variant, parallel segments, universal MP4, SHA-256 receipt
getalmix "https://example.org/master.m3u8" -o ~/Videos

# Prove the file is exactly what was assembled
getalmix verify ~/Videos/lecture.mp4
```

That's it. No FFmpeg incantations, no `ffmpeg -i ... -c copy -movflags ...`, no guessing which container plays where. The defaults do the right thing:

- **`--format auto` (the default)** honors your output extension (`-o out.mkv` → MKV), otherwise picks MP4 when FFmpeg is available, and falls back to the native stream with a clear warning when it is not.
- **`--workers 8`** downloads segments in parallel (1–32) and **retries transient failures** with exponential backoff — a flaky CDN no longer kills a 30-minute download.
- **Live progress** shows segments, bytes, speed, and ETA; it disappears cleanly when the job ends.
- **Cookies stay explicit**: `--cookies ./cookies.txt` with your own Netscape export; 401/403 errors tell you exactly that instead of dying mysteriously.

```bash
# Cut, pick quality, choose a container — still one command
getalmix "https://example.org/master.m3u8" \
  --quality 720p --lang fr --cut 00:00:10-00:01:30 \
  -o ./lecture.mp4 --accept-terms

# Authenticated download with your own Netscape cookie file
getalmix "https://example.org/private.m3u8" --cookies ./cookies.txt -o ./output

# Select a HLS variant and a separate audio rendition
getalmix "https://example.org/master.m3u8" --variant 0 --language fr -o ./output

# Download images from an authorized IIIF Presentation manifest
getalmix "https://example.org/iiif/manifest" -o ./archive

# List every output container, or every site the local yt-dlp knows
getalmix formats
getalmix sites

# Start the loopback-only web interface on port 8080
getalmix ui
```

Before the first assembly or capture, the CLI asks for explicit responsible-use confirmation. In a non-interactive script, review `DISCLAIMER.md` and `ETHICS.md`, then pass `--accept-terms`. `--interactive` explicitly requests the prompt; it does not remove the consent requirement. The web UI asks once and stores its consent locally; assembly is rejected until that confirmation is recorded.

## Works with every major site

Any URL that is not a direct media file or an HLS/IIIF manifest is routed to
your **local yt-dlp** — whose 1800+ extractors cover every major platform:

| Platform | How getalmix handles it |
|---|---|
| **YouTube** (videos, Shorts, Music) | yt-dlp extractor; when it looks outdated getalmix says `pip install -U yt-dlp` instead of failing silently |
| **Facebook**, **Instagram** | public content works directly; login-walled content needs *your* session: `--cookies ./cookies.txt` |
| **TikTok**, **Snapchat**, **X/Twitter**, **Reddit**, **Pinterest** | yt-dlp extractors, usually cookie-free |
| **Twitch** | Streamlink |
| **Vimeo, Dailymotion, Tumblr, VK, Bilibili, SoundCloud, …** | yt-dlp extractors |
| **WordPress & any page with an embedded player** | yt-dlp's generic extractor digs the video out of the embed |
| **Direct files** (`.mp4`, `.m3u8`, `.mp3`, …) | FFmpeg, no site logic needed |

```bash
getalmix sites              # 1756 extractors from your local yt-dlp
getalmix sites facebook     # filter the list
```

Every site download gets the same magic as native HLS: live progress bar,
stall-timeout protection (a hung connection is killed, not ignored),
universal MP4, and a SHA-256 receipt. Failures are translated into
actions: session-gated sources explain how to pass your own cookies,
rate-limits and geo-blocks say so plainly, and outdated extractors point
at the one-line fix.

**Honest limits.** Platforms change constantly: when one tightens its
defenses, updating yt-dlp is the fix and getalmix tells you so. Private
Facebook/Instagram content requires cookies from *your own* session —
getalmix never scrapes your browser profile and never bypasses access
controls.

**vs cobalt.tools.** Cobalt supports ~22 curated services through hosted
instances (its official instance does not even offer YouTube). getalmix
covers the same platforms plus ~1700 more through your local yt-dlp — no
instance, no queue, nothing leaves your machine — and every file still
gets a verifiable receipt.

## Why not just FFmpeg or yt-dlp?

| | getalmix | raw FFmpeg | yt-dlp |
|---|---|---|---|
| One command, sane defaults | ✅ | ❌ long, error-prone | ✅ |
| Site coverage (YouTube, Facebook, TikTok, …) | ✅ 1800+ via yt-dlp | ❌ direct URLs only | ✅ 1800+ |
| Parallel segments + automatic retries | ✅ | ❌ manual | ✅ |
| Universal MP4 picked automatically | ✅ | ❌ | usually |
| SHA-256 receipt for every output | ✅ + `verify` card | ❌ | ❌ |
| IIIF image archives | ✅ native | ❌ | ❌ |
| Built-in responsible-use consent | ✅ | ❌ | ❌ |
| Local-only, no telemetry, no servers | ✅ | ✅ | ✅ |

getalmix is not a DRM buster and not a bypass tool: it assembles content you are authorized to reuse, and it says no when a playlist is encrypted.

## Local live HLS capture

For an authorized, public or expressly permitted live HLS source, the local
`capture` command connects Streamlink's media stdout to FFmpeg without a shell:

```bash
# Capture for five minutes and validate the finalized MP4
getalmix capture "https://example.org/live.m3u8" \
  -o ./output -n live --format mp4 --duration 300 --accept-terms

# Or choose a local start/stop time (ISO-8601 or HH:MM[:SS])
getalmix capture "https://example.org/live.m3u8" \
  --start-at 20:00 --stop-at 22:00 --quality 720p
```

Streamlink, FFmpeg and ffprobe must be installed locally. `mp4`, `mkv` and `ts`
are supported for stream copy; other catalog formats are rejected for live
capture. Press Ctrl+C to stop: Streamlink is signaled first, then FFmpeg is
allowed to finalize the file before ffprobe validation and the SHA-256 receipt.
Only the two child PIDs are signaled; no `pkill`/`killall` or shell command is
used. An invalid or incomplete capture is not published as the final output;
a retained `.partial` file is reported instead.

This command does **not** configure wireproxy, a VPN, Proton, `~/proton.conf`,
`~/.zshrc`, a shell function, proxy headers, or a way to bypass HTTP 403,
DRM, encryption, authentication, or other access controls. Use only sources
and sessions you are authorized to access and reuse. No real network capture
is performed by the test suite.

Third-party license and notice texts are in [`licenses/NOTICE.md`](licenses/NOTICE.md)
and the accompanying files. They are not bundled binaries and do not imply a
license for Proton or for any media content.

List available skills or verify an output:

```bash
getalmix skills
getalmix verify ./output/getalmix-output.ts
```

The native HLS skill currently handles complete, unencrypted VOD playlists with `#EXT-X-ENDLIST`, including master playlists, byte ranges and initialization maps. Live, LL-HLS, encrypted, incomplete and VOD playlists without `ENDLIST` are rejected rather than truncated. A separately selected audio rendition is muxed with FFmpeg. Other URLs fall back to a locally installed external tool when available.

## Native assembly pipeline

The engine keeps source-specific analysis in skills and applies a common post-processing pipeline when requested:

1. Validate the URL and select a native skill or an explicit external wrapper.
2. Normalize the source tracks (HLS variants/audio, or IIIF canvases) before downloading segments or images.
3. Download into an isolated temporary directory when `--format` or `--cut` is requested.
4. Build a deterministic FFmpeg argument vector without a shell. MP4 output uses fast-start metadata and a 90 kHz track timescale; cuts re-encode for frame-accurate intervals instead of relying on keyframes.
5. Run `ffprobe` on both input and output, require the video/audio stream types to be preserved, and publish the output atomically.
6. Write the usual JSON receipt with the output SHA-256 and a privacy-safe validation summary.

`--quality best|worst|720p` selects an HLS variant or a yt-dlp format. A specific height requires master-playlist resolution metadata or yt-dlp; unsupported combinations fail explicitly instead of being ignored. `--format` accepts names from `FORMATS.txt` (`mp4`, `mkv`, `webm`, and `ts` in the supplied catalog), or `auto`. `--cut DEBUT-FIN` accepts seconds, `MM:SS`, or `HH:MM:SS`. FFmpeg and ffprobe must be installed locally for conversion, cutting, or remuxing; ordinary unencrypted HLS assembly does not require them.

`FORMATS.txt` is an INI-style data catalog. `getalmix formats` lists it, `getalmix formats --json` emits machine-readable JSON, and `--formats-file` can select another catalog for inspection. The remux stage maps the first video and audio streams; it does not silently include subtitle streams in containers where their codecs may be incompatible.

For an authenticated download, pass `--cookies FILE` (or `--cookie-file FILE`) with a Netscape cookie file containing your own valid session. The native HLS downloader uses the cookies for playlists, variants, segments and audio; external video downloads use `yt-dlp` automatically unless another tool is explicitly selected. The UI accepts a local cookie-file path in the same optional field. `--cookies none` explicitly disables cookie use. The values `auto`, `chrome`, `chromium`, `safari`, and `firefox` are rejected: getalmix does not read browser profiles automatically. It does not write cookie values to receipts or logs, and does not decrypt content or bypass DRM, encryption or access controls. Encrypted HLS remains unsupported. Keep the cookie file private and use it only for content and subscriptions you are authorized to access.

The native `iiif_archive` skill accepts IIIF Presentation API 3 manifests and the common Presentation API 2 image shape. It validates every image URL, bounds manifest/image sizes, and writes a deterministic ZIP containing the images and a normalized `iiif-manifest.json`; the engine then hashes that archive in the normal receipt.

The local UI accepts same-origin browser requests only and rejects foreign `Host` headers. Third-party skill entry points are opt-in through `registry.discover_plugins()`; they are never loaded automatically.

## Legal disclaimer and responsible use

getalmix is a neutral local assembly tool for open, public-domain, owned, or expressly permitted content, including private or subscription content accessed with your own authorized session. You are solely responsible for copyright, source terms, privacy, cookie handling, and applicable law. Do not use someone else's cookies or bypass DRM, encryption, authentication, or access controls. Using your own valid cookies for an authorized authenticated download is supported; it is not permission to circumvent technical protections.

Read [DISCLAIMER.md](DISCLAIMER.md) for the full warranty disclaimer and [ETHICS.md](ETHICS.md) for responsible-use, abuse-reporting, and takedown procedures. These documents are project policy, not legal advice or a guarantee of immunity from legal claims.

## Integrity

By default, every successful assembly writes a sidecar JSON receipt next to the output (`--no-receipt` disables it):

```text
getalmix-output.ts
getalmix-output.ts.getalmix.json
```

The receipt contains the source URLs, track metadata, UTC timestamp, byte size and SHA-256 digest. Use `getalmix verify FILE [SHA256]` to check a file against an explicit digest or its sidecar receipt: on a terminal it prints a provenance card (`✔ AUTHENTIC` / `✖ MISMATCH`), in pipes it stays plain text, and `--json` is machine-readable. Receipts are local evidence, not a remote service.

## Architecture

```text
getalmix/
├── FORMATS.txt                # output-container catalog
├── pyproject.toml
├── getalmix/
│   ├── cli.py                 # getalmix "URL", formats, and getalmix ui
│   ├── core/
│   │   ├── engine.py          # shared CLI/UI orchestration
│   │   ├── capture.py         # local Streamlink → FFmpeg live capture
│   │   ├── ffmpeg.py          # deterministic remux + ffprobe validation
│   │   ├── formats.py         # FORMATS.txt parser
│   │   ├── http.py            # shared validated HTTP/redirect/cookie policy
│   │   ├── pipeline.py        # cut and quality option parsing
│   │   ├── progress.py        # opt-in live terminal progress
│   │   ├── cookies.py         # explicit Netscape cookie-file loading
│   │   ├── consent.py         # versioned responsible-use confirmation
│   │   ├── registry.py        # dynamic skill discovery
│   │   ├── guard.py           # URL and encrypted-playlist guards
│   │   └── verifier.py        # SHA-256 and JSON receipts
│   ├── skills/
│   │   ├── hls_stream.py      # native HLS VOD engine (parallel + retries)
│   │   ├── iiif_archive.py    # native IIIF image archive engine
│   │   └── external_wrap.py   # safe local tool wrappers
│   └── ui/
│       ├── server.py          # loopback-only HTTP server and request guards
│       ├── index.html         # dependency-free local interface
│       └── app.js             # same-origin browser client
```

Planned native skills include vector map tiles. Live capture is available through the dedicated local `capture` command described above. This is an alpha foundation, not a completed A-to-Z engine; new skills must follow the contract in `CONTRIBUTING.md`.

## Security and local operation

- The web UI binds only to a loopback address; it does not expose a remote service.
- No telemetry or remote logging is included.
- URLs and playlists are validated before download. Encrypted HLS key methods, structured DRM signatures, and explicit authentication-bypass directives are rejected without domain filtering. HLS and IIIF share the same bounded HTTP and redirect policy in `core/http.py`.
- Cookie import is limited to an explicit local Netscape file supplied by the user. Browser-profile aliases are not silently supported. Cookie values are not included in receipts or logs, and sensitive redirect headers are not forwarded across origins.
- Format conversion, cutting, and remuxing use argument lists with `shell=False`; input/output streams are checked with ffprobe before the final file and SHA-256 receipt are published.
- First assembly requires explicit responsible-use consent in both the CLI and web UI.
- External commands use argument lists with `shell=False`; no shell interpolation is used. Live capture adds `-nostdin` so FFmpeg cannot confuse media input with interactive commands.
- Third-party tools (yt-dlp, FFmpeg, Streamlink) are invoked as separate local processes under their own licenses — never imported, linked, or bundled. Texts and roles: [`licenses/NOTICE.md`](licenses/NOTICE.md).
- Live capture configures no VPN, proxy, Proton profile, shell startup file, or header spoofing. It signals only its child PIDs and validates the finalized output before publication.
- Downloads and outputs stay on the user's machine.
- Technical guards and local consent records are best-effort; open-source code and local records can be modified or deleted and are not tamper-proof.

## Development

```bash
python -m pip install -e '.[dev]'
pytest
# The same suite also runs without pytest:
python -m unittest discover -s tests
```

See `CONTRIBUTING.md` for the DCO and skill rules, `SECURITY.md` for private vulnerability reports, and `ETHICS.md` for abuse and takedown procedures.

## Ethics

Use getalmix only with content you have the right to access and reuse, including private content accessed with your own authorized session. Do not use someone else's cookies or bypass access controls or encryption. See [ETHICS.md](ETHICS.md) for cookie responsibilities and reporting procedures.
