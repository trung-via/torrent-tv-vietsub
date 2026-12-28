"""One Owner Vietsub AI request -> staged Brain EN -> AGY P2 -> P4.

Temporary owner-selected English SRT inbox mode: do not search, call the
OpenSubtitles REST API or ask AGY to download at TV tap. Retain one existing
LEAN120 translator, cache and signed P4/G2 path, with no fallback on missing EN.
"""
from __future__ import annotations

from dataclasses import dataclass, field
import hashlib
import json
import os
from pathlib import Path
import re
from time import monotonic
from typing import Callable

from matcher import Media, parse_release, preferred_media_release
from local_en_direct import LocalMediaSelection, find_local_english
from opensubtitles import Asset, MAX_SUBTITLE_BYTES, OpenSubtitles, SubtitleApiError, write_private_cache, validate_timed_text
from owner_torrserver_subs import (
    OwnerTorrServerSubtitleReader, SidecarInventory, TorrServerSubsUnavailable,
)
from owner_torrserver_embedded_en import (
    OwnerTorrServerEmbeddedEnglishReader, EmbeddedEnglishUnavailable,
)
from owner_en_single_trial import _claim_one_post, _preflight_cache
from owner_vietsub_pipeline import (
    PipelineReceipt, _receipt, translate_existing_en,
)
from vi_en_fallback import discover_dual_candidates, select_vi_then_en
from dual_subtitle_catalog import DualSubtitleCatalog
from translator_gateway import valid_source_language

@dataclass(frozen=True)
class AutoPermissions:
    """Session-level owner settings, never a per-film keyboard prompt."""
    auto_download: bool = False
    auto_translate_en: bool = False


@dataclass(frozen=True)
class AutoResult:
    status: str  # VI_READY | VIETSUB_READY | REVIEW_REQUIRED
    cue_count: int = 0
    translated_cues: int = 0
    get_requests: int = 0
    download_posts: int = 0
    embedded_state: str | None = None
    embedded_reason: str | None = None
    # Per-invocation telemetry is not part of business-result identity.
    embedded_new_en: int = field(default=0, compare=False)
    embedded_new_vi: int = field(default=0, compare=False)
    embedded_capture_ms: int | None = field(default=None, compare=False)
    embedded_translate_ms: int | None = field(default=None, compare=False)


