"""Owner-local, resumable EN SRT/VTT -> provider gateway -> VI SRT/VTT.

This is a library worker, NOT an implicit service. A previously matched and
authorized source is required. It is started only by an explicitly opted-in
P2/P4 owner gateway or by an authorized local caller. Each completed batch
is persisted before delivery; uncertain provider calls NEVER auto-retry.

Private state can contain translated dialogue; it MUST be placed outside the
public repository in an owner-ACL-protected directory. No secrets are logged.
"""
from __future__ import annotations

from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import ExitStack
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
from stat import S_ISDIR, S_ISREG
from time import monotonic
from threading import Event
from typing import Callable, Mapping

from assumed_source_handoff import AssumedEnglishSubtitle
from cue_pipeline import apply_translations, parse_cues
from lean120_api import ModelProfile
from translator_gateway import (AgyReturnedInvalidStructure, Runner, _prompt, preflight_provider, provider_enabled,
                                quota_process_context, translate_window)
from progressive_handoff import ProgressiveSubtitleSession, SubtitleRevision, TranslationWindow

_SAFE_JOB = re.compile(r"[0-9a-f]{64}\Z")


def _json_bytes(value: object) -> bytes:
    return json.dumps(value, sort_keys=True, ensure_ascii=False,
                      separators=(",", ":")).encode("utf-8")


def _write_new_synced(path: Path, payload: bytes) -> None:
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(payload)
        f.flush()
        os.fsync(f.fileno())


