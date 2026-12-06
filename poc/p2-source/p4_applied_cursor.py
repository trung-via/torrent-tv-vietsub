"""Pinned P4 applied-cursor delta for the disposable OMP 0.30.4 composition.
No runtime writes, provider calls, or deployment; existing TLS/HMAC retained.
"""
from __future__ import annotations
import argparse
import hashlib
from pathlib import Path

RECIPE = [
  [
    "poc/p2-aisub/paired_activation.py",
    "c950b087d04c844f93f6c19f8c5c885d36a59eb2",
    [
      [
        "            body=feed.latest()",
        "            body=feed.latest(self.headers.get(\"X-P4-Applied-Revision\"))"
      ]
    ]
  ],
  [
    "poc/p2-aisub/lan_revision_feed.py",
    "59f8868890fdc830bcb80661a9ef597b1eae5569",
    [
      [
        "    def latest(self) -> bytes | None:\n        with self.__lock:\n            return None if self.__current is None else self.__current.wire",
        "    def latest(self, applied_revision: str | None = None) -> bytes | None:\n        \"\"\"Only an exact applied cursor suppresses the current cumulative offer.\n        Missing, malformed or older cursors always receive the current offer.\n        This is a response hint, never a durable acknowledgement or deletion.\n        \"\"\"\n        with self.__lock:\n            current = self.__current\n            if current is None:\n                return None\n            if applied_revision == f\"{current.version}:{current.digest}\":\n                return None\n            return current.wire"
      ]
    ]
  ],
  [
    "poc/p4-auto-sub/P4LanClient.kt",
    "c26691da8d5142c07cf76967d46d50604fd91a96",
    [
      [
        "        certPinSha256: String,\n    ): P4SubtitleOffer? {",
        "        certPinSha256: String, appliedRevision: String? = null,\n    ): P4SubtitleOffer? {"
      ],
      [
        "            connection.setRequestProperty(\"X-P4-Authorization\", authorization)\n",
        "            connection.setRequestProperty(\"X-P4-Authorization\", authorization)\n            // Optional response hint under the existing pinned TLS connection.\n            // Old Owner versions ignore it; never skip authentication or a failed import.\n            if (appliedRevision != null) {\n                connection.setRequestProperty(\"X-P4-Applied-Revision\", appliedRevision)\n            }\n"
      ],
      [
        "        if (keys != allowed || json.getString(\"schema\") != \"TTV-P4-LAN-REVISION-V1\") {\n            throw IllegalArgumentException(\"P4_LAN_ENVELOPE_INVALID\")\n        }",
        "        val coverage = when (json.getString(\"schema\")) {\n            \"TTV-P4-LAN-REVISION-V1\" -> if (keys == allowed) \"prefix\" else null\n            \"TTV-P4-LAN-REVISION-V2\" -> if (keys == allowed + \"coverage\" &&\n                json.getString(\"coverage\") == \"embedded_index\") \"embedded_index\" else null\n            else -> null\n        } ?: throw IllegalArgumentException(\"P4_LAN_ENVELOPE_INVALID\")"
      ],
      [
        "            signature=json.getString(\"signature\"),",
        "            signature=json.getString(\"signature\"),\n            coverage=coverage,"
      ]
    ]
  ],
  [
    "poc/p4-auto-sub/activity_patch.py",
    "627aa694dfb6476178e06993c41b7c8c1006aba3",
    [
      [
        "        val sourceSha256: String, val timeline: P4CueTimeline,\n    )",
        "        val sourceSha256: String, val timeline: P4CueTimeline,\n        val appliedSessionId: String? = null, val appliedRevision: String? = null,\n    )"
      ],
      [
        "                p4LanInFlight = true\n                Thread {",
        "                p4LanInFlight = true\n                // Read only the acknowledged overlay of this live player and P4 session, on UI thread.\n                val appliedRevision = p4OverlayState?.takeIf {\n                    it.appliedSessionId == scope.sessionId && it.request === current &&\n                        it.itemIndex == index() && it.playbackEngine === engine && p4OverlayView != null\n                }?.appliedRevision\n                Thread {"
      ],
      [
        "                            scope.readSecret, scope.certPinSha256)",
        "                            scope.readSecret, scope.certPinSha256, appliedRevision)"
      ],
      [
        "                                    offer.sourceSha256, timeline)",
        "                                    offer.sourceSha256, timeline, sid,\n                                    \"${offer.version}:${offer.payloadSha256}\")"
      ],
      [
        "        val appliedSessionId: String? = null, val appliedRevision: String? = null,\n    )",
        "        val appliedSessionId: String? = null, val appliedRevision: String? = null,\n        val coverage: String = \"prefix\",\n    )"
      ],
      [
        "                        old.sourceSha256 == offer.sourceSha256 &&\n                        !timeline.extends(old.timeline)) return@receive false",
        "                        old.sourceSha256 == offer.sourceSha256) {\n                        if (old.coverage != offer.coverage) return@receive false\n                        val valid = if (offer.coverage == \"embedded_index\")\n                            timeline.preserves(old.timeline) else timeline.extends(old.timeline)\n                        if (!valid) return@receive false\n                    }"
      ],
      [
        "                                    \"${offer.version}:${offer.payloadSha256}\")",
        "                                    \"${offer.version}:${offer.payloadSha256}\", offer.coverage)"
      ]
    ]
  ],
  [
    "poc/p2-aisub/test_paired_activation.py",
    "277ecee301758603aaca2ef0a72d3281831056dc",
    [
      [
        "    def test_activation_403_emits_only_fixed_private_reason(self):",
        "    def test_applied_cursor_only_suppresses_exact_current_offer(self):\n        from io import BytesIO\n        from progressive_handoff import ProgressiveSubtitleSession\n        reply = self.controller.activate(self.request())\n        sid = reply[\"session_id\"]\n        feed = self.controller.feed_for(sid)\n        job = ProgressiveSubtitleSession(src(), \"srt\", MEDIA)\n        window = job.next_window()\n        rev = job.commit(window, {i: \"Synthetic translated cue\" for i in window.ids},\n                         expected_version=0, source_sha256=job.source_sha256,\n                         media_key=MEDIA)\n        feed.publish(rev)\n        cls = make_paired_handler(self.controller)\n        handler = object.__new__(cls)\n        responses = []\n        handler.send_response = responses.append\n        handler.send_error = responses.append\n        handler.send_header = lambda *_: None\n        handler.end_headers = lambda: None\n        handler.path = \"/p4/revision/\" + sid\n        secret = derive_session_secret(MASTER, sid, MEDIA, self.handoff.source_sha256)\n        def get(n, cursor=None, valid=True):\n            nonce = format(n, \"032x\")\n            handler.headers = {\n                \"X-P4-Nonce\": nonce,\n                \"X-P4-Authorization\": hmac.new(secret,\n                    (\"TTV-P4-LAN-READ-V1\\n\" + sid + \"\\n\" + nonce).encode(\"ascii\"),\n                    hashlib.sha256).hexdigest() if valid else \"0\"*64,\n            }\n            if cursor is not None:\n                handler.headers[\"X-P4-Applied-Revision\"] = cursor\n            handler.wfile = BytesIO()\n            handler.do_GET()\n            return responses[-1], handler.wfile.getvalue()\n        exact = f\"{rev.version}:{rev.sha256}\"\n        wire = feed.latest()\n        self.assertEqual(get(1), (200, wire))  # old clients and failed import\n        self.assertEqual(get(2, exact), (204, b\"\"))\n        self.assertEqual(get(3, f\"0:{rev.sha256}\"), (200, wire))\n        self.assertEqual(get(4, f\"{rev.version}:\" + \"f\"*64), (200, wire))\n        self.assertEqual(get(5, \"malformed\"), (200, wire))\n        self.assertEqual(get(6, exact, False), (401, b\"\"))\n        self.assertEqual(get(2, exact), (401, b\"\"))  # nonce replay still rejected\n        self.assertEqual(get(7), (200, wire))  # no server-side sticky ACK\n\n    def test_activation_403_emits_only_fixed_private_reason(self):"
      ]
    ]
  ],
  [
    "poc/p2-aisub/test_lan_revision_feed.py",
    "e17925da321d98220e17755f23657286f402c7a0",
    [
      [
        "        self.assertEqual(self.feed.latest(),wire)\n        self.assertEqual(self.feed.publish(self.second),\"PUBLISHED\")\n        self.assertEqual(json.loads(self.feed.latest())[\"version\"],2)",
        "        self.assertEqual(self.feed.latest(),wire)\n        first_cursor = f\"{self.first.version}:{self.first.sha256}\"\n        self.assertIsNone(self.feed.latest(first_cursor))\n        self.assertEqual(self.feed.publish(self.second),\"PUBLISHED\")\n        self.assertEqual(json.loads(self.feed.latest())[\"version\"],2)\n        self.assertEqual(self.feed.latest(first_cursor), self.feed.latest())\n        self.assertIsNone(self.feed.latest(f\"{self.second.version}:{self.second.sha256}\"))\n        self.assertIsNotNone(self.feed.latest())"
      ]
    ]
  ],
  [
    "poc/p4-auto-sub/P4SignedReceiver.kt",
    "e8def8ed3e180c7810b201923b8757fcf4e1df0f",
    [
      [
        "    val signature: String,\n)",
        "    val signature: String,\n    val coverage: String = \"prefix\",\n)"
      ],
      [
        "    // Bounded by the authenticated 20,000-cue payload.",
        "    /** Embedded index revisions may insert earlier cues, but never remove or change any\n     * previously accepted cue, including multiplicity and relative order. */\n    fun preserves(previous: P4CueTimeline): Boolean {\n        var matched = 0\n        for (cue in cues) {\n            if (matched < previous.cues.size && cue == previous.cues[matched]) matched++\n        }\n        return matched == previous.cues.size\n    }\n\n    // Bounded by the authenticated 20,000-cue payload."
      ],
      [
        "        if (o.version !in 1..1_000_000 || o.format !in setOf(\"srt\", \"vtt\") ||",
        "        if (o.coverage !in setOf(\"prefix\", \"embedded_index\") ||\n            (o.coverage == \"embedded_index\" && o.format != \"srt\")) {\n            throw IllegalArgumentException(\"P4_COVERAGE_INVALID\")\n        }\n        if (o.version !in 1..1_000_000 || o.format !in setOf(\"srt\", \"vtt\") ||"
      ],
      [
        "            \"{\\\"fmt\\\":\\\"\" + o.format + \"\\\",\" +",
        "            (if (o.coverage == \"embedded_index\") \"{\\\"coverage\\\":\\\"embedded_index\\\",\" else \"{\") +\n            \"\\\"fmt\\\":\\\"\" + o.format + \"\\\",\" +"
      ],
      [
        "            \"\\\"v\\\":\\\"TTV-P4-SUBTITLE-V1\\\",\" +",
        "            \"\\\"v\\\":\\\"\" + (if (o.coverage == \"embedded_index\") \"TTV-P4-SUBTITLE-V2\" else \"TTV-P4-SUBTITLE-V1\") + \"\\\",\" +"
      ]
    ]
  ],
  [
    "poc/p4-auto-sub/P4SignedReceiverSmoke.kt",
    "963e41bf9ade9f0025e5fc86829bfa364a6fe1d4",
    [
      [
        "    val receiver = P4SignedReceiver(session, media, src, secret)",
        "    // Inserting before and between accepted cues is allowed only by the\n    // authenticated embedded coverage mode, not by ordinary prefix feeds.\n    val earlier = P4Cue(0, 500, \"Earlier\")\n    val middle = P4Cue(2000, 2500, \"Middle\")\n    val a = P4Cue(1000, 1500, \"A\")\n    val b = P4Cue(3000, 3500, \"B\")\n    val previous = P4CueTimeline(listOf(a, b))\n    val inserted = P4CueTimeline(listOf(earlier, a, middle, b))\n    check(inserted.preserves(previous) && !inserted.extends(previous))\n    check(!P4CueTimeline(listOf(earlier, a, middle)).preserves(previous))\n    check(!P4CueTimeline(listOf(earlier, a.copy(text=\"Changed\"), b)).preserves(previous))\n    check(!P4CueTimeline(listOf(a, b)).preserves(P4CueTimeline(listOf(a, a, b))))\n    val receiver = P4SignedReceiver(session, media, src, secret)"
      ]
    ]
  ]
]

def apply(root: Path) -> None:
    planned = []
    for rel, expected, edits in RECIPE:
        p = root / rel
        raw = p.read_bytes().replace(b"\r\n", b"\n")
        blob = hashlib.sha1(("blob " + str(len(raw)) + "\0").encode() + raw).hexdigest()
        if blob != expected:
            raise ValueError("P4_CURSOR_BASELINE_DRIFT " + rel)
        src = raw.decode("utf-8")
        for old, new in edits:
            if src.count(old) != 1:
                raise ValueError("P4_CURSOR_ANCHOR_DRIFT " + rel)
            src = src.replace(old, new, 1)
        planned.append((p, src.encode("utf-8")))
    for p, data in planned:
        p.write_bytes(data)
    print("P4_APPLIED_CURSOR_SOURCE_DELTA_PASS")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline-root", type=Path, required=True)
    args = parser.parse_args()
    apply(args.baseline_root.resolve(strict=True))
