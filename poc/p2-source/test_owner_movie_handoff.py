"""Synthetic only. No provider, real torrent, network or TV."""
from dataclasses import replace, asdict
import json
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import MagicMock, Mock, patch
from urllib.error import HTTPError, URLError
from owner_movie_handoff import _post
from owner_movie_handoff import SelectedRelease, HandoffHold, add_selected_release, resolve_existing_file, handoff_private_request, publish_library_receipt, publish_observed_selection, publish_observed_magnet, main

H = "a" * 40
S = SelectedRelease("magnet:?xt=urn:btih:" + H, H, "Licensed fixture",
                    True, True, True)
META = {"hash": H, "file_stats": [{"id": 7, "path": "fixture.mp4"},
                                  {"id": 8, "path": "sample.mp4"}]}

class HandoffTests(unittest.TestCase):
    def test_mixed_owner_paths_import_one_canonical_handoff(self):
        # The Owner has several sibling module paths. A fresh process with
        # discovery first must still import the maintained source implementation.
        import subprocess
        import sys
        here = Path(__file__).resolve().parent
        discovery = here.parent / "p2-sub-discovery"
        code = ("import sys; sys.path[:0]=sys.argv[1:]; "
                "import owner_movie_handoff as m; "
                "assert callable(m.publish_observed_magnet); print(m.__file__)")
        result = subprocess.run([sys.executable, "-I", "-B", "-c", code,
                                 str(discovery), str(here)],
                                capture_output=True, text=True, check=True)
        self.assertEqual(Path(result.stdout.strip()).resolve(),
                         here / "owner_movie_handoff.py")

    def test_transport_failure_names_action_without_private_details(self):
        cases = [
            (URLError(ConnectionRefusedError("private")), "CONNECT"),
            (URLError(TimeoutError("private")), "TIMEOUT"),
            (TimeoutError("private"), "TIMEOUT"),
            (HTTPError("http://private", 503, "private", {}, None), "HTTP_503"),
        ]
        for action in ("list", "get"):
            for error, kind in cases:
                with self.subTest(action=action, kind=kind), patch("owner_movie_handoff.build_opener") as build:
                    build.return_value.open.side_effect = error
                    with self.assertRaises(HandoffHold) as caught:
                        _post({"action": action}, 5)
                    self.assertEqual(str(caught.exception), f"TS_{action.upper()}_{kind}")

    def test_transport_distinguishes_invalid_json_and_oversize(self):
        with patch("owner_movie_handoff.build_opener") as build:
            response = MagicMock()
            response.status = 200
            build.return_value.open.return_value.__enter__.return_value = response
            response.read.return_value = b"not json"
            with self.assertRaisesRegex(HandoffHold, "^TS_LIST_JSON$"):
                _post({"action": "list"}, 5)
            response.read.return_value = b"x" * (2 * 1024 * 1024 + 1)
            with self.assertRaisesRegex(HandoffHold, "^TS_GET_SIZE$"):
                _post({"action": "get"}, 5)
            response.read.return_value = b"[]"
            self.assertEqual(_post({"action": "list"}, 5), [])

    def test_existing_library_exact_read_only(self):
        p = Mock(side_effect=[[{"hash": H}], META])
        result = resolve_existing_file(H, 7, post=p)
        self.assertEqual((result.status, result.file_id, result.added_now), ("LIBRARY_READY", 7, False))
        self.assertEqual([c.args[0]["action"] for c in p.call_args_list], ["list", "get"])
        missing = Mock(return_value=[])
        self.assertEqual(resolve_existing_file(H, 7, post=missing).status, "LIBRARY_NOT_FOUND")
        missing.assert_called_once_with({"action": "list"}, 5)
        bad = Mock(side_effect=[[{"hash": H}], META])
        with self.assertRaisesRegex(HandoffHold, "TS_SELECTED_FILE_MISMATCH"):
            resolve_existing_file(H, 8, post=bad)

    def test_add_once_then_library_dedupe(self):
        with TemporaryDirectory() as d:
            p = Mock(side_effect=[[], [], {"hash": H}, [{"hash": H}], META,
                                  [{"hash": H}], META])
            root = Path(d)
            a = add_selected_release(S, root, post=p)
            b = add_selected_release(S, root, post=p)
            self.assertEqual((a.status, a.file_id, a.added_now), ("LIBRARY_READY", 7, True))
            self.assertFalse(b.added_now)
            self.assertEqual([c.args[0]["action"] for c in p.call_args_list].count("add"), 1)

    def test_uncertain_effect_not_replayed(self):
        with TemporaryDirectory() as d:
            root = Path(d)
            p = Mock(side_effect=[[], [], TimeoutError(), []])
            with self.assertRaisesRegex(HandoffHold, "TS_ADD_EFFECT_UNVERIFIED"):
                add_selected_release(S, root, post=p)
            with self.assertRaisesRegex(HandoffHold, "TS_PRIOR_ADD_REVIEW_REQUIRED"):
                add_selected_release(S, root, post=p)
            self.assertEqual([c.args[0]["action"] for c in p.call_args_list].count("add"), 1)

    def test_authority_and_identity_before_io(self):
        with TemporaryDirectory() as d:
            p = Mock()
            for s in (replace(S, media_authorized=False), replace(S, release_matched=False),
                      replace(S, expected_hash="b"*40)):
                with self.assertRaises(HandoffHold):
                    add_selected_release(s, Path(d), post=p)
            p.assert_not_called()

    def test_multiple_files_never_guess(self):
        with TemporaryDirectory() as d:
            m = {"hash": H, "file_stats": [{"id": 1, "path": "a.mkv"}, {"id": 2, "path": "b.mp4"}]}
            p = Mock(side_effect=[[{"hash": H}], m, [{"hash": H}], m])
            a = add_selected_release(S, Path(d), post=p)
            self.assertEqual(a.status, "FILE_SELECTION_PENDING")
            self.assertIsNone(a.file_id)
            b = add_selected_release(replace(S, file_id=2), Path(d), post=p)
            self.assertEqual(b.file_id, 2)
            self.assertFalse(b.added_now)

    def test_multi_video_unique_title_match_uses_basename_and_original_receipt(self):
        title = "Licensed Fixture Part 2: Quest"
        selected = replace(S, title=title)
        rows = [{"id": 1, "path": title + "/Licensed.Fixture.Part.I.Beginning.mkv"},
                {"id": 2, "path": title + "/Licensed.Fixture.Part.II.Quest.1080p.mkv"},
                {"id": 3, "path": title + "/Licensed.Fixture.Part.III.End.mkv"}]
        meta = {"hash": H, "file_stats": rows}
        with TemporaryDirectory() as d:
            root = Path(d)
            rid = "e"*32
            src = root/("g2-"+rid+".selected.json")
            src.write_text(json.dumps({"schema": "TTV-G2-SELECTED-RELEASE-V1",
                "request_id": rid, "selection": asdict(selected), "play": True}), encoding="utf-8")
            original = src.read_bytes()
            p = Mock(side_effect=[[{"hash": H}], meta])
            self.assertEqual(handoff_private_request(root, rid, post=p), "LIBRARY_READY")
            receipt = json.loads((root/("g2-"+rid+".library.json")).read_text())
            self.assertEqual(receipt["file_id"], 2)
            self.assertEqual(src.read_bytes(), original)
            self.assertEqual([c.args[0]["action"] for c in p.call_args_list], ["list", "get"])
        p = Mock(side_effect=[[{"hash": H}], meta])
        self.assertEqual(resolve_existing_file(H, title=title, post=p).file_id, 2)
        duplicate = {"hash": H, "file_stats": rows + [
            {"id": 4, "path": "Licensed.Fixture.Part.02.Quest.720p.mp4"}]}
        p = Mock(side_effect=[[{"hash": H}], duplicate])
        self.assertEqual(resolve_existing_file(H, title=title, post=p).status, "FILE_SELECTION_PENDING")
        p = Mock(side_effect=[[{"hash": H}], meta])
        self.assertEqual(resolve_existing_file(H, 3, title=title, post=p).file_id, 3)
        p = Mock(side_effect=[[{"hash": H}], meta])
        self.assertEqual(resolve_existing_file(H, title="different title", post=p).status, "FILE_SELECTION_PENDING")

    def test_delayed_metadata_reuses_exact_hash_without_readding(self):
        with TemporaryDirectory() as d:
            clock = [0.0]
            pending = {"hash": H, "file_stats": []}
            p = Mock(side_effect=[[], [], {"hash": H}, [{"hash": H}], pending,
                                  {"hash": H, "data": json.dumps({"TorrServer": {"Files": META["file_stats"]}})}])
            with patch("owner_movie_handoff.time.monotonic", side_effect=lambda: clock[0]), \
                 patch("owner_movie_handoff.time.sleep", side_effect=lambda seconds: clock.__setitem__(0, clock[0] + seconds)) as sleep:
                result = add_selected_release(S, Path(d), post=p)
            self.assertEqual((result.status, result.file_id, result.added_now), ("LIBRARY_READY", 7, True))
            sleep.assert_called_once_with(2.0)
            self.assertEqual([c.args[0]["action"] for c in p.call_args_list], ["list", "list", "add", "list", "get", "get"])
            self.assertTrue(all(c.args[0]["hash"] == H for c in p.call_args_list if c.args[0]["action"] == "get"))

    def test_metadata_deadline_leaves_pending_without_replay(self):
        with TemporaryDirectory() as d:
            clock = [0.0]
            def response(payload, timeout):
                if payload["action"] == "list":
                    return [{"hash": H}]
                self.assertEqual(payload, {"action": "get", "hash": H})
                self.assertLessEqual(timeout, min(5.0, 120.0 - clock[0]))
                return {"hash": H, "file_stats": []}
            p = Mock(side_effect=response)
            with patch("owner_movie_handoff.time.monotonic", side_effect=lambda: clock[0]), \
                 patch("owner_movie_handoff.time.sleep", side_effect=lambda seconds: clock.__setitem__(0, clock[0] + seconds)):
                result = add_selected_release(S, Path(d), post=p)
            self.assertEqual((result.status, result.file_id, result.added_now), ("FILE_SELECTION_PENDING", None, False))
            self.assertEqual(clock[0], 120.0)
            self.assertEqual([c.args[0]["action"] for c in p.call_args_list].count("get"), 60)

    def test_metadata_mismatch_does_not_return_playable(self):
        with TemporaryDirectory() as d:
            p = Mock(side_effect=[[{"hash": H}], {"hash": "b"*40}])
            with self.assertRaisesRegex(HandoffHold, "TS_METADATA_HASH_MISMATCH"):
                add_selected_release(S, Path(d), post=p)

    def test_private_receipt_binds_exact_file_and_request(self):
        with TemporaryDirectory() as d:
            root = Path(d)
            rid = "c"*32
            request = root/("g2-"+rid+".selected.json")
            payload = {"schema": "TTV-G2-SELECTED-RELEASE-V1", "request_id": rid,
                       "selection": asdict(S), "play": True}
            request.write_text(json.dumps(payload), encoding="utf-8")
            p = Mock(side_effect=[[{"hash": H}], META])
            self.assertEqual(handoff_private_request(root, rid, post=p), "LIBRARY_READY")
            receipt = json.loads((root/("g2-"+rid+".library.json")).read_text())
            self.assertEqual((receipt["request_id"], receipt["torrent_hash"], receipt["file_id"], receipt["play"]),
                             (rid, H, 7, True))
            self.assertNotIn("link", receipt)
            self.assertEqual(handoff_private_request(root, rid, post=p), "LIBRARY_READY")
            self.assertEqual(p.call_count, 2)
            payload["play"] = False
            request.write_text(json.dumps(payload), encoding="utf-8")
            with self.assertRaisesRegex(HandoffHold, "RECEIPT_CONFLICT"):
                handoff_private_request(root, rid, post=p)

    def test_owner_publishes_only_bound_library_receipt_to_existing_spool(self):
        with TemporaryDirectory() as d:
            root = Path(d)/"owner"
            root.mkdir()
            outbox = Path(d)/"Receipts"
            outbox.mkdir()
            rid = "d"*32
            name = "g2-"+rid
            (root/(name+".selected.json")).write_text(json.dumps({
                "schema":"TTV-G2-SELECTED-RELEASE-V1", "request_id":rid,
                "selection":asdict(S), "play":True}), encoding="utf-8")
            p = Mock(side_effect=[[{"hash": H}], META])
            self.assertEqual(publish_library_receipt(root,rid,post=p,outbox=outbox), "LIBRARY_READY")
            dest = outbox/(name+".library.json")
            self.assertEqual(dest.read_bytes(), (root/(name+".library.json")).read_bytes())
            self.assertNotIn(S.link, dest.read_text())
            self.assertEqual(publish_library_receipt(root,rid,post=p,outbox=outbox), "LIBRARY_READY")
            self.assertEqual(p.call_count, 2)
            dest.write_text("{}", encoding="utf-8")
            with self.assertRaisesRegex(HandoffHold, "HOSTOPS_RECEIPT_CONFLICT"):
                publish_library_receipt(root,rid,post=p,outbox=outbox)
            self.assertEqual(dest.read_text(), "{}")

    def test_omp_consumer_uses_receipt_before_device_and_one_launch(self):
        script = (Path(__file__).resolve().parent/"owner_movie_play.ps1").read_text()
        self.assertNotIn("primetime", script.lower())
        self.assertIn(r"Receipts\g2-", script)
        self.assertIn("request_id -cne $RequestId", script)
        self.assertLess(script.index("TTV-G2-LIBRARY-RECEIPT-V1"), script.index("$devices="))
        self.assertIn("$hash=[string]$selected.torrent_hash", script)
        self.assertIn("$idx=[int]$selected.file_id", script)
        self.assertIn("[string]$PlaybackRequestId = $RequestId", script)
        self.assertIn("attempt=$PlaybackRequestId;library_request_id=$RequestId", script)
        self.assertIn("'g23-'+$PlaybackRequestId+'-launch-attempt.json'", script)
        self.assertIn("$params.flow3Vietsub=$PlaybackRequestId", script)
        self.assertIn("[switch]$EnableVietsub", script)
        self.assertIn("$autoVietsub=$EnableVietsub.IsPresent", script)
        self.assertIn("$autoVietsub=$autoVietsub -or $selected.auto_vietsub", script)
        self.assertIn("if($autoVietsub){$params.flow3Vietsub=$PlaybackRequestId}", script)
        self.assertIn("[IO.FileMode]::CreateNew", script)
        self.assertEqual(script.count("'/omp/launch'"), 1)
        self.assertIn("G23_PLAY=LAUNCH_ACK_PLAYER_FOREGROUND", script)
        self.assertIn("G23_PLAY=LAUNCH_ACK_FOREGROUND_UNVERIFIED", script)
        self.assertNotIn("G23_PLAY=PLAYBACK_VERIFIED", script)
        self.assertLess(script.index("[IO.FileMode]::CreateNew"), script.index("'/omp/launch'"))


    def test_observed_choice_uses_existing_authorized_handoff(self):
        with TemporaryDirectory() as d:
            root=Path(d)/"owner"
            root.mkdir()
            outbox=Path(d)/"Receipts"
            outbox.mkdir()
            rid="c"*32
            label="Licensed fixture 2026 1080p"
            obs={"request_id":rid,"cli_exit":0,"site_evidence":"SITE_READ",
                 "model_final":{"request_id":rid,"title":S.title,"year":2026,
                                "status":"CANDIDATE_SELECTED","candidate":{"release":label}}}
            p=Mock(side_effect=[[],[],{"hash":H},[{"hash":H}],META])
            args=dict(release_label=label,play=True,auto_vietsub=True,post=p,outbox=outbox)
            self.assertEqual(publish_observed_selection(root,rid,obs,S,**args),"LIBRARY_READY")
            self.assertEqual(publish_observed_selection(root,rid,obs,S,**args),"LIBRARY_READY")
            self.assertEqual([c.args[0]["action"] for c in p.call_args_list].count("add"),1)
            receipt=json.loads((outbox/("g2-"+rid+".library.json")).read_text())
            self.assertEqual((receipt["file_id"],receipt["play"],receipt["auto_vietsub"]),(7,True,True))
            self.assertNotIn("link",receipt)
            saved=json.loads((root/("g2-"+rid+".selected.json")).read_text())
            self.assertEqual((saved["observed_release"],saved["observed_year"]),(label,2026))
            with self.assertRaisesRegex(HandoffHold,"SELECTED_REQUEST_CONFLICT"):
                publish_observed_selection(root,rid,{**obs,"model_final":{**obs["model_final"],"year":2025}},S,**args)
            with self.assertRaisesRegex(HandoffHold,"SELECTED_REQUEST_CONFLICT"):
                publish_observed_selection(root,rid,obs,S,**{**args,"auto_vietsub":False})

    def test_observed_choice_never_grants_authority_or_swaps_release(self):
        with TemporaryDirectory() as d:
            root=Path(d)
            rid="d"*32
            obs={"request_id":rid,"cli_exit":0,"site_evidence":"SITE_READ",
                 "model_final":{"request_id":rid,"title":S.title,"year":2026,
                     "status":"CANDIDATE_SELECTED","candidate":{"release":"Licensed fixture"}}}
            p=Mock()
            args=dict(release_label="Licensed fixture",play=False,post=p,outbox=root)
            for o,s,kw in [
                ({**obs,"site_evidence":"SITE_UNVERIFIED"},S,args),
                ({**obs,"request_id":"e"*32},S,args),
                (obs,replace(S,media_authorized=False),args),
                (obs,S,{**args,"release_label":"Other fixture"}),
                (obs,replace(S,expected_hash="b"*40),args),
                (obs,replace(S,title="Other film"),args),
                (obs,replace(S,file_id=-1),args),
            ]:
                with self.assertRaises(HandoffHold):
                    publish_observed_selection(root,rid,o,s,**kw)
            p.assert_not_called()
            self.assertEqual(list(root.iterdir()),[])



    def test_existing_cli_consumes_observation_and_trusted_selected_request(self):
        with TemporaryDirectory() as d:
            root=Path(d)/"owner"
            root.mkdir()
            outbox=Path(d)/"Receipts"
            outbox.mkdir()
            rid="e"*32
            label="Licensed fixture 2026 1080p"
            name="g2-"+rid
            payload={"schema":"TTV-G2-SELECTED-RELEASE-V1","request_id":rid,
                     "selection":asdict(S),"play":True,"auto_vietsub":True,
                     "observed_release":label,"observed_year":2026}
            selected=root/(name+".selected.json")
            selected.write_text(json.dumps(payload,indent=2),encoding="utf-8")
            before=selected.read_bytes()
            obs=root/"result.json"
            record={"request_id":rid,"cli_exit":0,"site_evidence":"SITE_READ",
                    "model_final":{"request_id":rid,"title":S.title,"year":2026,
                                   "status":"CANDIDATE_SELECTED","candidate":{"release":label}}}
            obs.write_text(json.dumps(record),encoding="utf-8")
            p=Mock(side_effect=[[],[],{"hash":H},[{"hash":H}],META])
            argv=[str(root),rid,"--observed",str(obs)]
            with redirect_stdout(StringIO()) as output:
                self.assertEqual(main(argv,post=p,outbox=outbox),0)
                self.assertEqual(main(argv,post=p,outbox=outbox),0)
            self.assertEqual(output.getvalue().splitlines(),["LIBRARY_READY","LIBRARY_READY"])
            self.assertEqual(selected.read_bytes(),before)
            self.assertEqual([v.args[0]["action"] for v in p.call_args_list].count("add"),1)
            receipt=json.loads((outbox/(name+".library.json")).read_text())
            self.assertEqual((receipt["request_id"],receipt["file_id"],receipt["auto_vietsub"]),(rid,7,True))
            record["model_final"]["year"]=2025
            obs.write_text(json.dumps(record),encoding="utf-8")
            untouched=Mock()
            with redirect_stdout(StringIO()) as output:
                self.assertEqual(main(argv,post=untouched,outbox=outbox),1)
            self.assertEqual(output.getvalue().strip(),"G2_OBSERVED_INPUT_INVALID")
            untouched.assert_not_called()

    def test_observed_magnet_uses_original_request_and_derives_hash(self):
        with TemporaryDirectory() as d:
            root=Path(d)/"owner"
            root.mkdir()
            outbox=Path(d)/"Receipts"
            outbox.mkdir()
            rid="f"*32
            label="Licensed fixture 2026 1080p"
            record={"request_id":rid,"cli_exit":0,"site_evidence":"SITE_READ",
                    "model_final":{"request_id":rid,"title":S.title,"year":2026,
                                   "status":"CANDIDATE_SELECTED",
                                   "candidate":{"release":label,"magnet":S.link}}}
            args=dict(title=S.title,year=2026,play=True,auto_vietsub=True,
                      source_authorized=True,media_authorized=True,release_matched=True,
                      outbox=outbox)
            p=Mock()
            for change in ({"title":"Other fixture"},{"year":2025},
                           {"media_authorized":False},{"release_matched":False}):
                with self.assertRaises(HandoffHold):
                    publish_observed_magnet(root,rid,record,post=p,**{**args,**change})
            bad={**record,"model_final":{**record["model_final"],"candidate":{
                "release":label,"magnet":"not-a-magnet"}}}
            with self.assertRaises(HandoffHold):
                publish_observed_magnet(root,rid,bad,post=p,**args)
            p.assert_not_called()
            self.assertEqual(list(root.iterdir()),[])
            p=Mock(side_effect=[[],[],{"hash":H},[{"hash":H}],META])
            self.assertEqual(publish_observed_magnet(root,rid,record,post=p,**args),
                             "LIBRARY_READY")
            self.assertEqual(publish_observed_magnet(root,rid,record,post=p,**args),
                             "LIBRARY_READY")
            self.assertEqual([v.args[0]["action"] for v in p.call_args_list].count("add"),1)
            saved=json.loads((root/("g2-"+rid+".selected.json")).read_text())
            self.assertEqual((saved["selection"]["link"],saved["selection"]["expected_hash"]),
                             (S.link,H))
            receipt=json.loads((outbox/("g2-"+rid+".library.json")).read_text())
            self.assertEqual((receipt["file_id"],receipt["auto_vietsub"]),(7,True))
            self.assertNotIn("link",receipt)
            self.assertFalse((root/"trusted.json").exists())


if __name__ == "__main__":
    unittest.main()
