"""Opt-in VieNeu ONNX/CPU adapter; no model is initialized on import.

The production adapter reuses the verified offline Windows cache. This module
is NOT the TV audio renderer or LAN publisher.
"""
from __future__ import annotations

from importlib.metadata import version
import hashlib
from io import BytesIO
from pathlib import Path
import sys
from typing import Callable, Iterable

from voiceover_revision import (NarrationCue, ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID,
    MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID, AVD19_VOICE_IDS)

# Human selected Mai Anh V04 (2026-12-06, standalone FP32 demo).
# Production SDK 3.8.5 INT8 voice quality remains to be verified.
# The ASCII identity is for deterministic WAV receipts; the SDK must receive
# the accented upstream preset name, not this identity.
DEFAULT_VOICE_PRESET = "Mai Anh"
DEFAULT_VOICE_CACHE_ID = ADAPTIVE_VOICE_ID
HA_MY_PROFILE_SHA256 = "ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73"
HA_MY_PROFILE_FILENAME = "duyen-ha-my-profile.npz"
REFERENCE_PROFILES = {
    HR01_VOICE_ID: ("avd19-hr01-profile.npz", "18ae1a25cde4a114a8723312d0bff812cd12786372ef8837b28c6ae5f9bb7bf7"),
    HR03_VOICE_ID: ("avd19-hr03-profile.npz", "d33679e6d093c98c348b1255bb250814bf358cd49bf0142e2dfdd38cc4c0ab39"),
}
DEFAULT_SDK_VERSION = "3.8.5"
MODEL_REPO = "pnnbao-ump/VieNeu-TTS-v3-Turbo"
MODEL_REVISION = "61b85e3d937fbbacb387714180e8182823512523"
CODEC_REPO = "OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX"
CODEC_REVISION = "ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"


def _reuse_benchmark_packages(root: Path) -> None:
    """Reuse the existing Windows venv's packages in the one Owner process."""
    exe = Path((root / "sdk385-ready.txt").read_text(encoding="utf-8-sig").strip())
    env = exe.parent.parent
    if not exe.is_file() or not env.resolve().is_relative_to(root.resolve()):
        raise RuntimeError("VIENEU_BENCHMARK_PYTHON_MISSING")
    cfg = dict(line.split("=", 1) for line in
               (env / "pyvenv.cfg").read_text(encoding="utf-8-sig").splitlines()
               if "=" in line)
    fields = {k.strip(): v.strip() for k, v in cfg.items()}
    # Binary numpy/ONNX wheels must match the Owner CPython major/minor ABI.
    if fields.get("version", "").split(".")[:2] != list(map(str, sys.version_info[:2])):
        raise RuntimeError("VIENEU_BENCHMARK_PYTHON_ABI_MISMATCH")
    packages = env / "Lib" / "site-packages"
    if not packages.is_dir():
        raise RuntimeError("VIENEU_BENCHMARK_PACKAGES_MISSING")
    # Append, do not override Owner's existing modules or execute venv .pth files.
    if str(packages) not in sys.path:
        sys.path.append(str(packages))


def _bind_missing_codec_ref(codec_file: Path) -> None:
    """Restore the local HF ref omitted by the revision-pinned benchmark."""
    snapshot = codec_file.parent
    if snapshot.name != CODEC_REVISION or snapshot.parent.name != "snapshots":
        raise RuntimeError("VIENEU_CODEC_PROFILE_MISMATCH")
    ref = snapshot.parent.parent / "refs" / "main"
    ref.parent.mkdir(exist_ok=True)
    try:
        with ref.open("x", encoding="ascii") as stream:
            stream.write(CODEC_REVISION)
    except FileExistsError:
        pass
    if ref.read_text(encoding="ascii").strip() != CODEC_REVISION:
        raise RuntimeError("VIENEU_CODEC_PROFILE_MISMATCH")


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
    codec_files = ("moss_audio_tokenizer_decode_full.onnx",
                   "moss_audio_tokenizer_decode_shared.data",
                   "moss_audio_tokenizer_decode_step.onnx",
                   "codec_browser_onnx_meta.json",
                   "moss_audio_tokenizer_encode.onnx",
                   "moss_audio_tokenizer_encode.data")
    pinned = [local(CODEC_REPO, filename, CODEC_REVISION) for filename in codec_files]
    # All required artifacts have resolved locally before creating a missing ref.
    # Do not overwrite an existing ref, download, or patch huggingface globally.
    _bind_missing_codec_ref(pinned[0])
    for filename, path in zip(codec_files, pinned):
        if local(CODEC_REPO, filename, "main") != path:
            raise RuntimeError("VIENEU_CODEC_PROFILE_MISMATCH")
    return {"backbone_repo": str(graph.parent.parent), "onnx_dir": str(graph.parent)}


