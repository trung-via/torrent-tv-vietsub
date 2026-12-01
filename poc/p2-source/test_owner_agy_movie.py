"""Focused E1 receipt parser tests; never launch AGY or access Windows/browser."""
import ast
import json
import re
from pathlib import Path
import unittest
from unittest.mock import Mock

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "hostops/laptop-ops/operations/owner-agy-movie.ps1"


class MovieColdReceiptTests(unittest.TestCase):
    def setUp(self):
        text = SOURCE.read_text(encoding="utf-8")
        embedded = text.split("$py=@'\n", 1)[1].split("\n'@", 1)[0]
        tree = ast.parse(embedded)
        compile(tree, str(SOURCE), "exec")
        functions = ast.Module(body=[n for n in tree.body if isinstance(n, ast.FunctionDef)
                                      and n.name in {"final_result", "marker_observed", "movie_request", "site_evidence", "selection_prompt", "selection_result", "handoff_play_result", "terminal_diagnostics", "terminal_failure"}], type_ignores=[])
        self.ns = {"json": json, "re": re}
        exec(compile(functions, str(SOURCE), "exec"), self.ns)

    def test_final_receipt_bound_to_request(self):
        row = {"request_id": "abc", "status": "SMOKE_OK", "title": "marker"}
        events = [{"event": "result", "result": {"response": json.dumps(row)}}]
        self.assertEqual(self.ns["final_result"](events, "abc"), row)
        self.assertIsNone(self.ns["final_result"](events, "different"))

    def test_marker_requires_browser_tool_output(self):
        def event(info):
            return {"step_update": {"tool_name": "call_mcp_tool", "tool_info": info}}
        start = event({"parameters": {"ToolName": "list_pages", "ServerName": "ttv-browser"}})
        output = event({"output": "1: exact-marker"})
        self.assertTrue(self.ns["marker_observed"]([start, output], "exact-marker"))
        self.assertFalse(self.ns["marker_observed"]([output], "exact-marker"))
        self.assertFalse(self.ns["marker_observed"]([start, output], "wrong-marker"))

    def test_dynamic_payload_preserves_optional_year_and_binding(self):
        row = {"schema":"TTV-AGY-MOVIE-CHECK-V1","request_id":"abc",
               "source_commit":"sha","title":"Synthetic Film A","year":None}
        read = self.ns["movie_request"]
        self.assertEqual(read(json.dumps(row),"abc","sha"),{"title":"Synthetic Film A","year":None})
        row["year"] = 2026
        self.assertEqual(read(json.dumps(row),"abc","sha")["year"],2026)
        with self.assertRaises(ValueError):
            read(json.dumps(row),"other","sha")
        row["year"] = True
        with self.assertRaises(ValueError):
            read(json.dumps(row),"abc","sha")

    def test_extto_evidence_requires_bound_browser_snapshot(self):
        def event(info):
            return {"step_update": {"tool_name": "call_mcp_tool", "tool_info": info}}
        def page(out, host):
            return 1 if host == "ext.to" and out == "1: https://ext.to/" else None
        def arg(params):
            return params.get("pageId")
        listing = [event({"parameters":{"ToolName":"list_pages","ServerName":"ttv-browser"}}),
                   event({"output":"1: https://ext.to/"})]
        def snapshot(index, body):
            return [event({"parameters":{"ToolName":"take_snapshot","ServerName":"ttv-browser","pageId":index}}),
                    event({"output":body})]
        read = self.ns["site_evidence"]
        self.assertEqual(read(listing,page,arg),"SITE_UNVERIFIED")
        self.assertEqual(read(listing+snapshot(2,"catalog"),page,arg),"SITE_UNVERIFIED")
        self.assertEqual(read(listing+snapshot(1,"catalog"),page,arg),"SITE_READ")
        self.assertEqual(read(listing+snapshot(1,"verify you are human"),page,arg),"ACCESS_BLOCKED")


    def test_selection_prompt_uses_student_v2_steps_and_soft_preferences(self):
        make=self.ns["selection_prompt"]
        request={"title":"Synthetic Film A","year":2026}
        check=make(request,"abc")
        play=make({**request,"play":True},"abc")
        for prompt in (check,play):
            for fragment in ("Student Cold V2","CDP 9556","list_pages","select_page",
                             "pageId","evaluate_script","1080p hoặc 4K","4–12 GB",
                             "ưu tiên mềm","ACCESS_BLOCKED","Synthetic Film A"):
                self.assertIn(fragment,prompt)
            self.assertEqual(re.findall(r"(?m)^([1-8])\. ",prompt),list("12345678"))
            self.assertNotIn("Trả báo cáo kết quả",prompt)
            self.assertNotIn("CDP 9555",prompt)
            self.assertNotIn("5000-12000",prompt)
            schema=json.JSONDecoder().raw_decode(
                prompt.split("theo cấu trúc sau: ",1)[1])[0]
            self.assertEqual(schema["request_id"],"abc")
            self.assertEqual(schema["title"],request["title"])
            self.assertEqual(schema["year"],request["year"])
            self.assertEqual("magnet" in schema["candidate"],prompt==play)
        self.assertIn("kết quả kiểm tra chỉ đọc",check)
        self.assertNotIn("Lưu magnet",check)
        self.assertIn("7. Với nội dung được phép sử dụng, trên trang chi tiết của ứng viên đã chọn, ưu tiên nút Copy magnet link to clipboard thay cho Get magnet link. Lưu magnet của ứng viên vào kết quả riêng tư để chuyển giao TorrServer. Owner thực hiện chuyển giao",play)
        self.assertNotIn("Copy magnet link to clipboard",check)

    def test_selection_result_requires_one_candidate_but_not_size_filter(self):
        request={"title":"Synthetic Film A","year":2026}
        read=self.ns["selection_result"]
        row={**request,"request_id":"abc","status":"CANDIDATE_SELECTED",
             "candidate":{"release":"Synthetic Film A 2026","resolution":720,
                          "seeds":3,"size_mb":14000,"codec":None}}
        self.assertEqual(read(row,request),"CANDIDATE_SELECTED")
        self.assertEqual(read({**row,"candidate":{**row["candidate"],"seeds":None}},request),"CANDIDATE_SELECTED")
        self.assertIsNone(read({**row,"candidate":None},request))
        self.assertIsNone(read({**row,"year":2025},request))
        self.assertIsNone(read({**row,"status":"MATCH_FOUND","candidate":None},request))
        self.assertIsNone(read({**row,"candidate":{**row["candidate"],"seeds":True}},request))
        self.assertEqual(read({**row,"status":"NO_MATCH","candidate":None},request),"NO_MATCH")


    def test_bound_evaluate_read_requires_selected_label_and_call_identity(self):
        def event(info, key):
            return {"step_update":{"tool_name":"call_mcp_tool","step_id":key,"tool_info":info}}
        def page(out,host):
            return 1 if host=="ext.to" and out=="1: https://ext.to/" else None
        def arg(params):
            return params.get("pageId")
        def start(tool, key, pid=None):
            return event({"parameters":{"ToolName":tool,"ServerName":"ttv-browser","pageId":pid}},key)
        listing=[start("list_pages","l"),event({"output":"1: https://ext.to/"},"l")]
        label="Synthetic authorized film 2026 1080p"
        read=self.ns["site_evidence"]
        trace=listing+[start("evaluate_script","r",1),start("select_page","other",2),
                       event({"output":"Observed "+label},"r")]
        self.assertEqual(read(trace,page,arg,label),"SITE_READ")
        self.assertEqual(read(trace,page,arg,"Different release"),"SITE_UNVERIFIED")
        self.assertEqual(read(trace,page,arg),"SITE_UNVERIFIED")
        self.assertEqual(read(listing+[start("evaluate_script","r",2),
                                      event({"output":label},"r")],page,arg,label),"SITE_UNVERIFIED")
        self.assertEqual(read(listing+[start("evaluate_script","r",1),
                                      event({"output":label},"unknown")],page,arg,label),"SITE_UNVERIFIED")
        self.assertEqual(read(listing+[start("evaluate_script","r",1),
                                      event({"output":"verify you are human "+label},"r")],page,arg,label),"ACCESS_BLOCKED")

    def test_play_mode_reuses_original_request_and_handoff(self):
        read=self.ns["movie_request"]
        nonce="a"*32
        row={"schema":"TTV-AGY-MOVIE-PLAY-V1","request_id":nonce,"source_commit":"sha",
             "title":"Synthetic Film A","year":2026}
        with self.assertRaises(ValueError):
            read(json.dumps(row),nonce,"sha")
        request=read(json.dumps(row),nonce,"sha",allow_play=True)
        self.assertTrue(request["play"])
        check=read(json.dumps({**row,"schema":"TTV-AGY-MOVIE-CHECK-V1"}),nonce,"sha",allow_play=True)
        self.assertFalse(check["play"])
        link="magnet:?xt=urn:btih:"+"b"*40
        final={"request_id":nonce,"title":row["title"],"year":2026,"status":"CANDIDATE_SELECTED",
               "candidate":{"release":"Synthetic Film A 2026","resolution":1080,
                            "seeds":7,"size_mb":6000,"codec":None,"magnet":link}}
        self.assertEqual(self.ns["selection_result"](final,request),"CANDIDATE_SELECTED")
        self.assertIsNone(self.ns["selection_result"](final,check))
        self.assertIn("kết quả riêng tư",self.ns["selection_prompt"](request,nonce))
        self.assertIn("kết quả kiểm tra chỉ đọc",self.ns["selection_prompt"](check,nonce))
        observation={"request_id":nonce,"cli_exit":0,"site_evidence":"SITE_READ","model_final":final}
        handoff=Mock(return_value="LIBRARY_READY")
        run=self.ns["handoff_play_result"]
        self.assertEqual(run(check,observation,nonce,Path("/private"),handoff),"E1_CHECK_NO_HANDOFF")
        self.assertEqual(run(request,{**observation,"site_evidence":"SITE_UNVERIFIED"},nonce,Path("/private"),handoff),"E2_PLAY_INPUT_UNVERIFIED")
        handoff.assert_not_called()
        self.assertEqual(run(request,observation,nonce,Path("/private"),handoff),"E2_PLAY_LIBRARY_READY")
        handoff.assert_called_once_with(Path("/private"),nonce,observation,title=row["title"],year=2026,
                                       play=True,auto_vietsub=True,source_authorized=True,
                                       media_authorized=True,release_matched=True)

    def test_play_evidence_binds_label_and_link_to_same_read(self):
        def event(info):
            return {"step_update":{"tool_name":"call_mcp_tool","tool_info":info}}
        def page(out,host):
            return 1 if host=="ext.to" and out=="1: https://ext.to/" else None
        def arg(params):
            return params.get("pageId")
        listing=[event({"parameters":{"ToolName":"list_pages","ServerName":"ttv-browser"}}),
                 event({"output":"1: https://ext.to/"})]
        label="Synthetic Film A 2026"
        link="magnet:?xt=urn:btih:"+"b"*40
        start=event({"parameters":{"ToolName":"evaluate_script","ServerName":"ttv-browser","pageId":1}})
        read=self.ns["site_evidence"]
        self.assertEqual(read(listing+[start,event({"output":label})],page,arg,label,link),"SITE_UNVERIFIED")
        self.assertEqual(read(listing+[start,event({"output":label+" "+link})],page,arg,label,link),"SITE_READ")

    def test_headless_empty_result_exposes_actual_terminal_failure(self):
        def event(tool, info, state="DONE"):
            return {"step_update":{"tool_name":tool,"tool_info":info,"state":state}}
        events=[
            event("call_mcp_tool",{"parameters":{"ToolName":"take_snapshot","ServerName":"ttv-browser"}}),
            event("run_command",{"output":"rg : unavailable\nFullyQualifiedErrorId : CommandNotFoundException"}),
            event("call_mcp_tool",{"error":{"type":"TOOL_ERROR","message":"Error: A dialog is open (alert: Invalid request. Please refresh the page.)."}}),
            event("call_mcp_tool",{"error":{"type":"TOOL_ERROR","message":"permission check failed for mcp: user denied permission"}}),
            {"event":"result","result":{"status":"SUCCESS","response":""}}
        ]
        final=self.ns["final_result"](events,"abc")
        self.assertIsNone(final)
        diag=self.ns["terminal_diagnostics"](events,'',final)
        self.assertEqual(diag,{"faults":["E1_MCP_PERMISSION_DENIED","E1_BROWSER_DIALOG_ERROR",
                                        "E1_EMPTY_MODEL_RESPONSE","E1_RG_UNAVAILABLE"],
                               "snapshot_without_inline_output":True})
        self.assertEqual(self.ns["terminal_failure"](diag,final),"E1_MCP_PERMISSION_DENIED")
        # A valid final result must still follow the existing site/selection verification.
        self.assertIsNone(self.ns["terminal_failure"](diag,{"status":"CANDIDATE_SELECTED"}))
        self.assertEqual(self.ns["terminal_failure"](self.ns["terminal_diagnostics"](
            [{"event":"result","result":{"response":""}}],"",None),None),"E1_EMPTY_MODEL_RESPONSE")
        self.assertEqual(self.ns["terminal_failure"](self.ns["terminal_diagnostics"](
            [{"event":"result","result":{"response":"not JSON"}}],"",None),None),"E1_MODEL_RESPONSE_INVALID")
        self.assertEqual(self.ns["terminal_failure"](self.ns["terminal_diagnostics"](
            [],'tool required the "mcp" permission that headless mode cannot prompt for',None),None),
            "E1_MCP_PERMISSION_DENIED")

    def test_snapshot_diagnostic_distinguishes_pending_and_completed(self):
        def event(state, **extra):
            return {"step_update":{"state":state,"tool_name":"call_mcp_tool","tool_info":{
                "parameters":{"ToolName":"take_snapshot","ServerName":"ttv-browser"},**extra}}}
        read=self.ns["terminal_diagnostics"]
        self.assertFalse(read([event("ACTIVE"),event("DONE",output="fixture")],"",{})["snapshot_without_inline_output"])
        self.assertTrue(read([event("DONE")],"",{})["snapshot_without_inline_output"])
