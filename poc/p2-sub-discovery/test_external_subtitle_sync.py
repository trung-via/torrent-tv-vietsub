import unittest
from dataclasses import replace
from pathlib import Path
from tempfile import TemporaryDirectory
import json

from cue_pipeline import Cue, parse_cues, render
from external_subtitle_sync import assess, corrected_srt


def example():
    return tuple(Cue(i + 1, 60_000 + i * 37_000, 62_000 + i * 37_000,
                     f"Unique sentence about numbered item {i}.")
                 for i in range(15))


def shift(cues, ms):
    return tuple(replace(c, start_ms=c.start_ms + ms, end_ms=c.end_ms + ms)
                 for c in cues)


def measure(source, reference, complete=True, language="en"):
    return assess(source, reference, source_language=language,
                  reference_language="en", reference_complete=complete)


class ExternalSyncTests(unittest.TestCase):
    def test_fix_late_and_early_without_losing_cues(self):
        ref = example()
        for offset in (24_023, -29_999, 30_000, -30_000, 0):
            with self.subTest(offset=offset):
                source = shift(ref, offset)
                result = measure(source, ref)
                self.assertEqual(result.offset_ms, -offset)
                self.assertEqual(result.status, "ALIGNED" if offset else "IN_SYNC")
                raw = render(source, "srt")
                self.assertEqual(parse_cues(corrected_srt(raw, result, duration_ms=700_000), "srt"), ref)
                self.assertEqual(parse_cues(raw, "srt"), source)

    def test_partial_reference_is_not_full_sync(self):
        ref = example()
        source = shift(ref, 24_000)
        result = measure(source, ref[:10], complete=False)
        self.assertEqual((result.status, result.offset_ms), ("OFFSET_ESTIMATED", -24_000))
        with self.assertRaisesRegex(ValueError, "UNVERIFIED"):
            corrected_srt(render(source, "srt"), result, duration_ms=700_000)

    def test_missing_dialogue_not_corrected(self):
        ref = example()
        source = shift(ref[:6] + ref[7:], 24_000)
        result = measure(source, ref)
        self.assertEqual(result.status, "CONTENT_UNVERIFIED")
        self.assertFalse(result.dialogue_equal)

    def test_multiple_missing_caption_windows_are_distinguished(self):
        ref = example()
        source = shift(ref[:6] + ref[8:], 24_000)
        result = measure(source, ref)
        self.assertEqual(result.status, "MISSING_DIALOGUE")
        self.assertEqual(result.missing_windows, 2)

    def test_edition_discontinuity_not_constant(self):
        ref = example()
        source = shift(ref[:8], 8_000) + shift(ref[8:], 23_000)
        self.assertEqual(measure(source, ref).status, "NONCONSTANT")

    def test_out_of_range(self):
        ref = example()
        self.assertEqual(measure(shift(ref, 30_001), ref).status, "OFFSET_OUT_OF_RANGE")

    def test_different_language_not_text_alignment(self):
        ref = example()
        self.assertEqual(measure(shift(ref, 24_000), ref, language="fr").status, "UNVERIFIED")

    def test_nonunique_refrain_is_not_anchor(self):
        ref = tuple(replace(c, text="Repeated identical dialogue.") for c in example())
        self.assertEqual(measure(shift(ref, 24_000), ref).status, "UNVERIFIED")

    def test_no_clipping_or_loss(self):
        ref = example()
        source = shift(ref, 24_000)
        result = measure(source, ref)
        with self.assertRaisesRegex(ValueError, "OUTSIDE_MEDIA"):
            corrected_srt(render(source, "srt"), result, duration_ms=100_000)

    def test_native_acquirer_stable_derived_asset_and_cache_consumer(self):
        from agy_v13_browser_evidence import make_v13_acquirer
        from agy_v13_native_producer import NativeBrowserProducer, native_cache_verified, _job
        from owner_selected_file_resolver import _fingerprint, TorrServerSelectedFile
        from owner_embedded_smart_seek import EmbeddedIndex, EmbeddedCapture, save_capture
        from dual_subtitle_catalog import DualSubtitleCatalog
        from opensubtitles import write_private_cache
        from test_agy_v13_browser_evidence import MEDIA, proof
        refs = example()
        raw = render(shift(refs, 24_023), "srt")
        downloaded = proof(raw)
        calls = []
        fp = _fingerprint(*MEDIA.key)
        with TemporaryDirectory() as td:
            root = Path(td)
            idx = EmbeddedIndex(fp, 10_000, 1, 1_000_000, 0, 10_000,
                                "b" * 64, tuple((c.start_ms, i * 10, 0)
                                                for i, c in enumerate(refs)))
            captured = EmbeddedCapture(idx, tuple((i, c.start_ms, c.end_ms, c.text)
                                       for i, c in enumerate(refs)), "COMPLETE", len(refs))
            save_capture(root, captured)
            selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, idx.file_size)
            def execute(*_):
                calls.append(1)
                return downloaded
            runner = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24),
                                           execute=execute, sync_selected=lambda _: selected)
            acquire = make_v13_acquirer(runner)
            derived = acquire(MEDIA, root)
            self.assertEqual(parse_cues(derived.contents, "srt"), refs)
            job = _job(root, MEDIA)
            self.assertEqual((job / "download.bin").read_bytes(), raw)
            self.assertTrue(native_cache_verified(root, MEDIA, derived.sha256, derived.cues))
            path = write_private_cache(root, MEDIA, derived)
            catalog = DualSubtitleCatalog(root, native=True)
            catalog.record(MEDIA, fp, "ai_en", derived, path, release_matched=True)
            self.assertEqual(catalog.read(MEDIA, fp, "ai_en").sha256, derived.sha256)
            self.assertEqual(acquire(MEDIA, root), derived)
            self.assertEqual(calls, [1])
            receipt = job / "external-sync.json"
            row = json.loads(receipt.read_bytes())
            row["offset_ms"] += 1
            receipt.write_text(json.dumps(row), encoding="utf-8")
            self.assertFalse(native_cache_verified(root, MEDIA, derived.sha256, derived.cues))

    def test_only_uncorrectable_candidate_spends_existing_replacement(self):
        from agy_v13_browser_evidence import make_v13_acquirer
        from agy_v13_native_producer import NativeBrowserProducer, owner_excluded_source
        from owner_selected_file_resolver import _fingerprint, TorrServerSelectedFile
        from owner_embedded_smart_seek import EmbeddedIndex, EmbeddedCapture, save_capture
        from test_agy_v13_browser_evidence import MEDIA, proof
        import hashlib
        ref = example()
        rejected = proof(render(shift(ref, 31_000), "srt"))
        eligible = proof(render(shift(ref, 24_000), "srt"))
        eligible = replace(eligible,
            outcomes=tuple(json.loads(json.dumps(x).replace("111", "333")) for x in eligible.outcomes),
            artifacts=tuple({**x, "candidate_refs": ["/en/download/sub/333"]} for x in eligible.artifacts))
        calls = []
        fp = _fingerprint(*MEDIA.key)
        with TemporaryDirectory() as td:
            root = Path(td)
            idx = EmbeddedIndex(fp, 10_000, 1, 1_000_000, 0, 10_000,
                                "b" * 64, tuple((c.start_ms, i * 10, 0)
                                                for i, c in enumerate(ref)))
            save_capture(root, EmbeddedCapture(idx, tuple((i, c.start_ms, c.end_ms, c.text)
                         for i, c in enumerate(ref)), "COMPLETE", len(ref)))
            selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, idx.file_size)
            def execute(req, *_):
                calls.append(req.excluded_candidate_id)
                return rejected if len(calls) == 1 else eligible
            runner = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24),
                                           execute=execute, sync_selected=lambda _: selected)
            acquire = make_v13_acquirer(runner)
            derived = acquire(MEDIA, root)
            self.assertEqual(parse_cues(derived.contents, "srt"), ref)
            self.assertEqual(calls, [None, "111"])
            self.assertTrue(owner_excluded_source(root, MEDIA,
                            hashlib.sha256(rejected.download_bytes).hexdigest()))
            self.assertEqual(acquire(MEDIA, root), derived)
            self.assertEqual(calls, [None, "111"])

    def test_cached_native_original_uses_later_complete_reference_without_reacquire(self):
        from agy_v13_browser_evidence import make_v13_acquirer
        from agy_v13_native_producer import NativeBrowserProducer, _job, retained_presentation_offset
        from owner_selected_file_resolver import _fingerprint, TorrServerSelectedFile
        from owner_embedded_smart_seek import EmbeddedIndex, EmbeddedCapture, save_capture
        from test_agy_v13_browser_evidence import MEDIA, proof
        import hashlib
        ref = example()
        downloaded = proof(render(shift(ref, 24_023), "srt"))
        calls = []
        with TemporaryDirectory() as td:
            root = Path(td)
            idx = EmbeddedIndex(_fingerprint(*MEDIA.key), 10_000, 1, 1_000_000, 0, 10_000,
                         "b" * 64, tuple((c.start_ms, i*10, 0) for i,c in enumerate(ref)))
            partial = EmbeddedCapture(idx, tuple((i,c.start_ms,c.end_ms,c.text) for i,c in enumerate(ref[:10])), "PARTIAL", 10)
            save_capture(root, partial)
            selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, idx.file_size)
            def execute(*_): calls.append(1); return downloaded
            acquirer = make_v13_acquirer(NativeBrowserProducer(profile=root, probe=lambda _: (7200,24),
                                         execute=execute, sync_selected=lambda _: selected))
            original = acquirer(MEDIA, root)
            job = _job(root, MEDIA)
            def offset(sha=original.sha256, record=selected):
                return retained_presentation_offset(root, MEDIA, source_sha=sha, selected=record)
            self.assertEqual(offset(), 0)
            complete = EmbeddedCapture(idx, tuple((i,c.start_ms,c.end_ms,c.text) for i,c in enumerate(ref)), "COMPLETE", len(ref))
            save_capture(root, complete)
            before = {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
                      for p in root.rglob("*") if p.is_file()}
            self.assertEqual(offset(), -24023)
            self.assertEqual(offset(hashlib.sha256(render(ref,"srt")).hexdigest()), 0) # already aligned derivative
            self.assertEqual(offset(record=replace(selected,length=9000)), 0)
            self.assertEqual(offset(record=replace(selected,id=selected.id+1)), 0)
            self.assertEqual(before, {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
                                     for p in root.rglob("*") if p.is_file()})
            self.assertFalse((job/"external-sync.json").exists())
            self.assertEqual(calls,[1])

    def test_partial_reference_retains_original_and_measured_offset(self):
        from agy_v13_browser_evidence import make_v13_acquirer
        from agy_v13_native_producer import NativeBrowserProducer, _job
        from owner_selected_file_resolver import _fingerprint, TorrServerSelectedFile
        from owner_embedded_smart_seek import EmbeddedIndex, EmbeddedCapture, save_capture
        from test_agy_v13_browser_evidence import MEDIA, proof
        ref = example()
        downloaded = proof(render(shift(ref, 24_023), "srt"))
        calls = []
        with TemporaryDirectory() as td:
            root = Path(td)
            idx = EmbeddedIndex(_fingerprint(*MEDIA.key), 10_000, 1, 1_000_000, 0,
                                10_000, "b" * 64, tuple((c.start_ms, i * 10, 0)
                                                       for i, c in enumerate(ref)))
            save_capture(root, EmbeddedCapture(idx, tuple((i, c.start_ms, c.end_ms, c.text)
                         for i, c in enumerate(ref[:10])), "PARTIAL", 10))
            selected = TorrServerSelectedFile(MEDIA.file_index, MEDIA.filename, idx.file_size)
            def execute(*_):
                calls.append(1)
                return downloaded
            runner = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24),
                                           execute=execute, sync_selected=lambda _: selected)
            original = make_v13_acquirer(runner)(MEDIA, root)
            self.assertEqual(original.contents, downloaded.download_bytes)
            self.assertEqual(calls, [1])
            job = _job(root, MEDIA)
            self.assertFalse((job / "external-sync.json").exists())
            observation = json.loads((job / "evidence.json").read_bytes())["timeline_observation"]
            self.assertEqual(observation["selected_file_sync"]["status"], "OFFSET_ESTIMATED")
            self.assertEqual(observation["selected_file_sync"]["offset_ms"], -24_023)
            self.assertFalse(observation["selected_file_sync"]["reference_complete"])


if __name__ == "__main__":
    unittest.main()
