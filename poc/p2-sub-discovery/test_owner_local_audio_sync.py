from dataclasses import replace
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from matcher import Media
from owner_selected_file_resolver import OwnerPinnedFiles, TorrServerSelectedFile
from owner_local_audio_sync import scan_pinned_audio, LocalWhisper
from test_audio_sync_reference import mask_audio, detect


class LocalAudioSyncTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.video = self.root / "Original.mkv"
        self.video.write_bytes(b"owner video fixture")
        self.media = Media("local", "a" * 40, 1, self.video.name)
        self.record = TorrServerSelectedFile(1, self.video.name, self.video.stat().st_size)
        self.pin = OwnerPinnedFiles(video_path=self.video, video_file_complete=True)
        self.pcm = mask_audio()
        self.duration = len(self.pcm) // 32
        self.meta = {"format": {"start_time": "0", "duration": str(self.duration / 1000)},
                     "streams": [{"index": 0, "codec_type": "video"},
                                 {"index": 2, "codec_type": "audio", "start_time": "0",
                                  "tags": {"language": "eng"}}]}
        self.calls = []
        self.i = 0

    def run_tool(self, argv, timeout, cap):
        self.calls.append(argv)
        self.assertIn("file,pipe", argv)
        return json.dumps(self.meta).encode() if argv[0] == "ffprobe" else self.pcm

    def transcribe(self, *_):
        self.i += 1
        return f"Original sentence numbered {self.i} today."

    def scan(self, **changes):
        args = dict(duration_ms=self.duration, private_media_root=self.root,
                    read_selected=lambda *_: self.record,
                    locate_owner_pinned_files=lambda *_: self.pin,
                    detect=detect, transcribe=self.transcribe, run=self.run_tool)
        args.update(changes)
        return scan_pinned_audio(self.media, **args)

    def test_complete_scan_and_exact_track(self):
        observation = self.scan()
        self.assertEqual(observation.stream_index, 2)
        self.assertTrue(observation.reference.transcript_complete)
        self.assertEqual(len(observation.reference.cues), 18)
        self.assertEqual(observation.media_key, self.media.key)
        self.assertIn("0:2", self.calls[1])
        self.assertIn("-xerror", self.calls[1])
        self.assertEqual(len(self.calls), 2)

    def test_no_pin_or_incomplete_never_read_audio(self):
        for pin in (None, replace(self.pin, video_file_complete=False)):
            with self.subTest(pin=pin):
                self.assertIsNone(self.scan(locate_owner_pinned_files=lambda *_: pin))
        self.assertEqual(self.calls, [])

    def test_size_filename_outside_and_selected_identity(self):
        with self.assertRaisesRegex(ValueError, "PIN_MISMATCH"):
            self.scan(read_selected=lambda *_: replace(self.record, length=1234))
        with self.assertRaisesRegex(ValueError, "SELECTED_FILE_MISMATCH"):
            self.scan(read_selected=lambda *_: replace(self.record, id=2))
        with tempfile.TemporaryDirectory() as outside:
            foreign = Path(outside).resolve() / self.video.name
            foreign.write_bytes(self.video.read_bytes())
            with self.assertRaisesRegex(ValueError, "OUTSIDE_ROOT"):
                self.scan(locate_owner_pinned_files=lambda *_: replace(self.pin, video_path=foreign))
        self.assertEqual(self.calls, [])

    def test_ambiguous_language_or_origin_never_transcribe(self):
        original = json.loads(json.dumps(self.meta))
        for bad in ({"tags": {"language": "fra"}}, {"start_time": "0.25"}, {"tags": {}},
                    {"start_time": "N/A"}):
            self.meta = json.loads(json.dumps(original)); self.meta["streams"][1].update(bad)
            self.assertIsNone(self.scan())
        self.meta = original; self.meta["streams"].append({"index": 3, "codec_type": "audio"})
        self.assertIsNone(self.scan())
        self.assertEqual(self.i, 0)
        self.assertTrue(all(call[0] == "ffprobe" for call in self.calls))

    def test_truncated_or_overlong_pcm_never_transcribe(self):
        def run(argv, *_):
            return json.dumps(self.meta).encode() if argv[0] == "ffprobe" else self.pcm[:-6400]
        self.assertIsNone(self.scan(run=run))
        self.assertEqual(self.i, 0)
        def over(argv, *_):
            return json.dumps(self.meta).encode() if argv[0] == "ffprobe" else self.pcm + bytes(6400)
        self.assertIsNone(self.scan(run=over))
        self.assertEqual(self.i, 0)

    def test_recheck_pin_and_selected_after_asr(self):
        pinned = iter((self.pin, None))
        with self.assertRaisesRegex(ValueError, "SELECTION_CHANGED"):
            self.scan(locate_owner_pinned_files=lambda *_: next(pinned))
        self.assertEqual(self.i, 18)
        records = iter((self.record, self.record, replace(self.record, length=99)))
        with self.assertRaisesRegex(ValueError, "SELECTION_CHANGED"):
            self.scan(read_selected=lambda *_: next(records))

    def test_untrusted_whisper_pin_never_runs(self):
        with patch("owner_local_audio_sync.subprocess.run") as call:
            with self.assertRaisesRegex(ValueError, "PIN_MISMATCH"):
                LocalWhisper(executable=self.video, executable_sha256="wrong", model=self.video,
                             model_sha256="wrong", scratch_root=self.root)
            call.assert_not_called()


if __name__ == "__main__":
    unittest.main()
