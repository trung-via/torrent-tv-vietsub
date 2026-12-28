// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

/**
 * Small, JVM-testable alignment policy for VieNeu cues versus OMP's VLC clock.
 * Never infer playback position from wall time; buffering/pausing stops narration.
 */
internal object P4VoiceoverTimeline {
    // Positive delay = later presentation. Keep signed source times unchanged.
    const val MAX_DELAY_MS = 30_000L
    const val DELAY_STEP_MS = 250L
    fun clampDelay(delayMs: Long): Long = delayMs.coerceIn(-MAX_DELAY_MS, MAX_DELAY_MS)
    fun cuePosition(positionMs: Long, delayMs: Long): Long = positionMs - clampDelay(delayMs)

    // One selected media item owns this transient state. The caller resets
    // it on a request/item change. Neither signed revisions nor saved files
    // are rewritten; manual override always wins for the same source.
    class PresentationDelay {
        var value = 0L
            private set
        private var manual = false
        private var source: String? = null
        fun resetMedia() { value = 0L; manual = false; source = null }
        fun applyVerified(sourceSha: String, offsetMs: Long) {
            if (source != null && source != sourceSha) manual = false
            source = sourceSha
            if (!manual) value = clampDelay(offsetMs)
        }
        fun setManual(offsetMs: Long) { manual = true; value = clampDelay(offsetMs) }
    }

    fun discontinuity(previousMs: Long?, currentMs: Long): Boolean =
        previousMs != null &&
        (currentMs + 500L < previousMs || currentMs - previousMs > 2_500L)

    // Start only relevant, not-yet-spoken cues. A long active sentence can
    // still finish during ordinary uninterrupted playback.
    fun canStart(startMs: Long, endMs: Long, positionMs: Long): Boolean =
        endMs > positionMs && positionMs - startMs <= 1_000L

    // Only a continuous playback epoch may carry overdue dialogue forward.
    // A seek, voice switch, offset change or resume restores strict admission.
    const val CONTINUOUS_LATE_MS = 6_000L
    const val DENSE_MAX_RATE = 1.5f
    private const val NATURAL_RATE_TOLERANCE_MS = 20L

    fun canContinue(startMs: Long, endMs: Long, positionMs: Long, epochMs: Long): Boolean =
        canStart(startMs, endMs, epochMs) && positionMs - startMs <= CONTINUOUS_LATE_MS

    // Existing authenticated manifest filter: never request pre-epoch history,
    // but keep a bounded continuous backlog visible on the Owner.
    fun manifestPosition(positionMs: Long, epochMs: Long): Long =
        maxOf(0L, epochMs, positionMs - CONTINUOUS_LATE_MS)

    data class SpeechSpan(val startMs: Long, val endMs: Long, val durationMs: Int)

    private fun requiredRate(durationMs: Long, availableMs: Long): Double {
        val available = availableMs.coerceAtLeast(1L)
        return if (durationMs <= available + NATURAL_RATE_TOLERANCE_MS) 1.0
        else durationMs.toDouble() / available.toDouble()
    }

    /** Use already prepared adjacent WAVs to anticipate a dense conversation.
     * A distant scene cannot accelerate this one. Retain natural rate when it fits. */
    fun continuousRate(current: SpeechSpan, positionMs: Long, deadlineMs: Long,
                       upcoming: List<SpeechSpan>): Float {
        var needed = requiredRate(current.durationMs.toLong(), deadlineMs - positionMs)
        var total = current.durationMs.toLong()
        var end = current.endMs
        for (next in upcoming) {
            if (next.startMs - end > 500L) break
            total += next.durationMs
            end = maxOf(end, next.endMs)
            needed = maxOf(needed, requiredRate(total, end + 150L - positionMs))
        }
        return if (needed <= 1.0) 1.0f
        else maxOf(adaptiveRate(current.durationMs, positionMs, deadlineMs),
            needed.coerceIn(1.0, DENSE_MAX_RATE.toDouble()).toFloat())
    }

    fun staleOnResume(startMs: Long, endMs: Long, startedAtMs: Long,
                      positionMs: Long): Boolean =
        endMs <= positionMs &&
            (startedAtMs - startMs > 500L || positionMs - endMs > 1_500L)

    fun seekSettled(targetMs: Long, positionMs: Long, elapsedMs: Long): Boolean =
        kotlin.math.abs(positionMs - targetMs) <= 1_000L || elapsedMs >= 2_000L

    const val ADAPTIVE_VOICE_ID = "mai_anh_v3turbo_385_int8_cpu8_avd1"
    const val HA_MY_VOICE_ID = "duyen_ha_my_v3turbo_385_int8_cpu8_avd1_ba9a7cb7"

