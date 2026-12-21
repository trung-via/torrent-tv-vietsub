"""Synthetic native callback tests: no Windows/browser/provider effects."""
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from threading import Event
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import json
import sqlite3
import os
from contextlib import ExitStack, closing
from unittest import mock
from types import SimpleNamespace

from agy_opensubtitles_acquisition import AgyEnglishUnavailable
from agy_v13_browser_evidence import BrowserRequest, make_v13_acquirer, VERIFICATION_REVISION
from agy_v13_native_producer import (
    NativeBrowserProducer, measured_metadata, native_cache_verified,
    probe_selected, _ensure_browser_listener, NativeNoCall, NativeTerminalNoSource, _terminal_no_source,
    _download_observation, _finish_no_source, _job, _write,
)
from test_agy_v13_browser_evidence import MEDIA, compact_croatian_proof, feature_srt, proof
from owner_torrserver_ffp_tracks import TorrServerProbeBlocked


class NativeProducerTests(unittest.TestCase):
    def test_known_conflict_searches_once_more_without_caching_bad_source(self):
        from hashlib import sha256
        from agy_v13_native_producer import _base_job, owner_excluded_source
        first = proof()
        first.outcomes[2]["output"]["fieldsetText"] += "\nRuntime: 15 minutes"
        other = proof(first.download_bytes.replace(b" --> ", b"  --> "))
        other = replace(other,
            outcomes=tuple(json.loads(json.dumps(item).replace("111", "333")) for item in other.outcomes),
            artifacts=tuple({**item, "candidate_refs": ["/en/download/sub/333"]} for item in other.artifacts))
        calls = []
        def execute(request, run, profile, duration, fps):
            calls.append(request.excluded_candidate_id)
            if request.excluded_candidate_id is not None:
                self.assertEqual(request.excluded_source_sha256, sha256(first.download_bytes).hexdigest())
                self.assertIn("rejected for this exact film: 111", request.prompt(duration_seconds=duration, fps=fps))
            return first if len(calls) == 1 else other
        with TemporaryDirectory() as td:
            root = Path(td)
            producer = NativeBrowserProducer(profile=root, probe=lambda media: (7200, 24), execute=execute)
            result = make_v13_acquirer(producer)(MEDIA, root)
            self.assertEqual(calls, [None, "111"])
            self.assertTrue(owner_excluded_source(root, MEDIA, sha256(first.download_bytes).hexdigest()))
            self.assertFalse((_base_job(root, MEDIA) / "verified.json").exists())
            self.assertTrue(native_cache_verified(root, MEDIA, result.sha256, result.cues))
            self.assertEqual(make_v13_acquirer(producer)(MEDIA, root).sha256, result.sha256)
            self.assertEqual(calls, [None, "111"])

    def test_mismatched_release_with_large_overrun_searches_once_more(self):
        from hashlib import sha256
        from agy_v13_native_producer import _base_job, owner_excluded_source
        first = replace(proof(feature_srt(7302, 674)), duration_seconds=7200)
        listing = first.outcomes[0]["output"]
        rows = [dict(listing["rows"][0], release="Different Film (2017) subtitles"),
                listing["rows"][1]]
        first = replace(first, outcomes=({**first.outcomes[0],
            "output": dict(listing, rows=rows)}, *first.outcomes[1:]))
        second = proof(feature_srt(7010, 674))
        second = replace(second,
            outcomes=tuple(json.loads(json.dumps(item).replace("111", "333")) for item in second.outcomes),
            artifacts=tuple({**item, "candidate_refs": ["/en/download/sub/333"]} for item in second.artifacts))
        calls = []
        def execute(request, *_args):
            calls.append((request.excluded_candidate_id, request.excluded_source_sha256))
            return first if len(calls) == 1 else second
        with TemporaryDirectory() as td:
            root = Path(td)
            producer = NativeBrowserProducer(profile=root, probe=lambda media: (7200, 24), execute=execute)
            acquire = make_v13_acquirer(producer)
            result = acquire(MEDIA, root)
            rejected_sha = sha256(first.download_bytes).hexdigest()
            self.assertEqual(calls, [(None, None), ("111", rejected_sha)])
            self.assertTrue(owner_excluded_source(root, MEDIA, rejected_sha))
            self.assertFalse((_base_job(root, MEDIA) / "verified.json").exists())
            self.assertEqual(result.contents, second.download_bytes)
            self.assertEqual(acquire(MEDIA, root).contents, result.contents)
            self.assertEqual(len(calls), 2)

    def test_opening_only_full_external_selects_once_more_without_caching_partial(self):
        from hashlib import sha256
        from agy_v13_native_producer import _base_job, owner_excluded_source
        first = replace(proof(feature_srt(1790)), duration_seconds=8942.066, fps=30)
        second = replace(proof(feature_srt(8573, 1279)), duration_seconds=8942.066, fps=30)
        second = replace(second,
            outcomes=tuple(json.loads(json.dumps(item).replace("111", "333")) for item in second.outcomes),
            artifacts=tuple({**item, "candidate_refs": ["/en/download/sub/333"]} for item in second.artifacts))
        calls = []
        def execute(request, *_args):
            calls.append((request.excluded_candidate_id, request.excluded_source_sha256))
            return first if len(calls) == 1 else second
        with TemporaryDirectory() as td:
            root = Path(td)
            producer = NativeBrowserProducer(profile=root, probe=lambda media: (8942.066, 30), execute=execute)
            result = make_v13_acquirer(producer)(MEDIA, root)
            self.assertEqual(calls, [(None, None), ("111", sha256(first.download_bytes).hexdigest())])
            self.assertTrue(owner_excluded_source(root, MEDIA, sha256(first.download_bytes).hexdigest()))
            self.assertFalse((_base_job(root, MEDIA) / "verified.json").exists())
            self.assertEqual(result.cues, 1279)
            self.assertTrue(native_cache_verified(root, MEDIA, result.sha256, result.cues))
            self.assertEqual(make_v13_acquirer(producer)(MEDIA, root).sha256, result.sha256)
            self.assertEqual(len(calls), 2)

    def test_owner_rejection_is_exact_media_and_source_bound(self):
        from agy_v13_native_producer import _base_job, _rejection_path, owner_excluded_source
        calls = []
        def execute(request, run, profile, duration, fps):
            calls.append(request)
            return proof()
        with TemporaryDirectory() as td:
            root = Path(td)
            producer = NativeBrowserProducer(profile=root, probe=lambda media: (7200, 24), execute=execute)
            asset = make_v13_acquirer(producer)(MEDIA, root)
            base = _base_job(root, MEDIA)
            self.assertTrue(native_cache_verified(root, MEDIA, asset.sha256, asset.cues))
            owner_record = {"schema": "TTV-NATIVE-OWNER-REJECTION-V1", "filename": MEDIA.filename,
                            "candidate_id": "111", "source_sha256": asset.sha256}
            marker = _rejection_path(base)
            _write(marker, owner_record)
            self.assertTrue(owner_excluded_source(root, MEDIA, asset.sha256))
            self.assertFalse(native_cache_verified(root, MEDIA, asset.sha256, asset.cues))
            self.assertFalse(owner_excluded_source(root, replace(MEDIA, file_index=MEDIA.file_index + 1), asset.sha256))
            self.assertTrue((base / "verified.json").is_file())
            _write(marker, {**owner_record, "candidate_id": "222"})
            with self.assertRaisesRegex(AgyEnglishUnavailable, "REJECTION_RECORD_INVALID"):
                owner_excluded_source(root, MEDIA, asset.sha256)
            self.assertEqual(len(calls), 1)

    def test_excluded_candidate_never_accepted_or_retried_again(self):
        first = proof()
        first.outcomes[2]["output"]["fieldsetText"] += "\nRuntime: 15 minutes"
        calls = []
        def execute(request, run, profile, duration, fps):
            calls.append(request.excluded_candidate_id)
            return first
        with TemporaryDirectory() as td:
            root = Path(td)
            producer = NativeBrowserProducer(profile=root, probe=lambda media: (7200, 24), execute=execute)
            with self.assertRaisesRegex(AgyEnglishUnavailable, "SOURCE_REJECTED"):
                producer(BrowserRequest(MEDIA), root)
            with self.assertRaisesRegex(AgyEnglishUnavailable, "PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                producer(BrowserRequest(MEDIA), root)
            self.assertEqual(calls, [None, "111"])

    def test_cli_event_observation_preserves_raw_and_partial_lines(self):
        import subprocess
        import sys
        import time
        from owner_g2_support import run_observed_cli
        with TemporaryDirectory() as temp:
            run = Path(temp)
            path = run / "agy-stdout.jsonl"
            raw = b'{"first":1}\n{"second":2}\n{"third":3}'
            script = ("import sys,time; w=sys.stdout.buffer; "
                      "w.write(b'{\\\"first\\\":1}\\n{'); w.flush(); time.sleep(.6); "
                      "w.write(b'\\\"second\\\":2}\\n{\\\"third\\\":3}'); w.flush()")
            with path.open("wb") as out, (run / "agy-stderr.txt").open("wb") as err:
                result = run_observed_cli([sys.executable, "-c", script],
                    run=run, started=time.monotonic(), timeout=10, stdout=out, stderr=err)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(path.read_bytes(), raw)
            doc = json.loads((run / "cli-event-timing.json").read_text())
            self.assertEqual(doc["schema"], "TTV-CLI-EVENT-OBSERVATION-V1")
            self.assertTrue(doc["complete"])
            stamps = doc["observed_ms"]
            self.assertEqual(len(stamps), 3)
            self.assertEqual(stamps, sorted(stamps))
            self.assertGreaterEqual(stamps[1], stamps[0])

    def test_cli_event_observation_failure_does_not_change_exit(self):
        import time
        from owner_g2_support import wait_observed_cli
        with TemporaryDirectory() as temp:
            run = Path(temp)
            proc = mock.Mock()
            proc.wait.return_value = 7
            rc = wait_observed_cli(proc, run=run, started=time.monotonic(), timeout=3)
            self.assertEqual(rc, 7)
            doc = json.loads((run / "cli-event-timing.json").read_text())
            self.assertFalse(doc["complete"])
            self.assertEqual(doc["observed_ms"], [])
            self.assertEqual(proc.wait.call_count, 1)

    def test_cli_timeout_keeps_kill_wait_and_incomplete_sidecar(self):
        import subprocess
        import sys
        import time
        from owner_g2_support import run_observed_cli
        with TemporaryDirectory() as temp:
            run = Path(temp)
            with (run / "agy-stdout.jsonl").open("wb") as out:
                with self.assertRaises(subprocess.TimeoutExpired):
                    run_observed_cli([sys.executable, "-c", "import time; time.sleep(20)"],
                        run=run, started=time.monotonic(), timeout=.1, stdout=out)
            doc = json.loads((run / "cli-event-timing.json").read_text())
            self.assertFalse(doc["complete"])

    def test_shared_relative_rule_does_not_block_session_or_edit_globals(self):
        from agy_v13_native_producer import _session_settings
        with TemporaryDirectory() as temp:
            home = Path(temp) / "home"
            shared = home / ".gemini/config/config.json"
            primary = home / ".gemini/antigravity-cli/settings.json"
            shared.parent.mkdir(parents=True)
            primary.parent.mkdir(parents=True)
            shared.write_text(json.dumps({"permissions": {
                "deny": ["write_file(.git/aios/)"],
                "allow": ["read_file(.git/aios/)"]}}), encoding="utf-8")
            primary.write_text(json.dumps({"permissions": {
                "deny": ["write_file(.git/aios/)"]}}), encoding="utf-8")
            originals = (shared.read_bytes(), primary.read_bytes())
            run = Path(temp) / "job"
            run.mkdir()
            settings = json.loads(_session_settings(run, home).read_text(encoding="utf-8"))
            self.assertEqual(settings["permissions"]["deny"],
                             ["write_file(" + (run / ".git/aios").as_posix() + ")"])
            self.assertEqual((shared.read_bytes(), primary.read_bytes()), originals)

    def test_unfamiliar_rules_preserved_without_preflight_hold(self):
        from agy_v13_native_producer import _session_settings
        with TemporaryDirectory() as temp:
            home = Path(temp) / "home"
            primary = home / ".gemini/antigravity-cli/settings.json"
            primary.parent.mkdir(parents=True)
            rules = {"allow": ["read_file(.git/aios/**)", "read_file(C:/repo/.git/aios)"],
                     "deny": ["write_file(.git/aios/**)", "mcp(ttv-browser/click)"],
                     "ask": ["mcp(ttv-browser/navigate_page)"]}
            primary.write_text(json.dumps({"permissions": rules}), encoding="utf-8")
            original = primary.read_bytes()
            run = Path(temp) / "job"
            run.mkdir()
            settings = json.loads(_session_settings(run, home).read_text(encoding="utf-8"))
            self.assertEqual(settings["permissions"], rules)
            self.assertEqual(primary.read_bytes(), original)

    def test_measured_metadata(self):
        self.assertEqual(measured_metadata(b'{"format":{"duration":"7200"},"streams":[{"codec_type":"video","avg_frame_rate":"24/1"}]}'), (7200, 24))
        for raw in (b'{}', b'{"format":{"duration":"7200"},"streams":[{"codec_type":"video","avg_frame_rate":"0/0"}]}'):
            with self.assertRaises(AgyEnglishUnavailable):
                measured_metadata(raw)

    def test_ffp_failure_uses_only_exact_local_metadata_probe(self):
        record = SimpleNamespace(id=MEDIA.file_index, path=MEDIA.filename,
                                 torrent_title=MEDIA.torrent_title, length=10000)
        reader = mock.Mock(return_value=record)
        reader.config.localhost_port = 8090
        metadata = b'{"format":{"duration":"7200"},"streams":[{"codec_type":"video","avg_frame_rate":"24/1"}]}'
        ffp = mock.Mock(side_effect=TorrServerProbeBlocked("P3_FFP_LOCAL_READ_UNAVAILABLE"))
        fallback = mock.Mock(return_value=metadata)
        self.assertEqual(probe_selected(reader, MEDIA, ffp, fallback), (7200, 24))
        ffp.assert_called_once_with(f"http://127.0.0.1:8090/ffp/{MEDIA.torrent_hash}/{MEDIA.file_index}", 8.0)
        fallback.assert_called_once_with(f"http://127.0.0.1:8090/play/{MEDIA.torrent_hash}/{MEDIA.file_index}")
        self.assertTrue(all(call.args == MEDIA.key for call in reader.call_args_list))
        fallback.reset_mock()
        self.assertEqual(probe_selected(reader, MEDIA, mock.Mock(return_value=metadata), fallback), (7200, 24))
        fallback.assert_not_called()
        reader.return_value = SimpleNamespace(id=MEDIA.file_index + 1, path=MEDIA.filename,
                                              torrent_title=MEDIA.torrent_title, length=10000)
        with self.assertRaisesRegex(AgyEnglishUnavailable, "MEDIA_CHANGED"):
            probe_selected(reader, MEDIA, ffp, fallback)
        fallback.assert_not_called()

    def test_missing_measurements_allow_only_unchanged_selected_record(self):
        record = SimpleNamespace(id=MEDIA.file_index, path=MEDIA.filename,
                                 torrent_title=MEDIA.torrent_title, length=10000)
        reader = mock.Mock(return_value=record)
        reader.config.localhost_port = 8090
        ffp = mock.Mock(side_effect=TorrServerProbeBlocked("UNAVAILABLE"))
        fallback = mock.Mock(side_effect=AgyEnglishUnavailable("AGY_EN_NATIVE_FFPROBE_UNAVAILABLE"))
        self.assertEqual(probe_selected(reader, MEDIA, ffp, fallback), (None, None))
        self.assertTrue(all(call.args == MEDIA.key for call in reader.call_args_list))
        changed = SimpleNamespace(**{**vars(record), "length": 20000})
        reader.side_effect = [record, record, changed]
        with self.assertRaisesRegex(AgyEnglishUnavailable, "MEDIA_CHANGED"):
            probe_selected(reader, MEDIA, ffp, fallback)

    def test_ffp_failure_does_not_probe_if_selected_record_changed(self):
        original = SimpleNamespace(id=MEDIA.file_index, path=MEDIA.filename,
                                   torrent_title=MEDIA.torrent_title, length=10000)
        changed = SimpleNamespace(**{**vars(original), "length": 20000})
        reader = mock.Mock(side_effect=[original, changed])
        reader.config.localhost_port = 8090
        fallback = mock.Mock(side_effect=AssertionError("must not read changed file"))
        with self.assertRaisesRegex(AgyEnglishUnavailable, "MEDIA_CHANGED"):
            probe_selected(reader, MEDIA, mock.Mock(side_effect=TorrServerProbeBlocked("UNAVAILABLE")), fallback)
        fallback.assert_not_called()

    def test_completed_browser_close_is_scoped_and_best_effort(self):
        import owner_g2_support as support
        with TemporaryDirectory() as temp:
            root = Path(temp)
            fake_os = mock.Mock(wraps=os)
            fake_os.name = "nt"
            fake_os.environ = os.environ
            with mock.patch.object(support, "os", fake_os), mock.patch.object(
                    support.subprocess, "run", return_value=SimpleNamespace(returncode=0)) as invoke:
                self.assertEqual(support.close_completed_browser("pwsh", root, 9555, root), "CLOSED")
                args, kwargs = invoke.call_args
                self.assertIn("Browser.close", args[0][-1])
                self.assertNotIn("Stop-Process", args[0][-1])
                self.assertEqual(kwargs["env"]["TTV_NATIVE_PORT"], "9555")
                self.assertEqual(kwargs["env"]["TTV_NATIVE_PROFILE"], str(root))
                invoke.return_value = SimpleNamespace(returncode=3)
                self.assertEqual(support.close_completed_browser("pwsh", root, 9556, root), "IDENTITY_UNVERIFIED")
                with self.assertRaises(ValueError):
                    support.close_completed_browser("pwsh", root, 9444, root)
                self.assertEqual(invoke.call_count, 2)

    def test_browser_recovery_uses_single_bounded_owner_command(self):
        with mock.patch("agy_v13_native_producer.subprocess.run", return_value=SimpleNamespace(returncode=0)) as run:
            _ensure_browser_listener("pwsh", Path("existing-profile"))
            run.assert_called_once()
            cmd = run.call_args.args[0][-1]
            self.assertIn("Start-Process", cmd)
            self.assertIn("remote-debugging-port=9555", cmd)
            self.assertNotIn("Stop-Process", cmd)
            self.assertNotIn("9444", cmd)
            self.assertEqual(run.call_args.kwargs["timeout"], 40)
        with mock.patch("agy_v13_native_producer.subprocess.run", return_value=SimpleNamespace(returncode=4)):
            with self.assertRaisesRegex(AgyEnglishUnavailable, "BROWSER_PROFILE_RUNNING_NO_LISTENER"):
                _ensure_browser_listener("pwsh", Path("existing-profile"))

    def test_one_call_retained_evidence_and_cache_receipt(self):
        calls = []
        def execute(*args):
            calls.append(args)
            return proof()
        with TemporaryDirectory() as temp:
            root = Path(temp)
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24), execute=execute)
            acquire = make_v13_acquirer(producer)
            first = acquire(MEDIA, root)
            second = acquire(MEDIA, root)
            self.assertEqual(first, second)
            self.assertEqual(len(calls), 1)
            self.assertTrue(native_cache_verified(root, MEDIA, first.sha256, first.cues))
            self.assertFalse(native_cache_verified(root, replace(MEDIA, file_index=3), first.sha256, first.cues))

    def test_other_film_waits_for_browser_without_dropping_request(self):
        entered, release = Event(), Event()
        calls = []
        def execute(req, *args):
            calls.append(req.media.file_index)
            if req.media == MEDIA:
                entered.set()
                if not release.wait(5):
                    raise AssertionError("test did not release browser")
            return replace(proof(), media=req.media)
        with TemporaryDirectory() as temp:
            root = Path(temp)
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24), execute=execute)
            with ThreadPoolExecutor(max_workers=2) as workers:
                a = workers.submit(producer, BrowserRequest(MEDIA), root)
                self.assertTrue(entered.wait(2))
                b = workers.submit(producer, BrowserRequest(replace(MEDIA, file_index=3)), root)
                try:
                    self.assertEqual(calls, [2])
                finally:
                    release.set()
                self.assertEqual(a.result(timeout=5).media.file_index, 2)
                self.assertEqual(b.result(timeout=5).media.file_index, 3)
            self.assertEqual(calls, [2, 3])

    def test_completed_invalid_source_does_not_block_other_films(self):
        calls = []
        def execute(req, *args):
            calls.append(req.media.file_index)
            return replace(proof(), media=req.media, fresh_download_verified=req.media.file_index != 2)
        with TemporaryDirectory() as temp:
            root = Path(temp)
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24), execute=execute)
            with self.assertRaisesRegex(AgyEnglishUnavailable, "SOURCE_REJECTED"):
                producer(BrowserRequest(MEDIA), root)
            self.assertFalse((root / ".native-v13/browser.pending").exists())
            self.assertTrue(list(root.rglob("terminal.json")))
            with self.assertRaises(AgyEnglishUnavailable):
                producer(BrowserRequest(MEDIA), root)
            self.assertEqual(producer(BrowserRequest(replace(MEDIA, file_index=3)), root).media.file_index, 3)
            self.assertEqual(calls, [2, 3])

    def test_recover_retained_croatian_binding_rejection_without_redownload(self):
        from dataclasses import asdict
        from agy_v13_native_producer import recover_comparison_rejected
        p = compact_croatian_proof()
        with TemporaryDirectory() as temp:
            root = Path(temp)
            run = _job(root, MEDIA)
            run.mkdir(parents=True)
            (run / "download.bin").write_bytes(p.download_bytes)
            evidence = {"media": asdict(MEDIA), "duration": p.duration_seconds,
                        "fps": p.fps, "outcomes": p.outcomes, "artifacts": p.artifacts}
            _write(run / "provider.started.json", {"started": 1})
            _write(run / "terminal.json", {"status": "SOURCE_REJECTED",
                                          "reason": "AGY_EN_SELECTED_CANDIDATE_UNBOUND"})
            terminal = (run / "terminal.json").read_bytes()
            wrong = [dict(p.artifacts[0], candidate_refs=["/en/download/sub/222"])]
            _write(run / "evidence.json", dict(evidence, artifacts=wrong))
            with self.assertRaisesRegex(AgyEnglishUnavailable, "DOWNLOAD_UNVERIFIED"):
                recover_comparison_rejected(run, MEDIA)
            self.assertFalse((run / "verified.json").exists())
            _write(run / "evidence.json", evidence)
            asset = recover_comparison_rejected(run, MEDIA)
            self.assertEqual((asset.language, asset.cues), ("hr", 1279))
            self.assertEqual((run / "download.bin").read_bytes(), p.download_bytes)
            self.assertEqual((run / "terminal.json").read_bytes(), terminal)
            execute = mock.Mock(side_effect=AssertionError("no second provider"))
            producer = NativeBrowserProducer(profile=root, probe=execute, execute=execute)
            self.assertEqual(make_v13_acquirer(producer)(MEDIA, root), asset)
            self.assertTrue(native_cache_verified(root, MEDIA, asset.sha256, asset.cues,
                                                  language="hr"))
            execute.assert_not_called()

    def test_recover_retained_encoding_rejection_without_provider(self):
        from dataclasses import asdict
        from agy_v13_native_producer import recover_comparison_rejected
        p = proof(b"1\n00:00:01,123 --> 00:00:02,456\nIt\x92s caf\xe9.\n")
        with TemporaryDirectory() as temp:
            root = Path(temp)
            run = _job(root, MEDIA)
            run.mkdir(parents=True)
            (run / "download.bin").write_bytes(p.download_bytes)
            _write(run / "evidence.json", {"media": asdict(MEDIA), "duration": p.duration_seconds,
                   "fps": p.fps, "outcomes": p.outcomes, "artifacts": p.artifacts})
            _write(run / "provider.started.json", {"started": 1})
            _write(run / "terminal.json", {"status": "SOURCE_REJECTED",
                   "reason": "AGY_EN_ARTIFACT_TIMELINE_INVALID"})
            terminal = (run / "terminal.json").read_bytes()
            asset = recover_comparison_rejected(run, MEDIA)
            self.assertEqual(asset.contents, b"1\n00:00:01,123 --> 00:00:02,456\nIt\xe2\x80\x99s caf\xc3\xa9.\n")
            self.assertEqual((run/"download.bin").read_bytes(), p.download_bytes)
            self.assertEqual((run/"terminal.json").read_bytes(), terminal)
            execute = mock.Mock(side_effect=AssertionError("no second provider"))
            producer = NativeBrowserProducer(profile=root, probe=execute, execute=execute)
            self.assertEqual(make_v13_acquirer(producer)(MEDIA,root),asset)
            self.assertTrue(native_cache_verified(root,MEDIA,asset.sha256,asset.cues))
            execute.assert_not_called()

    def test_recover_retained_comparison_rejection_without_provider(self):
        from dataclasses import asdict
        from agy_v13_native_producer import recover_comparison_rejected
        p = proof()
        p = replace(p, outcomes=(p.outcomes[0], *p.outcomes[2:]))
        with TemporaryDirectory() as temp:
            root = Path(temp)
            run = _job(root, MEDIA)
            run.mkdir(parents=True)
            (run / "download.bin").write_bytes(p.download_bytes)
            _write(run / "evidence.json", {"media": asdict(MEDIA), "duration": p.duration_seconds,
                   "fps": p.fps, "outcomes": p.outcomes, "artifacts": p.artifacts})
            _write(run / "provider.started.json", {"started": 1})
            _write(run / "terminal.json", {"status": "SOURCE_REJECTED",
                   "reason": "AGY_EN_RELEASE_COMPARISON_MISSING"})
            asset = recover_comparison_rejected(run, MEDIA)
            self.assertEqual(asset.cues, 125)
            self.assertEqual((run / "download.bin").read_bytes(), p.download_bytes)
            self.assertTrue((run / "terminal.json").exists())
            execute = mock.Mock(side_effect=AssertionError("no second provider"))
            producer = NativeBrowserProducer(profile=root, probe=execute, execute=execute)
            self.assertEqual(producer(BrowserRequest(MEDIA), root), p)
            execute.assert_not_called()

    def test_recover_retained_release_mismatch_without_provider(self):
        from dataclasses import asdict
        from agy_v13_native_producer import recover_comparison_rejected
        p = proof()
        listing = dict(p.outcomes[0]["output"])
        listing["rows"] = [dict(listing["rows"][0],
            release="Example.Film.2160p.x264-OTHER.srt"), listing["rows"][1]]
        p = replace(p, outcomes=(dict(p.outcomes[0], output=listing), *p.outcomes[1:]))
        with TemporaryDirectory() as temp:
            root = Path(temp)
            run = _job(root, MEDIA)
            run.mkdir(parents=True)
            (run / "download.bin").write_bytes(p.download_bytes)
            _write(run / "evidence.json", {"media": asdict(MEDIA), "duration": p.duration_seconds,
                   "fps": p.fps, "outcomes": p.outcomes, "artifacts": p.artifacts})
            _write(run / "provider.started.json", {"started": 1})
            _write(run / "terminal.json", {"status": "SOURCE_REJECTED",
                   "reason": "AGY_EN_MEDIA_RELEASE_MISMATCH"})
            self.assertEqual(recover_comparison_rejected(run, MEDIA).cues, 125)
            observation = json.loads((run / "evidence.json").read_text())["timeline_observation"]
            self.assertIn("AGY_EN_MEDIA_RELEASE_MISMATCH", observation["quality_warnings"])
            self.assertEqual((run / "download.bin").read_bytes(), p.download_bytes)
            self.assertEqual(observation["sync"], "UNVERIFIED")
            execute = mock.Mock(side_effect=AssertionError("no second provider"))
            producer = NativeBrowserProducer(profile=root, probe=execute, execute=execute)
            self.assertEqual(producer(BrowserRequest(MEDIA), root), p)
            execute.assert_not_called()

    def test_recover_retained_partial_list_without_provider(self):
        from dataclasses import asdict
        from agy_v13_native_producer import recover_comparison_rejected
        p=proof()
        listing=dict(p.outcomes[0]["output"],has_next=True)
        p=replace(p,outcomes=(dict(p.outcomes[0],output=listing),*p.outcomes[1:]))
        with TemporaryDirectory() as temp:
            root=Path(temp)
            run=_job(root,MEDIA)
            run.mkdir(parents=True)
            (run/"download.bin").write_bytes(p.download_bytes)
            _write(run/"evidence.json",{"media":asdict(MEDIA),"duration":p.duration_seconds,
                   "fps":p.fps,"outcomes":p.outcomes,"artifacts":p.artifacts})
            _write(run/"provider.started.json",{"started":1})
            _write(run/"terminal.json",{"status":"SOURCE_REJECTED","reason":"AGY_EN_LIST_COVERAGE_UNVERIFIED"})
            self.assertEqual(recover_comparison_rejected(run,MEDIA).cues,125)
            execute=mock.Mock(side_effect=AssertionError("no second provider"))
            producer=NativeBrowserProducer(profile=root,probe=execute,execute=execute)
            self.assertEqual(producer(BrowserRequest(MEDIA),root),p)
            execute.assert_not_called()

    def test_preprovider_recovery_retains_receipt_and_calls_only_once(self):
        import agy_v13_native_producer as native
        attempts = []
        def execute(req, run, *args):
            attempts.append(req.media)
            if len(attempts) == 1:
                raise AgyEnglishUnavailable("AGY_EN_NATIVE_TASK_TAB_UNAVAILABLE")
            native._write(run / "provider.started.json", {"started": 1})
            return proof()
        with TemporaryDirectory() as temp, mock.patch.object(native, "run_windows", execute):
            root = Path(temp)
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24), execute=execute)
            with self.assertRaises(NativeNoCall):
                producer(BrowserRequest(MEDIA), root)
            self.assertFalse((root / ".native-v13/browser.pending").exists())
            self.assertEqual(producer(BrowserRequest(MEDIA), root), proof())
            self.assertEqual(producer(BrowserRequest(MEDIA), root), proof())
            self.assertEqual(len(attempts), 2)
            archives = list((root / ".native-v13").glob("*.preprovider-*"))
            self.assertEqual(len(archives), 1)
            self.assertIn("PRE_PROVIDER_BLOCKED", (archives[0] / "terminal.json").read_text())

    def test_metadata_error_is_proven_no_call(self):
        with TemporaryDirectory() as temp:
            execute = mock.Mock(side_effect=AssertionError("no provider"))
            producer = NativeBrowserProducer(profile=Path(temp), execute=execute,
                probe=mock.Mock(side_effect=AgyEnglishUnavailable("AGY_EN_NATIVE_VIDEO_PROBE_REQUIRED")))
            with self.assertRaises(NativeNoCall):
                producer(BrowserRequest(MEDIA), Path(temp))
            execute.assert_not_called()

    def test_terminal_no_source_releases_browser_but_not_same_job(self):
        calls = []
        def execute(req, *args):
            calls.append(req.media.file_index)
            if req.media == MEDIA:
                raise NativeTerminalNoSource("AGY_EN_NATIVE_NO_SOURCE")
            return replace(proof(), media=req.media)
        with TemporaryDirectory() as temp:
            root = Path(temp)
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24), execute=execute)
            with self.assertRaises(NativeTerminalNoSource):
                producer(BrowserRequest(MEDIA), root)
            with self.assertRaises(AgyEnglishUnavailable):
                producer(BrowserRequest(MEDIA), root)
            self.assertEqual(producer(BrowserRequest(replace(MEDIA, file_index=3)), root).media.file_index, 3)
            self.assertEqual(calls, [2, 3])

    def test_retained_native_no_source_is_read_only_and_never_accepts_unknown(self):
        import agy_v13_native_producer as native
        with TemporaryDirectory() as temp:
            root = Path(temp)
            run = native._job(root, MEDIA)
            run.mkdir(parents=True)
            terminal = {"status":"NO_SOURCE","error_type":"NativeTerminalNoSource",
                        "reason":"AGY_EN_NATIVE_NO_SOURCE"}
            native._write(run/"terminal.json",terminal)
            native._write(run/"provider.started.json",{"started":1})
            native._write(run/"no-source-observation.json",{
                "schema":"TTV-NATIVE-NO-SOURCE-V1",
                "basis":"CLI_TERMINAL_AND_STABLE_BROWSER_HISTORY_DIRECTORY",
                "before":{"synthetic":True},"after":[{"synthetic":True},{"synthetic":True}],
                "quiet_seconds":2})
            (run/"agy-stdout.jsonl").write_text("synthetic terminal",encoding="utf-8")
            with mock.patch.object(native,"_terminal_no_source",return_value=True) as proof:
                self.assertTrue(native.retained_native_no_source(root,MEDIA))
                self.assertFalse(native.retained_native_no_source(root,MEDIA,multilingual=True))
                proof.assert_called_once()
                (run.parent/"browser.pending").write_text(run.name,encoding="utf-8")
                self.assertFalse(native.retained_native_no_source(root,MEDIA))
                (run.parent/"browser.pending").unlink()
                native._write(run/"terminal.json",dict(terminal,status="ACCESS_BLOCKED"))
                self.assertFalse(native.retained_native_no_source(root,MEDIA))
                native._write(run/"terminal.json",dict(terminal,status="RESULT_UNKNOWN_REVIEW_REQUIRED"))
                self.assertFalse(native.retained_native_no_source(root,MEDIA))
                self.assertFalse(native.retained_native_no_source(root,replace(MEDIA,file_index=3)))
                self.assertEqual(proof.call_count,1)

    def test_legacy_en_no_source_archived_once_for_new_multilingual_request(self):
        import agy_v13_native_producer as native
        with TemporaryDirectory() as temp:
            root = Path(temp)
            run = native._job(root, MEDIA)
            run.mkdir(parents=True)
            native._write(run/"terminal.json", {"status":"NO_SOURCE",
                "error_type":"NativeTerminalNoSource","reason":"AGY_EN_NATIVE_NO_SOURCE"})
            native._write(run/"provider.started.json", {"started":1})
            native._write(run/"no-source-observation.json",{
                "schema":"TTV-NATIVE-NO-SOURCE-V1",
                "basis":"CLI_TERMINAL_AND_STABLE_BROWSER_HISTORY_DIRECTORY",
                "before":{"synthetic":True},"after":[{"synthetic":True},{"synthetic":True}],
                "quiet_seconds":2})
            (run/"agy-stdout.jsonl").write_text("synthetic legacy result",encoding="utf-8")
            execute = mock.Mock(return_value=proof())
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200,24), execute=execute)
            with mock.patch.object(native,"_terminal_no_source",return_value=True):
                self.assertFalse(native.retained_native_no_source(root,MEDIA,multilingual=True))
                self.assertTrue(native.retained_native_no_source(root,MEDIA))
                # An outstanding browser claim must remain untouched.
                pending = run.parent/"browser.pending"
                pending.write_text(run.name,encoding="utf-8")
                with self.assertRaises(AgyEnglishUnavailable):
                    producer(BrowserRequest(MEDIA),root)
                execute.assert_not_called()
                self.assertEqual(pending.read_text("utf-8"),run.name)
                # Fixture simulates independently reconciled idle state.
                pending.unlink()
                first = make_v13_acquirer(producer)(MEDIA,root)
                self.assertEqual(make_v13_acquirer(producer)(MEDIA,root),first)
                execute.assert_called_once()
                archived = list(run.parent.glob(run.name+".en-no-source-*"))
                self.assertEqual(len(archived),1)
                self.assertEqual((archived[0]/"agy-stdout.jsonl").read_text("utf-8"),"synthetic legacy result")
                self.assertEqual(native._json(run/"search_scope.json"),{"scope":"all_languages"})
                self.assertFalse(pending.exists())

    def test_no_source_requires_terminal_and_passive_observed_tools(self):
        passive = {"step_update": {"tool_name": "call_mcp_tool", "tool_info": {
            "parameters": {"ToolName": "list_pages"}, "output": "0: page"}}}
        result = {"event": "result", "result": {"status": "SUCCESS",
            "response": '{"status":"NO_PLAUSIBLE_CANDIDATE"}'}}
        stream = lambda *rows: "\n".join(json.dumps(row) for row in rows)
        self.assertTrue(_terminal_no_source(stream(passive, result)))
        call = {"step_update": {"tool_name": "call_mcp_tool", "tool_info": {
            "parameters": {"ToolName": "list_pages"}}}}
        self.assertTrue(_terminal_no_source(stream(call, passive, result)))
        self.assertFalse(_terminal_no_source(stream(call, result)))
        self.assertFalse(_terminal_no_source(stream(passive)))
        click = {"step_update": {"tool_name": "call_mcp_tool", "tool_info": {
            "parameters": {"ToolName": "evaluate_script"}, "output": "unknown"}}}
        self.assertTrue(_terminal_no_source(stream(passive, click, result)))
        clicked = {"step_update": {"tool_name": "call_mcp_tool", "tool_info": {
            "parameters": {"ToolName": "evaluate_script"}, "output": {"clicked": True}}}}
        self.assertFalse(_terminal_no_source(stream(passive, clicked, result)))

    def _search_trace(self):
        rows = []
        for name, output in (("list_pages", "0: https://www.opensubtitles.org/"),
                             ("navigate_page", "navigation complete"),
                             ("evaluate_script", {"rows": [], "heading": "English"})):
            params = {"ServerName": "ttv-browser", "ToolName": name}
            rows.extend(({"step_update": {"tool_name": "call_mcp_tool",
                "tool_info": {"parameters": params}}},
                {"step_update": {"tool_name": "call_mcp_tool",
                "tool_info": {"parameters": params, "output": output}}}))
        rows.append({"event":"result","result":{"status":"SUCCESS",
            "response":'{"status":"NO_PLAUSIBLE_CANDIDATE"}'}})
        return "\n".join(json.dumps(row) for row in rows)

    def test_real_recipe_trace_requires_unchanged_independent_observations(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            baseline = {"browser":"a","history":"b","files":"c"}
            observe = mock.Mock(side_effect=[baseline, baseline])
            wait = mock.Mock()
            self.assertTrue(_finish_no_source(self._search_trace(), root, root, baseline, root,
                observe=observe, wait=wait))
            self.assertEqual(observe.call_count, 2)
            wait.assert_called_once_with(2)
            self.assertTrue((root/"no-source-observation.json").is_file())
            for changed in (None, {**baseline, "history":"new"}, {**baseline, "files":"new"}):
                self.assertFalse(_finish_no_source(self._search_trace(), root, root, baseline, root,
                    observe=mock.Mock(side_effect=[baseline, changed]), wait=mock.Mock()))
            self.assertFalse(_finish_no_source(self._search_trace(), root, root, None, root,
                observe=mock.Mock(), wait=mock.Mock()))

    def test_history_and_directory_observation_detects_downloads_and_partial(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            profile, dest = root/"profile", root/"downloads"
            (profile/"Default").mkdir(parents=True)
            dest.mkdir()
            (profile/"Default/Preferences").write_text(json.dumps({"download":{"default_directory":str(dest)}}))
            history = profile/"Default/History"
            with closing(sqlite3.connect(history)) as con, con:
                con.execute("create table downloads(id integer,state integer,start_time integer,received_bytes integer,total_bytes integer,target_path text,current_path text)")
            with mock.patch("agy_v13_native_producer._browser_identity", return_value=("browser","tab")):
                baseline = _download_observation(profile, dest)
                self.assertIsNotNone(baseline)
                self.assertEqual(_download_observation(profile, dest), baseline)
                partial = dest/"new.crdownload"
                partial.write_bytes(b"partial")
                self.assertIsNone(_download_observation(profile, dest))
                partial.unlink()
                with closing(sqlite3.connect(history)) as con, con:
                    con.execute("insert into downloads values(1,0,123,0,5,'x','x')")
                self.assertIsNone(_download_observation(profile, dest))
                with closing(sqlite3.connect(history)) as con, con:
                    con.execute("update downloads set state=2")
                self.assertNotEqual(_download_observation(profile, dest), baseline)

    def test_old_cache_revision_revalidates_retained_bytes_without_provider(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            execute = mock.Mock(return_value=proof())
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24), execute=execute)
            asset = make_v13_acquirer(producer)(MEDIA, root)
            job = _job(root, MEDIA)
            receipt = json.loads((job/"verified.json").read_text())
            self.assertEqual(receipt["verification_revision"], VERIFICATION_REVISION)
            receipt.pop("verification_revision")
            _write(job/"verified.json", receipt)
            self.assertTrue(native_cache_verified(root, MEDIA, asset.sha256, asset.cues))
            self.assertEqual(make_v13_acquirer(producer)(MEDIA, root), asset)
            execute.assert_called_once()
            (job/"download.bin").write_bytes(b"changed")
            self.assertFalse(native_cache_verified(root, MEDIA, asset.sha256, asset.cues))
            with self.assertRaises(AgyEnglishUnavailable):
                producer(BrowserRequest(MEDIA), root)
            execute.assert_called_once()


    def test_clean_native_quota_choice_is_one_prompt_and_old_429_stays_unknown(self):
        import agy_v13_native_producer as native
        quota = native
        from datetime import datetime, timedelta, timezone
        for case, expected, metadata in (
            ("exhausted", quota.SONNET, True),
            ("sonnet_weekly_zero", None, True),
            ("sonnet_short_zero", None, True),
            ("sonnet_both_zero", None, True),
            ("partial_sonnet_zero", quota.NEON, True),
            ("remaining", quota.NEON, True),
            ("expired", quota.NEON, True),
            ("credits_on", quota.NEON, False),
            ("explicit", quota.SONNET, False),
        ):
            with self.subTest(case=case), TemporaryDirectory() as temp, ExitStack() as stack:
                root=Path(temp)
                profile, dest = root/"profile", root/"downloads"
                profile.mkdir()
                dest.mkdir()
                job=native._job(root,MEDIA)
                selection=job/"model-selection.json"
                clock=datetime.now(timezone.utc)
                reset=clock + timedelta(hours=-1 if case=="expired" else 1)
                evidence={"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
                    {"name":"Gemini Models","description":"Models within this group: Gemini Neon, Gemini Carbon",
                     "buckets":[{"id":"gemini-weekly","window":"weekly","reset_time":reset.isoformat(),
                                 "remaining_fraction":0.006 if case=="remaining" else 0},
                                {"id":"gemini-5h","window":"5h","remaining_fraction":1}]},
                    {"name":"Claude and GPT models","description":"Models within this group: Claude Sonnet 5.5",
                     "buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":1},
                                {"id":"3p-5h","window":"5h","remaining_fraction":1}]},
                ]}}}
                if case.startswith("sonnet_") or case=="partial_sonnet_zero":
                    alternate=evidence["command"]["data"]["groups"][1]["buckets"]
                    for index, bucket in enumerate(alternate):
                        if (case=="sonnet_both_zero" or
                                index==int(case=="sonnet_short_zero")):
                            bucket["remaining_fraction"]=0
                            if case!="partial_sonnet_zero":
                                bucket["reset_time"]=reset.isoformat()
                argv=[]
                def control(args, **kwargs):
                    argv.append(args)
                    self.assertEqual(args[:3],["agy.exe","--settings",str(job/"session-settings.json")])
                    self.assertFalse((job/"provider.started.json").exists())
                    self.assertFalse(selection.exists())
                    self.assertIs(json.loads((job/"session-settings.json").read_text())["useG1Credits"],False)
                    self.assertEqual(kwargs["stdin"],quota.subprocess.DEVNULL)
                    self.assertLessEqual(kwargs["timeout"],8)
                    if args[-1]=="models":
                        result=(f"{quota.NEON}\tGemini Neon (Low)\n"
                                f"{quota.SONNET}\tClaude Sonnet 5.5 (Medium)\n").encode()
                    else:
                        self.assertEqual(args[-2:],["usage","--json"])
                        result=json.dumps(evidence).encode()
                    return SimpleNamespace(returncode=0,stdout=result)
                def settings(run, _home):
                    path=run/"session-settings.json"
                    path.write_text(json.dumps({"useG1Credits":case=="credits_on"}))
                    return path
                def browser(*_):
                    self.assertFalse((job/"provider.started.json").exists())
                    if case=="explicit":
                        self.assertFalse(selection.exists())
                    else:
                        row=json.loads(selection.read_text())
                        self.assertEqual(row["requested_model"],expected)
                        self.assertEqual(row["reason"],{
                            "exhausted":"GEMINI_QUOTA_EXHAUSTED",
                            "remaining":"NO_VERIFIED_QUOTA_SWITCH",
                            "expired":"NO_VERIFIED_QUOTA_SWITCH",
                            "partial_sonnet_zero":"NO_VERIFIED_QUOTA_SWITCH",
                            "credits_on":"CREDITS_NOT_DISABLED",
                        }[case])
                    return "www.opensubtitles.org"
                def app(_args, **kwargs):
                    self.assertTrue((job/"provider.started.json").exists())
                    self.assertEqual(kwargs["env"]["TTV_AGY_MODEL"],expected)
                    kwargs["stderr"].write(b"HTTP 429 RESOURCE_EXHAUSTED")
                    return SimpleNamespace(returncode=1)
                fake_os=mock.Mock(wraps=os)
                fake_os.name="nt"
                fake_os.environ={"GEMINI_API_KEY":"must_be_removed"}
                def stub(name, **kwargs):
                    return stack.enter_context(mock.patch.object(native,name,**kwargs))
                stub("os",new=fake_os)
                stub("preflight_antigravity",return_value="agy.exe")
                verify=stub("_verify_browser",side_effect=browser)
                stub("_session_settings",side_effect=settings)
                stub("_download_destination",return_value=dest)
                stub("_download_observation",return_value=None)
                observed=stub("run_observed_cli",side_effect=app)
                stack.enter_context(mock.patch.object(native.shutil,"which",return_value="pwsh"))
                stack.enter_context(mock.patch.object(quota.subprocess,"run",side_effect=control))
                req=BrowserRequest(MEDIA,model=quota.SONNET,thinking_level="medium") if case=="explicit" else BrowserRequest(MEDIA)
                producer=NativeBrowserProducer(profile=profile,probe=lambda _: (7200,24))
                if expected is None:
                    with self.assertRaisesRegex(native.NativeTerminalQuotaBlocked,
                                                "AGY_EN_NATIVE_QUOTA_EXHAUSTED") as caught:
                        producer(req,root)
                    from owner_session_bridge import _safe_block_reason
                    self.assertEqual(_safe_block_reason(caught.exception), "AGY_EN_NATIVE_QUOTA_EXHAUSTED")
                else:
                    with self.assertRaisesRegex(AgyEnglishUnavailable,"AGY_EN_NATIVE_RESULT_UNKNOWN"):
                        producer(req,root)
                self.assertEqual(len(argv),2 if metadata else 0)
                pending=job.parent/"browser.pending"
                terminal=(job/"terminal.json").read_bytes()
                if expected is None:
                    self.assertEqual(json.loads(terminal),{
                        "reason":"AGY_EN_NATIVE_QUOTA_EXHAUSTED","status":"QUOTA_BLOCKED",
                        "error_type":"NativeTerminalQuotaBlocked",
                    })
                    self.assertFalse(pending.exists())
                    self.assertFalse((job/"provider.started.json").exists())
                    self.assertFalse((job/"prompt.txt").exists())
                    self.assertEqual(json.loads(selection.read_text()),{
                        "schema":"TTV-AGY-EN-MODEL-SELECTION-V1","requested_model":None,
                        "reason":"BOTH_MODEL_GROUPS_QUOTA_EXHAUSTED",
                    })
                else:
                    self.assertEqual(json.loads(terminal)["reason"],"AGY_EN_NATIVE_CLI_RESULT_UNKNOWN")
                    self.assertEqual(json.loads(terminal)["status"],"RESULT_UNKNOWN_REVIEW_REQUIRED")
                    self.assertEqual(pending.read_text(),job.name)
                with self.assertRaisesRegex(AgyEnglishUnavailable,"PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                    producer(req,root)
                self.assertEqual((job/"terminal.json").read_bytes(),terminal)
                self.assertEqual(len(argv),2 if metadata else 0)
                if expected is None:
                    self.assertFalse(pending.exists())
                    observed.assert_not_called()
                    verify.assert_not_called()
                else:
                    self.assertEqual(pending.read_text(),job.name)
                    observed.assert_called_once()
                    verify.assert_called_once()

    def test_run_windows_search_no_source_then_b_or_unknown_hold(self):
        import agy_v13_native_producer as native
        for ambiguous in (False, True):
            with self.subTest(ambiguous=ambiguous), TemporaryDirectory() as temp, ExitStack() as stack:
                root = Path(temp)
                profile, dest = root/"profile", root/"downloads"
                profile.mkdir()
                dest.mkdir()
                base = {"browser":"a","history":"b","files":"c"}
                changed = {**base, "history":"changed"}
                browser_calls = []
                # A later request may observe again; uncertain history must still HOLD.
                observed = mock.Mock(side_effect=[base, changed, None, None] if ambiguous else [base, base, base, base])
                def patch(name, **kwargs):
                    return stack.enter_context(mock.patch.object(native, name, **kwargs))
                def fake_run(args, **kwargs):
                    # No redundant help invocation; preserve the job override.
                    self.assertNotIn("--help", args[-1])
                    self.assertIn("--settings $env:TTV_SESSION_SETTINGS", args[-1])
                    self.assertIn("stdout", kwargs)
                    self.assertIn("stderr", kwargs)
                    browser_calls.append(args)
                    if len(browser_calls) == 1:
                        output = self._search_trace()
                    else:
                        rows = [{"step_update":{"tool_name":"call_mcp_tool","tool_info":{
                            "parameters":{"ServerName":"ttv-browser","ToolName":"list_pages"},
                            "output":"0: https://www.opensubtitles.org/"}}}]
                        for event in proof().outcomes:
                            rows.append({"step_update":{"tool_name":"call_mcp_tool","tool_info":{
                                "parameters":{"ServerName":"ttv-browser","ToolName":event["tool"]},
                                "output":event["output"]}}})
                        output = "\n".join(json.dumps(row) for row in rows)
                    kwargs["stdout"].write(output.encode())
                    return SimpleNamespace(returncode=0)
                fake_os = mock.Mock(wraps=os)
                fake_os.name = "nt"
                fake_os.environ = {}
                patch("os", new=fake_os)
                patch("preflight_antigravity", return_value="agy")
                patch("_validated_antigravity_alias", return_value="gemini")
                patch("_verify_browser", return_value="www.opensubtitles.org")
                patch("_session_settings", return_value=root/"session-settings.json")
                patch("_download_destination", return_value=dest)
                patch("_download_observation", new=observed)
                stack.enter_context(mock.patch.object(native.shutil,"which",return_value="pwsh"))
                stack.enter_context(mock.patch.object(native,"run_observed_cli",side_effect=fake_run))
                stack.enter_context(mock.patch.object(native.time,"sleep"))
                patch("_fresh_downloads", side_effect=lambda *_: [] if len(browser_calls)==1 else [
                    (proof().download_bytes, proof().artifacts[0])])
                producer = NativeBrowserProducer(profile=profile, probe=lambda _: (7200,24))
                with self.assertRaisesRegex(AgyEnglishUnavailable, "RESULT_UNKNOWN" if ambiguous else "NO_SOURCE"):
                    producer(BrowserRequest(MEDIA),root)
                pending = root/".native-v13/browser.pending"
                self.assertEqual(pending.exists(), ambiguous)
                self.assertEqual((_job(root,MEDIA)/"no-source-observation.json").is_file(), not ambiguous)
                timing=json.loads((_job(root,MEDIA)/"cli-timing.json").read_text())
                self.assertEqual(timing["schema"],"TTV-CLI-PHASE-TIMING-V1")
                for field in ("pre_cli_ms","cli_ms","total_observed_ms"):
                    self.assertGreaterEqual(timing[field],0)
                b = replace(MEDIA,file_index=3)
                if ambiguous:
                    with self.assertRaises(AgyEnglishUnavailable):
                        producer(BrowserRequest(b),root)
                    self.assertEqual(len(browser_calls),1)
                else:
                    self.assertEqual(producer(BrowserRequest(b),root).media,b)
                    self.assertEqual(len(browser_calls),2)
                # The independently observed no-source result must resume as
                # the same typed outcome; ambiguous effects remain HOLD.
                terminal_before = (_job(root,MEDIA)/"terminal.json").read_bytes()
                with self.assertRaisesRegex(
                        AgyEnglishUnavailable if ambiguous else NativeTerminalNoSource,
                        "PRIOR_ATTEMPT_REVIEW_REQUIRED" if ambiguous else "AGY_EN_NATIVE_NO_SOURCE"):
                    producer(BrowserRequest(MEDIA),root)
                self.assertEqual((_job(root,MEDIA)/"terminal.json").read_bytes(), terminal_before)
                self.assertEqual(len(browser_calls),1 if ambiguous else 2)

    def test_access_blocked_reconciliation_never_replays_or_bypasses(self):
        import agy_v13_native_producer as native
        for scenario in ("known", "history_changed", "missing_terminal", "tool_error", "no_baseline"):
            with self.subTest(scenario=scenario), TemporaryDirectory() as temp, ExitStack() as stack:
                root = Path(temp)
                profile, dest = root/"profile", root/"downloads"
                profile.mkdir()
                dest.mkdir()
                base = {"browser":"a","history":"b","files":"c"}
                changed = {**base, "history":"changed"}
                observed = mock.Mock(side_effect=[None] if scenario == "no_baseline" else
                                     [base, changed] if scenario == "history_changed" else
                                     [base, base, base])
                def patch(name, **kwargs):
                    return stack.enter_context(mock.patch.object(native, name, **kwargs))
                def fake_run(args, **kwargs):
                    def event(name, output, error=None):
                        info = {"parameters":{"ServerName":"ttv-browser","ToolName":name}, "output":output}
                        if error:
                            info["error"] = error
                        return {"step_update":{"tool_name":"call_mcp_tool","tool_info":info}}
                    rows = [event("list_pages", "0: https://www.opensubtitles.org/"),
                            event("navigate_page", "Making sure you're not a bot",
                                  "unresolved tool error" if scenario == "tool_error" else None)]
                    if scenario != "missing_terminal":
                        rows.append({"event":"result","result":{"status":"SUCCESS",
                                     "response":'{"status":"ACCESS_BLOCKED"}'}})
                    kwargs["stdout"].write("\n".join(json.dumps(row) for row in rows).encode())
                    return SimpleNamespace(returncode=0)
                fake_os = mock.Mock(wraps=os)
                fake_os.name = "nt"
                fake_os.environ = {}
                patch("os", new=fake_os)
                patch("preflight_antigravity", return_value="agy")
                patch("_validated_antigravity_alias", return_value="gemini")
                patch("_verify_browser", return_value="www.opensubtitles.org")
                patch("_session_settings", return_value=root/"session-settings.json")
                patch("_download_destination", return_value=dest)
                patch("_download_observation", new=observed)
                stack.enter_context(mock.patch.object(native.shutil,"which",return_value="pwsh"))
                cli = stack.enter_context(mock.patch.object(native,"run_observed_cli",side_effect=fake_run))
                stack.enter_context(mock.patch.object(native.time,"sleep"))
                downloads = patch("_fresh_downloads", side_effect=AssertionError("no download attempt after access denial"))
                producer = NativeBrowserProducer(profile=profile, probe=lambda _: (7200,24))
                known = scenario == "known"
                with self.assertRaisesRegex(AgyEnglishUnavailable,
                        "ACCESS_BLOCKED$" if known else "ACCESS_BLOCKED_RESULT_UNKNOWN$"):
                    producer(BrowserRequest(MEDIA),root)
                job = _job(root,MEDIA)
                terminal = json.loads((job/"terminal.json").read_text())
                self.assertEqual(terminal["status"], "ACCESS_BLOCKED" if known else "RESULT_UNKNOWN_REVIEW_REQUIRED")
                self.assertEqual(terminal["reason"], "AGY_EN_NATIVE_ACCESS_BLOCKED")
                self.assertEqual((root/".native-v13/browser.pending").exists(), not known)
                self.assertEqual((job/"no-source-observation.json").exists(), known)
                with self.assertRaisesRegex(AgyEnglishUnavailable, "PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                    producer(BrowserRequest(MEDIA),root)
                if not known:
                    with self.assertRaisesRegex(AgyEnglishUnavailable,"BROWSER_BUSY_OR_UNKNOWN"):
                        producer(BrowserRequest(replace(MEDIA,file_index=3)),root)
                cli.assert_called_once()
                downloads.assert_not_called()


    def test_completed_download_failure_new_request_archives_and_retries(self):
        import agy_v13_native_producer as native
        for idle in (False, True):
            with self.subTest(idle=idle), TemporaryDirectory() as temp:
                root = Path(temp)
                job = _job(root, MEDIA)
                job.mkdir(parents=True)
                pending = job.parent / "browser.pending"
                pending.write_text(job.name)
                _write(job / "terminal.json", {"status": "RESULT_UNKNOWN_REVIEW_REQUIRED",
                    "reason": "AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED"})
                _write(job / "provider.started.json", {"started": 1})
                execute = mock.Mock(side_effect=lambda req, run, *args: proof())
                with mock.patch.object(native, "run_windows", execute), \
                     mock.patch.object(native, "_completed_download_failure_idle", return_value=idle), \
                     mock.patch.object(native, "close_completed_browser"):
                    producer = NativeBrowserProducer(profile=root,
                        probe=lambda _: (7200, 24), execute=execute)
                    if idle:
                        self.assertEqual(producer(BrowserRequest(MEDIA), root), proof())
                        self.assertEqual(producer(BrowserRequest(MEDIA), root), proof())
                        execute.assert_called_once()
                        archives = list(job.parent.glob("*.download-failed-*"))
                        self.assertEqual(len(archives), 1)
                        self.assertTrue((archives[0] / "terminal.json").is_file())
                        self.assertFalse(pending.exists())
                    else:
                        with self.assertRaisesRegex(AgyEnglishUnavailable, "PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                            producer(BrowserRequest(MEDIA), root)
                        execute.assert_not_called()
                        self.assertTrue(pending.exists())

    def test_candidate_locale_provenance_from_exact_paired_MCP_calls(self):
        from agy_v13_browser_evidence import DETAIL_LANGUAGE_QUERY, filter_gate, verify_evidence
        from agy_v13_native_producer import _observed_outcomes
        from test_agy_v13_browser_evidence import URL

        index_for = {"list":0, "search":1, "detail":2, "independent-old":3, "click":4}

        def event(tool, *, step_name, output=None, args=None, completed=True,
                  converse="mcp-native-test", index_offset=0, state=None):
            params = {"ServerName": "ttv-browser", "ToolName": tool}
            if args is not None:
                params["Arguments"] = args
            info = {"parameters": params}
            if completed:
                info["output"] = output
            return {"step_update": {"tool_name": "call_mcp_tool", "conversation_id": converse,
                                    "step_index": index_for[step_name] + index_offset, "tool_info": info,
                                    "state": state or ("DONE" if completed else "ACTIVE")}}

        def evaluate(step, output, *, fn="() => {}", page_id=7, completion_fn=None, paired=True,
                     wrong_conversation=False, wrong_index=False, duplicate=False, other_session=False,
                     wrong_status=False):
            args = {"function": fn, "pageId": page_id}
            session = "different-session" if other_session else "mcp-native-test"
            started = event("evaluate_script", step_name=step, args=args, completed=False, converse=session)
            return ([started] * (2 if duplicate else 1) if paired else []) + [
                event("evaluate_script", step_name=step, output=output,
                      converse="unrelated" if wrong_conversation else session,
                      index_offset=100 if wrong_index else 0,
                      state="ACTIVE" if wrong_status else None,
                      args=args | {"function": completion_fn} if completion_fn is not None else args)]

        base = compact_croatian_proof()
        original_list = base.outcomes[0]["output"]
        original_detail = base.outcomes[1]["output"]
        original_click = base.outcomes[2]["output"]

        def collect(*, tags=("Bulgarian", "bul"), locale="en", suffix="bg", expected="bg",
                    function=DETAIL_LANGUAGE_QUERY, paired=True, mismatch=False,
                    detail_page=7, click_page=7, path_mismatch=False, id_mismatch=False,
                    url_mismatch=False, augment=False, legacy=False, legacy_conflict=False,
                    foreign_asset=False, detail_title="Example Film 2017", blob=None,
                    wrong_conversation=False, wrong_index=False, duplicate=False, other_session=False,
                    duplicate_after=None, wrong_status=False):
            url = original_detail["url"].removesuffix("hr") + suffix
            # Preserve the existing first-party release evidence separately.
            listing = original_list | {"rows": [original_list["rows"][0] | {
                "href": url, "lang": "", "code": "", "rel": base.media.filename,
            }]}
            detail = dict(url=url, candidate_id="111", title=detail_title,
                          btnVisible=True, fieldsetText=original_detail["fieldsetText"],
                          downloadHref=original_detail["downloadHref"], downloaderChecked=None,
                          candidate_languages=list(tags), document_locale=locale)
            if legacy:
                detail = {k:v for k,v in detail.items() if k not in ("document_locale","candidate_languages")}
                detail |= {"lang": "en", "language_code": "bg"}
            elif augment:
                detail["host_detail_language"] = {"script_sha256": "b"*64, "page_id": 7}
            click = original_click | {
                "pageUrl": url + ("-another" if url_mismatch else ""),
                "href": (original_click["href"] + "?changed=1"
                         if path_mismatch else original_click["href"]),
                "id": "888" if id_mismatch else "111",
            }
            rec = [event("list_pages", step_name="list", completed=False),
                   event("list_pages", step_name="list", output=f"## Pages\n7: {URL}/ [selected]")]
            rec += evaluate("search", listing)
            rec += evaluate("detail", detail, fn=function, page_id=detail_page, paired=paired,
                            completion_fn=DETAIL_LANGUAGE_QUERY + " " if mismatch else None,
                            wrong_conversation=wrong_conversation, wrong_index=wrong_index,
                            duplicate=duplicate, other_session=other_session, wrong_status=wrong_status)
            if duplicate_after:
                duplicate_row = event(
                    "evaluate_script", step_name="detail", output=detail,
                    args={"pageId":7} if duplicate_after == "malformed-args" else {
                        "pageId":7, "function":function,
                    }, completed=duplicate_after != "start")
                if duplicate_after == "malformed-envelope":
                    duplicate_row["step_update"].pop("tool_info")
                rec.append(duplicate_row)
            if legacy_conflict:
                rec += evaluate("independent-old", original_detail | {
                    "url": url, "lang": "en", "language_code": expected})
            rec += evaluate("click", click, page_id=click_page)
            outcomes = _observed_outcomes("\n".join(json.dumps(e) for e in rec),
                                          "www.opensubtitles.org")
            artifact = base.artifacts
            if foreign_asset:
                artifact = (artifact[0] | {"candidate_refs": ["/en/download/sub/888"]},)
            if blob is not None:
                from hashlib import sha256
                artifact = (artifact[0] | {"bytes":len(blob), "sha256":sha256(blob).hexdigest()},)
            return replace(base, outcomes=outcomes, artifacts=artifact,
                           download_bytes=base.download_bytes if blob is None else blob)

        for changes, expected in (
            ({}, "bg"), ({"locale":"", "tags":("bg",)}, "bg"),
            ({"locale":"zh-Hant","tags":("Chinese","zh-CN"),"suffix":"zh-hans"}, "zh-Hans"),
            ({"locale":"en","tags":("Chinese","zh-HK"),"suffix":"zh-hant"}, "zh-Hant"),
            ({"tags":("Bulgarian","English")}, None),
            ({"tags":("zh-CN","zh-HK"), "suffix":"zh-hans"}, None),
            ({"tags":(), "locale":"bg"}, None),
            ({"function":"() => ({})", "augment":True}, None),
            ({"legacy":True, "function":"() => ({})"}, None),
            ({"legacy_conflict":True}, None),
            ({"augment":True}, None), ({"mismatch":True}, None), ({"paired":False}, None),
            ({"wrong_conversation":True}, None), ({"wrong_index":True}, None),
            ({"duplicate":True}, None), ({"other_session":True}, None), ({"wrong_status":True}, None),
            ({"duplicate_after":"completion"}, None), ({"duplicate_after":"start"}, None),
            ({"duplicate_after":"malformed-args"}, None), ({"duplicate_after":"malformed-envelope"}, None),
            ({"detail_page":8}, None), ({"click_page":8}, None),
            ({"id_mismatch":True}, None), ({"path_mismatch":True}, None),
            ({"url_mismatch":True}, None), ({"foreign_asset":True}, None),
        ):
            with self.subTest(changes=changes):
                candidate = collect(**changes)
                result = filter_gate(candidate.outcomes, candidate.artifacts)
                self.assertEqual(result["accepted"], expected is not None)
                if expected:
                    self.assertEqual(result["chosen_language"], expected)
                    asset = verify_evidence(BrowserRequest(candidate.media), candidate, reject_bound_conflict=True)
                    self.assertEqual(asset.language, expected)
                else:
                    with self.assertRaises(AgyEnglishUnavailable):
                        verify_evidence(BrowserRequest(candidate.media), candidate, reject_bound_conflict=True)

        for changes, error in (
            ({"detail_title":"Example Film 2019"}, "AGY_EN_CONFIRMED_CANDIDATE_MISMATCH"),
            ({"detail_title":"Different Film 2019", "blob":feature_srt(9500)},
             "AGY_EN_CONFIRMED_CANDIDATE_MISMATCH"),
            ({"blob":b"1\n00:10:00,000 --> 00:01:00,000\nSynthetic\n"},
             "AGY_EN_ARTIFACT_TIMELINE_INVALID"),
        ):
            with self.subTest(changes=changes):
                candidate = collect(**changes)
                self.assertTrue(filter_gate(candidate.outcomes, candidate.artifacts)["accepted"])
                with self.assertRaisesRegex(AgyEnglishUnavailable,error):
                    verify_evidence(BrowserRequest(candidate.media), candidate, reject_bound_conflict=True)

    def test_host_post_click_supplements_exact_generic_detail_without_rewriting_trace(self):
        from agy_v13_browser_evidence import HostPostClickDetail, filter_gate, verify_evidence
        from test_agy_v13_browser_evidence import URL, out

        base = compact_croatian_proof()
        page = URL + "/en/subtitles/111/example-en"
        href = URL + "/en/subtitleserve/sub/111"
        detail = {"url":page,"candidate_id":"111","title":"Example Film 2017",
                  "btnVisible":True,"fieldsetText":"Visible download","downloadHref":href,
                  "downloaderChecked":None,"candidate_languages":[],"document_locale":"en"}
        click = {"clicked":True,"id":"111","pageUrl":page,"href":href,"downloaderChecked":False}
        # Actual-shaped search row is not considered a selected row by this
        # language gate; generic detail shape is present but supplies no language.
        listing = {"url":URL + "/en/unknown-route","rows":[
            {"href":page,"lang":"en","code":"en","release":"Example Film 2017"}]}
        outcomes = (out(19,listing), out(25,detail) | {"host_page_id":7},
                    out(28,click) | {"host_page_id":7})
        initial = filter_gate(outcomes,base.artifacts)
        self.assertFalse(initial["accepted"])
        self.assertEqual(initial["host_post_click_probe"],(28,7,page,href,"111"))
        verified_doc = detail | {"candidate_languages":["English","eng"]}
        marker = HostPostClickDetail(28,7,1760000000000.0,verified_doc)
        proof = replace(base,outcomes=outcomes,host_post_click=marker)
        self.assertEqual(verify_evidence(BrowserRequest(base.media),proof).language,"en")
        self.assertEqual(proof.outcomes,outcomes)  # no pretend pre-click event
        for wrong in (
            replace(marker,click_event=25), replace(marker,page_id=8),
            replace(marker,detail=verified_doc | {"url":page+"-other"}),
            replace(marker,detail=verified_doc | {"downloadHref":href+"?changed"}),
            replace(marker,detail=verified_doc | {"title":"Example Film 2019"}),
            replace(marker,detail=verified_doc | {"candidate_languages":["en","bg"]}),
            replace(marker,detail=verified_doc | {"candidate_languages":[]}),
            replace(marker,detail=verified_doc | {"syntheticExtra":True}),
            replace(marker,document_epoch_ms=float("nan")),
        ):
            with self.subTest(wrong=wrong):
                self.assertFalse(filter_gate(outcomes,base.artifacts,post_click=wrong)["accepted"])

        bad_artifact = (base.artifacts[0] | {"candidate_refs":["/en/download/sub/888"]},)
        old_conflict = out(24, ({k:v for k,v in detail.items() if k not in
                              ("candidate_languages","document_locale")} |
                              {"lang":"en","language_code":"bg"}))
        for trace, artifact in (
            (outcomes,bad_artifact),
            ((outcomes[0],old_conflict,*outcomes[1:]),base.artifacts),
            ((*outcomes,out(29,{"read":"unrelated"})),base.artifacts),
            ((outcomes[0],outcomes[2]),base.artifacts),  # missing pre-detail
            ((outcomes[0],outcomes[1],out(28,click)),base.artifacts),  # no verified click scope
            ((outcomes[0],outcomes[1],out(28,click|{"downloaderChecked":0})|
              {"host_page_id":7}),base.artifacts),  # numeric false is not the checkbox
            ((outcomes[0],outcomes[1],out(26,detail|{"downloadHref":href+"?changed"})|
              {"host_page_id":7},outcomes[2]),base.artifacts),  # other pre-detail for same ID
            ((outcomes[0],out(25,detail|{"host_post_click":marker}),outcomes[2]),base.artifacts),
        ):
            with self.subTest(trace=trace):
                result = filter_gate(trace,artifact,post_click=marker)
                self.assertFalse(result["accepted"])
                self.assertIsNone(result["host_post_click_probe"])

    def test_post_read_quality_rejection_is_one_provider_attempt_and_stays_retained(self):
        from agy_v13_browser_evidence import HostPostClickDetail
        import agy_v13_native_producer as native
        from test_agy_v13_browser_evidence import URL, out

        base = compact_croatian_proof()
        page = URL+"/en/subtitles/111/example-en"
        href = URL+"/en/subtitleserve/sub/111"
        detail = {"url":page,"candidate_id":"111","title":"Example Film 2019",
                  "btnVisible":True,"fieldsetText":"Visible download","downloadHref":href,
                  "downloaderChecked":None,"candidate_languages":[],"document_locale":"en"}
        click = {"clicked":True,"id":"111","pageUrl":page,"href":href,"downloaderChecked":False}
        proof = replace(base, outcomes=(out(25,detail)|{"host_page_id":7},
                                       out(28,click)|{"host_page_id":7}),
                        host_post_click=HostPostClickDetail(28,7,1760000000000,
                            detail|{"candidate_languages":["en"]}))
        with TemporaryDirectory() as temp:
            root = Path(temp)
            execute = mock.Mock(return_value=proof)
            producer = NativeBrowserProducer(profile=root,
                 probe=lambda _: (proof.duration_seconds,proof.fps),execute=execute)
            request = BrowserRequest(base.media)
            with self.assertRaisesRegex(AgyEnglishUnavailable,"AGY_EN_NATIVE_SOURCE_REJECTED"):
                producer(request,root)
            execute.assert_called_once()
            path = _job(root,base.media)
            terminal = native._json(path/"terminal.json")
            self.assertEqual(terminal["status"],"SOURCE_REJECTED")
            self.assertEqual(terminal["reason"],"AGY_EN_CONFIRMED_CANDIDATE_MISMATCH")
            self.assertFalse(native._rejection_path(path).exists())
            self.assertEqual(native._json(path/"evidence.json")["host_post_click"]["click_event"],28)
            self.assertTrue((path/"download.bin").exists())
            with self.assertRaisesRegex(AgyEnglishUnavailable,"PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                producer(request,root)
            execute.assert_called_once()
            self.assertEqual(native._json(path/"terminal.json"),terminal)

    def test_host_post_click_anchors_franchise_release_lines_not_url_less_rows(self):
        from agy_v13_browser_evidence import HostPostClickDetail, filter_gate, verify_evidence
        from test_agy_v13_browser_evidence import URL, out

        base = compact_croatian_proof()
        media = replace(base.media,filename="Fiction.Saga.The.Voyage.2017.1080p.WEB-DL.x264-GRP.mkv")
        page = URL+"/en/subtitles/111/fiction-example-en"
        href = URL+"/en/subtitleserve/sub/111"
        release = "Fiction Saga: The Voyage (2017) [Stereo & extras] 1080i · 01:50:00"
        text = "\n".join(["Subtitles", "Download", "Uploaded 2018", "Status", "Language"]+
                           ["Independent line"]*10+[release,release])
        pre = {"url":page,"candidate_id":"111","title":"OpenSubtitles Viewer",
               "btnVisible":True,"fieldsetText":text,"downloadHref":href,
               "downloaderChecked":None,"candidate_languages":[],"document_locale":"en"}
        click = {"clicked":True,"id":"111","pageUrl":page,"href":href,"downloaderChecked":None}
        # Reproduce actual missing URL: even a very convincing row must not
        # substitute for the candidate-local proof on the detail page.
        listing = {"count":1,"next":"","rows":[{"href":page,"lang":"en","code":"en","release":release}]}

        def trace(text_before):
            return (out(19,listing),out(25,pre|{"fieldsetText":text_before})|{"host_page_id":7},
                    out(28,click)|{"host_page_id":7})

        def marker(text_after):
            return HostPostClickDetail(28,7,1760000000000,
                pre|{"fieldsetText":text_after,"candidate_languages":["English","eng"]})

        retained = trace(text)
        before = filter_gate(retained,base.artifacts)
        self.assertFalse(before["accepted"])
        self.assertEqual(before["host_post_click_probe"],(28,7,page,href,"111"))
        shaped = replace(base,media=media,outcomes=retained,host_post_click=marker(text))
        self.assertEqual(verify_evidence(BrowserRequest(media),shaped).language,"en")

        for conflict in ("Fiction Saga: The Voyage (2018) [WEB-DL] 1080p",
                         "Different Movie (2017) [WEB-DL] 1080p"):
            with self.subTest(conflict=conflict):
                self.assertIsNone(filter_gate(trace(text+"\n"+conflict),
                                             base.artifacts)["host_post_click_probe"])
                self.assertFalse(filter_gate(retained,base.artifacts,
                                            post_click=marker(text+"\n"+conflict))["accepted"])

        for partial in ("Fiction Saga: The Voyage\n(2017)\n1080p",
                        "Fiction Saga: The Voyage (2017) future notes only",
                        "Fiction Saga: The Voyage (2017) unrelated notes mentioning 1080i",
                        "Unrelated notes before a title\n(2017) 1080p"):
            with self.subTest(partial=partial):
                # The URL-less row still contains the desired release and
                # cannot make split tokens or note text a local release.
                self.assertIsNone(filter_gate(trace(partial),base.artifacts)["host_post_click_probe"])
                self.assertFalse(filter_gate(retained,base.artifacts,post_click=marker(partial))["accepted"])

        alien = "Different Movie (2017) [WEB-DL] 1080p"
        wrong = replace(shaped,outcomes=trace(alien),host_post_click=marker(alien))
        with self.assertRaisesRegex(AgyEnglishUnavailable,"AGY_EN_MEDIA_RELEASE_MISMATCH"):
            verify_evidence(BrowserRequest(media),wrong)

    def test_host_post_click_treats_coherent_located_rows_as_hints_only(self):
        from agy_v13_browser_evidence import HostPostClickDetail, filter_gate, verify_evidence
        from test_agy_v13_browser_evidence import LIST, URL, out

        media = replace(MEDIA,filename="Fiction.Saga.The.Voyage.2017.1080p.WEB-DL.x264-GRP.mkv")
        base = replace(compact_croatian_proof(),media=media)
        page = URL + "/en/subtitles/111/fiction-example"
        href = URL + "/en/subtitleserve/sub/111"
        release = "Fiction Saga: The Voyage (2017) [Stereo & extras] 1080i · 01:50:00"
        # Retained structural case: valid search URL and one chosen row,
        # generic ordinary detail has identity only, same tab and exact click.
        generic = {"url":page,"candidate_id":"111","title":"OpenSubtitles Viewer",
                   "btnVisible":True,"fieldsetText":release+"\n"+release,"downloadHref":href,
                   "downloaderChecked":None,"candidate_languages":[],"document_locale":"en"}
        click = {"clicked":True,"id":"111","pageUrl":page,"href":href,"downloaderChecked":False}
        search = URL+"/en/search/sublanguageid-all/fiction"
        row = {"href":page,"lang":"en","code":"eng","release":
               "Fiction.Saga.The.Voyage.2017.1080p.WEB-DL.x264-GRP.srt"}

        def trace(*rows, url=search, detail=generic):
            listing = {"heading":"Example Results English","rows":list(rows)}
            if url is not None:
                listing["url"] = url
            return (out(19,listing),out(25,detail)|{"host_page_id":7},
                    out(28,click)|{"host_page_id":7})

        def host(*languages):
            return HostPostClickDetail(28,7,1760000000000,
                                       generic|{"candidate_languages":list(languages)})

        probe = (28,7,page,href,"111")
        for rows, route in (((row,),search),
                            ((row|{"release":""},),search),
                            ((row|{"lang":"","code":""},),LIST),
                            ((row,),None), ((),search)):
            with self.subTest(rows=rows,route=route):
                events = trace(*rows,url=route)
                before = filter_gate(events,base.artifacts)
                self.assertEqual(before["host_post_click_probe"],probe)
                self.assertFalse(before["accepted"])  # Not a reclassified old artifact.
                self.assertFalse(filter_gate(events,base.artifacts,post_click=host())["accepted"])
                freshest = replace(base,outcomes=events,host_post_click=host("English"))
                self.assertEqual(verify_evidence(BrowserRequest(media),freshest).language,"en")

        # Same recognized language, conflicting/ambiguous/titleless-year release hints.
        for bad in (
            (row|{"release":"Different.Movie.2017.1080p"},),
            (row|{"release":"Fiction.Saga.The.Voyage.2018.1080p"},),
            (row|{"release":"Fiction Saga The Voyage"},),
            (row|{"rel":"Fiction.Saga.The.Voyage.2017.720p.WEBRip"},),
            (row|{"code":"bg"},),
        ):
            with self.subTest(bad=bad):
                gate = filter_gate(trace(*bad),base.artifacts,post_click=host("English"))
                self.assertFalse(gate["accepted"])
                self.assertIsNone(gate["host_post_click_probe"])

        # A single coherent row-language hint never overrides an independently
        # observed contrary candidate. A specific host language may refine a
        # compatible generic hint; a row cannot invent host specificity.
        def language_gate(hint, actual):
            return filter_gate(trace(row|{"lang":hint,"code":hint}),base.artifacts,
                               post_click=host(actual))
        self.assertFalse(language_gate("bg","English")["accepted"])
        self.assertFalse(language_gate("zh-CN","zh-Hant")["accepted"])
        self.assertEqual(language_gate("Chinese","zh-CN")["chosen_language"],"zh-Hans")
        self.assertEqual(language_gate("zh-CN","Chinese")["chosen_language"],"zh")
        legacy = proof()
        accepted = filter_gate(legacy.outcomes,legacy.artifacts)
        self.assertTrue(accepted["accepted"])
        self.assertIsNone(accepted["host_post_click_probe"])

    def test_exact_located_row_supplies_missing_release_but_never_candidate_language(self):
        from agy_v13_browser_evidence import HostPostClickDetail, filter_gate, verify_evidence
        from test_agy_v13_browser_evidence import URL, out

        media = replace(MEDIA,filename="Fiction.Saga.The.Voyage.2017.1080p.WEB-DL.x264-GRP.mkv")
        base = replace(compact_croatian_proof(),media=media)
        page = URL+"/en/subtitles/111/fiction-example-en"
        href = URL+"/en/subtitleserve/sub/111"
        detailed = "Fiction Saga: The Voyage (2017) [Stereo & extras] 1080i · 01:50:00"
        contradictory = "Different Movie (2017) 1080p 01:50:00"
        generic = {"url":page,"candidate_id":"111","title":"OpenSubtitles Viewer",
                   "btnVisible":True,"fieldsetText":"Visible download","downloadHref":href,
                   "downloaderChecked":None,"candidate_languages":[],"document_locale":"en"}
        clicked = {"clicked":True,"id":"111","pageUrl":page,"href":href,"downloaderChecked":False}
        row = {"href":page,"lang":"en","code":"en","release":
               "Fiction.Saga.The.Voyage.2017.1080p.WEB-DL.x264-GRP.srt"}

        def trace(row=row, *, route=True, pinned=True, pre=generic):
            doc = {"rows":[row]}
            if route:
                doc["url"] = URL+"/en/search/sublanguageid-all/fiction"
            hint = out(19,doc)
            if pinned:
                hint["host_page_id"] = 7
            return (hint,out(25,pre)|{"host_page_id":7},out(28,clicked)|{"host_page_id":7})

        def host(text=None, langs=("English",)):
            detail = generic|{"candidate_languages":list(langs)}
            if text is not None:
                detail["fieldsetText"] = text
            return HostPostClickDetail(28,7,1760000000000,detail)

        # Real retained-shaped case: neither generic nor post fieldset needs
        # to duplicate the already qualified, exact row release identity.
        events = trace()
        probe = filter_gate(events,base.artifacts)
        self.assertEqual(probe["host_post_click_probe"],(28,7,page,href,"111"))
        self.assertFalse(probe["accepted"])
        for corroboration in (host(),host(detailed)):
            verified = replace(base,outcomes=events,host_post_click=corroboration)
            self.assertEqual(verify_evidence(BrowserRequest(media),verified).language,"en")
        for corroboration in (host(langs=()),host(contradictory),host(detailed+"\n"+contradictory)):
            self.assertFalse(filter_gate(events,base.artifacts,post_click=corroboration)["accepted"])

        for wrong in (trace(route=False),trace(pinned=False),
                      trace(row|{"href":page+"?other"}),
                      trace(pre=generic|{"fieldsetText":contradictory}),
                      trace(pre=generic|{"fieldsetText":detailed+"\n"+contradictory})):
            gate = filter_gate(wrong,base.artifacts,post_click=host())
            self.assertFalse(gate["accepted"])
            self.assertIsNone(gate["host_post_click_probe"])

        mismatch = replace(base,outcomes=trace(row|{"release":"Different.Movie.2017.1080p.srt"}),
                           host_post_click=host())
        with self.assertRaisesRegex(AgyEnglishUnavailable,"AGY_EN_MEDIA_RELEASE_MISMATCH"):
            verify_evidence(BrowserRequest(media),mismatch)

    def test_host_fixed_read_refuses_other_target_page_or_late_raw_tool(self):
        import agy_v13_native_producer as native
        from test_agy_v13_browser_evidence import URL

        page = URL+"/en/subtitles/111/example-en"
        href = URL+"/en/subtitleserve/sub/111"
        target = "A"*32
        session = ("ws://127.0.0.1:9555/devtools/browser/"+"a"*32,target,
                   "ws://127.0.0.1:9555/devtools/page/"+target,page)
        baseline = {"browser":native._digest(repr(session[:2]).encode())}
        probe = (0,7,page,href,"111")
        terminal = '{}\n{"event":"result","result":{"status":"SUCCESS"}}'
        detail = {"title":"Phụ đề – Ελληνικά"}
        raw = json.dumps({"detail":detail,"document_epoch_ms":1760000000000},ensure_ascii=False)
        returned = SimpleNamespace(returncode=0,stdout=raw.encode("utf-8"))
        with mock.patch.object(native,"_browser_snapshot",side_effect=[session,session]), \
             mock.patch.object(native.subprocess,"run",return_value=returned) as execute:
            got = native._host_post_click_detail("pwsh",baseline,probe,terminal)
            self.assertEqual((got.click_event,got.page_id),(0,7))
            self.assertEqual(got.detail,detail)
            execute.assert_called_once()
            command = execute.call_args.args[0][-1]
            self.assertNotIn("Page.navigate",command)
            self.assertNotIn("Input.dispatch",command)
            self.assertEqual(command.count("'Runtime.evaluate'"),1)
            self.assertIn("'Page.createIsolatedWorld'",command)
            self.assertIn("contextId=$context",command)
            self.assertNotIn("grantUniveralAccess",command)
            self.assertEqual(execute.call_args.kwargs["timeout"],5)

        for dirty in (b"System.Threading.Tasks.VoidTaskResult\n"+returned.stdout,
                      raw.encode("utf-16")):
            with self.subTest(dirty=dirty[:8]), \
                 mock.patch.object(native,"_browser_snapshot",side_effect=[session,session]), \
                 mock.patch.object(native.subprocess,"run",
                                   return_value=SimpleNamespace(returncode=0,stdout=dirty)):
                self.assertIsNone(native._host_post_click_detail("pwsh",baseline,probe,terminal))

        for snapshots, text, calls in (
            ([session[:3]+(page+"-other",)],terminal,0),
            ([session[:2]+("ws://example.test/devtools/page/"+target,page)],terminal,0),
            ([session[:1]+("B"*32,)+session[2:]],terminal,0),
            ([session,session[:3]+(page+"-changed",)],terminal,1),
            ([],terminal+'\n{"step_update":{"tool_name":"call_mcp_tool"}}',0),
            ([],terminal+'\n{"step_update":{"tool_name":"other_tool"}}',0),
            ([],terminal+'\nmalformed-late-envelope',0),
            ([],terminal.replace("SUCCESS","ERROR"),0),
            ([],terminal+'\n{"event":"result","result":{"status":"SUCCESS"}}',0),
        ):
            with self.subTest(text=text,snapshots=snapshots), \
                 mock.patch.object(native,"_browser_snapshot",side_effect=snapshots), \
                 mock.patch.object(native.subprocess,"run",return_value=returned) as execute:
                self.assertIsNone(native._host_post_click_detail("pwsh",baseline,probe,text))
                self.assertEqual(execute.call_count,calls)

    def test_navigation_access_denial_in_tool_error_is_not_recoverable_failure(self):
        import agy_v13_native_producer as native
        def event(tool, output, error=None):
            return {"step_update":{"tool_name":"call_mcp_tool","tool_info":{
                "parameters":{"ServerName":"ttv-browser","ToolName":tool},
                "output":output,"error":error}}}
        stream="\n".join(json.dumps(row) for row in (
            event("list_pages","0: https://www.opensubtitles.org/"),
            event("navigate_page","","Access denied")))
        with self.assertRaisesRegex(AgyEnglishUnavailable,"ACCESS_BLOCKED"):
            native._observed_outcomes(stream,"www.opensubtitles.org")

    def test_navigation_error_is_distinct_and_not_no_source(self):
        import agy_v13_native_producer as native
        with TemporaryDirectory() as temp, ExitStack() as stack:
            root=Path(temp)
            profile, dest=root/"profile", root/"downloads"
            profile.mkdir()
            dest.mkdir()
            def patch(name, **kwargs):
                return stack.enter_context(mock.patch.object(native,name,**kwargs))
            def fake_run(args, **kwargs):
                def event(tool, output, error=None):
                    return {"step_update":{"tool_name":"call_mcp_tool","tool_info":{
                        "parameters":{"ServerName":"ttv-browser","ToolName":tool},
                        "output":output,"error":error}}}
                rows=[event("list_pages","0: https://www.opensubtitles.org/"),
                      event("navigate_page","","Failed target")]
                rows.append({"event":"result","result":{"status":"SUCCESS",
                    "response":'{"status":"NAVIGATION_FAILED"}'}})
                kwargs["stdout"].write("\n".join(json.dumps(row) for row in rows).encode())
                return SimpleNamespace(returncode=0)
            fake_os=mock.Mock(wraps=os)
            fake_os.name="nt"
            fake_os.environ={}
            patch("os",new=fake_os)
            patch("preflight_antigravity",return_value="agy")
            patch("_validated_antigravity_alias",return_value="gemini")
            patch("_verify_browser",return_value="www.opensubtitles.org")
            patch("_session_settings",return_value=root/"session-settings.json")
            patch("_download_destination",return_value=dest)
            patch("_download_observation",return_value=None)
            patch("_fresh_downloads",return_value=[])
            patch("run_observed_cli",side_effect=fake_run)
            stack.enter_context(mock.patch.object(native.shutil,"which",return_value="pwsh"))
            stack.enter_context(mock.patch.object(native.time,"sleep"))
            producer=NativeBrowserProducer(profile=profile,probe=lambda _: (7200,24))
            with self.assertRaisesRegex(AgyEnglishUnavailable,"NAVIGATION_FAILED"):
                producer(BrowserRequest(MEDIA),root)
            job=_job(root,MEDIA)
            self.assertEqual(native._json(job/"terminal.json")["reason"],"AGY_EN_NATIVE_NAVIGATION_FAILED")
            self.assertEqual(native._json(job/"terminal.json")["status"],"RESULT_UNKNOWN_REVIEW_REQUIRED")
            self.assertTrue((job.parent/"browser.pending").exists())
            self.assertFalse((job/"no-source-observation.json").exists())

    def test_tool_permission_denial_retains_claim_and_reports_safe_reason(self):
        import agy_v13_native_producer as native
        with TemporaryDirectory() as temp, ExitStack() as stack:
            root=Path(temp)
            profile, dest=root/"profile", root/"downloads"
            profile.mkdir()
            dest.mkdir()
            def patch(name, **kwargs):
                return stack.enter_context(mock.patch.object(native,name,**kwargs))
            def fake_run(args, **kwargs):
                def event(tool, output, error=None):
                    return {"step_update":{"tool_name":"call_mcp_tool","tool_info":{
                        "parameters":{"ServerName":"ttv-browser","ToolName":tool},
                        "output":output,"error":error}}}
                rows=[event("list_pages","0: https://www.opensubtitles.org/"),
                      event("navigate_page","","Permission check failed / User denied permission")]
                rows.append({"event":"result","result":{"status":"SUCCESS",
                    "response":'{"status":"NAVIGATION_FAILED"}'}})
                kwargs["stdout"].write("\n".join(json.dumps(row) for row in rows).encode())
                return SimpleNamespace(returncode=0)
            fake_os=mock.Mock(wraps=os)
            fake_os.name="nt"
            fake_os.environ={}
            patch("os",new=fake_os)
            patch("preflight_antigravity",return_value="agy")
            patch("_validated_antigravity_alias",return_value="gemini")
            patch("_verify_browser",return_value="www.opensubtitles.org")
            patch("_session_settings",return_value=root/"session-settings.json")
            patch("_download_destination",return_value=dest)
            patch("_download_observation",return_value=None)
            downloads = patch("_fresh_downloads",side_effect=AssertionError("no download observation after permission denial"))
            cli = patch("run_observed_cli",side_effect=fake_run)
            stack.enter_context(mock.patch.object(native.shutil,"which",return_value="pwsh"))
            stack.enter_context(mock.patch.object(native.time,"sleep"))
            producer=NativeBrowserProducer(profile=profile,probe=lambda _: (7200,24))
            with self.assertRaisesRegex(AgyEnglishUnavailable,"TOOL_PERMISSION_ACCESS_BLOCKED") as caught:
                producer(BrowserRequest(MEDIA),root)
            job=_job(root,MEDIA)
            self.assertEqual(native._json(job/"terminal.json")["reason"],"AGY_EN_NATIVE_TOOL_PERMISSION_ACCESS_BLOCKED")
            self.assertEqual(native._json(job/"terminal.json")["status"],"RESULT_UNKNOWN_REVIEW_REQUIRED")
            self.assertTrue((job.parent/"browser.pending").exists())
            self.assertFalse((job/"no-source-observation.json").exists())
            self.assertIsNone(native._completed_search_failure(job))
            from owner_session_bridge import _safe_block_reason
            self.assertEqual(_safe_block_reason(caught.exception),
                             "AGY_EN_NATIVE_TOOL_PERMISSION_ACCESS_BLOCKED")
            downloads.assert_not_called()
            with self.assertRaisesRegex(AgyEnglishUnavailable,"PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                producer(BrowserRequest(MEDIA),root)
            with self.assertRaisesRegex(AgyEnglishUnavailable,"BROWSER_BUSY_OR_UNKNOWN"):
                producer(BrowserRequest(replace(MEDIA,file_index=3)),root)
            cli.assert_called_once()

    def test_closed_failed_search_releases_only_browser_for_other_media(self):
        import agy_v13_native_producer as native
        import time
        for absent in (False, True):
            with self.subTest(absent=absent), TemporaryDirectory() as temp:
                root = Path(temp)
                job = _job(root, MEDIA)
                job.mkdir(parents=True)
                pending = job.parent / "browser.pending"
                pending.write_text(job.name)
                terminal = {"status": "RESULT_UNKNOWN_REVIEW_REQUIRED",
                            "reason": "AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED"}
                _write(job/"terminal.json", terminal)
                _write(job/"provider.started.json", {"started": time.time()-5})
                _write(job/"cli-timing.json", {"schema":"TTV-CLI-PHASE-TIMING-V1","cli_ms":5})
                dest = root/"downloads"
                dest.mkdir()
                execute = mock.Mock(side_effect=lambda req, run, *args: replace(proof(), media=req.media))
                with mock.patch.object(native, "run_windows", execute), \
                     mock.patch.object(native, "_download_destination", return_value=dest), \
                     mock.patch.object(native, "_closed_subtitle_browser", return_value=absent), \
                     mock.patch.object(native, "close_completed_browser"):
                    producer = NativeBrowserProducer(profile=root,
                        probe=lambda _: (7200,24), execute=execute)
                    with self.assertRaisesRegex(AgyEnglishUnavailable, "PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                        producer(BrowserRequest(MEDIA),root)
                    b = replace(MEDIA,file_index=3)
                    # Stub artifact verification to focus on custody of the two jobs.
                    with mock.patch.object(native, "verify_evidence", return_value=SimpleNamespace(
                            sha256="a"*64, cues=1, language="en")):
                        if absent:
                            with mock.patch.object(native, "_receipt", return_value={"test":True}):
                                producer(BrowserRequest(b),root)
                            execute.assert_called_once()
                            self.assertFalse(pending.exists())
                        else:
                            with self.assertRaisesRegex(AgyEnglishUnavailable,"BROWSER_BUSY_OR_UNKNOWN"):
                                producer(BrowserRequest(b),root)
                            execute.assert_not_called()
                            self.assertTrue(pending.exists())
                    self.assertEqual(native._json(job/"terminal.json"),terminal)
                    with self.assertRaisesRegex(AgyEnglishUnavailable,"PRIOR_ATTEMPT_REVIEW_REQUIRED"):
                        producer(BrowserRequest(MEDIA),root)

    def test_closed_search_requires_completed_receipt_and_no_partials(self):
        import agy_v13_native_producer as native
        import time
        with TemporaryDirectory() as temp:
            root=Path(temp)
            job=_job(root,MEDIA)
            job.mkdir(parents=True)
            dest=root/"downloads"
            dest.mkdir()
            _write(job/"provider.started.json",{"started":time.time()-5})
            _write(job/"terminal.json",{"status":"RESULT_UNKNOWN_REVIEW_REQUIRED",
                                        "reason":"AGY_EN_NATIVE_NAVIGATION_FAILED"})
            with mock.patch.object(native,"_download_destination",return_value=dest), \
                 mock.patch.object(native,"_closed_subtitle_browser",return_value=True):
                self.assertFalse(native._closed_failed_search(root,job))
                _write(job/"cli-timing.json",{"schema":"TTV-CLI-PHASE-TIMING-V1","cli_ms":1})
                self.assertTrue(native._closed_failed_search(root,job))
                partial=dest/"new.crdownload"
                partial.write_bytes(b"x")
                self.assertFalse(native._closed_failed_search(root,job))
                partial.unlink()
                _write(job/"terminal.json",{"status":"RESULT_UNKNOWN_REVIEW_REQUIRED",
                                            "reason":"AGY_EN_NATIVE_ACCESS_BLOCKED"})
                self.assertFalse(native._closed_failed_search(root,job))

    def test_reset_reconciles_only_exact_idle_browser_claim(self):
        import agy_v13_native_producer as native
        with TemporaryDirectory() as temp:
            root = Path(temp)
            job = _job(root, MEDIA)
            job.mkdir(parents=True)
            pending = job.parent / "browser.pending"
            pending.write_text(job.name)
            evidence = job / "terminal.json"
            evidence.write_text("{}")
            execute = mock.Mock()
            with mock.patch.object(native, "run_windows", execute), \
                 mock.patch.object(native, "_completed_download_failure_idle", return_value=False) as idle:
                producer = NativeBrowserProducer(profile=root, probe=execute, execute=execute)
                self.assertFalse(producer.reconcile_reset_pending(job))
                self.assertEqual(pending.read_text(), job.name)
                idle.return_value = True
                with producer._browser_lock:
                    self.assertFalse(producer.reconcile_reset_pending(job))
                pending.write_text("f"*64)
                self.assertFalse(producer.reconcile_reset_pending(job))
                self.assertEqual(pending.read_text(), "f"*64)
                pending.write_text(job.name)
                self.assertTrue(producer.reconcile_reset_pending(job))
                self.assertFalse(pending.exists())
                self.assertTrue(evidence.is_file())
                execute.assert_not_called()

    def test_explicit_reset_unknown_terminal_requires_idle_not_access_denial(self):
        import agy_v13_native_producer as native
        import owner_session_bridge as bridge
        import sqlite3
        from contextlib import closing
        import time
        with TemporaryDirectory() as temp:
            root = Path(temp)
            job = _job(root, MEDIA)
            job.mkdir(parents=True)
            pending = job.parent / "browser.pending"
            pending.write_text(job.name)
            _write(job / "terminal.json", {"status": "RESULT_UNKNOWN_REVIEW_REQUIRED",
                                          "reason": "AGY_EN_NATIVE_CLI_RESULT_UNKNOWN"})
            _write(job / "provider.started.json", {"started": time.time()-10})
            (root / "Default").mkdir()
            dest = root / "downloads"
            dest.mkdir()
            with closing(sqlite3.connect(root / "Default/History")) as db, db:
                db.execute("create table downloads(start_time integer,state integer)")
                db.execute("insert into downloads values (?,?)",
                           (int((time.time()+11644473600)*1000000), 0))
            execute = mock.Mock()
            with mock.patch.object(native, "run_windows", execute), \
                 mock.patch.object(native, "_download_destination", return_value=dest), \
                 mock.patch.object(bridge, "reset_external_idle", return_value=True) as idle:
                producer = NativeBrowserProducer(profile=root, probe=execute, execute=execute)
                self.assertFalse(producer.reconcile_reset_pending(job))
                with closing(sqlite3.connect(root / "Default/History")) as db, db:
                    db.execute("update downloads set state=2")
                idle.return_value = False
                self.assertFalse(producer.reconcile_reset_pending(job))
                idle.return_value = True
                _write(job / "terminal.json", {"status":"RESULT_UNKNOWN_REVIEW_REQUIRED",
                                               "reason":"AGY_EN_NATIVE_ACCESS_BLOCKED"})
                self.assertFalse(producer.reconcile_reset_pending(job))
                _write(job / "terminal.json", {"status":"RESULT_UNKNOWN_REVIEW_REQUIRED",
                                               "reason":"AGY_EN_NATIVE_CLI_RESULT_UNKNOWN"})
                self.assertTrue(producer.reconcile_reset_pending(job))
                self.assertFalse(pending.exists())
                self.assertTrue((job / "terminal.json").is_file())
                execute.assert_not_called()

    def test_completed_download_failure_offline_ignores_unrelated_downloads(self):
        import agy_v13_native_producer as native
        import time
        with TemporaryDirectory() as temp:
            root = Path(temp)
            job = _job(root, MEDIA)
            job.mkdir(parents=True)
            dest = root / "downloads"
            dest.mkdir()
            history = root / "Default"
            history.mkdir()
            now = int((time.time()+11644473600)*1000000)
            with closing(sqlite3.connect(history / "History")) as con:
                con.execute("create table downloads (id integer, start_time integer, state integer)")
                con.execute("create table downloads_url_chains (id integer, chain_index integer, url text)")
                con.executemany("insert into downloads values (?, ?, 1)", [(1, now), (2, now)])
                con.executemany("insert into downloads_url_chains values (?, 0, ?)",
                                [(1, "https://example.org/a.zip"), (2, "https://example.org/b.srt")])
                con.commit()
            for i in range(8):
                (dest / f"unrelated-{i}.srt").write_text("unrelated")
            _write(job / "terminal.json", {"status": "RESULT_UNKNOWN_REVIEW_REQUIRED",
                "reason": "AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED"})
            _write(job / "provider.started.json", {"started": time.time() - 30})
            with mock.patch.object(native, "_download_destination", side_effect=AssertionError("no directory gate")), \
                 mock.patch.object(native, "_download_observation", side_effect=AssertionError("no live CDP gate")):
                self.assertFalse(native._completed_download_failure_idle(root, job))
                _write(job / "cli-timing.json", {"schema": "TTV-CLI-PHASE-TIMING-V1", "cli_ms": 5})
                self.assertTrue(native._completed_download_failure_idle(root, job))
                with closing(sqlite3.connect(history / "History")) as con:
                    con.execute("insert into downloads values (3, ?, 0)", (now,))
                    con.commit()
                    self.assertFalse(native._completed_download_failure_idle(root, job))
                    con.execute("update downloads set state=1 where id=3")
                    con.execute("insert into downloads_url_chains values (3, 0, 'https://www.opensubtitles.org/en/subtitles/123')")
                    con.commit()
                    self.assertFalse(native._completed_download_failure_idle(root, job))
                    con.execute("update downloads set state=2 where id=3")
                    con.commit()
                self.assertTrue(native._completed_download_failure_idle(root, job))
                (job / "download.bin").write_bytes(b"retained")
                self.assertFalse(native._completed_download_failure_idle(root, job))

    def test_unknown_effect_blocks_same_and_other_media(self):
        calls = []
        def execute(*args):
            calls.append(args)
            raise TimeoutError()
        with TemporaryDirectory() as temp:
            root = Path(temp)
            producer = NativeBrowserProducer(profile=root, probe=lambda _: (7200, 24), execute=execute)
            for media in (MEDIA, MEDIA, replace(MEDIA, file_index=3)):
                with self.assertRaises(AgyEnglishUnavailable):
                    producer(BrowserRequest(media), root)
            self.assertEqual(len(calls), 1)


if __name__ == "__main__":
    unittest.main()
