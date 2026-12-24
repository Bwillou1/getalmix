import unittest

from getalmix.core.guard import (
    GuardError,
    check_playlist_content,
    check_technical_content,
    validate_output_name,
    validate_timeout,
    validate_url,
)


class GuardTests(unittest.TestCase):
    def test_accepts_http_urls(self):
        self.assertEqual(
            validate_url("https://example.org/playlist.m3u8"),
            "https://example.org/playlist.m3u8",
        )

    def test_rejects_unsafe_urls(self):
        for url in (
            "file:///tmp/secret",
            "ftp://example.org/file",
            "https://user:password@example.org/file",
            "https://example.org/a b",
            "not a url",
        ):
            with self.subTest(url=url), self.assertRaises(GuardError):
                validate_url(url)

    def test_output_names_cannot_escape_or_become_options(self):
        self.assertEqual(validate_output_name("movie", ".ts"), "movie.ts")
        for name in ("../movie.ts", "folder/movie.ts", "folder\\movie.ts", "C:movie.ts", "-i", ".", "..", "bad\x00name"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                validate_output_name(name, ".ts")

    def test_timeout_must_be_finite_and_positive(self):
        self.assertEqual(validate_timeout("2.5"), 2.5)
        for value in (0, -1, float("nan"), float("inf"), True, None):
            with self.subTest(value=value), self.assertRaises(ValueError):
                validate_timeout(value)

    def test_rejects_encrypted_hls_key_methods(self):
        for method in ("AES-128", "SAMPLE-AES", "SAMPLE-AES-CTR"):
            content = f'#EXTM3U\n#EXT-X-KEY:METHOD={method},URI="key"\n'
            with self.subTest(method=method), self.assertRaises(GuardError):
                check_playlist_content(content)

    def test_malformed_key_directive_is_rejected(self):
        with self.assertRaises(GuardError):
            check_playlist_content("#EXTM3U\n#EXT-X-KEY\n")

    def test_allows_explicitly_unencrypted_hls(self):
        check_playlist_content('#EXTM3U\n#EXT-X-KEY:METHOD=NONE\n')
        check_playlist_content(
            '#EXTM3U\n#EXT-X-KEY:METHOD=NONE,KEYFORMAT="identity"\n'
        )

    def test_rejects_structured_drm_signatures_without_host_filtering(self):
        for content in (
            '<MPD><ContentProtection schemeIdUri="urn:example"/></MPD>',
            '<MPD><cenc:pssh>payload</cenc:pssh></MPD>',
            '<MPD><mspr:pro>payload</mspr:pro></MPD>',
            '<MPD><dashif:Laurl>license</dashif:Laurl></MPD>',
            '<MPD><widevine:pssh>payload</widevine:pssh></MPD>',
            '<MPD><playready:pro>payload</playready:pro></MPD>',
            '<MPD><fairplay:laurl>license</fairplay:laurl></MPD>',
        ):
            with self.subTest(content=content), self.assertRaises(GuardError):
                check_technical_content(content)
        # A hostname is not a guard signature and is never blocked by one.
        self.assertEqual(
            validate_url("https://example.org/open/media.m3u8"),
            "https://example.org/open/media.m3u8",
        )

    def test_rejects_explicit_authentication_bypass_signatures(self):
        for content in (
            "auth_bypass: true",
            "skip-authentication=yes",
            "<DisableAuthentication />",
            "authentication=none",
            "noauth=none",
            "auth  bypass  =  true",
            "authbypass=true",
        ):
            with self.subTest(content=content), self.assertRaises(GuardError):
                check_technical_content(content)
        for url in (
            "https://example.org/media.m3u8?auth_bypass=true",
            "https://example.org/media.m3u8?noauth=1",
            "https://example.org/media.m3u8?auth=none",
            "https://example.org/media.m3u8?auth%20bypass=true",
            "https://example.org/media.m3u8?skip%20authentication=true",
            "https://example.org/media.m3u8?authbypass=true",
        ):
            with self.subTest(url=url), self.assertRaises(GuardError):
                validate_url(url)
        # Explicit false values do not request a bypass.
        self.assertEqual(
            validate_url("https://example.org/media.m3u8?noauth=false"),
            "https://example.org/media.m3u8?noauth=false",
        )

    def test_rejects_non_identity_hls_key_formats(self):
        with self.assertRaises(GuardError):
            check_playlist_content(
                '#EXTM3U\n#EXT-X-KEY:METHOD=NONE,KEYFORMAT="com.example.drm"\n'
            )

    def test_quoted_hls_uri_cannot_hide_a_key_method(self):
        check_playlist_content(
            '#EXTM3U\n#EXT-X-KEY:METHOD=NONE,URI="key,METHOD=AES-128"\n'
        )
        with self.assertRaises(GuardError):
            check_playlist_content(
                '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key,METHOD=NONE"\n'
            )
        for content in (
            '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,METHOD=NONE\n',
            '#EXTM3U\n#EXT-X-KEY:METHOD=NONE,\n',
        ):
            with self.subTest(content=content), self.assertRaises(GuardError):
                check_playlist_content(content)

    def test_ignores_drm_signatures_in_xml_comments(self):
        check_technical_content("<!-- <ContentProtection> --><MPD/>")


if __name__ == "__main__":
    unittest.main()
