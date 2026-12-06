// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

fun main() {
    val c = P4VoiceoverTimeline
    check(c.decision(500, 1000, true, false) == "WAIT")
    check(c.decision(900, 1000, true, false) == "PLAY")
    check(c.decision(1200, 1000, true, false) == "PLAY")
    // A dense dialogue backlog is eligible even after the display interval.
    check(c.decision(1720, 1000, true, false) == "PLAY")
    check(c.decision(5000, 1000, true, false) == "PLAY")
    check(c.decision(1000, 1000, false, false) == "PAUSE")
    check(c.decision(1000, 1000, true, true) == "PAUSE")
    check(c.beforeEpoch(999, 1000))
    check(c.beforeEpoch(1000, 1000))
    check(!c.beforeEpoch(1001, 1000))
    check(!c.discontinuity(null, 1000))
    check(!c.discontinuity(1000, 1450))
    check(c.discontinuity(4000, 300))
    check(c.discontinuity(2000, 1200))
    check(!c.discontinuity(2000, 1700))
    check(c.discontinuity(1000, 6000))
    // Fitting speech stays at native speed, no premature lead.
    val fit = c.adaptiveWindow(1000, 3000, 1500, null, null)
    check(fit.startMs == 1000L && c.adaptiveRate(1500, 1000, fit.deadlineMs) == 1.0f)
    val dense = c.adaptiveWindow(1000, 3000, 3000, 300, 3100)
    check(dense.startMs == 500L && dense.deadlineMs == 3040L)
    check(c.adaptiveRate(3000, dense.startMs, dense.deadlineMs) in 1.15f..1.25f)
    val noLead = c.adaptiveWindow(1000, 3000, 4000, 1000, 3100)
    check(noLead.startMs == 1000L)
    check(c.adaptiveRate(4000, 2000, noLead.deadlineMs) == 1.25f)
    val overlap = c.adaptiveWindow(1000, 3000, 4000, 1200, 1050)
    check(overlap.startMs == 1000L && overlap.deadlineMs > overlap.startMs)
    check(c.adaptiveRate(4000, 5000, overlap.deadlineMs) == 1.25f)
    println("P4_VOICEOVER_NATURAL_QUEUE_CLOCK_PASS_NOT_TV_AUDIO")
}
