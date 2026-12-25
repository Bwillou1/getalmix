# Third-party notices

Official source texts were checked on 2026-12-25 (UTC); yt-dlp and Streamlink
were re-verified against GitHub's license API on that date, and the FFmpeg texts
were last verified on 2026-12-24. These notices identify optional external
tools that getalmix can invoke: the assembly pipeline's external wrapper
(`getalmix "URL"` routes page URLs to yt-dlp, direct media files to FFmpeg,
and Twitch to Streamlink) and the local `getalmix capture` command. Getalmix
does **not** bundle Streamlink, FFmpeg, yt-dlp, wireproxy, or a Proton
configuration in this source distribution.

## How getalmix uses these tools

- Tools are invoked only when installed locally, as **separate operating-system
  processes** started with argument lists and `shell=False` — never through a
  shell string.
- Getalmix **does not import, vendor, link against, or bundle** any of these
  programs' code, and it distributes no binaries of them. No license of those
  tools applies to, or is relicensed by, getalmix's own source, and getalmix's
  license does not cover them.
- Each tool's license and notices remain those of the corresponding
  distribution that the user installs. The user is responsible for installing
  the tools, complying with their licenses, and complying with each source's
  terms, copyright, privacy, and applicable law.
- wireproxy and Proton are not invoked by getalmix at all.

The user is responsible for confirming that a source, stream, and recording are
authorized. getalmix does not add options to bypass DRM, encryption, access
controls, or HTTP 403 responses; users must not use it to circumvent them. No
VPN, private URL, cookie, header spoofing, or Proton credentials are provided
by this project.

## Streamlink

- Project: https://github.com/streamlink/streamlink
- License: **BSD 2-Clause License**
- Official license: https://github.com/streamlink/streamlink/blob/master/LICENSE
- Copyright: Christopher Rosell (2011–2016) and the Streamlink Team (2016–2026).
- Role in getalmix: the `capture` command reads Streamlink's media stdout, and
  the external wrapper routes Twitch URLs to the locally installed Streamlink.
  Invoked as a separate process; no Streamlink code is imported or bundled.
- The original LICENSE notice is reproduced in `licenses/streamlink-LICENSE.txt`.
  `licenses/streamlink-DISCLAIMER.txt` is a getalmix project notice, not an
  upstream Streamlink document.

Streamlink is free software; it is distributed in the hope that it will be
useful, but WITHOUT ANY WARRANTY, without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

## FFmpeg

- Project: https://ffmpeg.org/ and https://github.com/FFmpeg/FFmpeg
- License: predominantly **GNU Lesser General Public License 2.1 or later**
  (LGPL-2.1+); some optional components use **GNU General Public License 2.0
  or later** (GPL-2.0+). Exact licensing depends on build options, linked
  libraries, and the distributed binaries.
- Legal information: https://www.ffmpeg.org/legal.html
- Official licenses: https://github.com/FFmpeg/FFmpeg/blob/master/COPYING.LGPLv2.1
  and https://github.com/FFmpeg/FFmpeg/blob/master/COPYING.GPLv2
- Role in getalmix: remuxing, cutting, muxing, `-progress` reporting, and
  ffprobe validation in the assembly pipeline, plus `capture` finalization and
  the enhancer fallback. Invoked as a separate process with argument lists;
  FFmpeg is not linked into getalmix and no FFmpeg code is bundled.
- The standard license texts are reproduced in `licenses/LGPL-2.1.txt` and
  `licenses/GPL-2.0.txt`.

FFmpeg is free software; you can redistribute it and/or modify it under the
terms of the GNU Lesser General Public License as published by the Free
Software Foundation, either version 2.1 of the License, or (at your option) any
later version. FFmpeg is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
FITNESS FOR A PARTICULAR PURPOSE. See the GNU Lesser General Public License for
more details. You should have received a copy of the GNU Lesser General Public
License along with FFmpeg; if not, write to the Free Software Foundation, Inc.,
51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.

No FFmpeg binary is bundled here. Users must separately comply with the license
of the exact locally installed build and any libraries it uses.

## yt-dlp

- Project: https://github.com/yt-dlp/yt-dlp
- License: **The Unlicense** (public domain)
- Official license: https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE
- Role in getalmix: the default extractor for any page URL passed to
  `getalmix "URL"` (1800+ sites — YouTube, Facebook, Instagram, TikTok, X,
  Snapchat, embeds, …), and for authenticated downloads via an explicit
  `--cookies FILE`. Invoked as a separate process; getalmix does not import,
  vendor, or bundle yt-dlp code, and none of yt-dlp's dependencies are
  redistributed here.
- The original license notice is reproduced in `licenses/yt-dlp-LICENSE.txt`.
- The software is provided without warranty. The Unlicense is not a substitute
  for compliance with copyright, privacy, platform terms, or applicable law.

## wireproxy

- Project: https://github.com/windtf/wireproxy
- License: **ISC License**
- Official license: https://github.com/windtf/wireproxy/blob/master/LICENSE
- Copyright: Tsz Fung Wong, 2026.
- The original license notice is reproduced in `licenses/wireproxy-LICENSE.txt`.
- wireproxy is **not** used or configured by `getalmix capture`. This notice is
  informational only and does not imply that ProtonVPN or wireproxy licensing
  covers another product.

## Proton / Proton VPN configuration

- Official WireGuard configuration reference:
  https://protonvpn.com/support/wireguard-configurations
- That page is configuration documentation, **not a software license**.
- No Proton binary, private key, profile, cookie, or `~/proton.conf` content is
  included, read, copied, or published by this project.
- Users remain responsible for obtaining and using any third-party software
  under its own license and for protecting private configuration files.

## Getalmix

Getalmix source code is distributed under the license stated in the project's
`LICENSE` file. The inclusion of these third-party notices does not relicense
those tools or combine their licenses.