def _commit_new(path: Path, data: bytes) -> None:
    """Never replace another artifact or a previously committed batch."""
    temporary = path.with_name(path.name + "." + secrets.token_hex(8) + ".tmp")
    try:
        _write_new_synced(temporary, data)
        # With the per-job exclusive lock, destination cannot be created by
        # another cooperative worker. Use hard link to enforce no-clobber even
        # against a second process; the same directory is one filesystem.
        os.link(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def _job_fingerprint(handoff: AssumedEnglishSubtitle,
                     profile: ModelProfile, glossary: Mapping[str, str]) -> str:
    descriptor = {
        "schema": "TTV-P2-AUTO-LEAN120-JOB-V1",
        "media_key": handoff.media_key,
        "source_sha256": handoff.source_sha256,
        "fmt": handoff.fmt,
        "provider": profile.provider,
        "model": profile.model,
        "thinking_level": profile.thinking_level,
        "glossary": dict(glossary),
    }
    if handoff.source_language != "en":
        descriptor["source_language"] = handoff.source_language
    return hashlib.sha256(_json_bytes(descriptor)).hexdigest()


_EXECUTION_ROUTE_NAME = "execution-route.json"
_EXECUTION_ROUTE_SCHEMA = "TTV-P2-LEAN120-EXECUTION-ROUTE-V1"
_EXECUTION_ANCHOR_NAME = "execution-route-anchor.json"
_EXECUTION_ANCHOR_SCHEMA = "TTV-P2-LEAN120-EXECUTION-ANCHOR-V1"


def _read_canonical_job_record(path: Path) -> tuple[dict, bytes] | None:
    if path.is_symlink():
        raise ValueError
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not S_ISREG(info.st_mode) or not 0 < info.st_size <= 1024:
        raise ValueError
    with path.open("rb") as f:
        raw = f.read(1025)
    row = json.loads(raw)
    if len(raw) > 1024 or not isinstance(row, dict) or raw != _json_bytes(row):
        raise ValueError
    return row, raw


def _read_execution_route(folder: Path, digest: str) -> ModelProfile | None:
    """Read durable execution provenance only before a new effect.

    Absence of both records is legacy. Either missing record or any changed
    route fails closed, even after restart. The anchor is independent of the
    route file's presence and binds its exact canonical bytes to this job.
    A producer must publish anchor first, then route, under this job's lock.
    """
    try:
        route = _read_canonical_job_record(folder / _EXECUTION_ROUTE_NAME)
        anchor = _read_canonical_job_record(folder / _EXECUTION_ANCHOR_NAME)
        if route is None and anchor is None:
            return None
        if route is None or anchor is None:
            raise ValueError
        row, route_bytes = route
        witness, _ = anchor
        if (set(row) != {"schema", "job", "provider", "model", "thinking_level"}
                or row["schema"] != _EXECUTION_ROUTE_SCHEMA or row["job"] != digest
                or any(type(row[key]) is not str for key in ("provider", "model", "thinking_level"))
                or witness != {"schema": _EXECUTION_ANCHOR_SCHEMA, "job": digest,
                               "route_sha256": hashlib.sha256(route_bytes).hexdigest()}):
            raise ValueError
    except (OSError, ValueError, TypeError, RecursionError):
        raise ValueError("AUTO_LEAN120_EXECUTION_ROUTE_UNVERIFIED") from None
    return ModelProfile(row["provider"], row["model"], row["thinking_level"])


_NEON_PROFILE = ModelProfile("antigravity", "gemini-4-neon-low", "low")
_SONNET_PROFILE = ModelProfile("antigravity", "claude-sonnet-5-5-medium", "medium")


def _attended_pinned_profile(folder: Path, selected_profile: ModelProfile,
                             decision: _AttendedWindowReplacement) -> ModelProfile:
    """Existing anchored pin only; the attended path never selects a route."""
    pin = _read_execution_route(folder, decision.job)
    route_file = folder / _EXECUTION_ROUTE_NAME
    if (selected_profile != _NEON_PROFILE or pin not in (_NEON_PROFILE, _SONNET_PROFILE)
            or pin.model != decision.model or
            hashlib.sha256(route_file.read_bytes()).hexdigest() != decision.route_sha256):
        raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_ROUTE_MISMATCH")
    return pin


def quota_choice(context):
    # The optional probe module is only required when the feature is enabled.
    from antigravity_quota import quota_choice as read_choice
    return read_choice(context)


def _require_no_alternate_job(state_root, source, profile, glossary):
    # This is a conservative conflict check, not a cross-profile lock.
    # There must be one Owner process with an immutable configured profile,
    # and rollback must retain that profile and use R0.1 or newer.
    other = _SONNET_PROFILE if profile == _NEON_PROFILE else _NEON_PROFILE
    alternate = state_root / _job_fingerprint(source, other, glossary)
    try:
        mode = alternate.lstat().st_mode
        if alternate.is_symlink() or not S_ISDIR(mode) or any(alternate.iterdir()):
            raise ValueError("AUTO_LEAN120_PROFILE_STATE_AMBIGUOUS")
    except FileNotFoundError:
        return


def _pin_execution_route(folder, digest, execution_profile):
    raw = _json_bytes({
        "schema": _EXECUTION_ROUTE_SCHEMA, "job": digest,
        "provider": execution_profile.provider, "model": execution_profile.model,
        "thinking_level": execution_profile.thinking_level,
    })
    # A crash after the anchor alone is a durable no-new-effect HOLD. Never
    # repair the singleton implicitly or publish any marker before the pair.
    _commit_new(folder / _EXECUTION_ANCHOR_NAME, _json_bytes({
        "schema": _EXECUTION_ANCHOR_SCHEMA, "job": digest,
        "route_sha256": hashlib.sha256(raw).hexdigest(),
    }))
    _commit_new(folder / _EXECUTION_ROUTE_NAME, raw)


RETRYABLE_PREFLIGHT_REASONS = frozenset({
    "AGY_OWNER_HOME_UNAVAILABLE",
    "AGY_CLI_NOT_INSTALLED_FOR_OWNER",
    "AGY_ACCOUNT_SETTINGS_UNREADABLE",
    "AGY_ACCOUNT_SETTINGS_INVALID",
    "AGY_ACCOUNT_REQUIRED_API_KEY_MODE_REFUSED",
    "AGY_PERSONAL_ACCOUNT_MODE_REQUIRED",
    "AGY_APP_ACCOUNT_SETTINGS_UNREADABLE",
    "AGY_APP_ACCOUNT_SETTINGS_INVALID",
    "AGY_ACCOUNT_REQUIRED_ADC_MODE_REFUSED",
})


class Lean120PreflightUnavailable(ValueError):
    """Local admission failed before this invocation claimed new provider work."""


@dataclass(frozen=True)
class _AttendedWindowReplacement:
    """Internal handoff after the existing Owner-local custody validates evidence."""

    event_id: str
    job: str
    window: int
    source_sha256: str
    model: str
    trace_sha256: str
    event_sha256: str
    claim_sha256: str
    inflight_sha256: str
    route_sha256: str
    cue_ids_sha256: str


class AutomaticLean120Worker:
    """Close EN -> verified progressive VI -> private output + P4 callback.

    No implicit source discovery, network, model call or service startup.
    Inject a fake provider runner for CI; no direct model HTTP transport.
    """

    def __init__(self, *, state_root: Path, profile: ModelProfile,
                 glossary: Mapping[str, str],
                 runner: Runner | None = None,
                 first_window_cues: int | None = None,
                 parallel_batches: int = 1,
                 preserve_hydrogen_jobs: bool = False,
                 quota_route_enabled: bool = False,
                 provider_trace: Callable[..., object] | None = None) -> None:
        if not isinstance(state_root, Path) or not state_root.is_absolute():
            raise ValueError("AUTO_LEAN120_ABSOLUTE_PRIVATE_STATE_REQUIRED")
        if not provider_enabled(profile.provider):
            raise ValueError("AUTO_LEAN120_PROVIDER_NOT_ENABLED")
        if not isinstance(glossary, Mapping):
            raise ValueError("LEAN120_GLOSSARY_INVALID")
        if runner is not None and not callable(runner):
            raise ValueError("AUTO_LEAN120_RUNNER_INVALID")
        if first_window_cues is not None and (
                type(first_window_cues) is not int
                or not 1 <= first_window_cues <= 120):
            raise ValueError("AUTO_LEAN120_FIRST_WINDOW_CUE_LIMIT_INVALID")
        if type(parallel_batches) is not int or not 1 <= parallel_batches <= 3:
            raise ValueError("AUTO_LEAN120_PARALLEL_LIMIT_INVALID")
        if type(preserve_hydrogen_jobs) is not bool:
            raise ValueError("AUTO_LEAN120_PROFILE_REUSE_FLAG_INVALID")
        if provider_trace is not None and not callable(provider_trace):
            raise ValueError("AUTO_LEAN120_TRACE_INVALID")
        if type(quota_route_enabled) is not bool:
            raise ValueError("AUTO_LEAN120_QUOTA_ROUTE_FLAG_INVALID")
        # Source-only capability. No native Owner entry point enables it.
        self.quota_route_enabled = quota_route_enabled
        self.provider_trace = provider_trace
        # One volatile measurement from the existing provider attempt, never
        # restored as an effect receipt or used to authorize another attempt.
        self.last_provider_window = None
        self.preserve_hydrogen_jobs = preserve_hydrogen_jobs
        self.parallel_batches = parallel_batches
        self.state_root = state_root
        self.profile = profile
        self.glossary = dict(glossary)
        self.runner = runner
        self.first_window_cues = first_window_cues

    def profile_for_source(self, source: AssumedEnglishSubtitle) -> ModelProfile:
        """Keep the original profile for an existing exact-source job.

        No migration, copying, mixing models or replay of uncertain work.
        The Owner opts into compatibility across approved translation profiles;
        other callers retain deliberate isolated-profile benchmarking semantics.
        """
        high = ModelProfile("antigravity", "gemini-4-hydrogen-high", "high")
        low = ModelProfile("antigravity", "gemini-4-hydrogen-low", "low")
        medium = ModelProfile("antigravity", "gemini-4-hydrogen-medium", "medium")
        neon = ModelProfile("antigravity", "gemini-4-neon-low", "low")
        compatible = (high, low, medium, neon)
        if not self.preserve_hydrogen_jobs or self.profile not in compatible:
            return self.profile
        existing = []
        for profile in compatible:
            folder = self.state_root / _job_fingerprint(source, profile, self.glossary)
            if folder.is_symlink() or (folder.exists() and not folder.is_dir()):
                raise ValueError("AUTO_LEAN120_PROFILE_STATE_INVALID")
            if folder.is_dir():
                existing.append(profile)
        if len(existing) > 1:
            raise ValueError("AUTO_LEAN120_PROFILE_STATE_AMBIGUOUS")
        return existing[0] if existing else self.profile

    def job_fingerprint(self, source: AssumedEnglishSubtitle) -> str:
        return _job_fingerprint(source, self.profile_for_source(source), self.glossary)

    def progressive_session(self, source: AssumedEnglishSubtitle, *,
                            embedded_continuation: bool = False
                            ) -> ProgressiveSubtitleSession:
        """Use the configured layout for new jobs, preserve 20/50/120 layouts.

        The fingerprint stays unchanged. A durable first checkpoint or retained
        result identifies the exact first-window IDs, never merely its length.
        An inflight marker without a result remains unknown and is not replayed.
        """
        def plan(limit):
            return ProgressiveSubtitleSession(
                source.source_bytes, source.fmt, source.media_key,
                first_window_cues=limit)

        initial_limit = None if embedded_continuation else self.first_window_cues
        session = plan(initial_limit)
        folder = self.state_root / self.job_fingerprint(source)
        first = folder / "batch-0001.json"
        inflight = folder / "batch-0001.inflight"
        ready = folder / "result-0001.json"
        if any(p.is_symlink() for p in (first, inflight, ready)):
            raise ValueError("AUTO_LEAN120_WINDOW_PLAN_UNVERIFIED")
        if not first.exists():
            if inflight.exists():
                if not ready.is_file():
                    # Preserve the historical reason for callers using the
                    # original 120-first default, without permitting replay.
                    if self.first_window_cues is None:
                        raise ValueError("AUTO_LEAN120_UNCERTAIN_BATCH_MANUAL_RECONCILE")
                    raise ValueError("AUTO_LEAN120_WINDOW_PLAN_UNCERTAIN")
                first = ready
            elif ready.exists():
                raise ValueError("AUTO_LEAN120_WINDOW_PLAN_UNVERIFIED")
            else:
                return session
        try:
            if not first.is_file() or not 0 < first.stat().st_size <= 256 * 1024:
                raise ValueError("INVALID")
            record = json.loads(first.read_bytes())
            rows = record["translations"]
            if (not isinstance(rows, list) or not rows
                    or any(not isinstance(row, dict)
                           or type(row.get("id")) is not int for row in rows)):
                raise ValueError("INVALID")
            ids = tuple(row["id"] for row in rows)
        except (OSError, ValueError, UnicodeError, TypeError, KeyError):
            raise ValueError("AUTO_LEAN120_WINDOW_PLAN_UNVERIFIED") from None
        # Layouts can coincide for short or character-limited sources.
        # If their first IDs match, the subsequent 120-cue windows coincide.
        # Full record/job/digest validation remains in run() and R2 restore.
        if ids == session.windows[0].ids:
            return session
        for limit in (20, 50, None):
            if limit == initial_limit:
                continue
            prior = plan(limit)
            if ids == prior.windows[0].ids:
                return prior
        raise ValueError("AUTO_LEAN120_WINDOW_PLAN_UNVERIFIED")

    def run_embedded_segment(self, handoff: AssumedEnglishSubtitle, *,
                             continuation: bool,
                             first_segment: AssumedEnglishSubtitle | None = None,
                             on_revision: Callable[[SubtitleRevision], object] | None = None,
                             capture_next: Callable[[], object] | None = None,
                             capture_done: Event | None = None
                             ) -> SubtitleRevision:
        """Existing worker, separate segment job; no ordinary-prefix callback.

        The first embedded segment is already limited to 20 cues by its
        durable plan. Subsequent segments use the ordinary 120/char budget.
        R2's normal per-film callback must not publish segment-local SRTs.
        """
        if type(continuation) is not bool:
            raise ValueError("AUTO_LEAN120_EMBEDDED_LAYOUT_INVALID")
        # The first segment's existing immutable execution-route pair is
        # authoritative for the capture. Do not run the quota chooser on a
        # continuation; old captures without a pair retain the legacy route.
        inherited = None
        if first_segment is not None:
            if not continuation or not isinstance(first_segment, AssumedEnglishSubtitle):
                raise ValueError("AUTO_LEAN120_EMBEDDED_LAYOUT_INVALID")
            # Segment media keys are different by design. The smart-seek
            # caller validates both plans against the same capture index.
            if (first_segment.media_key == handoff.media_key
                    or first_segment.source_language != handoff.source_language):
                raise ValueError("AUTO_LEAN120_EMBEDDED_LAYOUT_INVALID")
            first_job = self.job_fingerprint(first_segment)
            first_folder = self.state_root / first_job
            if not first_folder.is_dir() or first_folder.is_symlink():
                raise ValueError("AUTO_LEAN120_EXECUTION_ROUTE_UNVERIFIED")
            inherited = _read_execution_route(first_folder, first_job)
        return AutomaticLean120Worker.run(
            self, handoff, on_revision=on_revision,
            embedded_continuation=continuation, capture_next=capture_next,
            capture_done=capture_done, _quota_route_for_run=not continuation,
            _inherited_route=inherited)

    def run(self, handoff: AssumedEnglishSubtitle, *,
            on_revision: Callable[[SubtitleRevision], object] | None = None,
            max_new_windows: int | None = None,
            embedded_continuation: bool = False,
            capture_next: Callable[[], object] | None = None,
            capture_done: Event | None = None,
            _quota_route_for_run: bool = True,
            _inherited_route: ModelProfile | None = None,
            _attended_replacement: _AttendedWindowReplacement | None = None,
            ) -> SubtitleRevision:
        if capture_next is not None and not callable(capture_next):
            raise ValueError("AUTO_LEAN120_CAPTURE_CALLBACK_INVALID")
        if capture_done is not None and (not isinstance(capture_done, Event) or capture_next is None):
            raise ValueError("AUTO_LEAN120_CAPTURE_SIGNAL_INVALID")
        # Explicit first-window-only pilot mode; default behavior still
        # completes the entire film. Rerunning this pilot never advances
        # beyond batch one, even when its checkpoint already exists.
        if max_new_windows is not None and (
                type(max_new_windows) is not int or max_new_windows != 1):
            raise ValueError("AUTO_LEAN120_PILOT_WINDOW_LIMIT_INVALID")
        if (not isinstance(handoff, AssumedEnglishSubtitle) or
                handoff.source_status != (
                    "ASSUMED_MATCHED_EN_TIMED_TEXT" if handoff.source_language == "en"
                    else "ASSUMED_MATCHED_TIMED_TEXT")):
            raise ValueError("AUTO_LEAN120_AUTHORIZED_EN_HANDOFF_REQUIRED")
        source = AssumedEnglishSubtitle.from_supplied(
            media_key=handoff.media_key, fmt=handoff.fmt,
            source_bytes=handoff.source_bytes, source_language=handoff.source_language)
        if (source.source_sha256 != handoff.source_sha256 or
            source.cue_count != handoff.cue_count):
            raise ValueError("AUTO_LEAN120_SOURCE_CHANGED")
        selected_profile = self.profile_for_source(source)
        session = self.progressive_session(source,
            embedded_continuation=embedded_continuation)
        # Validate ALL windows and the configured glossary BEFORE any on-disk
        # in-flight marker or potentially billable call.
        language_args = ({"source_language": source.source_language}
                         if source.source_language != "en" else {})
        for window in session.windows:
            _prompt(window, self.glossary, **language_args)
        digest = _job_fingerprint(source, selected_profile, self.glossary)
        if self.job_fingerprint(source) != digest:
            raise ValueError("AUTO_LEAN120_PROFILE_STATE_CHANGED")
        if not _SAFE_JOB.fullmatch(digest):
            raise ValueError("AUTO_LEAN120_JOB_KEY_INVALID")
        # Other films own independent checkpoint/lock namespaces. Their
        # active or uncertain batches must never prevent B from starting.
        # This EXACT job remains protected by its own active.lock and
        # batch-XXXX.inflight checks below, so no ambiguous batch is replayed.
        folder = self.state_root / digest
        attended = _attended_replacement
        if attended is not None and (
                type(attended) is not _AttendedWindowReplacement or
                attended.job != digest or attended.source_sha256 != source.source_sha256 or
                type(attended.window) is not int or not 1 <= attended.window <= len(session.windows) or
                len(session.windows[attended.window - 1].ids) != 120 or
                hashlib.sha256(_json_bytes(session.windows[attended.window - 1].ids)).hexdigest()
                    != attended.cue_ids_sha256 or
                not folder.is_dir() or folder.is_symlink() or
                on_revision is not None or max_new_windows is not None or
                embedded_continuation or capture_next is not None or _inherited_route is not None):
            raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_SCOPE_MISMATCH")
        if self.quota_route_enabled and folder.is_symlink():
            raise ValueError("AUTO_LEAN120_PROFILE_STATE_INVALID")
        opted_in = ((_quota_route_for_run or _inherited_route is not None) and self.quota_route_enabled
                    and self.profile == _NEON_PROFILE)
        explicit_owner_sonnet = (selected_profile == _SONNET_PROFILE
                                 and (self.quota_route_enabled or self.preserve_hydrogen_jobs))
        if not folder.exists() and (
                (opted_in and selected_profile == _NEON_PROFILE) or explicit_owner_sonnet):
            _require_no_alternate_job(self.state_root, source, selected_profile, self.glossary)
        self.state_root.mkdir(mode=0o700, parents=True, exist_ok=True)
        folder.mkdir(mode=0o700, exist_ok=True)
        # An owner-acknowledged, unknown-effect batch is never silently
        # recreated. A separate, explicitly authorized job may proceed after
        # the old marker is preserved in owner-private quarantine.
        if any(folder.glob("batch-*.abandoned.json")):
            raise ValueError("AUTO_LEAN120_ABANDONED_JOB_HOLD")
        lock = folder / "active.lock"
        # An existing/stale lock is deliberately NOT broken or auto-replayed.
        _write_new_synced(lock, b"TTV-P2-LOCK-V1\n")
        # First cue window is always prioritized alone. Later windows may run
        # concurrently; each independently durable result is stored before
        # returning to the ordered commit loop. P4 sees only contiguous revisions.
        futures: dict[int, Future[dict[int, str]]] = {}
        pool = None
        capture_future = None
        preflight_done = False
        route_context = None
        execution_profile = selected_profile
        route_resources = ExitStack()

        def ensure_new_provider(version: int) -> None:
            # Called only by the ordered coordinator, before any new batch
            # marker or parallel submission. Retained results are read offline.
            nonlocal preflight_done, route_context, execution_profile
            if ((folder / f"batch-{version:04d}.inflight").exists()
                    or (folder / f"result-{version:04d}.json").exists()):
                return
            pin = _read_execution_route(folder, digest)
            if pin is not None and pin != selected_profile and not (
                    opted_in and selected_profile == _NEON_PROFILE and pin == _SONNET_PROFILE):
                raise ValueError("AUTO_LEAN120_EXECUTION_ROUTE_UNSUPPORTED")
            if preflight_done:
                if ((route_context is not None or pin is not None)
                        and pin != execution_profile):
                    raise ValueError("AUTO_LEAN120_EXECUTION_ROUTE_UNVERIFIED")
                if route_context is not None:
                    route_context.validate()
                return
            # Only the initial, empty, exact Neon job may acquire a new pin.
            # Existing/legacy partial jobs remain on their original profile.
            fresh = version == 1 and all(p == lock for p in folder.iterdir())
            use_quota_context = opted_in and selected_profile == _NEON_PROFILE and (
                pin is not None or fresh)
            if (explicit_owner_sonnet
                    or (selected_profile == _NEON_PROFILE and (opted_in or pin is not None))):
                _require_no_alternate_job(self.state_root, source, selected_profile, self.glossary)
            if _inherited_route is not None:
                if (not opted_in or selected_profile != _NEON_PROFILE
                        or _inherited_route not in (_NEON_PROFILE, _SONNET_PROFILE)
                        or (pin is None and not fresh)
                        or (pin is not None and pin != _inherited_route)):
                    raise ValueError("AUTO_LEAN120_EXECUTION_ROUTE_UNVERIFIED")
            if use_quota_context:
                route_context = route_resources.enter_context(quota_process_context())
                if pin is None:
                    choice = (_inherited_route.model if _inherited_route is not None
                              else quota_choice(route_context))
                    if choice == "BOTH_EXHAUSTED":
                        raise ValueError("AUTO_LEAN120_BOTH_MODEL_GROUPS_EXHAUSTED")
                    if choice == "PRIMARY_EXHAUSTED_ALTERNATE_UNVERIFIED":
                        raise ValueError("AUTO_LEAN120_ALTERNATE_QUOTA_UNVERIFIED")
                    # An ordinary missing/stale metadata view does not make
                    # the user's default Gemini unavailable. No Sonnet guess.
                    pin = _SONNET_PROFILE if choice == _SONNET_PROFILE.model else _NEON_PROFILE
                    route_context.validate()
                    _pin_execution_route(folder, digest, pin)
                else:
                    route_context.validate()
                execution_profile = pin
                preflight_done = True
                return
            if self.runner is not None:
                return
            try:
                preflight_provider(selected_profile)
            except ValueError as exc:
                if (len(exc.args) == 1 and isinstance(exc.args[0], str)
                        and exc.args[0] in RETRYABLE_PREFLIGHT_REASONS):
                    raise Lean120PreflightUnavailable(exc.args[0]) from None
                raise
            preflight_done = True

        def provider(window: TranslationWindow) -> dict[int, str]:
            started = monotonic()
            outcome = "ERROR"
            def trace(stage, **extra):
                if self.provider_trace is not None:
                    try:
                        self.provider_trace(stage, job=digest, window=window.number,
                            model=execution_profile.model, cues=len(window.ids),
                            chars=sum(len(c.text) for c in window.target), **extra)
                    except Exception:
                        # Diagnostics cannot change provider/checkpoint custody.
                        pass
            trace("P2_AGY_WINDOW_START")
            try:
                kwargs = dict(language_args)
                if route_context is not None:
                    kwargs["quota_context"] = route_context
                if self.runner is not None:
                    kwargs["runner"] = self.runner
                result = translate_window(window, execution_profile, glossary=self.glossary, **kwargs)
                outcome = "RESULT_RETURNED"
                self.last_provider_window = (digest, len(window.ids),
                    sum(len(c.text) for c in window.target),
                    round((monotonic()-started)*1000), monotonic())
                return result
            finally:
                trace("P2_AGY_WINDOW_END", elapsed_ms=round((monotonic()-started)*1000),
                      outcome=outcome)

        def translated_result(window: TranslationWindow, *, retained_only: bool = False) -> dict[int, str]:
            nonlocal capture_future, route_context, execution_profile
            version = window.number
            inflight = folder / f"batch-{version:04d}.inflight"
            ready = folder / f"result-{version:04d}.json"
            terminal = folder / f"batch-{version:04d}.returned-invalid.json"
            replacement = folder / f"batch-{version:04d}.replacement.json"
            if ready.exists():
                if attended is not None and version == attended.window:
                    raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_STATE_CHANGED")
                if not inflight.is_file() or ready.is_symlink() or not ready.is_file() or not 0 < ready.stat().st_size <= 256 * 1024:
                    raise ValueError("AUTO_LEAN120_PARALLEL_RESULT_INVALID")
                data = json.loads(ready.read_bytes())
                if (not isinstance(data, dict) or
                        set(data) != {"schema", "job", "version", "translations", "sha256"} or
                        data["schema"] != "TTV-P2-LEAN120-RESULT-V1" or
                        data["job"] != digest or type(data["version"]) is not int or
                        data["version"] != version or
                        not isinstance(data["translations"], list) or
                        len(data["translations"]) != len(window.ids) or
                        hashlib.sha256(_json_bytes(data["translations"])).hexdigest() != data["sha256"]):
                    raise ValueError("AUTO_LEAN120_PARALLEL_RESULT_INVALID")
                translations = {}
                for row, expected in zip(data["translations"], window.ids):
                    if (not isinstance(row, dict) or set(row) != {"id", "vi"} or
                            type(row["id"]) is not int or row["id"] != expected or
                            not isinstance(row["vi"], str)):
                        raise ValueError("AUTO_LEAN120_PARALLEL_RESULT_INVALID")
                    translations[expected] = row["vi"]
                apply_translations(window.target, {str(k): v for k, v in translations.items()})
                return translations
            if retained_only:
                raise ValueError("AUTO_LEAN120_ATTENDED_READY_RESULT_REQUIRED")
            if attended is not None:
                if (version != attended.window or not inflight.is_file() or inflight.is_symlink()
                        or inflight.stat().st_size > 1024 or ready.is_symlink()
                        or any(p.exists() or p.is_symlink() for p in (terminal, replacement))):
                    raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_STATE_CHANGED")
                claim = inflight.read_bytes()
                if (hashlib.sha256(claim).hexdigest() != attended.inflight_sha256
                        or json.loads(claim) != {"schema": "TTV-P2-INFLIGHT-V1",
                                                  "job": digest, "version": version}):
                    raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_CLAIM_MISMATCH")
                # The original anchored pin is the route evidence. Use the
                # existing no-credits context without the fresh-route selector.
                pin = _attended_pinned_profile(folder, selected_profile, attended)
                route_context = route_resources.enter_context(quota_process_context())
                route_context.validate()
                execution_profile = pin
                failure = _json_bytes({
                    "schema": "TTV-P2-ATTENDED-RETURNED-UNUSABLE-V1",
                    "job": digest, "version": version, "event_id": attended.event_id,
                    "source_sha256": source.source_sha256, "cue_ids": window.ids,
                    "provider": execution_profile.provider, "model": execution_profile.model,
                    "thinking_level": execution_profile.thinking_level,
                    "route_sha256": attended.route_sha256,
                    "cue_ids_sha256": attended.cue_ids_sha256,
                    "original_claim": json.loads(claim),
                    "original_claim_sha256": attended.inflight_sha256,
                    "blocked_event_sha256": attended.event_sha256,
                    "owner_claim_sha256": attended.claim_sha256,
                    "trace_sha256": attended.trace_sha256,
                    "raw_original_terminal_retained": False,
                })
                _write_new_synced(terminal, failure)
                _write_new_synced(replacement, _json_bytes({
                    "schema": "TTV-P2-REPLACEMENT-V1", "job": digest,
                    "version": version, "attempt": 2,
                    "original_failure_sha256": hashlib.sha256(failure).hexdigest(),
                }))
                checkpoint = folder / f"batch-{version:04d}.json"
                if (inflight.is_symlink() or inflight.read_bytes() != claim
                        or any(p.exists() or p.is_symlink() for p in (ready, checkpoint))):
                    raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_STATE_CHANGED")
                if _attended_pinned_profile(folder, selected_profile, attended) != pin:
                    raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_ROUTE_MISMATCH")
                translations = provider(window)  # No automatic fallback in the attended mode.
                rows = [{"id": i, "vi": translations[i]} for i in window.ids]
                _commit_new(ready, _json_bytes({
                    "schema": "TTV-P2-LEAN120-RESULT-V1", "job": digest, "version": version,
                    "translations": rows, "sha256": hashlib.sha256(_json_bytes(rows)).hexdigest(),
                }))
                return translations
            if any(p.exists() or p.is_symlink() for p in (inflight, terminal, replacement)):
                raise ValueError("AUTO_LEAN120_UNCERTAIN_BATCH_MANUAL_RECONCILE")
            original_claim = _json_bytes({
                "schema": "TTV-P2-INFLIGHT-V1", "job": digest, "version": version})
            _write_new_synced(inflight, original_claim)
            # Existing pool only: fresh single-window job, immutable source lookahead.
            if (capture_next is not None and pool is not None and len(session.windows) == 1
                    and capture_future is None):
                try:
                    capture_future = pool.submit(capture_next)
                except RuntimeError:
                    # Optional source capture cannot strand an admitted
                    # provider marker. Resume source capture next Owner step.
                    if self.provider_trace is not None:
                        try:
                            self.provider_trace("P2_EMBEDDED_CAPTURE_SUBMIT_UNAVAILABLE",
                                                job=digest)
                        except Exception:
                            pass
            try:
                try:
                    translations = provider(window)
                except AgyReturnedInvalidStructure as exc:
                    # Diagnostic only; no new translation effect on ordinary requests.
                    if exc.prompt_sha256 is not None and exc.stdout_sha256 is not None:
                        _write_new_synced(folder / f"batch-{version:04d}.terminal.json", _json_bytes({
                            "schema": "TTV-P2-RETURNED-INVALID-V1", "job": digest,
                            "version": version, "source_sha256": source.source_sha256,
                            "cue_ids": window.ids, "model": execution_profile.model,
                            "original_claim_sha256": hashlib.sha256(original_claim).hexdigest(),
                            "prompt_sha256": exc.prompt_sha256, "stdout_sha256": exc.stdout_sha256,
                            "field_kind": exc.kind,
                        }))
                    raise
            finally:
                if capture_done is not None:
                    capture_done.set()
            rows = [{"id": i, "vi": translations[i]} for i in window.ids]
            _commit_new(ready, _json_bytes({
                "schema": "TTV-P2-LEAN120-RESULT-V1", "job": digest, "version": version,
                "translations": rows, "sha256": hashlib.sha256(_json_bytes(rows)).hexdigest(),
            }))
            return translations

        try:
            attended_end = None
            if attended is not None:
                target = attended.window
                for path in (folder / f"batch-{target:04d}.json", folder / f"result-{target:04d}.json"):
                    if path.exists() or path.is_symlink():
                        raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_STATE_CHANGED")
                attended_end = target
                # At most the remaining two windows in the original bounded
                # parallel group, read and checked offline before any call.
                for pending in session.windows[target:target + 2]:
                    candidate = folder / f"result-{pending.number:04d}.json"
                    if candidate.is_symlink():
                        raise ValueError("AUTO_LEAN120_ATTENDED_REPLACEMENT_STATE_CHANGED")
                    if not candidate.exists():
                        break
                    translated_result(pending, retained_only=True)
                    attended_end = pending.number
            if attended is None and self.parallel_batches > 1 and max_new_windows is None:
                pool = ThreadPoolExecutor(max_workers=self.parallel_batches)
            for window in session.windows:
                # Pilot means the FIRST window of this source across ALL
                # invocations, not one fresh API call on every rerun.
                # Re-running the same pilot must never advance to batch 2.
                if max_new_windows is not None and window.number > max_new_windows:
                    break
                version = window.number
                if attended_end is not None and version > attended_end:
                    break
                checkpoint = folder / f"batch-{version:04d}.json"
                inflight = folder / f"batch-{version:04d}.inflight"
                if checkpoint.is_file():
                    data = json.loads(checkpoint.read_bytes())
                    if (not isinstance(data, dict) or
                        set(data) != {"schema", "job", "version", "translations", "payload_sha256"} or
                        data["schema"] != "TTV-P2-LEAN120-CHECKPOINT-V1" or
                        data["job"] != digest or type(data["version"]) is not int or
                        data["version"] != version or
                        not isinstance(data["translations"], list) or
                        len(data["translations"]) != len(window.ids)):
                        raise ValueError("AUTO_LEAN120_CHECKPOINT_INVALID")
                    translations: dict[int, str] = {}
                    for item, expected in zip(data["translations"], window.ids):
                        if (not isinstance(item, dict) or set(item) != {"id", "vi"} or
                            type(item["id"]) is not int or item["id"] != expected or
                            not isinstance(item["vi"], str)):
                            raise ValueError("AUTO_LEAN120_CHECKPOINT_INVALID")
                        translations[expected] = item["vi"]
                    revision = session.commit(
                        window, translations, expected_version=version - 1,
                        source_sha256=source.source_sha256, media_key=source.media_key)
                    if revision.sha256 != data["payload_sha256"]:
                        raise ValueError("AUTO_LEAN120_CHECKPOINT_DIGEST_MISMATCH")
                    # A crash after committing the checkpoint but before
                    # deleting its in-flight marker is fully recoverable.
                    inflight.unlink(missing_ok=True)
                else:
                    if attended is not None:
                        if version < attended.window:
                            raise ValueError("AUTO_LEAN120_ATTENDED_PRIOR_CHECKPOINT_REQUIRED")
                        translations = translated_result(window, retained_only=version > attended.window)
                    elif version == 1 or pool is None:
                        # First window stays serial, but uses the same durable
                        # result-before-checkpoint path as all later windows.
                        ensure_new_provider(version)
                        translations = translated_result(window)
                    else:
                        if version not in futures:
                            # Submit at most one bounded group. Stop admission
                            # at any pre-existing ambiguous effect or checkpoint.
                            for planned in session.windows[version - 1:version - 1 + self.parallel_batches]:
                                n = planned.number
                                cp = folder / f"batch-{n:04d}.json"
                                marker = folder / f"batch-{n:04d}.inflight"
                                ready = folder / f"result-{n:04d}.json"
                                if cp.exists() or (marker.exists() and not ready.is_file()):
                                    break
                                ensure_new_provider(n)
                                futures[n] = pool.submit(translated_result, planned)
                            if version not in futures:
                                raise ValueError("AUTO_LEAN120_UNCERTAIN_BATCH_MANUAL_RECONCILE")
                        translations = futures.pop(version).result()
                    revision = session.commit(
                        window, translations, expected_version=version - 1,
                        source_sha256=source.source_sha256, media_key=source.media_key)
                    _commit_new(checkpoint, _json_bytes({
                        "schema": "TTV-P2-LEAN120-CHECKPOINT-V1",
                        "job": digest, "version": version,
                        "translations": [
                            {"id": i, "vi": translations[i]} for i in window.ids
                        ],
                        "payload_sha256": revision.sha256,
                    }))
                    inflight.unlink()
                # A committed checkpoint is authoritative even if cleanup
                # was interrupted. Results are NOT part of the P4 checkpoint glob.
                (folder / f"result-{version:04d}.json").unlink(missing_ok=True)
                # Replayed versions also reach a freshly authenticated P4
                # session; nothing is resent to the provider for cached windows.
                if on_revision is not None:
                    on_revision(revision)
            final = session.revision
            if final is None:
                raise ValueError("AUTO_LEAN120_INCOMPLETE")
            if not final.complete:
                if max_new_windows is None and attended is None:
                    raise ValueError("AUTO_LEAN120_INCOMPLETE")
                # Partial cumulative SRT has already passed strict commit QA.
                # No vi-final.srt is written until the full film is complete.
                return final
            # Independent strict parser/timeline check of the final artifact.
            out = parse_cues(final.payload, final.fmt)
            inp = parse_cues(source.source_bytes, source.fmt)
            if len(inp) != len(out) or any(
                (a.number, a.start_ms, a.end_ms, a.identifier, a.settings) !=
                (b.number, b.start_ms, b.end_ms, b.identifier, b.settings)
                for a, b in zip(inp, out)
            ):
                raise ValueError("AUTO_LEAN120_FINAL_TIMELINE_INVALID")
            result = folder / ("vi-final." + final.fmt)
            if result.exists():
                if hashlib.sha256(result.read_bytes()).hexdigest() != final.sha256:
                    raise ValueError("AUTO_LEAN120_FINAL_FILE_COLLISION")
            else:
                _commit_new(result, final.payload)
            if capture_future is not None:
                capture_future.result()
            return final
        finally:
            # Cancel unstarted work; drain already-started calls so their
            # result/unknown-effect marker is preserved before releasing lock.
            if capture_done is not None:
                capture_done.set()
            if pool is not None:
                pool.shutdown(wait=True, cancel_futures=True)
            try:
                route_resources.close()
            finally:
                lock.unlink(missing_ok=True)
