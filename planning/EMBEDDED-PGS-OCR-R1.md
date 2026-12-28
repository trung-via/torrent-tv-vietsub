# Embedded PGS OCR R1 — research candidate (2026-12-09)

Human approved research and implementation after PR #290. Exact baseline f9f9884a2f3ceff4f105ff8723622db493b416d3.
HostOps run 48195561963: fresh Owner, 7/7 modules, latest Embedded event blocked, MKV with one Japanese (jpn) HDMV PGS bitmap track and no text tracks. FFmpeg available; Tesseract/PyAV missing in observed Windows Python context. No media identifiers or dialogue retained in public evidence.

## Design and experiment

- Prefer the existing FFmpeg PGS decoder rather than implementing palette, RLE, composition and epoch state separately. Matroska maps S_HDMV/PGS segments to blocks; not every block is a subtitle cue. See https://www.matroska.org/technical/subtitles.html#hdmv-presentation-graphics-subtitles and https://www.ffmpeg.org/doxygen/5.1/pgssubdec_8c_source.html.
- Tesseract is a local OCR CLI with language packs, including jpn; https://tesseract-ocr.github.io/tessdoc/Installation.html. RapidOCR is an alternative benchmark if Japanese accuracy is inadequate; https://rapidai.github.io/RapidOCRDocs/main/en/model_list/.
- Synthetic two-cue Japanese SUP: FFmpeg 7.1.5 emitted duplicate hold and clear frames. With copyts, the actual display frames matched source 90k PTS. Tesseract 5.5.0 jpn correctly read both generated Japanese sentences; 1000–3000 ms, 4000–6000 ms, about 0.45 seconds combined on the separate lab container. No real-film accuracy or Windows latency claim.
- R1 adapter parses closed display intervals, decodes only subtitle plane, crops/inverts, OCRs up to 8 cues, refuses missing end/invalid frame map. No provider, new service, new worker, or runtime change. Exact existing Owner/LEAN120/P4 behavior unaffected.
- R2: verify selected-file PGS extraction from TorrServer (FFmpeg exact stream copy to SUP; test PTS against MKV timestamps, no video decode). Benchmark actual Windows jpn OCR and obtain a bounded prefix from the observed film. Need to validate partial source acquisition and resume/seek at decoder epoch boundaries. Do not manufacture a complete Smart Seek Cues index from dynamic SUP prefixes: existing EmbeddedIndex points are immutable and bound to P4 identity. Decide how the actual PGS composition index can be bound to the existing capture/segment/aggregate contract before wiring.
- R3: wire the chosen exact PGS source into existing LEAN120/P4 only after timing, identity and resume are proven. Preserve PR #290 text behavior, historical blocked claims, source fingerprints and existing checkpoint semantics. No fake whole-film completion, no automatic blocked-event replay. Actual Redmi cue and seek are runtime acceptance, not implied by unit tests.

R1 is a narrow experimental candidate, not production integration. Current limits: PGS only, horizontal Japanese initial model, grayscale rendering may be inadequate for unusual dark/color palettes, requires real decoder output mapping, no OCR confidence benchmark, no install or provider request. Missing closed display intervals are not guessed.

## R2 continuation (2026-12-09)

- HostOps 48197587421: pinned portable Tesseract 5.5.3 + jpn fast model, 8/8 nonempty OCR results with Japanese characters, 133 characters, 1106 ms OCR; no manual image/text accuracy QA. Same movie prefix extraction 340 ms, decode+OCR 1249 ms.
- HostOps 48197920167: original index 5110 raw PGS packet points, first 19353 ms, last 6529231 ms, initial payload parse failed. HostOps 48199170667: track uses frame-scoped ZLIB; 32/32 sample payloads decoded, 32 SimpleBlocks, 22 visible compositions, 10 clear, 10 epoch starts, no explicit BlockDuration. Sample read took 6075 ms. These are packet points, not whole-film dialogue count.
- R2 candidate adds read-only indexed packet acquisition and bounded reconstruction from an explicit epoch using the existing Smart Seek reader. No global selector override in production code. Validate track, cluster time, block timestamp, zlib bounds, complete display packets, and original visible ordinal/timing. Japanese single-track SimpleBlock scope only. Reject unsupported duration/block types and missing epoch rather than guessing.
- Remaining: validate exact candidate indexed prefix on Windows; choose stable complete-coverage representation for clear packet ordinals without faking dialogue or changing historical P4 identity; validate seek and continuation. No Owner integration, provider operation, or TV PASS yet.

