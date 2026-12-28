"""Exact signed-TV EN→P2 checkpoint→existing P4 rolling revision bridge.

This extends the verified-final registry; no second translator, event queue,
network listener, provider call or persisted private subtitle payload.
"""
from __future__ import annotations

from dataclasses import dataclass, field, replace
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Callable

_POC = Path(__file__).resolve().parent.parent
for _sibling in ("p2-aisub", "p3-vietsub-trigger"):
    _path = str((_POC / _sibling).resolve())
    if _path not in sys.path:
        sys.path.insert(0, _path)

from assumed_source_handoff import AssumedEnglishSubtitle
from cached_en_direct_handoff import CachedEnReceipt, prepare_local_translation_source
from cue_pipeline import parse_cues
from lan_revision_feed import SessionRevisionFeed
from paired_activation import AuthenticatedProgressiveSource
from progressive_handoff import ProgressiveSubtitleSession, SubtitleRevision
from automatic_lean120_worker import AutomaticLean120Worker
from owner_selected_file_resolver import CurrentPlaying, _fingerprint, history_key, history_scope
from matcher import Media
from p3_p4_media_key import p4_key_from_verified_current
from p3_p4_ready_registry import P3OwnerReadyRegistry, P3ReadyRejected
from dual_subtitle_catalog import DualSubtitleCatalog
from verified_vietsub_ready import VerifiedVietsubReady


@dataclass
class _RollingReceipt:
    media: Media
    tv_session: str
    fingerprint: str
    media_key: str
    source_file: Path
    source_root: Path
    source_sha256: str
    source_cues: int
    worker_media_key: str
    latest: SubtitleRevision | None
    feeds: list[SessionRevisionFeed] = field(default_factory=list)


