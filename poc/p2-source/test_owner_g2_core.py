"""Synthetic tests only: no provider, browser, network, TV or Windows side effects."""
import json
from pathlib import Path
import queue
import tempfile
import unittest
from unittest.mock import Mock

import sys
# Keep P2-SOURCE first: the historical discovery package has a same-named handoff module.
sys.path.append(str(Path(__file__).resolve().parent.parent / 'p2-sub-discovery'))
sys.path.append(str(Path(__file__).resolve().parent.parent / 'p2-aisub'))

from agy_owner_warm_session import OwnerAgyWarmSession, WarmSessionError, _source_page


class FakePipe:
    def __init__(self, owner):
        self.owner = owner
    def write(self, line):
        msg = json.loads(line)
        self.owner.messages.append(msg)
        n = len(self.owner.messages)
        for e in (self.owner.events if self.owner.events is not None else [
            {"event": "step_update", "step_update": {"tool_name": "call_mcp_tool",
                "tool_info": {"parameters": {"ToolName": "evaluate_script", "ServerName": "ttv-browser"}}}},
            {"event": "step_update", "step_update": {"tool_name": "call_mcp_tool",
                "tool_info": {"output": "fixture metadata"}}},
            {"event": "result", "result": {
                "conversation_id": self.owner.ids[n-1],
                "response": json.dumps({"turn": n})}},
        ]):
            self.owner.lines.put(json.dumps(e) + "\n")
    def flush(self):
        pass
    def close(self):
        self.owner.lines.put(None)


class FakeProcess:
    pid = 42
    def __init__(self, ids, events=None):
        self.events = events
        self.ids = ids
        self.messages = []
        self.lines = queue.Queue()
        self.stdin = FakePipe(self)
        self.stdout = self
        self.returncode = None
    def __iter__(self):
        while True:
            line = self.lines.get()
            if line is None:
                return
            yield line
    def poll(self):
        return self.returncode
    def wait(self, timeout):
        self.returncode = 0
        return 0


class WarmTests(unittest.TestCase):
    def test_two_turns_one_process_and_separate_logs(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            proc = FakeProcess(["conversation-A", "conversation-A"])
            launch = Mock(return_value=proc)
            with OwnerAgyWarmSession(ps="pwsh", env={}, root=root, popen=launch) as s:
                a = s.turn("first", root/"one")
                b = s.turn("second", root/"two")
                self.assertEqual(a.response, {"turn": 1})
                self.assertEqual(b.response, {"turn": 2})
                self.assertEqual(a.conversation_id, b.conversation_id)
                self.assertEqual(b.mcp_outcomes, 1)
            self.assertTrue(s.clean_exit)
            self.assertEqual(launch.call_count, 1)
            self.assertEqual(len(proc.messages), 2)
            self.assertIn("--input-format stream-json", launch.call_args.args[0][-1])
            self.assertTrue((root/"two"/"agy-stdout.jsonl").is_file())

    def test_conversation_drift_prevents_replay(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            proc = FakeProcess(["first", "other"])
            with OwnerAgyWarmSession(ps="pwsh", env={}, root=root, popen=Mock(return_value=proc)) as s:
                s.turn("first", root/"one")
                with self.assertRaisesRegex(WarmSessionError, "CONVERSATION_CHANGED"):
                    s.turn("second", root/"two")
                terminal = json.loads((root/"two"/"turn-terminal.json").read_text())
                self.assertEqual(terminal["reason"], "AGY_STREAM_CONVERSATION_CHANGED")
                with self.assertRaisesRegex(WarmSessionError, "NOT_READY"):
                    s.turn("third", root/"three")
            self.assertEqual(len(proc.messages), 2)

    def test_native_list_pages_prefix_and_ambiguity(self):
        host = "example.org"
        self.assertEqual(_source_page("1: Other https://other.example/\n2: Movie title - https://example.org/ [selected]", host), 2)
        self.assertEqual(_source_page("2: https://example.org/", host), 2)
        self.assertIsNone(_source_page("2: title https://example.org/\n3: title https://example.org/other", host))
        self.assertIsNone(_source_page("2: https://example.org/ https://other.example/", host))
        self.assertIsNone(_source_page("2: title https://example.org.evil.example/", host))
        self.assertIsNone(_source_page("2: title https://example.org@other.example/", host))
        self.assertIsNone(_source_page("2: title http://example.org/", host))

    def test_source_page_requires_fresh_matching_read(self):
        def outcome(tool, args, output):
            return {"event": "step_update", "step_update": {"tool_name": "call_mcp_tool",
                    "tool_info": {"parameters": {"ToolName": tool, "ServerName": "ttv-browser",
                                                  "Arguments": json.dumps(args)}, "output": output}}}
        for page_id, allowed in ((2, True), (3, False)):
            with self.subTest(page_id=page_id), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                events = [outcome("list_pages", {}, "1: OpenSubtitles https://www.opensubtitles.org/\n2: Movie title https://example.org/"),
                          outcome("evaluate_script", {"pageId": page_id}, "metadata"),
                          {"event": "result", "result": {"conversation_id": "A", "response": "{}"}}]
                proc = FakeProcess(["A"], events=events)
                with OwnerAgyWarmSession(ps="pwsh", env={}, root=root, popen=Mock(return_value=proc)) as session:
                    if allowed:
                        self.assertEqual(session.turn("query", root/"turn", source_host="example.org").mcp_outcomes, 2)
                    else:
                        with self.assertRaisesRegex(WarmSessionError, "SOURCE_PAGE_UNBOUND"):
                            session.turn("query", root/"turn", source_host="example.org")


class SessionPermissionTests(unittest.TestCase):
    def test_shared_agy_preflight_is_canonical(self):
        import owner_g2_support
        import translator_gateway
        self.assertIs(owner_g2_support.preflight_antigravity,
                      translator_gateway.preflight_antigravity)
        self.assertIs(owner_g2_support._validated_antigravity_alias,
                      translator_gateway._validated_antigravity_alias)

    def test_movie_dialog_permission_is_scoped_and_respects_restrictions(self):
        from owner_g2_support import _session_settings
        grant = "mcp(ttv-browser/handle_dialog)"
        for port, restriction in ((9556, None), (9555, None),
                                  (9556, "deny"), (9556, "ask")):
            with self.subTest(port=port, restriction=restriction), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                home = root / "home"
                run = root / "run"
                run.mkdir()
                primary = home / ".gemini/antigravity-cli/settings.json"
                primary.parent.mkdir(parents=True)
                original = {"permissions": {"allow": ["command(git)"], "deny": [], "ask": []}}
                if restriction:
                    original["permissions"][restriction].append(grant)
                raw = json.dumps(original)
                primary.write_text(raw, encoding="utf-8")
                cfg = json.loads(_session_settings(run, home, browser_port=port).read_text())
                rules = cfg["permissions"]
                self.assertEqual(grant in rules["allow"], port == 9556 and restriction is None)
                self.assertEqual(rules["deny"], original["permissions"]["deny"])
                self.assertEqual(rules["ask"], original["permissions"]["ask"])
                self.assertIn("command(git)", rules["allow"])
                self.assertNotIn("mcp(ttv-browser/*)", rules["allow"])
                self.assertEqual(primary.read_text(encoding="utf-8"), raw)


if __name__ == "__main__":
    unittest.main()
