"""Synthetic P3 verified EN -> existing P2 checkpoints -> P4 120/240.

No network socket, AGY/Google account, OpenSubtitles, TV or Windows task.
"""
from __future__ import annotations

from dataclasses import replace
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

_POC = Path(__file__).resolve().parent.parent
for _sibling in ("p2-aisub", "p3-vietsub-trigger"):
    _path = str(_POC / _sibling)
    if _path not in sys.path:
        sys.path.insert(0, _path)

from automatic_lean120_worker import AutomaticLean120Worker
from automatic_vietsub_flow import AutoResult
from cached_en_direct_handoff import CachedEnReceipt, prepare_local_translation_source
from lean120_api import load_profile
from matcher import Media
from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
from owner_r2_progressive_worker import R2ProgressiveWorker
from owner_selected_file_resolver import CurrentPlaying, _fingerprint
from p3_p4_media_key import p4_media_key
from p3_p4_ready_registry import P3ReadyRejected
from paired_activation import PairedActivation, activation_request_mac
from paired_activation import variant_activation_request_mac
from synthetic_mock_feed import synthetic_source_srt, decode_latest_test_only
from opensubtitles import Asset, write_private_cache
from dual_subtitle_catalog import DualSubtitleCatalog
from test_automatic_lean120_worker import FakeAntigravity


KEY = bytes(range(32))
MEDIA = Media("owner-test-profile", "a" * 40, 2,
              "Synthetic.Film.2017.1080p.BluRay-GRP.mkv")
SESSION = "b" * 32
FP = _fingerprint(MEDIA.server_profile_id, MEDIA.torrent_hash, MEDIA.file_index)
MEDIA_KEY = p4_media_key(MEDIA, vlc_selected=True)


class EmbeddedSdhCleanTests(unittest.TestCase):
    def test_source_backed_sound_and_mixed_dialogue(self):
        from owner_embedded_smart_seek import _sdh_projection_text
        clean = _sdh_projection_text
        self.assertIsNone(clean("[Engine revving]", "[tiếng động cơ rồ ga]"))
        self.assertEqual(clean("[door closes]\nGo now.", "[tiếng cửa đóng]\nĐi ngay."), "Đi ngay.")
        self.assertEqual(clean("(I mean it.)", "(Tôi nói thật.)"), "(Tôi nói thật.)")
        self.assertEqual(clean("I hear music.", "Tôi nghe thấy nhạc."), "Tôi nghe thấy nhạc.")
        self.assertEqual(clean("♪ I love you ♪", "♪ Anh yêu em ♪"), "♪ Anh yêu em ♪")
        self.assertEqual(clean("[engine revving] Go!", "Đi!"), "Đi!")
        self.assertEqual(clean("[engine revving] Go!", "[tiếng động cơ]"), "[tiếng động cơ]")

    def test_r2_extended_sdh_and_changed_annotation_shape(self):
        from owner_embedded_smart_seek import _sdh_projection_text as clean
        for source in ("[Suspenseful music intensifies]", "[Metal clanging]",
                       "[Both grunting]", "[Man speaking indistinctly]",
                       "[Distant voices]", "[Door rattling]"):
            with self.subTest(source=source):
                self.assertIsNone(clean(source, "[chú thích âm thanh]"))
        self.assertEqual(clean("[Metal clanging] Go now.",
            "[tiếng kim loại]\\n[âm thanh va chạm]\\nĐi ngay.".replace("\\n", "\n")),
            "Đi ngay.")
        self.assertEqual(clean("[Both grunting] (I mean it.) Go!",
            "[cả hai rên]\\n(Tôi nói thật.)\\nĐi!".replace("\\n", "\n")),
            "(Tôi nói thật.)\nĐi!")
        self.assertEqual(clean("[I hear music]", "[Tôi nghe thấy nhạc]"),
                         "[Tôi nghe thấy nhạc]")
        self.assertEqual(clean("[Don't stop breathing]", "[Đừng ngừng thở]"),
                         "[Đừng ngừng thở]")
        self.assertEqual(clean("(We are laughing.)", "(Chúng ta đang cười.)"),
                         "(Chúng ta đang cười.)")
        self.assertEqual(clean("[Metal clanging] Go!", "[tiếng kim loại]"),
                         "[tiếng kim loại]")
        self.assertEqual(clean("[Metal clanging] Go!", "<i>[tiếng kim loại]</i>\nĐi!"),
                         "Đi!")

    def test_r2_square_caption_convention_and_dialogue_protection(self):
        from owner_embedded_smart_seek import _sdh_projection_text as clean
        # Source-backed SDH stage notes need not use a known sound word.
        self.assertIsNone(clean("[MAN]", "[NGƯỜI ĐÀN ÔNG]"))
        self.assertIsNone(clean("[SPEAKS SPANISH]", "[NÓI TIẾNG TÂY BAN NHA]"))
        self.assertIsNone(clean("[FIGHT CONTINUES]", "[CUỘC ẨU ĐẢ TIẾP DIỄN]"))
        self.assertEqual(clean("[MAN] Keep moving.",
            "[NGƯỜI ĐÀN ÔNG]\nTiếp tục đi."), "Tiếp tục đi.")
        for en, vi in (
            ("[Play the song]", "[Phát bài hát đi]"),
            ("[What happened?]", "[Chuyện gì xảy ra?]"),
            ("[ON SCREEN: 2026]", "[TRÊN MÀN HÌNH: 2026]"),
            ("[Welcome to London]", "[Chào mừng đến London]"),
            ("[NO ENTRY]", "[CẤM VÀO]"),
            ("(Unknown words)", "(Từ không rõ)"),
        ):
            with self.subTest(source=en):
                self.assertEqual(clean(en, vi), vi)
        self.assertEqual(clean("[MAN] (I know.) Go!",
            "[NGƯỜI ĐÀN ÔNG]\n(Tôi biết.)\nĐi!"), "(Tôi biết.)\nĐi!")
        self.assertEqual(clean("[MAN] Go!", "[NGƯỜI ĐÀN ÔNG]"),
                         "[NGƯỜI ĐÀN ÔNG]")
        self.assertEqual(clean("[MAN] Wait here.",
            "[NGƯỜI ĐÀN ÔNG]\n[Tôi biết.]\nChờ ở đây."),
            "[Tôi biết.]\nChờ ở đây.")

    def test_r3_numbered_roles_do_not_override_numeric_dialogue(self):
        from owner_embedded_smart_seek import _sdh_projection_text as clean, _source_dialogue
        self.assertIsNone(clean("[MAN #2 GRUNTING]", "[NGƯỜI ĐÀN ÔNG SỐ 2 RÊN]"))
        self.assertIsNone(clean("[Woman 1 sighs]", "[Người phụ nữ 1 thở dài]"))
        self.assertEqual(clean("[MAN 2] Leave now.", "[NGƯỜI ĐÀN ÔNG 2] Rời đi ngay."), "Rời đi ngay.")
        self.assertEqual(_source_dialogue("[Man 2 gasps] Leave now."), "Leave now.")
        for source, vi in (("[Chapter 2]", "[Chương 2]"), ("[Room 101]", "[Phòng 101]"),
                           ("[Man 2: Stay here]", "[Người đàn ông 2: Ở đây]"),
                           ("[Do you have 2 dollars?]", "[Bạn có 2 đô la không?]")):
            with self.subTest(source=source):
                self.assertEqual(clean(source, vi), vi)
                self.assertEqual(_source_dialogue(source), source)

    def test_r3_described_roles_and_source_aligned_ordinals(self):
        from owner_embedded_smart_seek import _sdh_projection_text as clean, _source_dialogue
        for source in ("[Masked man 2 grunts softly]", "[Security guard 1 in Spanish]",
                       "[Man 2 pants, groans]", "[Man 2 clears throat]"):
            with self.subTest(source=source):
                self.assertIsNone(_source_dialogue(source))
        self.assertEqual(clean("[Masked man 2 grunts softly] Run.", "[Kẻ đeo mặt nạ 2 rên nhẹ] Chạy."), "Chạy.")
        self.assertEqual(clean("[Guard 1 groans] Run.", "[Kẻ gác cửa 1 rên]\n[tiếng rên]\nChạy."), "Chạy.")
        self.assertEqual(clean("[Man 2 grunts] Run.", "[Nhân vật 3]\nChạy."), "[Nhân vật 3]\nChạy.")
        self.assertEqual(_source_dialogue("[Tell man 2 to go]"), "[Tell man 2 to go]")
        self.assertEqual(_source_dialogue("[Man 2 says I know]"), "[Man 2 says I know]")
        self.assertEqual(_source_dialogue("[Chapter 2]"), "[Chapter 2]")
        self.assertEqual(clean("[Man 2 grunts] Run.", "[Bạn có 2 đô la không?] Chạy."), "[Bạn có 2 đô la không?] Chạy.")

    def test_projection_retains_raw_counts_and_exact_timestamps(self):
        from types import SimpleNamespace
        from unittest.mock import patch
        from cue_pipeline import Cue, render, parse_cues
        from owner_embedded_smart_seek import EmbeddedAggregate, clean_embedded_display
        raw = render((Cue(1, 0, 1000, "[tiếng động cơ]"),
                      Cue(2, 2000, 3000, "Đi!"),
                      Cue(3, 4000, 5000, "[tiếng cửa đóng]\nChờ tôi.")), "srt")
        aggregate = EmbeddedAggregate("a"*64, "b"*64, 6, (0,1,2), 3,
                                      hashlib.sha256(raw).hexdigest(), raw, ((0,1,2),))
        saved = SimpleNamespace(index=SimpleNamespace(source_language="en",
            source_fingerprint="a"*64, file_size=100))
        found={0:(0,1000,"[engine revving]"),1:(2000,3000,"Go!"),
               2:(4000,5000,"[door closes]\nWait for me.")}
        with patch("owner_embedded_smart_seek._validate_capture", return_value=found):
            clean=clean_embedded_display(saved, aggregate)
            self.assertEqual(clean.ordinals,(1,2))
            self.assertEqual(clean.voice_runs,((1,2),))
            self.assertTrue(clean.index_complete)
            self.assertEqual(clean.cleared_count,1)
            self.assertEqual([(c.start_ms,c.end_ms,c.text) for c in parse_cues(clean.payload,"srt")],
                             [(2000,3000,"Đi!"),(4000,5000,"Chờ tôi.")])
            self.assertEqual(aggregate.payload,raw)
            self.assertEqual(aggregate.ordinals,(0,1,2))
            only=replace(aggregate, ordinals=(0,), voice_runs=((0,),),
                         payload=render((Cue(1,0,1000,"[tiếng động cơ]"),),"srt"))
            self.assertIsNone(clean_embedded_display(saved, only))


