"""Offline VieNeu SDK adapter contract using injected fake engine."""
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from voiceover_revision import NarrationCue
from voiceover_vieneu import VieNeuOnnxSession


class FakeEngine:
    def __init__(self):
        self.calls = []
        self.sampling_calls = []
        self.closed = False

    def infer_stream(self, text, *, voice, **sampling):
        self.calls.append((text, voice))
        self.sampling_calls.append(sampling)
        yield [0.0, 0.1]
        yield [0.2]

    def close(self):
        self.closed = True


class VieNeuAdapterTests(unittest.TestCase):
    def test_owner_selected_mai_anh_is_default_and_lazy(self):
        from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID, DEFAULT_VOICE_PRESET
        from voiceover_revision import plan_voiceover
        self.assertEqual(DEFAULT_VOICE_PRESET, "Mai Anh")
        self.assertEqual(DEFAULT_VOICE_CACHE_ID,
                         "mai_anh_v3turbo_385_int8_cpu8_avd1")
        session = VieNeuOnnxSession(factory=FakeEngine)
        self.assertEqual(session.voice, "Mai Anh")
        self.assertIsNone(session._engine)
        cue = NarrationCue(1, 0, 1500, "Thuyết minh phim", "a" * 64)
        self.assertEqual(len(list(session.stream(cue))), 2)
        self.assertEqual(session._engine.calls,
                         [("Thuyết minh phim", "Mai Anh")])
        session.close()

    def test_selected_reference_voice_reuses_engine_and_never_falls_back(self):
        from voiceover_revision import HA_MY_VOICE_ID
        from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID
        engine = FakeEngine()
        factory = Mock(return_value=engine)
        session = VieNeuOnnxSession(factory=factory)
        cue = NarrationCue(1, 0, 1500, "Xin chào", "a"*64)
        profile = {"speaker_emb": [0.2], "codes": [1]}
        with patch.object(session, "_ha_my_voice", return_value=profile):
            list(session.stream(cue))
            list(session.stream(cue, voice_id=HA_MY_VOICE_ID))
            list(session.stream(cue, voice_id=DEFAULT_VOICE_CACHE_ID))
        self.assertEqual(factory.call_count, 1)
        self.assertEqual([v for _, v in engine.calls], ["Mai Anh", profile, "Mai Anh"])
        with self.assertRaisesRegex(ValueError, "PROFILE_MISSING"):
            list(session.stream(cue, voice_id=HA_MY_VOICE_ID))
        self.assertEqual(len(engine.calls), 3)
        self.assertEqual(session.available_voice_ids(), (DEFAULT_VOICE_CACHE_ID,))
        session.close()

    def test_avd19_exact_cross_conditioning_one_engine(self):
        from voiceover_revision import MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID
        engine = FakeEngine()
        engine._resolve_ref = Mock(return_value=("ma-embedding", "ma-codes"))
        factory = Mock(return_value=engine)
        session = VieNeuOnnxSession(factory=factory)
        cue = NarrationCue(1, 0, 1500, "Xin chào", "a"*64)
        hr01 = {"speaker_emb": "hr01-embedding", "codes": "hr01-codes"}
        hr03 = {"speaker_emb": "hr03-embedding", "codes": "hr03-codes"}
        hm = {"speaker_emb": "hm-embedding", "codes": "hm-codes"}
        with patch.object(session, "_ha_my_voice", return_value=hm), \
                patch.object(session, "_reference_voice", side_effect=lambda v: {
                    HR01_VOICE_ID: hr01, HR03_VOICE_ID: hr03}[v]):
            for v in (MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID):
                list(session.stream(cue, voice_id=v))
        self.assertEqual(factory.call_count, 1)
        self.assertEqual([v for _, v in engine.calls], [
            {"speaker_emb": "ma-embedding", "codes": "hr01-codes"},
            {"speaker_emb": "hm-embedding", "codes": "hr01-codes"},
            {"speaker_emb": "hr01-embedding", "codes": "hr03-codes"}, hr03])
        self.assertEqual(engine.sampling_calls, [{},
            {"temperature": .65, "top_k": 25, "top_p": .95},
            {"temperature": .8, "top_k": 25, "top_p": .95}, {}])
        self.assertEqual(session.available_voice_ids(), ("mai_anh_v3turbo_385_int8_cpu8_avd1",))

    def test_avd19_availability_is_reference_bound(self):
        from voiceover_revision import AVD19_VOICE_IDS, MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID, HA_MY_VOICE_ID
        session = VieNeuOnnxSession(factory=FakeEngine)
        with patch.object(session, "_profile_available", return_value=True):
            self.assertEqual(set(session.available_voice_ids()), {
                "mai_anh_v3turbo_385_int8_cpu8_avd1", HA_MY_VOICE_ID, *AVD19_VOICE_IDS})
        with patch.object(session, "_profile_available", side_effect=lambda n, h: n == "avd19-hr01-profile.npz"):
            self.assertEqual(set(session.available_voice_ids()), {
                "mai_anh_v3turbo_385_int8_cpu8_avd1", MA_V1_VOICE_ID})
        with patch.object(session, "_profile_available", side_effect=lambda n, h: n == "avd19-hr03-profile.npz"):
            self.assertEqual(set(session.available_voice_ids()), {
                "mai_anh_v3turbo_385_int8_cpu8_avd1", HR03_VOICE_ID})
        with self.assertRaisesRegex(ValueError, "PROFILE_MISSING"):
            list(session.stream(NarrationCue(1, 0, 1500, "Xin chào", "a"*64), voice_id=HR03_VOICE_ID))

    def test_default_factory_uses_verified_int8_cpu_profile(self):
        engine = FakeEngine()
        create = Mock(return_value=engine)
        sdk = SimpleNamespace(Vieneu=create)
        session = VieNeuOnnxSession()
        create.assert_not_called()
        with patch.dict("sys.modules", {"vieneu": sdk}), \
                patch("voiceover_vieneu.version", return_value="3.8.5"), \
                patch("voiceover_vieneu._cached_profile", return_value={
                    "backbone_repo": "cached-model", "onnx_dir": "cached-int8"}):
            cue = NarrationCue(1, 0, 1500, "Xin chào", "a" * 64)
            self.assertEqual(len(list(session.stream(cue))), 2)
        create.assert_called_once_with(mode="v3turbo", backend="onnx",
                                       device="cpu", precision="int8", threads=8,
                                       backbone_repo="cached-model", onnx_dir="cached-int8")
        session.close()

    def test_offline_profile_uses_pinned_graphs_without_optional_voice_file(self):
        from pathlib import Path
        from voiceover_vieneu import (
            _cached_profile, MODEL_REPO, MODEL_REVISION, CODEC_REPO, CODEC_REVISION,
        )
        def cached(repo, filename, *, revision, local_files_only, token):
            self.assertTrue(local_files_only)
            self.assertFalse(token)
            self.assertNotIn("voices_v3_turbo.json", filename)
            if repo == MODEL_REPO:
                self.assertEqual(revision, MODEL_REVISION)
                return str(Path("model") / filename)
            self.assertEqual(repo, CODEC_REPO)
            self.assertIn(revision, ("main", CODEC_REVISION))
            return str(Path("codec") / filename)
        download = Mock(side_effect=cached)
        hub = SimpleNamespace(constants=SimpleNamespace(HF_HUB_OFFLINE=True),
                              hf_hub_download=download)
        with patch.dict("sys.modules", {"huggingface_hub": hub}), \
                patch("voiceover_vieneu._bind_missing_codec_ref") as bind:
            self.assertEqual(_cached_profile(), {
                "backbone_repo": str(Path("model")),
                "onnx_dir": str(Path("model") / "onnx_int8"),
            })
        self.assertEqual(download.call_count, 19)
        bind.assert_called_once_with(Path("codec") / "moss_audio_tokenizer_decode_full.onnx")

    def test_missing_codec_ref_created_without_overwriting_other_ref(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from voiceover_vieneu import _bind_missing_codec_ref, CODEC_REVISION
        with TemporaryDirectory() as root:
            base = Path(root)
            snapshot = base / "snapshots" / CODEC_REVISION
            snapshot.mkdir(parents=True)
            codec = snapshot / "moss_audio_tokenizer_decode_full.onnx"
            codec.touch()
            ref = base / "refs" / "main"
            _bind_missing_codec_ref(codec)
            self.assertEqual(ref.read_text(), CODEC_REVISION)
            _bind_missing_codec_ref(codec)
            ref.write_text("a" * 40)
            with self.assertRaisesRegex(RuntimeError, "CODEC_PROFILE_MISMATCH"):
                _bind_missing_codec_ref(codec)
            self.assertEqual(ref.read_text(), "a" * 40)

    def test_benchmark_packages_reused_without_replacing_owner_path(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        import sys
        from voiceover_vieneu import _reuse_benchmark_packages
        with TemporaryDirectory() as root:
            base = Path(root)
            env = base / "venv"
            exe = env / "Scripts" / "python.exe"
            exe.parent.mkdir(parents=True)
            exe.touch()
            packages = env / "Lib" / "site-packages"
            packages.mkdir(parents=True)
            (base / "sdk385-ready.txt").write_text(str(exe), encoding="utf-8")
            cfg = env / "pyvenv.cfg"
            cfg.write_text("version = " + ".".join(map(str, sys.version_info[:3])))
            previous = sys.path[:]
            try:
                _reuse_benchmark_packages(base)
                _reuse_benchmark_packages(base)
                self.assertEqual(sys.path, previous + [str(packages)])
                cfg.write_text("version = 2.7.0")
                with self.assertRaisesRegex(RuntimeError, "ABI_MISMATCH"):
                    _reuse_benchmark_packages(base)
            finally:
                sys.path[:] = previous

    def test_cache_failure_does_not_start_sdk(self):
        create = Mock()
        session = VieNeuOnnxSession()
        with patch.dict("sys.modules", {"vieneu": SimpleNamespace(Vieneu=create)}), \
                patch("voiceover_vieneu.version", return_value="3.8.5"), \
                patch("voiceover_vieneu._cached_profile", side_effect=RuntimeError("CACHE_MISSING")):
            with self.assertRaisesRegex(RuntimeError, "CACHE_MISSING"):
                session.prepare()
        create.assert_not_called()

    def test_different_sdk_does_not_silently_reuse_profile(self):
        create = Mock()
        session = VieNeuOnnxSession()
        with patch.dict("sys.modules", {"vieneu": SimpleNamespace(Vieneu=create)}), \
                patch("voiceover_vieneu.version", return_value="3.9.0"):
            with self.assertRaisesRegex(RuntimeError, "VIENEU_SDK_PROFILE_MISMATCH"):
                list(session.stream(NarrationCue(1, 0, 1500, "Xin chào", "a" * 64)))
        create.assert_not_called()

    def test_one_local_engine_reused_across_cues(self):
        engines = []

        def factory():
            engine = FakeEngine()
            engines.append(engine)
            return engine

        session = VieNeuOnnxSession(voice="Minh Đức", factory=factory)
        cue1 = NarrationCue(1, 0, 1500, "Xin chào", "0" * 64)
        cue2 = NarrationCue(2, 2000, 3500, "Tiếp theo", "1" * 64)
        self.assertEqual(len(engines), 0)
        self.assertEqual(len(list(session.stream(cue1))), 2)
        self.assertEqual(len(list(session.stream(cue2))), 2)
        self.assertEqual(len(engines), 1)
        self.assertEqual(engines[0].calls,
                         [("Xin chào", "Minh Đức"), ("Tiếp theo", "Minh Đức")])
        session.close()
        self.assertTrue(engines[0].closed)

    def test_rejects_invalid_cue_before_provider(self):
        session = VieNeuOnnxSession(voice="v", factory=lambda: FakeEngine())
        with self.assertRaisesRegex(ValueError, "VIENEU_TIMED"):
            list(session.stream(NarrationCue(1, 20, 10, "abc", "0" * 64)))
        self.assertIsNone(session._engine)

    def test_empty_stream_fails(self):
        class Empty:
            def infer_stream(self, text, *, voice):
                return iter(())

        session = VieNeuOnnxSession(voice="v", factory=Empty)
        with self.assertRaisesRegex(ValueError, "VIENEU_EMPTY_STREAM"):
            list(session.stream(NarrationCue(1, 0, 2000, "hi", "0" * 64)))


if __name__ == "__main__":
    unittest.main()
