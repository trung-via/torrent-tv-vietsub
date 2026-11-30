"""Focused E1 receipt parser tests; never launch AGY or access Windows/browser."""
import ast
import json
import re
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "hostops/laptop-ops/operations/owner-agy-movie.ps1"


class MovieColdReceiptTests(unittest.TestCase):
    def setUp(self):
        text = SOURCE.read_text(encoding="utf-8")
        embedded = text.split("$py=@'\n", 1)[1].split("\n'@", 1)[0]
        tree = ast.parse(embedded)
        compile(tree, str(SOURCE), "exec")
        functions = ast.Module(body=[n for n in tree.body if isinstance(n, ast.FunctionDef)
                                      and n.name in {"final_result", "marker_observed", "movie_request", "site_evidence"}], type_ignores=[])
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
