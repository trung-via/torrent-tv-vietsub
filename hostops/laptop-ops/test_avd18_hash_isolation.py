"""AVD18 source regression; no native effects."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import unittest
ROOT = Path(__file__).resolve().parents[2]
class HashIsolation(unittest.TestCase):
    def test_manifest_hash_single_producer_and_consumer(self):
        s = (ROOT / "hostops/jobs/owner-laptop-ops-dispatch.ps1").read_text()
        self.assertEqual(len(re.findall(r"\$manifestSha256\s*=", s)), 1)
        self.assertIn("manifest_sha256 = $manifestSha256", s)
        self.assertNotIn("manifest_sha256 = $hash", s)
        self.assertIn("$archiveRequestSha256=(Get-FileHash", s)
        self.assertIn(".Hash -cne $archiveRequestSha256", s)
    def test_pinned_operation(self):
        m = json.loads((ROOT / "hostops/laptop-ops/manifests/current.json").read_text())
        raw = subprocess.run(["git","show","HEAD:"+m["script_path"]],cwd=ROOT,check=True,capture_output=True).stdout
        self.assertEqual(hashlib.sha256(raw).hexdigest(),m["script_sha256"])
        self.assertIn(m["operation"], {"owner-avd18-sherlock-dialogue-read", "owner-avd18-dialogue-audition"})

    def test_audition_python_compiles_and_is_private(self):
        op = (ROOT / "hostops/laptop-ops/operations/owner-avd18-dialogue-audition.ps1").read_text(encoding="utf-8")
        code = op.split("$code=@'\n", 1)[1].split("\n'@", 1)[0]
        compile(code, "<avd18-audition>", "exec")
        self.assertIn("VoiceoverWavStore(out/", code)
        self.assertIn("local_files_only=True", code)
        self.assertIn("assert \" \".join(parts)==text", code)
        self.assertIn("HF_HUB_OFFLINE='1'", op)
        self.assertNotIn("Start-ScheduledTask", op)
        self.assertNotIn("Invoke-WebRequest", op)

    def test_selection_handles_line_wrap_and_no_split(self):
        import ast
        import collections
        op = (ROOT / "hostops/laptop-ops/operations/owner-avd18-dialogue-audition.ps1").read_text(encoding="utf-8")
        code = op.split("$code=@'\n",1)[1].split("\n'@",1)[0]
        tree = ast.parse(code)
        wanted = {"safe_text","split","eligible_rows","choose"}
        subset = ast.Module(body=[x for x in tree.body if isinstance(x,ast.FunctionDef) and x.name in wanted],type_ignores=[])
        env = {"re":re,"collections":collections}
        exec(compile(subset,"<selector>","exec"),env)
        self.assertEqual(env["split"]("Toi biet,\nban da den."),("Toi biet,","ban da den."))
        self.assertIsNone(env["split"]("- Hello.\n- Good evening."))
        r = {"ordinal":1,"start_ms":0,"end_ms":1800,"vi":"Toi hieu roi.","labels":["ordinary"]}
        eligible,whole=env["eligible_rows"]({1:r})
        self.assertEqual(eligible,[])
        self.assertEqual(len(env["choose"](whole)[0]),1)

    def test_v3_reuses_verified_a_and_same_six_cases(self):
        op = (ROOT / "hostops/laptop-ops/operations/owner-avd18-dialogue-audition.ps1").read_text(encoding="utf-8")
        self.assertIn('strategy="SAMPLING"\nchosen,covered=choose(eligible)',op)
        self.assertIn('prior["source_sha256"]==source_hash',op)
        self.assertIn('assert digest==old["sha256"]',op)
        self.assertIn('rows.append(dict(old,reused=True))\n     continue',op)
        self.assertIn('baseline_reused=12',op)
