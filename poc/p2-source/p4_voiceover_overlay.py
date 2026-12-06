"""G3 delta on the CURRENT OMP 0.30.4 G1/G2/P4/P3/Flow3 composition.

Apply after the existing U5 cursor and Flow3 overlay, never to an installed APK.
Reuse #183 audio components; keep the current in-place TextView subtitle overlay.
"""
from __future__ import annotations

import argparse
from pathlib import Path

NATIVE = (
    "P4VoiceoverReceiver.kt", "P4VoiceoverLanClient.kt",
    "P4VoiceoverAudioTrack.kt", "P4VoiceoverTimeline.kt",
    "P4VoiceoverController.kt", "P4SubtitleCapsuleView.kt",
)

CANCEL_BODY = """                handler.removeCallbacks(p3ActivationTick)
                p3ActivationAttempts = 0
                p3LastDelivery = null
                p4ActivationGeneration++
                p4ActivationInFlight = false
                if (p4LanScope != null) stopP4LanSession()
                if (current != null) {
                    P3SelectedMediaPublisher.cancelViewer(
                        applicationContext, current, index(), engine is VlcEngine)
                    P3SelectedMediaPublisher.sample(
                        applicationContext, current, index(), engine is VlcEngine)
                }
                // The one movie-scoped button owns both signal and request.
                // Clearing the global signal on OFF never implies an AI call.
                P3SelectedMediaPublisher.setEnabled(applicationContext, false)"""

VOICE_FIELDS = """    private var p4VoiceController: P4VoiceoverController? = null
    private var p4VoiceMode = "SUBS"
    // One presentation offset for the current PlayRequest/item only.
    // Keep it across P4 rebinds; never carry it to another film.
    private var p4DelayRequest: PlayRequest? = null
    private var p4DelayIndex = -1
    private var p4DelayMs = 0L

    private fun p4CurrentDelay(): Long {
        val r = if (::session.isInitialized) session.request else null
        val i = if (r != null) index() else -1
        if (r == null || r !== p4DelayRequest || i != p4DelayIndex) {
            p4DelayRequest = r
            p4DelayIndex = i
            p4DelayMs = 0L
        }
        return p4DelayMs
    }

    private fun p4DelayLabel(): String =
        "Độ lệch Vietsub AI + thuyết minh: " +
            String.format(java.util.Locale.US, "%+.2f s", p4CurrentDelay() / 1000.0)

    private fun openP4Delay() {
        val request = if (::session.isInitialized) session.request else null
        if (request == null || engine !is VlcEngine) return
        val item = index()
        p4CurrentDelay()
        val dialog = android.app.AlertDialog.Builder(this)
            .setTitle(p4DelayLabel())
            .setItems(arrayOf("Sớm hơn 0,25 giây (-)", "Muộn hơn 0,25 giây (+)",
                "Đặt lại 0 giây"), null)
            .setPositiveButton("Xong", null)
            .create()
        dialog.setOnShowListener {
            // Replace the default dismiss-on-selection listener so the remote
            // can repeat +/- while keeping the current value visible.
            dialog.listView?.setOnItemClickListener { _, _, which, _ ->
                if (!::session.isInitialized || session.request !== request ||
                    index() != item || engine !is VlcEngine) {
                    dialog.dismiss()
                } else {
                    val old = p4CurrentDelay()
                    val next = when (which) {
                        0 -> old - P4VoiceoverTimeline.DELAY_STEP_MS
                        1 -> old + P4VoiceoverTimeline.DELAY_STEP_MS
                        else -> 0L
                    }
                    p4DelayMs = P4VoiceoverTimeline.clampDelay(next)
                    p4VoiceController?.setDelayMs(p4DelayMs)
                    dialog.setTitle(p4DelayLabel())
                }
            }
        }
        dialog.show()
    }

    private var p4ReadySession: String? = null
    private var p4ReadyCount = 0
    private var p4ReadyTotal = 0

    private fun p4ReadyLabel(): String {
        val sid = p4LanScope?.sessionId
        if (sid != null && p4ReadySession == sid) {
            return "Tắt Vietsub AI · Sẵn sàng (${p4ReadyCount}/${p4ReadyTotal})"
        }
        return "Tắt Vietsub AI · Đang chờ bản dịch"
    }

    private fun stopP4Voice() {
        handler.removeCallbacks(p4VoiceTick)
        p4VoiceController?.close()
        p4VoiceController = null
        p4ReadySession = null
        p4ReadyCount = 0
        p4ReadyTotal = 0
        p4VoiceMode = "SUBS"
    }

    private val p4VoiceTick = object : Runnable {
        override fun run() {
            val scope = p4LanScope ?: return
            val r = if (::session.isInitialized) session.request else null
            val media = if (r == null) null else P1ProductionSubtitles.mediaKey(r, index())
            if (closedSent || isFinishing || isDestroyed || r == null ||
                media == null || engine !is VlcEngine ||
                P1ProductionSubtitles.automaticChoice(applicationContext, r, index()) != "ON") {
                stopP4Voice()
                return
            }
            p4VoiceController?.setDelayMs(p4CurrentDelay())
            p4VoiceController?.tick(scope.sessionId, media,
                engine.positionMs, engine.playWhenReady && session.firstFrame,
                engine.isBuffering)
            handler.postDelayed(this, 150L)
        }
    }

    private fun p4ResetVoiceOnSeek(targetMs: Long) {
        val scope = p4LanScope ?: return
        val r = if (::session.isInitialized) session.request else null
        val media = if (r == null) null else P1ProductionSubtitles.mediaKey(r, index())
        if (media != null) p4VoiceController?.seeked(scope.sessionId, media, targetMs)
    }

    private fun setP4VoiceMode(next: String, voice: String? = null) {
        if (next == "ORIGINAL") {
            cancelP3ViewerAndP4(if (::session.isInitialized) session.request else null)
            return
        }
        val controller = p4VoiceController ?: return
        p4VoiceMode = next
        if (voice == null) controller.setMode(next) else controller.setMode(next, voice)
    }

    private fun cancelP3ViewerAndP4(current: PlayRequest?) {
""" + "\n".join(line[8:] for line in CANCEL_BODY.splitlines()) + """
    }

"""

