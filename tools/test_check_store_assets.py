#!/usr/bin/env python3
"""Tests for check-store-assets.py (standard library only): python3 tools/test_check_store_assets.py"""
import importlib.util
import os
import struct
import sys
import tempfile
import unittest
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("check", os.path.join(HERE, "check-store-assets.py"))
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def png(path, w, h, alpha=False):
    """A plain white PNG of the given size."""
    channels, color = (4, 6) if alpha else (3, 2)
    row = b"\x00" + b"\xff" * (w * channels)
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, color, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(row * h)) + chunk(b"IEND", b""))


class CheckStoreAssets(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def run_check(self, *args):
        return check.main([self.dir, *args])

    def test_sizes_and_alpha(self):
        png(os.path.join(self.dir, "iphone.png"), 1320, 2868)
        png(os.path.join(self.dir, "ipad.png"), 2064, 2752)
        png(os.path.join(self.dir, "mac.png"), 2880, 1800)
        png(os.path.join(self.dir, "header.png"), 3840, 1646)
        self.assertEqual(self.run_check(), 0)
        png(os.path.join(self.dir, "alpha.png"), 1320, 2868, alpha=True)
        self.assertEqual(self.run_check(), 1)

    def test_unknown_size_fails(self):
        png(os.path.join(self.dir, "odd.png"), 1000, 1000)
        self.assertEqual(self.run_check(), 1)

    def test_too_many_screenshots_in_one_slot(self):
        for i in range(11):
            png(os.path.join(self.dir, f"{i:02d}.png"), 1320, 2868)
        self.assertEqual(self.run_check(), 1)

    def test_text_rules(self):
        flagged = ["Only €4.99", "Free download", "Kostenlos testen", "The best server app", "#1 in Utilities",
                   "visit deckhand.app", "© 2026 Someone", "Editor’s Choice", "Get it on Google Play", "50% off"]
        fine = ["Your servers, in your pocket", "ssh me@example.com", "https://shop.example.com/health",
                "web-1.test", "Restart nginx", "Deploy to staging"]
        for t in flagged:
            self.assertTrue(check.ocr_findings([t]), t)
        for t in fine:
            self.assertFalse(check.ocr_findings([t]), t)

    @unittest.skipUnless(sys.platform == "darwin", "Vision is macOS only")
    def test_ocr_runs(self):
        p = os.path.join(self.dir, "blank.png")
        png(p, 1320, 2868)
        texts = check.ocr_texts([p])
        self.assertEqual(texts, {p: []})
        self.assertEqual(self.run_check("--ocr", "--strict"), 0)


if __name__ == "__main__":
    unittest.main()
