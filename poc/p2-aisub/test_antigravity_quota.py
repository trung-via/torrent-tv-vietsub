"""Synthetic exact AGY quota evidence and no-prompt CLI checks."""
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from antigravity_quota import NEON, SONNET, _quota_choice, quota_choice
from translator_gateway import _QuotaProcessContext, quota_process_context


MODELS = (f"{NEON}\tGemini Neon (Low)\n"
          f"{SONNET}\tClaude Sonnet 5.5 (Medium)\n")
NOW = datetime(2026, 12, 19, tzinfo=timezone.utc)
RESET = "2026-12-21T04:00:00Z"


def payload(neon, sonnet):
    def group(name, family, key, values):
        return {"name": name, "description": "Models within this group: " + family,
                "buckets": [{"id": key + "-" + window, "window": window,
                             "remaining_fraction": value, "reset_time": RESET}
                            for window, value in zip(("weekly", "5h"), values)]}
    return {"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": [
        group("Gemini Models", "Gemini Neon", "gemini", neon),
        group("Claude and GPT models", "Claude Sonnet 5.5", "3p", sonnet),
    ]}}}


class AntigravityQuotaTests(unittest.TestCase):
    def setUp(self):
        self.tmp = TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_quota_requires_exact_active_windows(self):
        cases = [
            ((0, 1), (1, 1), SONNET), ((1, 0), (0.01, 1), SONNET),
            ((0.006176, 1), (1, 1), NEON), ((1, 1), (0, 0), NEON),
            ((0, 1), (0.99, 0), "BOTH_EXHAUSTED"), ((0, 1), (0, 1), "BOTH_EXHAUSTED"),
            ((False, 1), (1, 1), None), ((-0.1, 1), (1, 1), None),
        ]
        for neon, sonnet, choice in cases:
            with self.subTest(neon=neon, sonnet=sonnet):
                self.assertEqual(_quota_choice(MODELS, payload(neon, sonnet), NOW), choice)

    def test_stale_duplicate_and_missing_evidence(self):
        proof = payload((0, 1), (1, 1))
        groups = proof["command"]["data"]["groups"]
        groups[0]["buckets"][0]["reset_time"] = "2026-12-18T04:00:00Z"
        self.assertIsNone(_quota_choice(MODELS, proof, NOW))
        groups[0]["buckets"][0]["reset_time"] = RESET
        self.assertIsNone(_quota_choice(MODELS + MODELS, proof, NOW))
        groups.append(groups[0])
        self.assertIsNone(_quota_choice(MODELS, proof, NOW))
        del groups[1:]
        self.assertEqual(_quota_choice(MODELS, proof, NOW),
                         "PRIMARY_EXHAUSTED_ALTERNATE_UNVERIFIED")
        self.assertIsNone(_quota_choice(MODELS.replace(f"{NEON}\t", "other\t"), proof, NOW))

    def test_metadata_passes_same_explicit_settings_with_no_prompt_and_empty_cwd(self):
        settings = self.root / "settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("agy.exe", settings, {"OWNER_ONLY": "1"}, settings.read_bytes())
        commands, dirs = [], []
        def runner(cmd, **kw):
            commands.append(cmd)
            dirs.append(kw["cwd"])
            self.assertEqual(kw["stdin"], subprocess.DEVNULL)
            self.assertNotEqual(kw["cwd"], settings.parent)
            self.assertEqual(list(kw["cwd"].iterdir()), [])
            self.assertEqual(kw["env"], context.env)
            self.assertNotIn("--prompt", cmd)
            self.assertNotIn("-p", cmd)
            data = MODELS if cmd[-1] == "models" else json.dumps(payload((0, 1), (1, 1)))
            return subprocess.CompletedProcess(cmd, 0, data.encode())
        self.assertEqual(quota_choice(context, runner=runner, now=NOW), SONNET)
        self.assertEqual(dirs[0], dirs[1])
        self.assertFalse(dirs[0].exists())
        self.assertEqual(commands, [["agy.exe", "--settings", str(settings), "models"],
                                    ["agy.exe", "--settings", str(settings), "usage", "--json"]])

    def test_metadata_changed_settings_stops_before_second_process(self):
        settings = self.root / "settings.json"
        settings.write_text('{"useG1Credits":false}', encoding="utf-8")
        context = _QuotaProcessContext("agy.exe", settings, {}, settings.read_bytes())
        calls = []
        def runner(cmd, **kw):
            calls.append(cmd)
            settings.write_text('{"useG1Credits":true}', encoding="utf-8")
            return subprocess.CompletedProcess(cmd, 0, MODELS.encode())
        self.assertIsNone(quota_choice(context, runner=runner, now=NOW))
        self.assertEqual(len(calls), 1)

    def test_settings_projection_preserves_user_settings_and_disables_credits(self):
        root = self.root / ".gemini" / "antigravity-cli"
        root.mkdir(parents=True)
        installed = root / "settings.json"
        installed.write_text('{"auth":{"type":"oauth-personal"},"toolPermission":"deny"}',
                             encoding="utf-8")
        original = installed.read_bytes()
        with patch.dict(os.environ, {"USERPROFILE": str(self.root), "GEMINI_API_KEY": "test-only"}), \
                patch("translator_gateway.preflight_antigravity", return_value="agy.exe"):
            with quota_process_context() as admitted:
                self.assertNotEqual(admitted.settings, installed)
                self.assertEqual(json.loads(admitted.settings.read_bytes()), {
                    "auth": {"type": "oauth-personal"}, "toolPermission": "deny", "useG1Credits": False})
                self.assertNotIn("GEMINI_API_KEY", admitted.env)
                self.assertEqual(installed.read_bytes(), original)
        self.assertFalse(admitted.settings.exists())
        self.assertEqual(installed.read_bytes(), original)

    def test_explicit_credits_or_unverified_auth_never_prepare_route(self):
        cases = [
            ('{"useG1Credits":true}', "CREDITS_NOT_DISABLED"),
            ('{"useG1Credits":true,"useG1Credits":false}', "SETTINGS_UNVERIFIED"),
            ('{"modelProvider":"gemini"}', "SETTINGS_UNVERIFIED"),
            ('{"auth":{"type":"adc"}}', "SETTINGS_UNVERIFIED"),
        ]
        root = self.root / ".gemini" / "antigravity-cli"
        root.mkdir(parents=True)
        for sample, reason in cases:
            with self.subTest(reason=reason):
                (root / "settings.json").write_text(sample, encoding="utf-8")
                with patch.dict(os.environ, {"USERPROFILE": str(self.root)}), \
                        patch("translator_gateway.preflight_antigravity", return_value="agy.exe"):
                    with self.assertRaisesRegex(ValueError, reason):
                        with quota_process_context():
                            self.fail("unsafe isolated settings admitted")
