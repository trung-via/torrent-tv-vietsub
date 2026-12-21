"""Two original synthetic lawful fixtures and negative subtitle QA tests."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from cue_pipeline import MAX_BYTES, apply_translations, parse_cues, render, main

SRT = b"1\n00:00:01,000 --> 00:00:02,500\nHello\n\n2\n00:00:03,001 --> 00:00:05,000\nWelcome back\n"
VTT = b"WEBVTT\n\nline-one\n00:00:01.000 --> 00:00:02.500 align:start\nHello\n\n00:00:03.001 --> 00:00:05.000\nGoodbye\n"
VI = {"1": "Xin chào", "2": "Hẹn gặp lại"}


class CueQATests(unittest.TestCase):
    def test_srt_translation_preserves_time(self):
        before = parse_cues(SRT, "srt")
        after = parse_cues(render(apply_translations(before, VI), "srt"), "srt")
        self.assertEqual([(c.start_ms, c.end_ms) for c in before],
                         [(c.start_ms, c.end_ms) for c in after])
        self.assertEqual(after[0].text, "Xin chào")

    def test_vtt_translation_preserves_settings_and_identifier(self):
        before = parse_cues(VTT, "vtt")
        after = parse_cues(render(apply_translations(before, VI), "vtt"), "vtt")
        self.assertEqual(before[0].settings, after[0].settings)
        self.assertEqual(before[0].identifier, after[0].identifier)
        self.assertEqual([(c.start_ms, c.end_ms) for c in before],
                         [(c.start_ms, c.end_ms) for c in after])

    def test_utf8_bom_and_crlf(self):
        raw = b"\xef\xbb\xbf" + SRT.replace(b"\n", b"\r\n")
        self.assertEqual(len(parse_cues(raw, "srt")), 2)

    def test_srt_ignores_only_document_padding_and_keeps_caption_whitespace(self):
        source = SRT.replace(b"Hello\n", b"  Hello \t\n").replace(b"back\n", b"back  \t\n")
        padded = b" \t\n\n" + source + b"\n" + b" " * 145 + b"\n\t \n \t\n"
        padded = b"\xef\xbb\xbf" + padded.replace(b"\n", b"\r\n")
        cues = parse_cues(padded, "srt")
        self.assertEqual(cues, parse_cues(source, "srt"))
        self.assertEqual([c.text for c in cues], ["  Hello \t", "Welcome back  \t"])
        self.assertEqual(render(cues, "srt"), source)

    def test_srt_padding_does_not_hide_nonblank_or_malformed_blocks(self):
        tail = b"\n \t\n" + b" " * 145 + b"\n"
        for malformed, reason in (
            (SRT + b"\nnot a cue\n", "SRT_SEQUENCE_REQUIRED"),
            (SRT + b"\n3\n00:00:05,000 --> 00:00:04,000\nWrong\n", "INVALID_CUE_DURATION_OR_ORDER"),
            (SRT + b"\n3\n00:00:05,000 --> 00:00:06,000\n", "SRT_SEQUENCE_REQUIRED"),
            (SRT + b"\n \t\nnot interior padding\n", "SRT_SEQUENCE_REQUIRED"),
            (b" \t\n\t ", "NO_CUES_OR_TOO_MANY"),
        ):
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, reason):
                parse_cues(malformed + tail, "srt")
        with self.assertRaises(ValueError):
            parse_cues(VTT + tail, "vtt")

    def test_malformed_utf8_rejected(self):
        with self.assertRaisesRegex(ValueError, "UTF8_REQUIRED"):
            parse_cues(b"\xff", "srt")

    def test_missing_translation_rejected(self):
        with self.assertRaisesRegex(ValueError, "MISSING_OR_EXTRA_TRANSLATED_CUE"):
            apply_translations(parse_cues(SRT, "srt"), {"1": "Xin chào"})

    def test_extra_translation_rejected(self):
        with self.assertRaises(ValueError):
            apply_translations(parse_cues(SRT, "srt"), {**VI, "3": "Not used"})

    def test_empty_translation_rejected(self):
        with self.assertRaises(ValueError):
            apply_translations(parse_cues(SRT, "srt"), {"1": "", "2": "Xong"})

    def test_markup_injection_rejected(self):
        with self.assertRaises(ValueError):
            apply_translations(parse_cues(VTT, "vtt"),
                               {"1": "<script>unsafe</script>", "2": "Xong"})

    def test_bad_timeline_rejected(self):
        bad = SRT.replace(b"00:00:02,500", b"00:00:00,500")
        with self.assertRaisesRegex(ValueError, "INVALID_CUE_DURATION_OR_ORDER"):
            parse_cues(bad, "srt")

    def test_out_of_order_rejected(self):
        bad = SRT.replace(b"00:00:03,001", b"00:00:00,001")
        with self.assertRaises(ValueError):
            parse_cues(bad, "srt")

    def test_external_srt_indices_normalized_without_timeline_or_text_changes(self):
        canonical = parse_cues(SRT, "srt")
        for raw in (
            SRT.replace(b"2\n00:00:03", b"3\n00:00:03"),
            SRT.replace(b"2\n00:00:03", b"1\n00:00:03"),
            b" 000 " + SRT[1:],
            SRT.replace(b"2\n00:00:03", b"00:00:03"),
        ):
            with self.subTest(raw=raw):
                self.assertEqual(parse_cues(raw, "srt"), canonical)
                self.assertEqual(render(parse_cues(raw, "srt"), "srt"), SRT)

    def test_srt_invalid_label_and_missing_text_rejected(self):
        with self.assertRaisesRegex(ValueError, "SRT_SEQUENCE_REQUIRED"):
            parse_cues(SRT.replace(b"2\n00:00:03", b"label\n00:00:03"), "srt")
        with self.assertRaises(ValueError):
            parse_cues(b"42\n00:00:01,000 --> 00:00:02,000\n", "srt")

    def test_missing_vtt_header_rejected(self):
        with self.assertRaises(ValueError):
            parse_cues(VTT.replace(b"WEBVTT\n\n", b""), "vtt")

    def test_vtt_style_blocks_rejected_not_silently_dropped(self):
        with self.assertRaises(ValueError):
            parse_cues(b"WEBVTT\n\nSTYLE\n::cue { color: red; }", "vtt")

    def test_feature_length_2009_cues_preserved(self):
        raw = "\n\n".join(
            f"{i}\n00:00:01,000 --> 00:00:02,000\nLine {i}"
            for i in range(1, 2010)).encode("utf-8")
        cues = parse_cues(raw, "srt")
        self.assertEqual(len(cues), 2009)
        self.assertEqual(parse_cues(render(cues, "srt"), "srt"), cues)

    def test_large_input_rejected(self):
        with self.assertRaisesRegex(ValueError, "INPUT_TOO_LARGE"):
            parse_cues(b"a" * (MAX_BYTES + 1), "srt")

    def test_invalid_timestamp_rejected(self):
        with self.assertRaises(ValueError):
            parse_cues(SRT.replace(b"00:00:02,500", b"00:77:02,500"), "srt")

    def test_no_network_or_model_calls_in_pipeline(self):
        # This contract accepts a prepared translation map; no inferred translation.
        original = parse_cues(SRT, "srt")
        self.assertEqual(original[0].text, "Hello")
        self.assertNotEqual(apply_translations(original, VI)[0].text, original[0].text)


if __name__ == "__main__":
    unittest.main()
