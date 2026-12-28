"""Local constant-offset evidence for a downloaded subtitle.

The source remains immutable. A correction is only an optional derivative:
same-language, independently timed dialogue, complete reference, no missing
dialogue detected, and distributed, unambiguous timing correspondences.
No provider, model, download, playback or cache effects in this module.
"""
from collections import Counter
from bisect import bisect_right
from dataclasses import dataclass, replace
from html import unescape
import hashlib
import json
from pathlib import Path
import re
from statistics import median
import unicodedata

from cue_pipeline import Cue, parse_cues, render

MAX_OFFSET_MS = 30_000
MIN_ANCHORS = 8
MAX_RESIDUAL_MS = 1_500
MIN_TEXT_CHARS = 12


@dataclass(frozen=True)
class Alignment:
    status: str
    offset_ms: int | None
    anchors: int
    reference_complete: bool
    dialogue_equal: bool
    residual_ms: int | None = None
    missing_windows: int = 0


def _tokens(text):
    # Retain words, including Unicode accents and numbers. Neither translate
    # nor infer deleted dialogue. Markup and speaker punctuation are not words.
    text = unicodedata.normalize("NFKC", unescape(text)).casefold()
    text = re.sub(r"<[^>]*>|\{\\[^}]*\}", "", text)
    return tuple(re.findall(r"[^\W_]+", text, flags=re.UNICODE))


def _unique_dialogue(cues):
    keys = [_tokens(c.text) for c in cues]
    counts = Counter(keys)
    return {key: (i, cue) for i, (key, cue) in enumerate(zip(keys, cues))
            if len(" ".join(key)) >= MIN_TEXT_CHARS and counts[key] == 1}


def _missing_windows(source, reference, shift, matched):
    """Corroborate absent caption windows, not mere wording differences.

    A unique substantial reference caption between known correspondences is
    absent both in the normalized text and in the aligned presentation time.
    Multiple such windows distinguish a missing section from a one-cue edit.
    """
    from owner_embedded_smart_seek import _source_dialogue
    text = " " + " ".join(w for c in source for w in _tokens(c.text)) + " "
    starts = [c.start_ms + shift for c in source]
    ends = []
    for c in source:
        ends.append(max(ends[-1] if ends else 0, c.end_ms + shift))
    lower, upper = matched[0][0], matched[-1][0]
    unique = _unique_dialogue(reference)
    absent = 0
    for key, (index, cue) in unique.items():
        if not lower < index < upper:
            continue
        # A caption overlapping the reference window is inconclusive.
        last = bisect_right(starts, cue.end_ms + MAX_RESIDUAL_MS) - 1
        if last < 0 or ends[last] < cue.start_ms - MAX_RESIDUAL_MS:
            dialogue = _source_dialogue(cue.text)
            if (dialogue is not None and _tokens(dialogue) == key
                    and " " + " ".join(key) + " " not in text):
                absent += 1
                if absent == 2:
                    break  # lower bound; enough to establish separate missing windows
    return absent


