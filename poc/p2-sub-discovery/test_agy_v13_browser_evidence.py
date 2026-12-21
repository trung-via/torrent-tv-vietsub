"""Offline V13.1 Owner contract; never starts AGY, Chrome, network or TV."""
from dataclasses import replace
import hashlib
import io
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import unittest
from unittest import mock
from types import SimpleNamespace
import zipfile

from agy_opensubtitles_acquisition import AgyEnglishUnavailable
from agy_v13_browser_evidence import (
    BrowserEvidence, BrowserRequest, make_v13_acquirer, verify_evidence, timeline_observation,
    ConfirmedCandidateMismatch,
    RECIPE, RECIPE_V13_1, RECIPE_V13_4, RECIPE_VERSION, VERIFICATION_REVISION,
)
from automatic_lean120_worker import AutomaticLean120Worker
from automatic_vietsub_flow import build_owner_auto_flow
from lean120_api import ModelProfile
from owner_r2_progressive_worker import R2ProgressiveWorker
from owner_r2_verified_processor import R2VerifiedV3Processor
from owner_p3_p4_runtime import _native_owner_factory, _serve_and_consume
from p3_owner_state_wiring_r2 import R2OwnerP3StatusComposition
from p3_signed_signal_to_owner import SignedP3ToOwner
from test_automatic_lean120_worker import handoff
from verified_v3_processor import VerifiedV3Processor
from brain_english_inbox import acquire_brain_english
from matcher import Media
from test_agy_opensubtitles_acquisition import NAME, MATCH, srt

MEDIA = Media("personal", "a" * 40, 2, NAME)
URL = "https://www.opensubtitles.org"
LIST = URL + "/en/search/sublanguageid-eng/moviename-example"
TITLE = "Example Film subtitles English | 2 subtitles"


def out(n, data):
    return {"event": n, "tool": "evaluate_script", "output": data}


def proof(blob=None):
    blob = srt() if blob is None else blob
    def detail(n):
        return {"url": URL + f"/en/subtitles/{n}/example-en",
                "btnVisible": True, "fieldsetText": "Visible download",
                "downloadHref": f"/en/subtitleserve/sub/{n}"}
    rows = [{"href": "/en/subtitles/111/example-en", "lang": "english",
             "release": MATCH, "release_group": "grp"},
            {"href": "/en/subtitles/222/example-en", "lang": "flag en",
             "release": "Example.Film.2017.BluRay-ALT", "release_group": "alt"}]
    listing = {"url": LIST, "heading": "Example Film English",
               "page_title": TITLE, "count_scope": "filtered_results",
               "count_label": TITLE, "total_english": 2,
               "has_next": False, "rows": rows}
    click = {"clicked": True, "id": "111", "pageUrl": detail(111)["url"],
             "href": detail(111)["downloadHref"], "downloaderChecked": False}
    artifact = {"copied_to_job": True, "candidate_refs": ["/en/download/sub/111"],
                "bytes": len(blob), "sha256": hashlib.sha256(blob).hexdigest()}
    return BrowserEvidence(MEDIA, 7200, 24, (out(1, listing), out(2, detail(222)),
                          out(3, detail(111)), out(4, click)), (artifact,), blob, True)