class AutomaticVietsubFlow:
    """Integrate with selected-media event in existing owner/OMP backend.

    No subtitle text, full paths or hashes leave this component as output.
    Real media and authenticated TV binding are STILL downstream D3/P4 gates.
    This P2-only local media ID is intentionally *not* a trusted TV key.
    """

    def __init__(self, *, client: OpenSubtitles | None = None, worker: object,
                 cache_root: Path, permissions: AutoPermissions,
                 emit: Callable[[str], object] | None = None,
                 model_preflight: Callable[[], None] | None = None,
                 dual_mode: bool = False,
                 source_acquirer: Callable[[Media, Path], Asset] | None = None):
        if ((client is None and not dual_mode)
                or (client is not None and not isinstance(client, OpenSubtitles))
                or not isinstance(cache_root, Path) or not cache_root.is_absolute()
                or not isinstance(permissions, AutoPermissions)
                or type(permissions.auto_download) is not bool
                or type(permissions.auto_translate_en) is not bool
                or type(dual_mode) is not bool
                or not callable(getattr(worker, "run", None))
                or (model_preflight is not None
                    and not callable(model_preflight))):
            raise ValueError("AUTO_VIETSUB_INVALID_CONFIGURATION")
        if source_acquirer is not None and not callable(source_acquirer):
            raise ValueError("AUTO_AGY_SOURCE_ACQUIRER_INVALID")
        self.client = client
        self.worker = worker
        self.cache_root = cache_root
        self.permissions = permissions
        self.emit = emit or (lambda _: None)
        self._model_preflight = model_preflight
        self._model_ready = False
        self._adaptive_capture = None  # one volatile, exact-index timing sample
        self.dual_mode = dual_mode
        self.source_acquirer = source_acquirer
        self.torrent_sidecars: OwnerTorrServerSubtitleReader | None = None
        self.torrent_embedded_en: OwnerTorrServerEmbeddedEnglishReader | None = None

    def set_torrent_sidecars(self, reader: OwnerTorrServerSubtitleReader) -> None:
        """Install one Owner-pinned localhost source, never from TV JSON."""
        if not isinstance(reader, OwnerTorrServerSubtitleReader):
            raise ValueError("AUTO_TORRENT_SIDECAR_READER_INVALID")
        self.torrent_sidecars = reader

    def set_torrent_embedded_en(self, reader: OwnerTorrServerEmbeddedEnglishReader) -> None:
        """Use only the Owner-pinned localhost profile after V3 identity checks."""
        if not isinstance(reader, OwnerTorrServerEmbeddedEnglishReader):
            raise ValueError("AUTO_TORRENT_EMBEDDED_READER_INVALID")
        self.torrent_embedded_en = reader

    def _ensure_en_model_ready(self) -> None:
        # Only a source that actually needs EN->VI invokes this no-content
        # owner-local CLI check. A missing signed-in provider must not
        # prevent automatic VI downloads or terminate the Windows agent.
        # Success is cached for the lifetime of the owner process; failures
        # remain fail-closed and never trigger an alternate model.
        if self._model_ready:
            return
        if self._model_preflight is not None:
            try:
                self._model_preflight()
            except ValueError as exc:
                # Strictly local account/CLI checks have not contacted AGY.
                # Preserve the P3 event for the bounded pre-provider retry;
                # never classify an arbitrary model error as retry-safe.
                from automatic_lean120_worker import RETRYABLE_PREFLIGHT_REASONS
                if (len(exc.args) == 1 and isinstance(exc.args[0], str)
                        and exc.args[0] in RETRYABLE_PREFLIGHT_REASONS):
                    from owner_session_bridge import PreProviderTransient
                    raise PreProviderTransient(
                        "AGY_OWNER_PREFLIGHT_UNAVAILABLE") from None
                raise
        self._model_ready = True
        self.emit("AUTO_TRANSLATION_PROVIDER_AVAILABLE=YES")

    def _cache_index(self, video_name: str, *,
                     source_fingerprint: str | None = None) -> Path:
        # P3's server+infohash+fileIndex distinguishes same-named files in
        # different torrents. A local unbound source keeps old behavior.
        if source_fingerprint is not None:
            if (not isinstance(source_fingerprint, str)
                    or re.fullmatch(r"[0-9a-f]{64}", source_fingerprint) is None):
                raise ValueError("AUTO_VIETSUB_SOURCE_FINGERPRINT_INVALID")
            from owner_selected_file_resolver import history_key
            digest = history_key(self.cache_root, source_fingerprint)
        else:
            digest = hashlib.sha256(video_name.casefold().encode("utf-8")).hexdigest()
        return self.cache_root / (".auto-source-" + digest + ".json")

    def _remember_source(self, video_name: str, path: Path, asset: Asset, *,
                         source_fingerprint: str | None = None) -> None:
        """Owner-private minimal cache receipt, never a TV media manifest."""
        if not re.fullmatch(r"[0-9a-f]{64}\.srt", path.name):
            raise SubtitleApiError("AUTO_SOURCE_CACHE_FILENAME_INVALID")
        record = {
            "schema": "TTV-LOCAL-AUTO-SOURCE-V1",
            "file": path.name,
            "language": asset.language,
            "sha256": asset.sha256,
            "cues": asset.cues,
        }
        raw = json.dumps(record, separators=(",", ":"), sort_keys=True).encode()
        location = self._cache_index(
            video_name, source_fingerprint=source_fingerprint)
        try:
            fd = os.open(location, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            if location.is_symlink() or location.read_bytes() != raw:
                raise SubtitleApiError("AUTO_SOURCE_CACHE_INDEX_CONFLICT")
            return
        with os.fdopen(fd, "wb") as stream:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())

    def _reuse_source(self, video_name: str, *,
                      source_fingerprint: str | None = None) -> AutoResult | None:
        """Repeat selection: bypass both OpenSubtitles and repeated Gemini calls.

        The index is only trusted if source contents recheck against SHA and
        timed-cue count. A corrupted index never triggers a provider POST.
        """
        index = self._cache_index(
            video_name, source_fingerprint=source_fingerprint)
        if not index.exists() and not index.is_symlink():
            return None
        if index.is_symlink() or not index.is_file() or index.stat().st_size > 512:
            raise SubtitleApiError("AUTO_SOURCE_CACHE_INDEX_INVALID")
        try:
            item = json.loads(index.read_text(encoding="utf-8"))
        except (UnicodeError, ValueError):
            raise SubtitleApiError("AUTO_SOURCE_CACHE_INDEX_INVALID") from None
        if not isinstance(item, dict) or set(item) != {
                "schema", "file", "language", "sha256", "cues"} or (
                    item["schema"] != "TTV-LOCAL-AUTO-SOURCE-V1") or (
                    item["language"] not in ("vi", "en")) or (
                    not isinstance(item["file"], str)
                    or not re.fullmatch(r"[0-9a-f]{64}\.srt", item["file"])) or (
                    not isinstance(item["sha256"], str)
                    or not re.fullmatch(r"[0-9a-f]{64}", item["sha256"])) or (
                    type(item["cues"]) is not int or item["cues"] < 1):
            raise SubtitleApiError("AUTO_SOURCE_CACHE_INDEX_INVALID")
        file = self.cache_root / item["file"]
        if file.is_symlink() or not file.is_file():
            raise SubtitleApiError("AUTO_SOURCE_CACHE_FILE_MISSING")
        try:
            raw = file.read_bytes()
        except OSError:
            raise SubtitleApiError("AUTO_SOURCE_CACHE_FILE_UNREADABLE") from None
        if (hashlib.sha256(raw).hexdigest() != item["sha256"]
                or validate_timed_text(raw, "srt") != item["cues"]):
            raise SubtitleApiError("AUTO_SOURCE_CACHE_DIGEST_MISMATCH")
        if item["language"] == "vi":
            self.emit("AUTO_VI_CACHED_REUSED=YES")
            return AutoResult("VI_READY", cue_count=item["cues"])
        asset = Asset(0, "en", "srt", raw, item["sha256"], item["cues"])
        # The final per-source SRT is persistent. Reopening A must neither
        # call AGY nor require the provider account to be available again.
        translated = self._reuse_finished_translation(asset, file, **self._history_kwargs(source_fingerprint))
        if translated is None:
            translated = self.after_en_cached(asset, file, **self._history_kwargs(source_fingerprint))
        self.emit("AUTO_EN_CACHED_REUSED=YES")
        return AutoResult("VIETSUB_READY", cue_count=item["cues"],
                          translated_cues=translated.translated_cues)

    def _history_kwargs(self, fingerprint: str | None) -> dict:
        from owner_selected_file_resolver import history_scope
        scope = history_scope(self.cache_root, fingerprint) if fingerprint is not None else None
        return {"history_scope": scope} if scope is not None else {}

    def _reuse_finished_translation(self, asset: Asset,
                                    file_path: Path, *, history_scope: str | None = None) -> PipelineReceipt | None:
        """Verify vi-final.srt and last LEAN120 checkpoint without a model call."""
        from automatic_lean120_worker import AutomaticLean120Worker
        from cached_en_direct_handoff import prepare_local_translation_source
        from cue_pipeline import parse_cues
        from progressive_handoff import ProgressiveSubtitleSession
        if not isinstance(self.worker, AutomaticLean120Worker):
            return None
        source = prepare_local_translation_source(
            _receipt(file_path, asset, history_scope=history_scope), private_root=self.cache_root)
        job = self.worker.job_fingerprint(source)
        folder = self.worker.state_root / job
        final = folder / "vi-final.srt"
        if not final.exists():
            return None
        if (folder.is_symlink() or final.is_symlink()
                or not final.is_file()):
            raise ValueError("AUTO_CACHED_VI_FINAL_INVALID")
        payload = final.read_bytes()
        if len(payload) > MAX_SUBTITLE_BYTES:
            raise ValueError("AUTO_CACHED_VI_FINAL_INVALID")
        number = len(self.worker.progressive_session(source).windows)
        last = folder / f"batch-{number:04d}.json"
        try:
            row = json.loads(last.read_bytes())
            input_cues = parse_cues(source.source_bytes, source.fmt)
            output_cues = parse_cues(payload, "srt")
        except (OSError, ValueError, UnicodeError):
            raise ValueError("AUTO_CACHED_VI_FINAL_INVALID") from None
        if (last.is_symlink() or not isinstance(row, dict)
                or row.get("job") != job
                or row.get("payload_sha256") != hashlib.sha256(payload).hexdigest()
                or len(input_cues) != len(output_cues)
                or any((a.number, a.start_ms, a.end_ms, a.identifier, a.settings) !=
                       (b.number, b.start_ms, b.end_ms, b.identifier, b.settings)
                       for a, b in zip(input_cues, output_cues))):
            raise ValueError("AUTO_CACHED_VI_FINAL_INVALID")
        self.emit("AUTO_VI_FINAL_SRT_REUSED=YES")
        return PipelineReceipt(source.source_sha256, source.cue_count,
                               True, source.cue_count)

    def after_en_cached(self, asset: Asset, file_path: Path, *, history_scope: str | None = None) -> PipelineReceipt:
        """Called immediately by D2 after a successful private cache write.

        If a different D2 download flow already saved EN, it hands over its
        Asset/path directly. No second provider lookup, no user approval step.
        """
        if not self.permissions.auto_translate_en:
            raise ValueError("AUTO_VIETSUB_TRANSLATION_NOT_ENABLED")
        receipt = _receipt(file_path, asset, history_scope=history_scope)
        # Revalidate the local receipt BEFORE a model request. For already
        # cached EN, no OpenSubtitles request is necessary or permitted.
        # Explicit legacy/injected preflight is retained. Production P2
        # admits only new work in the checkpointed worker, not cached EN.
        if self._model_preflight is not None:
            self._ensure_en_model_ready()
        from automatic_lean120_worker import Lean120PreflightUnavailable
        self.emit("AUTO_EN_TO_P2=STARTED")
        try:
            result = translate_existing_en(
                receipt, cache_root=self.cache_root,
                worker=self.worker, cloud_upload_authorized=True)
        except Lean120PreflightUnavailable:
            if self.dual_mode and self.source_acquirer is not None:
                # Verified EN was already cached. No new P2 effect has been
                # claimed; the existing exact-event retry can reuse it.
                from owner_session_bridge import PreProviderTransient
                raise PreProviderTransient("AGY_OWNER_PREFLIGHT_UNAVAILABLE") from None
            raise
        self.emit("AUTO_EN_TO_P2=COMPLETE")
        self.emit(f"AUTO_VI_CUES={result.translated_cues}")
        return result

    def _embedded_step(self, media, fingerprint, selected, on_aggregate, *,
                       manual_embedded=False, flow3=False, adaptive_playback=None):
        """One event claim, immutable source capture and ordered VI commit."""
        from owner_embedded_smart_seek import (
            SmartSeekUnavailable, translate_segments, is_range_transient,
            adaptive_membership, aggregate_segments, read_segments, next_segment_limit,
            pending_dialogue_ordinals, SECOND_BUFFER_CUES, THIRD_BUFFER_CUES,
        )
        from automatic_lean120_worker import Lean120PreflightUnavailable
        catalog = DualSubtitleCatalog(self.cache_root, native=True)
        saved = catalog.read_embedded(media, fingerprint, selected,
                                      manual_embedded=manual_embedded, flow3=flow3)
        prior_count = len(saved.cues) if saved is not None else 0
        explicit = manual_embedded or flow3
        if not explicit:
            adaptive_playback = None

        def text_buffer(snapshot):
            return explicit and (snapshot is None or snapshot.index.bitmap_compression is None)

        def plan_state(snapshot, plans=None):
            if snapshot is None:
                return 8, 0, ()
            if plans is None:
                plans = read_segments(self.cache_root, snapshot, self.worker)
            used = {o for seg in plans for o in seg.ordinals}
            target = next_segment_limit(plans, fast_start=explicit,
                                       buffered=text_buffer(snapshot))
            return target, len(pending_dialogue_ordinals(snapshot, used)), plans

        previous = (aggregate_segments(self.cache_root, saved, self.worker)
                    if saved is not None else None)
        prior_vi = len(previous.ordinals) if previous is not None else 0
        target, pending, plans = plan_state(saved) if text_buffer(saved) else (120, 0, ())
        ready = (text_buffer(saved) and saved is not None
                 and (pending >= target or (not plans and pending > 0)
                      or saved.index_complete or sum(len(p.ordinals) for p in plans) > prior_vi))

        def dvd_buffer(snapshot):
            return explicit and snapshot is not None and snapshot.index.bitmap_compression in ("dvd-none","dvd-zlib")

        def adaptive(snapshot, limit):
            if dvd_buffer(snapshot) and callable(adaptive_playback):
                # One short near-playhead continuation alongside the existing
                # startup and normal 120-cue plan; immutable past jobs intact.
                plans=read_segments(self.cache_root,snapshot,self.worker)
                if len(plans)==1:
                    aggregate=aggregate_segments(self.cache_root,snapshot,self.worker)
                    used=set(plans[0].ordinals)
                    pending=pending_dialogue_ordinals(snapshot,used)
                    try:
                        hint=adaptive_playback()
                        valid=(hint is not None and type(hint[0]) is int and hint[0]>=0
                               and type(hint[1]) in (int,float) and 0<=hint[1]<=40000)
                    except Exception:
                        valid=False
                    if (valid and aggregate is not None and set(aggregate.ordinals)==used
                            and 0<len(pending)<=8
                            and any(hint[0]-10000<=snapshot.index.points[i][0]<=hint[0]+120000 for i in pending)):
                        return pending
            if text_buffer(snapshot) and limit in (SECOND_BUFFER_CUES, THIRD_BUFFER_CUES):
                return ()
            return adaptive_membership(self.cache_root, snapshot, self.worker,
                                       adaptive_playback, self._adaptive_capture)

        def capture_step(limit=None, *, stop=None):
            position = None
            if limit is not None and callable(adaptive_playback):
                try:
                    hint = adaptive_playback()
                    # SignedRedmiStateCache.read_advancing already verifies
                    # freshness and continuity. Its age is float, including
                    # 15s clock margin + 8s freshness + 2s queue + 15s skew.
                    if (hint is not None and type(hint[0]) is int
                            and type(hint[1]) in (int, float)
                            and hint[0] >= 0 and 0 <= hint[1] <= 40000):
                        position = hint[0]
                except Exception:
                    pass
            return catalog.capture_embedded(
                media, fingerprint, selected, self.torrent_embedded_en,
                manual_embedded=manual_embedded, flow3=flow3,
                **({"capture_limit": limit} if limit is not None else {}),
                **({"playback_position": position} if position is not None else {}),
                **({"stop_capture": stop} if stop is not None else {}))

        def transient(code):
            return is_range_transient(code) or code in (
                "SMART_SEEK_WAIT_CACHE", "SMART_SEEK_TIME_BUDGET",
                "SMART_SEEK_READ_BUDGET", "SMART_SEEK_METADATA_UNAVAILABLE")

        early = () if ready else adaptive(saved, target)
        if ready or early:
            capture_ms = new_en = 0
            reason = "SMART_SEEK_BUFFER_READY" if ready else "SMART_SEEK_ADAPTIVE_HANDOFF"
        else:
            started = monotonic()
            try:
                saved = capture_step(max(1, target-pending) if text_buffer(saved) else 8 if dvd_buffer(saved) else None)
            except SmartSeekUnavailable as exc:
                reason = exc.code
                self.emit("AUTO_EMBEDDED_CAPTURE_REASON=" + reason)
                if not transient(reason):
                    raise
                if saved is None:
                    return AutoResult("REVIEW_REQUIRED", embedded_state="WAIT_CACHE",
                                      embedded_reason=reason,
                                      embedded_capture_ms=round((monotonic()-started)*1000))
            else:
                reason = saved.range_reason or saved.state
                self.emit("AUTO_EMBEDDED_CAPTURE_REASON=" + reason)
            capture_ms = round((monotonic()-started)*1000)
            new_en = max(0, len(saved.cues)-prior_count)
            if callable(adaptive_playback) and new_en > 0:
                self._adaptive_capture = (saved.index.source_fingerprint,
                    saved.index.sha256, new_en, capture_ms, monotonic())
            target, pending, plans = plan_state(saved) if text_buffer(saved) else (120, 0, ())
            early = adaptive(saved, target)
        if early:
            self.emit("AUTO_EMBEDDED_ADAPTIVE_HANDOFF=YES")

        def deliver(aggregate):
            if aggregate is not None:
                try:
                    on_aggregate(aggregate)
                except Exception:
                    self.emit("AUTO_EMBEDDED_P4_DEFERRED_CHECKPOINT_SAVED")

        # Only this local result crosses the existing LEAN120 pool boundary.
        from threading import Event
        finished = Event()
        lookahead = []
        def capture_next(frozen):
            snapshot = saved
            # First step preserves AVD-15. Further steps use the same pool
            # slot, only while the provider runs and source makes progress.
            for step in range(3):
                limit, waiting, _ = plan_state(snapshot, frozen)
                if snapshot.index_complete or waiting >= limit or (step and finished.is_set()):
                    break
                started = monotonic()
                try:
                    next_snapshot = capture_step(limit-waiting,
                        stop=finished.is_set if step else None)
                    if next_snapshot.index != snapshot.index:
                        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
                    lookahead.append((next_snapshot, round((monotonic()-started)*1000), None))
                    if len(next_snapshot.cues) <= len(snapshot.cues):
                        break
                    snapshot = next_snapshot
                except Exception as exc:
                    lookahead.append((None, round((monotonic()-started)*1000), exc))
                    break

        started = monotonic()
        try:
            aggregate = translate_segments(self.cache_root, saved, self.worker,
                on_aggregate=deliver, fast_start=explicit, buffered=text_buffer(saved),
                **({"early_ordinals": early} if early else {}),
                **({"on_capture_next": capture_next, "capture_done": finished} if text_buffer(saved)
                   and getattr(self.worker, "parallel_batches", 1) > 1 else {}))
        except Lean120PreflightUnavailable:
            return AutoResult("REVIEW_REQUIRED", cue_count=len(saved.cues),
                              embedded_state="P2_PREFLIGHT_PENDING", embedded_reason=reason,
                              embedded_new_en=new_en, embedded_capture_ms=capture_ms,
                              embedded_translate_ms=round((monotonic()-started)*1000))
        deliver(aggregate)
        for snapshot, duration, error in lookahead:
            capture_ms += duration
            if error is not None:
                if not isinstance(error, SmartSeekUnavailable) or not transient(error.code):
                    raise error
                reason = error.code
            else:
                if snapshot.index != saved.index:
                    raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
                saved = snapshot
                new_en = max(0, len(saved.cues)-prior_count)
                reason = saved.range_reason or saved.state
                self.emit("AUTO_EMBEDDED_CAPTURE_OVERLAP=YES")
        count = len(aggregate.ordinals) if aggregate is not None else 0
        # A fully captured sound-only source requires no translation and no
        # fake SRT. Existing plans still retain their original job custody.
        all_sdh = (aggregate is None and saved.index_complete and
                   not read_segments(self.cache_root, saved, self.worker) and
                   not pending_dialogue_ordinals(saved, set()))
        state = ("INDEX_TRANSLATED" if all_sdh or
                 (aggregate is not None and aggregate.index_complete)
                 else "PARTIAL" if count else "WAIT_CACHE")
        return AutoResult("REVIEW_REQUIRED", cue_count=len(saved.cues),
                          translated_cues=count, embedded_state=state, embedded_reason=reason,
                          embedded_new_en=new_en, embedded_new_vi=max(0, count-prior_vi),
                          embedded_capture_ms=capture_ms,
                          embedded_translate_ms=round((monotonic()-started)*1000))

    def _selected_media_dual(self, media: Media, fingerprint: str,
                             local: object | None, *, selected=None,
                             on_embedded_aggregate=None,
                             embedded_resume_only=False,
                             manual_embedded=False, flow3=False, adaptive_playback=None) -> AutoResult:
        """Owner AI mode: cached EN, otherwise one AGY OpenSubtitles task.

        The older catalog's ai_en kind is deliberately preserved for P4 and
        already finished LEAN120 checkpoints. No automatic VI source selection.
        """
        from brain_english_inbox import (
            BrainEnglishUnavailable, acquire_brain_english,
        )
        # Explicit embedded intent is independent of external EN availability.
        # Do not consult the external cache, native terminal or AGY here.
        if manual_embedded:
            return self._embedded_step(media, fingerprint, selected,
                                       on_embedded_aggregate, manual_embedded=True,
                                       **({"adaptive_playback": adaptive_playback} if adaptive_playback is not None else {}))
        # Temporary Brain-inbox mode always verifies a staged file first.
        # A legacy AI cache without the matching staged EN cannot win merely
        # because its film key matches. Never silently use stale subtitles.
        staged = None
        if self.source_acquirer is acquire_brain_english:
            try:
                staged = acquire_brain_english(media, self.cache_root)
            except BrainEnglishUnavailable as exc:
                if str(exc) == "BRAIN_EN_NOT_STAGED":
                    self.emit("AUTO_EN_SOURCE=BRAIN_EN_NOT_STAGED")
                    return AutoResult("REVIEW_REQUIRED")
                raise
        native = getattr(self.source_acquirer, "native_v13", False) is True
        catalog = DualSubtitleCatalog(self.cache_root, native=native)
        if flow3:
            # Reuse an already verified complete F3 source, not a stale G1
            # external pointer. Embedded checkpoints keep their own identity.
            from owner_session_bridge import PreProviderTransient
            from owner_embedded_smart_seek import SmartSeekUnavailable
            ai = catalog.read(media, fingerprint, "f3_en")
            if ai is not None and embedded_resume_only:
                raise ValueError("AUTO_EMBEDDED_RESUME_PROOF_LOST")
            if ai is None:
                mkv = selected.path.lower().endswith(".mkv")
                if embedded_resume_only or (mkv and catalog.read_embedded(
                        media, fingerprint, selected, flow3=True) is not None):
                    return self._embedded_step(media, fingerprint, selected,
                                               on_embedded_aggregate, flow3=True,
                                               **({"adaptive_playback": adaptive_playback} if adaptive_playback is not None else {}))
                state = self.torrent_embedded_en.inspect_english(media, multilingual=mkv)
                self.emit("AUTO_F3_EMBEDDED_EN=" + state)
                en_asset = None
                if state == "PRESENT":
                    if mkv:
                        try:
                            return self._embedded_step(media, fingerprint, selected,
                                                       on_embedded_aggregate, flow3=True,
                                               **({"adaptive_playback": adaptive_playback} if adaptive_playback is not None else {}))
                        except SmartSeekUnavailable as exc:
                            # Known EN, but no usable Smart Seek text/index.
                            # Reuse the complete local extractor only for
                            # these initial index-selection errors, not a
                            # transient range or partial translation failure.
                            if exc.code not in (
                                    "SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND",
                                    "SMART_SEEK_INDEX_METADATA_MISSING",
                                    "SMART_SEEK_NO_INDEX_POINTS",
                                    "SMART_SEEK_CUE_POSITION_MISSING"):
                                raise
                    en_asset = self.torrent_embedded_en.extract(
                        media, private_root=self.cache_root)
                else:
                    # Existing companion-file reader, no second provider.
                    # A failed or ambiguous inventory is never absence.
                    if self.torrent_sidecars is None:
                        raise PreProviderTransient("F3_EN_INVENTORY_UNAVAILABLE")
                    try:
                        inventory = self.torrent_sidecars.list_for_media(media)
                        if inventory.en is not None:
                            en_asset = self.torrent_sidecars.download(inventory, inventory.en)
                    except TorrServerSubsUnavailable:
                        raise PreProviderTransient("F3_EN_INVENTORY_UNAVAILABLE") from None
                    if en_asset is None and (state != "ABSENT" or inventory.en_state != "ABSENT"):
                        raise PreProviderTransient("F3_EN_INVENTORY_UNAVAILABLE")
                if en_asset is not None:
                    en_file = write_private_cache(self.cache_root, media, en_asset)
                    ai = catalog.record(media, fingerprint, "f3_en", en_asset,
                                        en_file, release_matched=False)
                else:
                    # Only verified absence of both media sources permits
                    # the existing native OpenSubtitles EN route.
                    ai = catalog.read(media, fingerprint, "ai_en")
                    if ai is not None:
                        asset = Asset(0, ai.language, "srt", ai.file.read_bytes(), ai.sha256, ai.cues)
                        ai = catalog.record(media, fingerprint, "f3_en", asset,
                                            ai.file, release_matched=True)
        else:
            ai = catalog.read(media, fingerprint, "ai_en")
        if embedded_resume_only:
            from agy_v13_native_producer import retained_native_no_source
            if (ai is not None or not native or selected is None
                    or on_embedded_aggregate is None
                    or not retained_native_no_source(self.cache_root, media)):
                raise ValueError("AUTO_EMBEDDED_RESUME_PROOF_LOST")
            return self._embedded_step(media, fingerprint, selected, on_embedded_aggregate)
        if ai is None and staged is None and not native:
            imported = catalog.import_legacy(media, fingerprint, only_en=True)
            if imported is not None and imported.kind == "ai_en":
                ai = imported
        if ai is not None and staged is not None and ai.sha256 != staged.sha256:
            self.emit("AUTO_EN_SOURCE=BRAIN_EN_CACHE_CONFLICT")
            return AutoResult("REVIEW_REQUIRED")
        if ai is not None:
            data = ai.file.read_bytes()
            source = Asset(0, ai.language, "srt", data, ai.sha256, ai.cues)
            translated = self._reuse_finished_translation(source, ai.file, **self._history_kwargs(fingerprint))
            if translated is None:
                translated = self.after_en_cached(source, ai.file, **self._history_kwargs(fingerprint))
            self.emit("AUTO_DUAL_AI_CACHED_REUSED=YES")
            return AutoResult("VIETSUB_READY", cue_count=ai.cues,
                              translated_cues=translated.translated_cues)
        if self.source_acquirer is not None:
            # Production path: AGY owns the discovery method and EN download.
            # The Owner only verifies the matching SRT, caches it, invokes the
            # existing AGY LEAN120 translator, then hands VI to existing P4.
            # In F3 this path is reached only after both media EN sources
            # were checked; ordinary G1 still goes directly to native EN.
            # Never add a VI lookup or second OpenSubtitles client.
            from agy_opensubtitles_acquisition import AgyEnglishUnavailable
            from brain_english_inbox import BrainEnglishUnavailable
            # A retained terminal NO_SOURCE is the existing source decision.
            # On resume, bypass the acquirer entirely, not just its provider.
            if native and selected is not None and on_embedded_aggregate is not None:
                from agy_v13_native_producer import retained_native_no_source
                # Only a multilingual NO_SOURCE may suppress a fresh external search.
                # Keep an existing embedded capture on its proven historical lane.
                if (retained_native_no_source(self.cache_root, media, multilingual=True)
                        or (not flow3 and retained_native_no_source(self.cache_root, media)
                            and catalog.read_embedded(media, fingerprint, selected) is not None)):
                    if flow3:
                        return AutoResult("REVIEW_REQUIRED")
                    return self._embedded_step(media, fingerprint, selected,
                                               on_embedded_aggregate)
            try:
                en_asset = staged if staged is not None else self.source_acquirer(
                    media, self.cache_root)
            except BrainEnglishUnavailable as exc:
                if str(exc) == "BRAIN_EN_NOT_STAGED":
                    self.emit("AUTO_EN_SOURCE=BRAIN_EN_NOT_STAGED")
                    return AutoResult("REVIEW_REQUIRED")
                raise
            except AgyEnglishUnavailable as exc:
                if native:
                    from agy_v13_native_producer import NativeNoCall, NativeTerminalNoSource
                    if isinstance(exc, NativeNoCall):
                        from owner_session_bridge import PreProviderTransient
                        raise PreProviderTransient("AGY_OWNER_PREFLIGHT_UNAVAILABLE") from None
                    if isinstance(exc, NativeTerminalNoSource):
                        self.emit("AUTO_EN_SOURCE=AGY_NATIVE_NO_SOURCE")
                        if not flow3 and selected is not None and on_embedded_aggregate is not None:
                            from agy_v13_native_producer import retained_native_no_source
                            if retained_native_no_source(self.cache_root, media, multilingual=True):
                                return self._embedded_step(media, fingerprint, selected,
                                                           on_embedded_aggregate)
                        return AutoResult("REVIEW_REQUIRED")
                if str(exc) == "AGY_EN_NO_MATCH":
                    self.emit("AUTO_EN_SOURCE=AGY_OPENSUB_NO_MATCH")
                    return AutoResult("REVIEW_REQUIRED")
                raise
            if (not isinstance(en_asset, Asset)
                    or not (valid_source_language(en_asset.language) if native else en_asset.language == "en")
                    or en_asset.fmt != "srt"):
                raise ValueError("AUTO_AGY_EN_SOURCE_INVALID")
            # Persist verified EN before checking translation availability.
            # The existing cache avoids a repeat acquisition on a later retry.
            en_file = write_private_cache(self.cache_root, media, en_asset)
            catalog.record(media, fingerprint, "ai_en", en_asset, en_file,
                           release_matched=True)
            if flow3:
                catalog.record(media, fingerprint, "f3_en", en_asset, en_file,
                               release_matched=True)
            if not self._cache_index(
                    media.filename, source_fingerprint=fingerprint).exists():
                self._remember_source(media.filename, en_file, en_asset,
                                      source_fingerprint=fingerprint)
            translated = self.after_en_cached(en_asset, en_file, **self._history_kwargs(fingerprint))
            if not translated.translation_complete:
                raise ValueError("AUTO_AGY_EN_INCOMPLETE_TRANSLATION")
            self.emit("AUTO_EN_SOURCE=VERIFIED_EN_STAGED_OR_ACQUIRED")
            return AutoResult("VIETSUB_READY", cue_count=en_asset.cues,
                              translated_cues=translated.translated_cues)
        en_asset: Asset | None = None
        source_label: str | None = None
        if local is not None:
            en_asset = local.asset
            source_label = "LOCAL_DIRECT"
        if en_asset is None and self.torrent_embedded_en is not None:
            try:
                en_asset = self.torrent_embedded_en.extract(
                    media, private_root=self.cache_root)
                source_label = "TORRENT_EMBEDDED"
            except EmbeddedEnglishUnavailable as exc:
                self.emit("AUTO_EN_EMBEDDED=" + str(exc))
        if en_asset is None and self.torrent_sidecars is not None:
            try:
                inventory = self.torrent_sidecars.list_for_media(media)
                if inventory.en is not None:
                    en_asset = self.torrent_sidecars.download(inventory, inventory.en)
                    source_label = "TORRENT_SIDECAR"
            except TorrServerSubsUnavailable:
                self.emit("AUTO_TORRENT_EN=UNAVAILABLE")
        if en_asset is None:
            self.emit("AUTO_EN_SOURCE=UNAVAILABLE_NO_PROVIDER_FALLBACK")
            return AutoResult("REVIEW_REQUIRED")
        en_file = (local.private_cache_file if local is not None
                   else write_private_cache(self.cache_root, media, en_asset))
        catalog.record(media, fingerprint, "ai_en", en_asset, en_file,
                       release_matched=(source_label != "LOCAL_DIRECT"))
        if not self._cache_index(
                media.filename, source_fingerprint=fingerprint).exists():
            self._remember_source(media.filename, en_file, en_asset,
                                  source_fingerprint=fingerprint)
        translated = self.after_en_cached(en_asset, en_file, **self._history_kwargs(fingerprint))
        if not translated.translation_complete:
            raise ValueError("AUTO_TORRENT_EN_INCOMPLETE_TRANSLATION")
        self.emit("AUTO_EN_SOURCE=" + source_label)
        return AutoResult("VIETSUB_READY", cue_count=en_asset.cues,
                          translated_cues=translated.translated_cues)

    def selected_media(self, video_name: str, *,
                       source_fingerprint: str | None = None,
                       verified_media: Media | None = None,
                       local_source: LocalMediaSelection | None = None,
                       verified_selected_file=None,
                       on_embedded_aggregate=None,
                       embedded_resume_only=False,
                       manual_embedded=False, flow3=False, adaptive_playback=None) -> AutoResult:
        """A single owner-local call from an existing TV/media selection event.

        Search exactly once, download the unique highest-confidence source
        once, auto-trigger P2 after EN cache write. No manual per-film prompts.
        """
        if not (self.permissions.auto_download and self.permissions.auto_translate_en):
            raise ValueError("AUTO_VIETSUB_PERMISSIONS_NOT_ENABLED")
        if (not isinstance(video_name, str) or not video_name.strip()
                or len(video_name) > 255 or "/" in video_name or "\\" in video_name
                or any(ord(c) < 32 for c in video_name)):
            raise ValueError("AUTO_VIETSUB_INVALID_MEDIA_NAME")
        # Validate prior to any search/download or source cache access.
        if source_fingerprint is not None and (
                not isinstance(source_fingerprint, str) or
                re.fullmatch(r"[0-9a-f]{64}", source_fingerprint) is None):
            raise ValueError("AUTO_VIETSUB_SOURCE_FINGERPRINT_INVALID")
        # V3 path: source identity is derived from CURRENT TV and exact
        # TorrServer selected-file metadata by VerifiedV3Processor, not an
        # arbitrary browser filename or an owner-inbox boolean.
        if verified_media is not None:
            if (not isinstance(verified_media, Media)
                    or verified_media.filename != video_name
                    or source_fingerprint is None):
                raise ValueError("AUTO_V3_VERIFIED_MEDIA_REQUIRED")
            expected_fp = hashlib.sha256(("\x00".join((
                verified_media.server_profile_id,
                verified_media.torrent_hash.lower(),
                str(verified_media.file_index)))).encode("utf-8")).hexdigest()
            if expected_fp != source_fingerprint:
                raise ValueError("AUTO_V3_SOURCE_FINGERPRINT_MISMATCH")
        elif local_source is not None:
            raise ValueError("AUTO_V3_LOCAL_SOURCE_REQUIRES_MEDIA")

        if (type(embedded_resume_only) is not bool or type(manual_embedded) is not bool
                or type(flow3) is not bool or (manual_embedded and flow3)):
            raise ValueError("AUTO_EMBEDDED_RESUME_INVALID")
        if (verified_selected_file is not None or on_embedded_aggregate is not None
                or embedded_resume_only or manual_embedded or flow3):
            from owner_selected_file_resolver import TorrServerSelectedFile, _one_basename
            if (verified_media is None or not self.dual_mode
                    or getattr(self.source_acquirer, "native_v13", False) is not True
                    or not isinstance(self.torrent_embedded_en, OwnerTorrServerEmbeddedEnglishReader)
                    or not callable(on_embedded_aggregate)
                    or not isinstance(verified_selected_file, TorrServerSelectedFile)
                    or verified_selected_file.id != verified_media.file_index
                    or _one_basename(verified_selected_file.path) != video_name
                    or type(verified_selected_file.length) is not int
                    or verified_selected_file.length <= 0):
                raise ValueError("AUTO_EMBEDDED_VERIFIED_SELECTED_FILE_REQUIRED")

        local = None
        if (local_source is not None
                and not (self.dual_mode and self.source_acquirer is not None)):
            if (not isinstance(local_source, LocalMediaSelection)
                    or local_source.video_name != video_name
                    or (local_source.server_id,
                        local_source.torrent_hash.lower(),
                        local_source.file_index) != (
                        verified_media.server_profile_id,
                        verified_media.torrent_hash.lower(),
                        verified_media.file_index)):
                raise ValueError("AUTO_V3_LOCAL_SOURCE_IDENTITY_MISMATCH")
            # Identity and local source QA run BEFORE cache reuse. Otherwise
            # stale/tampered local inputs could be masked by a prior index.
            local = find_local_english(
                local_source, cache_root=self.cache_root)

        if self.dual_mode:
            if verified_media is None or source_fingerprint is None:
                raise ValueError("AUTO_DUAL_VERIFIED_MEDIA_REQUIRED")
            return self._selected_media_dual(
                verified_media, source_fingerprint, local,
                selected=verified_selected_file,
                on_embedded_aggregate=on_embedded_aggregate,
                embedded_resume_only=embedded_resume_only,
                manual_embedded=manual_embedded, flow3=flow3,
                **({"adaptive_playback": adaptive_playback} if adaptive_playback is not None else {}))

        cached = self._reuse_source(
            video_name, source_fingerprint=source_fingerprint)
        if cached is not None:
            return cached
        if local is not None:
            # No OpenSubtitles GET/POST for a valid local EN. Preserve the
            # same private per-source receipt and existing P2 checkpoint.
            self._ensure_en_model_ready()
            self._remember_source(
                video_name, local.private_cache_file, local.asset,
                source_fingerprint=source_fingerprint)
            translated = self.after_en_cached(
                local.asset, local.private_cache_file, **self._history_kwargs(source_fingerprint))
            if not translated.translation_complete:
                raise ValueError("AUTO_LOCAL_EN_INCOMPLETE_TRANSLATION")
            self.emit("AUTO_EN_SOURCE=LOCAL_DIRECT")
            return AutoResult(
                "VIETSUB_READY", cue_count=local.asset.cues,
                translated_cues=translated.translated_cues)

        # Stable local-only key used for deduplicating owner-local work.
        # NEVER treat this key as an authenticated TorrServer/OMP media key.
        media_key = source_fingerprint or hashlib.sha256(
            video_name.casefold().encode("utf-8")).hexdigest()
        media = verified_media or Media("owner-auto-unverified", media_key, 0, video_name)
        inventory: SidecarInventory | None = None
        if verified_media is not None and self.torrent_sidecars is not None:
            try:
                inventory = self.torrent_sidecars.list_for_media(verified_media)
            except TorrServerSubsUnavailable:
                self.emit("AUTO_TORRENT_SIDECARS=UNAVAILABLE_FALLBACK")
            if inventory is not None and inventory.vi is not None:
                try:
                    vi_asset = self.torrent_sidecars.download(inventory, inventory.vi)
                except TorrServerSubsUnavailable:
                    self.emit("AUTO_TORRENT_VI=UNAVAILABLE_FALLBACK")
                else:
                    vi_path = write_private_cache(self.cache_root, media, vi_asset)
                    self._remember_source(
                        video_name, vi_path, vi_asset,
                        source_fingerprint=source_fingerprint)
                    self.emit("AUTO_VI_SOURCE=TORRENT_SIDECAR")
                    self.emit("AUTO_AI_TRANSLATION_REQUESTS=0")
                    return AutoResult("VI_READY", cue_count=vi_asset.cues)

        # A signed TorrentServer file and its cached /subs companions do not
        # depend on scene-release metadata. Parse the filename ONLY if we
        # actually need an external title search. In particular, ordinary
        # torrent filenames without a year, group or codec are valid inputs.
        if not preferred_media_release(media).title:
            if inventory is None or inventory.en is None:
                self.emit("AUTO_PROVIDER_SEARCH=NO_TITLE")
                return AutoResult("REVIEW_REQUIRED")
            # An exact-torrent English companion remains usable even when a
            # title search is impossible. No provider GET/POST is made.
            try:
                en_asset = self.torrent_sidecars.download(inventory, inventory.en)
            except TorrServerSubsUnavailable:
                self.emit("AUTO_TORRENT_EN=UNAVAILABLE_FALLBACK")
                return AutoResult("REVIEW_REQUIRED")
            en_path = write_private_cache(self.cache_root, media, en_asset)
            self._remember_source(
                video_name, en_path, en_asset,
                source_fingerprint=source_fingerprint)
            translated = self.after_en_cached(en_asset, en_path, **self._history_kwargs(source_fingerprint))
            if not translated.translation_complete:
                raise ValueError("AUTO_TORRENT_EN_INCOMPLETE_TRANSLATION")
            self.emit("AUTO_EN_SOURCE=TORRENT_SIDECAR")
            return AutoResult("VIETSUB_READY", cue_count=en_asset.cues,
                              translated_cues=translated.translated_cues)

        # Privacy-safe runtime proof that the Owner used the bilingual
        # torrent label, rather than the non-Latin MKV basename, for D2.
        title_origin = ("TORRENT_ALIAS" if preferred_media_release(media).title
                        != parse_release(video_name).title else "VIDEO_FILENAME")
        self.emit("AUTO_PROVIDER_TITLE_SOURCE=" + title_origin)
        if self.client is None:
            raise ValueError("AUTO_PROVIDER_SEARCH_DISABLED")
        route = select_vi_then_en(
            self.client, media, policy="VI_FAST",
            external_en_available=(inventory is not None and inventory.en is not None))
        if route.status == "EXTERNAL_EN":
            try:
                en_asset = self.torrent_sidecars.download(inventory, inventory.en)
            except TorrServerSubsUnavailable:
                self.emit("AUTO_TORRENT_EN=UNAVAILABLE_FALLBACK")
                # VI was already checked; do not pay for another VI GET.
                route = select_vi_then_en(self.client, media, policy="EN_DIRECT")
            else:
                en_path = write_private_cache(self.cache_root, media, en_asset)
                self._remember_source(
                    video_name, en_path, en_asset,
                    source_fingerprint=source_fingerprint)
                translated = self.after_en_cached(en_asset, en_path, **self._history_kwargs(source_fingerprint))
                if not translated.translation_complete:
                    raise ValueError("AUTO_TORRENT_EN_INCOMPLETE_TRANSLATION")
                self.emit("AUTO_EN_SOURCE=TORRENT_SIDECAR")
                return AutoResult(
                    "VIETSUB_READY", cue_count=en_asset.cues,
                    translated_cues=translated.translated_cues,
                    get_requests=route.get_requests)
        # Owner-private, bounded evidence for the *real* provider response.
        # Do not emit raw releases, file IDs, torrent IDs, URLs or text. This
        # is populated during normal P2 discovery using the existing GETs;
        # no diagnostic replay of the billable/credentialed job is needed.
        self.emit(f"AUTO_SOURCE_ROUTE={route.status}")
        self.emit(f"AUTO_SOURCE_ROUTE_REASON={route.reason}")
        self.emit(f"AUTO_PROVIDER_GET_REQUESTS={route.get_requests}")
        for tag, discovery in (("VI", route.vi), ("EN", route.en)):
            if discovery is None or (tag == "VI" and route.vi_probe_status == "SKIPPED"):
                self.emit(f"AUTO_{tag}_SEARCHED=NO")
                continue
            self.emit(f"AUTO_{tag}_SEARCHED=YES")
            self.emit(f"AUTO_{tag}_RAW_ROWS={discovery.raw_rows}")
            self.emit(f"AUTO_{tag}_API_TOTAL={discovery.api_total if discovery.api_total is not None else 'UNKNOWN'}")
            self.emit(f"AUTO_{tag}_RANKED={len(discovery.decision.ranked)}")
            self.emit(f"AUTO_{tag}_CONFIDENT={sum(r.confident for r in discovery.decision.ranked)}")
            if discovery.decision.ranked:
                leader = discovery.decision.ranked[0]
                self.emit(f"AUTO_{tag}_TOP_SCORE={leader.score}")
                self.emit(f"AUTO_{tag}_TOP_CONFIDENT={'YES' if leader.confident else 'NO'}")
                name = next((c.subtitle.release_name for c in discovery.candidates
                             if c.subtitle.subtitle_id == leader.subtitle_id), None)
                if name is not None:
                    target = preferred_media_release(media)
                    candidate = parse_release(name)
                    for field in ("year", "source", "group", "resolution", "codec"):
                        expected = getattr(target, field)
                        actual = getattr(candidate, field)
                        relation = ("MISSING" if expected is None or actual is None
                                    else "MATCH" if expected == actual else "CONFLICT")
                        self.emit(f"AUTO_{tag}_TOP_{field.upper()}={relation}")
        if route.status not in ("VI_READY", "EN_TRANSLATE"):
            return AutoResult("REVIEW_REQUIRED", get_requests=route.get_requests)
        discovery = route.vi if route.status == "VI_READY" else route.en
        if discovery is None or route.selected_file_id is None:
            return AutoResult("REVIEW_REQUIRED", get_requests=route.get_requests)
        matches = [c for c in discovery.candidates
                   if c.file_id == route.selected_file_id
                   and c.subtitle.language == route.language]
        if len(matches) != 1:
            return AutoResult("REVIEW_REQUIRED", get_requests=route.get_requests)
        release = matches[0].subtitle.release_name
        # D1 already required a unique, sufficiently matched candidate. A
        # second six-field scene-name gate used to discard its own winner
        # (and even SDH-only tracks), leaving P4 with EN_INDEX_NOT_READY.
        # Never add a paid-provider POST if the chosen winner changed.
        if (discovery.decision.winner is None
                or discovery.decision.winner.subtitle_id != str(route.selected_file_id)
                or not discovery.decision.winner.confident):
            return AutoResult("REVIEW_REQUIRED", get_requests=route.get_requests)
        # If only EN is available, check the configured model BEFORE
        # spending the OpenSubtitles download POST quota. This check sends
        # no subtitle text and runs automatically, without Human prompts.
        if route.status == "EN_TRANSLATE":
            self._ensure_en_model_ready()
        # The same private one-POST claim used by the owner trial: no duplicate
        # quota requests after an error or repeat media event.
        _preflight_cache(self.cache_root)
        # The paid download claim belongs to the exact V3 server/torrent/file
        # when verified; the legacy filename-only claim remains unchanged.
        # Legacy V1/V2 remains filename-scoped and conservative. Only
        # separately verified V3 media may split the outer claim by actual
        # server/hash/index. The existing provider manual-once claim still
        # prevents ambiguous second downloads of the same release.
        _claim_one_post(
            self.cache_root,
            source_fingerprint if verified_media is not None else video_name,
            release)
        self.emit("AUTO_PROVIDER_DOWNLOAD=ATTEMPTED_ONCE")
        if route.status == "EN_TRANSLATE":
            asset = self.client.download_manual_en(
                media, discovery, file_id=route.selected_file_id, authorized=True)
        else:
            asset = self.client.download_selected(media, discovery)
        file_path = write_private_cache(self.cache_root, media, asset)
        self._remember_source(
            video_name, file_path, asset,
            source_fingerprint=source_fingerprint)
        self.emit("AUTO_SUBTITLE_CACHED=YES")
        if asset.language == "vi":
            self.emit("AUTO_AI_TRANSLATION_REQUESTS=0")
            return AutoResult("VI_READY", cue_count=asset.cues,
                              get_requests=route.get_requests, download_posts=1)
        if asset.language != "en":
            raise SubtitleApiError("AUTO_VIETSUB_BAD_SOURCE_LANGUAGE")
        translated = self.after_en_cached(asset, file_path, **self._history_kwargs(source_fingerprint))
        if not translated.translation_complete:
            raise ValueError("AUTO_VIETSUB_INCOMPLETE_TRANSLATION")
        return AutoResult("VIETSUB_READY", cue_count=asset.cues,
                          translated_cues=translated.translated_cues,
                          get_requests=route.get_requests, download_posts=1)



