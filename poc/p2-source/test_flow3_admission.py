"""Focused source regression for final G3/F3 admission, not Android runtime."""
import json
import unittest
from pathlib import Path
from p4_voiceover_overlay import patch_flow3_admission


class Flow3AdmissionTests(unittest.TestCase):
    def test_reservation_after_local_admission_before_publish(self):
        before = '''        if (current.requestedByViewer) return true
        if (!P1ProductionSubtitles.selectAutomaticSource(
                ctx, request, selectedIndex, current.sourceMode)) return false
        if (previous !== current) {
            active = current
        }
        current.requestedByViewer = true
        sample(ctx, request, selectedIndex, nativeVlc)
        enqueue(ctx.applicationContext, current, viewerKind(current), onDelivery)
        return true
'''
        after = patch_flow3_admission(before)
        self.assertNotIn("ttv-flow3-vietsub-v1", before)
        self.assertEqual(after.count("ttv-flow3-vietsub-v1"), 1)
        self.assertEqual(after.count(".putBoolean(flow3Id, true).commit()"), 1)
        self.assertLess(after.index("selectedIndex != request.index"), after.index("selectAutomaticSource("))
        self.assertLess(after.index("selectAutomaticSource("), after.index(".putBoolean(flow3Id, true).commit()"))
        self.assertLess(after.index(".putBoolean(flow3Id, true).commit()"), after.index("active = current"))
        self.assertLess(after.index(".putBoolean(flow3Id, true).commit()"), after.index("enqueue("))
        self.assertIn("!current.requestedByViewer && !P1ProductionSubtitles.selectAutomaticSource", after)
        self.assertIn("if (current.requestedByViewer) return true", after)
        self.assertNotIn(".remove(flow3Id)", after)
        self.assertEqual(after.count("enqueue("), 1)
        with self.assertRaisesRegex(ValueError, "ANCHOR_DRIFT"):
            patch_flow3_admission(after)

    def test_final_overlay_keeps_historical_anchor_and_neutral_labels(self):
        root = Path(__file__).resolve().parent
        source = (root / "p4_voiceover_overlay.py").read_text(encoding="utf-8")
        recipe = json.loads((root / "flow3_dual_tv.json").read_text(encoding="utf-8"))
        activity = "\n".join(pair[1] for path, rules in recipe["rules"].items()
                             if path.endswith("PlayerActivity.kt") for pair in rules)
        self.assertIn("consumed.contains(id)", activity)
        self.assertIn("consumed.edit().putBoolean(id, true).commit()", activity)
        self.assertIn("requestVietsubForCurrent(current, flow3 = true)", source)
        self.assertIn("The publisher reserves the same one-shot only after local admission", source)
        self.assertIn("Dịch phụ đề có sẵn trong phim", source)
        self.assertNotIn("Dịch phụ đề EN trong phim", source)


if __name__ == "__main__":
    unittest.main()
