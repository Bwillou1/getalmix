import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
LICENSES = ROOT / "licenses"


class ThirdPartyNoticeTests(unittest.TestCase):
    def test_official_tool_notices_are_present(self):
        expected = {
            "streamlink-LICENSE.txt": (
                "Copyright (c) 2011-2016, Christopher Rosell",
                "Copyright (c) 2016-2026, Streamlink Team",
                "Redistribution and use in source and binary forms",
            ),
            "wireproxy-LICENSE.txt": (
                "Copyright (c) 2026 Tsz Fung Wong <im@windtfw.com>",
                "Permission to use, copy, modify, and distribute",
            ),
            "yt-dlp-LICENSE.txt": (
                "This is free and unencumbered software released into the public domain.",
                "WITHOUT WARRANTY OF ANY KIND",
            ),
        }
        for filename, fragments in expected.items():
            with self.subTest(filename=filename):
                text = (LICENSES / filename).read_text(encoding="utf-8")
                for fragment in fragments:
                    self.assertIn(fragment, text)

    def test_ffmpeg_license_texts_and_legal_reference_are_included(self):
        self.assertIn("GNU LESSER GENERAL PUBLIC LICENSE", (LICENSES / "LGPL-2.1.txt").read_text())
        self.assertIn("GNU GENERAL PUBLIC LICENSE", (LICENSES / "GPL-2.0.txt").read_text())
        notice = (LICENSES / "NOTICE.md").read_text(encoding="utf-8")
        self.assertIn("https://www.ffmpeg.org/legal.html", notice)
        self.assertIn("LGPL-2.1+", notice)
        self.assertIn("GPL-2.0+", notice)

    def test_proton_documentation_is_not_misrepresented_as_a_license(self):
        notice = (LICENSES / "NOTICE.md").read_text(encoding="utf-8")
        self.assertIn("not a software license", notice)
        self.assertIn("~/proton.conf", notice)
        self.assertIn("No Proton binary", notice)

    def test_source_distribution_includes_notice_files(self):
        manifest = (ROOT / "MANIFEST.in").read_text(encoding="utf-8")
        self.assertIn("recursive-include licenses *.md *.txt", manifest)

    def test_notice_covers_the_assembly_pipeline_not_just_capture(self):
        notice = (LICENSES / "NOTICE.md").read_text(encoding="utf-8")
        # The external wrapper now routes page URLs to yt-dlp by default;
        # the notice must describe that role, not only `capture`.
        self.assertIn('getalmix "URL"', notice)
        self.assertIn("page URLs", notice)
        self.assertIn("1800+ sites", notice)
        # Separate-process invocation is the license-separation guarantee.
        self.assertIn("separate operating-system", notice)
        self.assertIn("does not import, vendor, link against, or bundle", notice)
        self.assertIn("relicensed by", notice)

    def test_every_license_file_is_referenced_by_the_notice(self):
        notice = (LICENSES / "NOTICE.md").read_text(encoding="utf-8")
        for path in sorted(LICENSES.glob("*.txt")):
            with self.subTest(filename=path.name):
                self.assertIn(path.name, notice)


if __name__ == "__main__":
    unittest.main()