def feature_srt(last_start, count=507):
    """Synthetic full-feature timeline, no subtitle text from live media."""
    def clock(seconds):
        h, remaining = divmod(seconds, 3600)
        m, sec = divmod(remaining, 60)
        return f"{h:02d}:{m:02d}:{sec:02d},000"
    times = [last_start * i // (count - 1) for i in range(count)]
    return ("\n\n".join(
        f"{i}\n{clock(t)} --> {clock(t+1)}\nSynthetic dialogue {i}"
        for i, t in enumerate(times, 1)
    ) + "\n").encode()


def compact_croatian_proof(*, row_extra=None, detail_extra=None):
    base = proof(feature_srt(8573, 1279))
    page = URL + "/en/subtitles/111/example-hr"
    download = URL + "/en/subtitleserve/sub/111"
    listing = {"url": URL + "/en/search/sublanguageid-all/idmovie-555",
               "rows": [{"href": page, "lang": "Croatian", "code": "hr",
                         "rel": MATCH, **(row_extra or {})}]}
    detail = {"url": page, "candidate_id": "111", "lang": "Croatian",
              "language_code": "hr", "btnVisible": True, "downloadHref": download,
              "fieldsetText": "Visible download", **(detail_extra or {})}
    click = {"clicked": True, "id": "111", "pageUrl": page, "href": download,
             "downloaderChecked": False}
    return replace(base, outcomes=(out(1, listing), out(2, detail), out(3, click)),
                   duration_seconds=8942.066, fps=30)


class V13EvidenceTests(unittest.TestCase):
    def test_fresh_title_mismatch_and_large_video_overrun_reject_exact_candidate(self):
        # A mismatched release and a measured >1 minute overrun are independent
        # evidence. Neither a title warning nor a slightly long end cue is enough.
        def make(last_start, title):
            p = proof(feature_srt(last_start, 674))
            listing = p.outcomes[0]["output"]
            rows = [dict(listing["rows"][0], release=title), listing["rows"][1]]
            shown = out(1, dict(listing, rows=rows))
            return replace(p, outcomes=(shown, *p.outcomes[1:]))
        bad = make(7302, "Different Film (2017) English subtitles")
        observation = {}
        with self.assertRaises(ConfirmedCandidateMismatch) as rejected:
            verify_evidence(BrowserRequest(MEDIA), bad, observation=observation,
                            reject_bound_conflict=True)
        self.assertEqual(rejected.exception.candidate_id, "111")
        self.assertEqual(rejected.exception.source_sha256, hashlib.sha256(bad.download_bytes).hexdigest())
        self.assertIn("AGY_EN_MEDIA_RELEASE_MISMATCH", observation["quality_warnings"])
        self.assertIn("AGY_EN_ARTIFACT_OVERRUN", observation["quality_warnings"])
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA), bad).contents, bad.download_bytes)
        for candidate in (make(7258, "Different Film (2017) English subtitles"),
                          make(7302, "Example Film (2017) English subtitles"),
                          replace(bad, duration_seconds=None, fps=None)):
            with self.subTest(candidate=candidate.outcomes[0]["output"]["rows"][0]["release"],
                              duration=candidate.duration_seconds):
                self.assertEqual(verify_evidence(BrowserRequest(MEDIA), candidate,
                                 reject_bound_conflict=True).contents, candidate.download_bytes)

    def test_fresh_full_external_opening_only_rejected_but_retained_proof_unchanged(self):
        p = replace(proof(feature_srt(1790)), duration_seconds=8942.066, fps=30)
        observation = {}
        with self.assertRaises(ConfirmedCandidateMismatch) as rejected:
            verify_evidence(BrowserRequest(MEDIA), p, observation=observation,
                            reject_bound_conflict=True)
        self.assertEqual(rejected.exception.candidate_id, "111")
        self.assertEqual(rejected.exception.source_sha256, hashlib.sha256(p.download_bytes).hexdigest())
        self.assertIn("AGY_EN_FULL_EXTERNAL_OPENING_ONLY", observation["quality_warnings"])
        self.assertEqual(self.verify(p).contents, p.download_bytes)
        unknown = replace(p, duration_seconds=None, fps=None)
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA), unknown,
                                        reject_bound_conflict=True).contents, p.download_bytes)
        same_cut = replace(proof(feature_srt(8573, 1279)), duration_seconds=p.duration_seconds)
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA), same_cut,
                                        reject_bound_conflict=True).cues, 1279)

    def test_accept_compact_bound_croatian_row_and_titleless_detail(self):
        p = compact_croatian_proof()
        asset = verify_evidence(BrowserRequest(MEDIA), p, reject_bound_conflict=True)
        self.assertEqual((asset.language, asset.cues), ("hr", 1279))
        same = compact_croatian_proof(row_extra={"release": MATCH, "lang": "hrv"})
        self.assertEqual(self.verify(same).cues, 1279)

    def test_compact_aliases_never_mask_a_conflicting_release_or_language(self):
        for extra in ({"release": "Different.Film.2026.BluRay-ALT"},
                      {"language_code": "en"}, {"code": "en"}):
            p = compact_croatian_proof(row_extra=extra)
            with self.subTest(extra=extra), self.assertRaisesRegex(
                    AgyEnglishUnavailable, "SELECTED_CANDIDATE_UNBOUND"):
                self.verify(p)
        p = compact_croatian_proof(detail_extra={"language_code": "en"})
        with self.assertRaisesRegex(AgyEnglishUnavailable, "SELECTED_CANDIDATE_UNBOUND"):
            self.verify(p)

    def test_compact_row_still_requires_download_for_exact_clicked_candidate(self):
        p = compact_croatian_proof()
        other = dict(p.artifacts[0], candidate_refs=["/en/download/sub/222"])
        with self.assertRaisesRegex(AgyEnglishUnavailable, "DOWNLOAD_UNVERIFIED"):
            self.verify(replace(p, artifacts=(other,)))

    def verify(self, evidence):
        return verify_evidence(BrowserRequest(MEDIA), evidence)

    def test_exact_verified_artifact_and_recipe(self):
        request = BrowserRequest(MEDIA)
        self.assertEqual((request.model, request.thinking_level), ("gemini-4-neon-low", "low"))
        self.assertEqual(self.verify(proof()).cues, 125)
        prompt = BrowserRequest(MEDIA).prompt(duration_seconds=7200, fps=29.97)
        for value in ("RIFE interpolated", "next_href", "OpenSubtitles.org", "7200"):
            self.assertIn(value, prompt)
        self.assertNotIn("a" * 40, prompt)

    def test_compact_recipe_keeps_verifier_contract_and_rollback(self):
        self.assertEqual(RECIPE_VERSION, "V13.6-MULTI-COVERAGE-1")
        self.assertEqual(VERIFICATION_REVISION, "V13.6-MULTI-2")
        self.assertLess(len(RECIPE), len(RECIPE_V13_1) * 0.75)
        self.assertLess(len(RECIPE), len(RECIPE_V13_4))
        self.assertIn('Return ONLY compact JSON', RECIPE)
        self.assertIn('in that same action', RECIPE)
        self.assertIn('NO_PLAUSIBLE_CANDIDATE', RECIPE)
        self.assertIn('Never build a search URL', RECIPE)
        self.assertIn('If navigation returns an error, inspect the current tab once', RECIPE)
        self.assertIn('non-HI/SDH', RECIPE)
        for guidance in ("A matching filename alone is weak",
                         "compare one other plausible candidate",
                         "one more relevant visible results page",
                         "full-film match over an exact filename",
                         "return UNKNOWN, not NO_PLAUSIBLE_CANDIDATE",
                         "top-level lang or language_code"):
            self.assertIn(guidance, RECIPE)

        for guidance in ("explicitly pass the observed numeric pageId", "even after select_page",
                         "not limits or a mandatory tool sequence", "select_page only if needed",
                         "Coalesce independent reads", "do not reread confirmed data"):
            self.assertIn(guidance, RECIPE)
        prompt = BrowserRequest(MEDIA).prompt(duration_seconds=7200, fps=24)
        self.assertTrue(prompt.startswith(RECIPE))
        for key in ("language_code", "all available languages", "has_next",
                    "next_href", "fieldsetText", "downloadHref", "downloaderChecked",
                    "clicked:true", "pageId", "once", "runtime", "Stop browser actions"):
            self.assertIn(key, prompt)
        self.assertEqual(self.verify(proof()).cues, 125)

    def test_multilingual_bound_candidate_preserves_language(self):
        p = proof()
        for tag in ("fr", "ja", "ko", "ru"):
            with self.subTest(tag=tag):
                listing = dict(p.outcomes[0]["output"], url=URL+"/en/search/moviename-example")
                listing["rows"] = [dict(listing["rows"][0], lang=tag,
                    href=f"/en/subtitles/111/example-{tag}"), listing["rows"][1]]
                detail = dict(p.outcomes[2]["output"], url=URL+f"/en/subtitles/111/example-{tag}",
                              language_code=tag)
                click = dict(p.outcomes[-1]["output"], pageUrl=detail["url"])
                candidate = replace(p, outcomes=(out(1,listing), out(2,detail), out(3,click)))
                asset = self.verify(candidate)
                self.assertEqual(asset.language, tag)
                self.assertEqual(asset.contents, p.download_bytes)
                with self.assertRaises(AgyEnglishUnavailable):
                    self.verify(replace(candidate, outcomes=(out(1,listing),
                        out(2,dict(detail,language_code="en")),out(3,click))))

    def test_multilingual_detail_must_be_candidate_page(self):
        p = proof()
        detail = dict(p.outcomes[2]["output"], url=URL+"/en/download/sub/111",
                      language_code="fr", title="Example Film (2017)")
        click = p.outcomes[-1]["output"]
        with self.assertRaises(AgyEnglishUnavailable):
            self.verify(replace(p, outcomes=(out(1,detail),out(2,click))))

    def test_external_legacy_encoding_preserves_cues_and_receipts(self):
        from cue_pipeline import parse_cues
        from agy_v13_browser_evidence import _normalize_external_srt
        for tag, codec, text in (("en", "cp1252", "It\u2019s caf\u00e9."),
                                 ("ru", "cp1251", "\u041f\u0440\u0438\u0432\u0435\u0442"),
                                 ("pl", "cp1250", "\u0141\u00f3d\u017a"),
                                 ("ja", "cp932", "\u65e5\u672c\u8a9e")):
            with self.subTest(tag=tag):
                want = ("1\r\n00:00:01,123 --> 00:00:02,456\r\n"+text+"\r\n").encode("utf-8")
                raw = want.decode("utf-8").encode(codec)
                buf = io.BytesIO()
                with zipfile.ZipFile(buf, "w") as z:
                    z.writestr("source.srt", raw)
                p = proof(buf.getvalue())
                listing = dict(p.outcomes[0]["output"], url=URL+"/en/search/moviename-example")
                listing["rows"] = [dict(listing["rows"][0],lang=tag,href=f"/en/subtitles/111/example-{tag}")]
                detail = dict(p.outcomes[2]["output"],url=URL+f"/en/subtitles/111/example-{tag}",language_code=tag)
                click = dict(p.outcomes[-1]["output"],pageUrl=detail["url"])
                candidate = replace(p,outcomes=(out(1,listing),out(2,detail),out(3,click)))
                observation = {}
                asset = verify_evidence(BrowserRequest(MEDIA),candidate,observation=observation)
                self.assertEqual(asset.contents,want)
                self.assertEqual(asset.language,tag)
                self.assertEqual(parse_cues(asset.contents,"srt"),parse_cues(want,"srt"))
                self.assertEqual(observation["raw_srt_sha256"],hashlib.sha256(raw).hexdigest())
                self.assertEqual(observation["normalized_srt_sha256"],asset.sha256)
                self.assertTrue(observation["encoding_normalized"])
                self.assertEqual(_normalize_external_srt(want,tag),(want,"utf-8"))

    def test_bom_utf16_and_unsupported_encoding(self):
        from agy_v13_browser_evidence import _normalize_external_srt
        source = "1\n00:00:01,000 --> 00:00:02,000\nHi \u00e9\n"
        for raw in (source.encode("utf-16"),source.encode("utf-32")):
            self.assertEqual(self.verify(proof(raw)).contents,source.encode("utf-8"))
        with self.assertRaisesRegex(AgyEnglishUnavailable,"ENCODING_UNSUPPORTED"):
            _normalize_external_srt(b"\xffinvalid", "hi")
        with self.assertRaises(AgyEnglishUnavailable):
            self.verify(proof(b"1\n00:00:03,000 --> 00:00:02,000\ncaf\xe9\n"))

    def test_order_only_normalization_preserves_timing_text_and_ties(self):
        a = "00:00:09,010 --> 00:00:10,222 X1:10\nFirst tie  \n<em>Second line</em>"
        b = "00:00:01,123 --> 00:00:02,456\nEarly café"
        c = "00:00:09,010 --> 00:00:10,333\nSecond tie"
        def blob(*blocks):
            return ("\n\n".join(f"{i}\n{block}" for i, block in enumerate(blocks, 1)) + "\n").encode()
        raw = blob(a, b, c)
        observed = {}
        with self.assertRaisesRegex(AgyEnglishUnavailable, "TIMELINE_INVALID"):
            self.verify(proof(raw))
        for src in (raw, raw.decode().encode("utf-16"), raw.decode().encode("cp1252")):
            with self.subTest(encoding=src[:6]):
                asset = verify_evidence(BrowserRequest(MEDIA),
                    replace(proof(src), allow_order_normalization=True), observation=observed)
                self.assertEqual(asset.contents, blob(b, a, c))
                self.assertEqual(asset.cues, 3)
                self.assertEqual(observed["raw_srt_sha256"], hashlib.sha256(src).hexdigest())
                self.assertEqual(observed["normalized_srt_sha256"], asset.sha256)
                self.assertEqual(observed["encoding_normalized"], src != raw)
                self.assertTrue(observed["cue_order_normalized"])
                self.assertIn("AGY_EN_EXTERNAL_CUE_ORDER_NORMALIZED", observed["quality_warnings"])
        ordered = blob(b, a, c).replace(b"\n", b"\r\n")
        self.assertEqual(self.verify(replace(proof(ordered), allow_order_normalization=True)).contents, ordered)

    def test_order_only_does_not_trim_end_caption_whitespace(self):
        late = b"00:00:05,000 --> 00:00:06,000\r\nLater"
        early = b"00:00:01,000 --> 00:00:02,000\r\nEarlier \t "
        unordered = b"1\r\n" + late + b"\r\n\r\n2\r\n" + early + b"\r\n\r\n"
        with self.assertRaisesRegex(AgyEnglishUnavailable, "TIMELINE_INVALID"):
            self.verify(replace(proof(unordered), allow_order_normalization=True))
        ordered = b"1\r\n" + early + b"\r\n\r\n2\r\n" + late + b"\r\n\r\n"
        self.assertEqual(self.verify(replace(proof(ordered), allow_order_normalization=True)).contents,
                         ordered)

    def test_order_only_does_not_drop_invalid_or_unnumbered_metadata(self):
        head = b"1\n00:00:05,000 --> 00:00:06,000\nlater\n\n2\n00:00:01,000 --> 00:00:02,000\nearly"
        many = head + (b"\n\n3\n00:00:09,000 --> 00:00:10,000\nvalid" * 11)
        for malformed in (b"4\n00:00:06,000 --> 00:00:05,000\ninverted",
                          b"4\n00:00:06,000 --> 00:00:07,000",
                          b"4\nbad --> 00:00:07,000\nbad stamp",
                          b"NOTE not a cue number\n00:00:06,000 --> 00:00:07,000\ndata",
                          b"4\n00:00:06,000 --> 00:00:07,000\n<script>"):
            with self.subTest(malformed=malformed), self.assertRaisesRegex(AgyEnglishUnavailable, "TIMELINE_INVALID"):
                self.verify(replace(proof(many + b"\n\n" + malformed + b"\n"),
                                    allow_order_normalization=True))

    def test_zip_only_one_srt(self):
        b = io.BytesIO()
        with zipfile.ZipFile(b, "w") as z:
            z.writestr("english.srt", srt())
        self.assertEqual(self.verify(proof(b.getvalue())).cues, 125)
        b = io.BytesIO()
        with zipfile.ZipFile(b, "w") as z:
            z.writestr("a.srt", srt())
            z.writestr("b.srt", srt())
        with self.assertRaises(AgyEnglishUnavailable):
            self.verify(proof(b.getvalue()))

    def test_reject_wrong_media_stale_hash_and_bad_timing(self):
        p = proof()
        for wrong in (replace(p, media=replace(MEDIA, file_index=3)),
                      replace(p, fresh_download_verified=False),
                      replace(p, download_bytes=b"other"),
                      replace(p, fps=float("nan")),
                      proof(b"not an srt")):
            with self.subTest(wrong=wrong), self.assertRaises(AgyEnglishUnavailable):
                self.verify(wrong)

    def test_wrong_candidate_binding_and_incomplete_list(self):
        p = proof()
        a = dict(p.artifacts[0], candidate_refs=["/en/download/sub/222"])
        with self.assertRaises(AgyEnglishUnavailable):
            self.verify(replace(p, artifacts=(a,)))
        listing = out(1, dict(p.outcomes[0]["output"], has_next=True))
        self.assertEqual(self.verify(replace(p, outcomes=(listing, *p.outcomes[1:]))).cues,125)

    def test_unrelated_complete_list_does_not_veto_bound_selected_row(self):
        p = proof()
        listing = out(1, dict(p.outcomes[0]["output"], has_next=True))
        other = dict(p.outcomes[0]["output"], url=LIST + "-other")
        other["rows"] = [dict(row, href=f"/en/subtitles/{300+i}/other-en")
                         for i, row in enumerate(other["rows"])]
        self.assertEqual(self.verify(replace(p, outcomes=(listing, out(2, other), *p.outcomes[1:]))).cues,125)

    def test_conflicting_pagination_is_not_source_rejection(self):
        p = proof()
        listing = p.outcomes[0]["output"]
        conflicting = out(0, dict(listing, has_next=True,
            next_href=LIST + "/offset-40"))
        self.assertEqual(self.verify(replace(p, outcomes=(conflicting, *p.outcomes))).cues,125)

    def test_partial_row_requires_english_detail_click_and_unique_release(self):
        p=proof()
        listing=dict(p.outcomes[0]["output"])
        listing.pop("has_next")
        listing.pop("total_english")
        listing["rows"]=[listing["rows"][0]]
        partial=replace(p,outcomes=(out(1,listing),*p.outcomes[1:]))
        self.assertEqual(self.verify(partial).cues,125)
        for wrong in (replace(partial,outcomes=partial.outcomes[1:]),
                      replace(partial,outcomes=(partial.outcomes[0],partial.outcomes[1],partial.outcomes[-1])),
                      replace(partial,outcomes=partial.outcomes[:-1])):
            with self.assertRaises(AgyEnglishUnavailable):
                self.verify(wrong)
        for row in (dict(listing["rows"][0],lang="ru"),
                    dict(listing["rows"][0],release="unknown")):
            with self.assertRaises(AgyEnglishUnavailable):
                self.verify(replace(partial,outcomes=(out(1,dict(listing,rows=[row])),*partial.outcomes[1:])))
        contradiction=out(0,dict(listing,rows=[dict(listing["rows"][0],release="Different.Film.2017")]))
        with self.assertRaises(AgyEnglishUnavailable):
            self.verify(replace(partial,outcomes=(contradiction,*partial.outcomes)))

    def test_blank_row_language_has_independent_english_context(self):
        p=proof()
        listing=dict(p.outcomes[0]["output"])
        listing["rows"]=[dict(listing["rows"][0],lang="")]
        chosen=dict(p.outcomes[2]["output"],title="Example Film English subtitles")
        retained=replace(p,outcomes=(out(1,listing),out(3,chosen),p.outcomes[-1]))
        self.assertEqual(self.verify(retained).cues,125)
        self.assertEqual(self.verify(replace(retained,outcomes=(out(1,chosen),out(3,listing),p.outcomes[-1]))).cues,125)
        observation = {}
        runtime_detail = dict(chosen,fieldsetText="Visible download\nRuntime: 90 minutes")
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA),
            replace(retained,outcomes=(out(1,listing),out(3,runtime_detail),p.outcomes[-1])),
            observation=observation).cues,125)
        self.assertIn("AGY_EN_EXPLICIT_RUNTIME_CONFLICT",observation["quality_warnings"])
        # Independent English detail still binds the candidate when list
        # filtering was not observed; missing year is advisory, not language proof.
        observation = {}
        unfiltered = dict(listing,url=URL+"/en/search/moviename-example")
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA),
            replace(retained,outcomes=(out(1,unfiltered),out(3,chosen),p.outcomes[-1])),
            observation=observation).cues,125)
        self.assertIn("AGY_EN_MEDIA_RELEASE_MISMATCH",observation["quality_warnings"])
        for bad_listing,bad_detail in (
            (listing,dict(chosen,title="Example Film subtitles")),
            (dict(listing,rows=[dict(listing["rows"][0],lang="ru")]),chosen),
            (listing,dict(chosen,language="Russian")),
        ):
            with self.assertRaises(AgyEnglishUnavailable):
                self.verify(replace(retained,outcomes=(out(1,bad_listing),out(3,bad_detail),p.outcomes[-1])))

    def test_detail_only_exact_english_movie_and_artifact(self):
        p=proof()
        chosen=dict(p.outcomes[2]["output"],title="Example Film (2017) English subtitles")
        retained=replace(p,outcomes=(out(3,chosen),p.outcomes[-1]))
        self.assertEqual(self.verify(retained).cues,125)
        for title in ("Different Film (2017) English subtitles",
                      "Example Film (2018) English subtitles",
                      "Example Film English subtitles"):
            with self.subTest(title=title):
                observation = {}
                asset = verify_evidence(BrowserRequest(MEDIA),
                    replace(retained,outcomes=(out(3,dict(chosen,title=title)),p.outcomes[-1])),
                    observation=observation)
                self.assertEqual(asset.contents,p.download_bytes)
                self.assertIn("AGY_EN_MEDIA_RELEASE_MISMATCH",observation["quality_warnings"])
                self.assertEqual(observation["sync"],"UNVERIFIED")
        with self.assertRaises(AgyEnglishUnavailable):
            self.verify(replace(retained,outcomes=(out(3,dict(chosen,title="Example Film (2017) Russian subtitles")),p.outcomes[-1])))
        observation = {}
        runtime_detail = dict(chosen,fieldsetText="Visible download\nRuntime: 90 minutes")
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA),
            replace(retained,outcomes=(out(3,runtime_detail),p.outcomes[-1])),
            observation=observation).cues,125)
        self.assertIn("AGY_EN_EXPLICIT_RUNTIME_CONFLICT",observation["quality_warnings"])
        for detail in (dict(chosen,language="Russian"),
                       dict(chosen,downloadHref="/en/subtitleserve/sub/222")):
            with self.assertRaises(AgyEnglishUnavailable):
                self.verify(replace(retained,outcomes=(out(3,detail),p.outcomes[-1])))
        with self.assertRaises(AgyEnglishUnavailable):
            self.verify(replace(retained,artifacts=(dict(p.artifacts[0],candidate_refs=["/en/download/sub/222"]),)))

    def test_missing_measured_metadata_is_advisory_only_for_bound_artifact(self):
        p = replace(proof(), duration_seconds=None, fps=None)
        observation = {}
        prompt = BrowserRequest(MEDIA).prompt(duration_seconds=None, fps=None)
        self.assertIn('"duration": null', prompt)
        self.assertIn('"fps": null', prompt)
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA), p,
                         observation=observation).contents, p.download_bytes)
        self.assertIsNone(observation["timeline_span_fraction"])
        self.assertIn("AGY_EN_VIDEO_METADATA_UNAVAILABLE", observation["quality_warnings"])
        self.assertEqual(observation["sync"], "UNVERIFIED")
        for bad in (replace(p, fps=24), replace(p, duration_seconds=0),
                    replace(p, fresh_download_verified=False),
                    replace(p, media=replace(MEDIA, file_index=MEDIA.file_index+1))):
            with self.assertRaises(AgyEnglishUnavailable):
                self.verify(bad)

    def test_duration_overrun_is_advisory_without_retiming(self):
        p = replace(proof(), duration_seconds=1)
        observation = {}
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA),p,observation=observation).contents,p.download_bytes)
        self.assertIn("AGY_EN_ARTIFACT_OVERRUN",observation["quality_warnings"])

    def test_selected_release_does_not_require_second_family_detail(self):
        p = proof()
        incomplete = (p.outcomes[0], *p.outcomes[2:])
        self.assertEqual(self.verify(replace(p, outcomes=incomplete)).cues, 125)

    def test_explicit_runtime_conflict_is_advisory(self):
        p = proof()
        chosen = dict(p.outcomes[2]["output"], fieldsetText="Visible download\nRuntime: 01:30:00")
        events = (*p.outcomes[:2], out(3, chosen), p.outcomes[3])
        observation = {}
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA),replace(p,outcomes=events),
                         observation=observation).contents,p.download_bytes)
        self.assertIn("AGY_EN_EXPLICIT_RUNTIME_CONFLICT",observation["quality_warnings"])
        matching = dict(chosen, fieldsetText="Visible download\nRuntime: 120 minutes")
        self.assertEqual(self.verify(replace(p, outcomes=(*p.outcomes[:2], out(3, matching), p.outcomes[3]))).cues,125)

    def test_timeline_observation_never_claims_complete_dialogue(self):
        p = proof()
        observation = timeline_observation(self.verify(p).contents, p.duration_seconds)
        self.assertEqual(observation["cues"],125)
        self.assertEqual(observation["first_10m_cues"],125)
        self.assertLess(observation["timeline_span_fraction"],0.1)
        self.assertEqual(observation["dialogue_completeness"],"UNVERIFIED")
        self.assertEqual(observation["sync"],"UNVERIFIED")

    def test_native_selected_movie_accepts_encoding_difference_only(self):
        p = proof()
        listing = dict(p.outcomes[0]["output"])
        listing["rows"] = [dict(listing["rows"][0],
            release="Example.Film.2017.2160p.x264-OTHER.srt"), listing["rows"][1]]
        self.assertEqual(self.verify(replace(p, outcomes=(out(1, listing), *p.outcomes[1:]))).cues, 125)
        for bad in ("Example.Film.2018.2160p.x264-OTHER.srt",
                    "Example.Film.2160p.x264-OTHER.srt",
                    "Example.Film.2.2017.2160p.x264-OTHER.srt"):
            listing["rows"][0] = dict(listing["rows"][0], release=bad)
            observation = {}
            self.assertEqual(verify_evidence(BrowserRequest(MEDIA),
                replace(p,outcomes=(out(1,listing),*p.outcomes[1:])),
                observation=observation).contents,p.download_bytes)
            self.assertIn("AGY_EN_MEDIA_RELEASE_MISMATCH",observation["quality_warnings"])

    def test_missing_release_year_uses_bound_detail_movie_year(self):
        p = proof()
        listing = dict(p.outcomes[0]["output"])
        listing["rows"] = [dict(listing["rows"][0],
            release="Example.Film.2160p.x264-OTHER.srt"), listing["rows"][1]]
        for text, accepted in (
            ("Example Film (2017)\nVisible download", True),
            ("Movie title: Example Film 2017\nVisible download", True),
            ("Subtitles for Example Film (2017)\nVisible download", True),
            ("Download English subtitles for Example Film - (2017)", True),
            ("Movie name: Example Film [2017]", True),
            ("Example Film: 2017", True),
            ("Download movie English subtitles. Example.Film.2017.1080p.WEB-DL.srt", True),
            ("Download movie English subtitles.Example.Film.2017.1080p.srt / metadata", True),
            ("Download movie English subtitles. Other.Example.Film.2017.1080p.srt / metadata", False),
            ("Download movie English subtitles. Other.Example.Film.2017.1080p.srt", False),
            ("Download movie English subtitles. Example.Film.2018.1080p.srt", False),
            ("Download movie English subtitles. Example.Film.2017.1080p.srt\nExample Film (2018)", False),
            ("Not Example Film (2017)", False),
            ("Other Film Example Film (2017)", False),
            ("Example Film (2018)\nVisible download", False),
            ("Different Film (2017)\nVisible download", False),
            ("Example Film (2017)\nExample Film (2018)", False),
            ("Visible download", False),
        ):
            chosen = dict(p.outcomes[2]["output"], fieldsetText=text)
            retained = replace(p, outcomes=(out(1, listing), out(2, chosen), p.outcomes[-1]))
            with self.subTest(text=text):
                observation = {}
                self.assertEqual(verify_evidence(BrowserRequest(MEDIA),retained,observation=observation).cues,125)
                self.assertEqual("AGY_EN_MEDIA_RELEASE_MISMATCH" not in observation["quality_warnings"],accepted)
        listing["rows"][0] = dict(listing["rows"][0], release="Example.Film.2018.2160p.srt")
        chosen = dict(p.outcomes[2]["output"], fieldsetText="Example Film (2017)")
        observation = {}
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA),
            replace(p,outcomes=(out(1,listing),out(2,chosen),p.outcomes[-1])),
            observation=observation).cues,125)
        self.assertIn("AGY_EN_MEDIA_RELEASE_MISMATCH",observation["quality_warnings"])

    def test_release_label_conflict_is_advisory_not_media_binding_proof(self):
        p = proof()
        listing = dict(p.outcomes[0]["output"])
        listing["rows"] = [dict(listing["rows"][0], release="Different.Film.2017.1080p.BluRay.x265-GRP.srt"),
                           listing["rows"][1]]
        observation = {}
        self.assertEqual(verify_evidence(BrowserRequest(MEDIA),
            replace(p,outcomes=(out(1,listing),*p.outcomes[1:])),
            observation=observation).contents,p.download_bytes)
        self.assertIn("AGY_EN_MEDIA_RELEASE_MISMATCH",observation["quality_warnings"])
        self.assertEqual(observation["sync"],"UNVERIFIED")

    def test_owner_injection_is_lazy_and_default_unchanged(self):
        calls = []
        def runner(req, folder):
            calls.append((req, folder))
            return proof()
        with tempfile.TemporaryDirectory() as temp, mock.patch.dict(
                "os.environ", {"CI": "", "GITHUB_ACTIONS": ""}, clear=True):
            root = Path(temp).resolve()
            default = build_owner_auto_flow(enabled=True, cache_root=root / "cache",
                                            state_root=root / "state")
            candidate = build_owner_auto_flow(enabled=True, cache_root=root / "cache",
                                              state_root=root / "state",
                                              native_browser_runner=runner)
            self.assertIs(default.source_acquirer, acquire_brain_english)
            self.assertIsNone(default.client)
            self.assertIsNone(candidate.client)
            self.assertEqual(default.worker.first_window_cues, 20)
            self.assertEqual(candidate.worker.first_window_cues, 20)
            self.assertEqual(candidate.worker.profile, default.worker.profile)
            self.assertEqual(calls, [])
            self.assertEqual(candidate.source_acquirer(MEDIA, root / "cache").cues, 125)
            self.assertEqual(len(calls), 1)
            self.assertFalse((root / "cache").exists())

    def test_r2_production_default_and_explicit_staged_rollback_are_lazy(self):
        from owner_p3_p4_runtime import _serve_and_consume
        from p3_owner_state_wiring import OwnerP3StatusComposition
        from p3_owner_state_wiring_r2 import R2OwnerP3StatusComposition
        from p3_signed_signal_to_owner import SignedP3ToOwner
        for cls, env, native_expected in (
                (R2OwnerP3StatusComposition, {}, True),
                (R2OwnerP3StatusComposition, {"TTV_NATIVE_V13": "0"}, False),
                (R2OwnerP3StatusComposition, {"TTV_NATIVE_V13": "1"}, True),
                (OwnerP3StatusComposition, {}, False)):
            with self.subTest(cls=cls, env=env), tempfile.TemporaryDirectory() as temp, \
                    mock.patch.dict("os.environ", env, clear=True), \
                    mock.patch("owner_p3_p4_runtime._validate_wiring"), \
                    mock.patch("owner_p3_p4_runtime.Thread") as thread, \
                    mock.patch("owner_p3_p4_runtime._native_owner_factory") as factory:
                wiring = mock.Mock(spec=cls)
                wiring.signal = mock.Mock(spec=SignedP3ToOwner)
                thread.return_value.is_alive.return_value = False
                agent = mock.Mock()
                root = Path(temp)
                _serve_and_consume(server=mock.Mock(), wiring=wiring,
                                   owner_root=root, cache_root=root/"cache",
                                   state_root=root/"state", interval_seconds=2, agent=agent)
                if native_expected:
                    factory.assert_called_once_with(wiring)
                    wiring.signal.bind_brain_english_inbox.assert_not_called()
                    self.assertIs(agent.call_args.kwargs["trusted_v3_factory"], factory.return_value)
                else:
                    factory.assert_not_called()
                    wiring.signal.bind_brain_english_inbox.assert_called_once_with(root/"cache")
                    self.assertIs(agent.call_args.kwargs["trusted_v3_factory"], wiring.trusted_v3_factory)

    def test_runner_failure_propagates_without_fallback(self):
        calls = []
        def runner(req, folder):
            calls.append(req)
            raise AgyEnglishUnavailable("AGY_EN_TIMEOUT_RESULT_UNKNOWN")
        with self.assertRaisesRegex(AgyEnglishUnavailable, "RESULT_UNKNOWN"):
            make_v13_acquirer(runner)(MEDIA, Path("unused"))
        self.assertEqual(len(calls), 1)



    def test_verified_native_no_source_routes_embedded_and_resume_without_agy(self):
        from agy_v13_native_producer import NativeTerminalNoSource
        from owner_torrserver_embedded_en import OwnerTorrServerEmbeddedEnglishReader
        from owner_torrserver_readonly import OwnerLocalTorrServer
        from owner_selected_file_resolver import TorrServerSelectedFile, _fingerprint
        from automatic_vietsub_flow import AutomaticVietsubFlow, AutoPermissions
        from owner_embedded_smart_seek import EmbeddedIndex, EmbeddedCapture, save_capture
        from test_automatic_lean120_worker import FakeAntigravity, PROFILE
        from automatic_lean120_worker import AutomaticLean120Worker
        from types import SimpleNamespace
        media = Media("personal", "a"*40, 2, "Synthetic.mkv")
        selected = TorrServerSelectedFile(2, media.filename, 1000)
        fp = _fingerprint(media.server_profile_id, media.torrent_hash, media.file_index)
        index = EmbeddedIndex(fp, 1000, 7, 1000000, 0, 1000, "c"*64,
                              ((0,0,0),(2000,10,0)))
        saved = EmbeddedCapture(index, ((0,0,1000,"Synthetic EN"),
                                (1,2000,3000,"Another synthetic EN")),
                                "SMART_SEEK_INDEX_CAPTURED", 2)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            provider = FakeAntigravity()
            worker = AutomaticLean120Worker(state_root=root/"p2", profile=PROFILE,
                glossary={}, runner=provider, first_window_cues=20)
            calls = []
            def acquire(*args):
                calls.append(args)
                raise NativeTerminalNoSource("AGY_EN_NATIVE_NO_SOURCE")
            acquire.native_v13 = True
            flow = AutomaticVietsubFlow(worker=worker, cache_root=root/"cache",
                permissions=AutoPermissions(True, True), dual_mode=True,
                source_acquirer=acquire)
            reader = OwnerTorrServerEmbeddedEnglishReader(
                OwnerLocalTorrServer("personal", 8090))
            flow.set_torrent_embedded_en(reader)
            revisions = []
            def step(*args, **kwargs):
                save_capture(flow.cache_root, saved)
                return saved
            def select(*, resume=False):
                return flow.selected_media(media.filename, verified_media=media,
                    source_fingerprint=fp, verified_selected_file=selected,
                    on_embedded_aggregate=revisions.append,
                    embedded_resume_only=resume)
            with mock.patch.object(reader, "extract_warm", side_effect=step), \
                 mock.patch("agy_v13_native_producer.retained_native_no_source",
                            side_effect=lambda *_, multilingual=False: bool(calls)):
                first = select()
                self.assertEqual(first.status, "REVIEW_REQUIRED")
                self.assertEqual(first.embedded_state, "INDEX_TRANSLATED")
                self.assertEqual(first.translated_cues, 2)
                self.assertEqual(select(resume=True), first)
                self.assertEqual(len(calls), 1)
                self.assertEqual([len(x) for x in provider.calls], [2])
                self.assertEqual(len(revisions[-1].ordinals), 2)
            # A terminal-looking error without retained proof never invokes
            # Smart Seek, even with a configured candidate consumer.
            with mock.patch.object(reader, "extract_warm") as read, \
                 mock.patch("agy_v13_native_producer.retained_native_no_source",
                            return_value=False):
                with self.assertRaisesRegex(ValueError, "RESUME_PROOF_LOST"):
                    select(resume=True)
                self.assertEqual(len(calls), 1)
                self.assertIsNone(select().embedded_state)
                read.assert_not_called()


