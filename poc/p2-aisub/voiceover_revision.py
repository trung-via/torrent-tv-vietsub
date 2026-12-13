"""Offline contract for one AGY translation revision -> incremental voice-over cues.

This module NEVER downloads subtitles, calls AGY/VieNeu, starts a service,
modifies the TV or publishes to LAN. The existing SubtitleRevision contract is the sole
translated source for both subtitle delivery and the optional TTS consumer.
"""
from __future__ import annotations

from dataclasses import dataclass, replace
import hashlib
import json
import re
from typing import Protocol, Sequence, runtime_checkable

from cue_pipeline import Cue, parse_cues


@runtime_checkable
class TranslationRevision(Protocol):
    """Structural contract of #179 SubtitleRevision without importing Draft code."""
    version: int
    media_key: str
    source_sha256: str
    fmt: str
    translated_count: int
    total_count: int
    last_end_ms: int
    sha256: str
    payload: bytes

_VOICE = re.compile(r"[a-zA-Z0-9_-]{1,64}\Z")
# Profile binds the grouping/timing policy as well as voice/model precision.
ADAPTIVE_VOICE_ID = "mai_anh_v3turbo_385_int8_cpu8_avd1"
HA_MY_VOICE_ID = "duyen_ha_my_v3turbo_385_int8_cpu8_avd1_ba9a7cb7"
MA_V1_VOICE_ID = "mai_anh_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25"
HM_V1_VOICE_ID = "duyen_ha_my_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25"
HR01_VOICE_ID = "hr01_v3turbo_385_int8_cpu8_avd19_18ae1a25"
HR03_VOICE_ID = "hr03_v3turbo_385_int8_cpu8_avd19_d33679e6"
AVD19_VOICE_IDS = (MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID)
ADAPTIVE_VOICE_IDS = frozenset((ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID, *AVD19_VOICE_IDS))
# Internal audio-byte recipe identity, not a new selectable voice ID.
# Retain existing raw cache files and never serve them as mastered audio.
CINEMATIC_MASTERING_PROFILES = {
    ADAPTIVE_VOICE_ID: "ma_cinematic_v1",
    HA_MY_VOICE_ID: "hm_cinematic_v1",
    MA_V1_VOICE_ID: "ma_cinematic_v1",
    HM_V1_VOICE_ID: "hm_cinematic_v1",
    HR01_VOICE_ID: "reference_cinematic_v1",
    HR03_VOICE_ID: "mc_avd19_r3_e",
}


# Stable wire IDs; only changed synthesis recipes gain an internal key component.
SYNTHESIS_RECIPE_IDS = {
    HM_V1_VOICE_ID: "avd19_r3_hm_t065_k25_p095",
    HR01_VOICE_ID: "avd19_r3_an_hr03_d33679e6_t080_k25_p095",
}


def _bind_audio_recipe(canonical: dict, voice_id: str) -> None:
    mastering = CINEMATIC_MASTERING_PROFILES.get(voice_id)
    if mastering is not None:
        canonical["mastering_profile"] = mastering
    recipe = SYNTHESIS_RECIPE_IDS.get(voice_id)
    if recipe is not None:
        canonical["synthesis_recipe"] = recipe


@dataclass(frozen=True)
class NarrationCue:
    number: int
    start_ms: int
    end_ms: int
    text: str
    tts_key: str
    last_number: int | None = None
    mastering_profile: str | None = None

    @property
    def covered_count(self) -> int:
        return (self.last_number or self.number) - self.number + 1


@dataclass(frozen=True)
class VoiceoverPlan:
    media_key: str
    source_sha256: str
    revision_version: int
    revision_sha256: str
    voice_id: str
    translated_count: int
    completed_count: int
    new_cues: tuple[NarrationCue, ...]

    @property
    def is_caught_up(self) -> bool:
        return not self.new_cues


