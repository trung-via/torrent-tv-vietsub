"""Offline-only acceptance for automatic, resumable LEAN120 EN -> VI -> P4.

All source lines and model responses are synthetic; NEVER contact Gemini,
OpenSubtitles, the TV, a LAN socket or a real user file during CI.
"""
from __future__ import annotations

from contextlib import nullcontext
from dataclasses import replace
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import subprocess
from threading import Barrier, Event, Lock

from automatic_lean120_worker import AutomaticLean120Worker
from assumed_source_handoff import AssumedEnglishSubtitle
from cue_pipeline import parse_cues
from lan_revision_feed import SessionRevisionFeed
from lean120_api import ModelProfile
from translator_gateway import _QuotaProcessContext

MEDIA = "media." + "a" * 64
OTHER = "media." + "b" * 64
PROFILE = ModelProfile("antigravity", "gemini-4-hydrogen-high", "high")


def source_srt(n: int) -> bytes:
    lines = []
    for i in range(1, n + 1):
        sec = i - 1
        hours, rem = divmod(sec, 3600)
        mins, seconds = divmod(rem, 60)
        a = f"{hours:02d}:{mins:02d}:{seconds:02d}"
        lines.append(
            f"{i}\n{a},000 --> {a},900\nSynthetic English cue {i}\n"
        )
    return ("\n".join(lines) + "\n").encode("utf-8")


def handoff(n: int = 242, media: str = MEDIA) -> AssumedEnglishSubtitle:
    return AssumedEnglishSubtitle.from_supplied(
        media_key=media, fmt="srt", source_bytes=source_srt(n)
    )


def fake_response(ids) -> dict:
    return {
        "candidates": [{
            "finishReason": "STOP",
            "content": {"parts": [{
                "text": json.dumps({"translations": [
                    {"id": i, "vi": f"Phụ đề kiểm thử {i}"} for i in ids
                ]}, ensure_ascii=False)
            }]}
        }]
    }


class FakeAntigravity:
    def __init__(self):
        self.calls = []
        self.fail_on = None

    def __call__(self, cmd, **kwargs):
        assert "--sandbox" in cmd
        assert "GEMINI_API_KEY" not in kwargs["env"]
        prompt = json.loads(kwargs["input"].strip())["message"]["content"]
        ids = [x["id"] for x in json.loads(prompt.split("\n", 1)[1])["target"]]
        self.calls.append(tuple(ids))
        if self.fail_on == len(self.calls):
            raise ValueError("AGY_PROCESS_FAILED_RESULT_UNKNOWN")
        event = {"event": "result", "result": {"status": "SUCCESS",
            "structured_output": {"translations": [
                {"id": i, "vi": f"Phụ đề kiểm thử {i}"} for i in ids]}}}
        return subprocess.CompletedProcess(cmd, 0, json.dumps(event), "")


