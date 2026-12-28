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
