"""Tests for the opt-in terminal progress reporter."""

from __future__ import annotations

import io
import unittest

from getalmix.core.progress import Progress, human_bytes, progress


class ProgressTests(unittest.TestCase):
    def test_disabled_progress_never_writes(self):
        stream = io.StringIO()
        reporter = Progress(refresh_interval=0.0)
        reporter.phase("Downloading")
        reporter.set_total(10)
        reporter.advance(5, 1024)
        reporter.finish()
        reporter.enable(stream)
        reporter.disable()
        reporter.phase("Downloading")
        reporter.advance(1, 1)
        self.assertEqual(stream.getvalue(), "")

    def test_renders_phase_total_and_bytes(self):
        stream = io.StringIO()
        reporter = Progress(refresh_interval=0.0)
        reporter.enable(stream)
        reporter.phase("Downloading")
        reporter.set_total(4)
        reporter.advance(1, 2048)
        reporter.advance(3, 2048)
        output = stream.getvalue()
        self.assertIn("Downloading", output)
        self.assertIn("4/4", output)
        self.assertIn("4.0 KB", output)
        self.assertIn("\r", output)
        reporter.finish()
        # The final line is erased so the caller's output starts clean.
        self.assertTrue(stream.getvalue().endswith("\x1b[2K"))

    def test_phase_resets_counters(self):
        stream = io.StringIO()
        reporter = Progress(refresh_interval=0.0)
        reporter.enable(stream)
        reporter.phase("Downloading")
        reporter.set_total(10)
        reporter.advance(7, 100)
        reporter.phase("Hashing SHA-256")
        reporter.set_total(1)
        reporter.advance(1, 100)
        output = stream.getvalue()
        self.assertIn("Hashing SHA-256", output)
        self.assertNotIn("7/10", output.split("Hashing SHA-256")[-1])

    def test_advance_is_thread_safe_under_load(self):
        import threading

        stream = io.StringIO()
        reporter = Progress(refresh_interval=0.0)
        reporter.enable(stream)
        reporter.phase("Downloading")
        reporter.set_total(200)

        def worker():
            for _ in range(50):
                reporter.advance(1, 10)

        threads = [threading.Thread(target=worker) for _ in range(4)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        reporter.finish()
        self.assertIn("200/200", stream.getvalue())

    def test_percent_mode_displays_percent_not_units(self):
        stream = io.StringIO()
        reporter = Progress(refresh_interval=0.0)
        reporter.enable(stream)
        reporter.phase("Downloading")
        reporter.set_total(100, percent=True)
        reporter.set_progress(41, 2500)
        output = stream.getvalue()
        self.assertIn("41%", output)
        self.assertIn("2.4 KB", output)
        self.assertNotIn("41/100", output)

    def test_set_progress_is_absolute(self):
        stream = io.StringIO()
        reporter = Progress(refresh_interval=0.0)
        reporter.enable(stream)
        reporter.phase("Downloading")
        reporter.set_total(100, percent=True)
        reporter.set_progress(90)
        reporter.set_progress(50)  # tools may re-report a lower estimate
        output = stream.getvalue()
        self.assertIn("50%", output)
        self.assertNotIn("90/100", output)

    def test_human_bytes_formats(self):
        self.assertEqual(human_bytes(0), "0 B")
        self.assertEqual(human_bytes(1023), "1023 B")
        self.assertEqual(human_bytes(1536), "1.5 KB")
        self.assertEqual(human_bytes(5 * 1024 * 1024), "5.0 MB")

    def test_singleton_starts_disabled(self):
        self.assertFalse(progress.enabled)


if __name__ == "__main__":
    unittest.main()