## R3 candidate (2026-12-09)

Manual Embedded only; PGS gets a distinct fingerprint namespace and the existing immutable capture snapshots with a PGS-only `cleared` ordinal field. Old text captures keep exactly their serialized schema. Packet ordinals are contiguous classified coverage, while only visible, closed OCR text is admitted into existing LEAN120 segment jobs. On resume, bounded previous-epoch decode provides context and previously committed OCR is not repeated. Existing signed P4 identity is stable, raw index count remains an upper bound and clear-only progress does not reoffer a revision. Complete indexed classification flushes the last LEAN120 segment, without full-film coverage claims. No new queue or worker. Current PGS scope: Japanese single-track SimpleBlock, no arbitrary TV playhead prioritization; chronological resume. Unsupported/corrupt or unclosed tail is not guessed. Real OCR accuracy remains unscored.

## DVD bitmap track diagnostic (2026-12-28)

Selected-file observation: three DVD subtitle tracks (declared English,
French, Spanish), no PGS. Existing indexed PGS acquisition only supports a
single verified Japanese PGS track; it previously reported generic
BITMAP_OCR_TRACK_UNVERIFIED when presented eligible S_VOBSUB tracks.
The PGS selector now reports BITMAP_OCR_DVD_SUBTITLE_UNSUPPORTED for that
exact codec if no supported Japanese PGS candidate exists. This is track
metadata evidence, not a selected DVD track or an OCR/translation result.

A DVD implementation needs the existing matched-file index, verified
language and unique track policy, bounded CodecPrivate palette/size,
bounded SPU control-chain and packet timing verification (not PGS
epochs or next-display duration), actual FFmpeg DVD subtitle-plane
decoding, a pinned local language OCR model, and a distinct source and
checkpoint fingerprint. Preserve declared language and reject missing
or conflicting track identity or duration. Reuse the existing LEAN120
and P4 timed-cue consumer only after synthetic decoder, resume and
consumer checks. No DVD decoder or deployed change is claimed by this
diagnostic; existing external/text and Japanese PGS routes are unchanged.

## Manual Embedded English VobSub implementation (2026-12-28)

Separate DVD source/checkpoint namespace and immutable decoded SPU hashes.
Only explicit Manual Embedded may enter this lane after no text and no
verified Japanese PGS candidate. Exact enabled, non-forced English
S_VOBSUB (including the Matroska eng default only where both language
elements are absent; explicit BCP47 retains precedence). Bound CodecPrivate
canvas and neutral IDX options, palette, existing frame-scoped zlib, exact
index/block track, SPU start/stop control and duration agree before OCR.
Temporary subtitle-only Matroska remux is decoded by existing FFmpeg;
no video frames, external source lookup, new service or provider. Explicit
adjacent stop/start may be a verified visible transition, never inferred
from the following cue. Resume re-reads metadata/index, compares
CodecPrivate and last immutable packet/time, and appends at most eight
chronological visible cues; no PGS clear ordinals or cross-track reuse.
Old EN and PGS serialization omit the new optional fields exactly.

OCR reuses the verified Tesseract 5.5.3 runtime and requires separately
provisioned pinned English tessdata_fast model: upstream commit
87416418657359cb625c412a48b6e1d6d41c29bd, Git blob
bbef4675053b5b468cdb477053e28b1c698ba08e, 4113088 bytes, SHA256
7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2,
Apache-2.0. Runtime installation/deployment is separate.

Synthetic actual-convention fixture (1920x1080, absent language default,
default zlib, English/French/Spanish tracks) produced both authored English
sentences exactly through actual FFmpeg and pinned OCR, with two separate
capture steps and one OCR per immutable cue. The exact selected local
movie read-only first-two-cue trial used 8 requests/493164 bytes, verified
track4 and 1814-point index; cue times 88505–90587 and 93051–95463ms,
nonempty OCR 35 and 22 characters. No dialogue, bitmap or raw media
retained in repository; no translation or TV operation. The adjacent
boundary test subsequently closed the exact stop/next-start decoder
transition. Real OCR accuracy beyond these nonempty cues, full indexed
coverage, current-playhead latency, actual P4/TV acceptance are unverified.
First startup segment remains eight chronological cues; later capture
steps use the existing bitmap/nonbuffered progressive flow (120-cue
segment membership, no extra provider or sparse checkpoint policy).
