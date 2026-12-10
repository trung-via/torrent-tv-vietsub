"""Local-only WAV cache and P4-first nonblocking fanout tests."""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
from pathlib import Path
import tempfile
from threading import Event, Thread
import unittest

from cue_pipeline import Cue, render
from voiceover_revision import NarrationCue
from voiceover_audio_store import VoiceoverWavStore
from voiceover_fanout import DualSubtitleVoiceConsumer, VieNeuBatchConsumer


@dataclass(frozen=True)
class Rev:
    version: int
    source_sha256: str
    media_key: str
    fmt: str
    translated_count: int
    total_count: int
    last_end_ms: int
    sha256: str
    payload: bytes


@dataclass(frozen=True)
class Source:
    media_key: str
    source_sha256: str


KEY = "media." + "a"*64
SRC = "b"*64


def mkrev(version: int = 1, cues: int = 2, media_key: str = KEY) -> Rev:
    rows = tuple(Cue(i, (i-1)*2000, (i-1)*2000+1800, f"Thử {i}")
                 for i in range(1, cues+1))
    payload = render(rows, "srt")
    return Rev(version, SRC, media_key, "srt", cues, 170,
               rows[-1].end_ms, hashlib.sha256(payload).hexdigest(), payload)


class WavStoreTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.store = VoiceoverWavStore(Path(self.tmp.name))
        self.cue = NarrationCue(1, 1000, 3000, "Xin chào", "d"*64)

    def test_cinematic_mastering_is_versioned_and_preserves_duration(self):
        from dataclasses import replace
        from io import BytesIO
        import math, struct, wave
        from voiceover_revision import ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID, plan_voiceover
        rev = mkrev(cues=1)
        # Same synthetic two-tone signal for raw and both profile recipes.
        pcm = [0.23 * math.sin(2 * math.pi * 190 * i / 48000)
               + 0.12 * math.sin(2 * math.pi * 2800 * i / 48000)
               for i in range(24000)]
        old = replace(self.cue, start_ms=0, end_ms=1800)
        old_receipt, _ = self.store.synthesize(old, [pcm])
        old_bytes = self.store.read_verified(old)[1]
        hashes = set()
        for voice in (ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID):
            cue, = plan_voiceover(rev, voice_id=voice).new_cues
            receipt, created = self.store.synthesize(cue, [pcm[:7000], pcm[7000:]])
            self.assertTrue(created)
            self.assertEqual(receipt.samples, len(pcm))
            self.assertEqual(receipt.duration_ms, 500)
            verified, payload = self.store.read_verified(cue)
            self.assertEqual(verified, receipt)
            self.assertEqual(hashlib.sha256(payload).hexdigest(), receipt.wav_sha256)
            with wave.open(BytesIO(payload), "rb") as w:
                self.assertEqual((w.getframerate(), w.getnchannels(), w.getsampwidth()),
                                 (48000, 1, 2))
                vals = struct.unpack("<" + "h" * len(pcm), w.readframes(len(pcm)))
            rms = math.sqrt(sum(v*v for v in vals) / len(vals)) / 32768
            self.assertAlmostEqual(20 * math.log10(rms), -22, delta=0.1)
            self.assertLessEqual(max(map(abs, vals)), 23200)
            self.assertNotEqual(payload, old_bytes)
            hashes.add(receipt.wav_sha256)
            def no_replay():
                raise AssertionError("cache replay")
                yield []
            self.assertEqual(self.store.synthesize(cue, no_replay()), (receipt, False))
        self.assertEqual(len(hashes), 2)
        self.assertEqual(self.store.read_verified(old), (old_receipt, old_bytes))

    def test_mastering_silence_peak_and_gain_guard(self):
        import math, struct
        from voiceover_audio_store import _master_pcm
        raw = lambda values: struct.pack("<" + "h" * len(values), *values)
        silence = raw([0] * 960)
        self.assertEqual(_master_pcm(silence, "ma_cinematic_v1", 48000), silence)
        values = [round(32767 * math.sin(2 * math.pi * 2400 * i / 48000))
                  for i in range(4800)]
        out = struct.unpack("<" + "h" * len(values),
                            _master_pcm(raw(values), "hm_cinematic_v1", 48000))
        self.assertLessEqual(max(map(abs, out)), 23200)
        quiet = [round(10 * math.sin(2 * math.pi * 1000 * i / 48000))
                 for i in range(4800)]
        out = struct.unpack("<" + "h" * len(quiet),
                            _master_pcm(raw(quiet), "ma_cinematic_v1", 48000))
        self.assertLess(max(map(abs, out)), 100)
        with self.assertRaisesRegex(ValueError, "MASTERING_INPUT_INVALID"):
            _master_pcm(silence, "unknown", 48000)

    def test_mastering_failure_keeps_existing_transaction_marker(self):
        from unittest.mock import patch
        from voiceover_revision import ADAPTIVE_VOICE_ID, plan_voiceover
        cue, = plan_voiceover(mkrev(cues=1), voice_id=ADAPTIVE_VOICE_ID).new_cues
        with patch("voiceover_audio_store._master_pcm", side_effect=RuntimeError("DSP failed")):
            with self.assertRaisesRegex(RuntimeError, "DSP failed"):
                self.store.synthesize(cue, [[0.2] * 960])
        self.assertIsNone(self.store.read(cue))
        with self.assertRaisesRegex(ValueError, "INFLIGHT_UNKNOWN_HOLD"):
            self.store.synthesize(cue, [[0.2] * 960])

    def test_wav_committed_and_reused_without_invoking_stream(self):
        receipt, created = self.store.synthesize(
            self.cue, [[0.0, 0.1, -0.1], [0.5, -0.5]])
        self.assertTrue(created)
        self.assertEqual(receipt.samples, 5)
        self.assertEqual(self.store.read(self.cue), receipt)

        def must_not_run():
            raise AssertionError("provider must not be replayed")
            yield 0.0

        same, created = self.store.synthesize(self.cue, must_not_run())
        self.assertFalse(created)
        self.assertEqual(same, receipt)

    def test_failed_stream_blocks_unknown_effect_without_cache_poisoning(self):
        def broken():
            yield [0.0]
            raise RuntimeError("model failed")

        with self.assertRaisesRegex(RuntimeError, "model failed"):
            self.store.synthesize(self.cue, broken())
        self.assertIsNone(self.store.read(self.cue))
        with self.assertRaisesRegex(ValueError, "INFLIGHT_UNKNOWN_HOLD"):
            self.store.synthesize(self.cue, [[0.0]])
        self.assertFalse((self.store.root / (self.cue.tts_key+".json")).exists())

    def test_tampered_wav_rejected(self):
        self.store.synthesize(self.cue, [[0.0] * 32])
        wav = self.store.root / (self.cue.tts_key+".wav")
        with wav.open("ab") as f:
            f.write(b"tamper")
        with self.assertRaisesRegex(ValueError, "CACHE_VERIFY_FAILED"):
            self.store.read(self.cue)

    def test_bad_pcm_keeps_inflight(self):
        with self.assertRaisesRegex(ValueError, "PCM_RANGE_INVALID"):
            self.store.synthesize(self.cue, [[float("nan")]])
        with self.assertRaisesRegex(ValueError, "INFLIGHT_UNKNOWN_HOLD"):
            self.store.synthesize(self.cue, [[0.0]])


