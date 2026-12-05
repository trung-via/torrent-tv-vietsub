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
    println("P4_VOICEOVER_NATURAL_QUEUE_CLOCK_PASS_NOT_TV_AUDIO")
}
