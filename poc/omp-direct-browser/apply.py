"""S05 direct browser overlay candidate on the existing composed OMP v0.30.4.
Source only. Use the disposable product checkout, after existing overlays.
No provider call, APK installation, or Windows runtime action.
"""
import argparse
import json
import subprocess
from pathlib import Path

PIN = "92e3122880b9b7c0dd16224e001a03e837996393"
PLAN = json.loads(r'''{"edits":[{"path":"src/platform/androidNative.ts","old":"export interface OmpNativeTvPlugin {\n","next":"export interface OmpNativeTvPlugin {\n  openDirectBrowser?(): Promise<{ link?: string | null }>;\n"},{"path":"android/app/src/main/java/com/spacesarmat/omp/OmpNativePlugin.kt","old":"    @PluginMethod\n    fun takePendingMagnet(call: PluginCall) = takePendingMagnetOp(call)","next":"    @PluginMethod\n    fun openDirectBrowser(call: PluginCall) = openDirectBrowserOp(call)\n\n    @PluginMethod\n    fun takePendingMagnet(call: PluginCall) = takePendingMagnetOp(call)"},{"path":"src/screens/Add.tsx","old":"import { platformKind } from '../platform/env';","next":"import { platformKind } from '../platform/env';\nimport { nativePlugin } from '../platform/androidNative';"},{"path":"src/screens/Add.tsx","old":"  const alive = useRef(true);","next":"  const alive = useRef(true);\n  const directBrowserOpen = useRef(false);"},{"path":"src/screens/Add.tsx","old":"  // a phone row asks the phone for its link (nnmclub, rutracker: the release page; a .torrent-only release fails)","next":"  const openDirectBrowser = async () => {\n    const native = nativePlugin();\n    if (!unified || !native || typeof native.openDirectBrowser !== 'function' || busy || directBrowserOpen.current) return;\n    directBrowserOpen.current = true;\n    try {\n      const result = await native.openDirectBrowser();\n      if (!alive.current || client.value !== c || !result?.link) return;\n      // Reuse the existing explicit Add dialog; browser navigation never writes to Library.\n      const value = await askText(t('search.linkButton'), result.link, t('common.add'), 'add-link');\n      if (alive.current && client.value === c && value !== null) add({ link: value });\n    } catch (e) {\n      if (alive.current) toast(errorMessage(e), 'error');\n    } finally {\n      directBrowserOpen.current = false;\n    }\n  };\n\n  // a phone row asks the phone for its link (nnmclub, rutracker: the release page; a .torrent-only release fails)"},{"path":"src/screens/Add.tsx","old":"        <Button focusKey=\"add-link\" label={t('search.linkButton')} onPress={askLink} disabled={busy} />","next":"        <Button focusKey=\"add-link\" label={t('search.linkButton')} onPress={askLink} disabled={busy} />\n        {unified && <Button focusKey=\"add-direct-browser\" label=\"EXT.TO\" onPress={openDirectBrowser} disabled={busy} />}"}],"files":{"android/app/src/main/java/com/spacesarmat/omp/OmpDirectBrowser.kt":"package com.spacesarmat.omp\n\nimport android.app.Dialog\nimport android.graphics.Bitmap\nimport android.net.Uri\nimport android.view.KeyEvent\nimport android.view.ViewGroup\nimport android.webkit.WebResourceRequest\nimport android.webkit.WebSettings\nimport android.webkit.WebView\nimport android.webkit.WebViewClient\nimport android.widget.Button\nimport android.widget.LinearLayout\nimport com.getcapacitor.JSObject\nimport com.getcapacitor.PluginCall\nimport org.json.JSONObject\nimport java.net.URLDecoder\n\n// A user-visible, isolated browser. No Capacitor bridge, extraction script or\n// TorrServer access in this WebView. Only a selected link returns to the Add UI.\nprivate const val DIRECT_HOME = \"https://ext.to/\"\n\ninternal fun isDirectPage(uri: Uri): Boolean =\n    uri.scheme.equals(\"https\", true) &&\n        (uri.host.equals(\"ext.to\", true) || uri.host.equals(\"www.ext.to\", true)) &&\n        (uri.port == -1 || uri.port == 443)\n\ninternal fun isDirectMagnet(raw: String): Boolean {\n    if (!raw.startsWith(\"magnet:?\", true) || raw.length > 16384 ||\n        raw.any { it.isWhitespace() || it.isISOControl() }) return false\n    val btih = Regex(\"urn:btih:(?:[a-f0-9]{40}|[a-z2-7]{32})\", RegexOption.IGNORE_CASE)\n    return raw.substringAfter('?').split('&').any { field ->\n        val pair = field.split('=', limit = 2)\n        pair.size == 2 && pair[0].equals(\"xt\", true) &&\n            runCatching { btih.matches(URLDecoder.decode(pair[1], \"UTF-8\")) }.getOrDefault(false)\n    }\n}\n\ninternal fun OmpNativePlugin.openDirectBrowserOp(call: PluginCall) {\n    val host = activity ?: return call.reject(\"Browser unavailable\")\n    host.runOnUiThread {\n        if (host.isFinishing || host.isDestroyed) {\n            call.reject(\"Browser unavailable\")\n            return@runOnUiThread\n        }\n        val dialog = Dialog(host, android.R.style.Theme_Material_NoActionBar)\n        val browser = WebView(host)\n        var picked: String? = null\n        val root = LinearLayout(host).apply {\n            orientation = LinearLayout.VERTICAL\n            addView(Button(host).apply {\n                text = \"Đóng / Quay lại OMP\"\n                setOnClickListener { dialog.dismiss() }\n            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))\n            addView(browser, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))\n        }\n        browser.settings.apply {\n            javaScriptEnabled = true\n            domStorageEnabled = true\n            javaScriptCanOpenWindowsAutomatically = false\n            setSupportMultipleWindows(false)\n            allowFileAccess = false\n            allowContentAccess = false\n            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW\n        }\n        browser.webViewClient = object : WebViewClient() {\n            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {\n                val uri = request.url\n                if (uri.scheme.equals(\"magnet\", true)) {\n                    if (request.isForMainFrame && request.hasGesture() && isDirectMagnet(uri.toString())) {\n                        picked = uri.toString()\n                        dialog.dismiss()\n                    }\n                    return true\n                }\n                return request.isForMainFrame && !isDirectPage(uri)\n            }\n\n            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {\n                if (!isDirectPage(Uri.parse(url))) view.stopLoading()\n            }\n        }\n        dialog.setContentView(root)\n        dialog.setOnKeyListener { _, key, event ->\n            if (key != KeyEvent.KEYCODE_BACK) false\n            else {\n                if (event.action == KeyEvent.ACTION_UP) {\n                    if (browser.canGoBack()) browser.goBack() else dialog.dismiss()\n                }\n                true\n            }\n        }\n        dialog.setOnDismissListener {\n            browser.stopLoading()\n            root.removeView(browser)\n            browser.destroy()\n            call.resolve(JSObject().put(\"link\", picked ?: JSONObject.NULL))\n        }\n        dialog.show()\n        dialog.window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)\n        browser.requestFocus()\n        browser.loadUrl(DIRECT_HOME)\n    }\n}\n","android/app/src/test/java/com/spacesarmat/omp/OmpDirectBrowserTest.kt":"package com.spacesarmat.omp\n\nimport org.junit.Assert.assertFalse\nimport org.junit.Assert.assertTrue\nimport org.junit.Test\n\nclass OmpDirectBrowserTest {\n    @Test fun acceptsSyntheticBtihForms() {\n        val hash = \"a\".repeat(40)\n        assertTrue(isDirectMagnet(\"magnet:?xt=urn:btih:$hash\"))\n        assertTrue(isDirectMagnet(\"magnet:?xt=urn%3Abtih%3A$hash\"))\n        assertTrue(isDirectMagnet(\"magnet:?xt=urn:btih:\" + \"A\".repeat(32)))\n    }\n    @Test fun rejectsNonMagnetMalformedAndOverlong() {\n        val hash = \"a\".repeat(40)\n        assertFalse(isDirectMagnet(\"https://example.invalid/?xt=urn:btih:$hash\"))\n        assertFalse(isDirectMagnet(\"magnet:?xt=urn:btih:abc\"))\n        assertFalse(isDirectMagnet(\"magnet:?xt=urn%ZZbtih:$hash\"))\n        assertFalse(isDirectMagnet(\"magnet:?xt=urn:btih:$hash\\n\"))\n        assertFalse(isDirectMagnet(\"magnet:?xt=urn:btih:$hash&dn=\" + \"x\".repeat(16384)))\n    }\n}\n"}}''')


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