def _audio_key(revision: TranslationRevision, cue: object, voice_id: str) -> str:
    # Key never depends on the ephemeral TV session. Reopening A can reuse
    # audio, while only the live player session may receive/play it.
    canonical = {
        "schema": "TTV-VOICEOVER-CUE-V1",
        "media_key": revision.media_key,
        "source_sha256": revision.source_sha256,
        "voice_id": voice_id,
        "number": cue.number,
        "start_ms": cue.start_ms,
        "end_ms": cue.end_ms,
        "text": cue.text,
    }
    _bind_audio_recipe(canonical, voice_id)
    body = json.dumps(canonical, ensure_ascii=False, sort_keys=True,
                      separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(body).hexdigest()


def _plain_continuation(cue: Cue) -> bool:
    # No speaker labels, markup, dialogue dashes or multiline turns.
    text = cue.text.strip()
    return bool(text) and "\n" not in text and not any(
        char in text for char in "<>:-—–[]")

def _can_join(left: Cue, right: Cue) -> bool:
    # Conservative textual continuation, NOT a speaker-identification proof.
    # Unknown turns stay separate; no semantic inference from a bare gap.
    return (_plain_continuation(left) and _plain_continuation(right)
            and left.text.rstrip().endswith(",")
            and right.text.lstrip()[0].islower()
            and right.text.rstrip().endswith((".", "?", "!"))
            and 0 <= right.start_ms - left.end_ms <= 350
            and right.end_ms - left.start_ms <= 8_000
            and len(left.text) + len(right.text) <= 220)

def _narration_units(revision: TranslationRevision, cues: tuple[Cue, ...],
                     voice_id: str) -> tuple[NarrationCue, ...]:
    result = []
    i = 0
    while i < len(cues):
        first = cues[i]
        # A partial revision ending on an open continuation can be extended
        # on the next committed revision. Never change an already sent unit.
        if (voice_id in ADAPTIVE_VOICE_IDS and i == len(cues) - 1
                and revision.translated_count < revision.total_count
                and _plain_continuation(first)
                and first.text.rstrip().endswith(",")):
            break
        group = (first,)
        if (voice_id in ADAPTIVE_VOICE_IDS and i + 1 < len(cues)
                and _can_join(first, cues[i + 1])):
            group = (first, cues[i + 1])
        if len(group) == 1:
            key = _audio_key(revision, first, voice_id)
        else:
            # Bind both original IDs, exact times and original text, not only
            # the merged text/span. No ephemeral revision/session in the key.
            canonical = {"schema": "TTV-VOICEOVER-GROUP-V1",
                         "media_key": revision.media_key,
                         "source_sha256": revision.source_sha256,
                         "voice_id": voice_id,
                         "cues": [(c.number, c.start_ms, c.end_ms, c.text)
                                  for c in group]}
            _bind_audio_recipe(canonical, voice_id)
            key = hashlib.sha256(json.dumps(canonical, ensure_ascii=False,
                sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()
        result.append(NarrationCue(first.number, first.start_ms,
            group[-1].end_ms, " ".join(" ".join(c.text.split()) for c in group),
            key, group[-1].number if len(group) > 1 else None,
            CINEMATIC_MASTERING_PROFILES.get(voice_id)))
        i += len(group)
    return tuple(result)


def _embedded_units(revision, cues, voice_id):
    """Stable ordinal IDs and immutable segment-local grouping, not SRT positions."""
    ordinals = getattr(revision, "embedded_ordinals", ())
    runs = getattr(revision, "embedded_voice_runs", ())
    if (not isinstance(ordinals, tuple) or len(ordinals) != len(cues)
            or any(type(o) is not int or not 0 <= o < revision.total_count for o in ordinals)
            or tuple(sorted(set(ordinals))) != ordinals or not isinstance(runs, tuple)):
        raise ValueError("VOICEOVER_EMBEDDED_ORDINALS_INVALID")
    by_id = {o: replace(c, number=o + 1) for o, c in zip(ordinals, cues)}
    used = set()
    units = []
    for run in runs:
        if (not isinstance(run, tuple) or not run
                or any(type(o) is not int or o not in by_id or o in used for o in run)
                or any(b != a + 1 for a, b in zip(run, run[1:]))):
            raise ValueError("VOICEOVER_EMBEDDED_RUN_INVALID")
        used.update(run)
        # This complete, immutable run cannot grow across its boundary.
        local = replace(revision, translated_count=len(run), total_count=len(run))
        units.extend(_narration_units(local, tuple(by_id[o] for o in run), voice_id))
    return tuple(sorted(units, key=lambda u: u.number))


def plan_voiceover(
    revision: TranslationRevision, *, voice_id: str,
    completed_keys: Sequence[str] = (),
) -> VoiceoverPlan:
    """Pure, deterministic incremental planner.

    completed_keys are durable, verified TTS-success receipts for the exact
    contiguous cue prefix, not merely previously enqueued work. Failed,
    interrupted and ambiguous TTS outputs are never marked completed here.
    """
    if not isinstance(revision, TranslationRevision):
        raise ValueError("VOICEOVER_SUBTITLE_REVISION_REQUIRED")
    if not isinstance(voice_id, str) or not _VOICE.fullmatch(voice_id):
        raise ValueError("VOICEOVER_VOICE_ID_INVALID")
    if type(revision.version) is not int or revision.version < 1:
        raise ValueError("VOICEOVER_REVISION_VERSION_INVALID")
    if (not isinstance(revision.payload, bytes)
            or hashlib.sha256(revision.payload).hexdigest() != revision.sha256):
        raise ValueError("VOICEOVER_REVISION_DIGEST_MISMATCH")
    if not isinstance(completed_keys, (tuple, list)) or any(
            not isinstance(key, str) or not re.fullmatch(r"[0-9a-f]{64}", key)
            for key in completed_keys):
        raise ValueError("VOICEOVER_RECEIPT_INVALID")
    cues = parse_cues(revision.payload, revision.fmt)
    if (len(cues) != revision.translated_count
            or revision.translated_count > revision.total_count
            or cues[-1].end_ms != revision.last_end_ms):
        raise ValueError("VOICEOVER_REVISION_CUES_INVALID")
    if getattr(revision, "coverage", "prefix") == "embedded_index":
        units = _embedded_units(revision, cues, voice_id)
        committed = set(completed_keys)
        if len(committed) != len(completed_keys) or not committed.issubset(u.tts_key for u in units):
            raise ValueError("VOICEOVER_EMBEDDED_RECEIPT_MISMATCH")
        completed = tuple(u for u in units if u.tts_key in committed)
        new_cues = tuple(u for u in units if u.tts_key not in committed)
    else:
        units = _narration_units(revision, cues, voice_id)
        if len(completed_keys) > len(units):
            raise ValueError("VOICEOVER_RECEIPT_AHEAD_OF_REVISION")
        for index, received in enumerate(completed_keys):
            if received != units[index].tts_key:
                raise ValueError("VOICEOVER_RECEIPT_PREFIX_MISMATCH")
        completed = units[:len(completed_keys)]
        new_cues = units[len(completed_keys):]
    return VoiceoverPlan(
        media_key=revision.media_key,
        source_sha256=revision.source_sha256,
        revision_version=revision.version,
        revision_sha256=revision.sha256,
        voice_id=voice_id,
        translated_count=revision.translated_count,
        completed_count=sum(c.covered_count for c in completed),
        new_cues=new_cues,
    )


def assess_voice_fit(*, cue_duration_ms: int, audio_duration_ms: int,
                     max_speed: float = 1.25) -> str:
    """Recommend a renderer action; never truncate or distort speech silently."""
    if (type(cue_duration_ms) is not int or cue_duration_ms <= 0
            or type(audio_duration_ms) is not int or audio_duration_ms <= 0
            or not 1.0 <= max_speed <= 1.5):
        raise ValueError("VOICEOVER_TIMING_INVALID")
    if audio_duration_ms <= cue_duration_ms:
        return "PLAY_AS_IS"
    if audio_duration_ms <= cue_duration_ms * max_speed:
        return "TIME_STRETCH"
    return "REWRITE_OR_USE_ORIGINAL_AUDIO"
