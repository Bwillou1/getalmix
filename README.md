# getalmix

Everything from A to Z, locally. A modular CLI & local Web UI engine that stitches open streams, multi-language audio, and deep-zoom archives into SHA-256 verified files—no servers.

## Install

Python 3.10 or newer is required.

```bash
python -m pip install .
# Development installation
python -m pip install -e '.[dev]'
```

The package exposes the `getalmix` command. FFmpeg, yt-dlp and Streamlink are optional local dependencies used only by the external wrapper.

## Quick start

```bash
# Detect a skill and assemble a URL
getalmix "https://example.org/playlist.m3u8" -o ./output

# Select a HLS variant and a separate audio rendition
getalmix "https://example.org/master.m3u8" \
  --variant 0 --language fr -o ./output

# Start the loopback-only web interface on port 8080
getalmix ui
# Open http://127.0.0.1:8080
```

List available skills or verify an output:

```bash
getalmix skills
getalmix verify ./output/getalmix-output.ts
```

The native HLS skill currently handles complete, unencrypted VOD playlists with `#EXT-X-ENDLIST`, including master playlists, byte ranges and initialization maps. Live, LL-HLS, encrypted, incomplete and VOD playlists without `ENDLIST` are rejected rather than truncated. A separately selected audio rendition is muxed with FFmpeg. Other URLs fall back to a locally installed external tool when available.

The local UI accepts same-origin browser requests only and rejects foreign `Host` headers. Third-party skill entry points are opt-in through `registry.discover_plugins()`; they are never loaded automatically.

## Integrity

By default, every successful assembly writes a sidecar JSON receipt next to the output (`--no-receipt` disables it):

```text
getalmix-output.ts
getalmix-output.ts.getalmix.json
```

The receipt contains the source URLs, track metadata, UTC timestamp, byte size and SHA-256 digest. Use `getalmix verify FILE [SHA256]` to check a file against an explicit digest or its sidecar receipt. Receipts are local evidence, not a remote service.

## Architecture

```text
getalmix/
├── pyproject.toml
├── getalmix/
│   ├── cli.py                 # getalmix "URL" and getalmix ui
│   ├── core/
│   │   ├── engine.py          # shared CLI/UI orchestration
│   │   ├── registry.py        # dynamic skill discovery
│   │   ├── guard.py           # URL and encrypted-playlist guards
│   │   └── verifier.py        # SHA-256 and JSON receipts
│   ├── skills/
│   │   ├── hls_stream.py      # native HLS VOD engine
│   │   └── external_wrap.py   # safe local tool wrappers
│   └── ui/
│       ├── server.py          # loopback-only HTTP server and request guards
│       ├── index.html         # dependency-free local interface
│       └── app.js             # same-origin browser client
```

Planned native skills include IIIF deep-zoom archives, vector map tiles and real-time capture. This is an alpha foundation, not a completed A-to-Z engine; new skills must follow the contract in `CONTRIBUTING.md`.

## Security and local operation

- The web UI binds only to a loopback address; it does not expose a remote service.
- No telemetry or remote logging is included.
- URLs and playlists are validated before download. Encrypted HLS key methods are rejected.
- External commands use argument lists with `shell=False`; no shell interpolation is used.
- Downloads and outputs stay on the user's machine.

## Development

```bash
python -m pip install -e '.[dev]'
pytest
# The same suite also runs without pytest:
python -m unittest discover -s tests
```

See `CONTRIBUTING.md` for the DCO and skill rules, and `SECURITY.md` for private vulnerability reports.

## Ethics

Use getalmix only with content you have the right to access and reuse. Do not use it to bypass access controls or encryption.