NEON = ModelProfile("antigravity", "gemini-4-neon-low", "low")
SONNET = ModelProfile("antigravity", "claude-sonnet-5-5-medium", "medium")


class OwnerEnQuotaWiringTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()

    def plain_worker(self, profile=NEON):
        return AutomaticLean120Worker(state_root=self.root / "p2",
                                      profile=profile, glossary={})

    def test_runtime_native_only_opt_in_and_legacy_explicit_hold(self):
        for enabled, native in ((False, True), (True, True), (True, False)):
            with self.subTest(enabled=enabled, native=native), \
                    mock.patch.dict("os.environ", {"TTV_NATIVE_V13": str(int(native))}, clear=True), \
                    mock.patch("owner_p3_p4_runtime._validate_wiring"), \
                    mock.patch("owner_p3_p4_runtime.Thread") as thread, \
                    mock.patch("owner_p3_p4_runtime._native_owner_factory") as factory:
                wiring = mock.Mock(spec=R2OwnerP3StatusComposition)
                wiring.signal = mock.Mock(spec=SignedP3ToOwner)
                thread.return_value.is_alive.return_value = False
                agent = mock.Mock()
                kwargs = {"server": mock.Mock(), "wiring": wiring,
                          "owner_root": self.root, "cache_root": self.root / "cache",
                          "state_root": self.root / "state", "interval_seconds": 2,
                          "agent": agent, "en_quota_route_enabled": enabled}
                if enabled and not native:
                    with self.assertRaisesRegex(ValueError, "EN_QUOTA_NATIVE_R2_REQUIRED"):
                        _serve_and_consume(**kwargs)
                    agent.assert_not_called()
                    factory.assert_not_called()
                    thread.return_value.start.assert_not_called()
                else:
                    _serve_and_consume(**kwargs)
                    factory.assert_called_once_with(
                        wiring, **({"en_quota_route_enabled": True} if enabled else {}))
                    self.assertIs(agent.call_args.kwargs["trusted_v3_factory"], factory.return_value)

    def test_factory_refuses_non_signed_transport_or_changed_profile(self):
        wiring = mock.Mock(spec=R2OwnerP3StatusComposition)
        wiring.current = SimpleNamespace(_ts=object())
        with mock.patch("agy_v13_native_producer.owner_native_runner") as native, \
                mock.patch("agy_v13_browser_evidence.make_v13_acquirer") as acquirer, \
                mock.patch("automatic_lean120_worker.quota_process_context") as quota:
            with self.assertRaisesRegex(ValueError, "EN_QUOTA_SIGNED_OWNER_REQUIRED"):
                _native_owner_factory(wiring, en_quota_route_enabled=True)
            native.assert_not_called()
            wiring.signal = mock.Mock(spec=SignedP3ToOwner)
            factory = _native_owner_factory(wiring, en_quota_route_enabled=True)
            bad = SimpleNamespace(worker=self.plain_worker(SONNET))
            with self.assertRaisesRegex(ValueError, "EN_QUOTA_NEON_PROFILE_REQUIRED"):
                factory(bad)
            acquirer.assert_not_called()
            wiring.trusted_v3_factory.assert_not_called()
            good = SimpleNamespace(worker=self.plain_worker())
            self.assertFalse(good.worker.quota_route_enabled)
            self.assertIs(factory(good), wiring.trusted_v3_factory.return_value)
            self.assertTrue(good.worker.quota_route_enabled)
            wiring.trusted_v3_factory.assert_called_once_with(good)
            quota.assert_not_called()

    def test_quota_scope_requires_signed_selection_and_english_handoff(self):
        worker = R2ProgressiveWorker(existing=self.plain_worker())
        worker.quota_route_enabled = True
        processor = object.__new__(R2VerifiedV3Processor)
        processor.flow = SimpleNamespace(worker=worker)
        source = handoff(4)
        cases = [(None, False, source, False),
                 ({"source_mode": "embedded"}, False, source, False),
                 ({"source_mode": "f3"}, True, source, False),
                 ({"source_mode": "f3"}, False, replace(source, source_language="ja"), False),
                 ({}, False, source, True),
                 ({"source_mode": "f3"}, False, source, True)]
        with mock.patch.object(AutomaticLean120Worker, "run", autospec=True) as call:
            for coords, resume, sent, expected in cases:
                with self.subTest(coords=coords, resume=resume, lang=sent.source_language), \
                        mock.patch.object(VerifiedV3Processor, "selected_media",
                                          side_effect=lambda *_a, **_k: worker.run(sent)):
                    processor.selected_media("fixture.mkv", authorized_selection=coords,
                                             embedded_resume_only=resume)
                    self.assertIs(call.call_args.kwargs["_quota_route_for_run"], expected)
            worker.run(source)  # Scope cannot leak into later unsigned work.
            self.assertIs(call.call_args.kwargs["_quota_route_for_run"], False)

    def test_malformed_signed_snapshot_cannot_reach_worker_or_quota(self):
        worker = R2ProgressiveWorker(existing=self.plain_worker())
        worker.quota_route_enabled = True
        processor = object.__new__(R2VerifiedV3Processor)
        processor.flow = SimpleNamespace(worker=worker)
        with mock.patch.object(worker, "run") as run:
            with self.assertRaisesRegex(ValueError, "BACKGROUND_SELECTION_INVALID"):
                processor.selected_media("fixture.mkv", source_fingerprint="a"*64,
                                         tv_session_id="1"*32, authorized_selection={"source_mode": "f3"})
            run.assert_not_called()
        self.assertFalse(hasattr(worker._scoped, "signed_en_quota"))

    def test_clean_owner_layout_starts_arg_parser_with_no_quota_or_provider(self):
        source = Path(__file__).resolve().parent.parent
        package = self.root / "app" / "poc"
        folders = ("p2-aisub", "p2-sub-discovery", "p3-vietsub-trigger")
        for folder in folders:
            shutil.copytree(source / folder, package / folder,
                ignore=shutil.ignore_patterns("test_*", "__pycache__", ".pytest_cache"))
        modules = ("p2-aisub/automatic_lean120_worker.py",
                   "p2-aisub/translator_gateway.py", "p2-aisub/antigravity_quota.py",
                   "p2-sub-discovery/owner_p3_p4_entrypoint.py",
                   "p2-sub-discovery/owner_p3_p4_runtime.py",
                   "p2-sub-discovery/owner_r2_progressive_worker.py",
                   "p2-sub-discovery/owner_r2_verified_processor.py")
        for relative in modules:
            self.assertEqual((source / relative).read_bytes(), (package / relative).read_bytes())
        entry = package / modules[3]
        # The real launcher uses normal script-directory imports, not Python
        # isolated mode. Ignore external PYTHONPATH; exercise only argparse.
        command = [sys.executable, "-B", "-E", "-s", str(entry)]
        help_result = subprocess.run(command + ["--help"], cwd=self.root,
                                     capture_output=True, text=True, check=True, timeout=15)
        self.assertIn("--enable-en-quota-route", help_result.stdout)
        invalid = subprocess.run(command + ["--owner-root", "not-a-root", "--cache-root",
            "not-a-cache", "--state-root", "not-a-state", "--preflight-only",
            "--enable-en-quota-route"], cwd=self.root, capture_output=True,
            text=True, check=False, timeout=15)
        self.assertEqual(invalid.returncode, 2)
        self.assertIn("--enable-en-quota-route requires --start-lan", invalid.stderr)


if __name__ == "__main__":
    unittest.main()
