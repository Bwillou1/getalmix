import tempfile
import unittest
from pathlib import Path
from urllib.request import Request

from getalmix.core.cookies import load_cookie_jar, validate_cookie_file
from getalmix.skills.hls_stream import _ValidatingRedirectHandler


class CookieTests(unittest.TestCase):
    @staticmethod
    def write_cookie(path: Path, *, domain="127.0.0.1", expires="0", value="secret-value"):
        path.write_text(
            "# Netscape HTTP Cookie File\n"
            f"{domain}\tFALSE\t/\tFALSE\t{expires}\tsession\t{value}\n",
            encoding="utf-8",
        )
        return path

    def test_session_cookie_is_loaded_and_scoped_to_its_domain(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self.write_cookie(Path(directory) / "cookies.txt")
            jar = load_cookie_jar(path)
            self.assertEqual(len(jar), 1)

            matching = Request("http://127.0.0.1/private/media.m3u8")
            jar.add_cookie_header(matching)
            self.assertEqual(matching.get_header("Cookie"), "session=secret-value")

            other = Request("http://example.org/private/media.m3u8")
            jar.add_cookie_header(other)
            self.assertIsNone(other.get_header("Cookie"))

    def test_missing_empty_malformed_and_expired_files_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with self.assertRaises(ValueError):
                validate_cookie_file(root / "missing.txt")

            empty = root / "empty.txt"
            empty.write_text("", encoding="utf-8")
            with self.assertRaises(ValueError):
                load_cookie_jar(empty)

            malformed = root / "malformed.txt"
            malformed.write_text(
                "# Netscape HTTP Cookie File\nnot-a-cookie-line-with-supersecret\n",
                encoding="utf-8",
            )
            with self.assertRaises(ValueError) as error:
                load_cookie_jar(malformed)
            self.assertNotIn("supersecret", str(error.exception))

            expired = self.write_cookie(root / "expired.txt", expires="1")
            with self.assertRaises(ValueError):
                load_cookie_jar(expired)

    def test_redirects_recompute_cookies_and_strip_cross_origin_credentials(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self.write_cookie(Path(directory) / "cookies.txt")
            jar = load_cookie_jar(path)
            handler = _ValidatingRedirectHandler(jar)

            original = Request("http://127.0.0.1/start", headers={"Authorization": "Bearer secret"})
            jar.add_cookie_header(original)
            same_origin = handler.redirect_request(
                original, None, 302, "", {}, "http://127.0.0.1/final"
            )
            self.assertEqual(same_origin.get_header("Cookie"), "session=secret-value")

            cross_origin = handler.redirect_request(
                original, None, 302, "", {}, "http://example.org/final"
            )
            self.assertIsNone(cross_origin.get_header("Cookie"))
            self.assertIsNone(cross_origin.get_header("Authorization"))


if __name__ == "__main__":
    unittest.main()