    const val MA_V1_VOICE_ID = "mai_anh_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25"
    const val HM_V1_VOICE_ID = "duyen_ha_my_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25"
    const val HR01_VOICE_ID = "hr01_v3turbo_385_int8_cpu8_avd19_18ae1a25"
    const val HR03_VOICE_ID = "hr03_v3turbo_385_int8_cpu8_avd19_d33679e6"
    // All six identities share the existing adaptive timing policy.
    private val adaptiveVoiceIds = setOf(ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID, MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID)
    fun isAdaptiveVoice(voiceId: String): Boolean = voiceId in adaptiveVoiceIds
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
        // Avoid tiny unnecessary rate changes. Never discard a long cue.
        return requiredRate(durationMs.toLong(), deadlineMs - positionMs)
            .coerceIn(1.0, 1.25).toFloat()
    }

    // One unambiguous interior quiet interval, not a word/speaker alignment.
    // Work in 20ms PCM blocks; no waveform deletion or inserted silence.
    data class QuietWindow(val fromFrame: Int, val untilFrame: Int)

    fun quietWindow(wav: ByteArray): QuietWindow? {
        // Caller has verified canonical 48kHz mono PCM16 WAV.
        if (wav.size < 44 + 48_000 * 2 * 2) return null
        val frames = (wav.size - 44) / 2
        val block = 960
        val peaks = IntArray(frames / block)
        for (i in peaks.indices) {
            var peak = 0
            for (j in 0 until block) {
                val at = 44 + (i * block + j) * 2
                val value = ((wav[at].toInt() and 255) or
                    (wav[at + 1].toInt() shl 8)).toShort().toInt()
                peak = maxOf(peak, kotlin.math.abs(value))
            }
            peaks[i] = peak
        }
        val maximum = peaks.maxOrNull() ?: return null
        if (maximum < 1024) return null
        val threshold = minOf(450, maxOf(64, maximum / 50))
        var found: QuietWindow? = null
        var i = 0
        while (i < peaks.size) {
            if (peaks[i] > threshold) { i++; continue }
            val start = i
            while (i < peaks.size && peaks[i] <= threshold) i++
            // 260ms quiet plus at least 500ms speech context on either side.
            if (i - start < 13 || start < 25 || peaks.size - i < 25) continue
            if (peaks.take(start).none { it > threshold * 4 } ||
                peaks.drop(i).none { it > threshold * 4 }) continue
            if (found != null) return null // ambiguous: retain whole-unit tempo
            // Guard the edges, where a low-energy syllable may begin/end.
            found = QuietWindow((start + 1) * block, (i - 1) * block)
        }
        return found
    }

    /** Prefer natural ending cadence when a measurable deficit warrants it.
     * No extra rate change if the whole unit fits or no useful split exists.
     */
    fun firstPhraseRate(durationMs: Int, positionMs: Long, deadlineMs: Long,
                        quiet: QuietWindow?): Float {
        val uniform = adaptiveRate(durationMs, positionMs, deadlineMs)
        if (quiet == null || uniform == 1.0f || uniform >= 1.21f) return uniform
        val firstMs = (quiet.fromFrame + quiet.untilFrame) / 96.0
        val remainingMs = durationMs - firstMs
        val budget = deadlineMs - positionMs
        if (firstMs <= 0 || remainingMs <= 0 || budget <= 0) return uniform
        val firstBudget = budget - remainingMs
        val early = if (firstBudget > 0) (firstMs / firstBudget)
            .coerceIn(uniform.toDouble(), 1.25) else 1.25
        val tailBudget = budget - firstMs / early
        if (tailBudget <= 0) return uniform
        val tailRate = (remainingMs / tailBudget).coerceAtLeast(1.0)
        return if (early - tailRate >= 0.04) early.toFloat() else uniform
    }

    fun tailPhraseRate(frames: Int, head: Int, positionMs: Long, deadlineMs: Long,
                       quiet: QuietWindow, current: Float): Float? {
        if (head < quiet.fromFrame || head >= quiet.untilFrame || head >= frames) return null
        val remaining = ((frames - head + 47) / 48).coerceAtLeast(1)
        val rate = adaptiveRate(remaining, positionMs, deadlineMs)
        return if (current - rate >= 0.04f) rate else null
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


// Stable optional attenuation of original VLC audio only; one baseline per
// engine. Changes between percentages never compound an already reduced level.
internal class P4OriginalAudioBalance {
    companion object {
        val LEVELS = listOf(0, 10, 15, 20, 30)
        fun normalize(percent: Int): Int = if (percent in LEVELS) percent else 15
    }

    private var baseline: Int? = null

    // Called only on the existing VLC thread. False means unsupported/failed;
    // do not substitute global volume or force PCM.
    fun apply(percent: Int, read: () -> Int, write: (Int) -> Boolean): Boolean {
        val reduction = normalize(percent)
        if (reduction == 0) {
            val old = baseline ?: return true
            if (!write(old)) return false
            baseline = null
            return true
        }
        val original = baseline ?: read()
        if (original < 0) return false
        val target = ((original.toLong() * (100 - reduction) + 50L) / 100L).toInt()
        if (!write(target)) return false
        baseline = original
        return true
    }
}
