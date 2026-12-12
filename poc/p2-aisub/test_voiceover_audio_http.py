"""One-LAN-listener signed VieNeu manifest/WAV integration, no sockets or SDK.

Tests the original PairedHandler HTTP seam: auth, actual WAV bytes, active
TV recheck, replay isolation, wrong film, cursor, and caption-only fallback.
"""
from __future__ import annotations

import hashlib
import hmac
from io import BytesIO
import json
from pathlib import Path
import tempfile
import unittest

from assumed_source_handoff import AssumedEnglishSubtitle
from cue_pipeline import Cue, render
from paired_activation import (
    PairedActivation, AuthenticatedProgressiveSource,
    activation_request_mac, derive_session_secret, make_paired_handler,
)
from voiceover_audio_lane import VoiceoverAudioLane
from voiceover_audio_store import VoiceoverWavStore
from voiceover_revision import plan_voiceover, HA_MY_VOICE_ID
from voiceover_signed_offer import SignedVoiceoverOffer, PairedVoiceoverReceiver
from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID

MEDIA = "media." + "a" * 64
OTHER_MEDIA = "media." + "b" * 64
MASTER = bytes(range(32))


class Revision:
    def __init__(self, media_key: str, source_sha256: str):
        self.version = 1
        self.media_key = media_key
        self.source_sha256 = source_sha256
        self.fmt = "srt"
        self.translated_count = 1
        self.total_count = 12
        self.last_end_ms = 1500
        self.payload = render((Cue(1, 0, 1500, "Thuyết minh phim"),), "srt")
        self.sha256 = hashlib.sha256(self.payload).hexdigest()


class PairedAudioLaneTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.store = VoiceoverWavStore(Path(temp.name).resolve())
        self.lane = VoiceoverAudioLane(store=self.store)
        self.enabled = True
        source = AssumedEnglishSubtitle.from_supplied(
            media_key=MEDIA, fmt="srt",
            source_bytes=b"1\n00:00:00,000 --> 00:00:01,500\nEnglish\n")
        self.source_sha = source.source_sha256
        def refresh():
            if not self.enabled:
                raise ValueError("TV_OFF_OR_OTHER")
        self.gateway = PairedActivation(
            device_secret=MASTER, supplied={},
            authenticated_progressive_factory=lambda media:
                AuthenticatedProgressiveSource(
                    media, self.source_sha, lambda feed: None,
                    refresh=refresh,
                ))
        self.active = self.gateway.activate({
            "schema": "TTV-P4-ACTIVATE-V1", "media_key": MEDIA,
            "nonce": "a" * 32,
            "auth": activation_request_mac(MASTER, MEDIA, "a" * 32),
        })
        self.sid = self.active["session_id"]
        self.secret = derive_session_secret(MASTER, self.sid, MEDIA, self.source_sha)
        self.revision = Revision(MEDIA, self.source_sha)
        self.cue = plan_voiceover(
            self.revision, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues[0]
        self.receipt, _ = self.store.synthesize(
            self.cue, [[0.0] * 480, [0.1] * 960])
        self.lane.on_audio_ready(self.revision, self.cue, self.receipt)

    def _auth(self, scope: str, nonce: str):
        body = "TTV-P4-VOICE-READ-V1\n" + self.sid + "\n" + scope + "\n" + nonce
        tag = hmac.new(self.secret, body.encode("ascii"), hashlib.sha256).hexdigest()
        return {"X-P4-Nonce": nonce, "X-P4-Authorization": tag}

    def _get(self, path, headers=None, *, lane=None):
        cls = make_paired_handler(
            self.gateway, voiceover_lane=self.lane if lane is None else lane)
        handler = object.__new__(cls)
        responses, fields = [], []
        handler.send_response = lambda code: responses.append(code)
        handler.send_error = lambda code: responses.append(code)
        handler.send_header = lambda key, value: fields.append((key, value))
        handler.end_headers = lambda: None
        handler.path = path
        handler.headers = headers or {}
        handler.wfile = BytesIO()
        handler.do_GET()
        return responses[-1], dict(fields), handler.wfile.getvalue()

    def test_immutable_registration_plan_reused_without_skipping_wav_validation(self):
        from progressive_handoff import SubtitleRevision
        from unittest.mock import patch
        rev=SubtitleRevision(1,self.source_sha,MEDIA,"srt",1,12,1500,
                             self.revision.sha256,self.revision.payload)
        with patch("voiceover_audio_lane.plan_voiceover",wraps=plan_voiceover) as planner:
            self.lane.on_audio_ready(rev,self.cue,self.receipt)
            self.lane.on_audio_ready(rev,self.cue,self.receipt)
            self.assertEqual(planner.call_count,1)
            with (self.store.root/self.receipt.filename).open("ab") as f:
                f.write(b"tamper")
            with self.assertRaisesRegex(ValueError,"CACHE_VERIFY_FAILED"):
                self.lane.on_audio_ready(rev,self.cue,self.receipt)
            self.assertEqual(planner.call_count,1)

    def test_manifest_plans_exact_immutable_revision_once_per_page(self):
        from progressive_handoff import SubtitleRevision
        from voiceover_signed_offer import sign_voiceover_offer
        from unittest.mock import patch
        rows = tuple(Cue(i, i*2000, i*2000+1000, f"Thử {i}.")
                     for i in range(1, 34))
        payload = render(rows, "srt")
        rev = SubtitleRevision(2, self.source_sha, MEDIA, "srt", len(rows),
            len(rows), rows[-1].end_ms, hashlib.sha256(payload).hexdigest(), payload)
        lane = VoiceoverAudioLane(store=self.store)
        receipts = []
        for cue in plan_voiceover(rev, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues:
            receipt, _ = self.store.synthesize(cue, [[0.0]*480])
            lane.on_audio_ready(rev, cue, receipt)
            receipts.append(receipt)
        expected = [vars(sign_voiceover_offer(revision=rev, receipt=r,
            voice_id=DEFAULT_VOICE_CACHE_ID, session_id=self.sid,
            pairing_secret=self.secret)) for r in receipts[:32]]
        with patch("voiceover_signed_offer.plan_voiceover", wraps=plan_voiceover) as planner:
            code, _, data = self._get("/p4/voice/" + self.sid,
                self._auth("manifest:0", "1"*32), lane=lane)
            self.assertEqual(code, 200)
            self.assertEqual(json.loads(data)["offers"], expected)
            self.assertTrue(json.loads(data)["more"])
            self.assertEqual(planner.call_count, 1)
            code, _, data = self._get("/p4/voice/" + self.sid,
                {**self._auth("manifest:32", "2"*32), "X-P4-After-Cue": "32"}, lane=lane)
            self.assertEqual(code, 200)
            self.assertEqual([x["cue_number"] for x in json.loads(data)["offers"]], [33])
            self.assertEqual(planner.call_count, 2)

    def test_audio_get_reads_and_validates_one_wav_snapshot(self):
        from unittest.mock import patch
        original = Path.open
        reads = []
        wav = self.store.root / self.receipt.filename
        def counted(path, *args, **kwargs):
            if path == wav:
                reads.append(path)
            return original(path, *args, **kwargs)
        with patch.object(Path, "open", counted):
            code, _, payload = self._get("/p4/audio/" + self.sid + "/" + self.cue.tts_key,
                self._auth("audio:" + self.cue.tts_key, "1"*32))
        self.assertEqual(code, 200)
        self.assertEqual(hashlib.sha256(payload).hexdigest(), self.receipt.wav_sha256)
        self.assertEqual(len(reads), 1)

    def test_voice_choice_is_signed_and_cache_isolated(self):
        lane = VoiceoverAudioLane(store=self.store, voice_ids=(DEFAULT_VOICE_CACHE_ID, HA_MY_VOICE_ID))
        lane.on_audio_ready(self.revision, self.cue, self.receipt)
        other = plan_voiceover(self.revision, voice_id=HA_MY_VOICE_ID).new_cues[0]
        self.assertNotEqual(other.tts_key, self.cue.tts_key)
        receipt, _ = self.store.synthesize(other, [[0.2] * 1440])
        lane.on_audio_ready(self.revision, other, receipt, voice_id=HA_MY_VOICE_ID)
        url = "/p4/voice/" + self.sid
        for i, voice in enumerate((DEFAULT_VOICE_CACHE_ID, HA_MY_VOICE_ID, DEFAULT_VOICE_CACHE_ID)):
            headers = self._auth(f"manifest:0:0:{voice}", str(i+1)*32)
            headers.update({"X-P4-At-Ms": "0", "X-P4-Voice-Id": voice})
            code, _, data = self._get(url, headers, lane=lane)
            self.assertEqual(code, 200)
            offers = json.loads(data)["offers"]
            self.assertEqual([o["voice_id"] for o in offers], [voice])
            self.assertEqual(offers[0]["tts_key"], other.tts_key if voice == HA_MY_VOICE_ID else self.cue.tts_key)
        tampered = self._auth(f"manifest:0:0:{DEFAULT_VOICE_CACHE_ID}", "4"*32)
        tampered.update({"X-P4-At-Ms": "0", "X-P4-Voice-Id": HA_MY_VOICE_ID})
        self.assertEqual(self._get(url, tampered, lane=lane)[0], 401)
        missing = self._auth(f"manifest:0:0:{HA_MY_VOICE_ID}", "6"*32)
        missing.update({"X-P4-At-Ms": "0", "X-P4-Voice-Id": HA_MY_VOICE_ID})
        self.assertEqual(self._get(url, missing)[0], 404)
        code, _, data = self._get(url, self._auth("manifest:0", "5"*32), lane=lane)
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(data)["offers"][0]["voice_id"], DEFAULT_VOICE_CACHE_ID)

    def test_avd19_four_voice_signed_manifest_isolation(self):
        from voiceover_revision import AVD19_VOICE_IDS
        lane = VoiceoverAudioLane(store=self.store, voice_ids=(DEFAULT_VOICE_CACHE_ID, *AVD19_VOICE_IDS))
        url = "/p4/voice/" + self.sid
        keys = set()
        for i, voice in enumerate(AVD19_VOICE_IDS, 1):
            cue = plan_voiceover(self.revision, voice_id=voice).new_cues[0]
            receipt, _ = self.store.synthesize(cue, [[0.2] * 1440])
            lane.on_audio_ready(self.revision, cue, receipt, voice_id=voice)
            headers = self._auth(f"manifest:0:0:{voice}", str(i)*32)
            headers.update({"X-P4-At-Ms": "0", "X-P4-Voice-Id": voice})
            code, _, data = self._get(url, headers, lane=lane)
            self.assertEqual(code, 200)
            offers = json.loads(data)["offers"]
            self.assertEqual([o["voice_id"] for o in offers], [voice])
            self.assertEqual(offers[0]["tts_key"], cue.tts_key)
            keys.add(cue.tts_key)
        self.assertEqual(len(keys), 4)
        self.assertNotIn(self.cue.tts_key, keys)

    def test_manifest_and_actual_wav_have_exact_paired_scope(self):
        url = "/p4/voice/" + self.sid
        status, headers, payload = self._get(
            url, self._auth("manifest:0", "1" * 32))
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "application/json")
        manifest = json.loads(payload)
        self.assertEqual(manifest["session_id"], self.sid)
        self.assertEqual(manifest["media_key"], MEDIA)
        self.assertEqual(len(manifest["offers"]), 1)
        offer = SignedVoiceoverOffer(**manifest["offers"][0])
        self.assertEqual(offer.tts_key, self.cue.tts_key)
        self.assertEqual(offer.voice_id, DEFAULT_VOICE_CACHE_ID)
        receiver = PairedVoiceoverReceiver(
            session_id=self.sid, media_key=MEDIA,
            source_sha256=self.source_sha, pairing_secret=self.secret)
        result = receiver.receive(
            offer, active_session=self.sid, active_media_key=MEDIA,
            presentation_mode="VOICE", on_native_audio=lambda _offer: True)
        self.assertEqual(result, "AUDIO_MANIFEST_ACCEPTED")

        wav_url = "/p4/audio/" + self.sid + "/" + self.cue.tts_key
        code, info, wav = self._get(
            wav_url, self._auth("audio:" + self.cue.tts_key, "2" * 32))
        self.assertEqual(code, 200)
        self.assertEqual(info["Content-Type"], "audio/wav")
        self.assertEqual(info["X-P4-Audio-Sha256"], self.receipt.wav_sha256)
        self.assertEqual(hashlib.sha256(wav).hexdigest(), self.receipt.wav_sha256)
        self.assertTrue(wav.startswith(b"RIFF"))

    def test_adaptive_group_roundtrip_stable_cursor_and_reopen(self):
        from voiceover_fanout import VieNeuBatchConsumer

        class FakeTts:
            def __init__(self):
                self.calls = []
            def stream(self, cue):
                self.calls.append(cue.tts_key)
                yield [0.1] * 480

        # The final open cue of a partial revision must not be published
        # and subsequently regrouped under the same TV cursor.
        rows = (Cue(1, 0, 1000, "Nếu có thể,"),
                Cue(2, 1050, 2000, "hãy chờ tôi."),
                Cue(3, 2400, 3500, "Đi thôi!"))
        def make(n):
            rev = Revision(MEDIA, self.source_sha)
            rev.version = n
            rev.translated_count = n
            rev.total_count = len(rows)
            rev.last_end_ms = rows[n-1].end_ms
            rev.payload = render(rows[:n], "srt")
            rev.sha256 = hashlib.sha256(rev.payload).hexdigest()
            return rev

        lane = VoiceoverAudioLane(store=self.store)
        tts = FakeTts()
        batch = VieNeuBatchConsumer(wav_store=self.store, tts=tts,
                                   on_audio_ready=lane.on_audio_ready)
        self.assertEqual(batch(make(1)), ())
        self.assertEqual(tts.calls, [])
        pair_receipts = batch(make(2))
        self.assertEqual(len(pair_receipts), 1)
        full = batch(make(3))
        self.assertEqual(len(full), 2)
        self.assertEqual(full[0], pair_receipts[0])
        self.assertEqual(len(tts.calls), 2)
        self.assertEqual(batch(make(3)), full)
        self.assertEqual(len(tts.calls), 2)

        path = "/p4/voice/" + self.sid
        status, _, payload = self._get(path,
            self._auth("manifest:0", "6" * 32), lane=lane)
        self.assertEqual(status, 200)
        offers = [SignedVoiceoverOffer(**x) for x in json.loads(payload)["offers"]]
        self.assertEqual([x.cue_number for x in offers], [1, 3])
        self.assertEqual((offers[0].start_ms, offers[0].end_ms), (0, 2000))
        self.assertEqual(offers[0].tts_key, full[0].tts_key)
        receiver = PairedVoiceoverReceiver(session_id=self.sid, media_key=MEDIA,
            source_sha256=self.source_sha, pairing_secret=self.secret)
        for offer in offers:
            self.assertEqual(receiver.receive(offer, active_session=self.sid,
                active_media_key=MEDIA, presentation_mode="VOICE",
                on_native_audio=lambda _: True), "AUDIO_MANIFEST_ACCEPTED")
        status, _, payload = self._get(path,
            self._auth("manifest:1", "7" * 32) | {"X-P4-After-Cue": "1"},
            lane=lane)
        self.assertEqual(status, 200)
        self.assertEqual([x["cue_number"] for x in json.loads(payload)["offers"]], [3])
        code, _, wav = self._get("/p4/audio/" + self.sid + "/" + full[0].tts_key,
            self._auth("audio:" + full[0].tts_key, "8" * 32), lane=lane)
        self.assertEqual(code, 200)
        self.assertEqual(hashlib.sha256(wav).hexdigest(), full[0].wav_sha256)

    def test_timestamp_manifest_seek_forward_backward_and_auth(self):
        # 96 cues > three legacy pages. Seek near cue 90 directly, no
        # historical offers or provider/model operation.
        rows = tuple(Cue(n, (n - 1) * 2000, n * 2000 - 100, "Xin chào.")
                     for n in range(1, 97))
        rev = Revision(MEDIA, self.source_sha)
        rev.translated_count = rev.total_count = len(rows)
        rev.last_end_ms = rows[-1].end_ms
        rev.payload = render(rows, "srt")
        rev.sha256 = hashlib.sha256(rev.payload).hexdigest()
        lane = VoiceoverAudioLane(store=self.store)
        for cue in plan_voiceover(rev, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues:
            receipt, _ = self.store.synthesize(cue, [[0.1] * 480])
            lane.on_audio_ready(rev, cue, receipt)
        url = "/p4/voice/" + self.sid
        def at(ms, nonce, after=0):
            return self._get(url, self._auth(f"manifest:{after}:{ms}", nonce)
                | {"X-P4-At-Ms": str(ms), "X-P4-After-Cue": str(after)}, lane=lane)
        code, _, body = at(178000, "9" * 32)
        self.assertEqual(code, 200)
        offers = json.loads(body)["offers"]
        self.assertEqual([x["cue_number"] for x in offers], list(range(90, 97)))
        self.assertFalse(json.loads(body)["more"])
        code, _, body = at(178000, "a" * 32, 90)
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body)["offers"][0]["cue_number"], 91)
        code, _, body = at(4000, "b" * 32)
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body)["offers"][0]["cue_number"], 3)
        self.assertTrue(json.loads(body)["more"])
        self.assertEqual(at(192000, "c" * 32)[0], 204)
        self.assertEqual(self._get(url, self._auth("manifest:0:178000", "d" * 32)
            | {"X-P4-At-Ms": "4000"}, lane=lane)[0], 401)
        self.assertEqual(self._get(url, self._auth("manifest:0", "e" * 32)
            | {"X-P4-At-Ms": "4000"}, lane=lane)[0], 401)
        self.assertEqual(self._get(url, {"X-P4-At-Ms": "004000"}, lane=lane)[0], 400)
        code, _, body = self._get(url, self._auth("manifest:0", "f" * 32), lane=lane)
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body)["offers"][0]["cue_number"], 1)

    def test_replay_and_cross_endpoint_auth_rejected(self):
        url = "/p4/voice/" + self.sid
        hdr = self._auth("manifest:0", "3" * 32)
        self.assertEqual(self._get(url, hdr)[0], 200)
        self.assertEqual(self._get(url, hdr)[0], 401)
        wav_url = "/p4/audio/" + self.sid + "/" + self.cue.tts_key
        self.assertEqual(self._get(wav_url, self._auth("manifest:0", "4" * 32))[0], 401)
        self.assertEqual(self._get(url, self._auth("manifest:0", "5" * 32)
                                   | {"X-P4-After-Cue": "1"})[0], 401)
        self.assertEqual(self._get(url, {"X-P4-After-Cue": "0001"})[0], 400)

    def test_voice_read_uses_lightweight_current_validator_and_recycles_old_sessions(self):
        events = []
        self.gateway = PairedActivation(
            device_secret=MASTER, supplied={}, recycle_sessions=True,
            authenticated_progressive_factory=lambda media:
                AuthenticatedProgressiveSource(
                    media, self.source_sha, lambda feed: None,
                    refresh=lambda: events.append("checkpoint"),
                    validate_voice=lambda: events.append("current")))
        sessions = []
        for n in range(18):
            nonce = format(n + 100, "032x")
            result = self.gateway.activate({
                "schema": "TTV-P4-ACTIVATE-V1", "media_key": MEDIA,
                "nonce": nonce,
                "auth": activation_request_mac(MASTER, MEDIA, nonce)})
            sessions.append(result["session_id"])
        self.assertIsNone(self.gateway.feed_for(sessions[0]))
        self.sid = sessions[-1]
        self.secret = derive_session_secret(MASTER, self.sid, MEDIA, self.source_sha)
        self.assertEqual(self._get("/p4/voice/" + self.sid,
                                   self._auth("manifest:0", "1"*32))[0], 200)
        self.assertEqual(events, ["current"])
        self.assertTrue(self.gateway.refresh_for(self.sid))
        self.assertEqual(events, ["current", "checkpoint"])

    def test_catalog_capacity_evicts_inactive_memory_not_wav(self):
        from unittest.mock import patch
        import voiceover_audio_lane
        other = Revision("media." + "e"*64, self.source_sha)
        other_cue = plan_voiceover(other, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues[0]
        other_receipt, _ = self.store.synthesize(other_cue, [[0.2]*480])
        with patch.object(voiceover_audio_lane, "_MAX_ENTRIES", 1):
            self.lane.bind_verified_media(worker_media_key=other.media_key,
                                          tv_media_key=other.media_key,
                                          source_sha256=self.source_sha)
            self.lane.on_audio_ready(other, other_cue, other_receipt)
        self.assertEqual(self.store.read(self.cue), self.receipt)
        self.assertEqual(self.store.read(other_cue), other_receipt)
        self.assertEqual(len(self.lane._entries), 1)

    def test_tv_off_prevents_audio_but_keeps_verified_wav(self):
        self.enabled = False
        wav_url = "/p4/audio/" + self.sid + "/" + self.cue.tts_key
        self.assertEqual(self._get(
            wav_url, self._auth("audio:" + self.cue.tts_key, "6" * 32))[0], 403)
        self.assertEqual(self._get(
            "/p4/voice/" + self.sid, self._auth("manifest:0", "7" * 32))[0], 403)
        self.assertEqual(self.store.read(self.cue), self.receipt)

    def test_cursor_wrong_source_and_bad_path_do_not_expose_wav(self):
        url = "/p4/voice/" + self.sid
        self.assertEqual(self._get(
            url, self._auth("manifest:1", "8" * 32)
            | {"X-P4-After-Cue": "1"})[0], 204)
        self.assertEqual(self._get(
            "/p4/audio/" + self.sid + "/../" + self.cue.tts_key,
            self._auth("audio:" + self.cue.tts_key, "9" * 32))[0], 404)
        self.assertEqual(self._get(
            "/p4/audio/" + self.sid + "/" + "c"*64,
            self._auth("audio:" + "c"*64, "b" * 32))[0], 404)
        wrong = Revision(OTHER_MEDIA, self.source_sha)
        wrong_cue = plan_voiceover(
            wrong, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues[0]
        wrong_receipt, _ = self.store.synthesize(wrong_cue, [[0.1] * 96])
        self.lane.on_audio_ready(wrong, wrong_cue, wrong_receipt)
        status, _fields, wav = self._get(
            "/p4/audio/" + self.sid + "/" + wrong_cue.tts_key,
            self._auth("audio:" + wrong_cue.tts_key, "c" * 32))
        self.assertEqual(status, 404)
        self.assertFalse(wav)

    def test_worker_key_is_not_native_tv_key_but_signed_audio_stays_correct(self):
        # Production R2 uses different P2 worker and native P4 media keys.
        # Its English source SHA must match, but cache cannot silently borrow
        # a movie only because subtitles happen to have the same bytes.
        worker_revision = Revision(OTHER_MEDIA, self.source_sha)
        worker_cue = plan_voiceover(
            worker_revision, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues[0]
        worker_receipt, _ = self.store.synthesize(
            worker_cue, [[0.1] * 192])
        lane = VoiceoverAudioLane(store=self.store)
        lane.on_audio_ready(worker_revision, worker_cue, worker_receipt)
        path = "/p4/voice/" + self.sid
        self.assertEqual(self._get(
            path, self._auth("manifest:0", "f" * 32), lane=lane)[0], 204)
        lane.bind_verified_media(
            worker_media_key=OTHER_MEDIA, tv_media_key=MEDIA,
            source_sha256=self.source_sha)
        code, _headers, body = self._get(
            path, self._auth("manifest:0", "0" * 32), lane=lane)
        self.assertEqual(code, 200)
        offer = SignedVoiceoverOffer(**json.loads(body)["offers"][0])
        self.assertEqual(offer.media_key, MEDIA)
        self.assertEqual(offer.tts_key, worker_cue.tts_key)
        self.assertNotEqual(offer.tts_key, self.cue.tts_key)
        receiver = PairedVoiceoverReceiver(
            session_id=self.sid, media_key=MEDIA,
            source_sha256=self.source_sha, pairing_secret=self.secret)
        self.assertEqual(receiver.receive(
            offer, active_session=self.sid, active_media_key=MEDIA,
            presentation_mode="BOTH", on_native_audio=lambda _o: True),
            "AUDIO_MANIFEST_ACCEPTED")
        wav = "/p4/audio/" + self.sid + "/" + worker_cue.tts_key
        code, _headers, payload = self._get(
            wav, self._auth("audio:" + worker_cue.tts_key, "a" * 32), lane=lane)
        self.assertEqual(code, 200)
        self.assertEqual(hashlib.sha256(payload).hexdigest(),
                         worker_receipt.wav_sha256)
        with self.assertRaisesRegex(ValueError, "BINDING_COLLISION"):
            lane.bind_verified_media(
                worker_media_key=MEDIA, tv_media_key=MEDIA,
                source_sha256=self.source_sha)

    def test_corrupted_wav_is_never_served(self):
        with (self.store.root / self.receipt.filename).open("ab") as stream:
            stream.write(b"corruption")
        url = "/p4/audio/" + self.sid + "/" + self.cue.tts_key
        status, _headers, body = self._get(
            url, self._auth("audio:" + self.cue.tts_key, "d" * 32))
        self.assertEqual(status, 403)
        self.assertEqual(body, b"")

    def test_subtitle_endpoint_unchanged_when_voice_lane_enabled(self):
        nonce = "e" * 32
        tag = hmac.new(
            self.secret,
            ("TTV-P4-LAN-READ-V1\n"+self.sid+"\n"+nonce).encode("ascii"),
            hashlib.sha256).hexdigest()
        status, _headers, _body = self._get(
            "/p4/revision/" + self.sid,
            {"X-P4-Nonce":nonce,"X-P4-Authorization":tag})
        self.assertEqual(status, 204)


if __name__ == "__main__":
    unittest.main()
