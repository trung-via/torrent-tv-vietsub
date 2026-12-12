"""Offline regression of the existing S05 overlay against pinned OMP source.
No external content requests, Android runtime, TorrServer calls, or playback.
"""
import importlib.util
import os
import shutil
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("s05_overlay", HERE / "apply.py")
overlay = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(overlay)


class DirectBrowserOverlayTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        source = Path(os.environ["S05_UPSTREAM_ROOT"])
        for name in {item["path"] for item in overlay.PLAN["edits"]}:
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, target)

    def test_plan_matches_actual_upstream_and_does_not_write(self):
        before = {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        changes = overlay.plan(self.root)
        self.assertEqual(len(changes), 5)
        self.assertEqual(before, {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()})
        for name in overlay.PLAN["files"]:
            self.assertEqual(changes[self.root / name], overlay.PLAN["files"][name])
        ui = changes[self.root / "src/screens/Add.tsx"]
        self.assertEqual(ui.count('focusKey="add-direct-browser"'), 1)
        self.assertIn("await native.openDirectBrowser()", ui)
        self.assertIn("onPress={askLink}", ui)
        self.assertNotIn("result?.link", ui)
        self.assertIn("if (alive.current && client.value === c && v !== null) add({ link: v });", ui)
        self.assertIn("const askLink = () => promptLink('');", ui)
        self.assertIn("await native.takePendingMagnet!()", ui)
        self.assertIn("native.addListener('magnetReceived'", ui)
        self.assertIn("promptLink(incomingLink)", ui)
        self.assertIn("if (!incomingLink || busy || otherDialog", ui)
        self.assertIn("disposed = true; remove?.();", ui)
        self.assertIn("const doAdd =", ui)

    def test_external_activity_only_and_no_browser_capture(self):
        changes = overlay.plan(self.root)
        native = changes[self.root / "android/app/src/main/java/com/spacesarmat/omp/OmpDirectBrowser.kt"]
        self.assertIn('DIRECT_BROWSER_PACKAGE = "com.phlox.tvwebbrowser.gecko"', native)
        self.assertIn('DIRECT_HOME = "https://ext.to/"', native)
        self.assertIn("Intent(Intent.ACTION_VIEW, Uri.parse(DIRECT_HOME))", native)
        self.assertIn("setPackage(DIRECT_BROWSER_PACKAGE)", native)
        self.assertEqual(native.count("host.startActivity(intent)"), 1)
        self.assertIn("catch (_: ActivityNotFoundException)", native)
        self.assertIn("catch (_: SecurityException)", native)
        self.assertNotIn("WebView(", native)
        self.assertNotIn("evaluateJavascript", native)
        self.assertNotIn("CookieManager", native)
        self.assertNotIn("picked", native)
        self.assertNotIn("JSObject", native)

    def test_anchor_drift_rejects_without_writes(self):
        edit = overlay.PLAN["edits"][0]
        path = self.root / edit["path"]
        path.write_text(path.read_text(encoding="utf-8").replace(edit["old"], ""), encoding="utf-8")
        before = {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        with self.assertRaisesRegex(ValueError, "ANCHOR_DRIFT"):
            overlay.plan(self.root)
        self.assertEqual(before, {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()})

    def test_existing_destination_rejects(self):
        target = self.root / next(iter(overlay.PLAN["files"]))
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("existing", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "ALREADY_PRESENT"):
            overlay.plan(self.root)
        self.assertEqual(target.read_text(encoding="utf-8"), "existing")


if __name__ == "__main__":
    unittest.main()
