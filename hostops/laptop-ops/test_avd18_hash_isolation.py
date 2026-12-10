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
        self.assertEqual(m["operation"],"owner-avd18-sherlock-dialogue-read")