class FanoutTests(unittest.TestCase):
    def test_p4_first_tts_never_blocks_next_subtitle_and_coalesces(self):
        started, release = Event(), Event()
        subtitles, audios = [], []

        def subtitle(_source, revision):
            subtitles.append(revision.version)

        def voice(revision):
            audios.append(revision.version)
            if revision.version == 1:
                started.set()
                release.wait(3)

        flow = DualSubtitleVoiceConsumer(subtitle_sink=subtitle, voice_sink=voice)
        source = Source(KEY, SRC)
        try:
            flow.callback(source, mkrev(version=1))
            self.assertTrue(started.wait(2))
            flow.callback(source, mkrev(version=2, cues=3))
            flow.callback(source, mkrev(version=3, cues=4))
            self.assertEqual(subtitles, [1, 2, 3])
            release.set()
        finally:
            release.set()
            flow.close(wait=True)
        self.assertEqual(audios, [1, 3])

    def test_subtitle_only_does_not_start_voice_before_authenticated_request(self):
        audio = []
        flow = DualSubtitleVoiceConsumer(
            subtitle_sink=lambda *_: None, voice_sink=audio.append,
            require_request=True)
        try:
            flow.offer(mkrev())
            self.assertIsNone(flow._executor)
            flow.request_media(KEY, SRC)
            flow.offer(mkrev(media_key="media." + "c"*64))
            self.assertIsNone(flow._executor)
            flow.offer(mkrev())
        finally:
            flow.close(wait=True)
        self.assertEqual([r.media_key for r in audio], [KEY])

    def test_avd14_voice_stage_timing_uses_exact_requested_revision(self):
        audio, events = [], []
        flow = DualSubtitleVoiceConsumer(
            subtitle_sink=lambda *_: None, voice_sink=audio.append,
            require_request=True, status=lambda code, **ctx: events.append((code,ctx)))
        rev = mkrev()
        try:
            flow.offer(rev)
            self.assertEqual(events, [])
            flow.request_media(KEY,SRC,at_ms=1000)
            flow.offer(rev)
        finally:
            flow.close(wait=True)
        self.assertEqual(audio, [rev])
        # Queue/dequeue notes are emitted outside the state lock. Their
        # transition timestamps, not console line order, define causality.
        ordered = ["VOICEOVER_REQUESTED", "VOICEOVER_REVISION_QUEUED",
                   "VOICEOVER_REVISION_STARTED"]
        self.assertCountEqual([code for code,_ in events], ordered)
        by_code = dict(events)
        times = [by_code[code]["epoch_ms"] for code in ordered]
        self.assertTrue(all(type(t) is int and t > 0 for t in times))
        self.assertEqual(times, sorted(times))
        for _,ctx in events:
            self.assertEqual((ctx["media_key"],ctx["source_sha256"],ctx["at_ms"]),
                             (KEY,SRC,1000))
        for code in ordered[1:]:
            ctx = by_code[code]
            self.assertEqual((ctx["version"],ctx["revision_sha256"]),(rev.version,rev.sha256))

    def test_status_sink_cannot_hold_voice_queue_lock(self):
        for event_code in ("VOICEOVER_REQUESTED", "VOICEOVER_REVISION_QUEUED",
                           "VOICEOVER_STALE_REVISION_NOOP"):
            with self.subTest(event=event_code):
                entered, release, state_accessed = Event(), Event(), Event()
                def status(code, **_ctx):
                    if code == event_code:
                        entered.set()
                        release.wait(5)
                flow = DualSubtitleVoiceConsumer(
                    subtitle_sink=lambda *_: None, voice_sink=lambda _: None,
                    require_request=True, status=status)
                writer = reader = None
                try:
                    if event_code == "VOICEOVER_REQUESTED":
                        action = lambda: flow.request_media(KEY, SRC)
                    else:
                        flow.request_media(KEY, SRC)
                        if event_code == "VOICEOVER_STALE_REVISION_NOOP":
                            flow.offer(mkrev(version=2))
                        action = lambda: flow.offer(mkrev())
                    writer = Thread(target=action)
                    writer.start()
                    self.assertTrue(entered.wait(2))
                    def access_state():
                        flow.prioritize(KEY, SRC)
                        state_accessed.set()
                    reader = Thread(target=access_state)
                    reader.start()
                    self.assertTrue(state_accessed.wait(2),
                                    "status sink holds voice queue lock")
                finally:
                    release.set()
                    if writer is not None:
                        writer.join(6)
                    if reader is not None:
                        reader.join(6)
                    flow.close(wait=True)

    def test_old_voice_history_is_bounded_and_exact_request_restores_work(self):
        old = mkrev()
        audio = []
        flow = DualSubtitleVoiceConsumer(subtitle_sink=lambda *_: None,
                                        voice_sink=audio.append, require_request=True)
        try:
            flow.request_media(old.media_key, old.source_sha256)
            # No model work merely because authenticated intent is remembered.
            for n in range(20):
                key = "media." + f"{n:064x}"
                flow.request_media(key, SRC)
            self.assertLessEqual(len(flow._requested), 16)
            self.assertNotIn((old.media_key, SRC), flow._requested)
            flow.offer(old)
            self.assertIsNone(flow._executor)
            flow.request_media(old.media_key, SRC)
            flow.offer(old)
        finally:
            flow.close(wait=True)
        self.assertEqual(audio, [old])

    def test_active_and_pending_history_survive_unrelated_requests(self):
        started, release = Event(), Event()
        audio = []
        first = mkrev()
        second = mkrev(media_key="media."+"c"*64)
        def voice(rev):
            audio.append(rev)
            if rev == first:
                started.set()
                release.wait(3)
        flow = DualSubtitleVoiceConsumer(subtitle_sink=lambda *_: None,
                                        voice_sink=voice, require_request=True)
        try:
            flow.request_media(first.media_key, SRC)
            flow.offer(first)
            self.assertTrue(started.wait(2))
            flow.request_media(second.media_key, SRC)
            flow.offer(second)
            for n in range(20):
                flow.request_media("media."+f"{n:064x}", SRC)
            self.assertIn((first.media_key, SRC), flow._requested)
            self.assertIn((second.media_key, SRC), flow._requested)
            self.assertLessEqual(len(set(flow._requested)|set(flow._seen)), 16)
        finally:
            release.set()
            flow.close(wait=True)
        self.assertEqual(audio, [first, second])

    def test_no_voice_sink_means_no_thread_or_model(self):
        subtitles = []
        flow = DualSubtitleVoiceConsumer(
            subtitle_sink=lambda handoff, rev: subtitles.append(rev.version))
        flow.callback(Source(KEY, SRC), mkrev())
        self.assertEqual(subtitles, [1])
        self.assertIsNone(flow._executor)
        flow.close()

    def test_wrong_media_or_digest_rejected_before_p4(self):
        subtitles = []
        flow = DualSubtitleVoiceConsumer(
            subtitle_sink=lambda handoff, rev: subtitles.append(rev.version))
        try:
            with self.assertRaisesRegex(ValueError, "MEDIA_MISMATCH"):
                flow.callback(Source("media."+"c"*64, SRC), mkrev())
            with self.assertRaisesRegex(ValueError, "SOURCE_MISMATCH"):
                flow.callback(Source(KEY, "d"*64), mkrev())
            self.assertEqual(subtitles, [])
        finally:
            flow.close()

    def test_tts_failure_cannot_retranslate_or_rollback_p4(self):
        subs, events = [], []
        flow = DualSubtitleVoiceConsumer(
            subtitle_sink=lambda _s, rev: subs.append(rev.version),
            voice_sink=lambda rev: (_ for _ in ()).throw(RuntimeError("TTS")),
            status=events.append)
        try:
            flow.callback(Source(KEY, SRC), mkrev())
        finally:
            flow.close()
        self.assertEqual(subs, [1])
        self.assertIn("VOICEOVER_TTS_HOLD_SUBTITLE_UNAFFECTED", events)

    def test_local_failure_isolated_and_recovered_without_replaying_good_cues(self):
        class FlakyTts:
            def __init__(self):
                self.calls = []
            def stream(self, cue):
                self.calls.append(cue.number)
                yield [0.0]
                if cue.number == 1 and self.calls.count(1) == 1:
                    raise RuntimeError("local model failed after marker")
                yield [0.25, -0.25]
        with tempfile.TemporaryDirectory() as root:
            store = VoiceoverWavStore(Path(root))
            tts = FlakyTts()
            events = []
            sink = VieNeuBatchConsumer(wav_store=store, tts=tts, status=events.append)
            self.assertEqual(len(sink(mkrev())), 1)
            self.assertEqual(tts.calls, [1, 2])
            self.assertIn("VOICEOVER_COVERAGE_PARTIAL", events)
            self.assertEqual(len(sink(mkrev())), 2)
            self.assertEqual(tts.calls, [1, 2, 1])
            self.assertEqual(len(sink(mkrev())), 2)
            self.assertEqual(tts.calls, [1, 2, 1])

    def test_existing_drain_fills_urgent_window_and_retries_missing_only(self):
        from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID
        from voiceover_revision import plan_voiceover
        rows=(Cue(1,0,1000,"Cũ."), Cue(2,100000,101000,"Hiện tại."),
              Cue(3,115000,116000,"Gần."), Cue(4,170000,171000,"Dự phòng."),
              Cue(5,240000,241000,"Sau."))
        payload=render(rows,"srt")
        rev=Rev(1,SRC,KEY,"srt",5,5,241000,hashlib.sha256(payload).hexdigest(),payload)
        calls=[];registered=[];metrics=[]
        class Tts:
            def stream(self,cue):
                calls.append(cue.number)
                yield [0.1]
                if cue.number == 2 and calls.count(2)==1:
                    raise RuntimeError("local failure")
        def register(_rev,cue,_receipt):
            registered.append(cue.number)
        with tempfile.TemporaryDirectory() as root:
            sink=VieNeuBatchConsumer(wav_store=VoiceoverWavStore(Path(root)),tts=Tts(),
                on_audio_ready=register,status=lambda code,**ctx:metrics.append((code,ctx)))
            flow=DualSubtitleVoiceConsumer(subtitle_sink=lambda *_:None,voice_sink=sink,
                                           require_request=True)
            try:
                flow.request_media(KEY,SRC,at_ms=100000)
                flow.offer(rev)
            finally:
                flow.close()
            self.assertEqual(calls,[2,3,2,4,5,1])
            self.assertEqual(registered,[3,2,4,5,1])
            self.assertEqual(flow._seen[(KEY,SRC)],(rev.version,rev.sha256,DEFAULT_VOICE_CACHE_ID))
            commits=[ctx for code,ctx in metrics if code=="VOICEOVER_WAV_COMMITTED"]
            self.assertEqual(len(commits),len(plan_voiceover(rev,voice_id=DEFAULT_VOICE_CACHE_ID).new_cues))
            self.assertTrue(all(c["media_key"]==KEY and c["source_sha256"]==SRC for c in commits))

    def test_completed_revision_is_not_rescheduled_on_clock_only_change(self):
        from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID
        class Tts:
            def stream(self,cue):yield [0.1]
        with tempfile.TemporaryDirectory() as root:
            sink=VieNeuBatchConsumer(wav_store=VoiceoverWavStore(Path(root)),tts=Tts())
            flow=DualSubtitleVoiceConsumer(subtitle_sink=lambda *_:None,voice_sink=sink,
                                           require_request=True)
            rev=mkrev()
            flow.request_media(KEY,SRC,at_ms=0)
            flow._seen[(KEY,SRC)]=(rev.version,rev.sha256,DEFAULT_VOICE_CACHE_ID)
            flow.request_media(KEY,SRC,at_ms=20000)
            flow.offer(rev)
            self.assertIsNone(flow._executor)
            flow.request_media("media."+"c"*64,SRC,at_ms=0)
            flow.request_media(KEY,SRC,at_ms=0)
            self.assertIsNone(flow._seen[(KEY,SRC)][2])
            flow.offer(rev)
            flow.close()
            self.assertIsNotNone(flow._executor)

    def test_local_retry_history_is_bounded_and_good_wav_reused_after_return(self):
        class Tts:
            def __init__(self):
                self.calls = []
            def stream(self, cue):
                self.calls.append(cue.tts_key)
                yield [0.0, 0.25]
        with tempfile.TemporaryDirectory() as root:
            tts = Tts()
            sink = VieNeuBatchConsumer(wav_store=VoiceoverWavStore(Path(root)), tts=tts)
            original = mkrev()
            self.assertEqual(len(sink(original)), 2)
            for n in range(17):
                sink(mkrev(media_key="media."+f"{n:064x}"))
            self.assertLessEqual(len(sink._failures), 16)
            before = len(tts.calls)
            self.assertEqual(len(sink(original)), 2)
            self.assertEqual(len(tts.calls), before)

    def test_same_film_switch_preempts_and_reuses_exact_voice_wavs(self):
        from voiceover_revision import plan_voiceover, HA_MY_VOICE_ID
        from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID
        started, release, ha_done = Event(), Event(), Event()
        calls, ready = [], []
        rev = mkrev(cues=4)
        mai = [c.tts_key for c in plan_voiceover(rev, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues]
        ha = [c.tts_key for c in plan_voiceover(rev, voice_id=HA_MY_VOICE_ID).new_cues]

        class Tts:
            def stream(self, cue, *, voice_id=DEFAULT_VOICE_CACHE_ID):
                calls.append((voice_id, cue.tts_key))
                if len(calls) == 1:
                    started.set()
                    release.wait(3)
                yield [0.0, 0.25]

        def registered(revision, cue, receipt, *, voice_id=DEFAULT_VOICE_CACHE_ID):
            ready.append((voice_id, cue.tts_key))
            if sum(v == HA_MY_VOICE_ID for v, _ in ready) == 4:
                ha_done.set()

        with tempfile.TemporaryDirectory() as root:
            sink = VieNeuBatchConsumer(wav_store=VoiceoverWavStore(Path(root)), tts=Tts(),
                voice_ids=(DEFAULT_VOICE_CACHE_ID, HA_MY_VOICE_ID), on_audio_ready=registered)
            flow = DualSubtitleVoiceConsumer(subtitle_sink=lambda *_: None, voice_sink=sink, require_request=True)
            try:
                flow.request_media(KEY, SRC)
                flow.offer(rev)
                self.assertTrue(started.wait(2))
                executor = flow._executor
                flow.request_media(KEY, SRC, voice_id=HA_MY_VOICE_ID, at_ms=4000)
                flow.offer(rev)
                release.set()
                self.assertTrue(ha_done.wait(3))
                flow.request_media(KEY, SRC, voice_id=DEFAULT_VOICE_CACHE_ID, at_ms=0)
                flow.offer(rev)
                self.assertIs(flow._executor, executor)
            finally:
                release.set()
                flow.close()
            self.assertEqual(calls, [(DEFAULT_VOICE_CACHE_ID, mai[0])] +
                [(HA_MY_VOICE_ID, k) for k in ha[2:]+ha[:2]] +
                [(DEFAULT_VOICE_CACHE_ID, k) for k in mai[1:]])
            self.assertTrue(all(sink.wav_store.read(c) is not None
                for voice in (DEFAULT_VOICE_CACHE_ID, HA_MY_VOICE_ID)
                for c in plan_voiceover(rev, voice_id=voice).new_cues))

    def test_current_film_preempts_at_cue_boundary_and_old_film_resumes(self):
        started, release = Event(), Event()
        events = []
        class SlowTts:
            def stream(self, cue):
                events.append(cue.tts_key)
                if len(events) == 1:
                    started.set()
                    release.wait(3)
                yield [0.0, 0.25]
        from voiceover_revision import plan_voiceover
        from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID
        a = mkrev(cues=3)
        b = mkrev(cues=2, media_key="media." + "c"*64)
        keys_a = [c.tts_key for c in plan_voiceover(a, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues]
        keys_b = [c.tts_key for c in plan_voiceover(b, voice_id=DEFAULT_VOICE_CACHE_ID).new_cues]
        with tempfile.TemporaryDirectory() as root:
            sink = VieNeuBatchConsumer(wav_store=VoiceoverWavStore(Path(root)), tts=SlowTts())
            flow = DualSubtitleVoiceConsumer(subtitle_sink=lambda *_: None, voice_sink=sink)
            try:
                flow.prioritize(a.media_key, a.source_sha256)
                flow.offer(a)
                self.assertTrue(started.wait(2))
                flow.prioritize(b.media_key, b.source_sha256)
                flow.offer(b)
                release.set()
            finally:
                release.set()
                flow.close()
            self.assertEqual(events, keys_a[:1] + keys_b + keys_a[1:])

    def test_long_natural_wav_is_registered_without_timing_veto(self):
        class LongTts:
            def stream(self, cue):
                # Valid five-second speech exceeds the fixture's display window.
                yield [0.1] * (48_000 * 5)
        with tempfile.TemporaryDirectory() as root:
            store = VoiceoverWavStore(Path(root))
            ready = []
            sink = VieNeuBatchConsumer(
                wav_store=store, tts=LongTts(), voice_id="v3turbo_test",
                on_audio_ready=lambda rev, cue, receipt:
                    ready.append((cue.number, receipt.duration_ms, cue.end_ms - cue.start_ms)))
            self.assertEqual(len(sink(mkrev(cues=2))), 2)
            self.assertEqual([row[0] for row in ready], [1, 2])
            self.assertTrue(all(ms > span * 1.25 for _, ms, span in ready))

    def test_real_audio_consumer_uses_only_one_source_revision(self):
        class FakeTts:
            def __init__(self):
                self.calls = []
            def stream(self, cue):
                self.calls.append(cue.number)
                return [[0.0, 0.25, -0.25]]
        with tempfile.TemporaryDirectory() as root:
            store = VoiceoverWavStore(Path(root))
            tts = FakeTts()
            ready = []
            sink = VieNeuBatchConsumer(
                wav_store=store, tts=tts, voice_id="v3turbo_test",
                on_audio_ready=lambda revision, cue, receipt:
                    ready.append((revision.version, cue.number, receipt.tts_key)))
            self.assertEqual(len(sink(mkrev(cues=2))), 2)
            self.assertEqual(len(ready), 2)
            self.assertEqual([row[1] for row in ready], [1, 2])
            self.assertEqual(len(sink(mkrev(cues=2))), 2)
            self.assertEqual(tts.calls, [1, 2])


if __name__ == "__main__":
    unittest.main()
