// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

fun main() {
    val c = P4VoiceoverTimeline
    val balance = P4OriginalAudioBalance()
    var originalVolume = 100
    var writes = 0
    val readVolume = { originalVolume }
    val writeVolume: (Int) -> Boolean = { originalVolume = it; writes++; true }
    check(balance.apply(0, readVolume, writeVolume) && writes == 0)
    check(balance.apply(15, readVolume, writeVolume) && originalVolume == 85)
    check(balance.apply(10, readVolume, writeVolume) && originalVolume == 90)
    check(balance.apply(30, readVolume, writeVolume) && originalVolume == 70)
    check(balance.apply(0, readVolume, writeVolume) && originalVolume == 100)
    originalVolume = 80
    check(balance.apply(15, readVolume, writeVolume) && originalVolume == 68)
    check(!balance.apply(0, readVolume) { false })
    check(balance.apply(0, readVolume, writeVolume) && originalVolume == 80)
    check(!balance.apply(15, { -1 }, writeVolume))
    check(!balance.apply(15, readVolume) { false })
    val beforeWrites = writes
    check(balance.apply(0, readVolume, writeVolume) && writes == beforeWrites)
    check(P4OriginalAudioBalance.normalize(99) == 15)
    println("P4_ORIGINAL_AUDIO_BALANCE_PASS_NOT_TV_AUDIO")
    check(c.decision(500, 1000, true, false) == "WAIT")
    check(c.decision(900, 1000, true, false) == "PLAY")
    check(c.decision(1200, 1000, true, false) == "PLAY")
    // The legacy decision is only reached after current-clock admission.
    check(c.decision(1720, 1000, true, false) == "PLAY")
    check(c.decision(1000, 1000, false, false) == "PAUSE")
    check(c.decision(1000, 1000, true, true) == "PAUSE")
    check(!c.canStart(0, 1000, 1000))
    check(!c.canStart(1000, 9000, 2001))
    check(c.canStart(1000, 3000, 2000))
    check(c.canStart(9000, 10000, 8000))
    check(!c.staleOnResume(1000, 3000, 1000, 3100))
    check(c.staleOnResume(1000, 3000, 1700, 3100))
    check(c.staleOnResume(1000, 3000, 1000, 4501))
    check(!c.staleOnResume(1000, 3000, 1700, 2800))
    check(!c.seekSettled(460000, 360000, 150))
    check(c.seekSettled(460000, 460500, 300))
    check(c.seekSettled(460000, 360000, 2000))
    check(!c.discontinuity(null, 1000))
    check(!c.discontinuity(1000, 1450))
    check(c.discontinuity(4000, 300))
    check(c.discontinuity(2000, 1200))
    check(!c.discontinuity(2000, 1700))
    check(c.discontinuity(1000, 6000))
    // Shared subtitle/narration offset: positive is later, negative earlier.
    check(c.cuePosition(10_000L, 0L) == 10_000L)
    check(c.cuePosition(10_000L, 500L) == 9_500L)
    check(c.cuePosition(10_000L, -500L) == 10_500L)
    check(c.cuePosition(0L, 500L) == -500L) // no early cue at film start
    check(c.DELAY_STEP_MS == 250L)
    check(c.clampDelay(10_250L) == 10_250L)
    check(c.clampDelay(-10_250L) == -10_250L)
    check(c.clampDelay(20_000L) == 20_000L)
    check(c.clampDelay(-20_000L) == -20_000L)
    check(c.clampDelay(20_250L) == 20_250L)
    check(c.clampDelay(-20_250L) == -20_250L)
    check(c.clampDelay(30_000L) == 30_000L)
    check(c.clampDelay(-30_000L) == -30_000L)
    check(c.clampDelay(30_250L) == 30_000L)
    check(c.clampDelay(-30_250L) == -30_000L)
    check(c.cuePosition(40_000L, 30_000L) == 10_000L)
    check(c.cuePosition(40_000L, -30_000L) == 70_000L)
    check(c.cuePosition(0L, 30_000L) == -30_000L)
    check(c.cuePosition(30_000L, 20_000L) == 10_000L)
    check(c.cuePosition(30_000L, -20_000L) == 50_000L)
    check(c.cuePosition(0L, 20_000L) == -20_000L)
    for (delay in listOf(-500L, 0L, 500L)) {
        val raw = 2_000L + delay
        val clock = c.cuePosition(raw, delay)
        check(clock == 2_000L)
        check(c.canStart(2_000L, 3_000L, clock))
        check(c.adaptiveRate(1200, clock, 3000) == 1.2f)
    }
    val presentation = P4VoiceoverTimeline.PresentationDelay()
    presentation.applyVerified("source-a", -24_023L)
    check(presentation.value == -24_023L)
    check(c.cuePosition(15_977L, presentation.value) == 40_000L)
    presentation.setManual(-24_250L)
    presentation.applyVerified("source-a", -24_023L)
    check(presentation.value == -24_250L)
    presentation.setManual(0L)
    presentation.applyVerified("source-a", -24_023L)
    check(presentation.value == 0L) // explicit reset is a manual override
    presentation.applyVerified("source-b", 0L)
    check(presentation.value == 0L)
    presentation.applyVerified("source-b", 24_000L)
    check(presentation.value == 24_000L)
    presentation.resetMedia()
    check(presentation.value == 0L)
    presentation.applyVerified("source-a", -24_023L)
    check(presentation.value == -24_023L)
    println("P4_PRESENTATION_DELAY_STATE_PASS_NOT_TV_AUDIO")
    println("P4_VOICEOVER_SHARED_DELAY_CLOCK_PASS_NOT_TV_AUDIO")
    // Same expired cue is retained during continuous playback but excluded
    // immediately after seek/resume; bounded history reaches existing manifest.
    check(!c.canStart(2000, 3000, 3400))
    check(c.canContinue(2000, 3000, 3400, 1000))
    check(!c.canContinue(2000, 3000, 3400, 3400))
    check(!c.canContinue(2000, 3000, 8001, 1000))
    check(c.manifestPosition(3400, 1000) == 1000L)
    check(c.manifestPosition(9000, 1000) == 3000L)
    check(c.manifestPosition(9000, 9000) == 9000L)
    val head = P4VoiceoverTimeline.SpeechSpan(1000, 3000, 2000)
    val denseNext = P4VoiceoverTimeline.SpeechSpan(3000, 4000, 2500)
    check(c.continuousRate(head, 1000, 3000, emptyList()) == 1.0f)
    check(c.continuousRate(head, 1000, 3000, listOf(denseNext)) > 1.25f)
    check(c.continuousRate(head, 1000, 3000,
        listOf(P4VoiceoverTimeline.SpeechSpan(5000, 6000, 5000))) == 1.0f)
    check(c.continuousRate(head, 3400, 3000, emptyList()) == 1.5f)
    // R5B: the same 20ms tolerance applies to each cumulative prefix,
    // not separately to each cue. Meaningful deficits still accelerate.
    check(c.continuousRate(head.copy(durationMs = 2020), 1000, 3000, emptyList()) == 1.0f)
    check(c.continuousRate(head.copy(durationMs = 2021), 1000, 3000, emptyList()) > 1.0f)
    val nearFit = P4VoiceoverTimeline.SpeechSpan(3000, 4000, 1170)
    check(c.continuousRate(head, 1000, 3000, listOf(nearFit)) == 1.0f)
    check(c.continuousRate(head, 1000, 3000,
        listOf(nearFit.copy(durationMs = 1171))) > 1.0f)
    check(c.continuousRate(head, 1000, 3000, listOf(nearFit,
        P4VoiceoverTimeline.SpeechSpan(4000, 5000, 1020))) > 1.0f)
    // A later easy cue must not hide a meaningful earlier deficit.
    check(c.continuousRate(head.copy(durationMs = 2200), 1000, 3000,
        listOf(P4VoiceoverTimeline.SpeechSpan(3000, 5000, 100))) > 1.0f)
    check(c.adaptiveRate(2020, 1000, 3000) == 1.0f)
    check(c.adaptiveRate(2021, 1000, 3000) > 1.0f)
    println("P4_VOICEOVER_R5B_SHARED_NATURAL_RATE_TOLERANCE_PASS_NOT_TV_AUDIO")
    println("P4_VOICEOVER_CONTINUITY_DENSE_PASS_NOT_TV_AUDIO")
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
    // Synthetic PCM (no film/audio data). Verify quiet-window detection
    // and the real policy invoked by Prepared, not only arithmetic.
    fun pcm(vararg quietRanges: IntRange): ByteArray {
        val wav = ByteArray(44 + 48_000 * 2 * 4)
        for (frame in 0 until 48_000 * 4) {
            val ms = frame / 48
            val value = if (quietRanges.any { ms in it }) 0 else 12000
            val at = 44 + frame * 2
            wav[at] = value.toByte()
            wav[at + 1] = (value shr 8).toByte()
        }
        return wav
    }
    val quiet = checkNotNull(c.quietWindow(pcm(2000..2319)))
    check(quiet.fromFrame == 2020 * 48 && quiet.untilFrame == 2300 * 48)
    check(c.quietWindow(pcm()) == null)
    check(c.quietWindow(pcm(0..399, 3600..3999)) == null)
    check(c.quietWindow(pcm(900..1219, 2000..2319)) == null)
    check(c.quietWindow(pcm(2000..2099)) == null)
    check(c.firstPhraseRate(4000, 0, 4200, quiet) == 1.0f)
    val firstRate = c.firstPhraseRate(4000, 0, 3650, quiet)
    check(firstRate > c.adaptiveRate(4000, 0, 3650) && firstRate <= 1.25f)
    val tail = checkNotNull(c.tailPhraseRate(192000, 2100 * 48,
        1750, 3650, quiet, firstRate))
    check(tail == 1.0f)
    check(c.tailPhraseRate(192000, 2400 * 48, 2000, 3650, quiet, firstRate) == null)
    check(c.tailPhraseRate(192000, 1900 * 48, 1600, 3650, quiet, firstRate) == null)
    check(c.firstPhraseRate(4000, 0, 2000, quiet) == 1.25f)
    check(c.firstPhraseRate(4000, 0, 3650, null) == c.adaptiveRate(4000, 0, 3650))
    // Regression: AVD07's new profile was excluded at BOTH native gates.
    // Equal PCM and timeline must receive the exact same adaptive policy.
    for (voiceId in listOf("mai_anh_v3turbo_385_int8_cpu8_avd1",
        "duyen_ha_my_v3turbo_385_int8_cpu8_avd1_ba9a7cb7",
        "mai_anh_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25",
        "duyen_ha_my_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25",
        "hr01_v3turbo_385_int8_cpu8_avd19_18ae1a25",
        "hr03_v3turbo_385_int8_cpu8_avd19_d33679e6")) {
        check(c.isAdaptiveVoice(voiceId))
        val detected = if (c.isAdaptiveVoice(voiceId))
            c.quietWindow(pcm(2000..2319)) else null
        check(detected == quiet)
        val window = if (c.isAdaptiveVoice(voiceId))
            c.adaptiveWindow(1000, 3000, 3000, 300, 3100) else null
        check(window == dense)
        check(c.adaptiveRate(3000, dense.startMs, dense.deadlineMs) > 1.0f)
        check(c.firstPhraseRate(4000, 0, 3650, detected) == firstRate)
    }
    check(!c.isAdaptiveVoice("ngoc_linh_v3turbo_onnx"))
    check(!c.isAdaptiveVoice("unknown"))
    println("P4_VOICEOVER_BOTH_PROFILES_ADAPTIVE_PASS_NOT_TV_AUDIO")
    println("P4_VOICEOVER_ADAPTIVE_PHRASE_POLICY_PASS_NOT_TV_AUDIO")
    println("P4_VOICEOVER_NATURAL_QUEUE_CLOCK_PASS_NOT_TV_AUDIO")
}
