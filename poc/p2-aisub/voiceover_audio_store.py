"""Private, crash-conscious WAV cache for approved Vietnamese narration cues.

No model import, provider calls, LAN listener or player side effects. The
caller invokes the approved VieNeu stream and supplies its sample chunks.
Only a complete validated waveform receives a success receipt.
"""
from __future__ import annotations

from array import array
from dataclasses import dataclass
import hashlib
from io import BytesIO
import json
import math
import os
from pathlib import Path
import re
import struct
import sys
import tempfile
import wave
from uuid import uuid4
from typing import Iterable

from voiceover_revision import NarrationCue, CINEMATIC_MASTERING_PROFILES

_KEY = re.compile(r"[0-9a-f]{64}\Z")
_SCHEMA = "TTV-VOICEOVER-WAV-RECEIPT-V1"
_MAX_SAMPLES = 1_440_000  # 30 seconds at 48 kHz
_MAX_BYTES = 3_000_000


# Bounded, dependency-free IIR approximation of the audition EQ, not a
# verbatim FFT mastering port. Same sample clock; no tempo/pitch/word edits.
_EQ = {
    "ma_cinematic_v1": ((200, 1.6, 1.0), (350, 1.4, -1.1), (2400, 1.6, 1.5)),
    "hm_cinematic_v1": ((190, 1.6, 0.6), (2800, 1.6, 1.0), (6700, 1.4, -1.6)),
    "reference_cinematic_v1": (),  # Same high-pass/level/peak policy, no voice-specific EQ.
    "mc_avd19_r3_e": ((180, 1.6, .6), (330, 1.4, -.6), (3000, 1.5, .8)),
}
_TARGET_RMS = 10 ** (-22 / 20)
_PEAK_LIMIT = 10 ** (-3 / 20)
_MAX_GAIN = 10 ** (6 / 20)


def _biquad(samples: array, b0: float, b1: float, b2: float,
            a0: float, a1: float, a2: float) -> None:
    # Direct form II transposed, one independent state per complete cue.
    b0, b1, b2, a1, a2 = (v / a0 for v in (b0, b1, b2, a1, a2))
    z1 = z2 = 0.0
    for i, x in enumerate(samples):
        y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        samples[i] = y


