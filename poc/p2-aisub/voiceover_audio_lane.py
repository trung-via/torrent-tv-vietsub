"""Opt-in audio catalog for the EXISTING paired P4 HTTPS listener.

Owner's one VieNeu consumer registers only committed 48-kHz cue WAV receipts.
Authenticated TV sessions may list signed cue offers and fetch verified WAVs;
neither operation calls AGY, TTS or creates another HTTP listener.
"""
from __future__ import annotations

import json
import re
from threading import Lock

from lan_revision_feed import SessionRevisionFeed
from progressive_handoff import SubtitleRevision
from voiceover_audio_store import AudioReceipt, VoiceoverWavStore
from voiceover_revision import NarrationCue, TranslationRevision, plan_voiceover
from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID

_KEY = re.compile(r"[0-9a-f]{64}\Z")
_PAGE = 32
_MAX_ENTRIES = 8192


class VoiceoverAudioLane:
    def __init__(self, *, store: VoiceoverWavStore,
                 voice_id: str = DEFAULT_VOICE_CACHE_ID,
                 voice_ids: tuple[str, ...] | None = None) -> None:
        if not isinstance(store, VoiceoverWavStore):
            raise ValueError("P4_VOICE_STORE_REQUIRED")
        # Validate the local voice/cache identity before any model is loaded.
        if not isinstance(voice_id, str) or not re.fullmatch(
                r"[A-Za-z0-9_-]{1,64}", voice_id):
            raise ValueError("P4_VOICE_ID_INVALID")
        self.store = store
        self.voice_id = voice_id
        self.voice_ids = voice_ids or (voice_id,)
        if voice_id not in self.voice_ids or any(not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", v) for v in self.voice_ids):
            raise ValueError("P4_VOICE_ID_INVALID")
        self._lock = Lock()
        # Native P4 media key and P2 worker media key differ in the R2 flow.
        # Bind only an already-verified film/source mapping, never by SHA alone.
        self._aliases: dict[tuple[str, str], str] = {}
        self._preferred: tuple[str, str] | None = None
        # Memoize one immutable production revision and voice only.
        self._registration_plan: tuple[SubtitleRevision, str, dict[str, NarrationCue]] | None = None
        # TV session is deliberately NOT part of cache identity. Revisit A
        # reuses its WAV, but a stale session can never obtain its bytes.
        self._entries: dict[tuple[str, str, str, int],
                            tuple[TranslationRevision, NarrationCue, AudioReceipt]] = {}

    def invalidate_media(self, tv_media_key: str) -> None:
        """Drop only delivery aliases, never shared WAVs or worker data."""
        with self._lock:
            for key in list(self._aliases):
                if key[0] == tv_media_key:
                    del self._aliases[key]

    def bind_verified_media(self, *, worker_media_key: str,
                            tv_media_key: str, source_sha256: str) -> None:
        """Bind an R2-verified P2 film to the native P4 media identity.

        TTS WAV cache stays keyed by the worker's original media identity,
        preserving A→B→A reuse. TV offers are re-signed to the native key.
        """
        if (not isinstance(worker_media_key, str)
                or not re.fullmatch(r"media\.[0-9a-f]{64}", worker_media_key)
                or not isinstance(tv_media_key, str)
                or not re.fullmatch(r"media\.[0-9a-f]{64}", tv_media_key)
                or not isinstance(source_sha256, str)
                or not _KEY.fullmatch(source_sha256)):
            raise ValueError("P4_VOICE_MEDIA_BINDING_INVALID")
        key = (tv_media_key, source_sha256)
        with self._lock:
            old = self._aliases.get(key)
            if old is not None and old != worker_media_key:
                raise ValueError("P4_VOICE_MEDIA_BINDING_COLLISION")
            self._aliases[key] = worker_media_key
            self._preferred = (worker_media_key, source_sha256)
            if len(self._aliases) > 128:
                victim = next(k for k in self._aliases if k != key)
                del self._aliases[victim]

    def on_audio_ready(self, revision: TranslationRevision,
                       cue: NarrationCue, receipt: AudioReceipt, *,
                       voice_id: str | None = None) -> None:
        """Owner-only callback after TTS WAV has committed; no network I/O."""
        if not isinstance(cue, NarrationCue) or not isinstance(receipt, AudioReceipt):
            raise ValueError("P4_VOICE_RECEIPT_INVALID")
        selected = self.voice_id if voice_id is None else voice_id
        if selected not in self.voice_ids:
            raise ValueError("P4_VOICE_ID_INVALID")
        cached = self._registration_plan
        if (type(revision) is SubtitleRevision and cached is not None
                and cached[0] is revision and cached[1] == selected):
            planned = cached[2].get(cue.tts_key)
        else:
            plan = plan_voiceover(revision, voice_id=selected)
            if type(revision) is SubtitleRevision:
                units = {unit.tts_key: unit for unit in plan.new_cues}
                self._registration_plan = (revision, selected, units)
                planned = units.get(cue.tts_key)
            else:
                planned = next((unit for unit in plan.new_cues if unit.tts_key == cue.tts_key), None)
        if cue != planned or receipt.tts_key != cue.tts_key:
            raise ValueError("P4_VOICE_REVISION_CUE_MISMATCH")
        if self.store.read(cue) != receipt:
            raise ValueError("P4_VOICE_UNVERIFIED_RECEIPT")
        key = (revision.media_key, revision.source_sha256, selected, cue.number)
        with self._lock:
            previous = self._entries.get(key)
            if previous is not None:
                prior_rev, prior_cue, prior_receipt = previous
                if revision.version < prior_rev.version:
                    return  # Older cumulative revision cannot replace the latest.
                if revision.version == prior_rev.version:
                    if cue != prior_cue or receipt != prior_receipt:
                        raise ValueError("P4_VOICE_REVISION_COLLISION")
                    return
            if previous is None and len(self._entries) >= _MAX_ENTRIES:
                # Evict memory metadata only, never committed WAV files.
                victim = next((k for k in self._entries
                               if k[:2] != self._preferred), None)
                if victim is None:
                    victim = next((k for k in self._entries if k[2] != selected), None)
                if victim is None:
                    raise ValueError("P4_VOICE_CATALOG_FULL_CURRENT_FILM")
                del self._entries[victim]
            self._entries[key] = (revision, cue, receipt)

    def manifest(self, feed: SessionRevisionFeed, *, signer,
                 after_cue: int = 0, at_ms: int | None = None,
                 voice_id: str | None = None) -> bytes:
        selected = self.voice_id if voice_id is None else voice_id
        if selected not in self.voice_ids:
            raise ValueError("P4_VOICE_ID_INVALID")
        if not isinstance(feed, SessionRevisionFeed) or not callable(signer) \
                or type(after_cue) is not int or not 0 <= after_cue <= 100_000 \
                or (at_ms is not None and (type(at_ms) is not int
                    or not 0 <= at_ms <= 999_999_999_999)):
            raise ValueError("P4_VOICE_MANIFEST_REQUEST_INVALID")
        with self._lock:
            worker_key = self._aliases.get(
                (feed.media_key, feed.source_sha256), feed.media_key)
            rows = sorted(
                (number, entry)
                for (media, source, voice, number), entry in self._entries.items()
                if media == worker_key and source == feed.source_sha256
                and voice == selected and number > after_cue
                and (at_ms is None or entry[1].end_ms > at_ms)
            )
            page = rows[:_PAGE]
        # Signed per-cue envelopes use exactly the EXISTING paired secret.
        entries = tuple((rev, receipt) for _number, (rev, _cue, receipt) in page)
        offers = [vars(offer) for offer in signer(feed, entries, selected)] if entries else []
        document = {
            "schema": "TTV-P4-VOICEOVER-MANIFEST-V1",
            "session_id": feed.session_id,
            "media_key": feed.media_key,
            "source_sha256": feed.source_sha256,
            "after_cue": after_cue,
            "more": len(rows) > len(page),
            "offers": offers,
        }
        return json.dumps(document, sort_keys=True,
                          separators=(",", ":")).encode("ascii")

    def audio_bytes(self, feed: SessionRevisionFeed,
                    tts_key: str) -> tuple[bytes, str] | None:
        """Return WAV and digest only for an exact registered media/source/key.

        The file is verified again on EVERY read; no arbitrary filename from
        the LAN request is used as a filesystem path.
        """
        if not isinstance(feed, SessionRevisionFeed) or not isinstance(tts_key, str) \
                or not _KEY.fullmatch(tts_key):
            return None
        with self._lock:
            worker_key = self._aliases.get(
                (feed.media_key, feed.source_sha256), feed.media_key)
            selected = next(
                (entry for (media, source, _voice, _n), entry in self._entries.items()
                 if media == worker_key and source == feed.source_sha256
                 and entry[1].tts_key == tts_key),
                None
            )
        if selected is None:
            return None
        _rev, cue, receipt = selected
        verified = self.store.read_verified(cue)
        if verified is None or verified[0] != receipt:
            raise ValueError("P4_VOICE_WAV_NO_LONGER_VERIFIED")
        # Serve the very bytes whose format and SHA were just verified.
        return verified[1], receipt.wav_sha256
