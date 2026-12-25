# Launch kit — getting getalmix in front of the world

Everything below is ready to copy-paste. Post in this order, ideally within
the same 48-hour window so momentum stacks:

1. **Show HN** (biggest reach for the technical story)
2. **r/selfhosted** (exact audience: local-first tools)
3. **r/datahoarder** (archival integrity angle)
4. **X/Twitter thread** (share the demo image)

Best posting windows (UTC): Show HN **Tuesday–Thursday ~13:00–15:00 UTC**,
Reddit **09:00–12:00 local US**.

---

## 1. Show HN

**Title (≤80 chars, no marketing fluff):**

```
Show HN: Getalmix – local-first video archiver with SHA-256 receipts
```

**Body:**

```
Hey HN,

I got tired of two things: writing 15-argument FFmpeg commands that break
every time, and downloads that die halfway because one segment 500'd.

Getalmix is my answer — one command:

  getalmix "https://example.org/master.m3u8" -o ~/Videos

What it does under the hood:
- Picks the best variant, downloads segments in parallel (8 workers by
  default), retries transient failures with backoff.
- Outputs a universally playable MP4 by default (--format auto), or honors
  the extension you gave (-o out.mkv). No FFmpeg flags to remember.
- Writes a sidecar SHA-256 receipt with sources, tracks, and timestamp.
  `getalmix verify file.mp4` prints a provenance card: ✔ AUTHENTIC or
  ✖ MISMATCH. Receipts are local files, not a remote service.
- Same engine archives IIIF deep-zoom image collections (libraries,
  museums) into verified ZIPs.

Design choices worth noting:
- Local-first: no servers, no telemetry, loopback-only web UI.
- Security posture: shell=False everywhere, validated redirects, no
  cross-origin cookie forwarding, explicit Netscape cookie files only
  (no browser-profile scraping).
- Responsible-use consent is built into the first run; encrypted/DRM
  playlists are rejected, not bypassed.
- Python stdlib core; FFmpeg is only used for remux/mux with deterministic
  argument vectors.

It's alpha (v0.1.0), AGPL-3.0, 125 tests. Curious what you'd want next:
DASH support? A receipt verification service (still local)? Better
progress for long captures?

Repo: https://github.com/Bwillou1/getalmix
```

---

## 2. r/selfhosted

**Title:**

```
I built getalmix: one command to archive authorized streams locally, with
SHA-256 proof of what you downloaded
```

**Body:**

```
Self-hosted because it runs entirely on my machine — no cloud, no
telemetry, loopback-only web UI.

The pitch: `getalmix "URL" -o ~/Videos` replaces my FFmpeg notes file.
Parallel segment downloads with retries, auto-MP4 (or whatever extension
you name), and every output gets a JSON receipt with its SHA-256.
`getalmix verify` checks the file against the receipt and prints a little
provenance card. For archival, knowing the bit-for-bit identity of a file
months later is the whole game.

Also handles IIIF manifests (museum/library deep-zoom images) into
verified ZIPs, plus live capture via Streamlink→FFmpeg with validation.

It only assembles content you're authorized to use — encrypted/DRM
playlists are rejected by design. AGPL, Python, 125 tests.

GitHub: https://github.com/Bwillou1/getalmix
```

---

## 3. r/datahoarder

**Title:**

```
Hash-verified downloads: getalmix writes a SHA-256 receipt for every file
it assembles (HLS + IIIF, fully local)
```

**Body:**

```
The problem I keep hitting: months after a download, I have the file but
no trustworthy record of where it came from or whether it's intact.

getalmix writes a sidecar JSON receipt (SHA-256, size, source URLs, track
metadata, UTC timestamp) next to every output, and `getalmix verify` proves
the file still matches — with a terminal card that says AUTHENTIC or
MISMATCH.

It's also just a better HLS assembler for authorized content: parallel
segments (1–32 workers), automatic retries, MP4 by default, explicit
cookie-file auth (your own Netscape export, never browser-profile
scraping). IIIF image archives get the same treatment.

Fully local, no servers. AGPL-3.0: https://github.com/Bwillou1/getalmix
```

---

## 4. X/Twitter thread

**Tweet 1 (attach docs/demo.svg exported as PNG, 1280×640):**

```
Your FFmpeg command is 47 characters long and it broke again.

getalmix:

  getalmix "URL" -o ~/Videos

→ parallel segments + retries
→ universal MP4 by default
→ SHA-256 receipt for every file
→ provable with `getalmix verify`

local-first, no servers. open source (AGPL) 🧵
```

**Tweet 2:**

```
The part I'm proudest of: every output gets a JSON receipt — SHA-256,
sources, tracks, timestamp. verify prints a provenance card:

  ✔ AUTHENTIC

Months later you know the file is bit-for-bit what you archived. This is
how I archive lectures and public broadcasts now.
```

**Tweet 3:**

```
Also: IIIF deep-zoom image manifests (museums, libraries) → verified
ZIPs, same engine. And a loopback-only web UI if you hate terminals.

125 tests, AGPL, Python stdlib core. Feedback welcome:
https://github.com/Bwillou1/getalmix
```

---

## Pre-flight checklist

- [ ] CI green on main (it was red — fixed in this branch: enhancer
      validation order)
- [ ] README badges render (CI, Python, license, tests)
- [ ] docs/demo.svg renders on github.com (check once pushed)
- [ ] Repo topics + description set (see below)
- [ ] Social preview image set (1280×640 PNG of docs/demo.svg)
- [ ] First comment on Show HN replying to any questions within the first
      2 hours — HN rewards author engagement

## GitHub metadata (run once from the repo)

```bash
gh repo edit Bwillou1/getalmix \
  --description "One command: download any authorized stream in parallel to a universal MP4, archive IIIF collections, and write SHA-256 receipts — locally, no servers." \
  --add-topic video --add-topic hls --add-topic ffmpeg \
  --add-topic downloader --add-topic archiving --add-topic sha256 \
  --add-topic local-first --add-topic cli --add-topic python \
  --add-topic iiif --add-topic privacy
```
