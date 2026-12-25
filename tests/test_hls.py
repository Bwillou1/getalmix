import functools
import hashlib
import http.server
import json
import tempfile
import threading
import unittest
from pathlib import Path

from getalmix.core.engine import assemble
from getalmix.core.guard import GuardError
from getalmix.skills.hls_stream import (
    MasterPlaylist,
    MediaTrack,
    Variant,
    _select_audio,
    _select_variant,
    parse_master_playlist,
    parse_media_playlist,
    parse_playlist,
)


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_GET(self):
        if self.path == "/redirect.m3u8":
            self.send_response(302)
            self.send_header("Location", "file:///tmp/getalmix-must-not-be-read")
            self.end_headers()
            return
        if self.path.startswith("/private/") and self.headers.get("Cookie") != "session=secret-value":
            self.send_response(401)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        super().do_GET()


class HLSParserTests(unittest.TestCase):
    def test_parses_master_and_audio_attributes(self):
        master = parse_master_playlist(
            """#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"French\",LANGUAGE=\"fr\",DEFAULT=YES,URI=\"audio.m3u8\"
#EXT-X-STREAM-INF:BANDWIDTH=1280000,RESOLUTION=1280x720,AUDIO=\"a\",CODECS=\"avc1.4d401f,mp4a.40.2\"
video.m3u8
""",
            "https://example.org/master.m3u8",
        )
        self.assertEqual(len(master.variants), 1)
        self.assertEqual(master.variants[0].bandwidth, 1280000)
        self.assertEqual(master.variants[0].uri, "https://example.org/video.m3u8")
        self.assertEqual(master.media[0].language, "fr")
        self.assertTrue(master.media[0].default)

    def test_parses_media_segments_and_initialization_map(self):
        media = parse_media_playlist(
            """#EXTM3U
#EXT-X-MAP:URI=\"init.mp4\",BYTERANGE=\"100@0\"
#EXTINF:4.0,
segment1.m4s
#EXTINF:4.0,
segment2.m4s
#EXT-X-ENDLIST
""",
            "https://example.org/media.m3u8",
        )
        self.assertTrue(media.complete)
        self.assertEqual(len(media.segments), 2)
        self.assertEqual(media.init_segment.uri, "https://example.org/init.mp4")
        self.assertEqual(media.init_segment.byte_range, "100@0")

    def test_specific_audio_language_never_falls_back_to_default(self):
        tracks = [
            MediaTrack(uri="https://example.org/fr.m3u8", kind="AUDIO", language="fr", default=True),
            MediaTrack(uri="https://example.org/de.m3u8", kind="AUDIO", language="de"),
        ]
        self.assertEqual(_select_audio(tracks, "de").language, "de")
        with self.assertRaises(ValueError):
            _select_audio(tracks, "es")

    def test_quality_selects_nearest_variant_and_worst(self):
        master = MasterPlaylist(
            url="https://example.org/master.m3u8",
            variants=[
                Variant(uri="https://example.org/360.m3u8", bandwidth=300000, resolution="640x360"),
                Variant(uri="https://example.org/720.m3u8", bandwidth=900000, resolution="1280x720"),
                Variant(uri="https://example.org/1080.m3u8", bandwidth=1800000, resolution="1920x1080"),
            ],
            media=[],
        )
        self.assertEqual(_select_variant(master, None, "720p").resolution, "1280x720")
        self.assertEqual(_select_variant(master, None, "worst").resolution, "640x360")
        with self.assertRaises(ValueError):
            _select_variant(master, "0", "720p")

    def test_rejects_ambiguous_or_malformed_media_structure(self):
        with self.assertRaises(GuardError):
            parse_media_playlist(
                "#EXTM3U\nsegment.ts\n#EXT-X-ENDLIST\n",
                "https://example.org/media.m3u8",
            )
        with self.assertRaises(GuardError):
            parse_media_playlist(
                "#EXTM3U\n#EXT-X-MAP:URI=\"one.mp4\"\n#EXTINF:4,\none.m4s\n"
                "#EXT-X-MAP:URI=\"two.mp4\"\n#EXTINF:4,\ntwo.m4s\n#EXT-X-ENDLIST\n",
                "https://example.org/media.m3u8",
            )

    def test_rejects_non_hls_and_encrypted_playlists(self):
        with self.assertRaises(GuardError):
            parse_playlist("not a playlist", "https://example.org/a")
        with self.assertRaises(GuardError):
            parse_playlist(
                '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key"\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
                "https://example.org/a.m3u8",
            )


class HLSIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.site = self.root / "site"
        self.site.mkdir()
        (self.site / "one.ts").write_bytes(b"first-")
        (self.site / "two.ts").write_bytes(b"second")
        (self.site / "media.m3u8").write_text(
            "#EXTM3U\n#EXTINF:4,\none.ts\n#EXTINF:4,\ntwo.ts\n#EXT-X-ENDLIST\n",
            encoding="utf-8",
        )
        handler = functools.partial(QuietHandler, directory=str(self.site))
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temporary.cleanup()

    def test_assembles_segments_and_writes_receipt(self):
        result = assemble(
            self.base + "/media.m3u8",
            output_dir=self.root / "output",
            output_name="demo.ts",
        )
        output = Path(result["output"])
        self.assertEqual(output.read_bytes(), b"first-second")
        self.assertEqual(result["sha256"], hashlib.sha256(b"first-second").hexdigest())
        receipt = json.loads(Path(result["receipt"]).read_text(encoding="utf-8"))
        self.assertEqual(receipt["sha256"], result["sha256"])
        self.assertEqual(len(receipt["sources"]), 3)

    def test_refuses_incomplete_live_playlist(self):
        (self.site / "live.m3u8").write_text(
            "#EXTM3U\n#EXTINF:4,\none.ts\n", encoding="utf-8"
        )
        with self.assertRaises(RuntimeError):
            assemble(self.base + "/live.m3u8", output_dir=self.root / "output")

    def test_authenticated_private_hls_uses_cookies_without_receipt_leaks(self):
        private = self.site / "private"
        private.mkdir()
        (private / "one.ts").write_bytes(b"first-")
        (private / "two.ts").write_bytes(b"second")
        (private / "media.m3u8").write_text(
            "#EXTM3U\n#EXTINF:4,\none.ts\n#EXTINF:4,\ntwo.ts\n#EXT-X-ENDLIST\n",
            encoding="utf-8",
        )
        with self.assertRaises(RuntimeError):
            assemble(
                self.base + "/private/media.m3u8",
                output_dir=self.root / "unauthorized",
            )

        cookie_file = self.root / "cookies.txt"
        cookie_file.write_text(
            "# Netscape HTTP Cookie File\n"
            "127.0.0.1\tFALSE\t/\tFALSE\t0\tsession\tsecret-value\n",
            encoding="utf-8",
        )
        result = assemble(
            self.base + "/private/media.m3u8",
            output_dir=self.root / "authenticated",
            cookie_file=cookie_file,
        )
        self.assertEqual(Path(result["output"]).read_bytes(), b"first-second")
        serialized = json.dumps(result) + Path(result["receipt"]).read_text(encoding="utf-8")
        self.assertNotIn("secret-value", serialized)
        self.assertNotIn(str(cookie_file), serialized)

    def test_redirect_to_non_http_scheme_is_rejected(self):
        with self.assertRaises(GuardError):
            assemble(
                self.base + "/redirect.m3u8",
                output_dir=self.root / "output",
            )

    def test_vod_without_endlist_is_not_silently_truncated(self):
        (self.site / "vod-without-end.m3u8").write_text(
            "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:4,\none.ts\n",
            encoding="utf-8",
        )
        with self.assertRaises(RuntimeError):
            assemble(
                self.base + "/vod-without-end.m3u8",
                output_dir=self.root / "output",
            )

    def test_does_not_overwrite_by_default(self):
        output = self.root / "output" / "demo.ts"
        output.parent.mkdir()
        output.write_bytes(b"keep me")
        with self.assertRaises(FileExistsError):
            assemble(
                self.base + "/media.m3u8",
                output_dir=output.parent,
                output_name="demo.ts",
            )
        self.assertEqual(output.read_bytes(), b"keep me")

    def test_sequential_workers_produce_identical_bytes(self):
        result = assemble(
            self.base + "/media.m3u8",
            output_dir=self.root / "sequential",
            output_name="demo.ts",
            workers=1,
        )
        self.assertEqual(Path(result["output"]).read_bytes(), b"first-second")

    def test_parallel_workers_download_every_segment_in_order(self):
        # Six segments so the pool has real work to schedule.
        segments = [f"seg{i}.ts" for i in range(6)]
        for index, name in enumerate(segments):
            (self.site / name).write_bytes(f"part-{index};".encode())
        (self.site / "many.m3u8").write_text(
            "#EXTM3U\n"
            + "".join(f"#EXTINF:1,\n{name}\n" for name in segments)
            + "#EXT-X-ENDLIST\n",
            encoding="utf-8",
        )
        result = assemble(
            self.base + "/many.m3u8",
            output_dir=self.root / "parallel",
            output_name="many.ts",
            workers=8,
        )
        expected = "".join(f"part-{index};" for index in range(6)).encode()
        self.assertEqual(Path(result["output"]).read_bytes(), expected)

    def test_transient_segment_failure_is_retried(self):
        state = {"attempts": 0}

        class FlakyHandler(QuietHandler):
            def do_GET(self):
                if self.path == "/flaky.ts":
                    state["attempts"] += 1
                    if state["attempts"] == 1:
                        self.send_response(500)
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                super().do_GET()

        (self.site / "flaky.ts").write_bytes(b"recovered")
        (self.site / "flaky.m3u8").write_text(
            "#EXTM3U\n#EXTINF:4,\nflaky.ts\n#EXT-X-ENDLIST\n",
            encoding="utf-8",
        )
        handler = functools.partial(FlakyHandler, directory=str(self.site))
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            base = f"http://127.0.0.1:{server.server_port}"
            result = assemble(
                base + "/flaky.m3u8",
                output_dir=self.root / "flaky",
                output_name="out.ts",
            )
        finally:
            server.shutdown()
            server.server_close()
            thread.join()
        self.assertEqual(state["attempts"], 2)
        self.assertEqual(Path(result["output"]).read_bytes(), b"recovered")

    def test_unauthorized_error_explains_cookie_import(self):
        with self.assertRaises(RuntimeError) as context:
            assemble(
                self.base + "/private/media.m3u8",
                output_dir=self.root / "denied",
            )
        message = str(context.exception)
        self.assertIn("HTTP 401", message)
        self.assertIn("--cookies", message)


if __name__ == "__main__":
    unittest.main()
