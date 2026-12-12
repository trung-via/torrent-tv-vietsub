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
    def test_reset_custody_no_provider_preserves_other_events_and_claims(self):
        from owner_session_bridge import enqueue_selected_media, reset_idle_history, poll_private_events
        from types import SimpleNamespace
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            inbox_root, cache = root / "owner", root / "cache"
            cache.mkdir()
            fa, fb = _fingerprint("server", "a"*40, 1), _fingerprint("server", "b"*40, 1)
            a = enqueue_selected_media("A.mkv", owner_root=inbox_root, source_fingerprint=fa)
            b = enqueue_selected_media("B.mkv", owner_root=inbox_root, source_fingerprint=fb)
            inbox = inbox_root / "inbox"
            claim = inbox / ("claim-" + a)
            claim.write_bytes(b"CLAIMED_DO_NOT_AUTO_REPLAY\\n")
            invalidated = []
            def reset():
                return reset_idle_history(owner_root=inbox_root, cache_root=cache,
                    fingerprint=fa, verify_current=lambda: None,
                    invalidate=lambda: invalidated.append(fa))
            with self.assertRaisesRegex(ValueError, "BUSY_OR_UNKNOWN"):
                reset()
            self.assertIsNone(history_scope(cache, fa))
            self.assertEqual(invalidated, [])
            claim.unlink()  # synthetic proof of idle; not a production reconciliation
            pending = cache / ".native-v13" / "browser.pending"
            pending.parent.mkdir()
            pending.write_text(fa)
            with self.assertRaisesRegex(ValueError, "BUSY_OR_UNKNOWN"):
                reset()
            pending.write_text(fb)
            reset()
            self.assertEqual(pending.read_text(), fb)
            self.assertEqual(invalidated, [fa])
            self.assertTrue((inbox / ("event-" + a + ".reset")).exists())
            self.assertTrue((inbox / ("event-" + b + ".json")).exists())
            self.assertIsNone(history_scope(cache, fb))
            calls = []
            processor = SimpleNamespace(selected_media=lambda name, **kw: (
                calls.append(name) or SimpleNamespace(status="VI_READY")))
            poll_private_events(owner_root=inbox_root, processor=processor)
            self.assertEqual(calls, ["B.mkv"])

    def test_signed_reset_is_not_viewer_request_and_replay_is_rejected(self):
        from p3_signed_playback_signal import SignedPlaybackVerifier, sign_synthetic_event
        from p3_signed_signal_to_owner import SignedP3ToOwner
        key = b"x"*32
        calls = []
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            adapter = SignedP3ToOwner(verifier=SignedPlaybackVerifier(key),
                owner_root=root, read_verified_current_selection=lambda: self.fail("acquisition read"))
            adapter.bind_reset(lambda signal: calls.append(signal.file_index))
            wire = sign_synthetic_event(key, kind="VIEWER_RESET_REQUESTED",
                tv_session_id="a"*32, torrent_hash="b"*40, file_index=1,
                sent_at_ms=10000, nonce="c"*32)
            self.assertEqual(adapter.on_wire(wire, now_ms=10000).reason, "RESET_HISTORY_COMMITTED")
            self.assertEqual(adapter.on_wire(wire, now_ms=10000).status, "HOLD")
            self.assertEqual(calls, [1])
            self.assertFalse((root / "inbox").exists())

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
