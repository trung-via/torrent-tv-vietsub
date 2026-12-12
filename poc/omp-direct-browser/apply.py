"""S05-R5 standalone browser handoff overlay on the existing composed OMP v0.30.4.
Source only. Use the disposable product checkout, after existing overlays.
No provider call, APK installation, or Windows runtime action.
"""
import argparse
import json
import subprocess
from pathlib import Path

PIN = "92e3122880b9b7c0dd16224e001a03e837996393"
PLAN = json.loads(r'''{"edits":[{"path":"src/platform/androidNative.ts","old":"export interface OmpNativeTvPlugin {\n","next":"export interface OmpNativeTvPlugin {\n  openDirectBrowser?(): Promise<void>;\n"},{"path":"android/app/src/main/java/com/spacesarmat/omp/OmpNativePlugin.kt","old":"    @PluginMethod\n    fun takePendingMagnet(call: PluginCall) = takePendingMagnetOp(call)","next":"    @PluginMethod\n    fun openDirectBrowser(call: PluginCall) = openDirectBrowserOp(call)\n\n    @PluginMethod\n    fun takePendingMagnet(call: PluginCall) = takePendingMagnetOp(call)"},{"path":"src/screens/Add.tsx","old":"import { platformKind } from '../platform/env';","next":"import { platformKind } from '../platform/env';\nimport { nativePlugin } from '../platform/androidNative';"},{"path":"src/screens/Add.tsx","old":"  const alive = useRef(true);","next":"  const alive = useRef(true);\n  const directBrowserOpen = useRef(false);"},{"path":"src/screens/Add.tsx","old":"  // a phone row asks the phone for its link (nnmclub, rutracker: the release page; a .torrent-only release fails)","next":"  const openDirectBrowser = async () => {\n    const native = nativePlugin();\n    if (!unified || !native || typeof native.openDirectBrowser !== 'function' || busy || directBrowserOpen.current) return;\n    directBrowserOpen.current = true;\n    try {\n      await native.openDirectBrowser();\n    } catch (e) {\n      if (alive.current) toast(errorMessage(e), 'error');\n    } finally {\n      directBrowserOpen.current = false;\n    }\n  };\n\n  // a phone row asks the phone for its link (nnmclub, rutracker: the release page; a .torrent-only release fails)"},{"path":"src/screens/Add.tsx","old":"        <Button focusKey=\"add-link\" label={t('search.linkButton')} onPress={askLink} disabled={busy} />","next":"        <Button focusKey=\"add-link\" label={t('search.linkButton')} onPress={askLink} disabled={busy} />\n        {unified && <Button focusKey=\"add-direct-browser\" label=\"EXT.TO\" onPress={openDirectBrowser} disabled={busy} />}"}],"files":{"android/app/src/main/java/com/spacesarmat/omp/OmpDirectBrowser.kt":"package com.spacesarmat.omp\n\nimport android.content.ActivityNotFoundException\nimport android.content.Intent\nimport android.net.Uri\nimport com.getcapacitor.PluginCall\n\ninternal const val DIRECT_HOME = \"https://ext.to/\"\ninternal const val DIRECT_BROWSER_PACKAGE = \"com.phlox.tvwebbrowser.gecko\"\n\n// Launch only the owner-approved standalone browser using Android's normal\n// activity handoff. No WebView, cookies, script injection or returned content.\ninternal fun OmpNativePlugin.openDirectBrowserOp(call: PluginCall) {\n    val host = activity ?: return call.reject(\"Trình duyệt không khả dụng\")\n    host.runOnUiThread {\n        if (host.isFinishing || host.isDestroyed) {\n            call.reject(\"Trình duyệt không khả dụng\")\n            return@runOnUiThread\n        }\n        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(DIRECT_HOME)).apply {\n            addCategory(Intent.CATEGORY_BROWSABLE)\n            setPackage(DIRECT_BROWSER_PACKAGE)\n        }\n        try {\n            host.startActivity(intent)\n            call.resolve()\n        } catch (_: ActivityNotFoundException) {\n            call.reject(\"Chưa cài TV Bro GeckoView\")\n        } catch (_: SecurityException) {\n            call.reject(\"Không thể mở TV Bro GeckoView\")\n        }\n    }\n}\n","android/app/src/test/java/com/spacesarmat/omp/OmpDirectBrowserTest.kt":"package com.spacesarmat.omp\n\nimport java.net.URI\nimport org.junit.Assert.assertEquals\nimport org.junit.Test\n\nclass OmpDirectBrowserTest {\n    @Test fun usesApprovedStandaloneBrowserAndHttpsHome() {\n        assertEquals(\"com.phlox.tvwebbrowser.gecko\", DIRECT_BROWSER_PACKAGE)\n        val home = URI(DIRECT_HOME)\n        assertEquals(\"https\", home.scheme)\n        assertEquals(\"ext.to\", home.host)\n        assertEquals(\"/\", home.path)\n        assertEquals(null, home.rawQuery)\n    }\n}\n"}}''')


def plan(root):
    pending = {}
    for edit in PLAN["edits"]:
        path = root / edit["path"]
        text = pending.get(path)
        if text is None:
            text = path.read_text(encoding="utf-8")
        if text.count(edit["old"]) != 1:
            raise ValueError("DIRECT_BROWSER_ANCHOR_DRIFT: " + edit["path"])
        pending[path] = text.replace(edit["old"], edit["next"], 1)
    for name, text in PLAN["files"].items():
        dest = root / name
        if dest.exists():
            raise ValueError("DIRECT_BROWSER_ALREADY_PRESENT: " + name)
        pending[dest] = text
    return pending


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-root", type=Path, required=True)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    root = args.source_root.resolve()
    head = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
    if head != PIN or not root.name.startswith("p1-g1-prod-"):
        raise SystemExit("DIRECT_BROWSER_EXPECTED_DISPOSABLE_PIN")
    changes = plan(root)
    if args.apply:
        for path, text in changes.items():
            path.write_text(text, encoding="utf-8", newline="\n")
    print("S05_SOURCE_" + ("APPLIED" if args.apply else "CHECKED") + "_NOT_BUILT")


if __name__ == "__main__":
    main()