class AutoLean120WorkerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "private-state"
        self.provider = FakeAntigravity()

    def test_ah06_trace_counts_real_attempts_not_checkpoint_restore(self):
        observations = []
        def trace(stage, **data):
            observations.append((stage, data))
        worker = AutomaticLean120Worker(state_root=self.root, profile=PROFILE,
            glossary={}, runner=self.provider, provider_trace=trace)
        source = AssumedEnglishSubtitle.from_supplied(
            media_key=MEDIA, fmt="srt", source_bytes=source_srt(8))
        first = worker.run(source)
        self.assertEqual([s for s, _ in observations],
                         ["P2_AGY_WINDOW_START", "P2_AGY_WINDOW_END"])
        self.assertEqual(observations[0][1]["cues"], 8)
        self.assertEqual(observations[0][1]["job"], worker.job_fingerprint(source))
        self.assertEqual(observations[1][1]["outcome"], "RESULT_RETURNED")
        self.assertGreaterEqual(observations[1][1]["elapsed_ms"], 0)
        self.assertEqual(worker.run(source), first)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertEqual(len(observations), 2)
        # Diagnostic failure is not a provider or checkpoint failure.
        def broken(*args, **kwargs):
            raise RuntimeError("trace unavailable")
        other = AssumedEnglishSubtitle.from_supplied(
            media_key=OTHER, fmt="srt", source_bytes=source_srt(8))
        worker.provider_trace = broken
        self.assertTrue(worker.run(other).complete)
        self.assertEqual(len(self.provider.calls), 2)
        self.assertTrue(worker.run(other).complete)
        self.assertEqual(len(self.provider.calls), 2)

    def worker(self, **kwargs):
        return AutomaticLean120Worker(
            state_root=kwargs.pop("state_root", self.root),
            profile=kwargs.pop("profile", PROFILE),
            glossary=kwargs.pop("glossary", {"Fictional": "Hư cấu"}),
            runner=kwargs.pop("runner", self.provider),
            first_window_cues=kwargs.pop("first_window_cues", None),
            parallel_batches=kwargs.pop("parallel_batches", 1),
            preserve_hydrogen_jobs=kwargs.pop("preserve_hydrogen_jobs", False),
            quota_route_enabled=kwargs.pop("quota_route_enabled", False),
        )

    def folders(self):
        return list(self.root.iterdir())

    def write_execution_route(self, worker, source, **changes):
        job = worker.job_fingerprint(source)
        folder = self.root / job
        folder.mkdir(parents=True, exist_ok=True)
        row = {"schema": "TTV-P2-LEAN120-EXECUTION-ROUTE-V1", "job": job,
               "provider": "antigravity", "model": "claude-sonnet-5-5-medium",
               "thinking_level": "medium"}
        row.update(changes)
        route = folder / "execution-route.json"
        raw = json.dumps(row, sort_keys=True, separators=(",", ":")).encode()
        anchor = {"schema": "TTV-P2-LEAN120-EXECUTION-ANCHOR-V1", "job": job,
                  "route_sha256": hashlib.sha256(raw).hexdigest()}
        (folder / "execution-route-anchor.json").write_bytes(
            json.dumps(anchor, sort_keys=True, separators=(",", ":")).encode())
        route.write_bytes(raw)
        return folder, route

    def test_alternate_route_keeps_prefix_but_never_admits_new_provider_work(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        for parallel in (1, 3):
            with self.subTest(parallel=parallel):
                worker = self.worker(profile=profile, parallel_batches=parallel)
                source = handoff(media=MEDIA if parallel == 1 else OTHER)
                partial = worker.run(source, max_new_windows=1)
                original_job = worker.job_fingerprint(source)
                folder, route = self.write_execution_route(worker, source)
                original = {p.name: p.read_bytes() for p in folder.iterdir()}
                calls = len(self.provider.calls)
                cached = []
                self.assertEqual(worker.job_fingerprint(source), original_job)
                self.assertEqual(worker.run(source, max_new_windows=1), partial)
                with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNSUPPORTED"):
                    worker.run(source, on_revision=cached.append)
                self.assertEqual(cached, [partial])
                self.assertEqual(len(self.provider.calls), calls)
                self.assertEqual({p.name: p.read_bytes() for p in folder.iterdir()}, original)

    def test_completed_checkpoints_restore_without_route_or_provider_read(self):
        worker = self.worker()
        source = handoff(n=4)
        original = worker.run(source)
        folder, route = self.write_execution_route(worker, source)
        route.write_bytes(b'{"unreadable":')
        self.assertEqual(worker.run(source), original)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertEqual(route.read_bytes(), b'{"unreadable":')

    def test_invalid_route_stops_before_first_marker(self):
        worker = self.worker()
        source = handoff()
        folder, route = self.write_execution_route(worker, source, job="f"*64)
        with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNVERIFIED"):
            worker.run(source)
        self.assertEqual({p.name for p in folder.iterdir()},
                         {route.name, "execution-route-anchor.json"})
        self.assertEqual(self.provider.calls, [])

    def test_route_proof_rejects_malformed_oversized_symlink_and_unknown_model(self):
        scenarios = (("malformed", b'{"incomplete":', "UNVERIFIED"),
                     ("oversized", b" " * 1025, "UNVERIFIED"),
                     ("symlink", None, "UNVERIFIED"),
                     ("unknown", None, "UNSUPPORTED"))
        for index, (name, data, reason) in enumerate(scenarios, start=1):
            with self.subTest(name=name):
                worker = self.worker(runner=None)
                source = handoff(n=index)
                folder, route = self.write_execution_route(worker, source,
                    model="unknown-model")
                if data is not None:
                    route.write_bytes(data)
                is_symlink = Path.is_symlink
                with patch.object(Path, "is_symlink", lambda path: (
                        (name == "symlink" and path == route) or is_symlink(path))), \
                        patch("automatic_lean120_worker.preflight_provider") as preflight:
                    with self.assertRaisesRegex(ValueError, f"EXECUTION_ROUTE_{reason}"):
                        worker.run(source)
                preflight.assert_not_called()
                self.assertEqual({p.name for p in folder.iterdir()},
                         {route.name, "execution-route-anchor.json"})

    def test_distinct_sonnet_route_holds_before_live_provider_preflight(self):
        worker = self.worker(runner=None, profile=ModelProfile(
            "antigravity", "gemini-4-neon-low", "low"))
        source = handoff(n=4)
        folder, route = self.write_execution_route(worker, source)
        with patch("automatic_lean120_worker.preflight_provider") as preflight, \
                patch("automatic_lean120_worker.translate_window") as provider:
            with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNSUPPORTED"):
                worker.run(source)
        preflight.assert_not_called()
        provider.assert_not_called()
        self.assertEqual({p.name for p in folder.iterdir()},
                         {route.name, "execution-route-anchor.json"})

    def test_route_never_replays_uncertain_batch_without_result(self):
        worker = self.worker()
        source = handoff(n=4)
        self.provider.fail_on = 1
        with self.assertRaisesRegex(ValueError, "RESULT_UNKNOWN"):
            worker.run(source)
        folder, _ = self.write_execution_route(worker, source)
        before = {p.name: p.read_bytes() for p in folder.iterdir()}
        with self.assertRaisesRegex(ValueError, "UNCERTAIN_BATCH_MANUAL_RECONCILE"):
            worker.run(source)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertIn("batch-0001.inflight", before)
        self.assertEqual({p.name: p.read_bytes() for p in folder.iterdir()}, before)

    def test_restart_detects_single_route_record_loss_or_valid_replacement(self):
        neon = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        for index, operation in enumerate(("delete-route", "replace-route", "delete-anchor")):
            with self.subTest(operation=operation):
                worker = self.worker(profile=neon)
                source = handoff(n=241 + index)
                first = worker.run(source, max_new_windows=1)
                folder, route = self.write_execution_route(worker, source)
                if operation == "delete-route":
                    route.unlink()
                elif operation == "replace-route":
                    row = json.loads(route.read_bytes())
                    row.update(model=neon.model, thinking_level=neon.thinking_level)
                    route.write_bytes(json.dumps(row, sort_keys=True, separators=(",", ":")).encode())
                else:
                    (folder / "execution-route-anchor.json").unlink()
                prior = {p.name: p.read_bytes() for p in folder.iterdir()}
                calls = len(self.provider.calls)
                restarted = self.worker(profile=neon, runner=None)
                stored = []
                with patch("automatic_lean120_worker.preflight_provider") as preflight:
                    with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNVERIFIED"):
                        restarted.run(source, on_revision=stored.append)
                preflight.assert_not_called()
                self.assertEqual(stored, [first])
                self.assertEqual(len(self.provider.calls), calls)
                self.assertEqual({p.name: p.read_bytes() for p in folder.iterdir()}, prior)

    def test_matching_route_keeps_original_job_and_provider(self):
        worker = self.worker()
        source = handoff(n=4)
        folder, _ = self.write_execution_route(worker, source, model=PROFILE.model,
                                                thinking_level=PROFILE.thinking_level)
        self.assertTrue(worker.run(source).complete)
        self.assertEqual(self.provider.calls, [(1, 2, 3, 4)])
        self.assertTrue((folder / "batch-0001.json").is_file())

    def test_fresh_quota_pins_sonnet_under_original_job_and_reuses_after_resume(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        source = handoff()
        self.root.mkdir()
        settings = self.root.parent / "isolated-settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("fake-agy.exe", settings, {}, settings.read_bytes())
        observed = []
        worker = self.worker(profile=profile, quota_route_enabled=True,
                             runner=lambda *a, **k: wrapped(*a, **k))
        digest = worker.job_fingerprint(source)
        folder = self.root / digest

        def wrapped(cmd, **kwargs):
            pin = json.loads((folder / "execution-route.json").read_bytes())
            self.assertEqual(pin["job"], digest)
            self.assertEqual(pin["model"], "claude-sonnet-5-5-medium")
            self.assertEqual(cmd[cmd.index("--model")+1], pin["model"])
            self.assertEqual(cmd[cmd.index("--settings")+1], str(settings))
            self.assertEqual(list(Path(kwargs["cwd"]).iterdir()), [])
            self.assertNotEqual(Path(kwargs["cwd"]), settings.parent)
            anchor = json.loads((folder / "execution-route-anchor.json").read_bytes())
            self.assertEqual(anchor["route_sha256"], hashlib.sha256(
                (folder / "execution-route.json").read_bytes()).hexdigest())
            observed.append(kwargs["env"])
            return self.provider(cmd, **kwargs)

        with patch("automatic_lean120_worker.quota_process_context",
                   side_effect=lambda: nullcontext(context)), \
                patch("automatic_lean120_worker.quota_choice",
                      return_value="claude-sonnet-5-5-medium") as selector:
            first = worker.run(source, max_new_windows=1)
            self.assertEqual(first.version, 1)
            self.assertTrue(worker.run(source).complete)
        selector.assert_called_once_with(context)
        self.assertEqual(worker.job_fingerprint(source), digest)
        self.assertEqual(len(self.provider.calls), 3)
        self.assertEqual(observed, [{}, {}, {}])

    def test_fresh_known_exhaustion_without_alternate_has_no_provider_effect(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        for index, (choice, error) in enumerate((
                ("PRIMARY_EXHAUSTED_ALTERNATE_UNVERIFIED", "ALTERNATE_QUOTA_UNVERIFIED"),
                ("BOTH_EXHAUSTED", "BOTH_MODEL_GROUPS_EXHAUSTED")), start=1):
            source = handoff(n=index)
            worker = self.worker(profile=profile, quota_route_enabled=True)
            with patch("automatic_lean120_worker.quota_process_context",
                       side_effect=lambda: nullcontext(object())), \
                    patch("automatic_lean120_worker.quota_choice", return_value=choice) as quota:
                with self.assertRaisesRegex(ValueError, error):
                    worker.run(source)
            quota.assert_called_once()
            self.assertEqual(list((self.root / worker.job_fingerprint(source)).iterdir()), [])
        self.assertEqual(self.provider.calls, [])

    def test_ordinary_quota_metadata_gap_keeps_default_in_no_credits_context(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        source = handoff(n=4)
        settings = self.root.parent / "isolated-settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("fake-agy.exe", settings, {}, settings.read_bytes())
        seen = []
        def call(cmd, **kwargs):
            seen.append((cmd[cmd.index("--model")+1], cmd[cmd.index("--settings")+1]))
            return self.provider(cmd, **kwargs)
        worker = self.worker(profile=profile, quota_route_enabled=True, runner=call)
        with patch("automatic_lean120_worker.quota_process_context",
                   side_effect=lambda: nullcontext(context)), \
                patch("automatic_lean120_worker.quota_choice", return_value=None):
            self.assertTrue(worker.run(source).complete)
        route = self.root / worker.job_fingerprint(source) / "execution-route.json"
        self.assertEqual(json.loads(route.read_bytes())["model"], profile.model)
        self.assertEqual(seen, [(profile.model, str(settings))])

    def test_route_removed_after_committed_first_batch_holds_before_next_marker(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        source = handoff()
        settings = self.root.parent / "isolated-settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("fake-agy.exe", settings, {}, settings.read_bytes())
        worker = self.worker(profile=profile, quota_route_enabled=True)
        folder = self.root / worker.job_fingerprint(source)
        def lose_pin(revision):
            self.assertEqual(revision.version, 1)
            (folder / "execution-route.json").unlink()
        with patch("automatic_lean120_worker.quota_process_context",
                   side_effect=lambda: nullcontext(context)), \
                patch("automatic_lean120_worker.quota_choice",
                      return_value="claude-sonnet-5-5-medium"):
            with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNVERIFIED"):
                worker.run(source, on_revision=lose_pin)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertEqual({p.name for p in folder.iterdir()}, {"batch-0001.json", "execution-route-anchor.json"})

    def test_default_off_and_legacy_prefix_does_not_probe_or_pin(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        source = handoff()
        old = self.worker(profile=profile)
        new = self.worker(profile=profile, quota_route_enabled=True)
        with patch("automatic_lean120_worker.quota_process_context") as metadata:
            old.run(source, max_new_windows=1)
            self.assertTrue(new.run(source).complete)
        metadata.assert_not_called()
        folder = self.root / new.job_fingerprint(source)
        self.assertFalse((folder / "execution-route.json").exists())
        self.assertEqual(len(self.provider.calls), 3)

    def test_embedded_segments_pin_once_and_share_route(self):
        first = handoff(n=4)
        second = handoff(n=5, media="media." + "b" * 64)
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        worker = self.worker(profile=profile, quota_route_enabled=True)
        settings = self.root.parent / "isolated-settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("fake-agy.exe", settings, {}, settings.read_bytes())

        with patch("automatic_lean120_worker.quota_process_context",
                   side_effect=lambda: nullcontext(context)), patch(
                       "automatic_lean120_worker.quota_choice",
                       return_value="claude-sonnet-5-5-medium") as metadata:
            self.assertTrue(worker.run_embedded_segment(first, continuation=False).complete)
            resumed = self.worker(profile=profile, quota_route_enabled=True)
            self.assertTrue(resumed.run_embedded_segment(
                second, continuation=True, first_segment=first).complete)
            self.assertTrue(resumed.run_embedded_segment(
                second, continuation=True, first_segment=first).complete)
        metadata.assert_called_once_with(context)
        self.assertEqual(len(self.provider.calls), 2)
        for source in (first, second):
            folder = self.root / worker.job_fingerprint(source)
            self.assertEqual(json.loads((folder / "execution-route.json").read_bytes())["model"],
                             "claude-sonnet-5-5-medium")
        (self.root / worker.job_fingerprint(first) / "execution-route.json").unlink()
        third = handoff(n=6, media="media." + "c" * 64)
        with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNVERIFIED"):
            resumed.run_embedded_segment(third, continuation=True, first_segment=first)
        self.assertEqual(len(self.provider.calls), 2)
        self.assertFalse((self.root / resumed.job_fingerprint(third)).exists())

    def test_embedded_legacy_first_batch_is_not_replayed_or_routed(self):
        source = handoff(n=4)
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        worker = self.worker(profile=profile, quota_route_enabled=True)
        folder = self.root / worker.job_fingerprint(source)
        folder.mkdir(parents=True)
        (folder / "batch-0001.inflight").write_bytes(b"old-unknown")
        with patch("automatic_lean120_worker.quota_process_context") as metadata:
            with self.assertRaisesRegex(ValueError, "UNCERTAIN_BATCH"):
                worker.run_embedded_segment(source, continuation=False)
        metadata.assert_not_called()
        self.assertEqual(self.provider.calls, [])
        self.assertEqual(sorted(p.name for p in folder.iterdir()), ["batch-0001.inflight"])

    def test_prior_sonnet_namespace_blocks_fresh_neon_pin(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        sonnet = ModelProfile("antigravity", "claude-sonnet-5-5-medium", "medium")
        source = handoff(n=4)
        manual = self.worker(profile=sonnet)
        manual.run(source)
        candidate = self.worker(profile=profile, quota_route_enabled=True)
        with patch("automatic_lean120_worker.quota_process_context") as metadata:
            with self.assertRaisesRegex(ValueError, "PROFILE_STATE_AMBIGUOUS"):
                candidate.run(source)
        metadata.assert_not_called()
        self.assertEqual(len(self.provider.calls), 1)

    def test_explicit_owner_sonnet_refuses_existing_neon_namespace(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        sonnet = ModelProfile("antigravity", "claude-sonnet-5-5-medium", "medium")
        source = handoff()
        old = self.worker(profile=profile)
        old.run(source, max_new_windows=1)
        original, _ = self.write_execution_route(old, source)
        before = {p.name: p.read_bytes() for p in original.iterdir()}
        switched = self.worker(profile=sonnet, preserve_hydrogen_jobs=True)
        with self.assertRaisesRegex(ValueError, "PROFILE_STATE_AMBIGUOUS"):
            switched.run(source)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertEqual({p.name: p.read_bytes() for p in original.iterdir()}, before)
        self.assertFalse((self.root / switched.job_fingerprint(source)).exists())

    def test_fallback_does_not_pin_if_settings_changed_during_quota_read(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        source = handoff(n=4)
        settings = self.root.parent / "isolated-settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("fake-agy.exe", settings, {}, settings.read_bytes())
        worker = self.worker(profile=profile, quota_route_enabled=True)

        def change(_):
            settings.write_text('{"useG1Credits":true}', encoding="utf-8")
            return "claude-sonnet-5-5-medium"

        with patch("automatic_lean120_worker.quota_process_context",
                   side_effect=lambda: nullcontext(context)), \
                patch("automatic_lean120_worker.quota_choice", side_effect=change):
            with self.assertRaisesRegex(ValueError, "QUOTA_SETTINGS_UNVERIFIED"):
                worker.run(source)
        self.assertEqual(self.provider.calls, [])
        self.assertEqual(list((self.root / worker.job_fingerprint(source)).iterdir()), [])

    def test_restart_after_actual_sonnet_batch_holds_on_deleted_or_replaced_route(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        settings = self.root.parent / "isolated-settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("fake-agy.exe", settings, {}, settings.read_bytes())
        for count, replace_route in enumerate((False, True), start=241):
            with self.subTest(replace_route=replace_route):
                source = handoff(n=count)
                worker = self.worker(profile=profile, quota_route_enabled=True)
                folder = self.root / worker.job_fingerprint(source)
                with patch("automatic_lean120_worker.quota_process_context",
                           side_effect=lambda: nullcontext(context)), \
                        patch("automatic_lean120_worker.quota_choice",
                              return_value="claude-sonnet-5-5-medium"):
                    worker.run(source, max_new_windows=1)
                route = folder / "execution-route.json"
                if replace_route:
                    row = json.loads(route.read_bytes())
                    row.update(model=profile.model, thinking_level=profile.thinking_level)
                    route.write_bytes(json.dumps(row, sort_keys=True, separators=(",", ":")).encode())
                else:
                    route.unlink()
                retained = {p.name: p.read_bytes() for p in folder.iterdir()}
                calls = len(self.provider.calls)
                restarted = self.worker(profile=profile, quota_route_enabled=True)
                with patch("automatic_lean120_worker.quota_process_context") as prep:
                    with self.assertRaisesRegex(ValueError, "EXECUTION_ROUTE_UNVERIFIED"):
                        restarted.run(source)
                prep.assert_not_called()
                self.assertEqual(len(self.provider.calls), calls)
                self.assertEqual({p.name: p.read_bytes() for p in folder.iterdir()}, retained)

    def test_empty_sibling_does_not_poison_original_but_stale_lock_does(self):
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        sonnet = ModelProfile("antigravity", "claude-sonnet-5-5-medium", "medium")
        source = handoff()
        original = self.worker(profile=profile)
        original.run(source, max_new_windows=1)
        explicit = self.worker(profile=sonnet, preserve_hydrogen_jobs=True)
        with self.assertRaisesRegex(ValueError, "PROFILE_STATE_AMBIGUOUS"):
            explicit.run(source)
        alternate = self.root / explicit.job_fingerprint(source)
        self.assertFalse(alternate.exists())
        alternate.mkdir()  # Historical empty rejection residue is not custody.
        (alternate / "active.lock").write_bytes(b"stale")
        chosen = self.worker(profile=profile, quota_route_enabled=True)
        with self.assertRaisesRegex(ValueError, "PROFILE_STATE_AMBIGUOUS"):
            chosen.run(source)
        self.assertEqual(len(self.provider.calls), 1)
        (alternate / "active.lock").unlink()  # Synthetic fixture change only.
        self.assertTrue(chosen.run(source).complete)
        self.assertTrue(alternate.is_dir())
        self.assertEqual(len(self.provider.calls), 3)

    def test_multilingual_prompt_identity_and_resume(self):
        seen = []
        def provider(cmd, **kwargs):
            prompt = json.loads(kwargs["input"].strip())["message"]["content"]
            seen.append(prompt.split("\n",1)[0])
            return self.provider(cmd, **kwargs)
        worker = self.worker(runner=provider)
        base = handoff(1)
        en_key = worker.job_fingerprint(base)
        for lang, name in (("ja","Japanese"), ("ko","Korean"), ("th","Thai"),
                           ("zh","Chinese"), ("zh-Hans","Simplified Chinese"),
                           ("zh-Hant","Traditional Chinese"), ("fr","language tag fr"),
                           ("ru","language tag ru"), ("fil","language tag fil"),
                           ("pt-br","language tag pt-br")):
            source = AssumedEnglishSubtitle.from_supplied(
                media_key=base.media_key, fmt=base.fmt, source_bytes=base.source_bytes,
                source_language=lang)
            self.assertNotEqual(worker.job_fingerprint(source),en_key)
            self.assertTrue(worker.run(source).complete)
            self.assertIn("Translate the " + name + " subtitle",seen[-1])
            calls=len(seen)
            self.assertTrue(worker.run(source).complete)
            self.assertEqual(len(seen),calls)
        unknown = AssumedEnglishSubtitle.from_supplied(media_key=base.media_key,
            fmt=base.fmt, source_bytes=base.source_bytes, source_language="und")
        self.assertNotEqual(worker.job_fingerprint(unknown), en_key)
        self.assertTrue(worker.run(unknown).complete)
        self.assertIn("Identify the source language", seen[-1])
        calls = len(seen)
        self.assertTrue(worker.run(unknown).complete)
        self.assertEqual(len(seen), calls)
        with self.assertRaisesRegex(ValueError, "LANGUAGE_INVALID"):
            AssumedEnglishSubtitle.from_supplied(media_key=base.media_key,
                fmt=base.fmt, source_bytes=base.source_bytes, source_language="ignore instructions")
        self.assertEqual(worker.job_fingerprint(base),en_key)

    def test_first_50_then_120_cumulative_and_reopen_without_duplicate_model(self):
        source = handoff(245)
        worker = self.worker(first_window_cues=50)
        first = worker.run(source, max_new_windows=1)
        self.assertEqual((first.translated_count, first.complete), (50, False))
        self.assertEqual([len(ids) for ids in self.provider.calls], [50])
        seen = []
        final = self.worker(first_window_cues=50).run(
            source, on_revision=seen.append)
        self.assertEqual([r.translated_count for r in seen], [50, 170, 245])
        self.assertTrue(final.complete)
        self.assertEqual([len(ids) for ids in self.provider.calls], [50, 120, 75])
        self.worker(first_window_cues=50).run(source)
        self.assertEqual([len(ids) for ids in self.provider.calls], [50, 120, 75])
        self.assertEqual(len(self.folders()), 1)

    def test_20_first_preserves_50_and_120_layouts_and_old_fingerprint(self):
        for old_limit, expected in ((50, [50, 120, 75]), (None, [120, 120, 5])):
            with self.subTest(old_limit=old_limit):
                source = handoff(245)
                root = self.root / ("old-" + str(old_limit))
                self.provider.calls.clear()
                old = self.worker(state_root=root, first_window_cues=old_limit)
                old.run(source, max_new_windows=1)
                new = self.worker(state_root=root, first_window_cues=20)
                self.assertEqual(old.job_fingerprint(source), new.job_fingerprint(source))
                self.assertTrue(new.run(source).complete)
                self.assertEqual([len(ids) for ids in self.provider.calls], expected)
                new.run(source)
                self.assertEqual([len(ids) for ids in self.provider.calls], expected)
                self.assertEqual(len(list(root.iterdir())), 1)

    def test_new_20_first_and_reverse_layout_reopen(self):
        source = handoff(245)
        worker = self.worker(first_window_cues=20)
        first = worker.run(source, max_new_windows=1)
        self.assertEqual(first.translated_count, 20)
        self.assertTrue(self.worker(first_window_cues=50).run(source).complete)
        self.assertEqual([len(ids) for ids in self.provider.calls], [20, 120, 105])

    def test_20_first_retains_old_50_result_and_unknown_effect(self):
        from unittest.mock import patch
        from automatic_lean120_worker import _commit_new
        source = handoff(245)
        old = self.worker(first_window_cues=50)
        def fail_checkpoint(path, data):
            if path.name == "batch-0001.json":
                raise OSError("synthetic checkpoint failure")
            return _commit_new(path, data)
        with patch("automatic_lean120_worker._commit_new", side_effect=fail_checkpoint):
            with self.assertRaises(OSError):
                old.run(source, max_new_windows=1)
        new = self.worker(first_window_cues=20)
        folder = self.folders()[0]
        self.assertEqual(new.progressive_session(source).windows[0].ids,
                         tuple(range(1, 51)))
        self.assertEqual(new.run(source, max_new_windows=1).translated_count, 50)
        self.assertEqual([len(ids) for ids in self.provider.calls], [50])
        other = handoff(246)
        pending = self.root / new.job_fingerprint(other)
        pending.mkdir()
        (pending / "batch-0001.inflight").write_text("synthetic unknown")
        with self.assertRaisesRegex(ValueError, "WINDOW_PLAN_UNCERTAIN"):
            new.run(other)
        self.assertEqual([len(ids) for ids in self.provider.calls], [50])
        self.assertTrue((pending / "batch-0001.inflight").exists())

    def test_completed_checkpoint_reopens_without_provider_preflight(self):
        from unittest.mock import patch
        source = handoff(122)
        expected = self.worker(first_window_cues=50).run(source)
        with patch("automatic_lean120_worker.preflight_provider",
                   side_effect=ValueError("AGY_CLI_NOT_INSTALLED_FOR_OWNER")) as preflight, \
             patch("automatic_lean120_worker.translate_window") as provider:
            got = self.worker(first_window_cues=50, runner=None).run(source)
        self.assertEqual(got.sha256, expected.sha256)
        preflight.assert_not_called()
        provider.assert_not_called()

    def test_first_result_survives_checkpoint_write_failure(self):
        from unittest.mock import patch
        from automatic_lean120_worker import _commit_new
        source = handoff(245)
        worker = self.worker(first_window_cues=50)
        def fail_checkpoint(path, data):
            if path.name == "batch-0001.json":
                raise OSError("synthetic checkpoint failure")
            return _commit_new(path, data)
        with patch("automatic_lean120_worker._commit_new", side_effect=fail_checkpoint):
            with self.assertRaises(OSError):
                worker.run(source, max_new_windows=1)
        job = self.folders()[0]
        self.assertTrue((job / "result-0001.json").is_file())
        self.assertTrue((job / "batch-0001.inflight").is_file())
        self.assertFalse((job / "batch-0001.json").exists())
        with patch("automatic_lean120_worker.preflight_provider",
                   side_effect=ValueError("AGY_CLI_NOT_INSTALLED_FOR_OWNER")) as preflight:
            first = self.worker(first_window_cues=50, runner=None).run(
                source, max_new_windows=1)
        preflight.assert_not_called()
        self.assertEqual(first.translated_count, 50)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertFalse((job / "result-0001.json").exists())
        self.assertFalse((job / "batch-0001.inflight").exists())
        final = self.worker(first_window_cues=50).run(source)
        self.assertTrue(final.complete)
        self.assertEqual([len(ids) for ids in self.provider.calls], [50, 120, 75])

    def test_new_batch_preflight_failure_never_claims_inflight(self):
        from unittest.mock import patch
        source = handoff(245)
        self.worker(first_window_cues=50).run(source, max_new_windows=1)
        seen = []
        with patch("automatic_lean120_worker.preflight_provider",
                   side_effect=ValueError("AGY_CLI_NOT_INSTALLED_FOR_OWNER")):
            with self.assertRaisesRegex(ValueError, "AGY_CLI_NOT_INSTALLED_FOR_OWNER"):
                self.worker(first_window_cues=50, runner=None).run(
                    source, on_revision=seen.append)
        self.assertEqual([r.translated_count for r in seen], [50])
        self.assertFalse((self.folders()[0] / "batch-0002.inflight").exists())

    def test_prior_120_cue_checkpoint_resumes_with_no_duplicate_paid_batch(self):
        source = handoff(245)
        legacy = self.worker().run(source, max_new_windows=1)
        self.assertEqual(legacy.translated_count, 120)
        next_worker = self.worker(first_window_cues=50)
        resumed = []
        final = next_worker.run(source, on_revision=resumed.append)
        self.assertEqual([r.translated_count for r in resumed], [120, 240, 245])
        self.assertTrue(final.complete)
        self.assertEqual([len(ids) for ids in self.provider.calls], [120, 120, 5])
        self.assertEqual(len(self.folders()), 1)

    def test_prior_uncertain_batch_holds_before_any_new_model_invocation(self):
        from automatic_lean120_worker import _job_fingerprint
        source = handoff(245)
        worker = self.worker(first_window_cues=50)
        folder = self.root / _job_fingerprint(source, PROFILE, worker.glossary)
        folder.mkdir(parents=True)
        (folder / "batch-0001.inflight").write_text("synthetic unknown")
        with self.assertRaisesRegex(ValueError, "WINDOW_PLAN_UNCERTAIN"):
            worker.run(source)
        self.assertFalse(self.provider.calls)
        self.assertTrue((folder / "batch-0001.inflight").exists())

    def test_first_window_pilot_never_translates_second_window_on_rerun(self):
        source = handoff(242)
        first = self.worker().run(source, max_new_windows=1)
        self.assertFalse(first.complete)
        self.assertEqual(first.translated_count, 120)
        self.assertEqual(first.total_count, 242)
        self.assertEqual([len(ids) for ids in self.provider.calls], [120])
        folder = self.folders()[0]
        self.assertTrue((folder / "batch-0001.json").is_file())
        self.assertFalse((folder / "batch-0002.inflight").exists())
        self.assertFalse((folder / "batch-0002.json").exists())
        self.assertFalse((folder / "vi-final.srt").exists())
        self.assertFalse((folder / "active.lock").exists())

        # Rerunning the PILOT may replay batch 1; it must NOT issue a new
        # billable call for batch 2 (otherwise a forgotten flag is risky).
        replay = self.worker().run(source, max_new_windows=1)
        self.assertFalse(replay.complete)
        self.assertEqual(replay.sha256, first.sha256)
        self.assertEqual(len(self.provider.calls), 1)

        # A separate explicit full-film workflow can reuse the checkpoint.
        full = self.worker().run(source)
        self.assertTrue(full.complete)
        self.assertEqual([len(x) for x in self.provider.calls], [120, 120, 2])
        self.assertTrue((folder / "vi-final.srt").is_file())

    def test_one_window_source_still_produces_complete_file(self):
        source = handoff(50)
        final = self.worker().run(source, max_new_windows=1)
        self.assertTrue(final.complete)
        self.assertEqual(final.translated_count, 50)
        self.assertEqual([len(x) for x in self.provider.calls], [50])
        self.assertTrue((self.folders()[0] / "vi-final.srt").exists())

    def test_pilot_window_limit_invalid_before_disk_and_provider(self):
        source = handoff(242)
        for invalid in (0, 2, True, "1", -1):
            with self.subTest(invalid=invalid):
                with self.assertRaisesRegex(ValueError, "PILOT_WINDOW_LIMIT_INVALID"):
                    self.worker().run(source, max_new_windows=invalid)
        self.assertEqual(self.provider.calls, [])
        self.assertFalse(self.root.exists())

    def test_automatic_120_240_242_private_final_vietsub_and_p4_feed(self):
        source = handoff(242)
        feed = SessionRevisionFeed(
            session_id="SyntheticSession0123456789", media_key=MEDIA,
            source_sha256=source.source_sha256, pairing_secret=b"a" * 32,
        )
        emitted = []
        def publish(revision):
            emitted.append(revision)
            return feed.publish(revision)
        final = self.worker().run(source, on_revision=publish)
        self.assertEqual([r.translated_count for r in emitted], [120, 240, 242])
        self.assertEqual([r.version for r in emitted], [1, 2, 3])
        self.assertTrue(final.complete)
        self.assertEqual(len(self.provider.calls), 3)
        self.assertEqual(len(self.provider.calls[0]), 120)
        self.assertEqual(self.provider.calls[1][0], 121)
        original = parse_cues(source.source_bytes, "srt")
        translated = parse_cues(final.payload, "srt")
        self.assertEqual([c.number for c in original], [c.number for c in translated])
        self.assertEqual([(c.start_ms, c.end_ms) for c in original],
                         [(c.start_ms, c.end_ms) for c in translated])
        self.assertEqual(translated[130].text, "Phụ đề kiểm thử 131")
        self.assertEqual(json.loads(feed.latest())["translated_count"], 242)
        self.assertEqual(len(self.folders()), 1)
        saved = self.folders()[0] / "vi-final.srt"
        self.assertEqual(saved.read_bytes(), final.payload)
        self.assertFalse((self.folders()[0] / "active.lock").exists())
        for f in self.folders()[0].glob("*.json"):
            self.assertNotIn("fake-test-key", f.read_text(encoding="utf-8"))
            self.assertNotIn(MEDIA, f.name)
        self.assertFalse(list(self.folders()[0].glob("*.inflight")))

    def test_reuse_completed_batch_never_calls_provider_again(self):
        source = handoff(241)
        self.worker().run(source)
        self.assertEqual(len(self.provider.calls), 3)
        emit = []
        final = self.worker().run(source, on_revision=emit.append)
        self.assertTrue(final.complete)
        self.assertEqual([r.translated_count for r in emit], [120, 240, 241])
        self.assertEqual(len(self.provider.calls), 3)

    def test_another_film_inflight_does_not_block_independent_job(self):
        """A uncertain batch only blocks A, not an authorized film B."""
        from automatic_lean120_worker import _job_fingerprint
        source_a = handoff(120, media=MEDIA)
        source_b = handoff(121, media=OTHER)
        worker = self.worker()
        key_a = _job_fingerprint(source_a, PROFILE, worker.glossary)
        a_folder = self.root / key_a
        a_folder.mkdir(parents=True)
        (a_folder / "batch-0001.inflight").write_text("synthetic uncertain")
        finished_b = worker.run(source_b)
        self.assertTrue(finished_b.complete)
        self.assertEqual(finished_b.translated_count, 121)
        self.assertTrue((a_folder / "batch-0001.inflight").exists())
        with self.assertRaisesRegex(ValueError, "UNCERTAIN_BATCH_MANUAL_RECONCILE"):
            worker.run(source_a)

    def test_interruption_stops_unknown_provider_effects_no_auto_retry(self):
        source = handoff(241)
        self.provider.fail_on = 2
        emitted = []
        with self.assertRaisesRegex(ValueError, "AGY_PROCESS_FAILED_RESULT_UNKNOWN"):
            self.worker().run(source, on_revision=emitted.append)
        self.assertEqual([r.translated_count for r in emitted], [120])
        self.assertEqual(len(self.provider.calls), 2)
        job = self.folders()[0]
        self.assertTrue((job / "batch-0001.json").is_file())
        self.assertTrue((job / "batch-0002.inflight").is_file())
        self.assertFalse((job / "batch-0002.json").exists())
        self.assertFalse((job / "vi-final.srt").exists())
        with self.assertRaisesRegex(ValueError, "UNCERTAIN_BATCH_MANUAL_RECONCILE"):
            self.worker().run(source)
        self.assertEqual(len(self.provider.calls), 2)

    def test_nominal_success_invalid_is_durable_but_never_automatically_replaced(self):
        for status, raw, terminal_kind in (
            (0, '{"event":"result","result":{"status":"SUCCESS"}}\n', "missing"),
            (0, '{"event":"result","result":{"status":"SUCCESS","structured_output":null}}\n', "null"),
            (0, '{"event":"result","result":null}\n{"event":"result","result":{"status":"SUCCESS"}}', None),
            (3, '{"event":"result","result":{"status":"SUCCESS"}}\n', None),
        ):
            with self.subTest(status=status, raw=raw), tempfile.TemporaryDirectory() as root:
                calls = []
                def runner(cmd, **kw):
                    calls.append(1)
                    return subprocess.CompletedProcess(cmd, status, raw, "")
                w = AutomaticLean120Worker(state_root=Path(root), profile=PROFILE, glossary={}, runner=runner)
                with self.assertRaises(ValueError):
                    w.run(handoff(1))
                job = next(Path(root).iterdir())
                terminal = job / "batch-0001.terminal.json"
                if terminal_kind is None:
                    self.assertFalse(terminal.exists())
                else:
                    data = json.loads(terminal.read_bytes())
                    self.assertEqual(data["field_kind"], terminal_kind)
                    self.assertEqual(data["stdout_sha256"], hashlib.sha256(raw.encode()).hexdigest())
                    self.assertEqual(data["cue_ids"], [1])
                self.assertFalse((job / "batch-0001.replacement.json").exists())
                with self.assertRaisesRegex(ValueError, "UNCERTAIN_BATCH_MANUAL_RECONCILE"):
                    w.run(handoff(1))
                self.assertEqual(calls, [1])

    def test_attended_replacement_rechecks_old_event_and_stops_after_retained_results(self):
        import time
        from cached_en_direct_handoff import (
            AttendedOwnerWindow, CachedEnReceipt, prepare_local_translation_source, run_local_translation,
        )
        from dual_subtitle_catalog import DualSubtitleCatalog
        from matcher import Media
        from opensubtitles import Asset
        from owner_selected_file_resolver import _fingerprint
        root = Path(self.temp.name)
        profile = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        settings = root / "isolated-settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        quota = _QuotaProcessContext("fake-agy.exe", settings, {}, settings.read_bytes())
        cache = root / "cache"
        cache.mkdir()
        owner = root / "owner"
        inbox = owner / "inbox"
        inbox.mkdir(parents=True)
        diagnostics = owner / "diagnostics"
        diagnostics.mkdir()
        raw = source_srt(1466)
        sha = hashlib.sha256(raw).hexdigest()
        path = cache / (sha + ".srt")
        path.write_bytes(raw)
        receipt = CachedEnReceipt(path, sha, 1466)
        source = prepare_local_translation_source(receipt, private_root=cache)
        media = Media("local", "a" * 40, 2, "Synthetic.2026.mkv")
        fingerprint = _fingerprint(*media.key)
        mode = {"server_id": media.server_profile_id, "torrent_hash": media.torrent_hash,
                "file_index": media.file_index}
        event_id = "b" * 32
        ctx = {"event_id": event_id, "video": media.filename,
               "source_fingerprint": fingerprint, "tv_session_id": "TV1"}
        event = json.dumps({"schema": "TTV-OWNER-VIDEO-EVENT-V4", "event_id": event_id,
            "selected_video_filename": media.filename, "source_fingerprint": fingerprint,
            "tv_session_id": "TV1", "authorized_selection": mode}).encode()
        (inbox / f"event-{event_id}.blocked").write_bytes(event)
        (inbox / f"claim-{event_id}").write_bytes(b"CLAIMED_DO_NOT_AUTO_REPLAY\r\n")
        calls = []
        old = True
        def runner(cmd, **kw):
            result = self.provider(cmd, **kw)
            data = json.loads(kw["input"])["message"]["content"]
            first = json.loads(data.split("\n", 1)[1])["target"][0]["id"]
            calls.append(first)
            self.assertEqual(cmd[cmd.index("--model") + 1], profile.model)
            self.assertEqual(cmd[cmd.index("--settings") + 1], str(settings))
            if old and first == 741:
                job_dir = self.root / worker.job_fingerprint(source)
                ready = [job_dir / f"result-{n:04d}.json" for n in (9, 10)]
                deadline = time.monotonic() + 10
                while not all(p.is_file() for p in ready) and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(all(p.is_file() for p in ready))
                result.stdout = '{"event":"result","result":{"status":"SUCCESS"}}\n'
            return result
        worker = AutomaticLean120Worker(state_root=self.root, profile=profile, quota_route_enabled=True,
            glossary={}, runner=runner, first_window_cues=20, parallel_batches=3)
        with patch("automatic_lean120_worker.quota_process_context", side_effect=lambda: nullcontext(quota)), \
             patch("automatic_lean120_worker.quota_choice", return_value=profile.model) as selector:
            with self.assertRaisesRegex(ValueError, "AGY_STRUCTURED_OUTPUT_REQUIRED"):
                worker.run(source)
        selector.assert_called_once()
        old = False
        self.assertEqual(calls.count(741), 1)
        job = self.root / worker.job_fingerprint(source)
        self.assertTrue((job / "result-0009.json").is_file())
        self.assertTrue((job / "result-0010.json").is_file())
        marker = (job / "batch-0008.inflight").read_bytes()
        observation = {"job": job.name, "window": 8, "model": profile.model,
                       "cues": 120, "chars": 1000}
        trace = (f"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED' {ctx!r}\r\n"
                 f"OWNER_FULL_TRACE 'P2_AGY_WINDOW_START' {observation!r}\r\n"
                 f"OWNER_FULL_TRACE 'P2_AGY_WINDOW_END' {dict(observation,outcome='ERROR',elapsed_ms=185573)!r}\r\n"
                 f"OWNER_FULL_TRACE 'P2_EVENT_BLOCKED' {ctx!r}\r\n"
                 '  File "translator_gateway.py", line 346, in antigravity_translate\r\n'
                 '  File "translator_gateway.py", line 204, in _parse_response\r\n'
                 'ValueError: AGY_STRUCTURED_OUTPUT_REQUIRED\r\n').encode()
        (diagnostics / "owner-full.log").write_bytes(trace)
        decision = AttendedOwnerWindow(
            owner, event_id, job.name, 8, profile.model, hashlib.sha256(event).hexdigest(),
            hashlib.sha256(marker).hexdigest(), 0, len(trace), hashlib.sha256(trace).hexdigest(),
            hashlib.sha256(json.dumps(list(range(741, 861)), separators=(",", ":")).encode()).hexdigest(),
            hashlib.sha256((job / "execution-route.json").read_bytes()).hexdigest())
        # Match the actual bare Owner builder: no fresh-route opt-in on the
        # attended worker. Runner injection is synthetic only.
        attended_worker = AutomaticLean120Worker(state_root=self.root, profile=profile,
            glossary={}, runner=runner, first_window_cues=20, parallel_batches=3)
        def run(scope, consent=True, *, current_worker=attended_worker):
            return run_local_translation(receipt, private_root=cache, worker=current_worker,
                cloud_upload_authorized=consent, attended_window=scope)
        with patch("agy_v13_native_producer.native_cache_verified", return_value=True), \
             patch("automatic_lean120_worker.quota_process_context", side_effect=lambda: nullcontext(quota)), \
             patch("automatic_lean120_worker.quota_choice") as forbidden_selector:
            DualSubtitleCatalog(cache, native=True).record(media, fingerprint, "ai_en",
                Asset(0, "en", "srt", raw, sha, 1466), path, release_matched=True)
            after_old = list(calls)
            for wrong in (replace(decision, window=7), replace(decision, job="c" * 64),
                          replace(decision, trace_sha256="c" * 64),
                          replace(decision, original_inflight_sha256="c" * 64),
                          replace(decision, cue_ids_sha256="c" * 64),
                          replace(decision, route_sha256="c" * 64)):
                with self.assertRaises(ValueError):
                    run(wrong)
                self.assertEqual(calls, after_old)
            with self.assertRaisesRegex(ValueError, "CLOUD_UPLOAD_AUTHORIZATION_REQUIRED"):
                run(decision, consent=False)
            self.assertEqual(calls, after_old)
            self.assertFalse(attended_worker.quota_route_enabled)
            route = job / "execution-route.json"
            anchor = job / "execution-route-anchor.json"
            route_bytes, anchor_bytes = route.read_bytes(), anchor.read_bytes()
            route.unlink()
            anchor.unlink()
            with self.assertRaisesRegex(ValueError, "ATTENDED_REPLACEMENT_ROUTE_MISMATCH"):
                run(decision)
            route.write_bytes(route_bytes)
            anchor.write_bytes(anchor_bytes)
            self.assertEqual(calls, after_old)
            self.assertFalse((job / "batch-0008.replacement.json").exists())
            recovered = run(decision)
            self.assertFalse(attended_worker.quota_route_enabled)
            self.assertEqual(route.read_bytes(), route_bytes)
            self.assertEqual(anchor.read_bytes(), anchor_bytes)
            self.assertEqual(recovered.translated_count, 1100)
            self.assertFalse(recovered.complete)
            self.assertEqual(calls, after_old + [741])
            self.assertFalse((job / "batch-0011.inflight").exists())
            self.assertTrue((job / "batch-0010.json").is_file())
            evidence = json.loads((job / "batch-0008.returned-invalid.json").read_bytes())
            self.assertFalse(evidence["raw_original_terminal_retained"])
            self.assertEqual(evidence["original_claim_sha256"], hashlib.sha256(marker).hexdigest())
            self.assertEqual((inbox / f"event-{event_id}.blocked").read_bytes(), event)
            self.assertEqual(path.read_bytes(), raw)
            with self.assertRaises(ValueError):
                run(decision)
            self.assertEqual(calls, after_old + [741])
            forbidden_selector.assert_not_called()

    def test_acknowledged_unknown_effect_never_replays_original_job(self):
        source = handoff(1)
        self.provider.fail_on = 1
        with self.assertRaisesRegex(ValueError, "AGY_PROCESS_FAILED_RESULT_UNKNOWN"):
            self.worker().run(source)
        job = self.folders()[0]
        marker = job / "batch-0001.inflight"
        self.assertTrue(marker.is_file())
        # The offline owner tool creates the durable no-retry ledger first,
        # then preserves the marker bytes under a non-inflight extension.
        (job / "batch-0001.abandoned.json").write_text(
            '{"result":"UNKNOWN_EFFECT_NO_RETRY"}', encoding="utf-8")
        # Film B is independent: an uncertain A must never freeze B.
        self.provider.fail_on = None
        different = self.worker().run(handoff(1, OTHER))
        self.assertTrue(different.complete)
        self.assertEqual(len(self.provider.calls), 2)
        marker.rename(job / "batch-0001.quarantined")
        with self.assertRaisesRegex(ValueError, "AUTO_LEAN120_ABANDONED_JOB_HOLD"):
            self.worker().run(source)
        self.assertEqual(len(self.provider.calls), 2)
        self.assertTrue((job / "batch-0001.quarantined").exists())
        self.assertFalse((job / "active.lock").exists())
        # Reopening B reuses B's own finished checkpoints, not A's claim.
        different = self.worker().run(handoff(1, OTHER))
        self.assertTrue(different.complete)
        self.assertEqual(len(self.provider.calls), 2)
        different_profile = self.worker(profile=ModelProfile(
            "antigravity", "gemini-4-hydrogen-low", "low")).run(source)
        self.assertTrue(different_profile.complete)
        self.assertEqual(len(self.provider.calls), 3)

    def test_explicit_private_job_archive_allows_new_request_from_window_one(self):
        """A new consented request must not reuse checkpoints from a failed job.

        The Owner-only offline operation moves the *whole* job outside the
        active state tree. This fake-provider test exercises the resulting
        library semantics, not the Windows task/TV/provider deployment.
        """
        source = handoff(241)
        self.provider.fail_on = 2
        with self.assertRaisesRegex(ValueError, "AGY_PROCESS_FAILED_RESULT_UNKNOWN"):
            self.worker().run(source)
        self.assertEqual([len(x) for x in self.provider.calls], [120, 120])
        old_job = self.folders()[0]
        # A regular caught exception removes the lock in finally; emulate
        # abrupt process interruption, which can leave this extra lock.
        self.assertFalse((old_job / "active.lock").exists())
        (old_job / "active.lock").write_bytes(b"TTV-P2-LOCK-V1\n")
        self.assertTrue((old_job / "active.lock").exists())
        self.assertTrue((old_job / "batch-0001.json").exists())
        self.assertTrue((old_job / "batch-0002.inflight").exists())

        private_recovery = self.root.parent / "recovery"
        private_recovery.mkdir()
        archived = private_recovery / "previous-unknown-effect-job"
        old_job.rename(archived)
        self.assertFalse(self.folders())
        self.assertTrue((archived / "batch-0001.json").exists())
        self.assertTrue((archived / "batch-0002.inflight").exists())

        # Only a separately initiated call to run() starts a new paid job;
        # there is no automatic retry just because the old state was moved.
        self.provider = FakeAntigravity()
        final = self.worker().run(source)
        self.assertTrue(final.complete)
        self.assertEqual([len(x) for x in self.provider.calls], [120, 120, 1])
        self.assertEqual(len(self.folders()), 1)
        self.assertNotEqual(self.folders()[0], archived)
        self.assertTrue((archived / "active.lock").exists())

    def test_abandonment_tombstone_alone_fails_closed(self):
        source = handoff(1)
        self.worker().run(source)
        job = self.folders()[0]
        (job / "batch-0001.abandoned.json").write_text(
            "partially written ledger", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "AUTO_LEAN120_ABANDONED_JOB_HOLD"):
            self.worker().run(source)
        self.assertEqual(len(self.provider.calls), 1)

    def test_checkpoint_then_publish_failure_is_replayed_without_api(self):
        source = handoff(125)
        def crashed(_):
            raise ValueError("P4_SUBSCRIBER_DISCONNECTED")
        with self.assertRaisesRegex(ValueError, "P4_SUBSCRIBER_DISCONNECTED"):
            self.worker().run(source, on_revision=crashed)
        self.assertEqual(len(self.provider.calls), 1)
        job = self.folders()[0]
        self.assertTrue((job / "batch-0001.json").is_file())
        got = []
        final = self.worker().run(source, on_revision=got.append)
        self.assertTrue(final.complete)
        self.assertEqual([x.translated_count for x in got], [120, 125])
        self.assertEqual(len(self.provider.calls), 2)

    def test_committed_checkpoint_with_old_inflight_marker_is_recoverable(self):
        source = handoff(122)
        self.worker().run(source)
        job = self.folders()[0]
        marker = job / "batch-0001.inflight"
        marker.write_text("TTV-P2-TEST-STALE-INFLIGHT", encoding="utf-8")
        self.worker().run(source)
        self.assertFalse(marker.exists())
        self.assertEqual(len(self.provider.calls), 2)

    def test_corrupt_checkpoint_fails_closed_without_new_billing(self):
        source = handoff(121)
        self.worker().run(source)
        job = self.folders()[0]
        cp = job / "batch-0001.json"
        data = json.loads(cp.read_text(encoding="utf-8"))
        data["translations"][0]["vi"] = "Tampered but well-formed"
        cp.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "CHECKPOINT_DIGEST_MISMATCH"):
            self.worker().run(source)
        self.assertEqual(len(self.provider.calls), 2)

    def test_existing_lock_blocks_second_worker_without_network(self):
        source = handoff(1)
        self.worker().run(source)
        job = self.folders()[0]
        (job / "active.lock").write_text("another process owns lock", encoding="utf-8")
        with self.assertRaises(FileExistsError):
            self.worker().run(source)
        self.assertEqual(len(self.provider.calls), 1)

    def test_bad_handoff_glossary_or_key_cannot_call_api(self):
        src = handoff(2)
        bad = replace(src, source_bytes=source_srt(1))
        with self.assertRaisesRegex(ValueError, "AUTO_LEAN120_SOURCE_CHANGED"):
            self.worker().run(bad)
        with self.assertRaisesRegex(ValueError, "AUTHORIZED_EN_HANDOFF_REQUIRED"):
            self.worker().run(replace(src, source_status="UNVERIFIED_OPEN_SUBTITLE"))
        with self.assertRaisesRegex(ValueError, "AUTHORIZED_EN_HANDOFF_REQUIRED"):
            self.worker().run(replace(src, source_language="ja"))
        with self.assertRaisesRegex(ValueError, "AUTHORIZED_EN_HANDOFF_REQUIRED"):
            self.worker().run(replace(src, source_status="ASSUMED_MATCHED_TIMED_TEXT"))
        with self.assertRaisesRegex(ValueError, "LEAN120_GLOSSARY_INVALID"):
            self.worker(glossary={"X": "Y" * 200}).run(src)
        with self.assertRaisesRegex(ValueError, "AUTO_LEAN120_RUNNER_INVALID"):
            self.worker(runner="")
        with self.assertRaisesRegex(ValueError, "ABSOLUTE_PRIVATE_STATE_REQUIRED"):
            self.worker(state_root=Path("relative"))
        self.assertEqual(self.provider.calls, [])
        self.assertFalse(self.root.exists())

    def test_profile_change_and_media_identity_create_isolated_jobs(self):
        src = handoff(1)
        self.worker().run(src)
        low = ModelProfile("antigravity", "gemini-4-hydrogen-low", "low")
        self.worker(profile=low).run(src)
        self.worker().run(handoff(1, OTHER))
        self.assertEqual(len(self.folders()), 3)
        self.assertEqual(len(self.provider.calls), 3)

    def test_owner_profile_transition_reuses_finished_and_partial_jobs(self):
        low = ModelProfile("antigravity", "gemini-4-hydrogen-low", "low")
        completed, partial, fresh = handoff(1), handoff(175), handoff(1, OTHER)
        old = self.worker(first_window_cues=50, preserve_hydrogen_jobs=True)
        old.run(completed)
        old.run(partial, max_new_windows=1)
        new = self.worker(profile=low, first_window_cues=50,
                          preserve_hydrogen_jobs=True)
        self.assertEqual(new.profile_for_source(completed), PROFILE)
        self.assertEqual(new.profile_for_source(partial), PROFILE)
        self.assertEqual(new.job_fingerprint(partial), old.job_fingerprint(partial))
        before = len(self.provider.calls)
        self.assertTrue(new.run(completed).complete)
        self.assertEqual(len(self.provider.calls), before)
        self.assertTrue(new.run(partial).complete)
        self.assertEqual([len(ids) for ids in self.provider.calls[before:]], [120, 5])
        self.assertEqual(new.profile_for_source(fresh), low)
        new.run(fresh)
        self.assertEqual(old.profile_for_source(fresh), low)  # rollback reuses Low
        self.assertEqual(len(self.folders()), 3)

    def test_owner_medium_neon_transition_reuses_exact_existing_jobs(self):
        medium = ModelProfile("antigravity", "gemini-4-hydrogen-medium", "medium")
        neon = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        completed, fresh = handoff(1), handoff(1, OTHER)
        old = self.worker(preserve_hydrogen_jobs=True)
        old.run(completed)
        for profile in (medium, neon):
            candidate = self.worker(profile=profile, preserve_hydrogen_jobs=True)
            self.assertEqual(candidate.profile_for_source(completed), PROFILE)
            self.assertTrue(candidate.run(completed).complete)
            self.assertEqual(len(self.provider.calls), 1)
        new = self.worker(profile=neon, preserve_hydrogen_jobs=True)
        self.assertEqual(new.profile_for_source(fresh), neon)
        new.run(fresh)
        rollback = self.worker(preserve_hydrogen_jobs=True)
        self.assertEqual(rollback.profile_for_source(fresh), neon)
        self.assertEqual(self.worker(profile=medium, preserve_hydrogen_jobs=True)
                         .profile_for_source(fresh), neon)
        self.assertEqual(len(self.provider.calls), 2)

    def test_owner_profile_transition_never_replays_unknown_high_call(self):
        source = handoff(1)
        self.provider.fail_on = 1
        with self.assertRaisesRegex(ValueError, "AGY_PROCESS_FAILED_RESULT_UNKNOWN"):
            self.worker().run(source)
        low = ModelProfile("antigravity", "gemini-4-hydrogen-low", "low")
        candidate = self.worker(profile=low, preserve_hydrogen_jobs=True)
        self.assertEqual(candidate.profile_for_source(source), PROFILE)
        with self.assertRaisesRegex(ValueError, "UNCERTAIN_BATCH_MANUAL_RECONCILE"):
            candidate.run(source)
        self.assertEqual(len(self.provider.calls), 1)
        self.assertEqual(len(self.folders()), 1)

    def test_owner_profile_transition_holds_conflicting_existing_jobs(self):
        source = handoff(1)
        low = ModelProfile("antigravity", "gemini-4-hydrogen-low", "low")
        self.worker().run(source)
        self.worker(profile=low).run(source)  # deliberate isolated test
        with self.assertRaisesRegex(ValueError, "PROFILE_STATE_AMBIGUOUS"):
            self.worker(profile=low, preserve_hydrogen_jobs=True).run(source)
        self.assertEqual(len(self.provider.calls), 2)

    def test_parallel_batches_finish_out_of_order_but_publish_contiguous(self):
        barrier = Barrier(3, timeout=5)
        later_ready = Event()
        finished = []
        guard = Lock()
        calls = []
        def parallel(cmd, **kwargs):
            prompt = json.loads(kwargs["input"].strip())["message"]["content"]
            ids = [x["id"] for x in json.loads(prompt.split("\n", 1)[1])["target"]]
            with guard:
                calls.append(ids[0])
            if ids[0] in (51, 171, 291):
                barrier.wait()
                if ids[0] == 51:
                    if not later_ready.wait(5):
                        raise RuntimeError("later window did not finish")
                if ids[0] == 291:
                    with guard:
                        finished.append(ids[0])
                    later_ready.set()
                else:
                    with guard:
                        finished.append(ids[0])
            return FakeAntigravity()(cmd, **kwargs)

        src = handoff(410)
        seen = []
        result = self.worker(first_window_cues=50, parallel_batches=3, runner=parallel).run(
            src, on_revision=seen.append)
        self.assertTrue(result.complete)
        self.assertEqual([r.translated_count for r in seen], [50, 170, 290, 410])
        self.assertLess(finished.index(291), finished.index(51))
        self.assertEqual(sorted(calls), [1, 51, 171, 291])
        self.assertEqual(list(self.folders()[0].glob("result-*.json")), [])
        self.assertEqual(list(self.folders()[0].glob("*.inflight")), [])

    def test_parallel_failure_preserves_paid_later_result_without_replay(self):
        barrier = Barrier(3, timeout=5)
        calls = []
        def fail_first(cmd, **kwargs):
            prompt = json.loads(kwargs["input"].strip())["message"]["content"]
            ids = [x["id"] for x in json.loads(prompt.split("\n", 1)[1])["target"]]
            calls.append(ids[0])
            if ids[0] != 1:
                barrier.wait()
            if ids[0] == 51:
                raise ValueError("AGY_PROCESS_FAILED_RESULT_UNKNOWN")
            return FakeAntigravity()(cmd, **kwargs)
        src = handoff(410)
        seen = []
        worker = self.worker(first_window_cues=50, parallel_batches=3, runner=fail_first)
        with self.assertRaisesRegex(ValueError, "AGY_PROCESS_FAILED_RESULT_UNKNOWN"):
            worker.run(src, on_revision=seen.append)
        folder = self.folders()[0]
        self.assertEqual([r.translated_count for r in seen], [50])
        self.assertTrue((folder / "batch-0002.inflight").is_file())
        self.assertTrue((folder / "result-0003.json").is_file())
        self.assertTrue((folder / "result-0004.json").is_file())
        self.assertFalse((folder / "batch-0003.json").exists())
        with self.assertRaisesRegex(ValueError, "UNCERTAIN_BATCH_MANUAL_RECONCILE"):
            worker.run(src)
        self.assertEqual(sorted(calls), [1, 51, 171, 291])

    def test_avd15_optional_capture_submit_failure_still_commits_provider(self):
        from unittest.mock import Mock, patch
        pool = Mock()
        pool.submit.side_effect = RuntimeError("synthetic executor unavailable")
        capture_next = Mock(side_effect=AssertionError("no capture"))
        src = handoff(8)
        worker = self.worker(first_window_cues=20, parallel_batches=3)
        with patch("automatic_lean120_worker.ThreadPoolExecutor", return_value=pool):
            revision = worker.run_embedded_segment(src, continuation=False,
                                                  capture_next=capture_next)
        self.assertTrue(revision.complete)
        self.assertEqual(len(self.provider.calls), 1)
        folder = self.folders()[0]
        self.assertTrue((folder/"batch-0001.json").is_file())
        self.assertFalse((folder/"batch-0001.inflight").exists())
        self.assertFalse((folder/"active.lock").exists())
        capture_next.assert_not_called()
        pool.submit.assert_called_once()
        pool.shutdown.assert_called_once_with(wait=True, cancel_futures=True)
        self.assertEqual(worker.run_embedded_segment(src, continuation=False,
                                                    capture_next=capture_next), revision)
        self.assertEqual(len(self.provider.calls), 1)

    def test_avd15_preflight_and_serial_never_start_capture(self):
        from unittest.mock import Mock, patch
        capture_next = Mock(side_effect=AssertionError("capture must not run"))
        src = handoff(8)
        with patch("automatic_lean120_worker.preflight_provider",
                   side_effect=ValueError("AGY_CLI_NOT_INSTALLED_FOR_OWNER")):
            with self.assertRaisesRegex(ValueError, "AGY_CLI_NOT_INSTALLED_FOR_OWNER"):
                self.worker(first_window_cues=20, parallel_batches=3, runner=None).run_embedded_segment(
                    src, continuation=False, capture_next=capture_next)
        self.assertFalse(list(self.folders()[0].glob("*.inflight")))
        capture_next.assert_not_called()
        worker = self.worker(first_window_cues=20, parallel_batches=1)
        self.assertTrue(worker.run_embedded_segment(src, continuation=False,
                                                    capture_next=capture_next).complete)
        capture_next.assert_not_called()
        self.assertEqual(len(self.provider.calls), 1)

    def test_parallel_pilot_still_only_calls_first_window(self):
        self.worker(first_window_cues=50, parallel_batches=3).run(
            handoff(410), max_new_windows=1)
        self.assertEqual([len(x) for x in self.provider.calls], [50])

    def test_many_cues_are_progressive_no_manual_batch_stepping(self):
        src = handoff(1761)
        final = self.worker().run(src)
        self.assertTrue(final.complete)
        self.assertEqual(final.total_count, 1761)
        self.assertEqual(final.translated_count, 1761)
        self.assertEqual(len(self.provider.calls), 15)
        self.assertEqual(len(parse_cues(final.payload, "srt")), 1761)
        self.assertTrue((self.folders()[0] / "vi-final.srt").is_file())


class CachedMultilingualSourceTests(unittest.TestCase):
    def test_language_handoff_and_legacy_en_identity(self):
        from cached_en_direct_handoff import CachedEnReceipt, prepare_local_translation_source
        raw = "1\n00:00:00,000 --> 00:00:01,000\nBonjour\n\n".encode("utf-8")
        sha = hashlib.sha256(raw).hexdigest()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source = root / "fixture.srt"
            source.write_bytes(raw)
            old = prepare_local_translation_source(CachedEnReceipt(source, sha, 1), private_root=root)
            self.assertEqual(old.media_key, "media." + hashlib.sha256(
                b"TTV-P2-LOCAL-TRANSLATION-ONLY-V1\x00" + sha.encode("ascii")).hexdigest())
            worker = AutomaticLean120Worker(state_root=root / "state", profile=PROFILE,
                                           glossary={}, runner=FakeAntigravity())
            keys = {old.media_key}
            jobs = {worker.job_fingerprint(old)}
            for lang in ("fr", "ko", "ja", "ru", "zh-Hant", "und"):
                receipt = CachedEnReceipt(source, sha, 1, language=lang)
                handoff = prepare_local_translation_source(receipt, private_root=root)
                self.assertEqual(handoff.source_language, lang)
                self.assertEqual(handoff.source_bytes, raw)
                self.assertEqual(handoff.cue_count, 1)
                self.assertNotIn(handoff.media_key, keys)
                self.assertNotIn(worker.job_fingerprint(handoff), jobs)
                keys.add(handoff.media_key)
                jobs.add(worker.job_fingerprint(handoff))
                self.assertEqual(handoff, prepare_local_translation_source(receipt, private_root=root))
            for bad in ("vi", "vie", "not a language", ""):
                with self.assertRaisesRegex(ValueError, "P2_CACHED_EN_RECEIPT_INVALID"):
                    prepare_local_translation_source(CachedEnReceipt(source, sha, 1, language=bad), private_root=root)
            with self.assertRaisesRegex(ValueError, "P2_CACHED_EN_SHA256_MISMATCH"):
                prepare_local_translation_source(CachedEnReceipt(source, "0" * 64, 1, language="fr"), private_root=root)

    def test_explicit_history_scope_bypasses_identical_completed_translation(self):
        from cached_en_direct_handoff import CachedEnReceipt, run_local_translation
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            raw = source_srt(1)
            file = root / "fixture.srt"
            file.write_bytes(raw)
            old = CachedEnReceipt(file, hashlib.sha256(raw).hexdigest(), 1)
            fresh = replace(old, history_scope="a" * 64)
            newer = replace(old, history_scope="b" * 64)
            provider = FakeAntigravity()
            worker = AutomaticLean120Worker(state_root=root / "state", profile=PROFILE,
                                           glossary={}, runner=provider)
            for receipt in (old, fresh, fresh, old, newer, newer):
                result = run_local_translation(receipt, private_root=root, worker=worker,
                                               cloud_upload_authorized=True)
                self.assertTrue(result.complete)
            self.assertEqual(provider.calls, [(1,), (1,), (1,)])
            from cached_en_direct_handoff import prepare_local_translation_source
            with self.assertRaisesRegex(ValueError, "P2_CACHED_EN_RECEIPT_INVALID"):
                prepare_local_translation_source(replace(old, history_scope="bad"), private_root=root)

    def test_multilingual_cached_source_translates_once_and_resumes(self):
        from cached_en_direct_handoff import CachedEnReceipt, run_local_translation
        raw = "1\n00:00:00,000 --> 00:00:01,000\nBonjour\n\n".encode("utf-8")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source = root / "fixture.srt"
            source.write_bytes(raw)
            receipt = CachedEnReceipt(source, hashlib.sha256(raw).hexdigest(), 1, language="fr")
            fake = FakeAntigravity()
            worker = AutomaticLean120Worker(state_root=root / "state", profile=PROFILE, glossary={}, runner=fake)
            first = run_local_translation(receipt, private_root=root, worker=worker, cloud_upload_authorized=True)
            second = run_local_translation(receipt, private_root=root, worker=worker, cloud_upload_authorized=True)
            self.assertTrue(first.complete)
            self.assertEqual(first.payload, second.payload)
            self.assertEqual(fake.calls, [(1,)])
            original = parse_cues(raw, "srt")[0]
            translated = parse_cues(first.payload, "srt")[0]
            self.assertEqual((original.number, original.start_ms, original.end_ms),
                             (translated.number, translated.start_ms, translated.end_ms))


if __name__ == "__main__":
    unittest.main()