class R2RollingTests(unittest.TestCase):
    def test_r3_new_segments_clean_en_and_legacy_receipts_replay(self):
        from owner_embedded_smart_seek import (
            EmbeddedIndex, EmbeddedCapture, save_capture, read_segments,
            prepare_segments, aggregate_segments, translate_segments,
            clean_embedded_display, _segment_from_capture, _segment_record,
            _checkpoint_dir, _validate_capture, pending_dialogue_ordinals,
        )
        from automatic_lean120_worker import _commit_new, _json_bytes
        from cue_pipeline import parse_cues
        texts = ("[MAN 1 GRUNTS]", "Wait.", "[MAN 2 PANTS]",
                 "[MAN 2] Go now.", "[Chapter 2]")
        idx = EmbeddedIndex(FP, 10000, 6, 1000000, 0, 10000,
                            "c"*64, tuple((i*2000,i*10,0) for i in range(len(texts))))
        saved = EmbeddedCapture(idx, tuple((i,i*2000,i*2000+1000,t)
            for i,t in enumerate(texts)), "SMART_SEEK_PARTIAL", len(texts))
        save_capture(self.cache, saved)
        legacy = _segment_from_capture(saved, _validate_capture(saved, FP, 10000),
                                       self.worker, 1, (0,1))
        path = _checkpoint_dir(self.cache, FP) / "segment-00001.json"
        _commit_new(path, _json_bytes(_segment_record(legacy)))
        self.worker.run_embedded_segment(legacy.handoff, continuation=False)
        committed = {p:p.read_bytes() for p in self.state.rglob("batch-*.json")}
        old = path.read_bytes()
        self.assertEqual(pending_dialogue_ordinals(saved,{0,1}),(3,4))
        plans = prepare_segments(self.cache, saved, self.worker, fast_start=True)
        self.assertEqual(plans[0],legacy)
        self.assertEqual(plans[1].ordinals,(3,4))
        self.assertTrue(plans[1].source_projected)
        self.assertEqual([c.text for c in parse_cues(plans[1].handoff.source_bytes,"srt")],
                         ["Go now.", "[Chapter 2]"])
        self.assertEqual(read_segments(self.cache,saved,self.worker),plans)
        ag = translate_segments(self.cache,saved,self.worker,fast_start=True)
        self.assertEqual(ag.ordinals,(0,1,3,4))
        self.assertEqual(ag.cleared_count,1)
        self.assertTrue(ag.index_complete)
        self.assertEqual(ag.source_projected_ordinals,(3,4))
        display = clean_embedded_display(saved,ag)
        self.assertEqual(display.ordinals,(1,3,4))
        self.assertTrue(display.index_complete)
        self.assertEqual(path.read_bytes(),old)
        self.assertTrue(committed)
        self.assertEqual(committed,{p:p.read_bytes() for p in committed})
        self.assertEqual(len(self.provider.calls),2)

    def test_composed_r2_recycles_authenticated_sessions_without_voice(self):
        from types import SimpleNamespace
        from unittest import mock
        from p3_owner_state_wiring import OwnerP3StatusComposition
        from p3_owner_state_wiring_r2 import compose_owner_redmi_status
        base = OwnerP3StatusComposition(
            handler=None, cache=None, current=SimpleNamespace(
                read_v3=lambda: self.current, _ts=lambda *_: None),
            signal=None, owner_root=self.root, private_media_root=self.root,
            locate_owner_pinned_files=lambda *_: None, p4_gateway=None, ingress=None)
        with mock.patch("p3_owner_state_wiring_r2._compose_r0", return_value=base), \
                mock.patch("p3_owner_state_wiring_r2.make_p3_p4_handler_r0"):
            wiring = compose_owner_redmi_status(
                paired_device_secret=KEY, enable_verified_vietsub_ready=True)
        self.assertIsNone(wiring.voiceover_lane)
        wiring.ready_registry.bind_existing_flow(self.flow)
        gateway = wiring.p4_gateway
        ids = []
        for n in range(1, 19):
            nonce = f"{n:032x}"
            reply = gateway.activate(dict(
                schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY,
                nonce=nonce, auth=activation_request_mac(KEY, MEDIA_KEY, nonce)))
            ids.append(reply["session_id"])
        self.assertTrue(gateway.refresh_for(ids[-1]))
        self.assertFalse(gateway.refresh_for(ids[0]))

    def test_vi_only_dual_ready_is_never_mislabelled_as_v1_ai(self):
        raw = synthetic_source_srt().replace(b"_EN_", b"_VI_")
        asset = Asset(55, "vi", "srt", raw, hashlib.sha256(raw).hexdigest(), 240)
        file = write_private_cache(self.cache, MEDIA, asset)
        DualSubtitleCatalog(self.cache).record(
            MEDIA, FP, "downloaded_vi", asset, file, release_matched=False)
        self.flow.dual_mode = True
        self.registry.register(
            media=MEDIA, source_fingerprint=FP, tv_session_id=SESSION,
            flow=self.flow, result=AutoResult("VI_READY", cue_count=240))
        self.assertIsNone(self.registry.resolve_ai_default(MEDIA_KEY))
        self.assertEqual(self.registry.resolve(MEDIA_KEY).source_language, "vi")
        gateway = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_vietsub_factory=self.registry.resolve_ai_default,
            authenticated_variant_factory=self.registry.resolve_variant)
        with self.assertRaisesRegex(ValueError, "P4_ASSUMED_SOURCE_MISSING"):
            gateway.activate(dict(
                schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY,
                nonce="5" * 32,
                auth=activation_request_mac(KEY, MEDIA_KEY, "5" * 32)))
        vi = gateway.activate(dict(
            schema="TTV-P4-ACTIVATE-V2", media_key=MEDIA_KEY,
            variant="downloaded_vi", nonce="6" * 32,
            auth=variant_activation_request_mac(KEY, MEDIA_KEY, "6" * 32,
                                               "downloaded_vi")))
        self.assertEqual(decode_latest_test_only(
            gateway.feed_for(vi["session_id"]))["translated_count"], 240)

    def test_opt_in_vi_option_is_independent_of_ai_progressive_feed(self):
        raw = synthetic_source_srt().replace(b"_EN_", b"_VI_")
        asset = Asset(55, "vi", "srt", raw, hashlib.sha256(raw).hexdigest(), 240)
        file = write_private_cache(self.cache, MEDIA, asset)
        DualSubtitleCatalog(self.cache).record(
            MEDIA, FP, "downloaded_vi", asset, file, release_matched=False)
        gateway = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_vietsub_factory=self.registry.resolve,
            authenticated_progressive_factory=self.registry.resolve_progressive,
            authenticated_variant_factory=self.registry.resolve_variant)
        ai = gateway.activate(dict(
            schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY,
            nonce="7" * 32, auth=activation_request_mac(KEY, MEDIA_KEY, "7" * 32)))
        self.assertIsNone(gateway.feed_for(ai["session_id"]).latest())
        option = gateway.activate(dict(
            schema="TTV-P4-ACTIVATE-V2", media_key=MEDIA_KEY,
            variant="downloaded_vi", nonce="8" * 32,
            auth=variant_activation_request_mac(KEY, MEDIA_KEY, "8" * 32, "downloaded_vi")))
        vi_feed = gateway.feed_for(option["session_id"])
        self.assertEqual(decode_latest_test_only(vi_feed)["translated_count"], 240)
        self.assertNotEqual(option["session_id"], ai["session_id"])
        self.assertNotEqual(option["source_sha256"], ai["source_sha256"])
        self.assertEqual(self.provider.calls, [])
        # A changed selected film cannot reuse A's downloaded VI receipt.
        self.current = replace(self.current, file_index=MEDIA.file_index + 1)
        with self.assertRaises(P3ReadyRejected):
            self.registry.resolve_variant(MEDIA_KEY, "downloaded_vi")

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.cache = self.root / "cache"
        self.cache.mkdir()
        self.state = self.root / "state"
        self.state.mkdir()
        raw = synthetic_source_srt()
        digest = hashlib.sha256(raw).hexdigest()
        self.source = self.cache / (digest + ".srt")
        self.source.write_bytes(raw)
        (self.cache / (".auto-source-" + FP + ".json")).write_text(
            json.dumps(dict(schema="TTV-LOCAL-AUTO-SOURCE-V1",
                            file=self.source.name, language="en",
                            sha256=digest, cues=240)))
        self.handoff = prepare_local_translation_source(
            CachedEnReceipt(self.source, digest, 240), private_root=self.cache)
        self.current = CurrentPlaying(
            kind="PLAY_REQUEST_ACCEPTED", attested=True, active=True,
            server_id=MEDIA.server_profile_id, tv_session_id=SESSION,
            torrent_hash=MEDIA.torrent_hash, file_index=MEDIA.file_index,
            video_name=MEDIA.filename, owner_auto_enabled=True,
            viewer_choice="REQUESTED", media_rights_approved=True,
            local_vi_state="ABSENT")
        self.registry = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current)
        self.p4 = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_vietsub_factory=self.registry.resolve,
            authenticated_progressive_factory=self.registry.resolve_progressive)
        profile = load_profile(
            Path(__file__).resolve().parent.parent / "p2-aisub" /
            "translator_profile.json")
        self.provider = FakeAntigravity()
        self.worker = R2ProgressiveWorker(existing=AutomaticLean120Worker(
            state_root=self.state, profile=profile, glossary={},
            runner=self.provider))
        self.flow = type("Flow", (), {"cache_root": self.cache,
                                       "worker": self.worker})()
        self.registry.bind_existing_flow(self.flow)

    def activate(self, nonce: str):
        request = dict(schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY,
                       nonce=nonce, auth=activation_request_mac(KEY, MEDIA_KEY, nonce))
        reply = self.p4.activate(request)
        return self.p4.feed_for(reply["session_id"])

    def run_worker(self, *, max_new_windows=None):
        def delivered(handoff, revision):
            self.registry.publish_worker_revision(
                media=MEDIA, source_fingerprint=FP, tv_session_id=SESSION,
                flow=self.flow, handoff=handoff, revision=revision)
        with self.worker.bind(delivered):
            return self.worker.run(
                self.handoff, max_new_windows=max_new_windows)


    def test_cached_rollup_presentation_offset_does_not_retranslate(self):
        from unittest.mock import patch
        from owner_selected_file_resolver import TorrServerSelectedFile
        old = self.activate("1"*32)
        self.run_worker(max_new_windows=1)
        old_wire = old.latest()
        calls = list(self.provider.calls)
        record = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, 10000)
        self.current = replace(self.current, selected_file=record)
        self.registry._embedded_selected = lambda *_: self.fail("extra TorrServer read")
        nonce = "2"*32
        request = dict(schema="TTV-P4-ACTIVATE-V1",media_key=MEDIA_KEY,nonce=nonce,
                       auth=activation_request_mac(KEY,MEDIA_KEY,nonce))
        with patch("agy_v13_native_producer.retained_presentation_offset", return_value=-24023) as correction:
            reply = self.p4.activate(request,presentation_offset=True)
        correction.assert_called_once_with(self.cache, MEDIA, source_sha=self.handoff.source_sha256, selected=record)
        self.assertEqual(reply["presentation_offset_ms"], -24023)
        self.assertEqual(reply["source_sha256"], self.handoff.source_sha256)
        self.assertEqual(json.loads(old_wire)["payload_sha256"],
                         json.loads(self.p4.feed_for(reply["session_id"]).latest())["payload_sha256"])
        self.assertEqual(old.latest(), old_wire)
        self.assertEqual(self.provider.calls, calls)

    def test_manual_embedded_pending_never_uses_ordinary_cached_feed(self):
        ordinary = self.activate("1"*32)
        self.run_worker(max_new_windows=1)
        self.assertIsNotNone(ordinary.latest())
        self.current = replace(self.current, source_mode="embedded")
        self.assertIsNone(self.registry.resolve_progressive(MEDIA_KEY))
        self.assertIsNone(self.registry.resolve_ai_default(MEDIA_KEY))
        self.assertFalse(self.p4.refresh_for(ordinary.session_id))

    def test_embedded_aggregate_signed_feed_restores_and_never_claims_full_film(self):
        self._exercise_embedded_aggregate(manual=False)

    def test_manual_embedded_aggregate_without_native_no_source(self):
        self._exercise_embedded_aggregate(manual=True)

    def test_manual_multilingual_aggregate_signed_p4_and_voice_resume(self):
        self._exercise_embedded_aggregate(manual=True, language="ja")

    def test_g1_multilingual_fallback_reuses_signed_p4(self):
        self._exercise_embedded_aggregate(manual=False, language="fr")

    def test_f3_embedded_precedes_old_external_cache_and_resumes_voice(self):
        self._exercise_embedded_aggregate(manual=False, flow3=True)

    def test_f3_multilingual_embedded_reuses_signed_p4(self):
        self._exercise_embedded_aggregate(manual=False, flow3=True, language="fr")

    def test_manual_pgs_sparse_ordinals_signed_p4_and_voice_resume(self):
        self._exercise_embedded_aggregate(manual=True, language="ja", bitmap=True)

    def test_dvd_sparse_playhead_continuation_reuses_prior_segment(self):
        from unittest.mock import Mock, patch
        from owner_embedded_smart_seek import (EmbeddedIndex, EmbeddedCapture,
            _dvd_fingerprint, save_capture, translate_segments, read_segments)
        from owner_selected_file_resolver import TorrServerSelectedFile
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from owner_torrserver_embedded_en import OwnerTorrServerEmbeddedEnglishReader
        from automatic_vietsub_flow import AutomaticVietsubFlow, AutoPermissions
        selected=TorrServerSelectedFile(MEDIA.file_index,MEDIA.filename,10000)
        idx=EmbeddedIndex(_dvd_fingerprint(FP),10000,4,1000000,0,10000,"c"*64,
            tuple((i*2000,i*10,0) for i in range(350)),bitmap_compression="dvd-zlib",dvd_codecprivate_sha256="d"*64)
        def snapshot(ordinals):
            return EmbeddedCapture(idx,tuple((i,i*2000,i*2000+1000,"Line %03d"%i) for i in ordinals),
                "SMART_SEEK_PARTIAL",len(ordinals),dvd_packet_hashes=tuple(format(i,"064x") for i in ordinals))
        first=snapshot((0,1,4,5,6,7));save_capture(self.cache,first)
        prior=translate_segments(self.cache,first,self.worker,fast_start=True)
        self.assertEqual(prior.ordinals,(0,1,4,5,6,7))
        oldplan=read_segments(self.cache,first,self.worker)[0]
        acquirer=Mock(side_effect=AssertionError("no acquisition"));acquirer.native_v13=True
        flow=AutomaticVietsubFlow(worker=self.worker,cache_root=self.cache,
            permissions=AutoPermissions(True,True),dual_mode=True,source_acquirer=acquirer)
        rdr=OwnerTorrServerEmbeddedEnglishReader(OwnerLocalTorrServer(MEDIA.server_profile_id,8090))
        flow.set_torrent_embedded_en(rdr)
        next_saved=snapshot((0,1,4,5,6,7,*range(200,208)))
        def capture(*args,**kwargs):
            self.assertEqual(kwargs["capture_limit"],8)
            self.assertEqual(kwargs["playback_position"],400000)
            save_capture(self.cache,next_saved);return next_saved
        with patch.object(rdr,"extract_warm",side_effect=capture):
            result=flow._embedded_step(MEDIA,FP,selected,lambda agg:None,
                manual_embedded=True,adaptive_playback=lambda:(400000,0.0))
        self.assertEqual((result.embedded_state,result.translated_cues),("PARTIAL",14))
        plans=read_segments(self.cache,next_saved,self.worker)
        self.assertEqual(plans[0],oldplan);self.assertEqual(plans[1].ordinals,tuple(range(200,208)))
        self.assertFalse(next_saved.index_complete)

    def test_ah04_ah05_manual_early_before_capture_and_signed_p4(self):
        self._exercise_adaptive_handoff(flow3=False)

    def test_ah04_ah05_f3_early_after_capture_and_signed_p4(self):
        self._exercise_adaptive_handoff(flow3=True)

    def test_ah04_ah05_early_unknown_effect_retains_claim_and_segment(self):
        self._exercise_adaptive_handoff(flow3=False, fail_early=True)

    def _exercise_adaptive_handoff(self, *, flow3, fail_early=False):
        from time import monotonic
        from types import SimpleNamespace
        from unittest.mock import Mock, patch
        from owner_embedded_smart_seek import (
            EmbeddedIndex, EmbeddedCapture, save_capture, read_segments,
            translate_segments, adaptive_membership, prepare_segments,
        )
        from owner_selected_file_resolver import TorrServerSelectedFile
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from p3_owner_state_wiring import OwnerP3StatusComposition
        from p3_owner_state_wiring_r2 import compose_owner_redmi_status
        from p3_redmi_current_state import SignedRedmiStateCache, sign_synthetic_state
        from p3_owner_current_redmi import OwnerCurrentRedmiReader
        from automatic_vietsub_flow import AutomaticVietsubFlow, AutoPermissions
        from voiceover_audio_lane import VoiceoverAudioLane
        mode = "f3" if flow3 else "embedded"
        choice = "F3_REQUESTED" if flow3 else "EMBEDDED_REQUESTED"
        self.current = replace(self.current, source_mode=mode)
        selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, 10000)
        index = EmbeddedIndex(FP, 10000, 7, 1000000, 0, 10000,
            "c"*64, tuple((i*2000, i*10, 0) for i in range(350)))
        def snap(n, omit=()):
            return EmbeddedCapture(index, tuple((i, i*2000, i*2000+1000, "Line %03d" % i)
                for i in range(n) if i not in omit), "SMART_SEEK_PARTIAL", n-len(omit))
        acquirer = Mock(side_effect=AssertionError("no acquisition"))
        acquirer.native_v13 = True
        flow = AutomaticVietsubFlow(worker=self.worker, cache_root=self.cache,
            permissions=AutoPermissions(True, True), dual_mode=True,
            source_acquirer=acquirer)
        def read_selected(*_):
            return selected
        read_selected.config = OwnerLocalTorrServer(MEDIA.server_profile_id, 8090)
        read_selected.profile_id = MEDIA.server_profile_id
        cache = SignedRedmiStateCache(KEY)
        reader = object.__new__(OwnerCurrentRedmiReader)
        reader._cache, reader._ts = cache, read_selected
        reader.read_v3 = lambda: self.current
        base = OwnerP3StatusComposition(handler=None, cache=cache, current=reader,
            signal=None, owner_root=self.root, private_media_root=self.root,
            locate_owner_pinned_files=lambda *_: None, p4_gateway=None, ingress=None)
        voice_consumer = Mock()
        with patch("p3_owner_state_wiring_r2._compose_r0", return_value=base), \
                patch("p3_owner_state_wiring_r2.make_p3_p4_handler_r0"):
            wiring = compose_owner_redmi_status(paired_device_secret=KEY,
                enable_verified_vietsub_ready=True, voiceover_lane=Mock(spec=VoiceoverAudioLane),
                voiceover_consumer=voice_consumer)
        processor = wiring.trusted_v3_factory(flow)
        initial_count = 128 if flow3 else 8
        continuation = 94 if flow3 else 30
        total_ready = initial_count + continuation
        start = snap(initial_count)
        save_capture(self.cache, start)
        # Manual checks fixed 8 -> 30; F3 keeps legacy adaptive 94. F3 retains
        # the prior full-batch fixture to cover the post-capture path.
        translate_segments(self.cache, start, self.worker, fast_start=True)
        original = read_segments(self.cache, start, self.worker)
        initial_calls = [8, 120] if flow3 else [8]
        self.assertEqual([len(p.ordinals) for p in original], initial_calls)
        frozen = {p: p.read_bytes() for p in self.cache.rglob("segment-*.json")}
        frozen.update({p: p.read_bytes() for p in self.state.rglob("batch-*.json")})
        self.assertEqual(self.worker.last_provider_window[0], original[-1].job)
        # Synthetic duration inputs to exercise the decision, not benchmark data.
        now = monotonic()
        previous_count = initial_calls[-1]
        self.worker.last_provider_window = (original[-1].job, previous_count,
                                           previous_count*8, 45000, now)
        flow._adaptive_capture = (FP, index.sha256, 120, 200000, now)
        # Exact production signed cache/reader, not a mocked decision result.
        def packet(seq, pos, *, session=SESSION, kind=choice, playing=True, buffering=False):
            sent = 1234567890000 + seq*3000
            return sign_synthetic_state(KEY, boot_id="a"*32, sequence=seq,
                kind="PLAY_REQUEST_ACCEPTED", tv_session_id=session,
                torrent_hash=MEDIA.torrent_hash, file_index=MEDIA.file_index,
                active=True, subtitle_choice=kind, sent_at_ms=sent,
                nonce=f"{seq:032x}", media_key=MEDIA_KEY,
                playback=(pos, playing, buffering, 0)), sent
        def receive(seq, pos, **kwargs):
            raw, sent = packet(seq, pos, **kwargs)
            cache.receive(raw, now_ms=sent, monotonic_s=now-3+(seq-1)*3)
        position = initial_count*2000 - 6000
        receive(1, position-3000)
        self.assertIsNone(reader.read_adaptive_playback(self.current, mode))
        receive(2, position)
        hint = lambda: reader.read_adaptive_playback(self.current, mode)
        self.assertIsNotNone(hint())
        self.assertIsNone(reader.read_adaptive_playback(replace(self.current, tv_session_id="d"*32), mode))
        self.assertIsNone(reader.read_adaptive_playback(self.current, "embedded" if flow3 else "f3"))
        ready = snap(total_ready)
        if not flow3:
            save_capture(self.cache, ready)
        coords = {"server_id": MEDIA.server_profile_id, "torrent_hash": MEDIA.torrent_hash,
                  "file_index": MEDIA.file_index, "source_mode": mode}
        def capture_step(*args, **kwargs):
            if not flow3:
                self.fail("already durable early batch must precede capture")
            # Actual signed advancing cache returns a float age above 15s.
            self.assertEqual(kwargs.get("playback_position"), position)
            save_capture(self.cache, ready)
            return ready
        with patch.object(flow.torrent_embedded_en, "extract_warm", side_effect=capture_step) as extract, \
                patch.object(flow.torrent_embedded_en, "inspect_english", side_effect=AssertionError("no re-probe")), \
                patch("automatic_vietsub_flow.monotonic", side_effect=[now, now+200, now, now, now] if flow3 else [now, now]):
            # F3 post-capture needs coherent synthetic elapsed time; only the
            # decision's local real clock checks age of evidence.
            if fail_early:
                from owner_session_bridge import enqueue_selected_media, poll_private_events
                self.provider.fail_on = len(initial_calls)+1
                event_id = enqueue_selected_media(MEDIA.filename, owner_root=self.root,
                    source_fingerprint=FP, tv_session_id=SESSION, authorized_selection=coords)
                lines = []
                self.assertEqual(poll_private_events(owner_root=self.root, processor=processor,
                    emit=lines.append), 1)
                self.assertIn("OWNER_BRIDGE_EVENT_BLOCKED_NO_RETRY", lines)
                folder = self.root / "inbox"
                self.assertTrue((folder / ("claim-"+event_id)).is_file())
                self.assertTrue((folder / ("event-"+event_id+".blocked")).is_file())
                plans = read_segments(self.cache, ready, self.worker)
                self.assertEqual(plans[:-1], original)
                self.assertEqual(plans[-1].ordinals, tuple(range(initial_count,total_ready)))
                inflight = self.state / plans[-1].job / "batch-0001.inflight"
                self.assertTrue(inflight.is_file())
                marker = inflight.read_bytes()
                self.assertFalse((inflight.parent / "batch-0001.json").exists())
                self.assertEqual(poll_private_events(owner_root=self.root, processor=processor,
                    emit=lines.append), 0)
                self.assertEqual(inflight.read_bytes(), marker)
                self.assertEqual([len(c) for c in self.provider.calls], initial_calls+[continuation])
                self.assertEqual({p:p.read_bytes() for p in frozen}, frozen)
                acquirer.assert_not_called()
                return
            outcome = processor.selected_media(MEDIA.filename, source_fingerprint=FP,
                tv_session_id=SESSION, embedded_resume_only=True, authorized_selection=coords)
        self.assertEqual(extract.call_count, 1 if flow3 else 0)
        self.assertEqual(outcome.translated_cues, total_ready)
        self.assertEqual(outcome.embedded_new_vi, continuation)
        self.assertEqual(outcome.embedded_new_en, continuation if flow3 else 0)
        self.assertEqual([len(c) for c in self.provider.calls], initial_calls+[continuation])
        plans = read_segments(self.cache, ready, self.worker)
        self.assertEqual(plans[:-1], original)
        self.assertEqual(plans[-1].ordinals, tuple(range(initial_count,total_ready)))
        self.assertEqual({p:p.read_bytes() for p in frozen}, frozen)
        p4 = wiring.p4_gateway
        nonce = "1"*32
        activation = p4.activate(dict(schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY,
            nonce=nonce, auth=activation_request_mac(KEY, MEDIA_KEY, nonce)))
        self.assertEqual(decode_latest_test_only(p4.feed_for(activation["session_id"]))["translated_count"], total_ready)
        self.assertTrue(p4.validate_voice_for(activation["session_id"], at_ms=initial_count*2000))
        self.assertEqual(len(self.provider.calls), len(initial_calls)+1)
        # A full group after the early split must not reset its cost budget.
        next_full = total_ready + 120
        later = snap(next_full+5)
        save_capture(self.cache, later)
        self.assertEqual(translate_segments(self.cache, later, self.worker, fast_start=True).ordinals,
                         tuple(range(next_full)))
        history = read_segments(self.cache, later, self.worker)
        self.assertEqual(history[:-1], plans)
        now = monotonic()
        self.worker.last_provider_window = (history[-1].job,120,960,45000,now)
        flow._adaptive_capture = (FP,index.sha256,120,200000,now)
        self.assertEqual(adaptive_membership(self.cache,later,self.worker,
            lambda:(next_full*2000,0),flow._adaptive_capture), ())
        self.assertEqual(prepare_segments(self.cache,later,self.worker,fast_start=True,
            early_ordinals=tuple(range(next_full,next_full+5))), history)
        self.assertEqual([len(c) for c in self.provider.calls],initial_calls+[continuation,120])
        acquirer.assert_not_called()

    def test_avd15_owner_overlap_failure_custody(self):
        from threading import Event
        from unittest.mock import Mock, patch
        from automatic_vietsub_flow import AutomaticVietsubFlow, AutoPermissions
        from owner_embedded_smart_seek import (
            EmbeddedIndex, EmbeddedCapture, SmartSeekUnavailable,
            save_capture, load_capture, aggregate_segments, read_segments,
        )
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from owner_torrserver_embedded_en import OwnerTorrServerEmbeddedEnglishReader
        from owner_selected_file_resolver import TorrServerSelectedFile
        profile = self.worker.profile
        selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, 10000)
        index = EmbeddedIndex(FP, 10000, 7, 1000000, 0, 10000, "c"*64,
                              tuple((i*2000,i*10,0) for i in range(188)))
        def snap(n):
            return EmbeddedCapture(index, tuple((i,i*2000,i*2000+1000,"Line %d"%i)
                for i in range(n)), "SMART_SEEK_PARTIAL", n)
        for case in ("provider_first", "capture_first", "capture_transient",
                     "capture_fatal", "provider_unknown", "serial", "continuous", "bounded", "stop_during_second"):
            with self.subTest(case=case), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                cache = root/"cache"
                save_capture(cache, snap(8))
                entered, captured, published = Event(), Event(), Event()
                fake = FakeAntigravity()
                def provider(cmd, **kwargs):
                    if case not in ("serial", "provider_first"):
                        self.assertTrue(captured.wait(5), "capture must finish first")
                    if case == "provider_unknown":
                        fake.fail_on = 1
                    return fake(cmd, **kwargs)
                worker = AutomaticLean120Worker(state_root=root/"p2", profile=profile,
                    glossary={}, runner=provider, first_window_cues=20,
                    parallel_batches=1 if case == "serial" else 3)
                flow = AutomaticVietsubFlow(worker=worker, cache_root=cache,
                    permissions=AutoPermissions(True, True), dual_mode=True,
                    source_acquirer=Mock(side_effect=AssertionError("no acquisition")))
                reader = OwnerTorrServerEmbeddedEnglishReader(
                    OwnerLocalTorrServer(MEDIA.server_profile_id,8090))
                flow.set_torrent_embedded_en(reader)
                counts = []
                def capture_next(*args, **kwargs):
                    if case in ("continuous", "bounded", "stop_during_second"):
                        step = len(counts)
                        self.assertEqual(kwargs["capture_limit"], 30-10*step if case in ("continuous","stop_during_second") else 30-5*step)
                        self.assertEqual("stop_capture" in kwargs, step > 0)
                        if step:
                            self.assertFalse(kwargs["stop_capture"]())
                        counts.append(step)
                        entered.set()
                        saved = snap(8+(10 if case in ("continuous","stop_during_second") else 5)*(step+1))
                        save_capture(cache,saved)
                        if step==2 or (step==1 and case=="stop_during_second"):
                            captured.set()
                        if step==1 and case=="stop_during_second":
                            self.assertTrue(published.wait(5), "VI must commit before second capture drains")
                            self.assertTrue(kwargs["stop_capture"]())
                        return saved
                    self.assertEqual(kwargs["capture_limit"],30)
                    self.assertTrue(kwargs["direct_ranges"])
                    entered.set()
                    try:
                        if case == "provider_first":
                            self.assertTrue(published.wait(5), "VI publish must precede drain")
                        if case == "capture_transient":
                            raise SmartSeekUnavailable("SMART_SEEK_RANGE_TIMEOUT")
                        if case == "capture_fatal":
                            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
                        saved = snap(38)
                        save_capture(cache,saved)
                        return saved
                    finally:
                        captured.set()
                def receive(revision):
                    self.assertEqual(revision.ordinals,tuple(range(8)))
                    if case != "serial":
                        self.assertTrue(entered.wait(5))
                    published.set()
                def step():
                    return flow._embedded_step(MEDIA, FP, selected, receive,
                                               manual_embedded=True)
                with patch.object(reader,"extract_warm",side_effect=capture_next) as extract:
                    if case == "provider_unknown":
                        with self.assertRaisesRegex(ValueError,"AGY_PROCESS_FAILED_RESULT_UNKNOWN"):
                            step()
                        latest = load_capture(cache,FP,10000)
                        self.assertEqual(len(latest.cues),38)
                        plan = read_segments(cache,latest,worker)[0]
                        folder = worker.state_root/plan.job
                        marker = folder/"batch-0001.inflight"
                        before = marker.read_bytes()
                        self.assertIsNone(aggregate_segments(cache,latest,worker))
                        self.assertFalse(published.is_set())
                        with self.assertRaisesRegex(ValueError,"UNCERTAIN"):
                            step()
                        self.assertEqual(marker.read_bytes(),before)
                        self.assertEqual(len(fake.calls),1)
                        self.assertEqual(extract.call_count,1)
                        continue
                    if case == "capture_fatal":
                        with self.assertRaisesRegex(SmartSeekUnavailable,"CHECKPOINT_IDENTITY"):
                            step()
                    else:
                        result = step()
                        self.assertEqual(result.translated_cues,8)
                        self.assertEqual(result.embedded_new_vi,8)
                        self.assertEqual(result.embedded_new_en,
                            30 if case in ("provider_first","capture_first","continuous") else 15 if case=="bounded" else 20 if case=="stop_during_second" else 0)
                        if case == "capture_transient":
                            self.assertEqual(result.embedded_reason,"SMART_SEEK_RANGE_TIMEOUT")
                    latest = load_capture(cache,FP,10000)
                    aggregate = aggregate_segments(cache,latest,worker)
                    self.assertEqual(aggregate.ordinals,tuple(range(8)))
                    plan = read_segments(cache,latest,worker)[0]
                    folder = worker.state_root/plan.job
                    self.assertTrue((folder/"batch-0001.json").is_file())
                    self.assertFalse((folder/"batch-0001.inflight").exists())
                    self.assertFalse((folder/"active.lock").exists())
                    self.assertTrue(published.is_set())
                    self.assertEqual(len(fake.calls),1)
                    self.assertEqual(extract.call_count,0 if case == "serial" else 3 if case in ("continuous","bounded") else 2 if case=="stop_during_second" else 1)
                    self.assertEqual(len(latest.cues),38 if case in
                        ("provider_first","capture_first","continuous") else 23 if case=="bounded" else 28 if case=="stop_during_second" else 8)

    def _exercise_embedded_aggregate(self, *, manual, flow3=False, language="en", bitmap=False):
        from owner_embedded_smart_seek import (
            EmbeddedIndex, EmbeddedCapture, save_capture, load_capture,
            load_manual_capture, _manual_fallback_fingerprint, _pgs_fingerprint,
        )
        from owner_selected_file_resolver import TorrServerSelectedFile
        from revision_delivery import SignedSubtitleOffer, PairedSubtitleReceiver
        from paired_activation import derive_session_secret
        from progressive_handoff import SubtitleRevision
        from dataclasses import replace
        from unittest.mock import patch, Mock
        from types import SimpleNamespace
        from automatic_vietsub_flow import AutomaticVietsubFlow, AutoPermissions
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from p3_owner_state_wiring import OwnerP3StatusComposition
        from p3_owner_state_wiring_r2 import compose_owner_redmi_status
        from voiceover_audio_lane import VoiceoverAudioLane
        from voiceover_revision import plan_voiceover, ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID
        import base64
        voice_lane = Mock(spec=VoiceoverAudioLane)
        voice_consumer = Mock()
        # Native R2 composition, not a manually injected registry/translator.
        # The retained source decision prevents another discovery call.
        acquirer = Mock(side_effect=AssertionError("no acquisition replay"))
        acquirer.native_v13 = True
        self.flow = AutomaticVietsubFlow(worker=self.worker, cache_root=self.cache,
            permissions=AutoPermissions(True, True), dual_mode=True,
            source_acquirer=acquirer)
        selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, 10000)
        capture_fp = _pgs_fingerprint(FP) if bitmap else (FP if language == "en" else _manual_fallback_fingerprint(FP))
        total = 25 if bitmap else 22
        index = EmbeddedIndex(capture_fp, 10000, 7, 1000000, 0, 10000,
                              "c"*64, tuple((i*2000,i*10,0) for i in range(total)),
                              source_language=language, bitmap_compression="zlib" if bitmap else None)
        def captured(ids):
            return EmbeddedCapture(index, tuple((i,i*2000,i*2000+1000,
                 ("Synthetic EN %d" if language == "en" else "日本語の台詞 %d") % i)
                 for i in ids), "SMART_SEEK_PARTIAL", len(ids),
                 cleared=((0,1,24) if len(ids)==22 else (0,1)) if bitmap else ())
        def read_selected(*_):
            return selected
        read_selected.config = OwnerLocalTorrServer(MEDIA.server_profile_id, 8090)
        base = OwnerP3StatusComposition(handler=None, cache=None,
            current=SimpleNamespace(read_v3=lambda: self.current, _ts=read_selected),
            signal=None, owner_root=self.root, private_media_root=self.root,
            locate_owner_pinned_files=lambda *_: None, p4_gateway=None, ingress=None)
        with patch("p3_owner_state_wiring_r2._compose_r0", return_value=base), \
                patch("p3_owner_state_wiring_r2.make_p3_p4_handler_r0"):
            wiring = compose_owner_redmi_status(paired_device_secret=KEY,
                enable_verified_vietsub_ready=True, voiceover_lane=voice_lane,
                voiceover_consumer=voice_consumer)
        processor = wiring.trusted_v3_factory(self.flow)
        if manual or flow3:
            self.current = replace(self.current, source_mode="f3" if flow3 else "embedded",
                                   local_vi_state="PRESENT" if flow3 else "ABSENT")
            # A real verified native external EN pointer must not win when
            # the user explicitly selected embedded EN.
            from agy_v13_browser_evidence import VERIFICATION_REVISION
            from agy_v13_native_producer import _job, _write
            raw = self.source.read_bytes()
            asset = Asset(0, "en", "srt", raw, hashlib.sha256(raw).hexdigest(), 240)
            job = _job(self.cache, MEDIA)
            job.mkdir(parents=True)
            _write(job / "verified.json", {"filename": MEDIA.filename,
                "sha256": asset.sha256, "cues": 240,
                "verification_revision": VERIFICATION_REVISION})
            external = DualSubtitleCatalog(self.cache, native=True)
            external.record(MEDIA, FP, "ai_en", asset, self.source, release_matched=True)
            self.assertEqual(external.read(MEDIA, FP, "ai_en").sha256, asset.sha256)
        self.assertIs(processor.flow.worker, self.worker)
        self.assertIs(processor.flow.torrent_embedded_en._config, read_selected.config)
        p4 = wiring.p4_gateway
        def step(capture, *, resume=False):
            def warm(media, *, selected, private_root, direct_ranges=False, multilingual=False,
                     allow_pgs=False, capture_limit=None, playback_position=None, stop_capture=None,
                     manual_text_index=False):
                self.assertEqual(direct_ranges, manual or flow3)
                self.assertTrue(multilingual)
                self.assertEqual(allow_pgs, manual)
                self.assertEqual(manual_text_index, manual)
                # Fixture intentionally returns a sparse/pre-captured snapshot.
                # Assert the actual new admission contract, including PGS fallback.
                if not (manual or flow3):
                    self.assertIsNone(capture_limit)
                elif not resume:
                    self.assertEqual(capture_limit, 8)
                elif bitmap:
                    self.assertIsNone(capture_limit)
                else:
                    self.assertEqual(capture_limit, 18)
                self.assertEqual(media.filename, MEDIA.filename)
                self.assertEqual(selected.id, MEDIA.file_index)
                self.assertEqual(private_root, self.cache)
                save_capture(private_root, capture)
                return capture
            with patch.object(self.flow.torrent_embedded_en, "extract_warm", side_effect=warm), \
                    patch.object(self.flow.torrent_embedded_en, "inspect_english", return_value="PRESENT"):
                if flow3 and resume:
                    self.flow.torrent_embedded_en.inspect_english.side_effect = AssertionError("no re-probe on resume")
                return processor.selected_media(MEDIA.filename, source_fingerprint=FP,
                    tv_session_id=SESSION, embedded_resume_only=resume,
                    **({"authorized_selection": {"server_id": MEDIA.server_profile_id,
                        "torrent_hash": MEDIA.torrent_hash, "file_index": MEDIA.file_index,
                        "source_mode": "f3" if flow3 else "embedded"}} if (manual or flow3) else {}))
        def activate(n):
            nonce = format(n, "032x")
            return p4.activate(dict(schema="TTV-P4-ACTIVATE-V1",media_key=MEDIA_KEY,
                nonce=nonce,auth=activation_request_mac(KEY,MEDIA_KEY,nonce)))
        def decode(feed):
            data=json.loads(feed.latest())
            return SignedSubtitleOffer(session_id=data["session_id"],media_key=data["media_key"],
                source_sha256=data["source_sha256"],version=data["version"],fmt=data["fmt"],
                translated_count=data["translated_count"],total_count=data["total_count"],
                last_end_ms=data["last_end_ms"],payload_sha256=data["payload_sha256"],
                payload=base64.b64decode(data["payload_b64"]),signature=data["signature"],
                coverage=data["coverage"])
        with patch("agy_v13_native_producer.retained_native_no_source", return_value=not (manual or flow3)) as proof:
            first = captured(range(2,22))
            outcome = step(first)
            if language != "en":
                self.assertIsNone(load_capture(self.cache, FP, selected.length))
                self.assertEqual(load_manual_capture(self.cache, FP, selected.length, allow_pgs=bitmap).index, index)
            startup_count = 8 if (manual or flow3) else 20
            self.assertEqual((outcome.embedded_state, outcome.translated_cues), ("PARTIAL", startup_count))
            a = activate(1)
            sid = a["session_id"]
            feed = p4.feed_for(sid)
            old = decode(feed)
            self.assertEqual((old.version,old.translated_count,old.total_count),
                             (startup_count,startup_count,total))
            self.assertEqual(json.loads(feed.latest())["schema"],"TTV-P4-LAN-REVISION-V2")
            voice_consumer.offer.assert_not_called()
            self.assertTrue(p4.validate_voice_for(sid, voice_id=ADAPTIVE_VOICE_ID, at_ms=4000))
            first_voice = voice_consumer.offer.call_args.args[0]
            old_units = plan_voiceover(first_voice, voice_id=ADAPTIVE_VOICE_ID).new_cues
            self.assertEqual(tuple(c.number for c in old_units), tuple(range(3, 3+startup_count)))
            self.assertTrue(p4.validate_voice_for(sid, voice_id=ADAPTIVE_VOICE_ID, at_ms=5000))
            voice_consumer.offer.assert_called_once()
            for at in (9000,14000,19000,23000):
                self.assertTrue(p4.validate_voice_for(sid,voice_id=ADAPTIVE_VOICE_ID,at_ms=at))
            voice_consumer.offer.assert_called_once()
            self.assertTrue(p4.validate_voice_for(sid,voice_id=ADAPTIVE_VOICE_ID,at_ms=24000))
            self.assertEqual(voice_consumer.offer.call_count,2)
            voice_consumer.request_media.assert_called_with(MEDIA_KEY,old.source_sha256,
                voice_id=ADAPTIVE_VOICE_ID,at_ms=24000)
            self.assertIs(voice_consumer.offer.call_args.args[0],first_voice)
            final = captured(range(2,24) if bitmap else range(22))
            outcome = step(final, resume=True)
            self.assertEqual((outcome.embedded_state, outcome.translated_cues), ("INDEX_TRANSLATED", 22))
            acquirer.assert_not_called()
            calls = list(self.provider.calls)
            with patch.object(self.worker, "run", side_effect=AssertionError("no provider")):
                self.assertTrue(p4.refresh_for(sid))
                new = decode(feed)
                self.assertEqual(new.source_sha256,old.source_sha256)
                self.assertEqual((new.version,new.translated_count,new.total_count),(22,22,total))
                self.assertFalse(SubtitleRevision(new.version,new.source_sha256,new.media_key,
                    new.fmt,new.translated_count,new.total_count,new.last_end_ms,
                    new.payload_sha256,new.payload,coverage=new.coverage).complete)
                # Signature authenticates the coverage mode, not merely bytes.
                receiver=PairedSubtitleReceiver(session_id=sid,media_key=MEDIA_KEY,
                    source_sha256=new.source_sha256,
                    pairing_secret=derive_session_secret(KEY,sid,MEDIA_KEY,new.source_sha256))
                args=dict(active_session=sid,active_media_key=MEDIA_KEY,
                    subtitles_choice="ON",engine="VLC",on_g2_apply=lambda *_: True)
                with self.assertRaisesRegex(ValueError,"AUTHENTICATION_FAILED"):
                    receiver.receive(replace(new,coverage="prefix"),**args)
                self.assertEqual(receiver.receive(old,**args),"APPLIED_TO_G2")
                self.assertEqual(receiver.receive(new,**args),"APPLIED_TO_G2")
                self.assertTrue(p4.validate_voice_for(sid, voice_id=ADAPTIVE_VOICE_ID, at_ms=5000))
                full_voice = voice_consumer.offer.call_args.args[0]
                recovered = plan_voiceover(full_voice, voice_id=ADAPTIVE_VOICE_ID,
                    completed_keys=tuple(c.tts_key for c in old_units))
                self.assertEqual(tuple(c.number for c in recovered.new_cues),
                                 tuple(range(3+startup_count,25)) if bitmap else (1, 2) + tuple(range(3+startup_count,23)))
                self.assertEqual(recovered.completed_count, startup_count)
                self.assertTrue(p4.validate_voice_for(sid, voice_id=HA_MY_VOICE_ID, at_ms=5000))
                self.assertNotEqual(plan_voiceover(full_voice, voice_id=HA_MY_VOICE_ID).new_cues[-1].tts_key,
                                    old_units[-1].tts_key)
                # A fresh session can reuse A without replay; old A scope is revoked.
                self.current=replace(self.current,tv_session_id="c"*32)
                reopened = activate(2)["session_id"]
                self.assertEqual(decode(p4.feed_for(reopened)).payload,new.payload)
                self.assertFalse(p4.refresh_for(sid))
                self.assertTrue(p4.validate_voice_for(reopened, voice_id=ADAPTIVE_VOICE_ID, at_ms=4000))
                self.current=replace(self.current,viewer_choice="OFF")
                self.assertFalse(p4.refresh_for(reopened))
                self.assertFalse(p4.validate_voice_for(reopened, voice_id=ADAPTIVE_VOICE_ID))
            self.assertEqual(self.provider.calls,calls)
            if manual or flow3:
                proof.assert_not_called()
                self.assertEqual(external.read(MEDIA, FP, "ai_en").sha256, asset.sha256)
                self.assertEqual(self.source.read_bytes(), raw)

    def _f3_complete_fixture(self, embedded_state, sidecars, *, language="en"):
        from unittest.mock import Mock
        from owner_selected_file_resolver import TorrServerSelectedFile
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from owner_torrserver_embedded_en import OwnerTorrServerEmbeddedEnglishReader
        from owner_torrserver_subs import OwnerTorrServerSubtitleReader
        from automatic_vietsub_flow import AutomaticVietsubFlow, AutoPermissions
        from agy_v13_native_producer import _job, _write
        from agy_v13_browser_evidence import VERIFICATION_REVISION
        raw = self.source.read_bytes()
        asset = Asset(0, language, "srt", raw, hashlib.sha256(raw).hexdigest(), 240)
        def acquire(media, root):
            self.assertEqual((media, root), (MEDIA, self.cache))
            job = _job(root, media)
            job.mkdir(parents=True)
            _write(job / "verified.json", {"filename": MEDIA.filename,
                "sha256": asset.sha256, "cues": 240,
                "verification_revision": VERIFICATION_REVISION,
                **({"language": language} if language != "en" else {})})
            return asset
        acquirer = Mock(side_effect=acquire)
        acquirer.native_v13 = True
        self.flow = AutomaticVietsubFlow(worker=self.worker, cache_root=self.cache,
            permissions=AutoPermissions(True, True), dual_mode=True,
            source_acquirer=acquirer)
        config = OwnerLocalTorrServer(MEDIA.server_profile_id, 8090)
        self.flow.set_torrent_embedded_en(OwnerTorrServerEmbeddedEnglishReader(config,
            probe=Mock(side_effect=AssertionError("no network"))))
        self.flow.torrent_embedded_en.inspect_english = Mock(return_value=embedded_state)
        transport = Mock(return_value=json.dumps(sidecars).encode())
        self.flow.set_torrent_sidecars(OwnerTorrServerSubtitleReader(config, transport=transport))
        self.flow.torrent_sidecars.download = Mock(return_value=asset)
        self.current = replace(self.current, source_mode="f3")
        selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, 10000)
        self.registry = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current,
            read_verified_torrserver_file=lambda *_: selected)
        self.registry.bind_existing_flow(self.flow)
        def run():
            with self.worker.bind(lambda handoff, revision:
                self.registry.publish_worker_revision(media=MEDIA, source_fingerprint=FP,
                    tv_session_id=SESSION, flow=self.flow, handoff=handoff, revision=revision)):
                return self.flow.selected_media(MEDIA.filename, source_fingerprint=FP,
                    verified_media=MEDIA, verified_selected_file=selected,
                    on_embedded_aggregate=lambda *_: None, flow3=True)
        return acquirer, asset, transport, run

    def test_f3_confirmed_absent_uses_existing_en_acquirer_once(self):
        acquirer, asset, transport, run = self._f3_complete_fixture("ABSENT", [])
        self.assertIsNone(self.registry.resolve_progressive(MEDIA_KEY))
        self.assertEqual(run().status, "VIETSUB_READY")
        acquirer.assert_called_once_with(MEDIA, self.cache)
        transport.assert_called_once()
        catalog = DualSubtitleCatalog(self.cache, native=True)
        chosen = catalog.read(MEDIA, FP, "f3_en")
        self.assertTrue(chosen.release_matched)
        self.assertEqual(chosen, replace(catalog.read(MEDIA, FP, "ai_en"), kind="f3_en"))
        self.assertEqual(self.registry.resolve_progressive(MEDIA_KEY).source_sha256, asset.sha256)
        calls = list(self.provider.calls)
        self.assertEqual(run().status, "VIETSUB_READY")
        acquirer.assert_called_once()
        transport.assert_called_once()
        self.assertEqual(self.provider.calls, calls)

    def test_f3_external_multilingual_source_preserves_language_and_resume(self):
        acquirer, asset, transport, run = self._f3_complete_fixture("ABSENT", [], language="ko")
        self.assertEqual(run().status, "VIETSUB_READY")
        acquirer.assert_called_once_with(MEDIA, self.cache)
        catalog = DualSubtitleCatalog(self.cache, native=True)
        self.assertEqual(catalog.read(MEDIA, FP, "ai_en").language, "ko")
        self.assertEqual(catalog.read(MEDIA, FP, "f3_en").language, "ko")
        source = self.registry._recover_handoff(self.flow, FP, MEDIA, source_mode="f3")
        self.assertEqual(source.source_language, "ko")
        self.assertEqual(source.source_sha256, asset.sha256)
        self.assertEqual(self.registry.resolve_progressive(MEDIA_KEY).source_sha256, asset.sha256)
        calls = list(self.provider.calls)
        self.assertTrue(calls)
        self.assertEqual(run().status, "VIETSUB_READY")
        self.assertEqual(self.provider.calls, calls)
        acquirer.assert_called_once()
        transport.assert_called_once()

    def test_f3_unknown_en_never_calls_opensubtitles(self):
        from owner_session_bridge import PreProviderTransient
        acquirer, _, _, run = self._f3_complete_fixture("UNKNOWN", [])
        with self.assertRaisesRegex(PreProviderTransient, "F3_EN_INVENTORY_UNAVAILABLE"):
            run()
        acquirer.assert_not_called()
        self.assertEqual(self.provider.calls, [])
        self.assertIsNone(self.registry.resolve_progressive(MEDIA_KEY))

    def test_f3_known_en_without_smart_seek_index_reuses_complete_extractor(self):
        from unittest.mock import Mock
        from owner_embedded_smart_seek import SmartSeekUnavailable
        acquirer, asset, transport, run = self._f3_complete_fixture("PRESENT", [])
        reader = self.flow.torrent_embedded_en
        reader.extract_warm = Mock(side_effect=SmartSeekUnavailable("SMART_SEEK_NO_INDEX_POINTS"))
        reader.extract = Mock(return_value=asset)
        self.assertEqual(run().status, "VIETSUB_READY")
        reader.extract.assert_called_once_with(MEDIA, private_root=self.cache)
        transport.assert_not_called()
        acquirer.assert_not_called()
        self.assertEqual(self.registry.resolve_progressive(MEDIA_KEY).source_sha256, asset.sha256)

    def test_f3_external_no_source_does_not_loop_to_embedded(self):
        from unittest.mock import Mock
        from agy_v13_native_producer import NativeTerminalNoSource
        acquirer, _, _, run = self._f3_complete_fixture("ABSENT", [])
        acquirer.side_effect = NativeTerminalNoSource("AGY_EN_NATIVE_NO_SOURCE")
        self.flow.torrent_embedded_en.extract_warm = Mock(side_effect=AssertionError("no embedded retry"))
        self.assertEqual(run().status, "REVIEW_REQUIRED")
        acquirer.assert_called_once()
        self.flow.torrent_embedded_en.extract_warm.assert_not_called()
        self.assertEqual(self.provider.calls, [])

    def test_f3_companion_en_reuses_same_lean120_and_p4(self):
        acquirer, asset, _, run = self._f3_complete_fixture("ABSENT", [
            {"index": 4, "name": "Synthetic.eng.srt", "format": "srt", "lang": "en"}])
        self.assertEqual(run().status, "VIETSUB_READY")
        acquirer.assert_not_called()
        catalog = DualSubtitleCatalog(self.cache, native=True)
        self.assertIsNone(catalog.read(MEDIA, FP, "ai_en"))
        chosen = catalog.read(MEDIA, FP, "f3_en")
        self.assertFalse(chosen.release_matched)
        self.assertEqual(self.registry.resolve_progressive(MEDIA_KEY).source_sha256, asset.sha256)
        self.flow.torrent_sidecars.download.assert_called_once()
        self.assertEqual(run().status, "VIETSUB_READY")
        self.flow.torrent_sidecars.download.assert_called_once()

    def test_first_120_available_before_full_240_with_one_p2_job(self):
        pending = self.activate("1" * 32)
        self.assertIsNone(pending.latest())  # P4 GET 204 before first batch.
        first = self.run_worker(max_new_windows=1)
        self.assertEqual((first.translated_count, first.complete), (120, False))
        self.assertFalse(list(self.state.rglob("vi-final.srt")))
        self.assertEqual(decode_latest_test_only(pending)["translated_count"], 120)
        first_feed = self.activate("2" * 32)
        wire = decode_latest_test_only(first_feed)
        self.assertEqual((wire["version"], wire["translated_count"],
                          wire["total_count"]), (1, 120, 240))
        self.assertEqual(wire["media_key"], MEDIA_KEY)
        self.assertNotEqual(self.handoff.media_key, MEDIA_KEY)
        second_feed = self.activate("3" * 32)
        finished = self.run_worker()
        self.assertTrue(finished.complete)
        self.assertEqual(len(self.provider.calls), 2)
        for feed in (pending, first_feed, second_feed):
            wire = decode_latest_test_only(feed)
            self.assertEqual((wire["version"], wire["translated_count"]), (2, 240))
            self.assertEqual(wire["source_sha256"], self.handoff.source_sha256)
        self.assertEqual(len(list(self.state.rglob("vi-final.srt"))), 1)
        self.assertFalse(list(self.state.rglob("batch-*.inflight")))

    def test_new_50_cue_first_checkpoint_recovers_into_p4_after_restart(self):
        self.worker = R2ProgressiveWorker(existing=AutomaticLean120Worker(
            state_root=self.state, profile=self.worker.profile, glossary={},
            runner=self.provider, first_window_cues=50))
        self.flow.worker = self.worker
        pending = self.activate("0" * 32)
        first = self.run_worker(max_new_windows=1)
        self.assertEqual(first.translated_count, 50)
        self.assertEqual(decode_latest_test_only(pending)["translated_count"], 50)
        fresh = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current)
        fresh.bind_existing_flow(self.flow)
        gateway = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_progressive_factory=fresh.resolve_progressive)
        nonce = "9" * 32
        reply = gateway.activate(dict(
            schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY,
            nonce=nonce, auth=activation_request_mac(KEY, MEDIA_KEY, nonce)))
        self.assertEqual(decode_latest_test_only(
            gateway.feed_for(reply["session_id"]))["translated_count"], 50)
        self.assertEqual(len(self.provider.calls), 1)

    def test_new_first_window_inflight_is_pending_not_false_p4_failure(self):
        from automatic_lean120_worker import _job_fingerprint
        self.worker = R2ProgressiveWorker(existing=AutomaticLean120Worker(
            state_root=self.state, profile=self.worker.profile, glossary={},
            runner=self.provider, first_window_cues=50))
        self.flow.worker = self.worker
        digest = _job_fingerprint(
            self.handoff, self.worker.profile, self.worker.glossary)
        folder = self.state / digest
        folder.mkdir()
        (folder / "batch-0001.inflight").write_text("synthetic active")
        self.assertIsNone(self.activate("a" * 32).latest())
        self.assertEqual(self.provider.calls, [])

    def test_signed_tv_native_key_overrides_different_owner_profile(self):
        """A P3 request can translate yet P4 fail when aliases differ."""
        tv_media = Media("tv-profile-alias", MEDIA.torrent_hash,
                         MEDIA.file_index, MEDIA.filename)
        tv_key = p4_media_key(tv_media, vlc_selected=True)
        self.assertNotEqual(tv_key, MEDIA_KEY)
        self.current = replace(self.current, native_p4_media_key=tv_key)
        native_gateway = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_vietsub_factory=self.registry.resolve,
            authenticated_progressive_factory=self.registry.resolve_progressive)
        def activate(key, nonce):
            return native_gateway.activate(dict(
                schema="TTV-P4-ACTIVATE-V1", media_key=key, nonce=nonce,
                auth=activation_request_mac(KEY, key, nonce)))
        with self.assertRaises(P3ReadyRejected):
            activate(MEDIA_KEY, "1" * 32)
        accepted = activate(tv_key, "2" * 32)
        feed = native_gateway.feed_for(accepted["session_id"])
        self.assertIsNone(feed.latest())
        self.run_worker(max_new_windows=1)
        first = decode_latest_test_only(feed)
        self.assertEqual((first["media_key"], first["translated_count"]),
                         (tv_key, 120))
        self.run_worker()
        self.assertEqual(decode_latest_test_only(feed)["translated_count"], 240)
        self.assertEqual(len(self.provider.calls), 2)

    def test_off_or_changed_session_cannot_receive_next_revision(self):
        self.run_worker(max_new_windows=1)
        feed = self.activate("4" * 32)
        self.current = replace(self.current, viewer_choice="OFF")
        with self.assertRaises(P3ReadyRejected):
            self.activate("5" * 32)
        self.run_worker()
        self.assertEqual(decode_latest_test_only(feed)["translated_count"], 120)
        self.assertEqual(len(self.provider.calls), 2)
        self.current = replace(self.current, viewer_choice="REQUESTED",
                               tv_session_id="c" * 32)
        resumed = self.activate("6" * 32)
        self.assertEqual(decode_latest_test_only(resumed)["translated_count"], 240)
        self.assertEqual(decode_latest_test_only(feed)["translated_count"], 120)
        self.assertEqual(len(self.provider.calls), 2)

    def test_changed_private_source_is_not_served(self):
        self.run_worker(max_new_windows=1)
        self.source.write_bytes(b"tampered")
        with self.assertRaises(P3ReadyRejected):
            self.activate("7" * 32)

    def test_delivery_callback_failure_preserves_checkpoint_without_retry(self):
        with self.worker.bind(lambda _h, _r: (_ for _ in ()).throw(
                ValueError("TV_OFF"))):
            first = self.worker.run(self.handoff, max_new_windows=1)
        self.assertEqual(first.translated_count, 120)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertTrue(list(self.state.rglob("batch-0001.json")))
        self.assertFalse(list(self.state.rglob("batch-*.inflight")))
        self.run_worker()
        self.assertEqual(len(self.provider.calls), 2)

    def test_failed_callback_can_recover_latest_without_provider(self):
        with self.worker.bind(lambda _h, _r: (_ for _ in ()).throw(
                ValueError("TV_UNAVAILABLE"))):
            self.worker.run(self.handoff, max_new_windows=1)
        self.assertEqual(len(self.provider.calls), 1)
        # Simulates the old in-memory registry being lost at Owner restart.
        fresh = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current)
        fresh.bind_existing_flow(self.flow)
        gateway = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_vietsub_factory=fresh.resolve,
            authenticated_progressive_factory=fresh.resolve_progressive)
        nonce = "8" * 32
        reply = gateway.activate(dict(
            schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY, nonce=nonce,
            auth=activation_request_mac(KEY, MEDIA_KEY, nonce)))
        self.assertEqual(decode_latest_test_only(
            gateway.feed_for(reply["session_id"]))["translated_count"], 120)
        self.assertEqual(len(self.provider.calls), 1)

    def test_inflight_next_batch_does_not_hide_last_verified_checkpoint(self):
        self.run_worker(max_new_windows=1)
        job, = [x for x in self.state.iterdir() if x.is_dir()]
        (job / "batch-0002.inflight").write_text("unresolved")
        fresh = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current)
        fresh.bind_existing_flow(self.flow)
        gateway = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_progressive_factory=fresh.resolve_progressive)
        nonce = "9" * 32
        reply = gateway.activate(dict(
            schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY, nonce=nonce,
            auth=activation_request_mac(KEY, MEDIA_KEY, nonce)))
        self.assertEqual(decode_latest_test_only(
            gateway.feed_for(reply["session_id"]))["translated_count"], 120)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertTrue((job / "batch-0002.inflight").is_file())

    def test_later_failed_callback_is_replayed_on_next_p4_activation(self):
        self.run_worker(max_new_windows=1)
        first_feed = self.activate("d" * 32)
        self.assertEqual(decode_latest_test_only(first_feed)["version"], 1)
        with self.worker.bind(lambda _h, _r: (_ for _ in ()).throw(
                RuntimeError("TV_LOST_WHILE_PROVIDER_CONTINUED"))):
            self.worker.run(self.handoff)
        self.assertEqual(len(self.provider.calls), 2)
        self.assertEqual(decode_latest_test_only(first_feed)["version"], 1)
        # The already paired TV keeps polling the SAME P4 session, not a
        # second activation; its read replays the verified batch from disk.
        self.assertTrue(self.p4.refresh_for(first_feed.session_id))
        self.assertEqual(decode_latest_test_only(first_feed)["version"], 2)
        reconnected = self.activate("e" * 32)
        self.assertEqual(decode_latest_test_only(reconnected)["version"], 2)
        self.assertEqual(len(self.provider.calls), 2)

    def test_g1_recycles_old_subscriber_without_voice_lane(self):
        self.run_worker(max_new_windows=1)
        feeds = [self.activate(f"{n:032x}") for n in range(1, 10)]
        self.assertFalse(self.p4.refresh_for(feeds[0].session_id))
        self.assertTrue(self.p4.refresh_for(feeds[-1].session_id))
        self.run_worker()
        self.assertEqual(decode_latest_test_only(feeds[-1])["version"], 2)
        self.assertEqual(len(self.provider.calls), 2)

    def test_g1_recycles_old_registry_entry_without_voice_lane(self):
        self.activate("1" * 32)
        receipt = self.registry._rolling.pop(MEDIA_KEY)
        # Seed the bounded in-memory registry with retired media keys.
        for n in range(16):
            key = "media." + f"{n:064x}"
            self.registry._rolling[key] = replace(receipt, media_key=key, feeds=[])
        fresh = self.activate("2" * 32)
        self.assertEqual(len(self.registry._rolling), 16)
        self.assertIn(MEDIA_KEY, self.registry._rolling)
        self.assertTrue(self.p4.refresh_for(fresh.session_id))
        self.assertEqual(len(self.provider.calls), 0)
        self.run_worker(max_new_windows=1)
        self.assertEqual(decode_latest_test_only(fresh)["version"], 1)

    def test_p4_read_refuses_off_after_previous_successful_activation(self):
        self.run_worker(max_new_windows=1)
        feed = self.activate("f" * 32)
        self.assertTrue(self.p4.refresh_for(feed.session_id))
        self.current = replace(self.current, viewer_choice="OFF")
        self.assertFalse(self.p4.refresh_for(feed.session_id))
        self.assertEqual(len(self.provider.calls), 1)

    def test_p4_restores_prefix_while_rollback_worker_refuses_alternate_route(self):
        partial = self.run_worker(max_new_windows=1)
        job = self.worker.job_fingerprint(self.handoff)
        folder = self.worker.state_root / job
        route = folder / "execution-route.json"
        route.write_bytes(json.dumps({"schema": "TTV-P2-LEAN120-EXECUTION-ROUTE-V1",
            "job": job, "provider": "antigravity", "model": "claude-sonnet-5-5-medium",
            "thinking_level": "medium"}, sort_keys=True, separators=(",", ":")).encode())
        (folder / "execution-route-anchor.json").write_bytes(json.dumps({
            "schema": "TTV-P2-LEAN120-EXECUTION-ANCHOR-V1", "job": job,
            "route_sha256": hashlib.sha256(route.read_bytes()).hexdigest(),
        }, sort_keys=True, separators=(",", ":")).encode())
        with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNSUPPORTED"):
            self.run_worker()
        before = {p.name: p.read_bytes() for p in folder.iterdir()}
        self.registry._rolling.clear()
        feed = self.activate("a" * 32)
        self.assertTrue(self.p4.refresh_for(feed.session_id))
        self.assertEqual(decode_latest_test_only(feed)["version"], partial.version)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertEqual({p.name: p.read_bytes() for p in folder.iterdir()}, before)

    def test_restored_checkpoint_obeys_off_and_source_integrity(self):
        self.run_worker(max_new_windows=1)
        self.registry._rolling.clear()  # Loss of in-memory delivery pointers.
        self.current = replace(self.current, viewer_choice="OFF")
        with self.assertRaises(P3ReadyRejected):
            self.activate("a" * 32)
        self.current = replace(self.current, viewer_choice="REQUESTED")
        self.source.write_bytes(b"tampered")
        with self.assertRaises(P3ReadyRejected):
            self.activate("b" * 32)
        self.assertEqual(len(self.provider.calls), 1)

    def test_pending_feed_on_fresh_owner_does_not_start_translation(self):
        fresh = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current)
        fresh.bind_existing_flow(self.flow)
        gateway = PairedActivation(
            device_secret=KEY, supplied={},
            authenticated_progressive_factory=fresh.resolve_progressive)
        nonce = "c" * 32
        reply = gateway.activate(dict(
            schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY, nonce=nonce,
            auth=activation_request_mac(KEY, MEDIA_KEY, nonce)))
        feed = gateway.feed_for(reply["session_id"])
        self.assertIsNone(feed.latest())
        self.assertTrue(gateway.refresh_for(reply["session_id"]))
        self.assertEqual(len(self.provider.calls), 0)
        # Only the existing worker starts through the original Owner event.
        with self.worker.bind(lambda handoff, revision:
                fresh.publish_worker_revision(
                    media=MEDIA, source_fingerprint=FP, tv_session_id=SESSION,
                    flow=self.flow, handoff=handoff, revision=revision)):
            self.worker.run(self.handoff, max_new_windows=1)
        self.assertEqual(decode_latest_test_only(feed)["translated_count"], 120)
        self.assertEqual(len(self.provider.calls), 1)

    def test_p4_diagnoses_media_key_mismatch_without_starting_provider(self):
        statuses = []
        registry = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current,
            on_status=statuses.append)
        registry.bind_existing_flow(self.flow)
        wrong = Media("another-tv-profile", MEDIA.torrent_hash,
                      MEDIA.file_index, MEDIA.filename)
        self.assertIsNone(registry.resolve_progressive(
            p4_media_key(wrong, vlc_selected=True)))
        self.assertEqual(statuses[-1], "MEDIA_KEY_MISMATCH")
        self.assertNotIn("ROLLING_FEED_MISSING", statuses)
        self.assertEqual(len(self.provider.calls), 0)

    def test_native_p4_refuses_legacy_index_and_unproven_dual(self):
        from agy_v13_browser_evidence import make_v13_acquirer
        self.flow.source_acquirer = make_v13_acquirer(lambda *_: None)
        self.assertIsNone(self.registry._recover_handoff(self.flow, FP, MEDIA))
        raw = self.source.read_bytes()
        asset = Asset(0, "en", "srt", raw, hashlib.sha256(raw).hexdigest(), 240)
        DualSubtitleCatalog(self.cache).record(MEDIA, FP, "ai_en", asset, self.source, release_matched=True)
        self.assertIsNone(self.registry._recover_handoff(self.flow, FP, MEDIA))
        self.assertEqual(self.provider.calls, [])

    def test_native_multilingual_catalog_to_rolling_and_final(self):
        from agy_v13_browser_evidence import make_v13_acquirer, VERIFICATION_REVISION
        from agy_v13_native_producer import _job, _write
        self.flow.source_acquirer = make_v13_acquirer(lambda *_: None)
        self.flow.dual_mode = True
        raw = self.source.read_bytes().replace(b"_EN_", b"_FR_")
        asset = Asset(0, "fr", "srt", raw, hashlib.sha256(raw).hexdigest(), 240)
        file = write_private_cache(self.cache, MEDIA, asset)
        job = _job(self.cache, MEDIA)
        job.mkdir(parents=True)
        _write(job / "verified.json", {"filename": MEDIA.filename, "sha256": asset.sha256,
              "cues": asset.cues, "verification_revision": VERIFICATION_REVISION,
              "language": "fr"})
        receipt = DualSubtitleCatalog(self.cache, native=True).record(
            MEDIA, FP, "ai_en", asset, file, release_matched=True)
        self.assertEqual(receipt.language, "fr")
        self.handoff = self.registry._recover_handoff(self.flow, FP, MEDIA)
        self.assertEqual(self.handoff.source_language, "fr")
        self.assertEqual(self.handoff.source_bytes, raw)
        feed = self.activate("1" * 32)
        self.assertIsNone(feed.latest())
        result = self.run_worker()
        self.assertTrue(result.complete)
        self.assertEqual(decode_latest_test_only(feed)["translated_count"], 240)
        calls = list(self.provider.calls)
        self.registry.register(media=MEDIA, source_fingerprint=FP, tv_session_id=SESSION,
            flow=self.flow, result=AutoResult("VIETSUB_READY", cue_count=240, translated_cues=240))
        ready = self.registry.resolve_ai_default(MEDIA_KEY)
        self.assertEqual(ready.source_language, "fr")
        self.assertEqual(ready.payload, result.payload)
        restored = self.registry._recover_handoff(self.flow, FP, MEDIA)
        self.assertEqual(restored, self.handoff)
        self.run_worker()
        self.assertEqual(self.provider.calls, calls)

    def test_native_p4_uses_active_pointer_for_rolling_and_completed_source(self):
        from agy_v13_browser_evidence import make_v13_acquirer, VERIFICATION_REVISION
        from agy_v13_native_producer import _job, _write
        self.flow.source_acquirer = make_v13_acquirer(lambda *_: None)
        self.flow.dual_mode = True
        raw = self.source.read_bytes()
        legacy = Asset(0, "en", "srt", raw, hashlib.sha256(raw).hexdigest(), 240)
        catalog = DualSubtitleCatalog(self.cache)
        catalog.record(MEDIA, FP, "ai_en", legacy, self.source, release_matched=True)
        old = catalog._index(FP, "ai_en").read_bytes()
        new_raw = raw.replace(b"_EN_", b"_NEW_EN_")
        self.assertNotEqual(raw, new_raw)
        asset = Asset(0, "en", "srt", new_raw, hashlib.sha256(new_raw).hexdigest(), 240)
        file = write_private_cache(self.cache, MEDIA, asset)
        job = _job(self.cache, MEDIA)
        job.mkdir(parents=True)
        _write(job / "verified.json", {"filename": MEDIA.filename, "sha256": asset.sha256, "cues": 240,
                                      "verification_revision": VERIFICATION_REVISION})
        DualSubtitleCatalog(self.cache, native=True).record(MEDIA, FP, "ai_en", asset, file, release_matched=True)
        handoff = self.registry._recover_handoff(self.flow, FP, MEDIA)
        self.assertEqual(handoff.source_sha256, asset.sha256)
        source = self.registry._source(flow=self.flow, fingerprint=FP, media=MEDIA,
            result=AutoResult("VIETSUB_READY", cue_count=240, translated_cues=240))
        self.assertEqual(source[2], asset.sha256)
        self.assertEqual(catalog._index(FP, "ai_en").read_bytes(), old)
        self.assertEqual(self.source.read_bytes(), raw)
        self.assertEqual(self.provider.calls, [])

    def test_p4_diagnoses_no_index_and_pending_checkpoint_without_replay(self):
        statuses = []
        registry = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current,
            on_status=statuses.append)
        registry.bind_existing_flow(self.flow)
        index = self.cache / (".auto-source-" + FP + ".json")
        saved = index.read_bytes()
        index.unlink()
        self.assertIsNone(registry.resolve_progressive(MEDIA_KEY))
        self.assertEqual(statuses[-1], "EN_INDEX_NOT_READY")
        index.write_bytes(saved)
        self.assertIsNotNone(registry.resolve_progressive(MEDIA_KEY))
        self.assertIn("P2_CHECKPOINT_PENDING", statuses)
        self.assertEqual(len(self.provider.calls), 0)

    def test_vi_ready_source_index_falls_through_to_verified_vi_p4(self):
        """Real incident: VI_READY cache must not enter EN-only rolling restore."""
        index = self.cache / (".auto-source-" + FP + ".json")
        entry = json.loads(index.read_text())
        entry["language"] = "vi"
        index.write_text(json.dumps(entry))
        self.assertEqual(self.registry.register(
            media=MEDIA, source_fingerprint=FP, tv_session_id=SESSION,
            flow=self.flow, result=AutoResult("VI_READY", cue_count=240)), MEDIA_KEY)
        statuses = []
        self.registry._on_status = statuses.append
        reply = self.p4.activate(dict(
            schema="TTV-P4-ACTIVATE-V1", media_key=MEDIA_KEY,
            nonce="a" * 32, auth=activation_request_mac(KEY, MEDIA_KEY, "a" * 32)))
        feed = self.p4.feed_for(reply["session_id"])
        latest = decode_latest_test_only(feed)
        self.assertEqual((latest["translated_count"], latest["total_count"]), (240, 240))
        self.assertIn("EN_INDEX_NOT_READY", statuses)
        self.assertEqual(len(self.provider.calls), 0)

    def test_invalid_language_index_still_rejected(self):
        index = self.cache / (".auto-source-" + FP + ".json")
        entry = json.loads(index.read_text())
        entry["language"] = "fr"
        index.write_text(json.dumps(entry))
        with self.assertRaisesRegex(P3ReadyRejected, "P4_ROLLING_SOURCE_RECEIPT_INVALID"):
            self.registry.resolve_progressive(MEDIA_KEY)

    def test_p4_diagnostic_callback_cannot_block_existing_feed(self):
        def broken_sink(_code):
            raise RuntimeError("synthetic diagnostic sink failed")
        registry = R2OwnerProgressiveRegistry(
            read_verified_current_playback=lambda: self.current,
            on_status=broken_sink)
        registry.bind_existing_flow(self.flow)
        self.assertIsNotNone(registry.resolve_progressive(MEDIA_KEY))
        self.assertEqual(len(self.provider.calls), 0)


if __name__ == "__main__":
    unittest.main()
