import unittest

from getalmix.core.guard import (
    GuardError,
    check_playlist_content,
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


if __name__ == "__main__":
    unittest.main()
