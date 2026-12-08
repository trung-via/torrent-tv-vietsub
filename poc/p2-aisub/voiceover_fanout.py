"""Optional two-consumer handoff for the EXISTING R2 worker callback.

P4 is called synchronously first. A single optional non-blocking TTS slot
coalesces obsolete cumulative revisions; it never launches AGY or a listener.
Importing this module does not start threads, models or host work.
"""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from threading import Lock
from time import monotonic, time_ns
from typing import Callable

from voiceover_revision import TranslationRevision, plan_voiceover
from voiceover_vieneu import DEFAULT_VOICE_CACHE_ID


# Same bounded in-memory film history as the existing R2 registry.
# Durable VI/WAV receipts, not this history, own completed audio.
_HISTORY_FILMS = 16


class DualSubtitleVoiceConsumer:
    def __init__(
        self, *, subtitle_sink: Callable[[object, TranslationRevision], object],
        voice_sink: Callable[[TranslationRevision], object] | None = None,
        voice_id: str = DEFAULT_VOICE_CACHE_ID,
        max_waiting_films: int = 4,
        require_request: bool = False,
        status: Callable[..., object] | None = None,
    ) -> None:
        if not callable(subtitle_sink) or (voice_sink is not None and not callable(voice_sink)):
            raise ValueError("VOICEOVER_SINK_INVALID")
        if type(max_waiting_films) is not int or not 1 <= max_waiting_films <= 8:
            raise ValueError("VOICEOVER_WAITING_FILMS_INVALID")
        self.subtitle_sink = subtitle_sink
        self.voice_sink = voice_sink
        self.voice_id = voice_id
        self.max_waiting_films = max_waiting_films
        self.status = status
        self._lock = Lock()
        self._pending: dict[tuple[str, str], TranslationRevision] = {}
        # Completed voice is volatile dedupe, never a WAV checkpoint.
        self._seen: dict[tuple[str, str], tuple[int, str, str | None]] = {}
        self._require_request = require_request
        self._requested: dict[tuple[str, str], tuple[str, int | None]] = {}
        self._active_request: tuple[str, int | None] | None = None
        self._running = False
        self._active_key: tuple[str, str] | None = None
        self._preferred: tuple[str, str] | None = None
        self._closed = False
        self._executor: ThreadPoolExecutor | None = None

    def _note(self, code: str, **context: object) -> None:
        if self.status is not None:
            try:
                self.status(code, **context)
            except Exception:
                pass

    def callback(self, handoff: object, revision: TranslationRevision) -> object:
        """Use as `R2ProgressiveWorker.bind(consumer.callback)` on one Owner."""
        # Reject cross-film work before either consumer sees it.
        if getattr(handoff, "media_key", None) != getattr(revision, "media_key", None):
            raise ValueError("VOICEOVER_HANDOFF_MEDIA_MISMATCH")
        if getattr(handoff, "source_sha256", None) != getattr(revision, "source_sha256", None):
            raise ValueError("VOICEOVER_HANDOFF_SOURCE_MISMATCH")
        plan_voiceover(revision, voice_id=self.voice_id)
        # Even if P4 is unavailable, a committed P2 batch remains usable for
        # audio; do not treat P4 failure as a request to retranslate.
        try:
            return self.subtitle_sink(handoff, revision)
        finally:
            self.offer(revision)

    def offer(self, revision: TranslationRevision) -> None:
        """Queue a committed revision after an already-attempted P4 callback.

        This separate method lets the existing R2 processor keep its verified
        session gate without re-registering a second subtitle sink.
        """
        plan_voiceover(revision, voice_id=self.voice_id)
        if self.voice_sink is not None:
            self._offer(revision)

    def _trim_history(self) -> None:
        # Called under the existing lock. Never evict current, queued or
        # active work. An older film can be requested again from durable VI.
        protected = set(self._pending) | {self._preferred, self._active_key}
        history = dict.fromkeys((*self._requested, *self._seen))
        excess = len(history) - _HISTORY_FILMS
        for key in history:
            if excess <= 0:
                break
            if key not in protected:
                self._requested.pop(key, None)
                self._seen.pop(key, None)
                excess -= 1

    def request_media(self, media_key: str, source_sha256: str, *,
                      voice_id: str | None = None, at_ms: int | None = None) -> None:
        """Remember explicit authenticated narration intent for this exact source."""
        with self._lock:
            if self._closed:
                return
            key = (media_key, source_sha256)
            selected = self.voice_id if voice_id is None else voice_id
            if selected != self.voice_id and (not isinstance(self.voice_sink, VieNeuBatchConsumer)
                    or selected not in self.voice_sink.voice_ids):
                raise ValueError("VOICEOVER_VOICE_NOT_AVAILABLE")
            prior = self._seen.get(key)
            if prior is not None and (self._preferred != key or
                                      self._selection(key)[0] != selected):
                self._seen[key] = (*prior[:2], None)
            self._requested.pop(key, None)
            self._requested[key] = (selected, at_ms)
            self._preferred = key
            self._trim_history()
            requested_ms = time_ns() // 1_000_000
        # Private logging may block on the shared Owner console/file lock.
        # Never hold the queue lock while calling an external status sink.
        self._note("VOICEOVER_REQUESTED", media_key=media_key,
                   source_sha256=source_sha256, voice_id=selected, at_ms=at_ms,
                   epoch_ms=requested_ms)

    def prioritize(self, media_key: str, source_sha256: str) -> None:
        """Called only after verifying the currently selected TV film."""
        with self._lock:
            self._preferred = (media_key, source_sha256)

    def _selection(self, key: tuple[str, str]) -> tuple[str, int | None]:
        return self._requested.get(key, (self.voice_id, None))

    def _should_yield(self, key: tuple[str, str], selection: tuple[str, int | None]) -> bool:
        with self._lock:
            return (self._selection(key) != selection or
                    (self._preferred != key and self._preferred in self._pending))

    def _offer(self, revision: TranslationRevision) -> None:
        key = revision.media_key, revision.source_sha256
        # Capture event identity/time at the state transition, then emit
        # outside the lock. Concurrent log lines may arrive out of order.
        notes = []
        try:
            with self._lock:
                if self._require_request and key not in self._requested:
                    return
                if self._closed:
                    notes.append(("VOICEOVER_CLOSED_NO_SCHEDULE", {}))
                    return
                prior = self._seen.get(key)
                if prior is not None:
                    version, digest, settled_voice = prior
                    if revision.version < version:
                        notes.append(("VOICEOVER_STALE_REVISION_NOOP", {}))
                        return
                    if revision.version == version:
                        if revision.sha256 != digest:
                            notes.append(("VOICEOVER_REVISION_COLLISION_HOLD", {}))
                            return
                        # A complete registration does not need another scan on
                        # a moving priority anchor. Partial revisions may resume.
                        if (isinstance(self.voice_sink, VieNeuBatchConsumer)
                                and settled_voice == self._selection(key)[0]):
                            return
                        if key in self._pending or (key == self._active_key
                                and self._active_request == self._selection(key)):
                            return
                if key not in self._pending and len(self._pending) >= self.max_waiting_films:
                    if key != self._preferred:
                        notes.append(("VOICEOVER_BACKLOG_FULL_SUBTITLE_UNAFFECTED", {}))
                        return
                    # A new current film may displace only an in-memory pending
                    # revision; its durable VI and WAVs remain recoverable.
                    del self._pending[next(iter(self._pending))]
                    notes.append(("VOICEOVER_BACKGROUND_DEFERRED", {}))
                self._seen.pop(key, None)
                self._seen[key] = (revision.version, revision.sha256, None)
                self._pending[key] = revision
                self._trim_history()
                notes.append(("VOICEOVER_REVISION_QUEUED", dict(
                    media_key=key[0], source_sha256=key[1], version=revision.version,
                    revision_sha256=revision.sha256, voice_id=self._selection(key)[0],
                    at_ms=self._selection(key)[1], epoch_ms=time_ns() // 1_000_000)))
                if self._running:
                    return
                self._running = True
                if self._executor is None:
                    self._executor = ThreadPoolExecutor(max_workers=1,
                                                        thread_name_prefix="ttv-voice")
                self._executor.submit(self._drain)
        finally:
            for code, context in notes:
                self._note(code, **context)

    def _drain(self) -> None:
        while True:
            with self._lock:
                if not self._pending:
                    self._running = False
                    self._active_key = None
                    self._active_request = None
                    self._trim_history()
                    return
                key = self._preferred if self._preferred in self._pending else next(iter(self._pending))
                revision = self._pending.pop(key)
                self._active_key = key
                selection = self._selection(key)
                self._active_request = selection
                started_ms = time_ns() // 1_000_000
            self._note("VOICEOVER_REVISION_STARTED", media_key=key[0],
                       source_sha256=key[1], version=revision.version,
                       revision_sha256=revision.sha256, voice_id=selection[0],
                       at_ms=selection[1], epoch_ms=started_ms)
            try:
                if isinstance(self.voice_sink, VieNeuBatchConsumer):
                    receipts, interrupted = self.voice_sink.consume(
                        revision, voice_id=selection[0], at_ms=selection[1],
                        should_yield=lambda: self._should_yield(key, selection),
                        retry_missing=True)
                    if interrupted:
                        with self._lock:
                            if (self._selection(key) == selection and key not in self._pending
                                    and len(self._pending) < self.max_waiting_films):
                                self._pending[key] = revision
                        self._note("VOICEOVER_YIELD_TO_CURRENT_FILM")
                    elif len(receipts) == len(plan_voiceover(
                            revision, voice_id=selection[0]).new_cues):
                        with self._lock:
                            prior = self._seen.get(key)
                            if (prior is not None and prior[:2] ==
                                    (revision.version, revision.sha256)
                                    and self._selection(key)[0] == selection[0]):
                                self._seen[key] = (*prior[:2], selection[0])
                                queued = self._pending.get(key)
                                if (queued is not None and (queued.version, queued.sha256)
                                        == prior[:2]):
                                    self._pending.pop(key)
                elif self.voice_sink is not None:
                    self.voice_sink(revision)
            except Exception:
                # TTS is lower priority and cannot invalidate committed P2/P4.
                self._note("VOICEOVER_TTS_HOLD_SUBTITLE_UNAFFECTED")

    def close(self, *, wait: bool = True) -> None:
        with self._lock:
            self._closed = True
            pool = self._executor
        if pool is not None:
            pool.shutdown(wait=wait)


class VieNeuBatchConsumer:
    """Owner-local sink: resume committed WAV cues and synthesize only missing."""

    def __init__(self, *, wav_store: object, tts: object,
                 voice_id: str = DEFAULT_VOICE_CACHE_ID,
                 voice_ids: tuple[str, ...] | None = None,
                 on_audio_ready: Callable[[TranslationRevision, object, object],
                                          object] | None = None,
                 status: Callable[..., object] | None = None):
        if on_audio_ready is not None and not callable(on_audio_ready):
            raise ValueError("VOICEOVER_AUDIO_SINK_INVALID")
        self.wav_store = wav_store
        self.tts = tts
        self.voice_id = voice_id
        self.voice_ids = voice_ids or (voice_id,)
        # Optional *already session-gated* consumer; no LAN or TV listener
        # is installed by this class.
        self.on_audio_ready = on_audio_ready
        self.status = status
        self._failures: dict[tuple[str, str], dict[str, int]] = {}

    def __call__(self, revision: TranslationRevision) -> tuple[object, ...]:
        receipts, _ = self.consume(revision)
        return receipts

    def consume(self, revision: TranslationRevision, *,
                should_yield: Callable[[], bool] = lambda: False,
                voice_id: str | None = None, at_ms: int | None = None,
                retry_missing: bool = False,
                ) -> tuple[tuple[object, ...], bool]:
        selected = self.voice_id if voice_id is None else voice_id
        if selected not in self.voice_ids:
            raise ValueError("VOICEOVER_VOICE_NOT_AVAILABLE")
        full = plan_voiceover(revision, voice_id=selected)
        # Local TTS retry counters belong to the exact EN source; the sole
        # consumer retains at most the same number of recent film histories.
        key = (revision.media_key, revision.source_sha256)
        failures = self._failures.pop(key, {})
        self._failures[key] = failures
        if len(self._failures) > _HISTORY_FILMS:
            self._failures.pop(next(iter(self._failures)))
        receipts = []
        cues = full.new_cues
        if at_ms is None:
            groups = (cues,)
        else:
            # Fill the next 60s, then the next 60s on Owner disk, before
            # distant future and backfill. No extra AudioTracks on TV.
            groups = (
                tuple(c for c in cues if c.end_ms > at_ms and c.start_ms < at_ms + 60_000),
                tuple(c for c in cues if c.end_ms > at_ms and
                      at_ms + 60_000 <= c.start_ms < at_ms + 120_000),
                tuple(c for c in cues if c.end_ms > at_ms and c.start_ms >= at_ms + 120_000),
                tuple(c for c in cues if c.end_ms <= at_ms),
            )
        for group in groups:
            pending = group
            # Existing single drain can continue missing units once in this
            # group without a new VI revision or replaying verified WAVs.
            for _ in range(2 if retry_missing else 1):
                missing = []
                for cue in pending:
                    if should_yield():
                        return tuple(receipts), True
                    try:
                        present = self.wav_store.recover_local_attempt(cue)
                        if present is None:
                            if failures.get(cue.tts_key, 0) >= 2:
                                continue
                            began = monotonic()
                            prepare = getattr(self.tts, "prepare", None)
                            if callable(prepare):
                                prepare()
                            stream = (self.tts.stream(cue) if selected == self.voice_id
                                      else self.tts.stream(cue, voice_id=selected))
                            present, created = self.wav_store.synthesize(cue, stream)
                            if created:
                                self._note("VOICEOVER_WAV_COMMITTED",
                                    media_key=revision.media_key,
                                    source_sha256=revision.source_sha256,
                                    voice_id=selected, cue_number=cue.number,
                                    start_ms=cue.start_ms, end_ms=cue.end_ms,
                                    duration_ms=present.duration_ms,
                                    build_ms=round((monotonic()-began)*1000),
                                    epoch_ms=time_ns() // 1_000_000,
                                    version=revision.version, revision_sha256=revision.sha256,
                                    at_ms=at_ms)
                        failures.pop(cue.tts_key, None)
                    except Exception as exc:
                        failures[cue.tts_key] = failures.get(cue.tts_key, 0) + 1
                        self._note("VOICEOVER_CUE_FAILED_" + type(exc).__name__.upper())
                        if failures[cue.tts_key] < 2:
                            missing.append(cue)
                        continue
                    if self.on_audio_ready is not None:
                        try:
                            if selected == self.voice_id:
                                self.on_audio_ready(revision, cue, present)
                            else:
                                self.on_audio_ready(revision, cue, present, voice_id=selected)
                        except Exception:
                            self._note("VOICEOVER_AUDIO_REGISTRATION_FAILED")
                            missing.append(cue)
                            continue
                    receipts.append(present)
                if not missing:
                    break
                pending = tuple(missing)
        if len(receipts) != len(full.new_cues):
            self._note("VOICEOVER_COVERAGE_PARTIAL")
        return tuple(receipts), False

    def _note(self, code: str, **context: object) -> None:
        if self.status is not None:
            try:
                self.status(code, **context)
            except Exception:
                pass
