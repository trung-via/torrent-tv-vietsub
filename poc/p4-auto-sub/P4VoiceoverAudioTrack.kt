// SPDX-License-Identifier: GPL-3.0-only
package com.spacesarmat.omp.player

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.PlaybackParams
import android.os.Build
import android.util.Log
import java.util.TreeMap

/**
 * PCM16 48 kHz speech sidecar mixed by Android with the existing VLC sound.
 *
 * prepare() runs OFF the Activity UI thread, verifies the exact WAV layout,
 * and loads MODE_STATIC without any network/model operations. The Activity
 * invokes enqueue/tick/reset/close on its main thread. One cue may play at
 * a time; pause, seek, buffering or a film switch revokes playback promptly.
 * Whether SPDIF/soundbar actually mixes both tracks needs REAL Redmi proof.
 */
internal class P4VoiceoverAudioTrack {
    internal class Prepared private constructor(
        val offer: P4VoiceoverOffer, private val player: AudioTrack,
        private val frames: Int,
    ) {
        private var running = false
        internal fun complete(): Boolean = player.playbackHeadPosition >= frames
        internal fun play() {
            if (!running) {
                player.play()
                running = true
            }
        }
        /** Apply once, on the actual VLC-clock start; pause/resume retain rate. */
        internal fun start(speed: Float) {
            if (speed > 1.0f) {
                if (Build.VERSION.SDK_INT >= 23) {
                    try {
                        player.playbackParams = PlaybackParams()
                            .setSpeed(speed).setPitch(1.0f)
                            .setAudioFallbackMode(PlaybackParams.AUDIO_FALLBACK_MODE_FAIL)
                    } catch (_: Exception) {
                        // Unsupported native stretching must not drop/mute speech.
                        Log.w("TorrentTV-Vietsub", "P4_VOICE_ADAPTIVE_RATE_FALLBACK")
                    }
                } else {
                    Log.w("TorrentTV-Vietsub", "P4_VOICE_ADAPTIVE_RATE_FALLBACK")
                }
            }
            play()
        }
        internal fun pause() {
            if (running) {
                player.pause()
                running = false
            }
        }
        internal fun close() {
            try { pause() } catch (_: Exception) {}
            try { player.flush() } catch (_: Exception) {}
            player.release()
        }

        companion object {
            internal fun fromWav(offer: P4VoiceoverOffer, wav: ByteArray): Prepared {
                fun u16(at: Int): Int =
                    (wav[at].toInt() and 255) or ((wav[at + 1].toInt() and 255) shl 8)
                fun u32(at: Int): Long =
                    (u16(at).toLong() or (u16(at + 2).toLong() shl 16))
                fun chunk(at: Int, text: String): Boolean =
                    wav.copyOfRange(at, at + 4).contentEquals(text.toByteArray(Charsets.US_ASCII))
                if (wav.size !in 46..3_000_000 || !chunk(0, "RIFF") ||
                    !chunk(8, "WAVE") || !chunk(12, "fmt ") ||
                    !chunk(36, "data") || u32(4) != wav.size.toLong() - 8L ||
                    u32(16) != 16L || u16(20) != 1 || u16(22) != 1 ||
                    u32(24) != 48_000L || u32(28) != 96_000L ||
                    u16(32) != 2 || u16(34) != 16 ||
                    u32(40) != wav.size.toLong() - 44L ||
                    (wav.size - 44) % 2 != 0) {
                    throw IllegalArgumentException("P4_VOICE_WAV_PCM_FORMAT_INVALID")
                }
                val expectedMs = ((wav.size.toLong() - 44L) * 1000L + 48_000L) / 96_000L
                if (offer.sampleRate != 48_000 ||
                    kotlin.math.abs(expectedMs - offer.durationMs.toLong()) > 2L) {
                    throw IllegalArgumentException("P4_VOICE_WAV_DURATION_INVALID")
                }
                val pcmLength = wav.size - 44
                val track = AudioTrack.Builder()
                    .setAudioAttributes(AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                    .setAudioFormat(AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(48_000)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .setBufferSizeInBytes(pcmLength).build()
                try {
                    // MODE_STATIC starts in STATE_NO_STATIC_DATA until write().
                    if (track.state == AudioTrack.STATE_UNINITIALIZED ||
                        track.write(wav, 44, pcmLength, AudioTrack.WRITE_BLOCKING) != pcmLength ||
                        track.state != AudioTrack.STATE_INITIALIZED) {
                        throw IllegalStateException("P4_VOICE_AUDIO_TRACK_NOT_READY")
                    }
                    return Prepared(offer, track, pcmLength / 2)
                } catch (exc: Exception) {
                    track.release()
                    throw exc
                }
            }
        }
    }

    private val pending = TreeMap<Pair<Long, Int>, Prepared>(
        compareBy<Pair<Long, Int>> { it.first }.thenBy { it.second })
    private var active: Prepared? = null
    private var previousEndMs: Long? = null
    private val queuedKeys = mutableSetOf<String>()
    internal val isSpeaking: Boolean get() = active != null
    internal val hasAudio: Boolean get() = active != null || pending.isNotEmpty()
    internal val hasCapacity: Boolean get() = pending.size < 8

    /** Main-thread only. No silent overwrite of another cue at the same time. */
    internal fun enqueue(prepared: Prepared): Boolean {
        val offer = prepared.offer
        if (queuedKeys.contains(offer.ttsKey)) {
            prepared.close()
            return true
        }
        if (pending.size >= 8) {
            prepared.close()
            return false
        }
        pending[offer.startMs to offer.cueNumber] = prepared
        queuedKeys.add(offer.ttsKey)
        return true
    }

    /** Called on the OMP Activity clock, not the TTS/network worker clock. */
    internal fun tick(positionMs: Long, playing: Boolean, buffering: Boolean): Boolean {
        val current = active
        if (current != null) {
            // The controller resets on seek/film switch. Never truncate an
            // active WAV at the display deadline; preserve its chosen rate.
            if (current.complete()) {
                current.close()
                active = null
            } else {
                try {
                    if (playing && !buffering) current.play() else current.pause()
                    return playing && !buffering
                } catch (_: Exception) {
                    current.close()
                    active = null
                }
            }
        }
        while (pending.isNotEmpty()) {
            val first = pending.firstEntry()
            val cue = first.value.offer
            val adaptive = cue.voiceId == P4VoiceoverTimeline.ADAPTIVE_VOICE_ID
            val window = if (adaptive) P4VoiceoverTimeline.adaptiveWindow(
                cue.startMs, cue.endMs, cue.durationMs, previousEndMs,
                pending.higherEntry(first.key)?.value?.offer?.startMs) else null
            val decision = if (window == null) P4VoiceoverTimeline.decision(
                positionMs, cue.startMs, playing, buffering)
            else if (!playing || buffering) "PAUSE"
            else if (positionMs < window.startMs) "WAIT" else "PLAY"
            when (decision) {
                "PAUSE", "WAIT" -> return false
                "PLAY" -> {
                    val ready = pending.pollFirstEntry().value
                    try {
                        val speed = if (window == null) 1.0f else
                            P4VoiceoverTimeline.adaptiveRate(cue.durationMs,
                                positionMs, window.deadlineMs)
                        if (window != null &&
                            positionMs + kotlin.math.ceil(cue.durationMs / speed.toDouble()).toLong()
                                > window.deadlineMs + 20L) {
                            Log.w("TorrentTV-Vietsub", "P4_VOICE_ADAPTIVE_TIMING_MISS")
                        }
                        ready.start(speed)
                        previousEndMs = cue.endMs
                        active = ready
                        return true
                    } catch (_: Exception) {
                        ready.close()
                        continue
                    }
                }
            }
        }
        return false
    }

    internal fun reset() {
        active?.close()
        active = null
        previousEndMs = null
        pending.values.forEach { it.close() }
        pending.clear()
        queuedKeys.clear()
    }

    internal fun close() = reset()
}
