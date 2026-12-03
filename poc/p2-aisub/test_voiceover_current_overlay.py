"""Scoped source seam for current U5 overlay, no Android runtime."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "p2-source"))
from p4_voiceover_overlay import patch_activity, patch_vlc, CANCEL_BODY, START

class VoiceCurrentOverlayTests(unittest.TestCase):
    def test_preserves_cursor_and_flow3_while_adding_voice(self):
        source = "\n".join((
            "    private var p4ActivationInFlight = false",
            START.splitlines()[0],
            "    private fun unbindP4Session() {",
            CANCEL_BODY,
            '        add(if (p4BackgroundEnabled()) "Nền mờ phụ đề: Bật"',
            'val text = if (nativeSelected || session.error != null) "" else',
            "engine.seekTo(t)", "engine.seekTo(t)",
            "seeker.take()?.let { engine.seekTo(it) }",
            "scope.readSecret, scope.certPinSha256, appliedRevision)",
            "requestVietsubForCurrent(current)",
        ))
        out = patch_activity(source)
        self.assertIn("scope.certPinSha256, appliedRevision)", out)
        self.assertIn("requestVietsubForCurrent(current)", out)
        self.assertIn('p4VoiceMode == "VOICE" && p4VoiceDucked', out)
        self.assertIn("cancelP3ViewerAndP4(current)", out)
        self.assertEqual(out.count("P3SelectedMediaPublisher.cancelViewer("), 1)
        self.assertEqual(out.count("p4ResetVoiceOnSeek(); engine.seekTo(t)"), 2)
        self.assertIn("stopP4Voice()", out)
        self.assertIn("mp.setVolume(it)", patch_vlc("    private fun setAudio(es: Int) {"))
        with self.assertRaises(ValueError):
            patch_activity(out)
