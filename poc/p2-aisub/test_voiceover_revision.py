"""Offline regressions for subtitle->voice fan-out; no provider or TV."""
from __future__ import annotations

from dataclasses import dataclass, replace
import unittest

from cue_pipeline import Cue, render
from voiceover_revision import plan_voiceover, assess_voice_fit, ADAPTIVE_VOICE_ID


@dataclass(frozen=True)
class SubtitleRevision:
    """Test-shaped #179 revision until the candidate merges into main."""
    version: int
    source_sha256: str
    media_key: str
    fmt: str
    translated_count: int
    total_count: int
    last_end_ms: int
    sha256: str
    payload: bytes


A = "media." + "a" * 64
B = "media." + "b" * 64


def revision(n: int, *, version: int = 1,
             media: str = A, text_prefix: str = "Lời Việt") -> SubtitleRevision:
    import hashlib
    cues = tuple(Cue(i, (i - 1) * 2000, (i - 1) * 2000 + 1800,
                     f"{text_prefix} {i}") for i in range(1, n + 1))
    data = render(cues, "srt")
    return SubtitleRevision(version, "e" * 64, media, "srt", n, 170,
                            cues[-1].end_ms,
                            hashlib.sha256(data).hexdigest(), data)


class VoiceoverRevisionTests(unittest.TestCase):
    def test_cinematic_key_version_isolated_without_new_voice_id(self):
        import hashlib, json
        from voiceover_revision import HA_MY_VOICE_ID
        rev = revision(1)
        for voice, profile in ((ADAPTIVE_VOICE_ID, "ma_cinematic_v1"),
                               (HA_MY_VOICE_ID, "hm_cinematic_v1"),
                               ("legacy", None)):
            plan = plan_voiceover(rev, voice_id=voice)
            cue, = plan.new_cues
            raw = {"schema": "TTV-VOICEOVER-CUE-V1", "media_key": rev.media_key,
                   "source_sha256": rev.source_sha256, "voice_id": voice,
                   "number": cue.number, "start_ms": cue.start_ms,
                   "end_ms": cue.end_ms, "text": cue.text}
            def key():
                return hashlib.sha256(json.dumps(raw, ensure_ascii=False,
                    sort_keys=True, separators=(",", ":")).encode()).hexdigest()
            old = key()
            self.assertEqual(plan.voice_id, voice)
            self.assertEqual(cue.mastering_profile, profile)
            if profile is not None:
                self.assertNotEqual(cue.tts_key, old)
                raw["mastering_profile"] = profile
            self.assertEqual(cue.tts_key, key())

    def test_avd19_all_cache_keys_distinct_and_timing_equal(self):
        from voiceover_revision import ADAPTIVE_VOICE_IDS, AVD19_VOICE_IDS
        rev = revision(2)
        plans = [plan_voiceover(rev, voice_id=v) for v in ADAPTIVE_VOICE_IDS]
        keys = [c.tts_key for p in plans for c in p.new_cues]
        self.assertEqual(len(ADAPTIVE_VOICE_IDS), 6)
        self.assertEqual(len(AVD19_VOICE_IDS), 4)
        self.assertEqual(len(keys), len(set(keys)))
        self.assertEqual(len({tuple((c.number, c.start_ms, c.end_ms, c.text)
                                    for c in p.new_cues) for p in plans}), 1)

    def test_avd19_r3_changes_only_selected_single_and_group_cache_keys(self):
        import hashlib
        from unittest.mock import patch
        from voiceover_revision import (AVD19_VOICE_IDS, MA_V1_VOICE_ID,
            HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID,
            CINEMATIC_MASTERING_PROFILES, SYNTHESIS_RECIPE_IDS)
        rows = (Cue(1, 0, 1000, "Xin chào."),
                Cue(2, 1100, 2400, "Nếu có thể,"),
                Cue(3, 2450, 4000, "hãy chờ tôi."))
        payload = render(rows, "srt")
        rev = replace(revision(3), total_count=3, last_end_ms=4000,
                      payload=payload, sha256=hashlib.sha256(payload).hexdigest())
        def plans():
            return {v: plan_voiceover(rev, voice_id=v).new_cues for v in AVD19_VOICE_IDS}
        with patch.dict(SYNTHESIS_RECIPE_IDS, {}, clear=True), patch.dict(
                CINEMATIC_MASTERING_PROFILES, {HR03_VOICE_ID: "reference_cinematic_v1"}):
            old = plans()
        new = plans()
        self.assertEqual(old[MA_V1_VOICE_ID], new[MA_V1_VOICE_ID])
        for v in (HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID):
            self.assertEqual(len(new[v]), 2)
            self.assertEqual(new[v][1].covered_count, 2)
            self.assertEqual([(c.number, c.last_number, c.start_ms, c.end_ms, c.text)
                              for c in old[v]],
                             [(c.number, c.last_number, c.start_ms, c.end_ms, c.text)
                              for c in new[v]])
            self.assertTrue({c.tts_key for c in old[v]}.isdisjoint(
                            c.tts_key for c in new[v]))
        self.assertEqual(new[HR03_VOICE_ID][0].mastering_profile, "mc_avd19_r3_e")

    def test_avd19_r3_mc_mastering_preserves_pcm_length(self):
        import math, struct
        from voiceover_audio_store import _EQ, _master_pcm
        self.assertEqual(_EQ["mc_avd19_r3_e"],
                         ((180, 1.6, .6), (330, 1.4, -.6), (3000, 1.5, .8)))
        raw = b"".join(struct.pack("<h", round(5000 * math.sin(i * .13)))
                       for i in range(4800))
        chosen = _master_pcm(raw, "mc_avd19_r3_e", 48000)
        baseline = _master_pcm(raw, "reference_cinematic_v1", 48000)
        self.assertEqual(len(chosen), len(raw))
        self.assertNotEqual(chosen, baseline)
        self.assertEqual(chosen, _master_pcm(raw, "mc_avd19_r3_e", 48000))

    def test_first_batch_and_next_batch_only_new_cues(self):
        first = plan_voiceover(revision(50), voice_id="viet_nam_voice")
        self.assertEqual(len(first.new_cues), 50)
        self.assertEqual(first.new_cues[0].number, 1)
        self.assertEqual(first.new_cues[-1].number, 50)
        keys = tuple(x.tts_key for x in first.new_cues)
        second = plan_voiceover(revision(170, version=2),
                                voice_id="viet_nam_voice",
                                completed_keys=keys)
        self.assertEqual(len(second.new_cues), 120)
        self.assertEqual(second.new_cues[0].number, 51)
        self.assertEqual(second.new_cues[-1].number, 170)
        repeated = plan_voiceover(revision(50), voice_id="viet_nam_voice",
                                  completed_keys=keys)
        self.assertTrue(repeated.is_caught_up)

    def test_wrong_film_voice_or_mutated_old_translation_never_reuses_audio(self):
        keys = tuple(x.tts_key for x in plan_voiceover(
            revision(2), voice_id="preset_a").new_cues)
        for changed in (
            dict(revision=revision(3, media=B), voice_id="preset_a"),
            dict(revision=revision(3), voice_id="preset_b"),
            dict(revision=revision(3, text_prefix="Changed"), voice_id="preset_a"),
        ):
            with self.subTest(changed=changed), self.assertRaisesRegex(
                    ValueError, "VOICEOVER_RECEIPT_PREFIX_MISMATCH"):
                plan_voiceover(changed["revision"], voice_id=changed["voice_id"],
                               completed_keys=keys)

    def test_missing_or_failed_audio_not_marked_completed(self):
        first = plan_voiceover(revision(2), voice_id="v")
        one_done = (first.new_cues[0].tts_key,)
        repeated = plan_voiceover(revision(2), voice_id="v",
                                  completed_keys=one_done)
        self.assertEqual([x.number for x in repeated.new_cues], [2])

    def test_invalid_digest_count_and_receipt_rejected(self):
        base = revision(2)
        with self.assertRaisesRegex(ValueError, "DIGEST"):
            plan_voiceover(replace(base, sha256="0" * 64), voice_id="voice")
        with self.assertRaisesRegex(ValueError, "CUES_INVALID"):
            plan_voiceover(replace(base, translated_count=3), voice_id="voice")
        with self.assertRaisesRegex(ValueError, "AHEAD"):
            plan_voiceover(base, voice_id="voice", completed_keys=("0"*64,)*3)

    def test_adaptive_group_stable_at_partial_revision_boundary(self):
        import hashlib
        rows = (Cue(1, 0, 1000, "Xin chào."),
                Cue(2, 1100, 2400, "Nếu có thể,"),
                Cue(3, 2450, 4000, "hãy chờ tôi."))
        def make(n):
            payload = render(rows[:n], "srt")
            return replace(revision(n), version=n, total_count=3,
                           last_end_ms=rows[n-1].end_ms, payload=payload,
                           sha256=hashlib.sha256(payload).hexdigest())
        first = plan_voiceover(make(2), voice_id=ADAPTIVE_VOICE_ID)
        self.assertEqual([c.number for c in first.new_cues], [1])
        full = plan_voiceover(make(3), voice_id=ADAPTIVE_VOICE_ID,
                              completed_keys=(first.new_cues[0].tts_key,))
        self.assertEqual(full.completed_count, 1)
        group, = full.new_cues
        self.assertEqual((group.number, group.last_number, group.covered_count),
                         (2, 3, 2))
        self.assertEqual((group.start_ms, group.end_ms), (1100, 4000))
        self.assertEqual(group.text, "Nếu có thể, hãy chờ tôi.")
        self.assertEqual(group.mastering_profile, "ma_cinematic_v1")
        self.assertTrue(plan_voiceover(make(3), voice_id=ADAPTIVE_VOICE_ID,
            completed_keys=(first.new_cues[0].tts_key, group.tts_key)).is_caught_up)
        # Legacy cache identity and behavior remain independent.
        self.assertEqual(len(plan_voiceover(make(3), voice_id="legacy").new_cues), 3)

    def test_ha_my_reuses_adaptive_grouping_but_not_mai_anh_cache(self):
        from voiceover_revision import HA_MY_VOICE_ID
        import hashlib
        rows = (Cue(1, 0, 1000, "Nghe này,"), Cue(2, 1100, 2300, "chúng ta đi thôi."))
        payload = render(rows, "srt")
        rev = SubtitleRevision(1, "e"*64, A, "srt", 2, 2, 2300,
                               hashlib.sha256(payload).hexdigest(), payload)
        a = plan_voiceover(rev, voice_id=ADAPTIVE_VOICE_ID).new_cues
        b = plan_voiceover(rev, voice_id=HA_MY_VOICE_ID).new_cues
        self.assertEqual(len(a), 1)
        self.assertEqual(len(b), 1)
        self.assertEqual((a[0].number, a[0].last_number, a[0].start_ms, a[0].end_ms, a[0].text),
                         (b[0].number, b[0].last_number, b[0].start_ms, b[0].end_ms, b[0].text))
        self.assertNotEqual(a[0].tts_key, b[0].tts_key)

    def test_adaptive_does_not_join_explicit_turns_or_large_gap(self):
        import hashlib
        for text, start in (("- hãy chờ tôi.", 1050),
                            ("Hãy chờ tôi.", 1050),
                            ("hãy chờ tôi.", 1500),
                            ("hãy chờ tôi.\n- Đi thôi!", 1050)):
            with self.subTest(text=text, start=start):
                rows = (Cue(1, 0, 1000, "Nếu có thể,"),
                        Cue(2, start, 3000, text))
                payload = render(rows, "srt")
                rev = replace(revision(2), total_count=2, last_end_ms=3000,
                              payload=payload,
                              sha256=hashlib.sha256(payload).hexdigest())
                self.assertEqual(len(plan_voiceover(
                    rev, voice_id=ADAPTIVE_VOICE_ID).new_cues), 2)

    def test_adaptive_final_open_tail_not_lost(self):
        import hashlib
        payload = render((Cue(1, 0, 1000, "Nếu có thể,"),), "srt")
        rev = replace(revision(1), total_count=1, last_end_ms=1000,
                      payload=payload, sha256=hashlib.sha256(payload).hexdigest())
        self.assertEqual(len(plan_voiceover(
            rev, voice_id=ADAPTIVE_VOICE_ID).new_cues), 1)

    def test_audio_fit_fallback_not_clipped(self):
        self.assertEqual(assess_voice_fit(cue_duration_ms=2000,
                                          audio_duration_ms=1700), "PLAY_AS_IS")
        self.assertEqual(assess_voice_fit(cue_duration_ms=2000,
                                          audio_duration_ms=2400), "TIME_STRETCH")
        self.assertEqual(assess_voice_fit(cue_duration_ms=2000,
                                          audio_duration_ms=2800),
                         "REWRITE_OR_USE_ORIGINAL_AUDIO")


if __name__ == "__main__":
    unittest.main()
