// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

/**
 * Small, JVM-testable alignment policy for VieNeu cues versus OMP's VLC clock.
 * Never infer playback position from wall time; buffering/pausing stops narration.
 */
internal object P4VoiceoverTimeline {
    fun discontinuity(previousMs: Long?, currentMs: Long): Boolean =
        previousMs != null &&
        (currentMs + 500L < previousMs || currentMs - previousMs > 2_500L)

    /** Ignore history only at enable/seek, never because queued speech runs late. */
    fun beforeEpoch(endMs: Long, epochStartMs: Long): Boolean = endMs <= epochStartMs

    const val ADAPTIVE_VOICE_ID = "mai_anh_v3turbo_385_int8_cpu8_avd1"
    data class Window(val startMs: Long, val deadlineMs: Long)

    /** Subtitle span and actual PCM length are already signed in the V1 offer.
     * Lead only when needed and never before the prior subtitle's end.
     * A next prepared unit tightens the deadline; overlapping source cues
     * do not create negative budgets. No change to subtitle timestamps.
     */
    fun adaptiveWindow(startMs: Long, endMs: Long, durationMs: Int,
                       previousEndMs: Long?, nextStartMs: Long?): Window {
        val deadline = minOf(endMs + 150L, nextStartMs?.minus(60L) ?: Long.MAX_VALUE)
            .coerceAtLeast(startMs + 1L)
        val earliest = maxOf(0L, startMs - 500L, previousEndMs ?: 0L)
            .coerceAtMost(startMs)
        val deficit = (durationMs.toLong() - (deadline - startMs)).coerceAtLeast(0L)
        val lead = minOf(deficit, startMs - earliest)
        return Window(startMs - lead, deadline)
    }

    fun adaptiveRate(durationMs: Int, positionMs: Long, deadlineMs: Long): Float {
        val available = (deadlineMs - positionMs).coerceAtLeast(1L)
        // Avoid tiny unnecessary rate changes. Never discard a long cue.
        if (durationMs.toLong() <= available + 20L) return 1.0f
        return (durationMs.toDouble() / available.toDouble()).coerceIn(1.0, 1.25).toFloat()
    }

    fun decision(
        positionMs: Long, startMs: Long,
        playing: Boolean, buffering: Boolean,
    ): String {
        if (!playing || buffering) return "PAUSE"
        if (positionMs < startMs - 130L) return "WAIT"
        return "PLAY"
    }
}
