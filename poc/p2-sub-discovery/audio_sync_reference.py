"""Experimental local audio reference for external subtitle synchronization.

No model import/install, file download, actual-media reader, or live routing.
Callers supply already-authorized decoded PCM, a VAD, and independent ASR.
Speech-activity alone cannot prove text completeness. Even transcript coverage
is relative to what this recognizer heard, not ground truth.
"""
from dataclasses import dataclass, replace
import re
from typing import Callable

from cue_pipeline import Cue
from external_subtitle_sync import Alignment, assess

RATE = 16_000
FRAME_MS = 30
FRAME_BYTES = RATE * FRAME_MS * 2 // 1000  # 16-bit mono PCM
MERGE_GAP_FRAMES = 25
PAD_MS = 300
NUMBERS = dict(zip("0123456789", "zero one two three four five six seven eight nine".split()))


@dataclass(frozen=True)
class SpeechWindow:
    start_ms: int
    end_ms: int


@dataclass(frozen=True)
class AudioReference:
    cues: tuple[Cue, ...]
    windows: tuple[SpeechWindow, ...]
    failed_windows: int
    all_audio_scanned: bool
    language: str

    @property
    def transcript_complete(self):
        return self.all_audio_scanned and bool(self.windows) and not self.failed_windows


def speech_windows(pcm: bytes, detect: Callable[[bytes, int], bool]) -> tuple[SpeechWindow, ...]:
    """VAD regions at real audio positions, merging short internal gaps.

    Do not silently discard short voiced regions; ASR may mark them unknown.
    Padding is for transcription, not a claim about the exact speech onset.
    """
    if not isinstance(pcm, bytes) or len(pcm) % 2:
        raise ValueError("AUDIO_SYNC_PCM_INVALID")
    groups = []
    for frame, offset in enumerate(range(0, len(pcm), FRAME_BYTES)):
        block = pcm[offset:offset + FRAME_BYTES]
        if len(block) < FRAME_BYTES:
            block += bytes(FRAME_BYTES - len(block))
        hit = detect(block, RATE)
        if type(hit) is not bool:
            raise ValueError("AUDIO_SYNC_VAD_RESULT_INVALID")
        if hit:
            if groups and frame - groups[-1][1] <= MERGE_GAP_FRAMES:
                groups[-1][1] = frame
            else:
                groups.append([frame, frame])
    duration_ms = len(pcm) * 1000 // (RATE * 2)
    return tuple(SpeechWindow(max(0, a * FRAME_MS - PAD_MS),
                              min(duration_ms, (b + 1) * FRAME_MS + PAD_MS))
                 for a, b in groups)


def build_reference(pcm: bytes, *, audio_origin_ms: int, media_duration_ms: int,
                    language: str, detect: Callable[[bytes, int], bool],
                    transcribe: Callable[[bytes, str], str]) -> AudioReference:
    """Independent unconstrained ASR on VAD windows; no candidate prompt.

    A sampled reference cannot claim full coverage. An empty/failed window
    stays unknown. Absolute timing is tied to the caller's verified PCM
    origin, which the runtime must obtain from the exact selected media.
    """
    if (type(audio_origin_ms) is not int or audio_origin_ms < 0
            or type(media_duration_ms) is not int or media_duration_ms <= 0
            or not isinstance(language, str) or not language):
        raise ValueError("AUDIO_SYNC_SCOPE_INVALID")
    windows = speech_windows(pcm, detect)
    duration_ms = len(pcm) * 1000 // (RATE * 2)
    if audio_origin_ms + duration_ms > media_duration_ms + FRAME_MS:
        raise ValueError("AUDIO_SYNC_DURATION_CONFLICT")
    # A <= one-frame decode rounding residual is not an omitted audio region.
    all_audio = audio_origin_ms == 0 and abs(duration_ms - media_duration_ms) <= FRAME_MS
    output = []
    failures = 0
    for i, w in enumerate(windows, 1):
        lo, hi = w.start_ms * RATE * 2 // 1000, w.end_ms * RATE * 2 // 1000
        try:
            text = transcribe(pcm[lo:hi], language)
            if not isinstance(text, str) or not text.strip() or not re.search(r"\w", text):
                raise ValueError("AUDIO_SYNC_TRANSCRIPT_EMPTY")
            if re.fullmatch(r"\s*\[(?:BLANK_AUDIO|SILENCE|INAUDIBLE)\]\s*", text, re.I):
                raise ValueError("AUDIO_SYNC_TRANSCRIPT_UNKNOWN")
        except (ValueError, OSError, TimeoutError):
            failures += 1
            continue
        output.append(Cue(i, audio_origin_ms + w.start_ms,
                          audio_origin_ms + w.end_ms, text.strip()))
    absolute = tuple(SpeechWindow(w.start_ms + audio_origin_ms, w.end_ms + audio_origin_ms)
                     for w in windows)
    return AudioReference(tuple(output), absolute, failures, all_audio, language)


def _orthography(cue: Cue) -> Cue:
    # Only standalone single-digit English orthography; no homophones,
    # semantic substitutions, source rewrites or general numerical inference.
    return replace(cue, text=re.sub(r"(?<![\w.,])([0-9])(?![\w.,])",
                                    lambda m: NUMBERS[m[1]], cue.text))


def assess_audio(external: tuple[Cue, ...], *, source_language: str,
                 reference: AudioReference) -> Alignment:
    """A research alignment candidate, never automatic runtime authority.

    Existing text alignment is reused. ASR timestamps have padding/model
    bias; use independent validation and a small deadband in a future
    production adapter, not a claim that a computed zero is required.
    """
    if source_language == reference.language == "en":
        external = tuple(map(_orthography, external))
        cues = tuple(map(_orthography, reference.cues))
    else:
        cues = reference.cues
    return assess(external, cues, source_language=source_language,
                  reference_language=reference.language,
                  reference_complete=reference.transcript_complete)
