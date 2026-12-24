# getalmix

Everything from A to Z, locally. A modular CLI & local Web UI engine that stitches open and authorized streams, multi-language audio, and deep-zoom archives into SHA-256 verified files—no servers.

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

# Authenticated download with your own Netscape cookie file
getalmix "https://example.org/private.m3u8" --cookies ./cookies.txt -o ./output

# Start the loopback-only web interface on port 8080
getalmix ui
# Open http://127.0.0.1:8080
```

Before the first assembly, the CLI asks for explicit responsible-use confirmation. In a non-interactive script, review `DISCLAIMER.md` and `ETHICS.md`, then pass `--accept-terms`. The web UI asks once and stores its consent locally; assembly is rejected until that confirmation is recorded.

List available skills or verify an output:

```bash
getalmix skills
getalmix verify ./output/getalmix-output.ts
```

The native HLS skill currently handles complete, unencrypted VOD playlists with `#EXT-X-ENDLIST`, including master playlists, byte ranges and initialization maps. Live, LL-HLS, encrypted, incomplete and VOD playlists without `ENDLIST` are rejected rather than truncated. A separately selected audio rendition is muxed with FFmpeg. Other URLs fall back to a locally installed external tool when available.

For an authenticated download, pass `--cookies FILE` (or `--cookie-file FILE`) with a Netscape cookie file containing your own valid session. The native HLS downloader uses the cookies for playlists, variants, segments and audio; external video downloads use `yt-dlp` automatically unless another tool is explicitly selected. The UI accepts a local cookie-file path in the same optional field. getalmix does not read browser profiles automatically, does not write cookie values to receipts or logs, and does not decrypt content or bypass DRM, encryption or access controls. Encrypted HLS remains unsupported. Keep the cookie file private and use it only for content and subscriptions you are authorized to access.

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

The receipt contains the source URLs, track metadata, UTC timestamp, byte size and SHA-256 digest. Use `getalmix verify FILE [SHA256]` to check a file against an explicit digest or its sidecar receipt. Receipts are local evidence, not a remote service.

## Architecture

```text
getalmix/
├── pyproject.toml
├── getalmix/
│   ├── cli.py                 # getalmix "URL" and getalmix ui
│   ├── core/
│   │   ├── engine.py          # shared CLI/UI orchestration
│   │   ├── cookies.py         # explicit Netscape cookie-file loading
│   │   ├── consent.py         # versioned responsible-use confirmation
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
- URLs and playlists are validated before download. Encrypted HLS key methods, structured DRM signatures, and explicit authentication-bypass directives are rejected without domain filtering.
- Cookie import is limited to an explicit local Netscape file supplied by the user. Cookie values are not included in receipts or logs, and sensitive redirect headers are not forwarded across origins.
- First assembly requires explicit responsible-use consent in both the CLI and web UI.
- External commands use argument lists with `shell=False`; no shell interpolation is used.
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
