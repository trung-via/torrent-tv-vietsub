// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/**
 * Activity-owned voice lane: existing P4 session → signed offers → pinned WAV
 * → AudioTrack. Network, SHA and PCM preparation run off the main thread.
 * No second Owner, service, listener, media stream, model or translation call.
 */
internal class P4VoiceoverController(
    private val host: String,
    private val port: Int,
    private val sid: String,
    private val mediaKey: String,
    sourceSha256: String,
    pairedSecret: ByteArray,
    private val certPin: String,
    private val onUnavailable: (String) -> Unit = {},
) {
    private val main = Handler(Looper.getMainLooper())
    private val secret = pairedSecret.clone()
    private val receiver = P4VoiceoverReceiver(sid, mediaKey, sourceSha256, secret)
    private val player = P4VoiceoverAudioTrack()
    private var generation = 0
    private var closed = false
    private var mode = "SUBS"
    private var voiceId = P4VoiceoverLanClient.MAI_ANH
    private var cursor = 0
    private var embeddedIndex = false

    internal fun setEmbeddedIndex(value: Boolean) {
        if (closed || embeddedIndex == value) return
        embeddedIndex = value
        generation++
        inflight = false
        cursor = 0
        lastFetchAt = 0L
    }
    private var inflight = false
    private var lastFetchAt = 0L
    private var lastPosition: Long? = null // raw VLC clock, including seek settle
    private var delayMs = 0L
    private var epochMs: Long? = null
    private var wasAdvancing = false

    internal fun setDelayMs(next: Long) {
        val bounded = P4VoiceoverTimeline.clampDelay(next)
        if (closed || delayMs == bounded) return
        delayMs = bounded
        // An explicit timing change invalidates old audio/HTTP completions,
        // but must not cancel an in-progress raw VLC seek settlement.
        resetSchedule()
    }

    private fun cuePosition(raw: Long): Long = P4VoiceoverTimeline.cuePosition(raw, delayMs)
    private var seekTargetMs: Long? = null
    private var seekRequestedAt = 0L
    private var failures = 0
    private var failedCue = -1
    private var failedCueAttempts = 0
    internal val hasPreparedAudio: Boolean get() = player.hasAudio

    internal fun setMode(next: String, voice: String = voiceId) {
        require(next in setOf("SUBS", "VOICE", "BOTH")) { "P4_VOICE_MODE_INVALID" }
        require(voice in setOf(P4VoiceoverLanClient.MAI_ANH, P4VoiceoverLanClient.HA_MY))
        if (closed || (mode == next && voiceId == voice)) return
        val changedVoice = voiceId != voice
        voiceId = voice
        mode = next
        generation++
        inflight = false
        // Switching OFF narration must cut audio immediately. The committed
        // WAV cache remains on the PC and can be rebound to this film later.
        if (next == "SUBS" || changedVoice) {
            player.reset()
            receiver.resetForSeek(sid, mediaKey)
            cursor = 0
            epochMs = null
            wasAdvancing = false
            if (next == "SUBS") seekTargetMs = null
        }
        failures = 0
        failedCue = -1
        failedCueAttempts = 0
        lastFetchAt = 0L
    }

    /**
     * Must be called on PlayerActivity's main thread for THIS paired film.
     * Returns whether the narration is audible/playing at this tick (not an
     * actual SPDIF/soundbar acceptance receipt).
     */
    internal fun tick(
        activeSession: String, activeMedia: String, positionMs: Long,
        playing: Boolean, buffering: Boolean,
    ): Boolean {
        if (closed) return false
        if (activeSession != sid || activeMedia != mediaKey) {
            close() // Never leak A's prepared voiceover into B.
            return false
        }
        // Explicit seek invalidates old audio immediately; the next engine
        // tick may still expose the pre-seek position. Do not fetch it again.
        val target = seekTargetMs
        if (target != null) {
            if (!P4VoiceoverTimeline.seekSettled(target, positionMs,
                    SystemClock.uptimeMillis() - seekRequestedAt)) return false
            seekTargetMs = null
        }
        if (P4VoiceoverTimeline.discontinuity(lastPosition, positionMs)) {
            seeked(activeSession, activeMedia)
        }
        lastPosition = positionMs
        if (mode == "SUBS") {
            player.reset()
            return false
        }
        val cueClock = cuePosition(positionMs)
        val advancing = playing && !buffering
        if (epochMs == null || (advancing && !wasAdvancing)) epochMs = cueClock
        wasAdvancing = advancing
        val epoch = checkNotNull(epochMs)
        val speaking = player.tick(cueClock, playing, buffering, epoch)
        val manifestAt = P4VoiceoverTimeline.manifestPosition(cueClock, epoch)
        val now = SystemClock.uptimeMillis()
        val fetchIntervalMs = if (failures > 0) 5_000L else 1_800L
        val elapsedMs = now - lastFetchAt
        // Preparation is safe while paused/buffering; only AudioTrack.tick plays.
        if (inflight || !player.hasCapacity || elapsedMs < fetchIntervalMs) {
            return speaking
        }
        lastFetchAt = now
        inflight = true
        val token = generation
        val after = cursor
        val requestedVoice = voiceId
        Thread {
            val page = try {
                P4VoiceoverLanClient.listCues(host, port, sid, secret, certPin, after,
                    manifestAt, requestedVoice)
            } catch (exc: Exception) {
                main.post {
                    if (closed || generation != token) return@post
                    inflight = false
                    failures++
                    // A stale heartbeat or interrupted LAN is not permanent.
                    if (failures == 3) {
                        // Network errors must not interrupt an already prepared WAV.
                        onUnavailable("P4_VOICE_OWNER_AUDIO_UNAVAILABLE")
                    }
                }
                return@Thread
            }
            main.post {
                if (closed || generation != token) return@post
                failures = 0
                processPage(page, token, cuePosition(lastPosition ?: positionMs))
            }
        }.start()
        return speaking
    }

    private fun processPage(
        page: P4VoiceoverLanClient.Page, token: Int, sampledPosition: Long,
    ) {
        var previous = cursor
        try {
            if (page.offers.size > 32) {
                throw IllegalArgumentException("P4_VOICE_PAGE_TOO_LARGE")
            }
            for (offer in page.offers) {
                if (offer.cueNumber <= previous) {
                    throw IllegalArgumentException("P4_VOICE_CUE_ORDER_INVALID")
                }
                receiver.verify(offer, sid, mediaKey)
                require(offer.voiceId == voiceId) { "P4_VOICE_SELECTION_MISMATCH" }
                previous = offer.cueNumber
                if (embeddedIndex && receiver.alreadyAccepted(offer)) {
                    cursor = offer.cueNumber
                    continue
                }
                // Keep eligible continuous speech, never pre-epoch history.
                if (!P4VoiceoverTimeline.canContinue(offer.startMs, offer.endMs,
                        sampledPosition, epochMs ?: sampledPosition)) {
                    cursor = offer.cueNumber
                    continue
                }
                // Do not buffer an entire film in the TV's memory.
                if (offer.startMs > sampledPosition + 20_000L) {
                    // A newly committed earlier ordinal may appear on the next poll.
                    if (embeddedIndex) cursor = 0
                    break
                }
                val selected = offer
                Thread {
                    val prepared = try {
                        val bytes = P4VoiceoverLanClient.wav(
                            host, port, sid, secret, certPin, selected)
                        P4VoiceoverAudioTrack.Prepared.fromWav(selected, bytes)
                    } catch (_: Exception) {
                        null
                    }
                    main.post {
                        if (closed || generation != token || mode == "SUBS") {
                            prepared?.close()
                            return@post
                        }
                        try {
                            val current = lastPosition?.let { cuePosition(it) } ?: sampledPosition
                            if (!P4VoiceoverTimeline.canContinue(selected.startMs,
                                    selected.endMs, current, epochMs ?: current)) {
                                prepared?.close()
                                cursor = selected.cueNumber
                                failedCue = -1
                                failedCueAttempts = 0
                                lastFetchAt = 0L
                            } else if (prepared != null) {
                                val outcome = receiver.receive(
                                    selected, sid, mediaKey, mode, "VLC") {
                                    player.enqueue(prepared)
                                }
                                if (outcome == "P4_VOICE_QUEUED_NOT_AUDIBLE_PROOF") {
                                    cursor = selected.cueNumber
                                    failedCue = -1
                                    failedCueAttempts = 0
                                    lastFetchAt = 0L // bounded lookahead, not 1.8s per cue
                                } else if (outcome == "P4_VOICE_DUPLICATE") {
                                    // Receiver did not call enqueue: release the
                                    // newly prepared track, then skip this cue.
                                    prepared.close()
                                    cursor = selected.cueNumber
                                    lastFetchAt = 0L
                                } else if (outcome != "P4_VOICE_NOT_QUEUED") {
                                    prepared.close()
                                }
                            } else {
                                if (failedCue != selected.cueNumber) {
                                    failedCue = selected.cueNumber
                                    failedCueAttempts = 0
                                }
                                failedCueAttempts++
                                // A bad WAV cannot starve later cues.
                                if (failedCueAttempts >= 2) {
                                    cursor = selected.cueNumber
                                    failedCue = -1
                                    failedCueAttempts = 0
                                }
                            }
                        } catch (_: Exception) {
                            prepared?.close()
                        } finally {
                            inflight = false
                        }
                    }
                }.start()
                return
            }
        } catch (_: Exception) {
            // No trust is granted to a malformed list; subtitles keep going.
        }
        // A page containing only expired offers need not wait another poll.
        if (page.more && cursor > 0 && cursor == previous) lastFetchAt = 0L
        // Sparse coverage can insert a cue behind an earlier page cursor.
        // Revisit the current timestamp window after exhausting this page.
        // Already accepted offers are skipped above without WAV download.
        if (embeddedIndex && !page.more) cursor = 0
        inflight = false
    }

    internal fun seeked(activeSession: String, activeMedia: String, targetMs: Long? = null) {
        if (closed || activeSession != sid || activeMedia != mediaKey) return
        resetSchedule()
        seekTargetMs = if (mode == "SUBS") null else targetMs
        seekRequestedAt = SystemClock.uptimeMillis()
    }

    private fun resetSchedule() {
        generation++
        inflight = false
        cursor = 0
        player.reset()
        receiver.resetForSeek(sid, mediaKey)
        lastPosition = null
        epochMs = null
        wasAdvancing = false
        failures = 0
        failedCue = -1
        failedCueAttempts = 0
        lastFetchAt = 0L
    }

    internal fun close() {
        if (closed) return
        closed = true
        generation++
        inflight = false
        player.close()
        receiver.close()
        secret.fill(0)
    }
}
