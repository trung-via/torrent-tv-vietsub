"""Offline, exact Owner-pinned complete file to independent speech reference.

No provider access, TorrServer range requests, cache mutation or new worker.
The existing trusted selection/pin readers are the only way to supply media.
Speech-derived results are advisory, including transcript-complete ASR.
"""
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import time
import wave

from audio_sync_reference import RATE, FRAME_MS, AudioReference, build_reference
from local_en_direct import _inside_private_root
from owner_selected_file_resolver import OwnerPinnedFiles, TorrServerSelectedFile, _one_basename

MAX_MEDIA_MS = 3 * 60 * 60 * 1000
FMT = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm"


@dataclass(frozen=True)
class LocalAudioObservation:
    media_key: tuple
    filename: str
    file_size: int
    stream_index: int
    duration_ms: int
    pcm_sha256: str
    reference: AudioReference


def _ms(value):
    try:
        n = Decimal(str(value)) * 1000
        if not n.is_finite() or abs(n) > MAX_MEDIA_MS + 1000:
            raise ValueError
        return int(n.to_integral_value())
    except (InvalidOperation, ValueError, OverflowError):
        raise ValueError("LOCAL_AUDIO_TIME_UNKNOWN") from None


def _run(argv, timeout, size_cap):
    # ffmpeg/ffprobe commands are constructed below with an output/time bound.
    try:
        p = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise ValueError("LOCAL_AUDIO_TOOL_UNAVAILABLE_OR_TIMEOUT") from None
    if p.returncode or not p.stdout or len(p.stdout) > size_cap:
        raise ValueError("LOCAL_AUDIO_TOOL_FAILED_OR_TOO_LARGE")
    return p.stdout


def _stat(path):
    st = path.stat()
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)


