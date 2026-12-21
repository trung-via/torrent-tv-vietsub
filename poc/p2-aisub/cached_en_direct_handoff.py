"""Direct owner-private cached EN SRT -> existing P2 LEAN120 worker.

This is the *translation-only* path. It does NOT assert real TorrServer/OMP
media identity or create a P4 manifest. It does not search, download, copy,
upload, start a service, or contact any model unless run_local_translation()
is explicitly called with consent and a configured existing worker.
"""
from __future__ import annotations

import ast
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
from typing import Protocol

from assumed_source_handoff import AssumedEnglishSubtitle, MAX_SOURCE_BYTES
from automatic_lean120_worker import AutomaticLean120Worker, _AttendedWindowReplacement
from progressive_handoff import SubtitleRevision
from translator_gateway import valid_source_language

_SHA = re.compile(r"[0-9a-f]{64}\Z")
_LOCAL_SCOPE = b"TTV-P2-LOCAL-TRANSLATION-ONLY-V1\x00"


@dataclass(frozen=True)
class CachedEnReceipt:
    """In-memory D2->P2 contract, NOT a TV-approved source registry.

    The D2 client supplies exactly these values from its successful one-POST
    QA result; for an already-downloaded file the owner may supply them from
    the existing local receipt without repeating OpenSubtitles requests.
    """
    cache_file: Path
    source_sha256: str
    cue_count: int
    language: str = "en"
    history_scope: str | None = None  # explicit Owner reset namespace, not TV identity


class _Worker(Protocol):
    def run(self, source: AssumedEnglishSubtitle, *,
            on_revision: object | None = None) -> SubtitleRevision: ...


def _read_cached_en(receipt: CachedEnReceipt, *, private_root: Path) -> bytes:
    if (not isinstance(receipt, CachedEnReceipt)
            or not valid_source_language(receipt.language)
            or not isinstance(receipt.source_sha256, str)
            or not _SHA.fullmatch(receipt.source_sha256)
            or (receipt.history_scope is not None and
                (not isinstance(receipt.history_scope, str) or not _SHA.fullmatch(receipt.history_scope)))
            or type(receipt.cue_count) is not int or receipt.cue_count < 1):
        raise ValueError("P2_CACHED_EN_RECEIPT_INVALID")
    file = receipt.cache_file
    root = private_root
    if (not isinstance(file, Path) or not file.is_absolute()
            or file.suffix.casefold() != ".srt" or file.is_symlink()
            or not isinstance(root, Path) or not root.is_absolute()
            or root.is_symlink() or not root.is_dir()):
        raise ValueError("P2_CACHED_EN_PRIVATE_FILE_REQUIRED")
    try:
        canonical_root = root.resolve(strict=True)
        canonical_file = file.resolve(strict=True)
        if not canonical_file.is_relative_to(canonical_root) or not canonical_file.is_file():
            raise ValueError("P2_CACHED_EN_OUTSIDE_PRIVATE_ROOT")
        size = canonical_file.stat().st_size
        if not 0 < size <= MAX_SOURCE_BYTES:
            raise ValueError("P2_CACHED_EN_SIZE_INVALID")
        contents = canonical_file.read_bytes()
    except OSError:
        raise ValueError("P2_CACHED_EN_READ_FAILED") from None
    if hashlib.sha256(contents).hexdigest() != receipt.source_sha256:
        raise ValueError("P2_CACHED_EN_SHA256_MISMATCH")
    return contents


def prepare_local_translation_source(
    receipt: CachedEnReceipt, *, private_root: Path,
) -> AssumedEnglishSubtitle:
    """Recheck existing cached bytes; create a local-only opaque job scope.

    This media.<digest> key is solely a P2 internal worker namespace. It is
    NOT the authenticated P4/OMP active media ID and must never be published
    or passed into a TV source manifest.
    """
    contents = _read_cached_en(receipt, private_root=private_root)
    # Preserve every existing EN media key. New non-EN sources must not
    # alias another language with identical subtitle bytes (e.g. short cues).
    identity = _LOCAL_SCOPE + receipt.source_sha256.encode("ascii")
    if receipt.language != "en":
        identity += b"\x00" + receipt.language.encode("ascii")
    if receipt.history_scope is not None:
        identity += b"\\x00TTV-HISTORY-RESET-V1\\x00" + receipt.history_scope.encode("ascii")
    media = "media." + hashlib.sha256(identity).hexdigest()
    source = AssumedEnglishSubtitle.from_supplied(
        media_key=media, fmt="srt", source_bytes=contents,
        source_language=receipt.language)
    if source.cue_count != receipt.cue_count:
        raise ValueError("P2_CACHED_EN_CUE_COUNT_MISMATCH")
    return source


@dataclass(frozen=True)
class AttendedOwnerWindow:
    """Exact decision inputs supplied by the attended Owner, never TV/P3 or remote input."""

    owner_root: Path
    event_id: str
    job: str
    window: int
    model: str
    blocked_event_sha256: str
    original_inflight_sha256: str
    trace_offset: int
    trace_length: int
    trace_sha256: str
    cue_ids_sha256: str
    route_sha256: str