class VieNeuOnnxSession:
    """One reusable local TTS object, rather than one model load per cue."""

    def __init__(self, *, voice: str = DEFAULT_VOICE_PRESET,
                 factory: Callable[[], object] | None = None,
                 benchmark_root: Path | None = None) -> None:
        if not isinstance(voice, str) or not voice.strip():
            raise ValueError("VIENEU_VOICE_REQUIRED")
        if factory is not None and not callable(factory):
            raise ValueError("VIENEU_FACTORY_INVALID")
        self.voice = voice
        self._factory = factory
        self._benchmark_root = benchmark_root
        self._engine: object | None = None
        self._ha_my: dict | None = None
        self._references: dict[str, dict] = {}
        self._expressive: dict[str, dict] = {}

    def _profile_available(self, filename: str, digest: str) -> bool:
        if self._benchmark_root is None:
            return False
        path = self._benchmark_root / "profiles" / filename
        try:
            return path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest
        except OSError:
            return False

    def available_voice_ids(self) -> tuple[str, ...]:
        # Keep old IDs valid for rollback and existing TV builds. A new ID is
        # admitted only if its exact required reference assets exist.
        ids = [DEFAULT_VOICE_CACHE_ID]
        hm = self._profile_available(HA_MY_PROFILE_FILENAME, HA_MY_PROFILE_SHA256)
        if hm:
            ids.append(HA_MY_VOICE_ID)
        hr01 = self._profile_available(*REFERENCE_PROFILES[HR01_VOICE_ID])
        hr03 = self._profile_available(*REFERENCE_PROFILES[HR03_VOICE_ID])
        if hr01:
            ids.append(MA_V1_VOICE_ID)
            if hr03:
                ids.append(HR01_VOICE_ID)
            if hm:
                ids.append(HM_V1_VOICE_ID)
        if hr03:
            ids.append(HR03_VOICE_ID)
        return tuple(ids)

    def _reference_voice(self, voice_id: str) -> dict:
        if voice_id not in self._references:
            if self._benchmark_root is None:
                raise ValueError("VIENEU_REFERENCE_PROFILE_MISSING")
            filename, digest = REFERENCE_PROFILES[voice_id]
            path = self._benchmark_root / "profiles" / filename
            if not path.is_file():
                raise ValueError("VIENEU_REFERENCE_PROFILE_MISSING")
            raw = path.read_bytes()
            if hashlib.sha256(raw).hexdigest() != digest:
                raise ValueError("VIENEU_REFERENCE_PROFILE_MISMATCH")
            import numpy as np
            with np.load(BytesIO(raw), allow_pickle=False) as data:
                emb, codes = data["speaker_emb"], data["codes"]
                if not (emb.size and codes.size and np.isfinite(emb).all()
                        and np.isfinite(codes).all() and np.linalg.norm(emb) > 0
                        and codes.dtype.kind in "iu"):
                    raise ValueError("VIENEU_REFERENCE_PROFILE_INVALID")
                self._references[voice_id] = {"speaker_emb": emb, "codes": codes}
        return self._references[voice_id]

    def _expressive_voice(self, backend: object, voice_id: str) -> dict:
        # Exact Human-selected recipes: AN retains HR01 embedding, uses HR03 codes.
        if voice_id not in self._expressive:
            if voice_id == MA_V1_VOICE_ID:
                emb, _ = backend._resolve_ref(DEFAULT_VOICE_PRESET, None, True, True)
            elif voice_id == HR01_VOICE_ID:
                emb = self._reference_voice(HR01_VOICE_ID)["speaker_emb"]
            else:
                emb = self._ha_my_voice()["speaker_emb"]
            donor = HR03_VOICE_ID if voice_id == HR01_VOICE_ID else HR01_VOICE_ID
            self._expressive[voice_id] = {
                "speaker_emb": emb,
                "codes": self._reference_voice(donor)["codes"],
            }
        return self._expressive[voice_id]

    def _ha_my_voice(self) -> dict:
        if self._ha_my is None:
            if self._benchmark_root is None:
                raise ValueError("VIENEU_HA_MY_PROFILE_MISSING")
            raw = (self._benchmark_root / "profiles" / HA_MY_PROFILE_FILENAME).read_bytes()
            if hashlib.sha256(raw).hexdigest() != HA_MY_PROFILE_SHA256:
                raise ValueError("VIENEU_HA_MY_PROFILE_MISMATCH")
            import numpy as np
            with np.load(BytesIO(raw), allow_pickle=False) as data:
                emb, codes = data["speaker_emb"], data["codes"]
                if not (emb.size and codes.size and np.isfinite(emb).all()
                        and np.isfinite(codes).all() and np.linalg.norm(emb) > 0
                        and codes.dtype.kind in "iu"):
                    raise ValueError("VIENEU_HA_MY_PROFILE_INVALID")
                self._ha_my = {"speaker_emb": emb, "codes": codes}
        return self._ha_my

    def _open(self) -> object:
        if self._engine is None:
            if self._factory is not None:
                self._engine = self._factory()
            else:
                # Optional dependency: do not import, download or allocate GPU
                # in normal Owner startup, subtitle pipeline or offline CI.
                # Same SDK/CPU profile as the verified R4.3 benchmark.
                if self._benchmark_root is not None:
                    _reuse_benchmark_packages(self._benchmark_root)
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

    def stream(self, cue: NarrationCue, *, voice_id: str = DEFAULT_VOICE_CACHE_ID) -> Iterable[object]:
        """Yield float32 PCM-like chunks per SDK; caller owns WAV encoding."""
        if (not isinstance(cue, NarrationCue) or not cue.text.strip()
                or cue.start_ms < 0 or cue.end_ms <= cue.start_ms):
            raise ValueError("VIENEU_TIMED_VI_CUE_REQUIRED")
        backend = self._open()
        if voice_id == DEFAULT_VOICE_CACHE_ID:
            voice = self.voice
        elif voice_id == HA_MY_VOICE_ID:
            voice = self._ha_my_voice()
        elif voice_id in (MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID):
            voice = self._expressive_voice(backend, voice_id)
        elif voice_id in REFERENCE_PROFILES:
            voice = self._reference_voice(voice_id)
        else:
            raise ValueError("VIENEU_VOICE_ID_UNKNOWN")
        produced = False
        sampling = {}
        if voice_id == HM_V1_VOICE_ID:
            sampling = dict(temperature=.65, top_k=25, top_p=.95)
        elif voice_id == HR01_VOICE_ID:
            sampling = dict(temperature=.8, top_k=25, top_p=.95)
        for chunk in backend.infer_stream(cue.text, voice=voice, **sampling):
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
