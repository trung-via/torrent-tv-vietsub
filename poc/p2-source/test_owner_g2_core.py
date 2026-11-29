"""Synthetic tests only: no provider, browser, network, TV or Windows side effects."""
import io
import os
from types import SimpleNamespace
import json
from pathlib import Path
import queue
import tempfile
import unittest
from unittest.mock import patch, Mock

import sys
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'p2-sub-discovery'))

from agy_owner_warm_session import OwnerAgyWarmSession, WarmSessionError, _source_page
from owner_g2_discovery import MovieQuery, _metadata, discover_movie_batch, G2BatchReview, TURN_SECONDS, _selected_metadata, _prompt, review_cold_selection, prepare_cold_selection_output, prepare_cold_snapshot_output, prepare_cold_captured_output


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

    def test_authorized_selection_is_exact_top_release_and_observed_locator(self):
        with tempfile.TemporaryDirectory() as d:
            trace = Path(d)/"agy-stdout.jsonl"
            q = MovieQuery("Licensed fixture", 2026, select_release=True, media_authorized=True, play=True)
            def event(params=None, output=None):
                info = {"parameters": params} if params else {"output": output}
                return {"step_update": {"tool_name": "call_mcp_tool", "tool_info": info}}
            def row(name, seeds, resolution="1080p", size=8000, h="a", title="Licensed fixture"):
                return {"title":title,"year":2026,"resolution":resolution,
                        "size_mb":size,"seeds":seeds,"release_name":name,
                        "link":"magnet:?xt=urn:btih:"+h*40}
            exact=row("Exact",9,h="a")
            large=row("Large",100,size=20000,h="b")
            lower=row("Lower",900,"720p",h="c")
            higher=row("Higher",999,"2160p",h="d")
            wrong=row("Wrong",9999,h="e",title="Other film")
            unknown=row("Unknown",None,None,None,h="f")
            def decide(rows, observed=None, status="MATCH_FOUND"):
                observed=rows if observed is None else observed
                events=[
                    event({"ToolName":"list_pages","ServerName":"ttv-browser"}),
                    event(output="1: https://example.org/releases"),
                    event({"ToolName":"evaluate_script","ServerName":"ttv-browser","Arguments":{"pageId":1}}),
                    event(output=json.dumps([{"release_name":x["release_name"],"link":x["link"]} for x in observed])),
                ]
                trace.write_text("\n".join(json.dumps(e) for e in events),encoding="utf-8")
                payload={"request_id":"turn","status":status,"candidates":rows,
                         "selected":{"release_name":"Exact","link":exact["link"]}}
                return _selected_metadata(payload,q,"turn","example.org",trace)
            result=decide([exact,large,lower,higher,wrong])
            self.assertEqual(result["status"],"SELECTION_READY")
            # Approved preference: 1080p/4K share the preferred class; higher seeds win.
            self.assertEqual(result["release_name"],"Higher")
            self.assertTrue(result["quality_fallback"])  # differs from the exact requested 1080p
            result=decide([lower,higher,unknown,wrong])
            self.assertEqual(result["release_name"],"Higher")
            self.assertTrue(result["quality_fallback"])
            result=decide([exact,large,lower,wrong])
            self.assertEqual(result["release_name"],"Large")
            self.assertFalse(result["quality_fallback"])
            result=decide([lower,unknown,wrong])
            self.assertEqual(result["release_name"],"Lower")
            self.assertTrue(result["quality_fallback"])
            self.assertEqual(decide([unknown])["release_name"],"Unknown")
            tied=row("Tied.preferred",100,h="1")
            self.assertEqual(decide([large,tied])["release_name"],"Tied.preferred")
            self.assertEqual(decide([exact],status="NO_MATCH")["release_name"],"Exact")
            self.assertEqual(decide([large,exact],observed=[exact])["release_name"],"Exact")
            self.assertEqual(decide([large,lower],observed=[lower])["release_name"],"Lower")
            self.assertEqual(decide([wrong])["status"],"NO_EXACT_MATCH_REPORTED")
            # Native Sintel failure: source lists exact film and locator, year null.
            from dataclasses import replace
            missing = dict(exact, year=None)
            self.assertEqual(decide([missing])["status"],"NO_EXACT_MATCH_REPORTED")
            q = replace(q, verified_release_hash="a"*40)
            accepted = decide([missing])
            self.assertEqual(accepted["status"],"SELECTION_READY")
            self.assertEqual(accepted["identity_evidence"],"TRUSTED_RELEASE_HASH")
            # Native snapshot: exact title and locator in the same bound read,
            # with no release_name/link JSON object.
            def plain(text, page=1, host="example.org"):
                events=[
                    event({"ToolName":"list_pages","ServerName":"ttv-browser"}),
                    event(output="1: https://"+host+"/releases"),
                    event({"ToolName":"take_snapshot","ServerName":"ttv-browser","Arguments":{"pageId":page}}),
                    event(output=text),
                ]
                trace.write_text("\n".join(json.dumps(e) for e in events),encoding="utf-8")
                payload={"request_id":"turn","status":"MATCH_FOUND","candidates":[missing],
                         "selected":{"release_name":"Exact","link":exact["link"]}}
                return _selected_metadata(payload,q,"turn","example.org",trace)
            snapshot="row Exact\n  link "+exact["link"]
            self.assertEqual(plain(snapshot)["status"],"SELECTION_READY")
            self.assertEqual(plain(snapshot,page=2)["status"],"SELECTED_LOCATOR_UNVERIFIED")
            self.assertEqual(plain(snapshot,host="other.org")["status"],"SELECTED_LOCATOR_UNVERIFIED")
            self.assertEqual(plain("row Exact")["status"],"SELECTED_LOCATOR_UNVERIFIED")
            self.assertEqual(plain("row Other\n  link "+exact["link"])["status"],"SELECTED_LOCATOR_UNVERIFIED")
            self.assertEqual(plain("row Exact\n  link "+large["link"])["status"],"SELECTED_LOCATOR_UNVERIFIED")
            self.assertEqual(decide([dict(missing, year=2025)])["status"],"NO_EXACT_MATCH_REPORTED")
            self.assertEqual(decide([dict(missing, title="Other film")])["status"],"NO_EXACT_MATCH_REPORTED")
            q = replace(q, verified_release_hash="b"*40)
            self.assertEqual(decide([missing])["status"],"NO_EXACT_MATCH_REPORTED")
            self.assertNotIn("b"*40, _prompt(q,"https://example.org","turn"))
            self.assertEqual(decide([exact],observed=[])["status"],"SELECTED_LOCATOR_UNVERIFIED")
            self.assertEqual(decide([exact],status="ACCESS_BLOCKED")["status"],"ACCESS_BLOCKED")
            self.assertIn("Never reject an exact-film release solely", _prompt(q,"https://example.org","turn"))


    def test_cold_selection_reuses_authorized_selector_with_single_final(self):
        with tempfile.TemporaryDirectory() as d:
            trace = Path(d) / "cold.jsonl"
            q = MovieQuery("Synthetic licensed fixture", 2026,
                           select_release=True, media_authorized=True)
            def row(name, seeds, resolution="1080p", title=q.title):
                return {"title": title, "year": 2026, "resolution": resolution,
                        "size_mb": 8000, "seeds": seeds, "release_name": name,
                        "link": "magnet:?xt=urn:btih:" + name[0].lower()*40}
            low = row("A", 10)
            best = row("B", 90, "2160p")
            other = row("C", 900, title="Different synthetic fixture")
            unobserved = row("D", 999)
            rows = [low, best, other, unobserved]
            def write(status="MATCH_FOUND", request="cold", duplicate=False, nomination=low):
                payload = {"request_id": request, "status": status,
                           "candidates": rows, "selected": nomination}
                def event(info):
                    return {"step_update": {"tool_name": "call_mcp_tool", "tool_info": info}}
                events = [
                    event({"parameters": {"ToolName": "list_pages", "ServerName": "ttv-browser"}}),
                    event({"output": "1: https://example.org/releases"}),
                    event({"parameters": {"ToolName": "evaluate_script",
                                          "ServerName": "ttv-browser",
                                          "Arguments": {"pageId": 1}}}),
                    event({"output": json.dumps([low, best, other])}),
                    {"event": "result", "result": {"response": json.dumps(payload)}},
                ]
                if duplicate:
                    events.append(events[-1])
                trace.write_text("\n".join(json.dumps(e) for e in events), encoding="utf-8")
            def review(**kw):
                return review_cold_selection(trace, q, "cold",
                    **{"source_url": "https://example.org", "authorized_source": True,
                       "process_state": "EXITED", **kw})
            write()
            result = review()
            self.assertEqual(result["status"], "SELECTION_READY")
            self.assertEqual(result["release_name"], "B")
            self.assertEqual(result["cold_review"], {"reported_count": 4,
                "exact_identity_count": 3, "model_nomination_matches_owner": False,
                "candidate_dispositions": [
                    {"index": 0, "metadata_identity": "MATCH"},
                    {"index": 1, "metadata_identity": "MATCH"},
                    {"index": 2, "metadata_identity": "MISMATCH"},
                    {"index": 3, "metadata_identity": "MATCH"}]})
            self.assertEqual(result["selection"]["expected_hash"], "b"*40)
            # Same label, distinct synthetic identity must not count as agreement.
            write(nomination=dict(best, link=low["link"]))
            self.assertFalse(review()["cold_review"]["model_nomination_matches_owner"])
            write(nomination=best)
            self.assertTrue(review()["cold_review"]["model_nomination_matches_owner"])
            write()
            with self.assertRaisesRegex(ValueError, "AUTHORITY_REQUIRED"):
                review(authorized_source=False)
            with self.assertRaisesRegex(WarmSessionError, "PROCESS_UNVERIFIED"):
                review(process_state="TIMEOUT")
            write(status="ACCESS_BLOCKED")
            self.assertNotIn("selection", review())
            write(status="NO_MATCH")
            self.assertNotIn("selection", review())
            write(request="other")
            with self.assertRaisesRegex(WarmSessionError, "REQUEST_MISMATCH"):
                review()
            write(duplicate=True)
            with self.assertRaisesRegex(WarmSessionError, "FINAL_AMBIGUOUS"):
                review()

    def test_cold_output_consumed_by_existing_g22_reader_offline(self):
        # Invented fixture only. Exercise the real reader with a fake transport.
        from owner_movie_handoff import handoff_private_request

        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            trace = root / "cold.jsonl"
            request_id = "1" * 32
            q = MovieQuery("Synthetic licensed fixture", 2026,
                           select_release=True, media_authorized=True)
            row = {"title": q.title, "year": 2026, "resolution": "1080p",
                   "size_mb": 8000, "seeds": 5, "release_name": "Fixture",
                   "link": "magnet:?xt=urn:btih:" + "a" * 40}

            def write(status="MATCH_FOUND"):
                payload = {"request_id": request_id, "status": status,
                           "candidates": [row], "selected": row}
                def event(info):
                    return {"step_update": {"tool_name": "call_mcp_tool", "tool_info": info}}
                events = [
                    event({"parameters": {"ToolName": "list_pages", "ServerName": "ttv-browser"}}),
                    event({"output": "1: https://example.org/fixture"}),
                    event({"parameters": {"ToolName": "evaluate_script",
                                          "ServerName": "ttv-browser",
                                          "Arguments": {"pageId": 1}}}),
                    event({"output": json.dumps([row])}),
                    {"event": "result", "result": {"response": json.dumps(payload)}},
                ]
                trace.write_text("\n".join(json.dumps(e) for e in events), encoding="utf-8")

            def prepare(**kw):
                return prepare_cold_selection_output(
                    trace, q, request_id,
                    **{"source_url": "https://example.org", "authorized_source": True,
                       "process_state": "EXITED", **kw})

            write()
            review, data = prepare()
            self.assertEqual(review["status"], "SELECTION_READY")
            self.assertEqual(data, prepare()[1])
            payload = json.loads(data)
            self.assertEqual(payload["selection"], review["selection"])
            self.assertFalse(payload["play"])
            self.assertEqual(payload["request_id"], request_id)
            self.assertEqual(list(root.glob("*.selected.json")), [])

            # Test-owned temporary directory only. Existing G2.2 consumer reads
            # the exact bytes produced by the adapter, with no network or add.
            (root / ("g2-" + request_id + ".selected.json")).write_bytes(data)
            def post(body, timeout):
                if body["action"] == "list":
                    return [{"hash": "a" * 40}]
                if body["action"] == "get":
                    return {"hash": "a" * 40,
                            "file_stats": [{"id": 1, "path": "fixture.mp4"}]}
                self.fail("unexpected media action")
            transport = Mock(side_effect=post)
            self.assertEqual(handoff_private_request(root, request_id, post=transport),
                             "LIBRARY_READY")
            self.assertEqual([c.args[0]["action"] for c in transport.call_args_list],
                             ["list", "get"])
            receipt = json.loads((root / ("g2-" + request_id + ".library.json")).read_bytes())
            self.assertFalse(receipt["play"])
            self.assertEqual(receipt["file_id"], 1)
            for status in ("NO_MATCH", "ACCESS_BLOCKED", "UNKNOWN"):
                write(status)
                review, data = prepare()
                self.assertEqual(review["status"], status)
                self.assertIsNone(data)
            write()
            with self.assertRaisesRegex(ValueError, "AUTHORITY_REQUIRED"):
                prepare(authorized_source=False)
            with self.assertRaisesRegex(WarmSessionError, "PROCESS_UNVERIFIED"):
                prepare(process_state="TIMEOUT")

    def test_cold_snapshot_output_reuses_existing_contract(self):
        # Invented authorized fixture; no network, provider or playback.
        with tempfile.TemporaryDirectory() as d:
            trace = Path(d) / "cold.jsonl"
            request_id = "2" * 32
            q = MovieQuery("Synthetic licensed fixture", 2026,
                           select_release=True, media_authorized=True)
            row = {"title": q.title, "year": 2026, "resolution": "1080p",
                   "size_mb": 8000, "seeds": 5, "release_name": "Fixture",
                   "link": "magnet:?xt=urn:btih:" + "a" * 40}
            payload = {"request_id": request_id, "status": "MATCH_FOUND",
                       "candidates": [row]}
            def event(info):
                return {"step_update": {"tool_name": "call_mcp_tool", "tool_info": info}}
            def write(answer, duplicate=False, observed=True):
                events = [
                    event({"parameters": {"ToolName": "list_pages", "ServerName": "ttv-browser"}}),
                    event({"output": "1: https://example.org/fixture"}),
                    event({"parameters": {"ToolName": "evaluate_script",
                                          "ServerName": "ttv-browser",
                                          "Arguments": {"pageId": 1}}}),
                    event({"output": json.dumps([row] if observed else [])}),
                    {"event": "result", "result": {"response": answer}},
                ]
                if duplicate:
                    events.append(events[-1])
                trace.write_text("\n".join(json.dumps(e) for e in events), encoding="utf-8")
            kw = {"source_url": "https://example.org", "authorized_source": True,
                  "process_state": "EXITED"}
            write(json.dumps(payload))
            _, reference = prepare_cold_selection_output(trace, q, request_id, **kw)
            write("SNAPSHOT_RECEIVED")
            def prepare(snapshot=payload, **overrides):
                return prepare_cold_snapshot_output(
                    trace, q, request_id, snapshot=snapshot, **{**kw, **overrides})
            review, data = prepare()
            self.assertEqual(review["status"], "SELECTION_READY")
            self.assertEqual(data, reference)
            self.assertIsNone(review["cold_review"]["model_nomination_matches_owner"])
            self.assertIsNotNone(data)
            self.assertEqual(list(Path(d).glob("*.selected.json")), [])
            for status in ("NO_MATCH", "ACCESS_BLOCKED", "UNKNOWN"):
                result, output = prepare(dict(payload, status=status))
                self.assertEqual(result["status"], status)
                self.assertIsNone(output)
            with self.assertRaisesRegex(WarmSessionError, "REQUEST_MISMATCH"):
                prepare(dict(payload, request_id="other"))
            with self.assertRaisesRegex(WarmSessionError, "SNAPSHOT_INVALID"):
                prepare(None)
            with self.assertRaisesRegex(ValueError, "AUTHORITY_REQUIRED"):
                prepare(authorized_source=False)
            with self.assertRaisesRegex(WarmSessionError, "PROCESS_UNVERIFIED"):
                prepare(process_state="TIMEOUT")
            write("SNAPSHOT_RECEIVED", observed=False)
            self.assertIsNone(prepare()[1])
            write("SNAPSHOT_RECEIVED", duplicate=True)
            with self.assertRaisesRegex(WarmSessionError, "FINAL_AMBIGUOUS"):
                prepare()
            write("unverified")
            with self.assertRaisesRegex(WarmSessionError, "ACK_INVALID"):
                prepare()

    def test_cold_capture_producer_artifacts_reach_snapshot_consumer(self):
        # Local synthetic metadata producer, no media locator or network.
        import subprocess

        with tempfile.TemporaryDirectory() as d:
            run = Path(d)
            request_id = "3" * 32
            q = MovieQuery("Synthetic licensed fixture", 2026,
                           select_release=True, media_authorized=True)
            payload = {"request_id": request_id, "status": "MATCH_FOUND",
                       "candidates": [{"title": q.title, "year": q.year,
                                       "resolution": "1080p", "size_mb": 8000,
                                       "seeds": 5}]}
            # Stand-in for the capture writer, launched as a real child process.
            # The reader receives its observed exit code, not a model claim.
            producer = (
                "import json, pathlib, sys\n"
                "root=pathlib.Path(sys.argv[1])\n"
                "(root/'captured-snapshot.json').write_text(sys.argv[2], encoding='utf-8')\n"
                "(root/'agy-stdout.jsonl').write_text(json.dumps("
                "{'event':'result','result':{'response':'SNAPSHOT_RECEIVED'}}), encoding='utf-8')\n"
            )
            proc = subprocess.run([sys.executable, "-I", "-c", producer,
                                   str(run), json.dumps(payload)], check=False)
            def prepare(**kw):
                return prepare_cold_captured_output(
                    run, q, request_id,
                    **{"source_url": "https://example.org", "authorized_source": True,
                       "process_exit_code": proc.returncode, **kw})
            review, output = prepare()
            self.assertEqual(review["status"], "SELECTED_LOCATOR_UNVERIFIED")
            self.assertEqual(review["candidates"][0]["title"], q.title)
            self.assertIsNone(output)
            self.assertEqual(list(run.glob("*.selected.json")), [])
            with self.assertRaisesRegex(WarmSessionError, "PROCESS_UNVERIFIED"):
                prepare(process_exit_code=1)
            capture = run / "captured-snapshot.json"
            capture.write_text(json.dumps(dict(payload, request_id="other")), encoding="utf-8")
            with self.assertRaisesRegex(WarmSessionError, "REQUEST_MISMATCH"):
                prepare()
            capture.unlink()
            with self.assertRaisesRegex(WarmSessionError, "CAPTURE_INVALID"):
                prepare()
            capture.write_text("{", encoding="utf-8")
            with self.assertRaisesRegex(WarmSessionError, "CAPTURE_INVALID"):
                prepare()

    def test_fresh_cold_metadata_capture_boundary(self):
        # Generic local fixture; no discovery, locator or media actions.
        from owner_g2_discovery import run_cold_metadata_capture
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            request_id = "4" * 32
            q = MovieQuery("Synthetic licensed fixture", 2026)
            def producer(run):
                self.assertEqual(list(run.iterdir()), [])
                payload = {"request_id": request_id, "status": "MATCH_FOUND",
                           "candidates": [{"title": q.title, "year": q.year}]}
                (run / "captured-snapshot.json").write_text(json.dumps(payload), encoding="utf-8")
                (run / "agy-stdout.jsonl").write_text(json.dumps(
                    {"event": "result", "result": {"response": "SNAPSHOT_RECEIVED"}}),
                    encoding="utf-8")
                return 0
            capture = Mock(side_effect=producer)
            result = run_cold_metadata_capture(root, q, request_id, capture=capture)
            self.assertEqual(result["status"], "MATCH_FOUND")
            self.assertEqual(result["candidates"][0]["title"], q.title)
            self.assertNotIn("selection", result)
            self.assertEqual(list(root.rglob("*.selected.json")), [])
            with self.assertRaises(FileExistsError):
                run_cold_metadata_capture(root, q, request_id, capture=capture)
            self.assertEqual(capture.call_count, 1)
            with self.assertRaisesRegex(WarmSessionError, "PROCESS_UNVERIFIED"):
                run_cold_metadata_capture(root, q, "5" * 32, capture=lambda _: 1)
            with self.assertRaisesRegex(ValueError, "METADATA_ONLY_REQUIRED"):
                run_cold_metadata_capture(root, MovieQuery(q.title, q.year, select_release=True,
                                          media_authorized=True), "6" * 32, capture=capture)
            self.assertEqual(capture.call_count, 1)

    def test_cold_metadata_negative_final_is_not_a_snapshot(self):
        from owner_g2_discovery import run_cold_metadata_capture
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            q = MovieQuery("Synthetic licensed fixture", 2026)
            def capture(final, contradictory=False):
                def run(path):
                    (path / "agy-stdout.jsonl").write_text(json.dumps(
                        {"event": "result", "result": {"response": final}}),
                        encoding="utf-8")
                    if contradictory:
                        (path / "captured-snapshot.json").write_text("{}", encoding="utf-8")
                    return 0
                return run
            result = run_cold_metadata_capture(root, q, "a"*32, capture=capture("UNKNOWN"))
            self.assertEqual(result, {"status": "UNKNOWN", "candidates": [],
                                      "evidence": "NO_STRUCTURED_SNAPSHOT"})
            self.assertFalse((root / ("a"*32) / "captured-snapshot.json").exists())
            with self.assertRaisesRegex(WarmSessionError, "SNAPSHOT_CONTRADICTORY"):
                run_cold_metadata_capture(root, q, "b"*32,
                                          capture=capture("UNKNOWN", True))
            with self.assertRaisesRegex(WarmSessionError, "CAPTURE_INVALID"):
                run_cold_metadata_capture(root, q, "c"*32,
                                          capture=capture("SNAPSHOT_RECEIVED"))

    def test_cold_metadata_structured_outcome_formats(self):
        from owner_g2_discovery import _decode_cold_metadata_outcome
        payload = {"request_id": "a"*32, "status": "UNKNOWN", "candidates": []}
        raw = json.dumps(payload)
        fence = "\x60"*3
        envelope = {"content": [{"type": "text", "text": raw}]}
        wrapper = "Script ran on page and returned:\n"+fence+"json\n"+raw+"\n"+fence
        for value in (payload, raw, fence+"json\n"+raw+"\n"+fence,
                      envelope, json.dumps(envelope), wrapper,
                      {"content": [{"type": "text", "text": wrapper}]}):
            self.assertEqual(_decode_cold_metadata_outcome(value), payload)
        for value in ("prefix "+raw, raw+" suffix", wrapper+"\nextra",
                      "Script ran on page and returned: "+raw, {"content": [
                      {"type": "text", "text": raw}, {"type": "text", "text": raw}]},
                      {"content": [{"type": "image", "text": raw}]}):
            self.assertIsNone(_decode_cold_metadata_outcome(value))

    def test_owner_cold_metadata_actual_entrypoint_uses_capture(self):
        # Entire normal discovery entrypoint, with fake local browser/CLI.
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            profile = root / "CDP9556MovieProfile"
            profile.mkdir()
            baseline = {"id": "a"*32, "url": "about:blank", "type": "page"}
            task = {"id": "b"*32, "url": "https://example.org/fixture", "type": "page"}
            pages = [baseline]
            def open_cdp(request, timeout):
                url = request.full_url
                self.assertTrue(url.startswith("http://127.0.0.1:9556/"))
                if "/json/version" in url:
                    value = {"Browser": "Chrome/1", "webSocketDebuggerUrl":
                             "ws://127.0.0.1:9556/devtools/browser/fixture"}
                elif "/json/list" in url:
                    value = pages
                elif "/json/new?" in url:
                    pages.append(task)
                    value = task
                elif "/json/close/" in url:
                    pages.remove(task)
                    value = {}
                else:
                    self.fail("unexpected CDP request")
                return io.BytesIO(json.dumps(value).encode())
            def write(path, payload):
                Path(path).write_text(json.dumps(payload), encoding="utf-8")
            def settings(run, home, browser_port):
                self.assertEqual(browser_port, 9556)
                path = run / "session-settings.json"
                write(path, {})
                return path
            support = SimpleNamespace(_ensure_browser_listener=Mock(), _session_settings=settings,
                                      _write=write, preflight_antigravity=lambda: "agy",
                                      _validated_antigravity_alias=lambda *_: "fixture-model")
            q = MovieQuery("Synthetic licensed fixture", 2026)
            def cold_process(args, *, env, cwd, stdout, stderr, check):
                request_id = Path(env["TTV_AGY_PROMPT"]).parent.name
                payload = {"request_id": request_id, "status": "MATCH_FOUND",
                           "candidates": [{"title": q.title, "year": q.year}]}
                def event(info):
                    return {"step_update": {"tool_name": "call_mcp_tool", "tool_info": info}}
                events = [
                    event({"parameters": {"ToolName": "list_pages", "ServerName": "ttv-browser"}}),
                    event({"output": "1: https://example.org/fixture"}),
                    event({"parameters": {"ToolName": "evaluate_script", "ServerName": "ttv-browser",
                                          "Arguments": {"pageId": 1}}}),
                    event({"output": json.dumps(payload)}),
                    {"event": "result", "result": {"response": "SNAPSHOT_RECEIVED"}},
                ]
                stdout.write("\n".join(json.dumps(e) for e in events))
                return SimpleNamespace(returncode=0)
            cold = Mock(side_effect=cold_process)
            warm = Mock(side_effect=AssertionError("warm session not expected"))
            with patch("owner_g2_discovery.os", SimpleNamespace(name="nt", environ={}, fsync=os.fsync)), \
                 patch("owner_g2_discovery.shutil.which", return_value="pwsh"), \
                 patch("owner_g2_discovery.build_opener", return_value=SimpleNamespace(open=open_cdp)), \
                 patch.dict(sys.modules, {"owner_g2_support": support}), \
                 patch("subprocess.run", cold):
                rows = discover_movie_batch(profile, [q], root/"cache",
                            source_url="https://example.org/fixture", authorized_source=True,
                            session_factory=warm, owner_request_id="7"*32,
                            browser_port=9556, cold_metadata=True)
            support._ensure_browser_listener.assert_called_once_with("pwsh", profile, 9556)
            self.assertEqual(rows[0]["status"], "MATCH_FOUND")
            self.assertEqual(rows[0]["candidates"][0]["title"], q.title)
            self.assertNotIn("selection", rows[0])
            self.assertEqual(cold.call_count, 1)
            warm.assert_not_called()
            self.assertEqual(pages, [baseline])
            self.assertEqual(len(list(root.rglob("captured-snapshot.json"))), 1)
            self.assertEqual(len(list(root.rglob("completed.json"))), 1)

    def test_owner_g2_routes_v3_through_existing_inbox_and_movie_lane(self):
        from owner_g2_inbox import bind_owner_g2, enqueue_g2_metadata, poll_owner_g2_idle
        from threading import Lock
        from dataclasses import asdict
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            runner = SimpleNamespace(profile=root/"CDP9555Profile", _browser_lock=Lock())
            factory = SimpleNamespace()
            q = MovieQuery("Synthetic licensed fixture", 2026)
            rid = "8"*32
            doc = {"schema": "TTV-OWNER-G2-METADATA-V1", "request_id": rid,
                   "source_url": "https://example.org/fixture", "authorized_source": True,
                   "queries": [asdict(q)]}
            enqueue_g2_metadata(owner_root=root, request=doc)
            handoff = Mock(side_effect=AssertionError("metadata cannot hand off"))
            def discover(profile, queries, cache_root, **kwargs):
                self.assertFalse(runner._browser_lock.locked())
                self.assertEqual(profile, root/"CDP9556MovieProfile")
                self.assertEqual(cache_root, root/"cache"/"movie-discovery")
                self.assertEqual(kwargs["browser_port"], 9556)
                self.assertEqual(kwargs["owner_request_id"], rid)
                self.assertEqual(tuple(queries), (q,))
                self.assertTrue(kwargs["cold_metadata"])
                return [{"status": "MATCH_FOUND", "candidates": []}]
            with patch("owner_g2_discovery.discover_movie_batch", side_effect=discover) as call:
                bind_owner_g2(factory, runner)
                args = dict(factory=factory, owner_root=root, cache_root=root/"cache",
                            submit=lambda work: work(), handoff=handoff, emit=lambda _: None)
                self.assertEqual(poll_owner_g2_idle(active={object()}, **args), 0)
                call.assert_not_called()
                self.assertEqual(poll_owner_g2_idle(active=set(), **args), 1)
                self.assertEqual(poll_owner_g2_idle(active=set(), **args), 0)
                call.assert_called_once()
                handoff.assert_not_called()
            receipt = json.loads((root/"inbox"/("g2-"+rid+".receipt.json")).read_text())
            self.assertEqual(receipt["status"], "COMPLETE")
            self.assertFalse(list((root/"inbox").glob("*.selected.json")))
            with self.assertRaisesRegex(ValueError, "METADATA_ONLY_REQUIRED"):
                discover_movie_batch(None, [q], None, source_url="https://example.org",
                                     authorized_source=True, browser_port=9555, cold_metadata=True)

    def test_metadata_exact_identity_soft_size_and_resolution(self):
        q = MovieQuery("Example", 2026)
        def row(title="Example", year=2026, resolution="1080p", size=8000, seeds=1):
            return {"title":title, "year":year, "resolution":resolution, "size_mb":size, "seeds":seeds}
        result = _metadata({"request_id":"x", "status":"MATCH_FOUND", "candidates":[
            row(title="Other", seeds=9999), row(year=2025, seeds=9999),
            row(size=2000, seeds=90), row(size=7000, seeds=2),
            row(size=9000, seeds=7), row(resolution="2160p", seeds=999)]}, q, "x")
        self.assertEqual([r["seeds"] for r in result["candidates"]], [90,7,2,999])
        self.assertEqual(result["evidence"], "MODEL_REPORTED_METADATA")
        with self.assertRaisesRegex(WarmSessionError, "REQUEST_MISMATCH"):
            _metadata({"request_id":"old"}, q, "x")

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

    def test_authority_and_batch_validation_before_runtime_import(self):
        with self.assertRaisesRegex(ValueError, "AUTHORITY_REQUIRED"):
            discover_movie_batch(None, [MovieQuery("Example", 2026)], None,
                                 source_url="https://example.org", authorized_source=False)
        with self.assertRaisesRegex(ValueError, "G2_QUERY_INVALID"):
            discover_movie_batch(None, [MovieQuery("Example", 2026, select_release=True)], None,
                                 source_url="https://example.org", authorized_source=True)
        with self.assertRaisesRegex(ValueError, "BATCH_LIMIT"):
            discover_movie_batch(None, [MovieQuery("Example", 2026)]*3, None,
                                 source_url="https://example.org", authorized_source=True)
        self.assertEqual(discover_movie_batch(None, [], None,
                         source_url="https://example.org", authorized_source=True), [])

    def test_missing_owner_dependencies_no_browser_or_cache_effect(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            with patch("owner_g2_discovery.os", SimpleNamespace(name="nt", environ={})), \
                 patch("owner_g2_discovery.shutil.which", return_value="pwsh"), \
                 patch.dict(sys.modules, {"owner_g2_support": None}):
                with self.assertRaisesRegex(WarmSessionError, "G2_OWNER_RUNTIME_DEPENDENCY_MISSING"):
                    discover_movie_batch(root, [MovieQuery("Example", 2026)], root/"cache",
                                         source_url="https://example.org", authorized_source=True)
            self.assertFalse((root/"cache").exists())

if __name__ == "__main__":
    unittest.main()