def build_owner_auto_flow(*, enabled: bool, cache_root: Path, state_root: Path,
                          model_preflight: Callable[[], None] | None = None,
                          native_browser_runner: Callable | None = None
                          ) -> AutomaticVietsubFlow:
    """Owner bootstrap: one EN source, then existing AGY translation.

    The installed/default staged-EN route stays unchanged. A native Owner
    runner can opt in to the V13.1 evidence adapter after live acceptance.

    Host app resolves owner-local preference (enabled) once at startup and
    supplies user-owned credential environment. None of these credentials
    may be stored in GitHub, repository configs or Windows runner logs.

    The checkpointed worker checks the CLI only before new translation work.
    An unavailable CLI must not block replay of already committed results.
    Explicit compatibility callers may still supply their own preflight.
    The authenticated OMP event consumer calls selected_media(video_name).
    """
    if enabled is not True:
        raise ValueError("AUTO_VIETSUB_OWNER_SETTING_DISABLED")
    if (os.environ.get("CI", "").lower() == "true"
            or os.environ.get("GITHUB_ACTIONS", "").lower() == "true"):
        raise ValueError("AUTO_VIETSUB_LIVE_PROVIDER_FORBIDDEN_IN_CI")
    if (not isinstance(cache_root, Path) or not cache_root.is_absolute()
            or not isinstance(state_root, Path) or not state_root.is_absolute()
            or cache_root.is_symlink() or state_root.is_symlink()):
        raise ValueError("AUTO_VIETSUB_PRIVATE_ROOT_REQUIRED")
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from owner_vietsub_pipeline import _P2
    from translator_gateway import provider_enabled
    from brain_english_inbox import acquire_brain_english
    from agy_v13_browser_evidence import make_v13_acquirer

    acquisition = (acquire_brain_english if native_browser_runner is None
                   else make_v13_acquirer(native_browser_runner))
    profile = load_profile(_P2 / "translator_profile.json")
    if not provider_enabled(profile.provider):
        raise ValueError("AUTO_VIETSUB_PROVIDER_NOT_ENABLED")

    # No CLI/model/web request at startup or while an EN file is missing.
    # A signed TV tap binds the exact staged SRT to the existing AGY translator.
    # Candidate opt-in only; installed Owner defaults stay sequential until
    # the multi-inflight diagnostic and live throughput gates are accepted.
    # Changing concurrency does not change the existing job fingerprint.
    parallel = os.environ.get("TTV_LEAN120_PARALLEL_BATCHES", "1")
    if parallel not in ("1", "2", "3"):
        raise ValueError("AUTO_LEAN120_PARALLEL_LIMIT_INVALID")
    worker = AutomaticLean120Worker(
        state_root=state_root, profile=profile, glossary={},
        first_window_cues=20, parallel_batches=int(parallel),
        preserve_hydrogen_jobs=True,
    )

    return AutomaticVietsubFlow(
        # Production uses the existing EN acquirer only. No dummy REST client.
        # Explicit legacy non-dual callers still supply a real client.
        worker=worker, cache_root=cache_root,
        permissions=AutoPermissions(
            auto_download=True, auto_translate_en=True),
        model_preflight=model_preflight,
        dual_mode=True,
        source_acquirer=acquisition,
    )
