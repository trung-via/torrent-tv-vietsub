"""Offline reset namespace contract; no provider or TV calls."""
import hashlib
from pathlib import Path
import tempfile
import unittest

from matcher import Media
from owner_selected_file_resolver import (
    _fingerprint, advance_history_after_idle, history_key, history_scope,
    SelectedFileResolveError,
)
from opensubtitles import Asset, write_private_cache
from dual_subtitle_catalog import DualSubtitleCatalog
from agy_v13_native_producer import _job


class ResetHistoryScopeTests(unittest.TestCase):
    def test_source_history_isolated_for_exact_media_not_shared_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            a = Media("server", "a" * 40, 1, "synthetic.mkv")
            b = Media("server", "b" * 40, 1, "synthetic.mkv")
            fa, fb = _fingerprint(*a.key), _fingerprint(*b.key)
            raw = b"1\n00:00:00,000 --> 00:00:01,000\nSynthetic\n\n"
            asset = Asset(1, "vi", "srt", raw, hashlib.sha256(raw).hexdigest(), 1)
            cat = DualSubtitleCatalog(root)
            old_a = write_private_cache(root, a, asset)
            old_b = write_private_cache(root, b, asset)
            cat.record(a, fa, "downloaded_vi", asset, old_a, release_matched=True)
            cat.record(b, fb, "downloaded_vi", asset, old_b, release_matched=True)
            prior_job = _job(root, a)
            other_job = _job(root, b)
            self.assertEqual(history_key(root, fa), fa)
            self.assertIsNone(history_scope(root, fa))
            scope = advance_history_after_idle(root, fa, expected_scope=None)
            self.assertEqual(history_key(root, fa), scope)
            self.assertIsNone(cat.read(a, fa, "downloaded_vi"))
            self.assertIsNone(cat.import_legacy(a, fa))
            self.assertNotEqual(_job(root, a), prior_job)
            self.assertEqual(_job(root, b), other_job)
            self.assertEqual(cat.read(b, fb, "downloaded_vi").file, old_b)
            self.assertEqual(old_a.read_bytes(), raw)
            self.assertEqual(old_b.read_bytes(), raw)
            fresh = write_private_cache(root, a, asset)
            self.assertNotEqual(fresh, old_a)
            cat.record(a, fa, "downloaded_vi", asset, fresh, release_matched=True)
            self.assertEqual(cat.read(a, fa, "downloaded_vi").file, fresh)
            with self.assertRaisesRegex(SelectedFileResolveError, "GENERATION_CHANGED"):
                advance_history_after_idle(root, fa, expected_scope=None)
            self.assertEqual(history_scope(root, fa), scope)
            self.assertNotEqual(advance_history_after_idle(root, fa, expected_scope=scope), scope)
            self.assertIsNone(cat.read(a, fa, "downloaded_vi"))
            self.assertEqual(cat.read(b, fb, "downloaded_vi").file, old_b)


if __name__ == "__main__":
    unittest.main()
