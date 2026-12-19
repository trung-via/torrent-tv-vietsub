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
from opensubtitles import Asset, SubtitleApiError, write_private_cache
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

    def test_prior_claim_is_archived_only_after_idle_proof(self):
        import owner_session_bridge as bridge
        from unittest.mock import patch
        from types import SimpleNamespace
        import time
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            owner, cache = root / "owner", root / "cache"
            cache.mkdir()
            fa, fb = _fingerprint("server", "a"*40, 1), _fingerprint("server", "b"*40, 1)
            a = bridge.enqueue_selected_media("A.mkv", owner_root=owner, source_fingerprint=fa)
            b = bridge.enqueue_selected_media("B.mkv", owner_root=owner, source_fingerprint=fb)
            inbox = owner / "inbox"
            claim = inbox / ("claim-" + a)
            claim.write_bytes(b"CLAIMED_DO_NOT_AUTO_REPLAY\n")
            retry = bridge._retry_file(inbox, a)
            bridge._write_retry_record(retry, 1, 1, schema=bridge._EMBEDDED_RETRY_SCHEMA)
            original = retry.read_bytes()
            def reset():
                return bridge.reset_idle_history(owner_root=owner, cache_root=cache,
                    fingerprint=fa, verify_current=lambda: None, invalidate=lambda: None)
            with patch.object(bridge, "_RESET_OWNER_EPOCH", time.time()+10), \
                 patch.object(bridge, "reset_external_idle", return_value=False) as idle:
                with self.assertRaisesRegex(ValueError, "EXTERNAL_EFFECT"):
                    reset()
                self.assertIsNone(history_scope(cache, fa))
                idle.return_value = True
                bridge._ACTIVE_EVENT_CLAIMS.add(claim)
                try:
                    with self.assertRaisesRegex(ValueError, "ACTIVE_CLAIM"):
                        reset()
                finally:
                    bridge._ACTIVE_EVENT_CLAIMS.discard(claim)
                reset()
            self.assertFalse(claim.exists())
            self.assertEqual(claim.with_name(claim.name+".reset").read_bytes(),
                             b"CLAIMED_DO_NOT_AUTO_REPLAY\n")
            self.assertEqual(retry.with_name(retry.name+".reset").read_bytes(), original)
            self.assertTrue((inbox / ("event-"+a+".reset")).exists())
            self.assertTrue((inbox / ("event-"+b+".json")).exists())
            self.assertIsNone(history_scope(cache, fb))
            calls = []
            bridge.poll_private_events(owner_root=owner, processor=SimpleNamespace(
                selected_media=lambda name, **kw: calls.append(name) or SimpleNamespace(status="VI_READY")))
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

    def test_real_r2_reset_adapter_rejects_stale_session_and_revokes_exact_media(self):
        from types import SimpleNamespace
        from dataclasses import replace
        from p3_owner_state_wiring_r2 import R2OwnerP3StatusComposition
        from p3_signed_playback_signal import SignedPlaybackVerifier, sign_synthetic_event
        from p3_signed_signal_to_owner import SignedP3ToOwner
        from owner_selected_file_resolver import CurrentPlaying
        from paired_activation import PairedActivation, activation_request_mac
        from assumed_source_handoff import AssumedEnglishSubtitle
        key = b"x"*32
        media_key, other_key = "media." + "c"*64, "media." + "d"*64
        raw = b"1\n00:00:00,000 --> 00:00:01,000\nSynthetic\n"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            cache = root / "cache"
            cache.mkdir()
            current = CurrentPlaying("PLAY_REQUEST_ACCEPTED", True, True, "server",
                "a"*32, "b"*40, 1, "A.mkv", False, "OFF", False, "UNKNOWN",
                native_p4_media_key=media_key)
            live = [current]
            adapter = SignedP3ToOwner(verifier=SignedPlaybackVerifier(key), owner_root=root,
                read_verified_current_selection=lambda: self.fail("Reset must not authorize acquisition"))
            gateway = PairedActivation(device_secret=key, supplied={
                mk: AssumedEnglishSubtitle.from_supplied(media_key=mk, fmt="srt", source_bytes=raw)
                for mk in (media_key, other_key)})
            def activate(mk, nonce):
                return gateway.activate({"schema":"TTV-P4-ACTIVATE-V1", "media_key":mk,
                    "nonce":nonce, "auth":activation_request_mac(key,mk,nonce)})["session_id"]
            old, other = activate(media_key, "1"*32), activate(other_key,"2"*32)
            revoked = []
            wiring = SimpleNamespace(current=SimpleNamespace(read_reset=lambda: live[0]),
                signal=adapter, owner_root=root, p4_gateway=gateway,
                ready_registry=SimpleNamespace(invalidate_media=revoked.append))
            R2OwnerP3StatusComposition._bind_reset(wiring, SimpleNamespace(
                cache_root=cache, source_acquirer=None))
            fp = _fingerprint(current.server_id, current.torrent_hash, current.file_index)
            def reset(session, nonce):
                return adapter.on_wire(sign_synthetic_event(key, kind="VIEWER_RESET_REQUESTED",
                    tv_session_id=session, torrent_hash=current.torrent_hash,
                    file_index=current.file_index, sent_at_ms=10000, nonce=nonce), now_ms=10000)
            self.assertEqual(reset("f"*32, "3"*32).status, "HOLD")
            self.assertIsNone(history_scope(cache, fp))
            self.assertIsNotNone(gateway.feed_for(old))
            self.assertEqual(reset(current.tv_session_id, "4"*32).reason, "RESET_HISTORY_COMMITTED")
            self.assertIsNotNone(history_scope(cache, fp))
            self.assertIsNone(gateway.feed_for(old))
            self.assertIsNotNone(gateway.feed_for(other))
            self.assertEqual(revoked, [media_key])
            self.assertEqual(list((root / "inbox").glob("event-*.json")), [])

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


    def test_rejected_native_receipt_rotates_only_its_exact_catalog_pointer(self):
        from unittest.mock import patch

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            a = Media("server", "a" * 40, 1, "synthetic.mkv")
            b = Media("server", "b" * 40, 1, "synthetic.mkv")
            fa, fb = _fingerprint(*a.key), _fingerprint(*b.key)
            def subtitle(line):
                raw = b"1\n00:00:00,000 --> 00:00:01,000\n" + line + b"\n\n"
                return Asset(1, "en", "srt", raw, hashlib.sha256(raw).hexdigest(), 1)
            old, new = subtitle(b"previous"), subtitle(b"replacement")
            prior, other = write_private_cache(root, a, old), write_private_cache(root, b, old)
            replacement = write_private_cache(root, a, new)
            cat = DualSubtitleCatalog(root, native=True)
            excluded = False
            with patch("agy_v13_native_producer.native_cache_verified", return_value=True), \
                 patch("agy_v13_native_producer.owner_excluded_source",
                       side_effect=lambda root, media, sha: excluded and media.key == a.key and sha == old.sha256), \
                 patch("agy_v13_native_producer.rejected_source_namespace", return_value="c" * 64):
                cat.record(a, fa, "ai_en", old, prior, release_matched=True)
                cat.record(a, fa, "f3_en", old, prior, release_matched=True)
                cat.record(b, fb, "ai_en", old, other, release_matched=True)
                pointer = cat._index(fa, "ai_en")
                pointer_before = pointer.read_bytes()
                self.assertEqual(cat.read(a, fa, "ai_en").sha256, old.sha256)
                excluded = True
                self.assertIsNone(cat.read(a, fa, "ai_en"))
                self.assertIsNone(cat.read(a, fa, "f3_en"))
                self.assertEqual(cat.read(b, fb, "ai_en").sha256, old.sha256)
                with self.assertRaisesRegex(SubtitleApiError, "DUAL_NATIVE_SOURCE_REJECTED"):
                    cat.record(a, fa, "ai_en", old, prior, release_matched=True)
                for kind in ("ai_en", "f3_en"):
                    receipt = cat.record(a, fa, kind, new, replacement, release_matched=True)
                    self.assertEqual(cat.read(a, fa, kind), receipt)
                    self.assertEqual(cat.record(a, fa, kind, new, replacement, release_matched=True), receipt)
                self.assertEqual(pointer.read_bytes(), pointer_before)
                self.assertEqual(prior.read_bytes(), old.contents)


if __name__ == "__main__":
    unittest.main()
