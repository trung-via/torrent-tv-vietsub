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
    private var p4BalancedEngine: VlcEngine? = null

    private fun p4OriginalReduction(): Int =
        P4OriginalAudioBalance.normalize(getSharedPreferences("p4_voice_settings", MODE_PRIVATE)
            .getInt("original_reduction", 15))

    private fun p4OriginalBalanceLabel(): String =
        "Giảm âm gốc khi thuyết minh: " + p4OriginalReduction() + "%"

    private fun p4RestoreOriginalBalance() {
        p4BalancedEngine?.p4SetOriginalReduction(0)
        p4BalancedEngine = null
    }

    private fun p4ApplyOriginalBalance() {
        val vlc = engine as? VlcEngine
        if (p4BalancedEngine !== vlc) p4RestoreOriginalBalance()
        if (vlc == null || p4LanScope == null || p4VoiceController == null ||
            !::session.isInitialized || !session.firstFrame ||
            p4VoiceMode !in setOf("VOICE", "BOTH")) {
            p4RestoreOriginalBalance()
            return
        }
        p4BalancedEngine = vlc
        vlc.p4SetOriginalReduction(p4OriginalReduction())
    }

    private fun openP4OriginalBalance() {
        val levels = P4OriginalAudioBalance.LEVELS
        android.app.AlertDialog.Builder(this)
            .setTitle("Giảm âm lượng phim gốc khi thuyết minh")
            .setSingleChoiceItems(levels.map { if (it == 0) "Không giảm" else "Giảm $it%" }.toTypedArray(),
                levels.indexOf(p4OriginalReduction())) { dialog, which ->
                getSharedPreferences("p4_voice_settings", MODE_PRIVATE).edit()
                    .putInt("original_reduction", levels[which]).apply()
                p4ApplyOriginalBalance()
                dialog.dismiss()
            }
            .setNegativeButton("Hủy", null)
            .show()
    }
    // Volatile intent from the existing paired F3 one-shot, consumed on first exact P4 bind.
    private var p4Flow3VoiceRequest: PlayRequest? = null
    // One presentation offset for the current PlayRequest/item only.
    // Keep it across P4 rebinds; never carry it to another film.
    private var p4DelayRequest: PlayRequest? = null
    private var p4DelayIndex = -1
    private val p4Delay = P4VoiceoverTimeline.PresentationDelay()

    private fun p4CurrentDelay(): Long {
        val r = if (::session.isInitialized) session.request else null
        val i = if (r != null) index() else -1
        if (r == null || r !== p4DelayRequest || i != p4DelayIndex) {
            p4DelayRequest = r
            p4DelayIndex = i
            p4Delay.resetMedia()
        }
        return p4Delay.value
    }

    private fun p4SetVerifiedPresentationOffset(sourceSha: String, offsetMs: Long) {
        p4CurrentDelay()
        p4Delay.applyVerified(sourceSha, offsetMs)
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
                    p4Delay.setManual(next)
                    p4VoiceController?.setDelayMs(p4Delay.value)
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
        p4RestoreOriginalBalance()
        p4VoiceController?.close()
        p4VoiceController = null
        p4ReadySession = null
        p4ReadyCount = 0
        p4ReadyTotal = 0
        p4VoiceMode = "SUBS"
    }

    private val p4VoiceTick = object : Runnable {
        override fun run() {
            val scope = p4LanScope ?: run { p4RestoreOriginalBalance(); return }
            val r = if (::session.isInitialized) session.request else null
            val media = if (r == null) null else P1ProductionSubtitles.mediaKey(r, index())
            if (closedSent || isFinishing || isDestroyed || r == null ||
                media == null || engine !is VlcEngine ||
                P1ProductionSubtitles.automaticChoice(applicationContext, r, index()) != "ON") {
                stopP4Voice()
                return
            }
            p4ApplyOriginalBalance()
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
        p4ApplyOriginalBalance()
    }

    private fun cancelP3ViewerAndP4(current: PlayRequest?) {
        p4Flow3VoiceRequest = null
""" + "\n".join(line[8:] for line in CANCEL_BODY.splitlines()) + """
    }

"""

START = """        p4LanScope = P4LanScope(host, port, sessionId, secret.clone(), certPinSha256)
        p4VoiceController = P4VoiceoverController(
            host, port, sessionId, P1ProductionSubtitles.mediaKey(r, index()).orEmpty(),
            sourceSha256, secret, certPinSha256)
        p4VoiceMode = "SUBS"
        handler.post(p4VoiceTick)
        val autoVoice = r != null && p4Flow3VoiceRequest === r && index() == r.index
        p4Flow3VoiceRequest = null
        if (autoVoice) setP4VoiceMode("VOICE")"""

MENU = """        if (p4LanScope != null || p4OverlayState != null) {
            add(p4DelayLabel(), "AD01.25") { openP4Delay() }
        }
        if (p4LanScope != null) {
            add("Chỉ Vietsub AI", "AD01.20") { setP4VoiceMode("SUBS") }
            add("Thuyết minh Mai Anh", "AD01.21") { setP4VoiceMode("VOICE", P4VoiceoverLanClient.MA_V1) }
            add("Thuyết minh Hà My", "AD01.24") { setP4VoiceMode("VOICE", P4VoiceoverLanClient.HM_V1) }
            add("Thuyết minh An Nhiên", "AD01.27") { setP4VoiceMode("VOICE", P4VoiceoverLanClient.HR01) }
            add("Thuyết minh Minh Châu", "AD01.28") { setP4VoiceMode("VOICE", P4VoiceoverLanClient.HR03) }
            add("Vietsub AI + thuyết minh", "AD01.22") { setP4VoiceMode("BOTH") }
            add(p4OriginalBalanceLabel(), "AD01.29") { openP4OriginalBalance() }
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

# Exact menu inherited from pinned P4/P3 composition. Device-level revoke
# remains available in the store for maintenance, not the playback menu.
UNPAIR_MENU = """        val savedPc = P4PairingStore(applicationContext).load()
        if (savedPc != null) {
            savedPc.deviceSecret.fill(0)
            add("Ngắt ghép đôi PC Vietsub AI (nâng cao)", "AD01.12") {
                handler.removeCallbacks(p3ActivationTick)
                p3ActivationAttempts = 0
                p4ActivationGeneration++
                p4ActivationInFlight = false
                if (::session.isInitialized) {
                    P3SelectedMediaPublisher.cancelViewer(
                        applicationContext, session.request, index(), engine is VlcEngine)
                }
                P3SelectedMediaPublisher.setEnabled(applicationContext, false)
                stopP4LanSession()
                val revoked = P4PairingStore(applicationContext).revoke()
                showMessage(if (revoked) "Đã hủy ghép đôi." else "Không thể hủy ghép đôi.", !revoked)
            }
        }
"""

def patch_activity(text: str) -> str:
    if "p4VoiceController:" in text:
        raise ValueError("P4_VOICE_ALREADY_APPLIED")
    # Disable the complete pause card while preserving the non-paused credits path
    # and the existing NONE branch's skip-button position/reset.
    text = once(text, "        val mode = DonateQr.mode(enabled, session.error != null, paused, flow.countdown >= 0 && hasNext(), pos, dur, skips.info(index())?.creditsMs)",
                "        val mode = if (paused) DonateQr.NONE else DonateQr.mode(enabled, session.error != null, paused, flow.countdown >= 0 && hasNext(), pos, dur, skips.info(index())?.creditsMs)")
    text = once(text, UNPAIR_MENU, "")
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

# Final composed helper retains the existing atomic G1 digest registry and rollback.
_EMBEDDED_CACHE_RULES = [
  [
    "ctx: Context, bytes: ByteArray, r: PlayRequest, i: Int, expectedMediaKey: String,\n    ): Boolean {",
    "ctx: Context, bytes: ByteArray, r: PlayRequest, i: Int, expectedMediaKey: String,\n        embeddedSource: String? = null,\n    ): Boolean {"
  ],
  [
    "return saveVerifiedBytes(ctx, bytes, r, i, automatic = true)",
    "return saveVerifiedBytes(ctx, bytes, r, i, automatic = true, embeddedSource = embeddedSource)"
  ],
  [
    "        val oldBytes: ByteArray?,\n    )",
    "        val oldBytes: ByteArray?,\n        val oldEmbeddedSource: String? = null,\n    )"
  ],
  [
    "return AutomaticBefore(key, oldSha, oldExt, oldBytes)",
    "val oldSource = p.getString(\"embedded.$key\", null)\n        if (oldSource != null && !digestRx.matches(oldSource)) return null\n        return AutomaticBefore(key, oldSha, oldExt, oldBytes, oldSource)"
  ],
  [
    "ctx: Context, before: AutomaticBefore, expectedNewBytes: ByteArray,\n    ): Boolean {",
    "ctx: Context, before: AutomaticBefore, expectedNewBytes: ByteArray,\n        expectedEmbeddedSource: String? = null,\n    ): Boolean {"
  ],
  [
    "p.getString(\"ext.${before.mediaKey}\", null) != newDigest.ext) {",
    "p.getString(\"ext.${before.mediaKey}\", null) != newDigest.ext ||\n            p.getString(\"embedded.${before.mediaKey}\", null) != expectedEmbeddedSource) {"
  ],
  [
    "        return edit.commit()\n    }\n\n    private fun mediaKeyFromSnapshot",
    "        if (before.oldEmbeddedSource == null || before.oldSha == null)\n            edit.remove(\"embedded.${before.mediaKey}\")\n        else edit.putString(\"embedded.${before.mediaKey}\", before.oldEmbeddedSource)\n        return edit.commit()\n    }\n\n    private fun mediaKeyFromSnapshot"
  ],
  [
    "ctx: Context, bytes: ByteArray, r: PlayRequest, i: Int, automatic: Boolean,\n    ): Boolean {",
    "ctx: Context, bytes: ByteArray, r: PlayRequest, i: Int, automatic: Boolean,\n        embeddedSource: String? = null,\n    ): Boolean {"
  ],
  [
    "        if (!automatic) edit.remove(\"ai.$k\")\n        if (!edit.commit()) {",
    "        if (!automatic) edit.remove(\"ai.$k\")\n        if (embeddedSource != null) {\n            if (!automatic || v.ext != \"srt\" || !digestRx.matches(embeddedSource)) {\n                if (created) target.delete()\n                return false\n            }\n            edit.putString(\"embedded.$k\", embeddedSource)\n        } else edit.remove(\"embedded.$k\")\n        if (!edit.commit()) {"
  ],
  [
    "    fun hasSaved(ctx: Context, r: PlayRequest?, i: Int): Boolean {",
    "    /** Exact validated cached bytes and ON choice bind a read-only Embedded reattach. */\n    @Synchronized internal fun savedEmbeddedSource(\n        ctx: Context, r: PlayRequest?, i: Int, bytes: ByteArray,\n    ): String? {\n        val k = mediaKey(r, i) ?: return null\n        if (automaticChoice(ctx, r, i) != \"ON\") return null\n        val p = prefs(ctx)\n        if (p.getString(\"sha.$k\", null) != sha(bytes) || p.getString(\"ext.$k\", null) != \"srt\") return null\n        return p.getString(\"embedded.$k\", null)?.takeIf { digestRx.matches(it) }\n    }\n\n    fun hasSaved(ctx: Context, r: PlayRequest?, i: Int): Boolean {"
  ],
  [
    "!p.edit().remove(\"sha.$k\").remove(\"ext.$k\").remove(\"selection.$k\").commit()",
    "!p.edit().remove(\"sha.$k\").remove(\"ext.$k\").remove(\"selection.$k\").remove(\"embedded.$k\").commit()"
  ]
]
_EMBEDDED_ACTIVITY_RULES = [
  [
    "        p4OverlayState = P4OverlayState(r, idx, engine, \"saved-local\", timeline)",
    "        val embeddedSource = P1ProductionSubtitles.savedEmbeddedSource(applicationContext, r, idx, saved.first)\n        p4OverlayState = P4OverlayState(r, idx, engine, embeddedSource ?: \"saved-local\", timeline,\n            coverage = if (embeddedSource != null) \"embedded_index\" else \"prefix\")"
  ],
  [
    "        android.util.Log.i(\"TorrentTV-Vietsub\", \"P4_TV_SAVED_OVERLAY_RESTORED\")",
    "        android.util.Log.i(\"TorrentTV-Vietsub\", \"P4_TV_SAVED_OVERLAY_RESTORED\")\n        if (embeddedSource != null && P3SelectedMediaPublisher.enabled(applicationContext)) {\n            // Reuse the existing bounded activation tick; no new viewer-tap or acquisition.\n            p3ActivationAttempts = 0\n            handler.removeCallbacks(p3ActivationTick)\n            handler.postDelayed(p3ActivationTick, 3_000L)\n        }"
  ],
  [
    "    private fun beginP4Activation() {",
    "    private fun beginP4Activation(expectedEmbeddedSource: String? = null) {"
  ],
  [
    "                val started = same && startP4LanSession(",
    "                val sourceStillMatches = expectedEmbeddedSource == null ||\n                    (restoredEmbeddedSource() == expectedEmbeddedSource &&\n                     P1ProductionSubtitles.automaticChoice(applicationContext, r, idx) == \"ON\" &&\n                     (result.sourceSha256 == expectedEmbeddedSource ||\n                      P1ProductionSubtitles.automaticSourceMode(applicationContext, r, idx) == \"embedded\"))\n                val started = same && sourceStillMatches && startP4LanSession("
  ],
  [
    "                            before != null && P1ProductionSubtitles.importAutomaticBytes(\n                                applicationContext, bytes, r, idx, nowKey)",
    "                            before != null &&\n                            (old == null || old.request !== r || old.itemIndex != idx ||\n                             old.appliedSessionId != null || old.coverage != \"embedded_index\" ||\n                             old.sourceSha256 == offer.sourceSha256 || offer.coverage == \"embedded_index\") &&\n                            P1ProductionSubtitles.importAutomaticBytes(\n                                applicationContext, bytes, r, idx, nowKey,\n                                if (offer.coverage == \"embedded_index\") offer.sourceSha256 else null)"
  ],
  [
    "                                        applicationContext, before, bytes)",
    "                                        applicationContext, before, bytes,\n                                        if (offer.coverage == \"embedded_index\") offer.sourceSha256 else null)"
  ],
  [
    "    private var p3ActivationAttempts = 0",
    "    private fun restoredEmbeddedSource(): String? {\n        val state = p4OverlayState ?: return null\n        if (state.coverage != \"embedded_index\" || state.appliedSessionId != null ||\n            !::session.isInitialized || session.request !== state.request || index() != state.itemIndex ||\n            engine !== state.playbackEngine || engine !is VlcEngine ||\n            P1ProductionSubtitles.automaticChoice(applicationContext, state.request, state.itemIndex) != \"ON\") return null\n        return state.sourceSha256\n    }\n\n    private var p3ActivationAttempts = 0"
  ],
  [
    "            if (!P3SelectedMediaPublisher.viewerRequested(\n                    applicationContext, playing, index(), engine is VlcEngine)) return",
    "            val explicit = P3SelectedMediaPublisher.viewerRequested(\n                    applicationContext, playing, index(), engine is VlcEngine)\n            val restored = if (explicit) null else restoredEmbeddedSource()\n            if (!explicit && (restored == null || !P3SelectedMediaPublisher.enabled(applicationContext))) return"
  ],
  [
    "                if (p3ActivationAttempts > 0) {",
    "                if (explicit && p3ActivationAttempts > 0) {"
  ],
  [
    "                p3ActivationAttempts++\n                beginP4Activation()",
    "                p3ActivationAttempts++\n                beginP4Activation(expectedEmbeddedSource = restored)"
  ],
  [
    "            return \"Tắt Vietsub AI · Sẵn sàng (${p4ReadyCount}/${p4ReadyTotal})\"",
    "            return if (p4OverlayState?.coverage == \"embedded_index\")\n                \"Tắt Vietsub AI · Chỉ mục (${p4ReadyCount}/${p4ReadyTotal})\"\n            else \"Tắt Vietsub AI · Sẵn sàng (${p4ReadyCount}/${p4ReadyTotal})\""
  ],
  [
    "        return \"Tắt Vietsub AI · Đang chờ bản dịch\"",
    "        if (restoredEmbeddedSource() != null) return \"Tắt Vietsub AI · Bản dịch đã lưu (một phần)\"\n        return \"Tắt Vietsub AI · Đang chờ bản dịch\""
  ],
  [
    "        p4VoiceMode = \"SUBS\"\n        handler.post(p4VoiceTick)",
    "        p4VoiceController?.setEmbeddedIndex(restoredEmbeddedSource() == sourceSha256)\n        p4VoiceMode = \"SUBS\"\n        handler.post(p4VoiceTick)"
  ],
  [
    "        if (p4LanScope != null) stopP4LanSession()\n        if (current != null) {",
    "        if (p4LanScope != null) stopP4LanSession()\n        else if (restoredEmbeddedSource() != null) {\n            P1ProductionSubtitles.setAutomaticOptIn(applicationContext, current, index(), false)\n            clearP4Overlay()\n        }\n        if (current != null) {"
  ],
  [
    "        add(if (p4LanScope != null || p4ActivationInFlight ||\n                (::session.isInitialized &&",
    "        add(if (p4LanScope != null || p4ActivationInFlight || restoredEmbeddedSource() != null ||\n                (::session.isInitialized &&"
  ],
  [
    "            if (p4LanScope != null || p4ActivationInFlight || waiting) {",
    "            if (p4LanScope != null || p4ActivationInFlight || waiting || restoredEmbeddedSource() != null) {"
  ],
  [
    "                                    \"Vietsub AI đã sẵn sàng\", false)",
    "                                    if (offer.coverage == \"embedded_index\") \"Đã có Vietsub AI theo dữ liệu phim\"\n                                    else \"Vietsub AI đã sẵn sàng\", false)"
  ]
]

def patch_embedded_cache(text: str) -> str:
    for old, new in _EMBEDDED_CACHE_RULES:
        text = once(text, old, new)
    return text


def patch_embedded_activity(text: str) -> str:
    for old, new in _EMBEDDED_ACTIVITY_RULES:
        text = once(text, old, new)
    return text



# EF-R05C: source intent belongs to the existing P3 session and G1 per-media
# preferences. No second transport or worker; old auto preference defaults
# to "auto", and old cached files remain usable in their original mode.
def patch_flow3_admission(text: str) -> str:
    return once(text, '''        if (current.requestedByViewer) return true
        if (!P1ProductionSubtitles.selectAutomaticSource(
                ctx, request, selectedIndex, current.sourceMode)) return false
        if (previous !== current) {''',
                '''        val flow3Id = if (flow3) request.flow3Vietsub else null
        if (flow3 && (flow3Id == null || selectedIndex != request.index)) return false
        if (!current.requestedByViewer && !P1ProductionSubtitles.selectAutomaticSource(
                ctx, request, selectedIndex, current.sourceMode)) return false
        // Preserve the existing durable one-shot key. Reserve only after local
        // admission and before any P3 enqueue; never release on transport uncertainty.
        if (flow3Id != null && !ctx.getSharedPreferences("ttv-flow3-vietsub-v1", Context.MODE_PRIVATE)
                .edit().putBoolean(flow3Id, true).commit()) return false
        if (current.requestedByViewer) return true
        if (previous !== current) {''')


def patch_manual_publisher(text: str) -> str:
    text = once(text, '"PLAYBACK_CLOSED", "VIEWER_VIETSUB_REQUESTED",',
                '"PLAYBACK_CLOSED", "VIEWER_VIETSUB_REQUESTED", "VIEWER_EMBEDDED_REQUESTED", "VIEWER_F3_REQUESTED", "VIEWER_RESET_REQUESTED",')
    text = once(text, '        val kind: String,\n    ) {',
                '        val kind: String,\n        val sourceMode: String = "auto",\n    ) {')
    text = once(text, 'val selected = Current(randomHex(), hash, fileIndex, mediaKey, kind)',
                '''val selected = Current(randomHex(), hash, fileIndex, mediaKey, kind,
            P1ProductionSubtitles.automaticSourceMode(ctx, request, itemIndex))''')
    text = once(text, '    internal fun requestViewer(\n        ctx: Context, request: PlayRequest?, selectedIndex: Int,\n        nativeVlc: Boolean, onDelivery: (Boolean) -> Unit,',
                '    internal fun requestViewer(\n        ctx: Context, request: PlayRequest?, selectedIndex: Int,\n        nativeVlc: Boolean, manualEmbedded: Boolean = false, flow3: Boolean = false, onDelivery: (Boolean) -> Unit,')
    text = once(text, 'previous.fileIndex == index && previous.mediaKey == mediaKey) previous',
                'previous.fileIndex == index && previous.mediaKey == mediaKey &&\n            previous.sourceMode == (if (flow3) "f3" else if (manualEmbedded) "embedded" else "auto")) previous')
    text = once(text, 'else Current(randomHex(), hash, index, mediaKey, "PLAY_REQUEST_ACCEPTED")',
                'else Current(randomHex(), hash, index, mediaKey, "PLAY_REQUEST_ACCEPTED", if (flow3) "f3" else if (manualEmbedded) "embedded" else "auto")')
    text = once(text, '        if (previous !== current) {',
                '''        if (current.requestedByViewer) return true
        if (!P1ProductionSubtitles.selectAutomaticSource(
                ctx, request, selectedIndex, current.sourceMode)) return false
        if (previous !== current) {''')
    text = patch_flow3_admission(text)
    text = once(text, '        if (current.requestedByViewer) return true\n        current.requestedByViewer = true',
                '        current.requestedByViewer = true')
    old = 'enqueue(ctx.applicationContext, current, "VIEWER_VIETSUB_REQUESTED", onDelivery)'
    if text.count(old) != 2:
        raise ValueError("P3_MANUAL_VIEWER_ANCHOR_DRIFT")
    text = text.replace(old, 'enqueue(ctx.applicationContext, current, viewerKind(current), onDelivery)')
    text = once(text, '    /** A current user\'s OFF/OTHER/manual choice revokes any pending request. */',
                '''    private fun viewerKind(current: Current) =
        when (current.sourceMode) {
            "f3" -> "VIEWER_F3_REQUESTED"
            "embedded" -> "VIEWER_EMBEDDED_REQUESTED"
            else -> "VIEWER_VIETSUB_REQUESTED"
        }

    private fun isViewerKind(kind: String) =
        kind in setOf("VIEWER_VIETSUB_REQUESTED", "VIEWER_EMBEDDED_REQUESTED", "VIEWER_F3_REQUESTED")

    /** A current user's OFF/OTHER/manual choice revokes any pending request. */''')
    text = once(text, 'enqueueStatus(ctx.applicationContext, current, isSame, choice)',
                '''val signedChoice = if (isSame && choice in setOf("ON", "REQUESTED")) {
            when (current.sourceMode) {
                "f3" -> "F3_$choice"
                "embedded" -> "EMBEDDED_$choice"
                else -> choice
            }
        } else choice
        enqueueStatus(ctx.applicationContext, current, isSame, signedChoice)''')
    text = text.replace('actualChoice == "REQUESTED"', 'actualChoice in setOf("REQUESTED", "EMBEDDED_REQUESTED", "F3_REQUESTED")')
    # Only replace the existing enqueue checks, not the new isViewerKind helper.
    start = text.index('    private fun enqueue(\n')
    end = text.index('    private fun postOnce(', start)
    part = text[start:end]
    if part.count('kind == "VIEWER_VIETSUB_REQUESTED"') != 4:
        raise ValueError("P3_MANUAL_ENQUEUE_ANCHOR_DRIFT")
    part = part.replace('kind == "VIEWER_VIETSUB_REQUESTED"', 'isViewerKind(kind)')
    part = once(part, 'postStatusOnce(paired, selected, true, "REQUESTED",',
                'postStatusOnce(paired, selected, true,\n                            when (selected.sourceMode) { "f3" -> "F3_REQUESTED"; "embedded" -> "EMBEDDED_REQUESTED"; else -> "REQUESTED" },')
    text = text[:start] + part + text[end:]
    text = once(text, '    private fun viewerKind(current: Current) =',
                '''    internal fun resetViewer(
        ctx: Context, request: PlayRequest?, selectedIndex: Int,
        nativeVlc: Boolean, onDelivery: (Boolean) -> Unit,
    ): Boolean {
        if (!enabled(ctx) || !nativeVlc || request?.engine != EngineMode.VLC) return false
        val item = request.queue.getOrNull(selectedIndex) ?: return false
        val hash = item.hash?.lowercase() ?: return false
        val index = item.fileIndex ?: return false
        val key = P1ProductionSubtitles.mediaKey(request, selectedIndex) ?: return false
        if (!HASH_RX.matches(hash) || index !in 0..65535 || !MEDIA_RX.matches(key)) return false
        val selected = Current(randomHex(), hash, index, key, "PLAY_REQUEST_ACCEPTED")
        active = selected
        val gen = generation.incrementAndGet()
        queue.execute {
            if (generation.get() != gen || active !== selected || !enabled(ctx)) {
                onDelivery(false)
                return@execute
            }
            var delivered = false
            val paired = P4PairingStore(ctx).load()
            if (paired != null) {
                try {
                    postStatusOnce(paired, selected, true, "OFF", statusSequence.incrementAndGet())
                    if (generation.get() == gen && active === selected)
                        delivered = postOnce(paired, selected, "VIEWER_RESET_REQUESTED")
                } catch (_: Exception) {
                    // The Owner ACK, not dispatch, determines success.
                } finally { paired.deviceSecret.fill(0) }
            }
            // ACK belongs to the captured film, even if playback switched.
            onDelivery(delivered)
        }
        return true
    }

    private fun viewerKind(current: Current) =''')
    return once(text, 'choice !in setOf("ON", "REQUESTED", "OFF", "OTHER")',
                'choice !in setOf("ON", "REQUESTED", "OFF", "OTHER", "EMBEDDED_ON", "EMBEDDED_REQUESTED", "F3_ON", "F3_REQUESTED")')


def patch_playback_activity(text: str) -> str:
    # Only the existing UI-thread periodic sample carries playback. Immediate
    # selection/OFF/CLOSED sends remain V2 and never restamp old positions.
    return once(text, "                    applicationContext, session.request, session.index,\n                    engine is VlcEngine)",
                "                    applicationContext, session.request, session.index,\n                    engine is VlcEngine, engine.positionMs,\n                    engine.playWhenReady && session.firstFrame, engine.isBuffering)")


def patch_playback_publisher(text: str) -> str:
    # Versioned observation on the original signed /p3/state route.
    text = once(text, "    internal fun sample(\n        ctx: Context, request: PlayRequest?, selectedIndex: Int,\n        nativeVlc: Boolean,\n    ) {",
                "    private data class PlaybackSample(\n        val positionMs: Long, val playing: Boolean, val buffering: Boolean,\n        val sampledAt: Long,\n    )\n\n    internal fun sample(\n        ctx: Context, request: PlayRequest?, selectedIndex: Int,\n        nativeVlc: Boolean, positionMs: Long? = null,\n        playing: Boolean = false, buffering: Boolean = false,\n    ) {")
    text = once(text, "enqueueStatus(ctx.applicationContext, current, isSame, signedChoice)",
                "val playback = if (isSame && positionMs != null &&\n            positionMs in 0L..999_999_999_999L)\n            PlaybackSample(positionMs, playing, buffering,\n                android.os.SystemClock.elapsedRealtime()) else null\n        enqueueStatus(ctx.applicationContext, current, isSame, signedChoice, playback)")
    text = once(text, "                              isActive: Boolean, actualChoice: String) {",
                "                              isActive: Boolean, actualChoice: String,\n                              playback: PlaybackSample? = null) {")
    text = once(text, "postStatusOnce(paired, selected, isActive, actualChoice,\n                    statusSequence.incrementAndGet())",
                "postStatusOnce(paired, selected, isActive, actualChoice,\n                    statusSequence.incrementAndGet(), playback)")
    text = once(text, "        isActive: Boolean, choice: String, sequence: Long,\n    ) {",
                "        isActive: Boolean, choice: String, sequence: Long,\n        playback: PlaybackSample? = null,\n    ) {")
    text = once(text, "        val canonical = \"$STATUS_SCHEMA\\n$bootId\\n$sequence\\n\" +",
                "        val sampleAge = playback?.let {\n            android.os.SystemClock.elapsedRealtime() - it.sampledAt\n        }\n        val observed = if (isActive && sampleAge != null && sampleAge in 0L..STATUS_TIMEOUT_MS)\n            playback else null\n        val schema = if (observed != null) \"TTV-P3-TV-STATE-V3\" else STATUS_SCHEMA\n        val extra = if (observed != null)\n            \"\\n\" + observed.positionMs + \"\\n\" + (if (observed.playing) \"1\" else \"0\") +\n            \"\\n\" + (if (observed.buffering) \"1\" else \"0\") + \"\\n\" + sampleAge\n            else \"\"\n        val canonical = \"$schema\\n$bootId\\n$sequence\\n\" +")
    text = once(text, "\"${current.fileIndex}\\n${current.mediaKey}\\n$flag\\n$choice\\n$sent\\n$nonce\"",
                "\"${current.fileIndex}\\n${current.mediaKey}\\n$flag\\n$choice\\n$sent\\n$nonce\" + extra")
    text = once(text, "            .put(\"schema\", STATUS_SCHEMA)",
                "            .put(\"schema\", schema)")
    text = once(text, "            .put(\"signature\", signature)\n            .toString().toByteArray(Charsets.UTF_8)\n        if (body.isEmpty() || body.size > 1024) return\n        postJson(paired, \"/p3/state\", body)",
                "            .put(\"signature\", signature)\n        if (observed != null) {\n            body.put(\"position_ms\", observed.positionMs)\n                .put(\"playing\", observed.playing)\n                .put(\"buffering\", observed.buffering)\n                .put(\"sample_age_ms\", sampleAge)\n        }\n        val wire = body.toString().toByteArray(Charsets.UTF_8)\n        if (wire.isEmpty() || wire.size > 1024) return\n        postJson(paired, \"/p3/state\", wire)")
    return text


def patch_manual_cache(text: str) -> str:
    text = once(text, '    fun hasSaved(ctx: Context, r: PlayRequest?, i: Int): Boolean {',
                '''    internal fun automaticSourceMode(ctx: Context, r: PlayRequest?, i: Int): String {
        val k = mediaKey(r, i) ?: return "auto"
        return when (prefs(ctx).getString("sourceMode.$k", "auto")) {
            "embedded" -> "embedded"
            "f3" -> "f3"
            else -> "auto"
        }
    }

    @Synchronized internal fun selectAutomaticSource(
        ctx: Context, r: PlayRequest?, i: Int, mode: String,
    ): Boolean {
        val k = mediaKey(r, i) ?: return false
        if (mode !in setOf("auto", "embedded", "f3")) return false
        // A new source tap is REQUESTED, not ON, until P4 activation.
        return prefs(ctx).edit().putString("sourceMode.$k", mode)
            .remove("ai.$k").putString("selection.$k", "off").commit()
    }

    private fun sourceMatches(p: android.content.SharedPreferences, k: String): Boolean =
        p.getString("savedMode.$k", "auto") == p.getString("sourceMode.$k", "auto")

    fun hasSaved(ctx: Context, r: PlayRequest?, i: Int): Boolean {''')
    text = once(text, '        val choice = p.getString("selection.$k", null)\n        if (choice != "on")',
                '''        val choice = p.getString("selection.$k", null)
        if (p.getBoolean("ai.$k", false) && !sourceMatches(p, k))
            return ItemTransition(listOf(TrackPick(off = true)))
        if (choice != "on")''')
    text = once(text, '        var currentTrusted = false\n        var warning: String? = null',
                '        var currentTrusted = false\n        var currentSourceMismatch = false\n        var warning: String? = null')
    text = once(text, '            val stored = p.getString("sha.$k", null) ?: continue',
                '''            if (p.getBoolean("ai.$k", false) && !sourceMatches(p, k)) {
                if (i == r.index) currentSourceMismatch = true
                continue
            }
            val stored = p.getString("sha.$k", null) ?: continue''')
    text = once(text, '        if (!modified && warning == null && !currentTrusted) return Prepared(r)',
                '''        if (currentSourceMismatch) return Prepared(
            r.copy(queue = queue, subPick = listOf(TrackPick(off = true)), subtitlesOn = false))
        if (!modified && warning == null && !currentTrusted) return Prepared(r)''')
    text = once(text, '        if (p.getString("selection.$k", null) != "on") return null\n        val digest',
                '        if (p.getString("selection.$k", null) != "on" || !sourceMatches(p, k)) return null\n        val digest')
    text = once(text, '        val oldEmbeddedSource: String? = null,\n    )',
                '        val oldEmbeddedSource: String? = null,\n        val oldSavedMode: String? = null,\n    )')
    text = once(text, 'return AutomaticBefore(key, oldSha, oldExt, oldBytes, oldSource)',
                'return AutomaticBefore(key, oldSha, oldExt, oldBytes, oldSource, p.getString("savedMode.$key", null))')
    text = once(text, '        else edit.putString("embedded.\u0024{before.mediaKey}", before.oldEmbeddedSource)\n        return edit.commit()',
                '''        else edit.putString("embedded.\u0024{before.mediaKey}", before.oldEmbeddedSource)
        if (before.oldSavedMode == null || before.oldSha == null)
            edit.remove("savedMode.\u0024{before.mediaKey}")
        else edit.putString("savedMode.\u0024{before.mediaKey}", before.oldSavedMode)
        return edit.commit()''')
    text = once(text, '        } else edit.remove("embedded.$k")\n        if (!edit.commit()) {',
                '''        } else edit.remove("embedded.$k")
        if (automatic) edit.putString("savedMode.$k", automaticSourceMode(ctx, r, i))
        else edit.remove("savedMode.$k")
        if (!edit.commit()) {''')
    text = once(text, '.remove("selection.$k").remove("embedded.$k").commit()',
                '.remove("selection.$k").remove("embedded.$k").remove("savedMode.$k").remove("sourceMode.$k").commit()')
    text = once(text, '    internal fun automaticSourceMode(ctx: Context, r: PlayRequest?, i: Int): String {',
                '''    @Synchronized internal fun resetSavedHistory(ctx: Context, r: PlayRequest?, i: Int): Boolean {
        val k = mediaKey(r, i) ?: return false
        val p = prefs(ctx)
        val old = p.getString("sha.$k", null)
        val ext = p.getString("ext.$k", null)
        // Remove only the exact per-media saved pointer and file; original
        // native torrent tracks and shared Owner media remain untouched.
        if (!p.edit().remove("sha.$k").remove("ext.$k").remove("ai.$k")
            .remove("embedded.$k").remove("savedMode.$k").remove("sourceMode.$k")
            .putString("selection.$k", "off").commit()) return false
        if (old != null && digestRx.matches(old) && ext in listOf("srt", "vtt"))
            file(ctx, k, Validated(ext!!, old)).delete()
        return true
    }

    internal fun savedHistoryUris(ctx: Context, r: PlayRequest?, i: Int): Set<String> {
        val k = mediaKey(r, i) ?: return emptySet()
        val prefix = k.removePrefix("media.") + "."
        // A reset also hides a stale external ES already opened by VLC.
        // Bind to the exact app-private file URI and media-key prefix.
        return r?.queue?.getOrNull(i)?.subtitles.orEmpty().mapNotNull { sub ->
            if (sub.label != LABEL || !sub.url.startsWith("file://")) null
            else {
                val path = Uri.parse(sub.url).path
                val local = path?.let { File(it) }
                val leaf = local?.name.orEmpty()
                if (local?.parentFile == folder(ctx) &&
                    leaf.startsWith(prefix) &&
                    Regex("[0-9a-f]{64}\\\\.(srt|vtt)").matches(leaf.removePrefix(prefix)))
                    sub.url else null
            }
        }.toSet()
    }

    internal fun automaticSourceMode(ctx: Context, r: PlayRequest?, i: Int): String {''')
    return text


def patch_manual_activity(text: str) -> str:
    text = once(text, 'private fun requestVietsubForCurrent(current: PlayRequest?) {',
                '''private fun requestVietsubForCurrent(current: PlayRequest?, manualEmbedded: Boolean = false, flow3: Boolean = false) {
        if (p4ResetPending || p4ImportInFlight || g2Recovery != null) {
            showMessage("Đang cập nhật phụ đề, hãy thử lại.", true)
            return
        }
        if (current == null || engine !is VlcEngine || !::session.isInitialized ||
            session.request !== current) return
        if (flow3 && (manualEmbedded || current.flow3Vietsub == null || index() != current.index)) return
        if (manualEmbedded && (p4LanScope != null || p4ActivationInFlight ||
                p4OverlayState != null || P3SelectedMediaPublisher.viewerRequested(
                    applicationContext, current, index(), true))) {
            // Reuse the existing OFF path before switching sources, not a
            // second P4 session or a second job for the same media.
            cancelP3ViewerAndP4(current)
        }''')
    text = once(text, 'applicationContext, current, selectedIndex, engine is VlcEngine\n        ) { acknowledged ->',
                'applicationContext, current, selectedIndex, engine is VlcEngine, manualEmbedded, flow3\n        ) { acknowledged ->')
    text = once(text, '        if (allowed) {\n            p3ActivationAttempts = 0',
                '        if (allowed) {\n            p4Flow3VoiceRequest = if (flow3 && current.flow3Vietsub != null && selectedIndex == current.index) current else null\n            clearP4Overlay()\n            engine.selectSubtitle(null)\n            p3ActivationAttempts = 0')
    text = once(text, 'if (!consumed.edit().putBoolean(id, true).commit()) return\n        requestVietsubForCurrent(current)',
                '// The publisher reserves the same one-shot only after local admission.\n        requestVietsubForCurrent(current, flow3 = true)')
    text = once(text, 'showMessage("Đang gửi yêu cầu tìm Vietsub cho phim này đến PC...", false)',
                '''showMessage(if (manualEmbedded) "Đang đọc phụ đề có sẵn trong phim..."
                else "Đang gửi yêu cầu tìm Vietsub cho phim này đến PC...", false)''')
    text = once(text, '                beginP4Activation(expectedEmbeddedSource = restored)',
                '''                // Before a source-specific tap's P3 receipt, the PC
                // could still report the preceding source for the same film.
                if (!explicit || p3LastDelivery == true)
                    beginP4Activation(expectedEmbeddedSource = restored)''')
    text = once(text, '        add(if (p4BackgroundEnabled()) "Nền mờ phụ đề: Bật"',
                '''        val embeddedActive = ::session.isInitialized &&
            P1ProductionSubtitles.automaticSourceMode(applicationContext, session.request, index()) == "embedded" &&
            (p4LanScope != null || p4ActivationInFlight || restoredEmbeddedSource() != null ||
                P3SelectedMediaPublisher.viewerRequested(applicationContext, session.request, index(), engine is VlcEngine))
        add(if (embeddedActive) "Tắt dịch phụ đề có sẵn" else "Dịch phụ đề có sẵn trong phim", "AD01.26") {
            val current = if (::session.isInitialized) session.request else null
            if (embeddedActive) cancelP3ViewerAndP4(current)
            else requestVietsubForCurrent(current, manualEmbedded = true)
        }
        add(if (p4BackgroundEnabled()) "Nền mờ phụ đề: Bật"''')
    text = once(text, '    private fun requestVietsubForCurrent(',
                '''    private var p4ResetPending = false

    private fun resetVietsubHistory() {
        if (p4ResetPending || p4ImportInFlight || g2Recovery != null ||
            !::session.isInitialized || engine !is VlcEngine) return
        val current = session.request ?: return
        val idx = index()
        val oldSavedUris = P1ProductionSubtitles.savedHistoryUris(applicationContext, current, idx)
        cancelP3ViewerAndP4(current)
        P1ProductionSubtitles.setAutomaticOptIn(applicationContext, current, idx, false)
        clearP4Overlay()
        engine.selectSubtitle(null)
        P4OwnerBootstrap.consume(applicationContext)
        if (!P3SelectedMediaPublisher.setEnabled(applicationContext, true)) {
            showMessage("Không thể reset: kiểm tra ghép PC.", true)
            return
        }
        p4ResetPending = true
        val admitted = P3SelectedMediaPublisher.resetViewer(
            applicationContext, current, idx, true
        ) { acknowledged ->
            handler.post {
                p4ResetPending = false
                val cleared = acknowledged &&
                    P1ProductionSubtitles.resetSavedHistory(applicationContext, current, idx)
                if (closedSent || isFinishing || isDestroyed || !::session.isInitialized ||
                    session.request !== current) return@post
                if (cleared) session.hideResetSavedTracks(idx, oldSavedUris)
                if (index() != idx) return@post
                showMessage(if (cleared) "Đã reset Vietsub AI. Chọn tìm hoặc dịch lại."
                    else "Chưa xác nhận reset Vietsub AI. Hãy thử lại.", !cleared)
            }
        }
        if (!admitted) {
            p4ResetPending = false
            showMessage("Không thể gửi yêu cầu reset.", true)
        }
    }

    private fun requestVietsubForCurrent(''')
    text = once(text, '        add(if (embeddedActive) "Tắt dịch phụ đề có sẵn"',
                '''        add("Reset Vietsub AI · Làm lại phim này", "AD01.30") {
            resetVietsubHistory()
        }
        add(if (embeddedActive) "Tắt dịch phụ đề có sẵn"''')
    text = once(text, '        val receiver = p4SignedReceiver ?: return "P4_NOT_PAIRED"',
                '''        if (P1ProductionSubtitles.automaticSourceMode(applicationContext, r, idx) == "embedded" &&
            offer.coverage != "embedded_index") return "P4_SOURCE_MODE_MISMATCH"
        val receiver = p4SignedReceiver ?: return "P4_NOT_PAIRED"''')
    text = once(text, 'showMessage("Vietsub AI chưa sẵn sàng. Có thể bật lại.", true)',
                '''showMessage(if (P1ProductionSubtitles.automaticSourceMode(applicationContext, playing, index()) == "embedded")
                    "Chưa có phụ đề nhúng phù hợp hoặc dữ liệu phim chưa đủ. Có thể thử lại."
                    else "Vietsub AI chưa sẵn sàng. Có thể bật lại.", true)''')
    return text


VLC_BALANCE = """    // Main-thread intent; actual volume state belongs to the existing VLC thread.
    private var p4OriginalReductionRequested = 0
    private val p4OriginalBalance = P4OriginalAudioBalance()

    internal fun p4SetOriginalReduction(percent: Int) {
        val next = P4OriginalAudioBalance.normalize(percent)
        if (released || next == p4OriginalReductionRequested) return
        p4OriginalReductionRequested = next
        call { p4ApplyVolumeOnVlcThread(next) }
    }

    private fun p4ApplyVolumeOnVlcThread(percent: Int) {
        // Do not touch Android system volume, AudioTrack narration or passthrough settings.
        try {
            if (!p4OriginalBalance.apply(percent, { mp.volume }, { mp.setVolume(it) == 0 })) {
                android.util.Log.w("TorrentTV-Vietsub", "P4_ORIGINAL_VOLUME_UNSUPPORTED")
            }
        } catch (_: Exception) {
            android.util.Log.w("TorrentTV-Vietsub", "P4_ORIGINAL_VOLUME_UNSUPPORTED")
        }
    }

"""

def patch_reset_session(text: str) -> str:
    text = once(text, '    fun subOptions(): List<SubOption> = TrackOptions.subs(engine.subtitleTracks(), item()?.subtitles ?: emptyList())',
                '''    private val resetSavedTracks = mutableSetOf<Pair<Int, String>>()

    internal fun hideResetSavedTracks(itemIndex: Int, uris: Set<String>) {
        for (uri in uris) resetSavedTracks.add(itemIndex to uri)
        if (index == itemIndex) {
            engine.selectSubtitle(null)
            pendingSub = null
            wantSub = false
        }
        ui.changed()
    }

    fun subOptions(): List<SubOption> {
        val files = item()?.subtitles ?: emptyList()
        return TrackOptions.subs(engine.subtitleTracks(), files).filter { option ->
            val uri = option.track?.external?.let { files.getOrNull(it)?.url }
            uri == null || (index to uri) !in resetSavedTracks
        }
    }''')
    return once(text, '        request = r\n        resume = LongArray',
                '        resetSavedTracks.clear()\n        request = r\n        resume = LongArray')


def patch_vlc(text: str) -> str:
    text = once(text, "    private fun setAudio(es: Int) {",
                VLC_BALANCE + "    private fun setAudio(es: Int) {")
    # Restore before replacing media, even when the same engine is reused.
    text = once(text, "    private fun start(m: EngineMedia, at: Long) {",
                "    private fun start(m: EngineMedia, at: Long) {\n        p4SetOriginalReduction(0)")
    text = once(text, "            p.stop()\n            p.release()",
                "            p4ApplyVolumeOnVlcThread(0)\n            p.stop()\n            p.release()")
    return text

def patch_presentation_activity(text: str) -> str:
    text = once(text,
        "        sourceSha256: String, secret: ByteArray, certPinSha256: String,\n    ): Boolean {",
        "        sourceSha256: String, secret: ByteArray, certPinSha256: String,\n        presentationOffsetMs: Long = 0L,\n    ): Boolean {")
    # Apply only after bindP4Session and automatic opt-in have succeeded.
    text = once(text,
        "        p4LanScope = P4LanScope(host, port, sessionId, secret.clone(), certPinSha256)",
        "        p4SetVerifiedPresentationOffset(sourceSha256, presentationOffsetMs)\n"
        "        p4LanScope = P4LanScope(host, port, sessionId, secret.clone(), certPinSha256)")
    import re
    pattern = r"(result\.sourceSha256,\s*result\.sessionSecret,\s*device\.certPinSha256)(\))"
    text, count = re.subn(pattern, r"\1, result.presentationOffsetMs\2", text)
    if count != 2:
        raise ValueError("P4_PRESENTATION_ACTIVATION_CALL_DRIFT " + str(count))
    return text


def patch_activation_client(text: str) -> str:
    text = once(text, "        val sessionSecret: ByteArray,\n", "        val sessionSecret: ByteArray,\n        val presentationOffsetMs: Long = 0L,\n")
    text = once(text, '            conn.setRequestProperty("Content-Type","application/json")',
        '            conn.setRequestProperty("Content-Type","application/json")\n'
        '            if (variant == null) conn.setRequestProperty("X-P4-Presentation-Offset", "v1")')
    old = """            val responseKeys = setOf("schema","media_key","nonce","session_id","source_sha256","auth") +
                (if (variant == null) emptySet() else setOf("variant"))
            if (keys != responseKeys ||
                data.getString("schema") != (if (variant == null) "TTV-P4-ACTIVATED-V1" else "TTV-P4-ACTIVATED-V2") ||"""
    new = """            val presentation = variant == null && data.optString("schema") == "TTV-P4-ACTIVATED-V3"
            val responseKeys = setOf("schema","media_key","nonce","session_id","source_sha256","auth") +
                (if (presentation) setOf("presentation_offset_ms") else if (variant == null) emptySet() else setOf("variant"))
            if (keys != responseKeys ||
                data.getString("schema") != (if (presentation) "TTV-P4-ACTIVATED-V3" else if (variant == null) "TTV-P4-ACTIVATED-V1" else "TTV-P4-ACTIVATED-V2") ||"""
    text = once(text, old, new)
    text = once(text, '            val responseCanonical = if (variant == null)', r"""            val offset = if (!presentation) 0L else when (val value = data.get("presentation_offset_ms")) {
                is Int -> value.toLong()
                is Long -> value
                else -> throw IllegalArgumentException("P4_PRESENTATION_OFFSET_INVALID")
            }
            if (offset !in -30_000L..30_000L) throw IllegalArgumentException("P4_PRESENTATION_OFFSET_INVALID")
            val responseCanonical = if (presentation)
                "TTV-P4-ACTIVATED-V3\n$mediaKey\n$nonce\n$session\n$source\n$offset"
            else if (variant == null)""")
    return once(text, "return Activated(session,source,derived)", "return Activated(session,source,derived,offset)")


def apply(root: Path) -> None:
    package = root / "android/app/src/main/java/com/spacesarmat/omp/player"
    activity, vlc = package / "PlayerActivity.kt", package / "VlcEngine.kt"
    # Prepare all changes before writing any composed source.
    g1 = package / "P1ProductionSubtitles.kt"
    publisher = package / "P3SelectedMediaPublisher.kt"
    player_session = package / "PlayerSession.kt"
    activation = package / "P4ActivationClient.kt"
    patched = [(activity, patch_presentation_activity(patch_playback_activity(patch_manual_activity(patch_embedded_activity(patch_activity(activity.read_text(encoding="utf-8"))))))),
               (activation, patch_activation_client(activation.read_text(encoding="utf-8"))),
               (g1, patch_manual_cache(patch_embedded_cache(g1.read_text(encoding="utf-8")))),
               (publisher, patch_playback_publisher(patch_manual_publisher(publisher.read_text(encoding="utf-8")))),
               (vlc, patch_vlc(vlc.read_text(encoding="utf-8"))),
               (player_session, patch_reset_session(player_session.read_text(encoding="utf-8")))]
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
