"""Offline VieNeu SDK adapter contract using injected fake engine."""
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from voiceover_revision import NarrationCue
from voiceover_vieneu import VieNeuOnnxSession


class FakeEngine:
    def __init__(self):
        self.calls = []
        self.closed = False

    def infer_stream(self, text, *, voice):
        self.calls.append((text, voice))
        yield [0.0, 0.1]
        yield [0.2]

    def close(self):
        self.closed = True


class VieNeuAdapterTests(unittest.TestCase):
    def test_owner_selected_ngoc_linh_is_default_and_lazy(self):
        from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID, DEFAULT_VOICE_PRESET
        from voiceover_revision import plan_voiceover
        self.assertEqual(DEFAULT_VOICE_PRESET, "Ngọc Linh")
        self.assertEqual(DEFAULT_VOICE_CACHE_ID,
                         "ngoc_linh_v3turbo_385_int8_cpu8_r1")
        session = VieNeuOnnxSession(factory=FakeEngine)
        self.assertEqual(session.voice, "Ngọc Linh")
        self.assertIsNone(session._engine)
        cue = NarrationCue(1, 0, 1500, "Thuyết minh phim", "a" * 64)
        self.assertEqual(len(list(session.stream(cue))), 2)
        self.assertEqual(session._engine.calls,
                         [("Thuyết minh phim", "Ngọc Linh")])
        session.close()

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
        with patch.dict("sys.modules", {"huggingface_hub": hub}):
            self.assertEqual(_cached_profile(), {
                "backbone_repo": str(Path("model")),
                "onnx_dir": str(Path("model") / "onnx_int8"),
            })
        self.assertEqual(download.call_count, 19)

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