def _master_pcm(raw: bytes, profile: str, rate: int) -> bytes:
    if profile not in _EQ or rate != 48_000 or not raw or len(raw) % 2:
        raise ValueError("VOICEOVER_MASTERING_INPUT_INVALID")
    pcm = array("h")
    pcm.frombytes(raw)
    if sys.byteorder != "little":
        pcm.byteswap()
    if len(pcm) > _MAX_SAMPLES:
        raise ValueError("VOICEOVER_AUDIO_TOO_LONG")
    x = array("d", (v / 32768 for v in pcm))
    # 75Hz second-order high-pass; remove DC/rumble before profile EQ.
    w = 2 * math.pi * 75 / rate
    c, a = math.cos(w), math.sin(w) / math.sqrt(2)
    _biquad(x, (1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + a, -2 * c, 1 - a)
    for hz, bandwidth, gain in _EQ[profile]:
        w = 2 * math.pi * hz / rate
        sn, c = math.sin(w), math.cos(w)
        a = sn * math.sinh(math.log(2) / 2 * bandwidth * w / sn)
        amp = 10 ** (gain / 40)
        _biquad(x, 1 + a * amp, -2 * c, 1 - a * amp,
                1 + a / amp, -2 * c, 1 - a / amp)
    # Gentle 2:1 compression above -20dBFS, 20ms RMS blocks. Interpolate
    # between block centres rather than introduce discontinuous gain steps.
    block = rate // 50
    gains = []
    for start in range(0, len(x), block):
        part = x[start:start + block]
        rms = math.sqrt(sum(v * v for v in part) / len(part))
        gains.append(min(1.0, math.sqrt(0.1 / max(rms, 1e-12))))
    for i, v in enumerate(x):
        at = i / block - 0.5
        left = max(0, min(len(gains) - 1, math.floor(at)))
        right = min(left + 1, len(gains) - 1)
        fraction = max(0.0, min(1.0, at - left))
        x[i] = v * (gains[left] + (gains[right] - gains[left]) * fraction)
    peak = max(map(abs, x))
    rms = math.sqrt(sum(v * v for v in x) / len(x))
    if not math.isfinite(peak) or not math.isfinite(rms):
        raise ValueError("VOICEOVER_MASTERING_NONFINITE")
    if peak == 0:
        return raw
    # Cue RMS target, never boost a quiet cue more than 6dB, leave 3dB
    # sample-peak headroom for the existing TV mixer. No added/deleted frames.
    gain = min(_MAX_GAIN, _TARGET_RMS / max(rms, 1e-12), _PEAK_LIMIT / peak)
    out = array("h", (round(v * gain * 32767) for v in x))
    if sys.byteorder != "little":
        out.byteswap()
    return out.tobytes()


@dataclass(frozen=True)
class AudioReceipt:
    tts_key: str
    wav_sha256: str
    sample_rate: int
    samples: int
    duration_ms: int
    start_ms: int
    end_ms: int
    filename: str


class VoiceoverWavStore:
    """Store one verified 48 kHz mono PCM16 WAV per cue, in a private root."""

    def __init__(self, root: Path, *, sample_rate: int = 48_000):
        if not isinstance(root, Path) or not root.is_absolute():
            raise ValueError("VOICEOVER_PRIVATE_ABSOLUTE_ROOT_REQUIRED")
        if type(sample_rate) is not int or sample_rate != 48_000:
            raise ValueError("VOICEOVER_V3_TURBO_SAMPLE_RATE_REQUIRED")
        if root.is_symlink():
            raise ValueError("VOICEOVER_ROOT_SYMLINK")
        self.root = root
        self.rate = sample_rate

    def _paths(self, cue: NarrationCue) -> tuple[Path, Path, Path]:
        if (not isinstance(cue, NarrationCue)
                or not isinstance(cue.tts_key, str)
                or not _KEY.fullmatch(cue.tts_key)
                or cue.mastering_profile not in (None, *CINEMATIC_MASTERING_PROFILES.values())
                or type(cue.number) is not int or cue.number < 1
                or cue.start_ms < 0 or cue.end_ms <= cue.start_ms):
            raise ValueError("VOICEOVER_CUE_INVALID")
        base = self.root / cue.tts_key
        return base.with_suffix(".wav"), base.with_suffix(".json"), base.with_suffix(".inflight")

    def _checked_file(self, path: Path) -> bool:
        if path.is_symlink():
            raise ValueError("VOICEOVER_CACHE_SYMLINK")
        return path.is_file()

    def read(self, cue: NarrationCue) -> AudioReceipt | None:
        verified = self.read_verified(cue)
        return None if verified is None else verified[0]

    def read_verified(self, cue: NarrationCue) -> tuple[AudioReceipt, bytes] | None:
        """Validate receipt, WAV format and digest against one bounded snapshot."""
        wav, receipt, _ = self._paths(cue)
        w, r = self._checked_file(wav), self._checked_file(receipt)
        if not w and not r:
            return None
        if not w or not r or receipt.stat().st_size > 2048:
            raise ValueError("VOICEOVER_INCOMPLETE_CACHE_HOLD")
        try:
            row = json.loads(receipt.read_text("utf-8"))
            if (not isinstance(row, dict) or set(row) != {
                    "schema", "tts_key", "wav_sha256", "sample_rate",
                    "samples", "duration_ms", "start_ms", "end_ms", "filename"
            } or row["schema"] != _SCHEMA
                    or row["tts_key"] != cue.tts_key
                    or row["filename"] != wav.name
                    or row["sample_rate"] != self.rate
                    or type(row["samples"]) is not int
                    or not 0 < row["samples"] <= _MAX_SAMPLES
                    or row["duration_ms"] != max(1, (row["samples"] * 1000 + self.rate // 2) // self.rate)
                    or row["start_ms"] != cue.start_ms
                    or row["end_ms"] != cue.end_ms
                    or not isinstance(row["wav_sha256"], str)
                    or not _KEY.fullmatch(row["wav_sha256"])
                    or not 44 <= wav.stat().st_size <= _MAX_BYTES):
                raise ValueError("VOICEOVER_RECEIPT_MISMATCH")
            with wav.open("rb") as stream:
                payload = stream.read(_MAX_BYTES + 1)
            if not 44 <= len(payload) <= _MAX_BYTES:
                raise ValueError("VOICEOVER_WAV_SIZE_MISMATCH")
            with wave.open(BytesIO(payload), "rb") as wf:
                if (wf.getnchannels() != 1 or wf.getsampwidth() != 2
                        or wf.getframerate() != self.rate
                        or wf.getnframes() != row["samples"]
                        or wf.getcomptype() != "NONE"):
                    raise ValueError("VOICEOVER_WAV_FORMAT_MISMATCH")
            if hashlib.sha256(payload).hexdigest() != row["wav_sha256"]:
                raise ValueError("VOICEOVER_WAV_HASH_MISMATCH")
            return (AudioReceipt(
                row["tts_key"], row["wav_sha256"], row["sample_rate"],
                row["samples"], row["duration_ms"], row["start_ms"],
                row["end_ms"], row["filename"]
            ), payload)
        except (OSError, UnicodeError, KeyError, TypeError, ValueError,
                wave.Error, json.JSONDecodeError):
            raise ValueError("VOICEOVER_CACHE_VERIFY_FAILED") from None

    def recover_local_attempt(self, cue: NarrationCue) -> AudioReceipt | None:
        """Single Owner TTS worker only; no concurrent synthesis of this cue.

        Unlike an uncertain paid AGY call, local PCM can be regenerated.
        Keep a verified success, quarantine only incomplete/invalid artifacts.
        The caller must bound retries and never invoke this from an HTTP read.
        """
        wav, receipt, marker = self._paths(cue)
        if self.root.is_symlink() or any(p.is_symlink() for p in (wav, receipt, marker)):
            raise ValueError("VOICEOVER_CACHE_SYMLINK")
        try:
            old = self.read(cue)
        except ValueError:
            old = None
        if old is not None:
            marker.unlink(missing_ok=True)
            return old
        suffix = ".invalid-" + uuid4().hex
        for path in (wav, receipt, marker):
            if path.is_file():
                path.rename(path.with_name(path.name + suffix))
        return None

    def synthesize(self, cue: NarrationCue, chunks: Iterable[Iterable[float]]
                   ) -> tuple[AudioReceipt, bool]:
        """Finalize stream chunks once. bool=True only when newly generated.

        A failed or interrupted stream retains .inflight; retry must be an
        explicit audited operation, not a duplicate model call on replay.
        """
        wav_path, json_path, marker = self._paths(cue)
        if self.root.is_symlink():
            raise ValueError("VOICEOVER_ROOT_SYMLINK")
        old = self.read(cue)
        if old is not None:
            return old, False
        if self._checked_file(marker):
            raise ValueError("VOICEOVER_INFLIGHT_UNKNOWN_HOLD")
        self.root.mkdir(parents=True, mode=0o700, exist_ok=True)
        if self.root.is_symlink():
            raise ValueError("VOICEOVER_ROOT_SYMLINK")
        with marker.open("x", encoding="ascii") as f:
            f.write("TTV-VOICEOVER-TTS-INFLIGHT-V1\n")
            f.flush()
            os.fsync(f.fileno())
        temp_name = None
        try:
            with tempfile.NamedTemporaryFile(mode="wb", suffix=".tmp",
                                             prefix=".voice-", dir=self.root,
                                             delete=False) as f:
                temp_name = f.name
                samples = 0
                with wave.open(f, "wb") as wf:
                    wf.setnchannels(1)
                    wf.setsampwidth(2)
                    wf.setframerate(self.rate)
                    for chunk in chunks:
                        if isinstance(chunk, (str, bytes, bytearray)):
                            raise ValueError("VOICEOVER_PCM_CHUNK_INVALID")
                        packet = bytearray()
                        for value in chunk:
                            if isinstance(value, (str, bytes, bool)):
                                raise ValueError("VOICEOVER_PCM_SAMPLE_INVALID")
                            v = float(value)
                            if not math.isfinite(v) or abs(v) > 1.0:
                                raise ValueError("VOICEOVER_PCM_RANGE_INVALID")
                            samples += 1
                            if samples > _MAX_SAMPLES:
                                raise ValueError("VOICEOVER_AUDIO_TOO_LONG")
                            packet.extend(struct.pack("<h", max(-32768, min(32767,
                                                    int(round(v * 32767))))))
                        wf.writeframesraw(packet)
                    if samples == 0:
                        raise ValueError("VOICEOVER_EMPTY_AUDIO")
                f.flush()
                os.fsync(f.fileno())
            # Master only newly synthesized, version-keyed MA/HM audio.
            # Keep the same temp-file/receipt transaction and unknown-effect marker.
            if cue.mastering_profile is not None:
                with wave.open(temp_name, "rb") as wf:
                    raw = wf.readframes(samples)
                mastered = _master_pcm(raw, cue.mastering_profile, self.rate)
                if len(mastered) != samples * 2:
                    raise ValueError("VOICEOVER_MASTERING_DURATION_CHANGED")
                with open(temp_name, "wb") as f:
                    with wave.open(f, "wb") as wf:
                        wf.setnchannels(1)
                        wf.setsampwidth(2)
                        wf.setframerate(self.rate)
                        wf.writeframes(mastered)
                    f.flush()
                    os.fsync(f.fileno())
            payload = Path(temp_name).read_bytes()
            if len(payload) > _MAX_BYTES:
                raise ValueError("VOICEOVER_AUDIO_TOO_LARGE")
            digest = hashlib.sha256(payload).hexdigest()
            os.link(temp_name, wav_path)  # never overwrite an earlier success
            duration = max(1, (samples * 1000 + self.rate // 2) // self.rate)
            row = {
                "schema": _SCHEMA, "tts_key": cue.tts_key,
                "wav_sha256": digest, "sample_rate": self.rate,
                "samples": samples, "duration_ms": duration,
                "start_ms": cue.start_ms, "end_ms": cue.end_ms,
                "filename": wav_path.name
            }
            with json_path.open("x", encoding="utf-8") as f:
                json.dump(row, f, sort_keys=True, separators=(",", ":"))
                f.flush()
                os.fsync(f.fileno())
            # Do not declare TTS success until both committed files verify.
            outcome = self.read(cue)
            if outcome is None:
                raise ValueError("VOICEOVER_COMMIT_NOT_VERIFIED")
            marker.unlink()
            return outcome, True
        finally:
            if temp_name is not None:
                Path(temp_name).unlink(missing_ok=True)
            # On ANY unknown outcome, keep .inflight to prevent auto-replay.