def scan_pinned_audio(media, *, duration_ms, private_media_root, read_selected,
                      locate_owner_pinned_files, detect, transcribe,
                      run=_run, ffprobe="ffprobe", ffmpeg="ffmpeg"):
    """Read only a complete, exact Owner pin, or return None if unavailable.

    Restrict the first adapter to containers with exactly one audio stream,
    declared English, and a zero media/audio time origin. An ambiguous dubs
    track or nonzero/unknown PTS is not a proven reference. Source exceptions
    are local diagnostic outcomes, not an acquisition gate.
    """
    if type(duration_ms) is not int or not 0 < duration_ms <= MAX_MEDIA_MS:
        raise ValueError("LOCAL_AUDIO_DURATION_INVALID")
    selected = read_selected(*media.key)
    if (not isinstance(selected, TorrServerSelectedFile)
            or selected.id != media.file_index or _one_basename(selected.path) != media.filename
            or type(selected.length) is not int or selected.length <= 0):
        raise ValueError("LOCAL_AUDIO_SELECTED_FILE_MISMATCH")
    pin = locate_owner_pinned_files(*media.key, selected.path)
    if pin is None:
        return None
    if not isinstance(pin, OwnerPinnedFiles):
        raise ValueError("LOCAL_AUDIO_PIN_INVALID")
    if pin.video_file_complete is not True or pin.video_path is None:
        return None
    path = _inside_private_root(pin.video_path, private_media_root)
    before = _stat(path)
    if path.name != media.filename or before[2] != selected.length or path.suffix.lower() not in (".mkv", ".mp4", ".m4v", ".webm"):
        raise ValueError("LOCAL_AUDIO_PIN_MISMATCH")
    probe_args = [ffprobe, "-v", "error", "-protocol_whitelist", "file,pipe",
                  "-format_whitelist", FMT, "-show_entries",
                  "format=duration,start_time:stream=index,codec_type,start_time:stream_tags=language",
                  "-of", "json", str(path)]
    try:
        meta = json.loads(run(probe_args, 30, 256 * 1024))
        streams = [s for s in meta["streams"] if s["codec_type"] == "audio"]
        fmt = meta["format"]
        if (len(streams) != 1 or _ms(fmt["start_time"]) != 0
                or abs(_ms(fmt["duration"]) - duration_ms) > FRAME_MS):
            return None
        stream = streams[0]
        index = stream["index"]
        if (type(index) is not int or index < 0 or _ms(stream["start_time"]) != 0
                or stream.get("tags", {}).get("language") not in ("en", "eng")):
            return None
    except (KeyError, TypeError, AttributeError, ValueError, UnicodeError):
        return None
    # The cap is slightly above the declared timeline so an overlong decoded
    # stream cannot masquerade as complete due to our own output limit.
    limit_ms = duration_ms + 3 * FRAME_MS
    max_bytes = (limit_ms + 100) * RATE * 2 // 1000
    argv = [ffmpeg, "-nostdin", "-hide_banner", "-v", "error", "-xerror",
            "-protocol_whitelist", "file,pipe", "-format_whitelist", FMT,
            "-i", str(path), "-map", f"0:{index}", "-vn", "-sn", "-dn",
            "-af", "aresample=async=1:first_pts=0", "-ac", "1", "-ar", str(RATE),
            "-c:a", "pcm_s16le", "-t", f"{limit_ms/1000:.3f}", "-f", "s16le", "pipe:1"]
    pcm = run(argv, 180, max_bytes)
    if len(pcm) % 2 or abs(len(pcm) * 1000 // (RATE * 2) - duration_ms) > FRAME_MS:
        return None
    if _stat(path) != before or read_selected(*media.key) != selected:
        raise ValueError("LOCAL_AUDIO_SELECTION_CHANGED")
    reference = build_reference(pcm, audio_origin_ms=0, media_duration_ms=duration_ms,
                                language="en", detect=detect, transcribe=transcribe)
    # Recheck at release, not merely before the CPU-intensive scan.
    if (_stat(path) != before or read_selected(*media.key) != selected
            or locate_owner_pinned_files(*media.key, selected.path) != pin):
        raise ValueError("LOCAL_AUDIO_SELECTION_CHANGED")
    return LocalAudioObservation(media.key, media.filename, selected.length, index,
                                 duration_ms, hashlib.sha256(pcm).hexdigest(), reference)


def _hash(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


class LocalWhisper:
    """Explicitly enrolled local executable/model; never downloads or installs.

    The owner supplies trusted files and exact hashes. Shared runtime libraries
    belong to the same enrolled executable distribution. No prompts, remote
    endpoints, translations, shell or source-subtitle text are passed to ASR.
    """
    def __init__(self, *, executable, executable_sha256, model, model_sha256,
                 scratch_root, total_seconds=180, window_seconds=45):
        if not (type(total_seconds) is int and 1 <= total_seconds <= 1800
                and type(window_seconds) is int and 1 <= window_seconds <= 120):
            raise ValueError("LOCAL_ASR_BUDGET_INVALID")
        for path, expected in ((executable, executable_sha256), (model, model_sha256)):
            if (not isinstance(path, Path) or not path.is_absolute() or path.is_symlink()
                    or not path.is_file() or _hash(path) != expected):
                raise ValueError("LOCAL_ASR_PIN_MISMATCH")
        if (not isinstance(scratch_root, Path) or not scratch_root.is_absolute()
                or scratch_root.is_symlink() or not scratch_root.is_dir()):
            raise ValueError("LOCAL_ASR_SCRATCH_INVALID")
        self.exe, self.model = executable, model
        self.files = (_stat(executable), _stat(model))
        self.scratch = scratch_root
        self.deadline = time.monotonic() + total_seconds
        self.window_seconds = window_seconds

    def __call__(self, pcm, language):
        budget = min(self.window_seconds, self.deadline - time.monotonic())
        if budget <= 0:
            raise TimeoutError("LOCAL_ASR_BUDGET_EXHAUSTED")
        if language != "en" or (_stat(self.exe), _stat(self.model)) != self.files:
            raise ValueError("LOCAL_ASR_PIN_OR_LANGUAGE_CHANGED")
        with tempfile.TemporaryDirectory(prefix="audio-sync-", dir=self.scratch) as tmp:
            wav = Path(tmp) / "speech.wav"
            output = Path(tmp) / "out"
            with wave.open(str(wav), "wb") as writer:
                writer.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
                writer.writeframes(pcm)
            args = [str(self.exe), "-m", str(self.model), "-f", str(wav), "-l", "en",
                    "-t", "4", "-ng", "-oj", "-of", str(output), "-np"]
            try:
                proc = subprocess.run(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                      timeout=budget, check=False)
                result = output.with_suffix(".json")
                if proc.returncode or not result.is_file() or result.stat().st_size > 1024 * 1024:
                    raise ValueError("LOCAL_ASR_OUTPUT_INVALID")
                rows = json.loads(result.read_bytes())["transcription"]
                return " ".join(row["text"].strip() for row in rows)
            except (KeyError, TypeError, AttributeError, UnicodeError, OSError, subprocess.TimeoutExpired):
                raise ValueError("LOCAL_ASR_FAILED_OR_TIMEOUT") from None
