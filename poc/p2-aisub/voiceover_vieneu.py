"""Opt-in VieNeu ONNX/CPU adapter; no model is initialized on import.

The production adapter reuses the verified offline Windows cache. This module
is NOT the TV audio renderer or LAN publisher.
"""
from __future__ import annotations

from importlib.metadata import version
from pathlib import Path
from typing import Callable, Iterable

from voiceover_revision import NarrationCue

# Owner-selected preset, verified in upstream v3 Turbo's curated voices list.
# The ASCII identity is for deterministic WAV receipts; the SDK must receive
# the accented upstream preset name, not this identity.
DEFAULT_VOICE_PRESET = "Ngọc Linh"
DEFAULT_VOICE_CACHE_ID = "ngoc_linh_v3turbo_385_int8_cpu8_r1"
DEFAULT_SDK_VERSION = "3.8.5"
MODEL_REPO = "pnnbao-ump/VieNeu-TTS-v3-Turbo"
MODEL_REVISION = "61b85e3d937fbbacb387714180e8182823512523"
CODEC_REPO = "OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX"
CODEC_REVISION = "ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"


def _cached_profile() -> dict[str, str]:
    """Use the exact R4.3 snapshot; never fetch weights or mutate HF functions."""
    from huggingface_hub import constants, hf_hub_download
    if not constants.HF_HUB_OFFLINE:
        raise RuntimeError("VIENEU_OFFLINE_CACHE_REQUIRED")
    def local(repo: str, filename: str, revision: str) -> Path:
        return Path(hf_hub_download(repo, filename, revision=revision,
                                    local_files_only=True, token=False))
    # SDK 3.8.5 has built-in presets; a model-local voices JSON is optional.
    # Resolve the actual required INT8 graph set, not an optional voice file.
    graph = local(MODEL_REPO, "onnx_int8/config.json", MODEL_REVISION)
    for filename in ("vieneu_prefill.onnx", "vieneu_decode_step.onnx",
                     "vieneu_acoustic_cached.onnx", "vieneu_backbone_shared.data",
                     "vieneu_v3_heads.npz", "tokenizer.json"):
        local(MODEL_REPO, "onnx_int8/" + filename, MODEL_REVISION)
    # SDK 3.8.5 facade does not forward codec_dir/revision; its default
    # codec must resolve to the same existing snapshot, in offline mode.
    for filename in ("moss_audio_tokenizer_decode_full.onnx",
                     "moss_audio_tokenizer_decode_shared.data",
                     "moss_audio_tokenizer_decode_step.onnx",
                     "codec_browser_onnx_meta.json",
                     "moss_audio_tokenizer_encode.onnx",
                     "moss_audio_tokenizer_encode.data"):
        if local(CODEC_REPO, filename, "main") != local(CODEC_REPO, filename, CODEC_REVISION):
            raise RuntimeError("VIENEU_CODEC_PROFILE_MISMATCH")
    return {"backbone_repo": str(graph.parent.parent), "onnx_dir": str(graph.parent)}


class VieNeuOnnxSession:
    """One reusable local TTS object, rather than one model load per cue."""

    def __init__(self, *, voice: str = DEFAULT_VOICE_PRESET,
                 factory: Callable[[], object] | None = None) -> None:
        if not isinstance(voice, str) or not voice.strip():
            raise ValueError("VIENEU_VOICE_REQUIRED")
        if factory is not None and not callable(factory):
            raise ValueError("VIENEU_FACTORY_INVALID")
        self.voice = voice
        self._factory = factory
        self._engine: object | None = None

    def _open(self) -> object:
        if self._engine is None:
            if self._factory is not None:
                self._engine = self._factory()
            else:
                # Optional dependency: do not import, download or allocate GPU
                # in normal Owner startup, subtitle pipeline or offline CI.
                # Same SDK/CPU profile as the verified R4.3 benchmark.
                if version("vieneu") != DEFAULT_SDK_VERSION:
                    raise RuntimeError("VIENEU_SDK_PROFILE_MISMATCH")
                profile = _cached_profile()
                from vieneu import Vieneu
                self._engine = Vieneu(mode="v3turbo", backend="onnx",
                                      device="cpu", precision="int8", threads=8,
                                      **profile)
        return self._engine

    def prepare(self) -> None:
        self._open()

    def stream(self, cue: NarrationCue) -> Iterable[object]:
        """Yield float32 PCM-like chunks per SDK; caller owns WAV encoding."""
        if (not isinstance(cue, NarrationCue) or not cue.text.strip()
                or cue.start_ms < 0 or cue.end_ms <= cue.start_ms):
            raise ValueError("VIENEU_TIMED_VI_CUE_REQUIRED")
        backend = self._open()
        produced = False
        for chunk in backend.infer_stream(cue.text, voice=self.voice):
            if chunk is None:
                raise ValueError("VIENEU_EMPTY_AUDIO_CHUNK")
            produced = True
            yield chunk
        if not produced:
            raise ValueError("VIENEU_EMPTY_STREAM")

    def close(self) -> None:
        if self._engine is not None:
            cleanup = getattr(self._engine, "close", None)
            if callable(cleanup):
                cleanup()
            self._engine = None