class R2OwnerProgressiveRegistry(P3OwnerReadyRegistry):
    def __init__(self, *, read_verified_current_playback: Callable,
                 on_status: Callable[[str], None] | None = None,
                 voiceover_lane: object | None = None,
                 voiceover_consumer: object | None = None,
                 read_verified_torrserver_file: Callable | None = None):
        super().__init__(
            read_verified_current_playback=read_verified_current_playback)
        if on_status is not None and not callable(on_status):
            raise P3ReadyRejected("P4_ROLLING_STATUS_SINK_INVALID")
        self._rolling: dict[str, _RollingReceipt] = {}
        self._flow: object | None = None
        self._on_status = on_status
        if voiceover_lane is not None and not callable(
                getattr(voiceover_lane, "bind_verified_media", None)):
            raise P3ReadyRejected("P4_VOICE_MEDIA_BINDER_INVALID")
        self._voiceover_lane = voiceover_lane
        self._voiceover_consumer = voiceover_consumer
        if read_verified_torrserver_file is not None and not callable(read_verified_torrserver_file):
            raise P3ReadyRejected("P4_EMBEDDED_READER_INVALID")
        self._embedded_selected = read_verified_torrserver_file

    def _status(self, code: str) -> None:
        """Only source-owned enum; status reporting cannot affect delivery."""
        if self._on_status is not None:
            try:
                self._on_status(code)
            except Exception:
                pass

    def invalidate_media(self, media_key: str) -> None:
        with self._lock:
            self._ready.pop(media_key, None)
            self._rolling.pop(media_key, None)
        if self._voiceover_lane is not None:
            self._voiceover_lane.invalidate_media(media_key)

    def bind_existing_flow(self, flow: object) -> None:
        """Bind the ONE already-running P2 worker for read-only checkpoint reuse.

        P4 activation may be served on a different HTTPS thread while P2 is
        doing a paid window. Never call worker.run() from this path.
        """
        if (not isinstance(getattr(flow, "worker", None), AutomaticLean120Worker)
                or not isinstance(getattr(flow, "cache_root", None), Path)):
            raise P3ReadyRejected("P4_ROLLING_EXISTING_P2_REQUIRED")
        with self._lock:
            if self._flow is not None and self._flow is not flow:
                raise P3ReadyRejected("P4_ROLLING_FLOW_CHANGED")
            self._flow = flow

    def resolve_ai_default(self, media_key: str) -> VerifiedVietsubReady | None:
        """V1 is AI only; never return a stale completed VI source."""
        # Explicit Embedded request must never fall through to a cached
        # external ready receipt when its own index has not arrived.
        mode = getattr(self._read(), "source_mode", "auto")
        if mode == "embedded":
            return None
        with self._lock:
            flow = self._flow
            receipt = self._ready.get(media_key)
        if getattr(flow, "dual_mode", False) is True and receipt is not None:
            if receipt.origin == "vi":
                # Downloaded Vietnamese remains manual V2 only.
                return None
            from brain_english_inbox import (
                BrainEnglishUnavailable, acquire_brain_english,
            )
            if getattr(getattr(flow, "source_acquirer", None), "native_v13", False) is True:
                active = DualSubtitleCatalog(flow.cache_root, native=True).read(
                    receipt.media, receipt.fingerprint, "f3_en" if mode == "f3" else "ai_en")
                if active is None or (active.sha256, active.cues, active.language) != (receipt.source_sha256, receipt.total_cues, receipt.origin):
                    return None  # Never publish an old ready pointer.
            if getattr(flow, "source_acquirer", None) is acquire_brain_english:
                # Completed P2 artifacts must obey the SAME verified staged
                # Brain source as the rolling checkpoint path. No old EN
                # cache may win through the distinct ready-vietsub factory.
                try:
                    staged = acquire_brain_english(receipt.media, flow.cache_root)
                except BrainEnglishUnavailable:
                    raise P3ReadyRejected("P4_BRAIN_EN_NOT_READY") from None
                if (receipt.source_sha256 != staged.sha256
                        or receipt.total_cues != staged.cues):
                    raise P3ReadyRejected("P4_BRAIN_EN_CACHE_CONFLICT")
        return self.resolve(media_key)

    def resolve_variant(self, media_key: str, variant: str) -> VerifiedVietsubReady | None:
        """Explicitly selected VI option; never auto-replace the AI P4 feed.

        This is invoked only after V2's variant-specific device HMAC. A
        cached Vietnamese candidate stays labelled unverified for sync, but
        its bytes and exact media ownership are independently verified.
        """
        if variant != "downloaded_vi":
            raise P3ReadyRejected("P4_VARIANT_NOT_SUPPORTED")
        with self._lock:
            flow = self._flow
        if flow is None:
            raise P3ReadyRejected("P4_VARIANT_FLOW_UNBOUND")
        try:
            current = self._read()
        except Exception:
            raise P3ReadyRejected("P4_VARIANT_CURRENT_TV_MISSING") from None
        if not isinstance(current, CurrentPlaying):
            raise P3ReadyRejected("P4_VARIANT_CURRENT_TV_MISSING")
        media = Media(current.server_id, current.torrent_hash,
                      current.file_index, current.video_name)
        fingerprint = _fingerprint(media.server_profile_id,
                                   media.torrent_hash, media.file_index)
        self._current(media, current.tv_session_id, fingerprint)
        if p4_key_from_verified_current(media, current) != media_key:
            raise P3ReadyRejected("P4_VARIANT_MEDIA_KEY_CHANGED")
        receipt = DualSubtitleCatalog(self._root(flow.cache_root)).read(
            media, fingerprint, "downloaded_vi")
        if receipt is None:
            return None
        payload = self._file(self._root(flow.cache_root), receipt.file,
                             sha=receipt.sha256, cues=receipt.cues)
        latest = self._current(media, current.tv_session_id, fingerprint)
        if p4_key_from_verified_current(media, latest) != media_key:
            raise P3ReadyRejected("P4_VARIANT_MEDIA_KEY_CHANGED")
        return VerifiedVietsubReady.from_verified_bytes(
            media_key=media_key, source_language="vi",
            source_bytes=payload, vietsub_bytes=payload)

    @classmethod
    def _recover_handoff(cls, flow: object, fingerprint: str,
                         media: Media | None = None, *, source_mode: str = "auto"
                         ) -> AssumedEnglishSubtitle | None:
        """Trust only the existing private source receipt and its EN bytes."""
        root = cls._root(getattr(flow, "cache_root", None))
        staged = None
        native = getattr(getattr(flow, "source_acquirer", None), "native_v13", False) is True
        # P4 must not bypass the temporary Brain source gate by resurrecting
        # a prior dual/legacy AI cache before the new film's staged SRT exists.
        if media is not None:
            from brain_english_inbox import (
                BrainEnglishUnavailable, acquire_brain_english,
            )
            if getattr(flow, "source_acquirer", None) is acquire_brain_english:
                try:
                    staged = acquire_brain_english(media, root)
                except BrainEnglishUnavailable:
                    raise P3ReadyRejected("P4_BRAIN_EN_NOT_READY") from None
        if media is not None:
            dual = DualSubtitleCatalog(root, native=native).read(
                media, fingerprint, "f3_en" if source_mode == "f3" else "ai_en")
            if dual is not None and staged is not None and (
                    dual.sha256 != staged.sha256 or dual.cues != staged.cues):
                raise P3ReadyRejected("P4_BRAIN_EN_CACHE_CONFLICT")
            if dual is not None:
                handoff = prepare_local_translation_source(
                    CachedEnReceipt(dual.file, dual.sha256, dual.cues, language=dual.language,
                                    history_scope=history_scope(root, fingerprint)),
                    private_root=root)
                cls._cached_en(flow, fingerprint, handoff, media, source_mode=source_mode)
                return handoff
        if native:
            return None  # No legacy index fallback in the native candidate.
        index = root / (".auto-source-" + history_key(root, fingerprint) + ".json")
        if not index.is_file():
            return None  # A first P2 checkpoint has not been prepared yet.
        try:
            if index.is_symlink() or index.stat().st_size > 512:
                raise P3ReadyRejected("P4_ROLLING_SOURCE_INDEX_INVALID")
            row = json.loads(index.read_text(encoding="utf-8"))
            if (not isinstance(row, dict)
                    or set(row) != {"schema", "file", "language", "sha256", "cues"}
                    or row["schema"] != "TTV-LOCAL-AUTO-SOURCE-V1"
                    or row["language"] not in ("en", "vi")
                    or not isinstance(row["file"], str)
                    or re.fullmatch(r"[0-9a-f]{64}\.srt", row["file"]) is None
                    or not isinstance(row["sha256"], str)
                    or re.fullmatch(r"[0-9a-f]{64}", row["sha256"]) is None
                    or type(row["cues"]) is not int or row["cues"] < 1):
                raise P3ReadyRejected("P4_ROLLING_SOURCE_RECEIPT_INVALID")
            # The same durable source index also describes an already-ready
            # Vietnamese SRT. It is not an EN translation checkpoint: leave
            # it to the verified-VI factory instead of rejecting activation.
            if row["language"] == "vi":
                return None
            if staged is not None and (
                    row["sha256"] != staged.sha256
                    or row["cues"] != staged.cues):
                raise P3ReadyRejected("P4_BRAIN_EN_CACHE_CONFLICT")
            handoff = prepare_local_translation_source(
                CachedEnReceipt(root / row["file"], row["sha256"], row["cues"],
                                 history_scope=history_scope(root, fingerprint)),
                private_root=root)
            cls._cached_en(flow, fingerprint, handoff)
            return handoff
        except P3ReadyRejected:
            raise
        except Exception:
            raise P3ReadyRejected("P4_ROLLING_SOURCE_NOT_VERIFIED") from None

    @staticmethod
    def _committed_revision(worker: AutomaticLean120Worker,
                            handoff: AssumedEnglishSubtitle
                            ) -> SubtitleRevision | None:
        """Reconstruct contiguous, hash-verified P2 checkpoints, never run P2.

        A currently in-flight paid window is intentionally ignored: the prior
        committed cumulative prefix can be delivered without waiting for it.
        """
        state = worker.state_root
        if state.is_symlink() or not state.is_dir():
            return None
        job = worker.job_fingerprint(handoff)
        folder = state / job
        if folder.is_symlink() or not folder.is_dir():
            return None
        if any(folder.glob("batch-*.abandoned.json")):
            raise P3ReadyRejected("P4_ROLLING_ABANDONED_JOB_HOLD")
        # Before the first commit, P4 is simply pending. A legitimate AGY
        # in-flight call has not yet recorded whether this is a 50-first or
        # a legacy 120-first job; only the worker may resolve/reconcile that
        # ambiguity before another provider invocation.
        if not (folder / "batch-0001.json").exists():
            return None
        session = worker.progressive_session(handoff)
        latest = None
        try:
            for window in session.windows:
                checkpoint = folder / f"batch-{window.number:04d}.json"
                if not checkpoint.exists():
                    break
                if (checkpoint.is_symlink() or not checkpoint.is_file()
                        or not 0 < checkpoint.stat().st_size <= 256 * 1024):
                    raise P3ReadyRejected("P4_ROLLING_CHECKPOINT_INVALID")
                row = json.loads(checkpoint.read_bytes())
                if (not isinstance(row, dict)
                        or set(row) != {"schema", "job", "version",
                                            "translations", "payload_sha256"}
                        or row["schema"] != "TTV-P2-LEAN120-CHECKPOINT-V1"
                        or row["job"] != job
                        or type(row["version"]) is not int
                        or row["version"] != window.number
                        or not isinstance(row["translations"], list)
                        or len(row["translations"]) != len(window.ids)):
                    raise P3ReadyRejected("P4_ROLLING_CHECKPOINT_INVALID")
                translations = {}
                for item, expected in zip(row["translations"], window.ids):
                    if (not isinstance(item, dict) or set(item) != {"id", "vi"}
                            or type(item["id"]) is not int or item["id"] != expected
                            or not isinstance(item["vi"], str)):
                        raise P3ReadyRejected("P4_ROLLING_CHECKPOINT_INVALID")
                    translations[expected] = item["vi"]
                latest = session.commit(
                    window, translations, expected_version=window.number - 1,
                    source_sha256=handoff.source_sha256,
                    media_key=handoff.media_key)
                if latest.sha256 != row["payload_sha256"]:
                    raise P3ReadyRejected("P4_ROLLING_CHECKPOINT_HASH_CHANGED")
            # Fail closed on a gap: do not conceal an inconsistent P2 job.
            if latest is not None and any(
                    path.name > f"batch-{latest.version:04d}.json"
                    for path in folder.glob("batch-*.json")):
                raise P3ReadyRejected("P4_ROLLING_CHECKPOINT_GAP")
            return latest
        except P3ReadyRejected:
            raise
        except Exception:
            raise P3ReadyRejected("P4_ROLLING_CHECKPOINT_NOT_VERIFIED") from None

    def _restore_current_checkpoint(self, media_key: str, *, restore_voice: bool = False) -> str | None:
        with self._lock:
            flow = self._flow
        if flow is None:
            self._status("FLOW_UNBOUND")
            return "FLOW_UNBOUND"
        # Even a live registry can lag after a failed P4 callback. Reconcile
        # the newest durable batch on EVERY new authenticated activation.
        try:
            current = self._read()
        except Exception:
            raise P3ReadyRejected("P4_ROLLING_CURRENT_TV_UNAVAILABLE") from None
        if not isinstance(current, CurrentPlaying):
            raise P3ReadyRejected("P4_ROLLING_CURRENT_TV_UNAVAILABLE")
        media = Media(current.server_id, current.torrent_hash,
                      current.file_index, current.video_name)
        if p4_key_from_verified_current(media, current) != media_key:
            self._status("MEDIA_KEY_MISMATCH")
            return "MEDIA_KEY_MISMATCH"
        with self._lock:
            prior = self._rolling.get(media_key)
            if prior is not None and prior.tv_session != current.tv_session_id:
                # A→B→A with the same native media key starts a NEW TV
                # subscription. Discard only the stale in-memory feed;
                # source checkpoints/final SRT belong to A and stay intact.
                del self._rolling[media_key]
        fingerprint = _fingerprint(current.server_id, current.torrent_hash,
                                   current.file_index)
        self._current(media, current.tv_session_id, fingerprint)
        if current.source_mode == "embedded":
            with self._lock:
                self._rolling.pop(media_key, None)
            return "EMBEDDED_SELECTED"
        handoff = self._recover_handoff(flow, fingerprint, media, source_mode=current.source_mode)
        if handoff is not None and self._voiceover_lane is not None:
            # Current signed TV + cached English receipt have already passed
            # their R2 checks. The worker cache key differs from P4 media key;
            # persist this mapping in the one Owner before voice GET.
            try:
                self._voiceover_lane.bind_verified_media(
                    worker_media_key=handoff.media_key,
                    tv_media_key=media_key,
                    source_sha256=handoff.source_sha256)
            except Exception:
                self._status("VOICEOVER_MEDIA_BIND_FAILED")
        if getattr(getattr(flow, "source_acquirer", None), "native_v13", False) is True:
            with self._lock:
                prior = self._rolling.get(media_key)
                if prior is not None and (handoff is None or prior.source_sha256 != handoff.source_sha256
                                          or prior.worker_media_key != handoff.media_key):
                    del self._rolling[media_key]  # Old feed invalid; no disk changes.
        if handoff is None:
            # May be a VI source or an early request before EN cache exists.
            # The original completed-VI factory is still allowed to resolve.
            self._status("EN_INDEX_NOT_READY")
            return "EN_INDEX_NOT_READY"
        revision = self._committed_revision(flow.worker, handoff)
        if revision is None:
            self._status("P2_CHECKPOINT_PENDING")
            # The TV may activate BEFORE the first paid window has committed.
            # Establish an empty authenticated feed now (GET returns 204),
            # then the original worker callback fills it with 120 cues.
            root, file, _ = self._cached_en(flow, fingerprint, handoff, media, source_mode=current.source_mode)
            self._current(media, current.tv_session_id, fingerprint)
            with self._lock:
                if media_key not in self._rolling:
                    if len(self._rolling) >= 16:
                        # Only old in-memory delivery state is evicted.
                        # The current verified media and all disk checkpoints stay.
                        del self._rolling[next(iter(self._rolling))]
                    self._rolling[media_key] = _RollingReceipt(
                        media, current.tv_session_id, fingerprint, media_key,
                        file, root, handoff.source_sha256, handoff.cue_count,
                        handoff.media_key, None)
            return "P2_CHECKPOINT_PENDING"
        try:
            self.publish_worker_revision(
                media=media, source_fingerprint=fingerprint,
                tv_session_id=current.tv_session_id, flow=flow,
                handoff=handoff, revision=revision)
            self._status("P2_CHECKPOINT_READY")
        except P3ReadyRejected as exc:
            # A live producer may have published a newer batch concurrently.
            if exc.args != ("P4_ROLLING_OLDER_REVISION",):
                raise
        # Activation reoffers durable VI, not every polling GET.
        if restore_voice and self._voiceover_consumer is not None:
            try:
                prefer = getattr(self._voiceover_consumer, "prioritize", None)
                if callable(prefer):
                    prefer(revision.media_key, revision.source_sha256)
                self._voiceover_consumer.offer(revision)
            except Exception:
                self._status("VOICEOVER_CACHE_RESTORE_FAILED")

    @classmethod
    def _cached_en(cls, flow: object, fingerprint: str,
                   handoff: AssumedEnglishSubtitle,
                   media: Media | None = None, *, source_mode: str = "auto") -> tuple[Path, Path, bytes]:
        root = cls._root(getattr(flow, "cache_root", None))
        native = getattr(getattr(flow, "source_acquirer", None), "native_v13", False) is True
        if media is not None:
            dual = DualSubtitleCatalog(root, native=native).read(
                media, fingerprint, "f3_en" if source_mode == "f3" else "ai_en")
            if dual is not None:
                raw = cls._file(root, dual.file,
                                sha=handoff.source_sha256, cues=handoff.cue_count)
                expected = prepare_local_translation_source(
                    CachedEnReceipt(dual.file, dual.sha256, dual.cues, language=dual.language,
                                    history_scope=history_scope(root, fingerprint)),
                    private_root=root)
                if (dual.sha256 != handoff.source_sha256
                        or dual.language != handoff.source_language
                        or dual.cues != handoff.cue_count
                        or expected.media_key != handoff.media_key
                        or expected.source_bytes != handoff.source_bytes):
                    raise P3ReadyRejected("P4_ROLLING_P2_SOURCE_MISMATCH")
                return root, dual.file, raw
        if native:
            raise P3ReadyRejected("P4_NATIVE_EN_NOT_VERIFIED")
        index = root / (".auto-source-" + history_key(root, fingerprint) + ".json")
        try:
            if index.is_symlink() or not index.is_file() or index.stat().st_size > 512:
                raise P3ReadyRejected("P4_ROLLING_SOURCE_INDEX_MISSING")
            row = json.loads(index.read_text(encoding="utf-8"))
            if (not isinstance(row, dict)
                    or set(row) != {"schema", "file", "language", "sha256", "cues"}
                    or row["schema"] != "TTV-LOCAL-AUTO-SOURCE-V1"
                    or row["language"] != "en"
                    or not isinstance(row["file"], str)
                    or re.fullmatch(r"[0-9a-f]{64}\.srt", row["file"]) is None
                    or row["sha256"] != handoff.source_sha256
                    or row["cues"] != handoff.cue_count):
                raise P3ReadyRejected("P4_ROLLING_SOURCE_RECEIPT_INVALID")
            file = root / row["file"]
            raw = cls._file(
                root, file, sha=handoff.source_sha256,
                cues=handoff.cue_count)
            expected = prepare_local_translation_source(
                CachedEnReceipt(file, handoff.source_sha256, handoff.cue_count,
                                 history_scope=history_scope(root, fingerprint)),
                private_root=root)
            if (expected.media_key != handoff.media_key
                    or expected.source_bytes != handoff.source_bytes
                    or raw != handoff.source_bytes):
                raise P3ReadyRejected("P4_ROLLING_P2_SOURCE_MISMATCH")
            return root, file, raw
        except P3ReadyRejected:
            raise
        except Exception:
            raise P3ReadyRejected("P4_ROLLING_SOURCE_NOT_VERIFIED") from None

    @staticmethod
    def _verified_revision(handoff: AssumedEnglishSubtitle,
                           revision: SubtitleRevision, media_key: str
                           ) -> SubtitleRevision:
        if (not isinstance(revision, SubtitleRevision)
                or revision.media_key != handoff.media_key
                or revision.source_sha256 != handoff.source_sha256
                or revision.fmt != handoff.fmt
                or revision.total_count != handoff.cue_count
                or type(revision.version) is not int or revision.version < 1
                or type(revision.translated_count) is not int
                or not 1 <= revision.translated_count <= handoff.cue_count
                or not isinstance(revision.payload, bytes)
                or hashlib.sha256(revision.payload).hexdigest() != revision.sha256):
            raise P3ReadyRejected("P4_ROLLING_REVISION_IDENTITY_INVALID")
        try:
            source = parse_cues(handoff.source_bytes, handoff.fmt)
            output = parse_cues(revision.payload, revision.fmt)
        except (ValueError, UnicodeError):
            raise P3ReadyRejected("P4_ROLLING_REVISION_PARSE_INVALID") from None
        if (not output or len(output) != revision.translated_count
                or output[-1].end_ms != revision.last_end_ms
                or any((a.number, a.start_ms, a.end_ms,
                         a.identifier, a.settings) !=
                        (b.number, b.start_ms, b.end_ms,
                         b.identifier, b.settings)
                       for a, b in zip(source, output))):
            raise P3ReadyRejected("P4_ROLLING_REVISION_TIMELINE_MISMATCH")
        return replace(revision, media_key=media_key)

    def publish_worker_revision(self, *, media: Media, source_fingerprint: str,
                                tv_session_id: str, flow: object,
                                handoff: AssumedEnglishSubtitle,
                                revision: SubtitleRevision) -> None:
        if not isinstance(media, Media) or not isinstance(handoff, AssumedEnglishSubtitle):
            raise P3ReadyRejected("P4_ROLLING_VERIFIED_MEDIA_REQUIRED")
        current = self._current(media, tv_session_id, source_fingerprint)
        if current.source_mode == "embedded":
            raise P3ReadyRejected("P4_ROLLING_SOURCE_MODE_CHANGED")
        key = p4_key_from_verified_current(media, current)
        root, file, _ = self._cached_en(flow, source_fingerprint, handoff, media,
                                        source_mode=current.source_mode)
        mapped = self._verified_revision(handoff, revision, key)
        # Do not register an old film after a long P2 provider call or I/O.
        latest = self._current(media, tv_session_id, source_fingerprint)
        if latest.source_mode != current.source_mode or p4_key_from_verified_current(media, latest) != key:
            raise P3ReadyRejected("P4_ROLLING_NATIVE_MEDIA_KEY_CHANGED")
        with self._lock:
            receipt = self._rolling.get(key)
            if (receipt is None or receipt.tv_session != tv_session_id):
                if receipt is None and len(self._rolling) >= 16:
                    # Same bound for G1 with or without optional narration.
                    del self._rolling[next(iter(self._rolling))]
                receipt = _RollingReceipt(
                    media, tv_session_id, source_fingerprint, key,
                    file, root, handoff.source_sha256, handoff.cue_count,
                    handoff.media_key, mapped)
                self._rolling[key] = receipt
            else:
                if (receipt.fingerprint != source_fingerprint
                        or receipt.source_sha256 != handoff.source_sha256
                        or receipt.worker_media_key != handoff.media_key):
                    raise P3ReadyRejected("P4_ROLLING_SOURCE_CHANGED")
                if receipt.latest is not None and mapped.version < receipt.latest.version:
                    raise P3ReadyRejected("P4_ROLLING_OLDER_REVISION")
                if (receipt.latest is not None and
                        mapped.version == receipt.latest.version
                        and mapped.sha256 != receipt.latest.sha256):
                    raise P3ReadyRejected("P4_ROLLING_REVISION_COLLISION")
                receipt.latest = mapped
            live_feeds: list[SessionRevisionFeed] = []
            for feed in receipt.feeds:
                try:
                    feed.publish(mapped)
                    live_feeds.append(feed)
                except ValueError:
                    # A stale/invalid per-TV feed does not poison the P2 job.
                    pass
            receipt.feeds = live_feeds
        # Voice registration is optional and must not invalidate a P4 commit.
        if self._voiceover_lane is not None:
            try:
                self._voiceover_lane.bind_verified_media(
                    worker_media_key=handoff.media_key, tv_media_key=key,
                    source_sha256=handoff.source_sha256)
            except Exception:
                self._status("VOICEOVER_MEDIA_BIND_FAILED")

    def _resolve_embedded(self, media_key: str) -> AuthenticatedProgressiveSource | None:
        """Read committed embedded VI through the existing authenticated feed.

        No worker invocation, cache extraction, new queue or persisted P4
        state. The source identity is stable across growing ordinal coverage.
        This seam is only used by a composition supplying the verified reader.
        """
        from owner_embedded_smart_seek import aggregate_segments, clean_embedded_display
        from owner_selected_file_resolver import TorrServerSelectedFile
        from agy_v13_native_producer import retained_native_no_source
        with self._lock:
            flow = self._flow
        if (self._embedded_selected is None or flow is None
                or getattr(getattr(flow, "source_acquirer", None), "native_v13", False) is not True):
            return None
        current = self._read()
        if not isinstance(current, CurrentPlaying):
            raise P3ReadyRejected("P4_EMBEDDED_CURRENT_TV_MISSING")
        media = Media(current.server_id, current.torrent_hash.lower(),
                      current.file_index, current.video_name)
        fingerprint = _fingerprint(current.server_id, current.torrent_hash,
                                   current.file_index)
        session = current.tv_session_id
        self._current(media, session, fingerprint)
        if p4_key_from_verified_current(media, current) != media_key:
            return None
        catalog = DualSubtitleCatalog(flow.cache_root, native=True)
        manual = current.source_mode == "embedded"
        flow3 = current.source_mode == "f3"
        if flow3:
            if catalog.read(media, fingerprint, "f3_en") is not None:
                return None  # A complete F3 source was already chosen.
        elif not manual and (catalog.read(media, fingerprint, "ai_en") is not None
                or not retained_native_no_source(flow.cache_root, media)):
            return None

        def verify_mode():
            live = self._current(media, session, fingerprint)
            if (live.source_mode != current.source_mode
                    or p4_key_from_verified_current(media, live) != media_key):
                raise P3ReadyRejected("P4_EMBEDDED_SOURCE_MODE_CHANGED")
            return live

        def read_capture():
            live = verify_mode()
            if p4_key_from_verified_current(media, live) != media_key:
                raise P3ReadyRejected("P4_EMBEDDED_MEDIA_KEY_CHANGED")
            record = self._embedded_selected(media.server_profile_id,
                         media.torrent_hash, media.file_index)
            if not isinstance(record, TorrServerSelectedFile):
                raise P3ReadyRejected("P4_EMBEDDED_SELECTED_FILE_MISSING")
            if flow3:
                if catalog.read(media, fingerprint, "f3_en") is not None:
                    raise P3ReadyRejected("P4_EMBEDDED_SOURCE_CHANGED")
                if not record.path.lower().endswith(".mkv"):
                    return record, None
            elif not manual and catalog.read(media, fingerprint, "ai_en") is not None:
                raise P3ReadyRejected("P4_EMBEDDED_SOURCE_CHANGED")
            return record, catalog.read_embedded(media, fingerprint, record,
                                                 manual_embedded=manual, flow3=flow3)

        selected, saved = read_capture()
        if saved is None:
            return None

        def identity(capture):
            idx = capture.index
            # Separate the cleaned presentation/voice identity from raw
            # legacy audio and feed receipts; no LEAN120 identity changes.
            doc = json.dumps({"schema": ("TTV-P4-EMBEDDED-INDEX-SDH-CLEAN-V3"
                                         if idx.source_language == "en" else
                                         "TTV-P4-EMBEDDED-INDEX-V1"),
                              "fingerprint": idx.source_fingerprint,
                              "size": idx.file_size, "track": idx.track,
                              "index": idx.sha256}, sort_keys=True,
                             separators=(",", ":")).encode("ascii")
            return hashlib.sha256(doc).hexdigest()

        source_sha = identity(saved)
        bound = None
        latest = None
        voice_revision = None
        voice_requested = False
        requested_voice = None
        requested_at = None
        offered_version = None
        from threading import Lock
        refresh_lock = Lock()

        def refresh():
            nonlocal latest, voice_revision
            with refresh_lock:
                record, snapshot = read_capture()
                if (snapshot is None or identity(snapshot) != source_sha
                        or (record.id, record.path, record.length) !=
                           (selected.id, selected.path, selected.length)):
                    raise P3ReadyRejected("P4_EMBEDDED_SOURCE_CHANGED")
                aggregate = clean_embedded_display(snapshot,
                    aggregate_segments(flow.cache_root, snapshot, flow.worker))
                live = verify_mode()
                if p4_key_from_verified_current(media, live) != media_key:
                    raise P3ReadyRejected("P4_EMBEDDED_MEDIA_KEY_CHANGED")
                if aggregate is None:
                    if latest is not None:
                        raise P3ReadyRejected("P4_EMBEDDED_CHECKPOINT_LOST")
                    return
                if latest == aggregate:
                    # Identity and live source were revalidated above.
                    return
                if (latest is not None and latest.ordinals == aggregate.ordinals
                        and latest.payload == aggregate.payload
                        and latest.voice_runs == aggregate.voice_runs):
                    # A clear-only PGS checkpoint advances private coverage,
                    # not the signed subtitle version or its stable payload.
                    latest = aggregate
                    return
                if latest is not None:
                    # Existing committed ordinal/text pairs may never vanish
                    # or change. Insertion before/between/after is allowed.
                    old = dict(zip(latest.ordinals, parse_cues(latest.payload, "srt")))
                    new = dict(zip(aggregate.ordinals, parse_cues(aggregate.payload, "srt")))
                    if any(o not in new or (c.start_ms,c.end_ms,c.text) !=
                           (new[o].start_ms,new[o].end_ms,new[o].text)
                           for o,c in old.items()):
                        raise P3ReadyRejected("P4_EMBEDDED_REVISION_NOT_MONOTONIC")
                cues = parse_cues(aggregate.payload, "srt")
                count = len(aggregate.ordinals)
                mapped = SubtitleRevision(count, source_sha, media_key, "srt",
                    count, aggregate.indexed_count, cues[-1].end_ms,
                    aggregate.sha256, aggregate.payload, coverage="embedded_index",
                    embedded_ordinals=aggregate.ordinals,
                    embedded_voice_runs=aggregate.voice_runs)
                bound.publish(mapped)
                latest = aggregate
                voice_revision = mapped

        def subscribe(feed):
            nonlocal bound
            if (not isinstance(feed, SessionRevisionFeed) or bound is not None
                    or feed.media_key != media_key or feed.source_sha256 != source_sha):
                raise P3ReadyRejected("P4_EMBEDDED_FEED_INVALID")
            bound = feed
            refresh()

        def validate_voice(*, voice_id: str | None = None, at_ms: int | None = None):
            nonlocal voice_requested, requested_voice, requested_at, offered_version
            if self._voiceover_lane is None or self._voiceover_consumer is None:
                raise P3ReadyRejected("P4_EMBEDDED_VOICE_NOT_BOUND")
            verify_mode()
            # Existing authenticated WAV reads only validate scope. Manifest
            # reads can reoffer newer committed VI, never invoke translation.
            if voice_requested and voice_id is None:
                return
            refresh()
            self._voiceover_lane.bind_verified_media(worker_media_key=media_key,
                tv_media_key=media_key, source_sha256=source_sha)
            changed = (not voice_requested or voice_id != requested_voice or
                (at_ms is not None and (requested_at is None or
                                       abs(at_ms - requested_at) >= 20_000)))
            if changed:
                self._voiceover_consumer.request_media(media_key, source_sha,
                    voice_id=voice_id, at_ms=at_ms)
                voice_requested = True
                requested_voice = voice_id
                # Anchor to the position actually sent to the worker.
                requested_at = at_ms
            revision = voice_revision
            if revision is not None and (changed or offered_version != revision.version):
                self._voiceover_consumer.offer(revision)
                offered_version = revision.version
            verify_mode()

        return AuthenticatedProgressiveSource(media_key, source_sha, subscribe,
                                              refresh, validate_voice)

    def resolve_progressive(self, media_key: str
                            ) -> AuthenticatedProgressiveSource | None:
        status = self._restore_current_checkpoint(media_key)
        if status == "EMBEDDED_SELECTED":
            return self._resolve_embedded(media_key)
        if status == "EN_INDEX_NOT_READY":
            embedded = self._resolve_embedded(media_key)
            if embedded is not None:
                return embedded
        with self._lock:
            receipt = self._rolling.get(media_key)
        if receipt is None or receipt.media_key != media_key:
            # A generic fallthrough must not overwrite the *actual* reason
            # (e.g. TV/Owner media-key mismatch) in the flight recorder.
            if status not in ("FLOW_UNBOUND", "MEDIA_KEY_MISMATCH",
                              "EN_INDEX_NOT_READY"):
                self._status("ROLLING_FEED_MISSING")
            return None
        current = self._current(receipt.media, receipt.tv_session, receipt.fingerprint)
        if p4_key_from_verified_current(receipt.media, current) != media_key:
            raise P3ReadyRejected("P4_ROLLING_NATIVE_MEDIA_KEY_CHANGED")
        self._file(receipt.source_root, receipt.source_file,
                   sha=receipt.source_sha256, cues=receipt.source_cues)
        source_mode = current.source_mode

        bound_feed = None
        selected_for_offset = None
        voice_requested = False
        requested_voice = None
        requested_at = None

        def subscribe(feed: SessionRevisionFeed) -> None:
            nonlocal bound_feed, selected_for_offset
            if (not isinstance(feed, SessionRevisionFeed)
                    or feed.media_key != media_key
                    or feed.source_sha256 != receipt.source_sha256):
                raise P3ReadyRejected("P4_ROLLING_FEED_IDENTITY_INVALID")
            current = self._current(receipt.media, receipt.tv_session, receipt.fingerprint)
            if current.source_mode != source_mode or p4_key_from_verified_current(receipt.media, current) != media_key:
                raise P3ReadyRejected("P4_ROLLING_NATIVE_MEDIA_KEY_CHANGED")
            with self._lock:
                live = self._rolling.get(media_key)
                if live is not receipt:
                    raise P3ReadyRejected("P4_ROLLING_SUBSCRIBER_CHANGED")
                if len(live.feeds) >= 8:
                    # A new authenticated subscription replaces the oldest
                    # in-memory subscription even when narration is disabled.
                    live.feeds.pop(0)
                if live.latest is not None:
                    feed.publish(live.latest)
                live.feeds.append(feed)
                bound_feed = feed
                selected_for_offset = current.selected_file

        def validate_current() -> None:
            # Verified WAVs are scoped by the original EN receipt. Each
            # request still checks live film, consent and subscription.
            current = self._current(receipt.media, receipt.tv_session, receipt.fingerprint)
            if current.source_mode != source_mode or p4_key_from_verified_current(receipt.media, current) != media_key:
                raise P3ReadyRejected("P4_ROLLING_NATIVE_MEDIA_KEY_CHANGED")
            with self._lock:
                live = self._rolling.get(media_key)
                if live is not receipt or bound_feed is None or bound_feed not in live.feeds:
                    raise P3ReadyRejected("P4_ROLLING_SUBSCRIBER_CHANGED")

        def validate_voice(*, voice_id: str | None = None, at_ms: int | None = None) -> None:
            nonlocal voice_requested, requested_voice, requested_at
            validate_current()
            # Only the authenticated audio/manifest GET invokes this callback.
            # The normal activation and subtitle poll never opt in to speech.
            changed = voice_id is not None and (voice_id != requested_voice or
                (at_ms is not None and (requested_at is None or
                                       abs(at_ms - requested_at) >= 20_000)))
            if (not voice_requested or changed) and self._voiceover_consumer is not None:
                request = getattr(self._voiceover_consumer, "request_media", None)
                if callable(request):
                    if voice_id is None:
                        request(receipt.worker_media_key, receipt.source_sha256)
                    else:
                        request(receipt.worker_media_key, receipt.source_sha256, voice_id=voice_id, at_ms=at_ms)
                    self._restore_current_checkpoint(media_key, restore_voice=True)
                voice_requested = True
                requested_voice = voice_id
                requested_at = at_ms
            validate_current()

        def refresh() -> None:
            # Evicted subscribers must not read stale revisions, regardless
            # of whether the optional voice lane is configured.
            validate_current()
            self._file(receipt.source_root, receipt.source_file,
                       sha=receipt.source_sha256, cues=receipt.source_cues)
            self._restore_current_checkpoint(media_key)
            with self._lock:
                if self._rolling.get(media_key) is not receipt:
                    raise P3ReadyRejected("P4_ROLLING_SOURCE_CHANGED")
            latest = self._current(receipt.media, receipt.tv_session,
                                   receipt.fingerprint)
            if p4_key_from_verified_current(receipt.media, latest) != media_key:
                raise P3ReadyRejected("P4_ROLLING_NATIVE_MEDIA_KEY_CHANGED")

        # Reuse the immutable existing source and its completed exact embedded
        # reference, if present. With no proof, present as before (zero delay).
        # This is computed once per activation, not within a running revision.
        def presentation_offset():
            # CurrentPlaying already contains the trusted selected-file record.
            # Never add another TorrServer network read to an activation.
            selected = selected_for_offset
            if selected is None:
                return 0
            from agy_v13_native_producer import retained_presentation_offset
            return retained_presentation_offset(receipt.source_root, receipt.media,
                source_sha=receipt.source_sha256, selected=selected)
        return AuthenticatedProgressiveSource(
            media_key=media_key, source_sha256=receipt.source_sha256,
            subscribe=subscribe, refresh=refresh, validate_voice=validate_voice,
            presentation_offset=presentation_offset)
