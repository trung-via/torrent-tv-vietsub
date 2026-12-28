# External subtitle constant-offset recovery

**Human decision 2026-12-28:** preserve a downloaded external subtitle and
automatically correct a verified constant offset within ±30 seconds when
dialogue has not been lost. Do not waste a second search on the same timing
edition. A replacement remains appropriate for independently proven missing
dialogue or a timing mismatch that cannot be corrected by this offset.

## Research and implementation

- [ffsubsync](https://github.com/smacke/ffsubsync) aligns speech-activity
  signals from a video or another subtitle; multiple distributed samples
  help detect drift. [ALASS](https://github.com/kaegi/alass) also supports
  split-point and frame-rate correction. These are reference designs, not
  new runtime dependencies. Speech activity alone cannot establish word
  completeness. No installation, media retrieval, or provider effect is
  needed for this first source change.
- Reuse the Owner's existing independently timed, selected-file embedded
  capture and the existing G1 candidate binding. Unique normalized dialogue
  anchors, ordered and spread over thirds of the reference, estimate a signed
  median correction. A complete captured index and equal normalized word
  sequence attest relative to this reference track, not to all actual
  spoken words. Thresholds (8 anchors, 1.5 s maximum residual) are conservative
  implementation choices, not universal empirical constants. Two absent
  English dialogue windows require corroborating text absence and timing
  gaps; ambiguous wording or partial reference is not a replacement trigger.
- When correction is established and bounded, generate a separate SRT before
  the first P2 handoff, preserving every cue, duration and text. The
  original download and verification remain immutable; an additive private
  external-sync.json pins raw and aligned hashes, exact reference generation,
  index/transcript hashes and measured offset. The existing catalog verifies
  the derived asset deterministically from those inputs. No new TV protocol,
  worker or provider, no clipping, and no retranslation of existing jobs.
- Independently measured complete-reference mismatch beyond ±30 seconds,
  distributed nonconstant shift, or two corroborated missing caption windows
  use the existing one-shot ConfirmedCandidateMismatch route. A replacement
  is checked against the same reference; different candidate IDs alone are
  not proof. Unknown, unavailable or partial references preserve the original
  path. They are not new product gates or sync/completeness PASS.

## Evidence and limitations

Retained real-film external download: 1,735 cues versus 237 independently
captured embedded cues from the same selected file. Local algorithm observed
96 unique dialogue anchors, correction −24,023 ms, maximum residual 1,377 ms.
The reference covers only the first part of the film; the result is
OFFSET_ESTIMATED, not a full-film correction. No media text in repository.

Synthetic tests exercise ±30 s, already aligned, missing captions, drift,
repeated text, language mismatch, partial reference, no clipping, native
acquisition, immutable receipt/cache consumer and existing bounded replacement.

## Remaining work

1. For movies without an already captured same-language reference (including
   MP4), evaluate local VAD correlation using separated opening/middle/late
   audio windows and independent ASR text coverage. VAD alone estimates
   time alignment, not completeness. Do not require downloading the whole
   movie again; use exact authorized local media or already available ranges.
   Installed FFmpeg has no Whisper filter, and no local VAD/ASR model has been
   verified at this checkpoint. Do not silently substitute an external model.
2. Already cached translations keep their immutable P2 source and revision
   identity; a later verified presentation-offset path may reuse them without
   translation, with paired subtitle/voice and manual override semantics.
3. Current Windows/Redmi installations are not modified by this source PR.
   Confirm native acquisition and actual playback separately after deployment
   authority; no replay of earlier ambiguous requests.

## Follow-up: local audio reference experiment (22:40 ICT)

Actual isolated Windows CPU benchmark, authored speech only: 18 original
sentences (161 words), 195.047 s mono PCM, two local TTS voices, varied gaps
and rates. No private movie, external subtitle text, cloud inference, runtime
installation or new provider. WebRTC VAD wheels 2.0.14.post1 cp314 win_amd64
MIT, wheel SHA-256 81299c26ea7eacc9bef03320150a6a71437bdfca0fe7056637918fd93f0176f4.
The official whisper.cpp b5907 x64 binary archive had SHA-256
ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b; independently
downloaded model tiny.en MIT SHA-256
921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f,
matching the published hashes. All tools were isolated from the installed
Owner.

| Method | Actual synthetic result |
|---|---|
| VAD-only global offset, known late 24.023 s | estimate −24.510 s; already-aligned control incorrectly suggests −0.480 s |
| VAD-only two omitted captions | still estimates −24.510 s with Dice 0.8286; cannot certify completeness |
| VAD-only split timing | distributed estimates −8.520/−16.500/−24.540 s |
| Windows local dictation | 18/161 word edits (11.18% WER), individual utterances |
| Whisper tiny.en whole clip | 7/161 edits (4.35% WER), one omitted sentence, 23.040 s wall |
| WebRTC VAD windows → same Whisper | 18/18 windows, 2/161 edits (1.24% WER), both digit/word orthography; 0 edits after only those normalizations, 28.161 s wall |

The new provider-neutral offline audio reference adapter consumes exact PCM
and independent VAD/ASR outputs, preserving physical audio positions, partial
coverage, and failed/empty windows. Its actual experimental replay confirmed
18/18 exact SHA-matched ASR input windows from the local execution. The same
text alignment algorithm measured −24.224 s versus known −24.023 s (201 ms
error), 18 anchors, residual 52 ms; removing two subtitle captions returned
MISSING_DIALOGUE, 16 anchors, two corroborating windows. No automatic
authority from this research adapter. Synthetic clean speech cannot establish
real film accuracy, especially with overlapping dialogue, score, noise,
accent, different language or VAD false negatives.

Next integration: exact selected file/audio track and trusted local PCM
origin; use short distributed windows for quick offset evidence, then full
available audio/independent ASR for text coverage before asserting intact
dialogue. A sampled offset is not completeness. Avoid full-file network
refetch, fall back to existing manual delay when unresolved. An audio-specific
small zero-offset deadband and boundary uncertainty require real validation.
The existing signed P4 presentation clock applies one offset to both visual
subtitle and paired voice. For already translated jobs, prefer a new-session
bound verified correction separate from the immutable P2 source/translation
hashes, with manual override; never rewrite an already-published same-version
P4 payload or replay a paid translation. Runtime adapter, real media
acceptance and deployment remain separate next steps.

### Local selected-file audio adapter (offline, not a streaming path)

The next step reuses `OwnerPinnedFiles` and the existing verified selected-file
reader. `owner_local_audio_sync.scan_pinned_audio` admits only an explicit
complete private file whose basename and byte count match the selected record.
No pin, an incomplete stream, multiple audio tracks, non-English metadata,
unknown/nonzero origin, or a duration disagreement leaves the reference
unavailable. The decoder is local file/pipe only, uses the sole explicitly
English audio stream, zero-origin resampling, a media-duration and wall-time
bound, and independently rechecks file identity and the selected/pinned
record before returning. `LocalWhisper` uses existing enrolled executable and
model hashes, private temporary WAV/JSON and CPU budget. It does not install
or call any remote model. VAD/ASR completeness is relative to recognition;
no automatic correction or candidate rejection follows from this adapter yet.
Personal-stream mode has no local complete pin, so it remains unavailable;
there is deliberately no new remote read or torrent refetch.

Actual offline Windows lab: muxed **the same** previously authored speech
into a neutral MKV (6,296,681 bytes), 195.047s, one English PCM audio track,
FFmpeg/ffprobe and local whisper.cpp tiny.en + WebRTC VAD. Measured 18/18
utterances, 16.522s wall, 0 failed windows, 18 anchors, residual 52ms;
known shift -24023ms, model estimate -24224ms (201ms error). Deleting two
source cues gave MISSING_DIALOGUE with 16 anchors and two missing windows.
This verifies the actual local-container/decode/ASR seam, not an independent
new speech corpus or actual commercial film. Mixed audio, multiple tracks,
long duration and real stream integration remain unverified. Existing
translated revisions stay byte-identical. The next consumer must apply any
verified correction only as a separately authenticated per-session presentation
offset shared by subtitles and voice (or a new immutable source before P2),
not rewrite an already published revision or trigger translation again.

### Reuse an already translated subtitle without a new download or translation

Native cache receipt, selected MKV metadata and complete same-language embedded
reference are read-only inputs. `retained_presentation_offset` verifies the
cached EN job's exact source SHA against the original retained native source;
a different or already aligned derivative is not shifted twice. The existing
`reference_alignment` recomputes the correction and validates all shifted cue
bounds, but the derivative is discarded. Partial/conflicting/unavailable
references yield zero (prior playback behavior), not a new required gate.

The existing P4 activation request and session-key derivation are unchanged.
New TV clients request `X-P4-Presentation-Offset: v1` on normal AI activation;
new Owner responds with a domain-separated HMAC `TTV-P4-ACTIVATED-V3` binding
media key, nonce, session, exact source hash and integer ±30,000ms offset.
Old Owner returns existing V1 (zero); old TV receives V1, and downloaded-VI
V2 is separate/unmodified. No negotiation retry, new provider or new queue.
The offset is calculated only for the opted-in response, once at activation;
revision payloads, timestamps, source hashes, checkpoints and WAVs are not
changed. Both visual and narration clocks use the same offset. Manual edits
(including explicit reset to 0) override automatic delay across same-source
rebinds, and a different source or media item clears the old choice.

Local/synthetic coverage: acquire once with partial reference, later complete
that same immutable capture and read -24,023ms without any write, download or
translation; incorrect media/size and derived hash return zero. The existing
rolling registry/P4 test checks exact same revision payload and unchanged
provider-call count on a new signed activation. Offline source compilation and
actual APK/device evaluation are separate. If TV only restores a saved local
subtitle without contacting paired Owner, no fresh signed offset is available.
The audio adapter of #349 remains advisory; it does not silently turn ASR
results into a signed automatic correction or claim completeness on live streams.