def assess(external: tuple[Cue, ...], reference: tuple[Cue, ...], *,
           source_language: str, reference_language: str,
           reference_complete: bool) -> Alignment:
    """Measure signed shift to apply (negative means show earlier).

    Full dialogue equality is deliberately conservative: cue segmentation
    may differ, but the word sequence must match across the full reference.
    Partial captures may establish an estimate, never certify completeness.
    """
    if (not external or not reference or source_language != reference_language
            or not source_language or source_language == "und"):
        return Alignment("UNVERIFIED", None, 0, reference_complete, False)
    src = _unique_dialogue(external)
    ref = _unique_dialogue(reference)
    matched = sorted((ri, si, rc, sc) for key, (ri, rc) in ref.items()
                     if key in src for si, sc in (src[key],))
    equal = (reference_complete
             and tuple(w for c in external for w in _tokens(c.text))
             == tuple(w for c in reference for w in _tokens(c.text)))
    if len(matched) < MIN_ANCHORS:
        return Alignment("UNVERIFIED", None, len(matched), reference_complete, equal)
    if any(left[1] >= right[1] for left, right in zip(matched, matched[1:])):
        return Alignment("CONTENT_UNVERIFIED", None, len(matched), reference_complete, equal)
    # Require actual anchors spread across the observed reference, not an
    # isolated scene. Coverage describes the available reference only.
    first, last = reference[0].start_ms, reference[-1].start_ms
    span = last - first
    bins = {min(2, (rc.start_ms - first) * 3 // max(1, span))
            for _, _, rc, _ in matched}
    if span <= 0 or bins != {0, 1, 2}:
        return Alignment("UNVERIFIED", None, len(matched), reference_complete, equal)
    deltas = [rc.start_ms - sc.start_ms for _, _, rc, sc in matched]
    shift = round(median(deltas))
    residual = max(abs(value - shift) for value in deltas)
    if residual > MAX_RESIDUAL_MS:
        group = [[delta for delta, (_, _, rc, _) in zip(deltas, matched)
                  if min(2, (rc.start_ms - first) * 3 // span) == k] for k in range(3)]
        confirmed = (all(len(g) >= 2 for g in group)
                     and max(map(median, group)) - min(map(median, group)) > 2 * MAX_RESIDUAL_MS)
        return Alignment("NONCONSTANT" if confirmed else "UNVERIFIED", None,
                         len(matched), reference_complete, equal, residual)
    if not reference_complete:
        return Alignment("OFFSET_ESTIMATED", shift, len(matched), False, False, residual)
    if not equal:
        missing = (_missing_windows(external, reference, shift, matched)
                   if source_language == "en" else 0)
        return Alignment("MISSING_DIALOGUE" if missing >= 2 else "CONTENT_UNVERIFIED",
                         shift, len(matched), True, False, residual, missing)
    if abs(shift) > MAX_OFFSET_MS:
        return Alignment("OFFSET_OUT_OF_RANGE", shift, len(matched), True, True, residual)
    return Alignment("ALIGNED" if shift else "IN_SYNC", shift, len(matched), True, True, residual)


def corrected_srt(source: bytes, result: Alignment, *, duration_ms: int) -> bytes:
    """Shift all cues without clipping or changing duration/content/order."""
    if result.status not in ("ALIGNED", "IN_SYNC") or not result.dialogue_equal \
            or not result.reference_complete or result.offset_ms is None \
            or abs(result.offset_ms) > MAX_OFFSET_MS:
        raise ValueError("EXTERNAL_SYNC_UNVERIFIED")
    cues = parse_cues(source, "srt")
    shifted = tuple(replace(c, start_ms=c.start_ms + result.offset_ms,
                            end_ms=c.end_ms + result.offset_ms) for c in cues)
    if min(c.start_ms for c in shifted) < 0 or max(c.end_ms for c in shifted) > duration_ms:
        raise ValueError("EXTERNAL_SYNC_OUTSIDE_MEDIA")
    if not result.offset_ms:
        return source
    output = render(shifted, "srt")
    if parse_cues(output, "srt") != shifted:
        raise ValueError("EXTERNAL_SYNC_ROUNDTRIP")
    return output


def inspect_reference(root, media, asset, *, file_size, reference_fingerprint=None):
    """Exactly the selected-file Owner capture; never start a capture here.

    A partial or differently-languaged track cannot authorize correction.
    Historical generation is resolved by the same cache key as the Owner.
    Return a derived Asset and metadata only if the whole reference supports it.
    """
    from owner_selected_file_resolver import _fingerprint, history_key
    from owner_embedded_smart_seek import (
        load_capture, _manual_fallback_fingerprint, _pgs_fingerprint,
        _dvd_fingerprint, SmartSeekUnavailable,
    )
    fp = history_key(root, _fingerprint(*media.key))
    allowed = (fp, _manual_fallback_fingerprint(fp), _pgs_fingerprint(fp), _dvd_fingerprint(fp))
    if reference_fingerprint is None:
        candidates = []
        for key in allowed:
            try:
                captured = load_capture(root, key, file_size)
            except SmartSeekUnavailable:
                continue
            if captured is not None and captured.index.source_language == asset.language:
                candidates.append(captured)
        saved = max(candidates, key=lambda c: (c.index_complete, len(c.cues)), default=None)
    else:
        if reference_fingerprint not in allowed:
            raise ValueError("EXTERNAL_SYNC_REFERENCE_IDENTITY")
        saved = load_capture(root, reference_fingerprint, file_size)
    if saved is None or not saved.cues:
        return None
    reference = tuple(Cue(i + 1, a, b, t) for i, (_, a, b, t) in enumerate(saved.cues))
    decision = assess(parse_cues(asset.contents, "srt"), reference,
                      source_language=asset.language,
                      reference_language=saved.index.source_language,
                      reference_complete=saved.index_complete)
    return saved, decision


def reference_alignment(root: Path, media, asset, *, file_size: int, duration_ms: int,
                        reference_fingerprint=None):
    from opensubtitles import validate_timed_text
    inspected = inspect_reference(root, media, asset, file_size=file_size,
                                  reference_fingerprint=reference_fingerprint)
    if inspected is None:
        return None
    saved, decision = inspected
    if decision.status != "ALIGNED":
        return None
    contents = corrected_srt(asset.contents, decision, duration_ms=duration_ms)
    sha = hashlib.sha256(contents).hexdigest()
    if validate_timed_text(contents, "srt") != asset.cues:
        raise ValueError("EXTERNAL_SYNC_CUE_COUNT_CHANGED")
    # Hash the exact reference transcript and timing, not only the index.
    ref_sha = hashlib.sha256(json.dumps(saved.cues, ensure_ascii=True,
                                       separators=(",", ":")).encode()).hexdigest()
    row = {"schema": "TTV-EXTERNAL-CONSTANT-SYNC-V1", "file_size": file_size,
           "duration_ms": duration_ms, "raw_source_sha256": asset.sha256,
           "reference_fingerprint": saved.index.source_fingerprint,
           "reference_index_sha256": saved.index.sha256, "reference_cues_sha256": ref_sha,
           "offset_ms": decision.offset_ms, "anchor_count": decision.anchors,
           "max_residual_ms": decision.residual_ms, "aligned_sha256": sha,
           "cue_count": asset.cues, "language": asset.language}
    return replace(asset, contents=contents, sha256=sha), row
