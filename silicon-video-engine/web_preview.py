#!/usr/bin/env python3
"""
Lightweight Live HLS Preview Server for Silicon Video Engine (SVE).
Serves an HLS directory with CORS headers and an embedded HTML5 player.
"""
import argparse
import http.server
import os
import socketserver

HTML_PLAYER = """<!DOCTYPE html>
<html lang="fr">
<head>
  <meta charset="utf-8" />
  <title>Silicon Video Engine — Live Stream Player</title>
  <script src="https://cdn.jsdelivr.net/npm/hls.js@latest"></script>
  <style>
    body { margin: 0; background: #0a0c10; color: #e6edf3; font-family: -apple-system, sans-serif; display: flex; flex-direction: column; align-items: center; justify-content: center; min-height: 100vh; }
    h1 { font-size: 1.2rem; letter-spacing: 0.05em; color: #58a6ff; }
    video { width: 85vw; max-width: 1280px; border-radius: 12px; box-shadow: 0 20px 60px rgba(0,0,0,0.7); background: #000; }
    .meta { margin-top: 12px; font-size: 0.85rem; color: #8b949e; }
  </style>
</head>
<body>
  <h1>SILICON VIDEO ENGINE (M4 METAL + VIDEOTOOLBOX) — LIVE STREAM</h1>
  <video id="video" controls autoplay muted playsinline></video>
  <div class="meta">Low-Latency HLS Stream • Hardware H.264 VideoToolbox</div>
  <script>
    const video = document.getElementById('video');
    const src = '/stream.m3u8';
    if (Hls.isSupported()) {
      const hls = new Hls({ lowLatencyMode: true });
      hls.loadSource(src);
      hls.attachMedia(video);
      hls.on(Hls.Events.MANIFEST_PARSED, () => video.play());
    } else if (video.canPlayType('application/vnd.apple.mpegurl')) {
      video.src = src;
      video.addEventListener('loadedmetadata', () => video.play());
    }
  </script>
</body>
</html>
"""

class HLSHandler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def do_GET(self):
        if self.path == "/" or self.path == "/index.html":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(HTML_PLAYER.encode("utf-8"))
            return
        super().do_GET()

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--dir", default="live_out", help="Directory containing stream.m3u8")
    parser.add_argument("--port", type=int, default=8787)
    args = parser.parse_args()
    os.makedirs(args.dir, exist_ok=True)
    os.chdir(args.dir)
    with socketserver.TCPServer(("127.0.0.1", args.port), HLSHandler) as httpd:
        print(f"🌐 Live HLS Preview Server running at http://127.0.0.1:{args.port}")
        httpd.serve_forever()
