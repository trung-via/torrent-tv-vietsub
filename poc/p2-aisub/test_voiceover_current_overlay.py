"""Scoped source seam for current U5 overlay, no Android runtime."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "p2-source"))
from p4_voiceover_overlay import (patch_activity, patch_vlc, CANCEL_BODY, START,
                                  CAPSULE_OLD_STYLE, UNPAIR_MENU)

class VoiceCurrentOverlayTests(unittest.TestCase):
    def test_capsule_v3_follows_visual_lines_without_double_alpha(self):
        native = Path(__file__).resolve().parents[1] / "p4-auto-sub"
        source = (native / "P4SubtitleCapsuleView.kt").read_text(encoding="utf-8")
        for expected in ("for (line in lefts.indices)", "lefts[line] - px",
                         "rights[line] + px", "tops[line] - py", "tops[line + 1] + py",
                         "Path.FillType.WINDING", "Path.Direction.CW", "silhouette.addRoundRect"):
            self.assertIn(expected, source)
        self.assertEqual(source.count("canvas.drawPath(silhouette, ink)"), 1)
        self.assertNotIn("lefts.minOrNull()", source)
        self.assertNotIn("canvas.drawRoundRect", source)
        self.assertIn("18f, 7f, 128, 142", source)
        for core in (128, 142):
            alpha = 1 - (1 - 10/255) * (1 - 18/255) * (1 - core/255)
            self.assertTrue(0.55 <= alpha <= 0.61)
        self.assertIn("setPadding(x, y, x, y)", source)

    def test_native_both_voices_use_shared_adaptive_policy(self):
        from voiceover_revision import ADAPTIVE_VOICE_IDS
        import re
        root = Path(__file__).resolve().parents[1] / "p4-auto-sub"
        policy = (root / "P4VoiceoverTimeline.kt").read_text(encoding="utf-8")
        player = (root / "P4VoiceoverAudioTrack.kt").read_text(encoding="utf-8")
        client = (root / "P4VoiceoverLanClient.kt").read_text(encoding="utf-8")
        native_ids = set(re.findall(r'const val (?:ADAPTIVE_VOICE_ID|HA_MY_VOICE_ID|MA_V1_VOICE_ID|HM_V1_VOICE_ID|HR01_VOICE_ID|HR03_VOICE_ID) = "([^"]+)"', policy))
        self.assertEqual(native_ids, ADAPTIVE_VOICE_IDS)
        self.assertEqual(set(re.findall(r'const val (?:MAI_ANH|HA_MY|MA_V1|HM_V1|HR01|HR03) = "([^"]+)"', client)), native_ids)
        self.assertIn("if (P4VoiceoverTimeline.isAdaptiveVoice(offer.voiceId))", player)
        self.assertIn("val adaptive = P4VoiceoverTimeline.isAdaptiveVoice(cue.voiceId)", player)
        self.assertNotIn("voiceId == P4VoiceoverTimeline.ADAPTIVE_VOICE_ID", player)

    def test_preserves_cursor_and_flow3_while_adding_voice(self):
        source = "\n".join((
            CAPSULE_OLD_STYLE,
            "    private var p4OverlayView: android.widget.TextView? = null",
            "    private fun ensureP4OverlayView(): android.widget.TextView {",
            "        val view = android.widget.TextView(this).apply {",
            "        if (view.text.toString() != text) view.text = styledP4Text(text)",
            "    private var p4ActivationInFlight = false",
            START.splitlines()[0],
            "    private fun unbindP4Session() {",
            CANCEL_BODY,
            UNPAIR_MENU,
            "        val mode = DonateQr.mode(enabled, session.error != null, paused, flow.countdown >= 0 && hasNext(), pos, dur, skips.info(index())?.creditsMs)",
            '                                android.util.Log.i("TorrentTV-Vietsub", "P4_TV_OVERLAY_INSTALLED")',
            '"Tắt Vietsub AI" else "Bật Vietsub AI", "AD01.10")',
            '        add(if (p4BackgroundEnabled()) "Nền mờ phụ đề: Bật"',
            'val text = if (nativeSelected || session.error != null) "" else',
            "    state.timeline.textAt(engine.positionMs)",
            "engine.seekTo(t)", "engine.seekTo(t)",
            "seeker.take()?.let { engine.seekTo(it) }",
            "scope.readSecret, scope.certPinSha256, appliedRevision)",
            "requestVietsubForCurrent(current)",
        ))
        out = patch_activity(source)
        self.assertNotIn("        val mode = DonateQr.mode(enabled, session.error != null, paused, flow.countdown >= 0 && hasNext(), pos, dur, skips.info(index())?.creditsMs)", out)
        self.assertIn("        val mode = if (paused) DonateQr.NONE else DonateQr.mode(enabled, session.error != null, paused, flow.countdown >= 0 && hasNext(), pos, dur, skips.info(index())?.creditsMs)", out)
        self.assertNotIn('AD01.12', out)
        self.assertNotIn('P4PairingStore(applicationContext).revoke()', out)
        self.assertIn('AD01.10', out)
        self.assertIn("private var p4OverlayView: P4SubtitleCapsuleView?", out)
        self.assertIn("val view = P4SubtitleCapsuleView(this).apply {", out)
        self.assertIn("view.setCapsuleEnabled(p4BackgroundEnabled())", out)
        self.assertIn("view.paddingLeft + view.paddingRight", out)
        self.assertIn("(54 * density).toInt() - view.paddingBottom", out)
        self.assertIn("if (view.text.toString() != text) view.text = text", out)
        self.assertNotIn("LineBackgroundSpan", out)
        self.assertNotIn("styledP4Text", out)
        self.assertIn("scope.certPinSha256, appliedRevision)", out)
        self.assertIn("requestVietsubForCurrent(current)", out)
        self.assertIn("private var p4Flow3VoiceRequest: PlayRequest? = null", out)
        self.assertIn('val autoVoice = r != null && p4Flow3VoiceRequest === r && index() == r.index', out)
        self.assertIn('if (autoVoice) setP4VoiceMode("VOICE")', out)
        start = out.split("p4VoiceController = P4VoiceoverController(", 1)[1]
        self.assertLess(start.index("p4Flow3VoiceRequest = null"), start.index('setP4VoiceMode("VOICE")'))
        cancel = out.split("private fun cancelP3ViewerAndP4(", 1)[1].split("}", 1)[0]
        self.assertIn("p4Flow3VoiceRequest = null", cancel)
        self.assertIn('p4VoiceMode == "VOICE")) "" else', out)
        self.assertNotIn("p4VoiceSpeaking", out)
        self.assertIn("p4ResetVoiceOnSeek(it); engine.seekTo(it)", out)
        self.assertIn("p4ReadySession != sid", out)
        self.assertIn("p4ReadyCount = offer.translatedCount", out)
        self.assertIn("p4ReadyLabel() else", out)
        self.assertEqual(out.count("Vietsub AI đã sẵn sàng"), 1)
        self.assertNotIn("p4VoiceDuck", out)
        self.assertIn("Thuyết minh Mai Anh", out)
        self.assertIn("Thuyết minh Hà My", out)
        for voice in ("MA_V1", "HM_V1", "HR01", "HR03"):
            self.assertIn("P4VoiceoverLanClient." + voice, out)
        self.assertIn("Thuyết minh An Nhiên", out)
        self.assertIn("Thuyết minh Minh Châu", out)
        self.assertNotIn("P4VoiceoverLanClient.HA_MY)", out)
        self.assertNotIn("P4VoiceoverLanClient.MAI_ANH)", out)
        self.assertNotIn("Thuyết minh Ngọc Linh", out)
        self.assertIn("cancelP3ViewerAndP4(current)", out)
        self.assertEqual(out.count("P3SelectedMediaPublisher.cancelViewer("), 1)
        self.assertEqual(out.count("p4ResetVoiceOnSeek(t); engine.seekTo(t)"), 2)
        self.assertIn("stopP4Voice()", out)
        self.assertIn('add(p4DelayLabel(), "AD01.25") { openP4Delay() }', out)
        self.assertIn("state.timeline.textAt(P4VoiceoverTimeline.cuePosition(engine.positionMs, p4CurrentDelay()))", out)
        self.assertIn("p4VoiceController?.setDelayMs(p4CurrentDelay())", out)
        self.assertIn("p4Delay.setManual(next)", out)
        self.assertIn("p4VoiceController?.setDelayMs(p4Delay.value)", out)
        self.assertIn("p4Delay.resetMedia()", out)
        self.assertIn("r !== p4DelayRequest || i != p4DelayIndex", out)
        native = Path(__file__).resolve().parents[1] / "p4-auto-sub"
        ctl = (native / "P4VoiceoverController.kt").read_text(encoding="utf-8")
        self.assertIn("player.tick(cueClock, playing, buffering, epoch)", ctl)
        self.assertIn("manifestPosition(cueClock, epoch)", ctl)
        self.assertIn("manifestAt, requestedVoice", ctl)
        self.assertEqual(ctl.count("P4VoiceoverTimeline.canContinue("), 2)
        self.assertIn("epochMs = null", ctl)
        player = (native / "P4VoiceoverAudioTrack.kt").read_text(encoding="utf-8")
        self.assertIn("P4VoiceoverTimeline.canContinue(cue.startMs, cue.endMs, positionMs, epochMs)", player)
        self.assertIn("P4VoiceoverTimeline.continuousRate(", player)
        self.assertIn("processPage(page, token, cuePosition(lastPosition ?: positionMs))", ctl)
        self.assertIn("lastPosition?.let { cuePosition(it) } ?: sampledPosition", ctl)
        self.assertIn("seekSettled(target, positionMs,", ctl)
        self.assertIn("discontinuity(lastPosition, positionMs)", ctl)
        setter = ctl.split("internal fun setDelayMs(next: Long) {", 1)[1].split("private fun cuePosition", 1)[0]
        self.assertIn("resetSchedule()", setter)
        self.assertNotIn("seekTargetMs =", setter)
        self.assertIn('add(p4OriginalBalanceLabel(), "AD01.29") { openP4OriginalBalance() }', out)
        self.assertIn('.getInt("original_reduction", 15)', out)
        self.assertIn('p4VoiceMode !in setOf("VOICE", "BOTH")', out)
        self.assertIn('p4BalancedEngine?.p4SetOriginalReduction(0)', out)
        self.assertIn('p4RestoreOriginalBalance()\n        p4VoiceController?.close()', out)
        self.assertIn('p4ApplyOriginalBalance()\n            p4VoiceController?.setDelayMs', out)
        self.assertIn('controller.setMode(next, voice)\n        p4ApplyOriginalBalance()', out)
        vlc = "\n".join(("    private fun start(m: EngineMedia, at: Long) {",
                         "    private fun setAudio(es: Int) {",
                         "            p.stop()", "            p.release()"))
        patched = patch_vlc(vlc)
        self.assertIn("call { p4ApplyVolumeOnVlcThread(next) }", patched)
        self.assertIn("mp.setVolume(it) == 0", patched)
        self.assertIn("p4SetOriginalReduction(0)", patched)
        self.assertIn("p4ApplyVolumeOnVlcThread(0)\n            p.stop()", patched)
        self.assertNotIn("AudioManager", patched)
        with self.assertRaises(ValueError):
            patch_activity(out)