def _attended_owner_evidence(scope, receipt, source, root, worker):
    """Re-read the private event, catalog and bounded original diagnostic evidence."""
    from dual_subtitle_catalog import DualSubtitleCatalog
    from matcher import Media
    from owner_selected_file_resolver import history_scope
    from owner_session_bridge import _authorized_selection

    def blocked():
        return ValueError("P2_ATTENDED_WINDOW_EVIDENCE_UNVERIFIED")

    if (type(scope) is not AttendedOwnerWindow
            or not isinstance(scope.event_id, str) or not re.fullmatch(r"[a-f0-9]{32}", scope.event_id)
            or any(not isinstance(value, str) or not _SHA.fullmatch(value) for value in
                   (scope.job, scope.blocked_event_sha256, scope.original_inflight_sha256,
                    scope.trace_sha256, scope.cue_ids_sha256, scope.route_sha256))
            or type(scope.window) is not int or not 1 <= scope.window <= 20000
            or not isinstance(scope.model, str) or not re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,127}", scope.model)
            or type(scope.trace_offset) is not int or scope.trace_offset < 0
            or type(scope.trace_length) is not int or not 0 < scope.trace_length <= 512 * 1024):
        raise blocked()

    owner = scope.owner_root
    if (not isinstance(owner, Path) or not owner.is_absolute() or owner.is_symlink()
            or not owner.is_dir() or owner.resolve(strict=True) != owner):
        raise blocked()

    def open_private(path, limit):
        if (path.is_symlink() or not path.is_file() or path.resolve(strict=True) != path
                or not path.is_relative_to(owner)):
            raise blocked()
        with path.open("rb") as stream:
            data = stream.read(limit + 1)
        if not 0 < len(data) <= limit:
            raise blocked()
        return data

    event_file = owner / "inbox" / f"event-{scope.event_id}.blocked"
    claim_file = owner / "inbox" / f"claim-{scope.event_id}"
    log = owner / "diagnostics" / "owner-full.log"
    try:
        event_bytes = open_private(event_file, 768)
        claim = open_private(claim_file, 96)
        if (hashlib.sha256(event_bytes).hexdigest() != scope.blocked_event_sha256
                or claim not in (b"CLAIMED_DO_NOT_AUTO_REPLAY\n", b"CLAIMED_DO_NOT_AUTO_REPLAY\r\n")
                or event_file.with_suffix(".json").exists()
                or log.is_symlink() or not log.is_file() or log.resolve(strict=True) != log):
            raise blocked()
        with log.open("rb") as f:
            if scope.trace_offset:
                f.seek(scope.trace_offset - 1)
                if f.read(1) != b"\n":
                    raise blocked()
            trace = f.read(scope.trace_length)
        if (len(trace) != scope.trace_length or not trace.endswith(b"\n")
                or hashlib.sha256(trace).hexdigest() != scope.trace_sha256):
            raise blocked()
        event = json.loads(event_bytes)
        fields = {"schema", "event_id", "selected_video_filename", "source_fingerprint",
                  "tv_session_id", "authorized_selection"}
        if (type(event) is not dict or set(event) != fields
                or event["schema"] != "TTV-OWNER-VIDEO-EVENT-V4" or event["event_id"] != scope.event_id
                or not isinstance(event["source_fingerprint"], str) or not _SHA.fullmatch(event["source_fingerprint"])
                or not isinstance(event["tv_session_id"], str)
                or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", event["tv_session_id"])):
            raise blocked()
        fp = event["source_fingerprint"]
        selected = _authorized_selection(event["authorized_selection"], fp, event["tv_session_id"])
        if selected.get("source_mode") == "embedded":
            raise blocked()
        video = event["selected_video_filename"]
        if (not isinstance(video, str) or not video or "/" in video or "\\" in video
                or len(video) > 255 or any(ord(c) < 32 for c in video)):
            raise blocked()
        media = Media(selected["server_id"], selected["torrent_hash"], selected["file_index"], video)
        kind = "f3_en" if selected.get("source_mode") == "f3" else "ai_en"
        actual = DualSubtitleCatalog(root, native=True).read(media, fp, kind)
        if (actual is None or not actual.release_matched
                or (actual.file, actual.sha256, actual.cues, actual.language) !=
                   (receipt.cache_file, receipt.source_sha256, receipt.cue_count, receipt.language)
                or history_scope(root, fp) != receipt.history_scope or worker.job_fingerprint(source) != scope.job):
            raise blocked()

        lines = trace.decode("utf-8", errors="strict").splitlines()
        context = {"event_id": scope.event_id, "video": video,
                   "source_fingerprint": fp, "tv_session_id": event["tv_session_id"]}
        events = []
        trace_lines = []
        stages = ("P2_EVENT_CLAIMED", "P2_EVENT_BLOCKED", "P2_AGY_WINDOW_START", "P2_AGY_WINDOW_END")
        for i, line in enumerate(lines):
            if not line.startswith("OWNER_FULL_TRACE "):
                continue
            trace_lines.append(i)
            if not any(line.startswith(f"OWNER_FULL_TRACE '{stage}' ") for stage in stages):
                continue
            match = re.fullmatch(r"OWNER_FULL_TRACE '([A-Z0-9_]+)' (.{1,4096})", line)
            if not match:
                raise blocked()
            ctx = ast.literal_eval(match[2])
            if type(ctx) is not dict:
                raise blocked()
            events.append((i, match[1], ctx))
        start = [i for i, stage, ctx in events if stage == "P2_EVENT_CLAIMED" and ctx == context]
        stop = [i for i, stage, ctx in events if stage == "P2_EVENT_BLOCKED" and ctx == context]
        if start != [0] or len(stop) != 1:
            raise blocked()
        end = stop[0]
        terminal_lines = lines[end + 1:next((i for i in trace_lines if i > end), len(lines))]
        if (terminal_lines.count("ValueError: AGY_STRUCTURED_OUTPUT_REQUIRED") != 1
                or not any('translator_gateway.py", line 346, in antigravity_translate' in x for x in terminal_lines)
                or not any('translator_gateway.py", line 204, in _parse_response' in x for x in terminal_lines)):
            raise blocked()
        starts, ends = [], []
        for i, stage, ctx in events:
            if not (0 < i < end and ctx.get("job") == scope.job and ctx.get("window") == scope.window):
                continue
            if ctx.get("model") != scope.model or ctx.get("cues") != 120:
                raise blocked()
            if stage == "P2_AGY_WINDOW_START":
                starts.append(i)
            if stage == "P2_AGY_WINDOW_END":
                if ctx.get("outcome") != "ERROR":
                    raise blocked()
                ends.append(i)
        if len(starts) != 1 or len(ends) != 1 or starts[0] >= ends[0]:
            raise blocked()
    except (OSError, UnicodeError, ValueError, TypeError, SyntaxError, RecursionError):
        raise blocked() from None
    return _AttendedWindowReplacement(scope.event_id, scope.job, scope.window, source.source_sha256,
        scope.model, scope.trace_sha256, scope.blocked_event_sha256,
        hashlib.sha256(claim).hexdigest(), scope.original_inflight_sha256,
        scope.route_sha256, scope.cue_ids_sha256)


def run_local_translation(
    receipt: CachedEnReceipt, *, private_root: Path,
    worker: _Worker, cloud_upload_authorized: bool = False,
    pilot_first_window: bool = False,
    attended_window: AttendedOwnerWindow | None = None,
) -> SubtitleRevision:
    """ONE owner-authorized P2 run, with TV callback forced to None.

    Reuses P2's batch/window/QA/checkpoint/uncertain-provider rules.
    No additional manifest, queue, daemon, file copy or P4 connection.
    In-process call is intentionally separate from the D2 downloader; the
    owner must authorize real cloud subtitle upload before execution.
    """
    if cloud_upload_authorized is not True:
        raise ValueError("P2_CLOUD_UPLOAD_AUTHORIZATION_REQUIRED")
    if (os.environ.get("CI", "").lower() == "true"
            or os.environ.get("GITHUB_ACTIONS", "").lower() == "true"):
        if isinstance(worker, AutomaticLean120Worker) and worker.runner is None:
            raise ValueError("P2_LIVE_PROVIDER_FORBIDDEN_IN_CI")
    if not callable(getattr(worker, "run", None)):
        raise ValueError("P2_LEAN120_WORKER_REQUIRED")
    if type(pilot_first_window) is not bool:
        raise ValueError("P2_PILOT_FLAG_INVALID")
    if pilot_first_window and not isinstance(worker, AutomaticLean120Worker):
        raise ValueError("P2_PILOT_REQUIRES_EXISTING_WORKER")
    source = prepare_local_translation_source(receipt, private_root=private_root)
    if attended_window is not None:
        if pilot_first_window or not isinstance(worker, AutomaticLean120Worker):
            raise ValueError("P2_ATTENDED_WINDOW_EXISTING_WORKER_REQUIRED")
        if worker.runner is None:
            from owner_p3_p4_runtime import _interactive_windows_session
            if os.name != "nt" or not _interactive_windows_session():
                raise ValueError("P2_ATTENDED_WINDOW_OWNER_SESSION_REQUIRED")
        exact = _attended_owner_evidence(attended_window, receipt, source, private_root, worker)
        # Deliberately use the worker base entrypoint: an R2 adapter must
        # not inject a TV callback into this attended local-only operation.
        return AutomaticLean120Worker.run(worker, source, on_revision=None, _attended_replacement=exact)
    if pilot_first_window:
        return worker.run(source, on_revision=None, max_new_windows=1)
    return worker.run(source, on_revision=None)