START = """        p4LanScope = P4LanScope(host, port, sessionId, secret.clone(), certPinSha256)
        p4VoiceController = P4VoiceoverController(
            host, port, sessionId, P1ProductionSubtitles.mediaKey(r, index()).orEmpty(),
            sourceSha256, secret, certPinSha256)
        p4VoiceMode = "SUBS"
        handler.post(p4VoiceTick)"""

MENU = """        if (p4LanScope != null || p4OverlayState != null) {
            add(p4DelayLabel(), "AD01.25") { openP4Delay() }
        }
        if (p4LanScope != null) {
            add("Chỉ Vietsub AI", "AD01.20") { setP4VoiceMode("SUBS") }
            add("Thuyết minh Mai Anh", "AD01.21") { setP4VoiceMode("VOICE", P4VoiceoverLanClient.MAI_ANH) }
            add("Thuyết minh Duyên Hà My", "AD01.24") { setP4VoiceMode("VOICE", P4VoiceoverLanClient.HA_MY) }
            add("Vietsub AI + thuyết minh", "AD01.22") { setP4VoiceMode("BOTH") }
            add("Chỉ âm gốc (tắt AI)", "AD01.23") { setP4VoiceMode("ORIGINAL") }
        }
"""

def once(text: str, old: str, new: str) -> str:
    if text.count(old) != 1:
        raise ValueError("P4_VOICE_CURRENT_ANCHOR_DRIFT " + old.strip()[:80])
    return text.replace(old, new, 1)

# Exact historical P4 block used by the existing pinned composition.
CAPSULE_OLD_STYLE = """    /** One rounded translucent patch per *visual* subtitle line.
     * TextView's normal background spans the longest line and obscures video. */
    private fun styledP4Text(text: String): CharSequence {
        if (!p4BackgroundEnabled() || text.isEmpty()) return text
        val density = resources.displayMetrics.density
        val padded = android.text.SpannableString(text)
        padded.setSpan(object : android.text.style.LineBackgroundSpan {
            override fun drawBackground(
                canvas: android.graphics.Canvas, paint: android.graphics.Paint,
                left: Int, right: Int, top: Int, baseline: Int, bottom: Int,
                value: CharSequence, start: Int, end: Int, lineNumber: Int,
            ) {
                // The callback is per rendered line, including automatic wrapping.
                // Trim a trailing newline/whitespace so it does not extend the patch.
                var last = end
                while (last > start && value[last - 1].isWhitespace()) last--
                if (last <= start) return
                val lineWidth = paint.measureText(value, start, last)
                val padX = 12f * density
                val padY = 3f * density
                val center = (left + right) / 2f
                val bg = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    color = android.graphics.Color.argb(155, 0, 0, 0)
                }
                canvas.drawRoundRect(center - lineWidth / 2f - padX,
                    top.toFloat() - padY, center + lineWidth / 2f + padX,
                    bottom.toFloat() + padY, 8f * density, 8f * density, bg)
            }
        }, 0, padded.length, android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        return padded
    }

    private fun applyP4Background(view: android.widget.TextView) {
        // No view-wide rectangle. Rebuild the per-line span without reloading media.
        val raw = view.text.toString()
        view.background = null
        view.text = styledP4Text(raw)
    }

"""
CAPSULE_NEW_STYLE = """    private fun applyP4Background(view: P4SubtitleCapsuleView) {
        view.setCapsuleEnabled(p4BackgroundEnabled())
        // Keep the existing text width and bottom baseline when toggled.
        val density = resources.displayMetrics.density
        val margin = (32 * density).toInt()
        view.maxWidth = resources.displayMetrics.widthPixels - 2 * margin +
            view.paddingLeft + view.paddingRight
        val params = view.layoutParams as? android.widget.FrameLayout.LayoutParams
        if (params != null) {
            params.bottomMargin = (54 * density).toInt() - view.paddingBottom
            view.layoutParams = params
        }
    }

"""

