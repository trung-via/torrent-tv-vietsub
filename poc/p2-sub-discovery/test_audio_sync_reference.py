import unittest
from dataclasses import replace

from audio_sync_reference import (
    FRAME_BYTES, FRAME_MS, AudioReference, SpeechWindow, assess_audio, build_reference,
    speech_windows,
)
from cue_pipeline import Cue


def mask_audio():
    # Authored frame pattern, eighteen dialogue regions separated by 1.5 s.
    mask = [False] * 50
    for _ in range(18):
        mask += [True] * 35 + [False] * 50
    return b"".join(bytes([int(f)]) * FRAME_BYTES for f in mask)


def detect(frame, rate):
    assert rate == 16000
    return bool(frame[0])


class AudioReferenceTests(unittest.TestCase):
    def test_windows_are_real_time_and_short_regions_remain(self):
        pcm = mask_audio()
        rows = speech_windows(pcm, detect)
        self.assertEqual(len(rows), 18)
        self.assertEqual(rows[0].start_ms, 50 * FRAME_MS - 300)
        self.assertEqual(rows[0].end_ms, 85 * FRAME_MS + 300)
        self.assertEqual(len(speech_windows(bytes(FRAME_BYTES) + b"\1" * FRAME_BYTES, detect)), 1)

    def test_complete_reference_and_offset_candidate(self):
        pcm = mask_audio()
        i = iter(range(18))
        ref = build_reference(pcm, audio_origin_ms=0,
                              media_duration_ms=len(pcm) // 32,
                              language="en", detect=detect,
                              transcribe=lambda *_: f"Original utterance number {next(i)} today.")
        self.assertTrue(ref.transcript_complete)
        source = tuple(replace(c, start_ms=c.start_ms + 24_023,
                               end_ms=c.end_ms + 24_023) for c in ref.cues)
        result = assess_audio(source, source_language="en", reference=ref)
        self.assertEqual((result.status, result.offset_ms), ("ALIGNED", -24_023))

    def test_partial_and_failed_asr_never_claim_completeness(self):
        pcm = mask_audio()
        i = iter(range(18))
        def transcribe(*_):
            n = next(i)
            return "[BLANK_AUDIO]" if n == 7 else f"Original utterance number {n} today."
        ref = build_reference(pcm, audio_origin_ms=1000,
                              media_duration_ms=len(pcm) // 32 + 2000,
                              language="en", detect=detect, transcribe=transcribe)
        self.assertFalse(ref.transcript_complete)
        self.assertEqual(ref.failed_windows, 1)
        self.assertEqual(len(ref.cues), 17)
        self.assertEqual(ref.windows[0].start_ms, 1000 + 50 * FRAME_MS - 300)

    def test_single_digit_orthography_not_semantic_substitution(self):
        rows = tuple(Cue(i + 1, 60_000 + i * 5000, 62_000 + i * 5000,
                         f"There are four lamps in room letter {chr(65+i)}.")
                     for i in range(12))
        alt = tuple(replace(c, text=c.text.replace("four", "4")) for c in rows)
        ref = AudioReference(alt, tuple(SpeechWindow(c.start_ms, c.end_ms) for c in alt),
                             0, True, "en")
        self.assertEqual(assess_audio(rows, source_language="en", reference=ref).status, "IN_SYNC")
        wrong = tuple(replace(c, text=c.text.replace("four", "for")) for c in rows)
        self.assertFalse(assess_audio(wrong, source_language="en", reference=ref).dialogue_equal)
        self.assertEqual(rows[0].text.split()[2], "four")

    def test_duration_mismatch_fails_without_transcription(self):
        pcm = mask_audio()
        with self.assertRaisesRegex(ValueError, "DURATION_CONFLICT"):
            build_reference(pcm, audio_origin_ms=0, media_duration_ms=1000,
                            language="en", detect=detect,
                            transcribe=lambda *_: self.fail("Unexpected ASR"))


if __name__ == "__main__":
    unittest.main()