def patch_capsule(text: str) -> str:
    """Replace only the AI cue appearance; retain menu/prefs/clock/lifecycle."""
    text = once(text, CAPSULE_OLD_STYLE, CAPSULE_NEW_STYLE)
    text = once(text, "private var p4OverlayView: android.widget.TextView?",
                "private var p4OverlayView: P4SubtitleCapsuleView?")
    text = once(text, "private fun ensureP4OverlayView(): android.widget.TextView",
                "private fun ensureP4OverlayView(): P4SubtitleCapsuleView")
    text = once(text, "val view = android.widget.TextView(this).apply {",
                "val view = P4SubtitleCapsuleView(this).apply {")
    text = once(text, "view.text = styledP4Text(text)", "view.text = text")
    return text

def patch_activity(text: str) -> str:
    if "p4VoiceController:" in text:
        raise ValueError("P4_VOICE_ALREADY_APPLIED")
    text = patch_capsule(text)
    text = once(text, "    private var p4ActivationInFlight = false",
                VOICE_FIELDS + "    private var p4ActivationInFlight = false")
    text = once(text, START.splitlines()[0], START)
    text = once(text, "    private fun unbindP4Session() {",
                "    private fun unbindP4Session() {\n        stopP4Voice()")
    text = once(text, CANCEL_BODY, "                cancelP3ViewerAndP4(current)")
    # This anchor follows the durable import, receiver ACK and live-session check.
    text = once(text, '                                android.util.Log.i("TorrentTV-Vietsub", "P4_TV_OVERLAY_INSTALLED")',
                '''                                val firstReady = p4ReadySession != sid
                                p4ReadySession = sid
                                p4ReadyCount = offer.translatedCount
                                p4ReadyTotal = offer.totalCount
                                p4VoiceController?.setEmbeddedIndex(offer.coverage == "embedded_index")
                                if (firstReady) showMessage(
                                    "Vietsub AI đã sẵn sàng", false)
                                android.util.Log.i("TorrentTV-Vietsub", "P4_TV_OVERLAY_INSTALLED")''')
    text = once(text, '"Tắt Vietsub AI" else "Bật Vietsub AI", "AD01.10")',
                'p4ReadyLabel() else "Bật Vietsub AI", "AD01.10")')
    text = once(text, '        add(if (p4BackgroundEnabled()) "Nền mờ phụ đề: Bật"',
                MENU + '        add(if (p4BackgroundEnabled()) "Nền mờ phụ đề: Bật"')
    # VOICE is a presentation choice, including pauses and missing WAVs.
    # No native track changes, no lost G1 cursor or persistent OFF on VOICE.
    text = once(text, 'val text = if (nativeSelected || session.error != null) "" else',
                'val text = if (nativeSelected || session.error != null ||\n' +
                '                (p4VoiceMode == "VOICE")) "" else')
    text = once(text, "state.timeline.textAt(engine.positionMs)",
                "state.timeline.textAt(P4VoiceoverTimeline.cuePosition(engine.positionMs, p4CurrentDelay()))")
    if text.count("engine.seekTo(t)") != 2:
        raise ValueError("P4_VOICE_SEEK_ANCHOR_DRIFT")
    text = text.replace("engine.seekTo(t)", "p4ResetVoiceOnSeek(t); engine.seekTo(t)")
    text = once(text, "seeker.take()?.let { engine.seekTo(it) }",
                "seeker.take()?.let { p4ResetVoiceOnSeek(it); engine.seekTo(it) }")
    return text

def patch_vlc(text: str) -> str:
    # The upstream VLC engine remains untouched by narration.
    return text

def apply(root: Path) -> None:
    package = root / "android/app/src/main/java/com/spacesarmat/omp/player"
    activity, vlc = package / "PlayerActivity.kt", package / "VlcEngine.kt"
    # Prepare all changes before writing any composed source.
    patched = [(activity, patch_activity(activity.read_text(encoding="utf-8"))),
               (vlc, patch_vlc(vlc.read_text(encoding="utf-8")))]
    native = Path(__file__).resolve().parents[1] / "p4-auto-sub"
    for name in NATIVE:
        target = package / name
        if target.exists():
            raise ValueError("P4_VOICE_NATIVE_ALREADY_PRESENT")
        patched.append((target, (native / name).read_text(encoding="utf-8")))
    for target, data in patched:
        target.write_text(data, encoding="utf-8", newline="")
    print("P4_VOICE_CURRENT_COMPOSITION_APPLIED_NOT_ANDROID_BUILT")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-root", type=Path, required=True)
    args = parser.parse_args()
    apply(args.source_root.resolve(strict=True))
