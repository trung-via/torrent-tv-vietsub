"""Native V13.1 producer, adapted from BT26 f42af2a2 (no fixture IDs).
No startup effects: constructed only for the explicit Owner native candidate.
One dedicated existing Chrome 9555 profile, one AGY prompt, no retry.
"""
from __future__ import annotations

from dataclasses import asdict, replace
from datetime import datetime, timezone
from fractions import Fraction
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import sqlite3
from contextlib import closing
import subprocess
from threading import Lock
import time
import uuid
from urllib.parse import urlsplit
from urllib.request import build_opener, ProxyHandler

from agy_opensubtitles_acquisition import AgyEnglishUnavailable
from agy_v13_browser_evidence import (
    BrowserEvidence, BrowserRequest, ConfirmedCandidateMismatch, MAX_DOWNLOAD_BYTES, _valid_probe, filter_gate,
    DETAIL_LANGUAGE_QUERY, DETAIL_LANGUAGE_QUERY_SHA256, HostPostClickDetail,
    verify_evidence, VERIFICATION_REVISION, LEGACY_VERIFICATION_REVISION,
)
from matcher import Media
from owner_selected_file_resolver import _one_basename
from owner_torrserver_readonly import OwnerTorrServerReadError
from owner_torrserver_ffp_tracks import TorrServerProbeBlocked, _read_local_ffp
from translator_gateway import preflight_antigravity, _validated_antigravity_alias
from agy_owner_warm_session import WarmSessionError
from owner_g2_support import (
    run_observed_cli, close_completed_browser,
    _ensure_browser_listener as _shared_ensure_browser_listener,
    _session_settings as _shared_session_settings,
)

NEON = "gemini-4-neon-low"
SONNET = "claude-sonnet-5-5-medium"

SITE = {"opensubtitles.org", "www.opensubtitles.org"}
TOOLS = ("list_pages", "select_page", "navigate_page", "take_snapshot",
         "click", "fill", "press_key", "wait_for", "evaluate_script")
MAX_JSON = 16 * 1024 * 1024


class NativeNoCall(AgyEnglishUnavailable):
    """Only a proven pre-provider failure may be retried by Owner."""


class NativeTerminalQuotaBlocked(AgyEnglishUnavailable):
    """Both exact model groups are blocked; not retryable and not NO_SOURCE."""


class NativeTerminalNoSource(AgyEnglishUnavailable):
    """Known finished CLI and proven absence of a download-capable action."""


class NativeTerminalAccessBlocked(AgyEnglishUnavailable):
    """Completed access denial with independently reconciled no-download effect."""


def _hold(code):
    raise AgyEnglishUnavailable("AGY_EN_NATIVE_" + code)


def _json(path, limit=MAX_JSON):
    if path.is_symlink() or not path.is_file() or not 0 < path.stat().st_size <= limit:
        _hold("PRIVATE_RECORD_INVALID")
    return json.loads(path.read_text(encoding="utf-8-sig"))


def _write(path, obj):
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("x", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=True, separators=(",", ":"))
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def _base_job(root, media):
    key = hashlib.sha256("\0".join((
        media.server_profile_id, media.torrent_hash.lower(),
        str(media.file_index))).encode()).hexdigest()
    from owner_selected_file_resolver import history_key
    return root / ".native-v13" / history_key(root, key)



def _rejection_path(base):
    return base.with_name(base.name + ".owner-rejected.json")


def _read_rejection(root, media):
    base = _base_job(root, media)
    path = _rejection_path(base)
    if not path.exists() and not path.is_symlink():
        return None
    if root.is_symlink() or base.parent.is_symlink() or base.is_symlink() or path.is_symlink():
        _hold("REJECTION_RECORD_INVALID")
    row = _json(path, 4096)
    if (not isinstance(row, dict) or set(row) != {"schema", "filename", "candidate_id", "source_sha256"}
            or row["schema"] != "TTV-NATIVE-OWNER-REJECTION-V1"
            or row["filename"] != media.filename
            or type(row["candidate_id"]) is not str
            or re.fullmatch(r"[0-9]{1,18}", row["candidate_id"]) is None
            or type(row["source_sha256"]) is not str
            or re.fullmatch(r"[0-9a-f]{64}", row["source_sha256"]) is None):
        _hold("REJECTION_RECORD_INVALID")
    proof, asset = _retained_proof(base, media)
    gate = filter_gate(proof.outcomes, proof.artifacts, post_click=proof.host_post_click)
    if gate["chosen_candidate"] != row["candidate_id"] or asset.sha256 != row["source_sha256"]:
        _hold("REJECTION_RECORD_INVALID")
    return row


def owner_excluded_source(root, media, sha):
    """Exact source exclusion only; malformed owner records fail closed."""
    row = _read_rejection(root, media)
    return row is not None and row["source_sha256"] == sha


def rejected_source_namespace(root, media):
    """One stable replacement namespace; the original remains immutable."""
    row = _read_rejection(root, media)
    if row is None:
        return None
    base = _base_job(root, media)
    return hashlib.sha256(("TTV-NATIVE-REPLACEMENT-V1\0" + base.name
                           + "\0" + row["candidate_id"] + "\0" + row["source_sha256"]).encode()).hexdigest()


def _job(root, media):
    base = _base_job(root, media)
    replacement = rejected_source_namespace(root, media)
    return base.with_name(replacement) if replacement is not None else base


def retained_native_no_source(cache_root, media, *, multilingual=False):
    """Return only a fully reconciled native NO_SOURCE receipt for this file.

    The existing native acquisition job directory is the identity binding.
    No new provider call, no receipt rewrite, no browser claim cleanup.
    ACCESS_BLOCKED and unknown effects are never considered no-source.
    """
    run = _job(cache_root, media)
    parent = run.parent
    if parent.is_symlink() or run.is_symlink() or not run.is_dir():
        return False
    # A still-owned browser claim for this very job is unresolved. A
    # different film may use the browser without invalidating this receipt.
    pending = parent / "browser.pending"
    try:
        if pending.is_symlink():
            return False
        if pending.exists():
            if not pending.is_file() or not 0 < pending.stat().st_size <= 256:
                return False
            if pending.read_text("utf-8") == run.name:
                return False
        if any((run / name).exists() or (run / name).is_symlink()
               for name in ("verified.json", "download.bin")):
            return False
        if multilingual and _json(run / "search_scope.json", 4096) != {"scope": "all_languages"}:
            return False
        terminal = _json(run / "terminal.json", 4096)
        if terminal != {"status": "NO_SOURCE", "error_type": "NativeTerminalNoSource",
                        "reason": "AGY_EN_NATIVE_NO_SOURCE"}:
            return False
        started = _json(run / "provider.started.json", 4096)
        if (not isinstance(started, dict) or set(started) != {"started"}
                or type(started["started"]) not in (int, float)
                or not 0 < started["started"] < float("inf")):
            return False
        obs = _json(run / "no-source-observation.json", MAX_JSON)
        if (not isinstance(obs, dict)
                or set(obs) != {"schema","basis","before","after","quiet_seconds"}
                or obs["schema"] != "TTV-NATIVE-NO-SOURCE-V1"
                or obs["basis"] != "CLI_TERMINAL_AND_STABLE_BROWSER_HISTORY_DIRECTORY"
                or obs["before"] is None or obs["quiet_seconds"] != 2
                or obs["after"] != [obs["before"], obs["before"]]):
            return False
        stream = run / "agy-stdout.jsonl"
        if stream.is_symlink() or not stream.is_file() or not 0 < stream.stat().st_size <= MAX_JSON:
            return False
        return _terminal_no_source(stream.read_text("utf-8", errors="strict"))
    except (AgyEnglishUnavailable, OSError, ValueError, UnicodeError, KeyError, TypeError, RecursionError):
        return False


def _digest(data):
    return hashlib.sha256(data).hexdigest()


def _receipt(media, asset):
    row = {"filename": media.filename, "sha256": asset.sha256,
           "cues": asset.cues, "verification_revision": VERIFICATION_REVISION}
    if asset.language != "en":
        row["language"] = asset.language
    return row


def _receipt_matches(row, media, asset):
    if not isinstance(row, dict):
        return False
    # Accept old receipt shape only AFTER revalidating original bytes/evidence.
    expected = _receipt(media, asset)
    return (row == expected or
            {k: v for k, v in row.items() if k != "verification_revision"} ==
            {k: v for k, v in expected.items() if k != "verification_revision"})


def _retained_proof(run, media, *, observation=None, reject_bound_conflict=False):
    evidence = _json(run / "evidence.json")
    original = Media(**evidence["media"])
    # P4 may only have exact file coordinates, not the optional release hint.
    if (original.key != media.key or original.filename != media.filename
            or (media.torrent_title is not None and original.torrent_title != media.torrent_title)
            or (media.movie_hash is not None and original.movie_hash != media.movie_hash)):
        _hold("RETAINED_MEDIA_MISMATCH")
    artifact = run / "download.bin"
    if artifact.is_symlink() or not artifact.is_file() or not 0 < artifact.stat().st_size <= MAX_DOWNLOAD_BYTES:
        _hold("RETAINED_ARTIFACT_INVALID")
    post = evidence.get("host_post_click")
    if post is not None:
        if type(post) is not dict or set(post) != {"click_event", "page_id", "document_epoch_ms", "detail"}:
            _hold("RETAINED_ARTIFACT_INVALID")
        post = HostPostClickDetail(**post)
    proof = BrowserEvidence(original, evidence["duration"], evidence["fps"],
        tuple(evidence["outcomes"]), tuple(evidence["artifacts"]), artifact.read_bytes(), True, post)
    return proof, verify_evidence(BrowserRequest(original), proof, observation=observation,
                                  reject_bound_conflict=reject_bound_conflict)


def _retained_verified(run, media):
    proof, asset = _retained_proof(run, media)
    if not _receipt_matches(_json(run / "verified.json", 4096), proof.media, asset):
        _hold("RETAINED_RECEIPT_MISMATCH")
    return proof, asset


def recover_comparison_rejected(run, media):
    """Owner maintenance: revalidate completed, retained source rejection.

    No browser/provider call; preserve terminal evidence and original ZIP.
    Caller must stop Owner and bind the exact event/media before requeue.
    """
    pending = run.parent / "browser.pending"
    if run.is_symlink() or run.parent.is_symlink() or pending.exists() or pending.is_symlink():
        _hold("BROWSER_BUSY_OR_UNKNOWN")
    terminal = _json(run / "terminal.json", 4096)
    binding_rejected = terminal.get("reason") == "AGY_EN_SELECTED_CANDIDATE_UNBOUND"
    if (terminal.get("status") != "SOURCE_REJECTED"
            or terminal.get("reason") not in {"AGY_EN_SELECTED_CANDIDATE_UNBOUND",
                                              "AGY_EN_RELEASE_COMPARISON_MISSING",
                                              "AGY_EN_MEDIA_RELEASE_MISMATCH",
                                              "AGY_EN_EXPLICIT_RUNTIME_CONFLICT",
                                              "AGY_EN_ARTIFACT_OVERRUN",
                                              "AGY_EN_LIST_COVERAGE_UNVERIFIED",
                                              "AGY_EN_DOWNLOAD_BOUND_LIST_COVERAGE_HOLD",
                                              "AGY_EN_ARTIFACT_TIMELINE_INVALID",
                                              "AGY_EN_ARTIFACT_ENCODING_UNSUPPORTED",
                                              "AGY_EN_ARTIFACT_ENCODING_AMBIGUOUS"}
            or not (run / "provider.started.json").is_file()):
        _hold("PRIOR_ATTEMPT_REVIEW_REQUIRED")
    observation = {}
    proof, asset = _retained_proof(run, media, observation=observation,
                                   reject_bound_conflict=binding_rejected)
    receipt = run / "verified.json"
    existing = receipt.exists()
    if existing and not _receipt_matches(_json(receipt, 4096), proof.media, asset):
        _hold("RETAINED_RECEIPT_MISMATCH")
    evidence = _json(run / "evidence.json")
    evidence["timeline_observation"] = observation
    _write(run / "evidence.json", evidence)
    if not existing:
        _write(receipt, _receipt(proof.media, asset))
    return asset


def native_cache_verified(root, media, sha, cues, *, language="en"):
    """A V13 receipt or a previously independently staged exact EN source."""
    try:
        job = _job(root, media)
        if root.is_symlink() or job.parent.is_symlink() or job.is_symlink():
            return False
        row = _json(job / "verified.json", 4096)
        expected = {"filename": media.filename, "sha256": sha, "cues": cues,
                    "verification_revision": VERIFICATION_REVISION}
        if language != "en":
            expected["language"] = language
        if row in (expected, dict(expected, verification_revision="V13.6-MULTI-1")) or (language == "en" and
                row == dict(expected, verification_revision=LEGACY_VERIFICATION_REVISION)):
            return True
        if isinstance(row, dict) and all(row.get(k) == expected[k] for k in ("filename", "sha256", "cues")):
            _, asset = _retained_verified(job, media)
            return (asset.sha256, asset.cues, asset.language) == (sha, cues, language)
    except (OSError, ValueError, TypeError, KeyError, AgyEnglishUnavailable):
        pass
    from brain_english_inbox import acquire_brain_english
    try:
        staged = acquire_brain_english(media, root)
        return language == "en" and staged.sha256 == sha and staged.cues == cues
    except (OSError, ValueError):
        return False


def measured_metadata(raw):
    """Use actual container duration and a single real video stream's FPS."""
    try:
        doc = json.loads(raw)
        tracks = [v for v in doc["streams"] if v["codec_type"] == "video"
                  and not v.get("disposition", {}).get("attached_pic")]
        if len(tracks) != 1:
            _hold("VIDEO_PROBE_AMBIGUOUS")
        duration = float(doc["format"]["duration"])
        fps = float(Fraction(tracks[0]["avg_frame_rate"]))
    except (TypeError, ValueError, KeyError, ZeroDivisionError, OverflowError):
        _hold("VIDEO_PROBE_REQUIRED")
    if not _valid_probe(duration, fps):
        _hold("VIDEO_PROBE_REQUIRED")
    return duration, fps


def _probe_local_stream(url):
    """BT24H bounded ffprobe on the already-authorized exact local /play URL.

    Metadata only; no subtitle extraction, transcode, or provider. This read
    may fetch torrent pieces, so it is only used inside the explicit native
    Owner request after the verified /ffp metadata path fails.
    """
    executable = shutil.which("ffprobe")
    if not executable:
        _hold("FFPROBE_REQUIRED")
    env = {k: v for k, v in os.environ.items()
           if k.lower() not in {"http_proxy", "https_proxy", "all_proxy", "no_proxy"}}
    env["NO_PROXY"] = "127.0.0.1"
    try:
        q = subprocess.run([executable, "-v", "error", "-rw_timeout", "12000000",
            "-protocol_whitelist", "http,tcp", "-show_entries",
            "format=duration:stream=codec_type,avg_frame_rate:stream_disposition=attached_pic",
            "-of", "json", url], env=env, capture_output=True, timeout=45, check=False)
    except (OSError, subprocess.TimeoutExpired):
        _hold("FFPROBE_UNAVAILABLE")
    if q.returncode or not 0 < len(q.stdout) <= 65536:
        _hold("FFPROBE_UNAVAILABLE")
    return q.stdout


def probe_selected(reader, media, transport=_read_local_ffp, stream_probe=_probe_local_stream):
    """Exact P3 identity, preferred /ffp, one local metadata fallback."""
    if (not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", media.torrent_hash)
            or type(media.file_index) is not int or not 0 <= media.file_index < 4096):
        _hold("MEDIA_ID_INVALID")
    record = reader(*media.key)
    if (_one_basename(record.path) != media.filename
            or record.id != media.file_index or record.length <= 0
            or record.torrent_title != media.torrent_title):
        _hold("MEDIA_CHANGED")
    port = reader.config.localhost_port
    try:
        result = measured_metadata(transport(
            f"http://127.0.0.1:{port}/ffp/{media.torrent_hash}/{media.file_index}", 8.0))
    except (TorrServerProbeBlocked, AgyEnglishUnavailable, OSError, TimeoutError):
        # Recheck before reading a stream; no provider or alternative subtitle
        # source is involved. Never probe a different hash/index.
        if reader(*media.key) != record:
            _hold("MEDIA_CHANGED")
        try:
            result = measured_metadata(stream_probe(
                f"http://127.0.0.1:{port}/play/{media.torrent_hash}/{media.file_index}"))
        except (TorrServerProbeBlocked, AgyEnglishUnavailable, OSError, TimeoutError):
            # The exact selected record is independently verified again below.
            # Missing measurements are not a different movie or a sync proof.
            result = (None, None)
    if reader(*media.key) != record:
        _hold("MEDIA_CHANGED")
    return result


def _load_settings(path):
    return _json(path, 4194304) if path.exists() else {}


def _session_settings(run, home):
    try:
        return _shared_session_settings(run, home, browser_port=9555)
    except WarmSessionError as exc:
        _hold(str(exc).removeprefix("G2_NATIVE_"))


def _ensure_browser_listener(ps, profile):
    try:
        return _shared_ensure_browser_listener(ps, profile, browser_port=9555)
    except WarmSessionError as exc:
        _hold(str(exc).removeprefix("G2_NATIVE_"))


def _verify_browser(ps, profile):
    _ensure_browser_listener(ps, profile)
    opener = build_opener(ProxyHandler({}))
    def local(path):
        with opener.open("http://127.0.0.1:9555" + path, timeout=3) as f:
            return json.loads(f.read(65536))
    version = local("/json/version")
    if (not str(version.get("Browser", "")).startswith("Chrome/")
            or not str(version.get("webSocketDebuggerUrl", "")).startswith("ws://127.0.0.1:9555/")):
        _hold("CDP_IDENTITY")
    tabs = [p for p in local("/json/list") if p.get("type") == "page"]
    if len(tabs) != 1:
        _hold("TASK_TAB_AMBIGUOUS")
    tab = tabs[0]
    u = urlsplit(tab.get("url", ""))
    if u.scheme != "https" or u.hostname not in SITE or re.search(
            r"captcha|access denied|just a moment|making sure you.re not a bot",
            tab.get("title", "") + " " + tab.get("url", ""), re.I):
        _hold("TASK_TAB_UNAVAILABLE")
    return u.hostname


def _observed_outcomes(stdout, host):
    outcomes = []
    names = set()
    first = None
    first_conversation = None
    starts = {}
    closed_steps = set()
    scoped_calls = {}
    for i, line in enumerate(stdout.splitlines()):
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if not isinstance(event, dict):
            continue
        step = event.get("step_update")
        if not isinstance(step, dict) or step.get("tool_name") != "call_mcp_tool":
            continue
        conversation = step.get("conversation_id")
        index = step.get("step_index")
        step_key = ((conversation, index) if type(conversation) is str
                    and 0 < len(conversation) <= 128 and type(index) is int
                    and 0 <= index < 2**31 else None)
        # Retain no attestation for a repeated completed step, even if a
        # later duplicate has malformed payload/arguments or no result.
        identifier_closed = step_key in closed_steps
        if identifier_closed:
            scoped_calls.pop(step_key, None)
        info = step.get("tool_info")
        params = info.get("parameters") if isinstance(info, dict) else None
        if not isinstance(params, dict):
            if step_key in starts:
                starts[step_key] = None
            continue
        name = params.get("ToolName")
        # Exact observed call shape, not JSON from its output. Pin the pair
        # before granting a new typed observation (legacy outcomes unchanged).
        args = params.get("Arguments")
        detail = None
        if (step_key is not None and not identifier_closed
                and name == "evaluate_script" and params.get("ServerName") == "ttv-browser"
                and isinstance(args, dict) and set(args) == {"function", "pageId"}
                and type(args["pageId"]) is int and 0 <= args["pageId"] < 2**31
                and type(args["function"]) is str and 0 < len(args["function"]) <= 16384):
            exact = (args["pageId"], args["function"])
            if "output" not in info and "error" not in info:
                starts[step_key] = (exact if step_key not in starts and step.get("state") == "ACTIVE"
                                    else None)
            else:
                closed_steps.add(step_key)
                if (starts.pop(step_key, None) == exact and step.get("state") == "DONE"
                        and "output" in info and not info.get("error")):
                    detail = (conversation, args["pageId"], args["function"] == DETAIL_LANGUAGE_QUERY)
        elif step_key in starts:
            starts[step_key] = None
        for key in ("ServerName", "Server", "serverName", "server"):
            if isinstance(params.get(key), str):
                names.add(params[key])
        if name in TOOLS and ("output" in info or "error" in info):
            row = {"event": i, "tool": name, "output": info.get("output", ""),
                   "error": info.get("error")}
            outcomes.append(row)
            if detail is not None:
                scoped_calls[step_key] = (row, *detail)
            if name == "list_pages" and first is None:
                first = row["output"]
                if step.get("state") == "DONE" and not info.get("error"):
                    first_conversation = step.get("conversation_id")
    pages = re.findall(r"(?m)^\s*([0-9]{1,10}):\s*(.+)$", str(first or ""))
    if (names != {"ttv-browser"} or len(pages) != 1
            or not re.search(r"https://" + re.escape(host) + r"(?:/|[)\s]|$)", pages[0][1], re.I)):
        _hold("MCP_TAB_UNBOUND")
    task_page = int(pages[0][0])
    for row, conversation, page_id, fixed_detail in scoped_calls.values():
        if conversation == first_conversation and page_id == task_page:
            row["host_page_id"] = page_id
            if fixed_detail:
                row["host_detail_language"] = {
                    "script_sha256": DETAIL_LANGUAGE_QUERY_SHA256, "page_id": page_id,
                }
    # AGY permission denial is a tool error, not provider absence or navigation failure.
    # Keep it in the existing ACCESS_BLOCKED custody family, without retry.
    if any(re.search(r"\b(?:permission check failed|user denied permission)\b",
                     str(row["error"] or ""), re.I) for row in outcomes):
        _hold("TOOL_PERMISSION_ACCESS_BLOCKED")
    if re.search(r"making sure you.re not a bot|/\.within\.website/|anti.bot challenge|captcha|access denied",
                 "\n".join(str(row["output"]) + "\n" + str(row["error"] or "")
                           for row in outcomes), re.I):
        _hold("ACCESS_BLOCKED")
    return tuple(outcomes)


def _terminal_no_source(stdout, *, expected="NO_PLAUSIBLE_CANDIDATE"):
    """Completed V13.1 trace without explicit download initiation.

    This is necessary, not sufficient: the browser/download observations
    in _finish_no_source independently decide whether to release the claim.
    """
    terminal = []
    seen = False
    pending = {}
    try:
        for line in stdout.splitlines():
            if not line.strip():
                continue
            event = json.loads(line)
            if not isinstance(event, dict):
                return False
            if event.get("event") == "result":
                terminal.append(event.get("result"))
            step = event.get("step_update")
            if not isinstance(step, dict):
                continue
            name = step.get("tool_name")
            if not name:
                continue
            if terminal or name != "call_mcp_tool":
                return False
            info = step.get("tool_info")
            if not isinstance(info, dict):
                return False
            params = info.get("parameters")
            if not isinstance(params, dict) or params.get("ToolName") not in TOOLS:
                return False
            tool = params["ToolName"]
            if not ("output" in info or "error" in info):
                pending[tool] = pending.get(tool, 0) + 1
                continue
            if info.get("error"):
                return False
            output = info.get("output", "")
            encoded = json.dumps(output) if not isinstance(output, str) else output
            if re.search(r'"clicked"\s*:\s*true|\bDOWNLOAD_INITIATED\b', encoded, re.I):
                return False
            if pending.get(tool, 0):
                pending[tool] -= 1
            seen = True
        if any(pending.values()) or len(terminal) != 1 or not isinstance(terminal[0], dict):
            return False
        result = terminal[0]
        if result.get("status") != "SUCCESS":
            return False
        payload = result.get("structured_output")
        if not isinstance(payload, dict):
            response = result.get("response")
            payload = json.loads(response) if isinstance(response, str) else None
        return seen and isinstance(payload, dict) and payload.get("status") == expected
    except (ValueError, TypeError, AttributeError):
        return False


def _download_destination(profile):
    prefs = _load_settings(profile / "Default/Preferences")
    dest = Path(os.path.expandvars(prefs.get("download", {}).get("default_directory") or str(Path.home() / "Downloads")))
    if not dest.is_absolute() or not dest.is_dir() or dest.is_symlink():
        _hold("DOWNLOAD_DIR_UNVERIFIED")
    return dest


def _browser_snapshot():
    """Read the existing CDP singleton and its local endpoint without effects."""
    opener = build_opener(ProxyHandler({}))
    def local(path):
        with opener.open("http://127.0.0.1:9555" + path, timeout=3) as f:
            return json.loads(f.read(65536))
    version = local("/json/version")
    ws = version.get("webSocketDebuggerUrl", "")
    if not str(version.get("Browser", "")).startswith("Chrome/") or not ws.startswith("ws://127.0.0.1:9555/"):
        return None
    tabs = [p for p in local("/json/list") if p.get("type") == "page"]
    if len(tabs) != 1 or not tabs[0].get("id"):
        return None
    url = urlsplit(tabs[0].get("url", ""))
    if url.scheme != "https" or url.hostname not in SITE:
        return None
    return ws, tabs[0]["id"], tabs[0].get("webSocketDebuggerUrl"), tabs[0].get("url")


def _browser_identity():
    snap = _browser_snapshot()
    return snap[:2] if snap is not None else None


def _download_observation(profile, dest):
    """Bounded read-only observation of the same browser, history and files.

    Missing/locked History, active/unknown download rows, partial files,
    changed destination or browser identity are uncertainty, never 'zero'.
    Fingerprint actual records, including cancelled/interrupted downloads.
    """
    try:
        identity = _browser_identity()
        if identity is None or _download_destination(profile).resolve() != dest.resolve():
            return None
        history = profile / "Default/History"
        if history.is_symlink() or not history.is_file():
            return None
        with closing(sqlite3.connect(history.resolve().as_uri() + "?mode=ro", uri=True, timeout=3)) as con:
            rows = con.execute("select id,state,start_time,received_bytes,total_bytes,target_path,current_path from downloads order by id limit 10001").fetchall()
        if len(rows)>10000 or any(row[1] not in (1,2,3) for row in rows):
            return None
        files = []
        for i, path in enumerate(dest.iterdir()):
            if i>=10000 or path.is_symlink() or path.suffix.lower() in (".crdownload", ".part", ".tmp", ".download"):
                return None
            st = path.stat()
            if path.is_file():
                files.append((path.name, st.st_size, st.st_mtime_ns, st.st_ctime_ns))
        if _browser_identity() != identity:
            return None
        return {"browser": _digest(repr(identity).encode()),
                "history": _digest(repr(rows).encode()),
                "files": _digest(repr(sorted(files)).encode())}
    except (OSError, ValueError, TypeError, AttributeError, sqlite3.Error, AgyEnglishUnavailable):
        return None


def _finish_no_source(stdout, profile, dest, before, run, *, observe=None, wait=None,
                      expected="NO_PLAUSIBLE_CANDIDATE"):
    """Reconcile the real search path, not just the model's final message.

    Two unchanged post-CLI observations separated by a quiet interval are
    bounded local evidence, not a guarantee about future asynchronous JS.
    Any observed mutation/download/partial/unknown state retains the claim.
    """
    if before is None or not _terminal_no_source(stdout, expected=expected):
        return False
    observe = observe or _download_observation
    wait = wait or time.sleep
    first = observe(profile, dest)
    if first != before:
        return False
    wait(2)
    second = observe(profile, dest)
    if second != before:
        return False
    observation = {"schema": "TTV-NATIVE-NO-SOURCE-V1",
        "basis": "CLI_TERMINAL_AND_STABLE_BROWSER_HISTORY_DIRECTORY",
        "before": before, "after": [first, second], "quiet_seconds": 2}
    if expected == "ACCESS_BLOCKED":
        observation["terminal_status"] = expected
    _write(run / "no-source-observation.json", observation)
    return True


def _download_refs(urls):
    result = []
    for url in urls:
        u = urlsplit(str(url).strip("\0"))
        if u.scheme == "https" and u.hostname in SITE | {"dl.opensubtitles.org"}:
            result.append(u.path)
    return list(dict.fromkeys(result))


def _fresh_downloads(profile, dest, before, wall):
    """Actual Chrome completion history or first-party Windows ADS, as BT26."""
    found = {}
    history = profile / "Default/History"
    if history.is_file():
        try:
            with closing(sqlite3.connect(history.resolve().as_uri() + "?mode=ro", uri=True, timeout=3)) as con:
                cutoff = int((wall + 11644473600) * 1000000)
                for row in con.execute("select id,target_path,state,received_bytes from downloads where start_time>=?", (cutoff,)):
                    if row[2] != 1 or row[3] <= 0:
                        continue
                    f = Path(row[1])
                    if f.is_symlink() or f.parent.resolve() != dest.resolve():
                        continue
                    refs = _download_refs(x[0] for x in con.execute(
                        "select url from downloads_url_chains where id=? order by chain_index", (row[0],)))
                    if refs:
                        found[f.resolve()] = (refs, "ChromeHistory")
        except (OSError, sqlite3.Error):
            pass
    for f in dest.iterdir():
        if f.suffix.lower() not in (".zip", ".srt") or f.is_symlink() or not f.is_file():
            continue
        if f.resolve() in before or f.stat().st_mtime < wall - 1:
            continue
        if f.resolve() not in found:
            try:
                with open(str(f) + ":Zone.Identifier", encoding="utf-8", errors="replace") as z:
                    ads = dict(v.split("=", 1) for v in z.read(8192).splitlines() if "=" in v)
                refs = _download_refs([ads.get("HostUrl", "")])
                if refs:
                    found[f.resolve()] = (refs, "Zone.Identifier")
            except (OSError, ValueError):
                pass
    fresh = []
    for f, (refs, provenance) in found.items():
        if (f in before or f.parent != dest.resolve() or f.is_symlink() or not f.is_file()
                or f.suffix.lower() not in (".zip", ".srt")
                or f.stat().st_mtime < wall - 1 or not 0 < f.stat().st_size <= MAX_DOWNLOAD_BYTES):
            continue
        blob = f.read_bytes()
        fresh.append((blob, {"candidate_refs": refs, "provenance": provenance,
                             "sha256": _digest(blob), "bytes": len(blob), "copied_to_job": True}))
    return fresh


# Same current CLI metadata proof as the cold movie launcher. Keep this installed
# Owner provider self-contained until both independently shipped entries can
# share one pinned helper without breaking older OwnerBridge installs.
def _quota_json(raw):
    def unique(pairs):
        obj = dict(pairs)
        if len(obj) != len(pairs):
            raise ValueError
        return obj
    return json.loads(raw, object_pairs_hook=unique)


def _quota_exhaustion(models, usage, now):
    """Only the observed personal-CLI groups and exact aliases can route."""
    expected = {
        NEON: ("Gemini Neon (Low)", "Gemini Neon",
                              "Gemini Models", "gemini"),
        SONNET: ("Claude Sonnet 5.5 (Medium)", "Claude Sonnet 5.5",
                               "Claude and GPT models", "3p"),
    }
    model_rows = [line.split("\t") for line in models.splitlines()]
    if usage["status"] != "SUCCESS" or usage["command"]["name"] != "usage":
        return False, False
    groups = usage["command"]["data"]["groups"]
    if type(groups) is not list:
        return False, False
    fractions = {}
    for alias, (label, display, name, prefix) in expected.items():
        if [row for row in model_rows if row[0] == alias] != [[alias, label]]:
            return False, False
        matched = []
        for group in groups:
            description = group["description"]
            heading = "Models within this group: "
            if not isinstance(description, str) or not description.startswith(heading):
                return False, False
            if display in description[len(heading):].split(", "):
                matched.append(group)
        if len(matched) != 1 or matched[0]["name"] != name:
            return False, False
        bucket_keys = {prefix+"-weekly":"weekly", prefix+"-5h":"5h"}
        bucket_rows = matched[0]["buckets"]
        if (type(bucket_rows) is not list or len(bucket_rows) != 2
                or {row["id"]:row["window"] for row in bucket_rows} != bucket_keys):
            return False, False
        values = []
        for bucket in bucket_rows:
            value = bucket["remaining_fraction"]
            if type(value) not in (int, float) or not 0 <= value <= 1:
                return False, False
            reset = bucket.get("reset_time")
            if reset is not None or value == 0:
                if type(reset) is not str:
                    return False, False
                reset_at = datetime.fromisoformat(reset.replace("Z", "+00:00"))
                if reset_at.tzinfo is None or reset_at <= now:
                    return False, False
            values.append(value)
        fractions[alias] = values
    return 0 in fractions[NEON], 0 in fractions[SONNET]


def choose_neon_or_sonnet(cli, run, settings, env, *, write_settings):
    """Read metadata with no model prompt; uncertain proof keeps the default."""
    # Session settings are generated in the newly owned nonce directory.
    # Do not override an explicit credits/account route, or a custom CLI shim.
    if Path(cli).suffix.lower() != ".exe":
        return NEON, "QUOTA_UNPROVEN"
    try:
        config = _quota_json(settings.read_bytes())
        if config.get("useG1Credits", False) is not False:
            return NEON, "CREDITS_NOT_DISABLED"
        # Explicitly bind the documented false default in this session only.
        # The metadata calls and eventual model call consume the same file.
        config["useG1Credits"] = False
        write_settings(settings, config)
    except (OSError, ValueError, TypeError, AttributeError, RecursionError):
        raise ValueError("AGY_EN_NATIVE_SESSION_SETTINGS_INVALID") from None

    def metadata(*args):
        out = subprocess.run([cli, "--settings", str(settings), *args],
                             cwd=run, env=env, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=8, check=False)
        if out.returncode != 0 or not 0 < len(out.stdout) <= 65536:
            raise ValueError
        return out.stdout.decode("utf-8-sig")

    try:
        models = metadata("models")
        usage = _quota_json(metadata("usage", "--json"))
        primary_blocked, alternate_blocked = _quota_exhaustion(
            models, usage, datetime.now(timezone.utc))
        if primary_blocked:
            if alternate_blocked:
                return None, "BOTH_MODEL_GROUPS_QUOTA_EXHAUSTED"
            return SONNET, "GEMINI_QUOTA_EXHAUSTED"
    except (OSError, subprocess.TimeoutExpired, ValueError, TypeError,
            KeyError, AttributeError, RecursionError):
        return NEON, "QUOTA_UNPROVEN"
    return NEON, "NO_VERIFIED_QUOTA_SWITCH"


# Keep the native tool surface to one bounded post-click evaluation.
# Frame reads bracket it for same-document custody *during this observation*;
# they say nothing about the document generation at the earlier click.
_HOST_DETAIL_SCRIPT = r"""
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$cancel = [Threading.CancellationTokenSource]::new(3500)
$ws = [System.Net.WebSockets.ClientWebSocket]::new()
function Invoke-DetailCdp($id, $method, $params) {
    $request = @{id=$id; method=$method; params=$params} | ConvertTo-Json -Compress -Depth 5
    $bytes = [Text.Encoding]::UTF8.GetBytes($request)
    [void]$ws.SendAsync([ArraySegment[byte]]::new($bytes),
        [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $cancel.Token).GetAwaiter().GetResult()
    $buffer = [byte[]]::new(4096)
    $data = [IO.MemoryStream]::new()
    try {
        do {
            $chunk = $ws.ReceiveAsync([ArraySegment[byte]]::new($buffer), $cancel.Token).GetAwaiter().GetResult()
            if ($chunk.MessageType -ne [System.Net.WebSockets.WebSocketMessageType]::Text -or
                $data.Length + $chunk.Count -gt 65536) { throw 'DETAIL_CDP_MESSAGE' }
            $data.Write($buffer, 0, $chunk.Count)
        } until ($chunk.EndOfMessage)
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($data.ToArray())
        $response = ConvertFrom-Json -InputObject $text -AsHashtable -Depth 16
        if ($response.id -ne $id -or $null -ne $response.error -or $null -eq $response.result) {
            throw 'DETAIL_CDP_RESPONSE'
        }
        return $response.result
    } finally { $data.Dispose() }
}
try {
    $proxy = [System.Net.WebProxy]::new()
    $target = [Uri]$env:TTV_HOST_DETAIL_WS
    if (!$proxy.IsBypassed($target)) { throw 'DETAIL_CDP_PROXY' }
    $ws.Options.Proxy = $proxy
    [void]$ws.ConnectAsync($target, $cancel.Token).GetAwaiter().GetResult()
    $first = (Invoke-DetailCdp 1 'Page.getFrameTree' @{}).frameTree.frame
    if (!$first.id -or !$first.loaderId -or $first.parentId -or
        $first.url -cne $env:TTV_HOST_DETAIL_URL) { throw 'DETAIL_CDP_FRAME' }
    $world = Invoke-DetailCdp 2 'Page.createIsolatedWorld' @{
        frameId=$first.id; worldName=$env:TTV_HOST_DETAIL_WORLD
    }
    $context = $world.executionContextId
    if (($context -isnot [int] -and $context -isnot [long]) -or $context -le 0) {
        throw 'DETAIL_CDP_CONTEXT'
    }
    $read = Invoke-DetailCdp 3 'Runtime.evaluate' @{
        contextId=$context; expression=$env:TTV_HOST_DETAIL_EXPR; returnByValue=$true; silent=$true
    }
    $last = (Invoke-DetailCdp 4 'Page.getFrameTree' @{}).frameTree.frame
    if ($read.exceptionDetails -or !$read.result.value -or !$last.id -or $last.parentId -or
        $first.id -cne $last.id -or $first.loaderId -cne $last.loaderId -or
        $first.url -cne $last.url) { throw 'DETAIL_CDP_FRAME_CHANGED' }
    $read.result.value | ConvertTo-Json -Compress -Depth 12
} finally {
    $ws.Dispose()
    $cancel.Dispose()
}
"""


def _host_post_click_detail(ps, before, probe, stdout):
    """Supplement missing language, never navigate, send or start a browser."""
    if not isinstance(before, dict) or not re.fullmatch(r"[a-f0-9]{64}", str(before.get("browser", ""))):
        return None
    event, page_id, page_url, _, _ = probe
    try:
        # The retained outcomes only contain completed tools; also check raw
        # trailing call starts and decline ambiguity, including malformed lines.
        terminals = []
        for line in stdout.splitlines()[event+1:]:
            if not line.strip():
                continue
            row = json.loads(line)
            if not isinstance(row, dict):
                return None
            step = row.get("step_update")
            if isinstance(step, dict) and step.get("tool_name"):
                return None
            if row.get("event") == "result":
                terminals.append(row.get("result"))
        if (len(terminals)!=1 or not isinstance(terminals[0], dict)
                or terminals[0].get("status")!="SUCCESS"):
            return None
        snap = _browser_snapshot()
        if snap is None or _digest(repr(snap[:2]).encode()) != before["browser"]:
            return None
        browser, target_id, page_ws, actual_url = snap
        if (not isinstance(browser, str) or not re.fullmatch(
                r"ws://127\.0\.0\.1:9555/devtools/browser/[a-fA-F0-9-]{1,64}", browser)
                or not isinstance(target_id, str) or not re.fullmatch(r"[a-fA-F0-9]{32}", target_id)
                or page_ws != "ws://127.0.0.1:9555/devtools/page/" + target_id
                or actual_url != page_url):
            return None
        expression = ("(() => window === top ? {detail: (" + DETAIL_LANGUAGE_QUERY
                      + ")(), document_epoch_ms: performance.timeOrigin} : null)()")
        env = {k:v for k,v in os.environ.items() if k.lower() not in
               ("http_proxy", "https_proxy", "all_proxy", "no_proxy")}
        env.update(TTV_HOST_DETAIL_WS=page_ws,TTV_HOST_DETAIL_URL=page_url,
                   TTV_HOST_DETAIL_EXPR=expression,TTV_HOST_DETAIL_WORLD="ttv-detail-"+secrets.token_hex(16))
        result = subprocess.run([ps, "-NoProfile", "-NonInteractive", "-Command", _HOST_DETAIL_SCRIPT],
                                env=env, capture_output=True, timeout=5, check=False)
        if (result.returncode or not 0 < len(result.stdout) <= 65536 or _browser_snapshot() != snap):
            return None
        value = _quota_json(result.stdout.decode("utf-8", errors="strict"))
        if (type(value) is not dict or set(value) != {"detail", "document_epoch_ms"}
                or type(value["detail"]) is not dict
                or type(value["document_epoch_ms"]) not in (int,float)
                or not 0 < value["document_epoch_ms"] < 10**15):
            return None
        return HostPostClickDetail(event, page_id, value["document_epoch_ms"], value["detail"])
    except (OSError, ValueError, TypeError, AttributeError, KeyError, RecursionError, subprocess.SubprocessError):
        return None


def run_windows(request, run, profile, duration, fps):
    """Execute one bounded CLI call; never retry or infer file from final JSON."""
    task_started=time.monotonic()
    timing={}
    if os.name != "nt" or any(os.environ.get(k, "").lower() == "true" for k in ("CI", "GITHUB_ACTIONS")):
        _hold("WINDOWS_OWNER_REQUIRED")
    ps = shutil.which("pwsh")
    if not ps or not profile.is_dir() or profile.is_symlink():
        _hold("PROFILE_REQUIRED")
    cli = preflight_antigravity()
    env = dict(os.environ)
    for k in ("GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GEMINI_BASE_URL",
              "AGY_ADC_AUTH", "GOOGLE_CLOUD_PROJECT", "GOOGLE_CLOUD_QUOTA_PROJECT"):
        env.pop(k, None)
    model = _validated_antigravity_alias(request.model, request.thinking_level)
    override = None
    try:
        if model == NEON:
            # _acquire has already claimed and exclusively created this run.
            # Never turn retained/unknown trials into a second acquisition.
            selection = run / "model-selection.json"
            if selection.exists() or selection.is_symlink():
                _hold("MODEL_ROUTE_ALREADY_PINNED")
            override = _session_settings(run, Path.home())
            model, reason = choose_neon_or_sonnet(
                cli, run, override, env, write_settings=_write)
            if model == SONNET:
                model = _validated_antigravity_alias(SONNET, "medium")
            with selection.open("x", encoding="utf-8") as f:
                json.dump({"schema":"TTV-AGY-EN-MODEL-SELECTION-V1",
                           "requested_model":model,"reason":reason}, f,
                          separators=(",", ":"))
                f.flush()
                os.fsync(f.fileno())
            if model is None:
                raise NativeTerminalQuotaBlocked("AGY_EN_NATIVE_QUOTA_EXHAUSTED")
        host = _verify_browser(ps, profile)
        # Keep the session-local settings argument and existing unknown-effect
        # handling. Explicit nondefault models are never quota-routed.
        if override is None:
            override = _session_settings(run, Path.home())
        env.update(TTV_AGY_CLI=str(cli), TTV_AGY_MODEL=model)
        dest = _download_destination(profile)
        before = {f.resolve() for f in dest.iterdir()}
        baseline = _download_observation(profile, dest)
        prompt = run / "prompt.txt"
        prompt.write_text(request.prompt(duration_seconds=duration, fps=fps), encoding="utf-8")
        env.update(TTV_AGY_PROMPT=str(prompt), TTV_SESSION_SETTINGS=str(override))
        cmd = "$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
        wall = time.time()
        _write(run / "provider.started.json", {"started": wall})
        cli_started=time.monotonic()
        timing["pre_cli_ms"]=round((cli_started-task_started)*1000)
        with (run / "agy-stdout.jsonl").open("xb") as out, (run / "agy-stderr.txt").open("xb") as err:
            completed = run_observed_cli([ps, "-NoProfile", "-NonInteractive", "-Command", cmd],
                run=run, started=cli_started, env=env, cwd=run, stdout=out, stderr=err, timeout=420)
        cli_completed=time.monotonic()
        timing["cli_ms"]=round((cli_completed-cli_started)*1000)
        if completed.returncode:
            _hold("CLI_RESULT_UNKNOWN")
        stream = run / "agy-stdout.jsonl"
        if not 0 < stream.stat().st_size <= MAX_JSON:
            _hold("STREAM_INVALID")
        stdout = stream.read_text(encoding="utf-8", errors="strict")
        try:
            outcomes = _observed_outcomes(stdout, host)
        except AgyEnglishUnavailable as exc:
            if str(exc) != "AGY_EN_NATIVE_ACCESS_BLOCKED":
                raise
            # Do not continue navigating, download, or bypass an access denial.
            # Reuse the existing no-effect reconciliation: completed CLI,
            # complete trace/final result, and stable local download evidence.
            if _finish_no_source(stdout, profile, dest, baseline, run,
                                 expected="ACCESS_BLOCKED"):
                raise NativeTerminalAccessBlocked("AGY_EN_NATIVE_ACCESS_BLOCKED") from None
            raise
        timing["parse_ms"]=round((time.monotonic()-cli_completed)*1000)
        download_observation_started=time.monotonic()
        fresh = []
        for attempt in range(12):
            fresh = _fresh_downloads(profile, dest, before, wall)
            if fresh:
                break
            time.sleep(1)
        if not fresh and _finish_no_source(stdout, profile, dest, baseline, run):
            raise NativeTerminalNoSource("AGY_EN_NATIVE_NO_SOURCE")
        if len(fresh) != 1:
            # Classify a completed failed navigation separately from no-source.
            # A real download, even an ambiguous one, still uses the existing
            # artifact verification and unknown-effect rules.
            if not fresh and any(row["tool"] == "navigate_page" and row["error"]
                                 for row in outcomes):
                _hold("NAVIGATION_FAILED")
            _hold("DOWNLOAD_UNVERIFIED")
        data, artifact = fresh[0]
        timing["artifact_observation_ms"]=round((time.monotonic()-download_observation_started)*1000)
        # Private copy is independently read back by the durable producer.
        post = None
        try:
            probe = filter_gate(outcomes, (artifact,)).get("host_post_click_probe")
            if probe is not None:
                post = _host_post_click_detail(ps, baseline, probe, stdout)
        except (TypeError, ValueError, KeyError, AttributeError):
            # Preserve evidence and the existing known source-rejected path
            # for a completed download even if qualification is malformed.
            pass
        return BrowserEvidence(request.media, duration, fps, outcomes, (artifact,), data, True, post)
    finally:
        # Best-effort diagnostic sidecar, not a new product gate.
        try:
            timing["total_observed_ms"]=round((time.monotonic()-task_started)*1000)
            if "pre_cli_ms" in timing and "cli_ms" not in timing:
                timing["cli_incomplete_observed_ms"]=round((time.monotonic()-cli_started)*1000)
            _write(run/"cli-timing.json",{"schema":"TTV-CLI-PHASE-TIMING-V1",**timing})
        except OSError:
            pass
        if override is not None:
            override.unlink(missing_ok=True)



def _completed_search_failure(run):
    """Read the existing terminal and synchronous CLI completion receipts."""
    terminal = _json(run / "terminal.json", 4096)
    if (terminal.get("status") != "RESULT_UNKNOWN_REVIEW_REQUIRED"
            or terminal.get("reason") not in (
                "AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED", "AGY_EN_NATIVE_NAVIGATION_FAILED")
            or any((run / name).exists() or (run / name).is_symlink()
                   for name in ("download.bin", "evidence.json", "verified.json"))):
        return None
    timing = _json(run / "cli-timing.json", 4096)
    wall = _json(run / "provider.started.json", 4096).get("started")
    if (timing.get("schema") != "TTV-CLI-PHASE-TIMING-V1"
            or type(timing.get("cli_ms")) is not int or timing["cli_ms"] < 0
            or type(wall) not in (int, float) or not 0 < wall <= time.time()):
        return None
    return wall


def _closed_subtitle_browser(profile):
    """Read-only observation of the dedicated browser's physical absence.

    This does not establish a provider result or allow same-film replay.
    Unbound AGY processes remain ambiguous; unrelated Chrome ports are not
    considered subtitle browser ownership.
    """
    if os.name != "nt":
        return False
    ps = shutil.which("pwsh")
    if not ps:
        return False
    env = dict(os.environ, TTV_NATIVE_PROFILE=str(profile))
    script = r"""
$ErrorActionPreference='Stop'
$profile=$env:TTV_NATIVE_PROFILE
$listen=@(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object {$_.LocalPort -eq 9555})
$active=@(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
    $_.ProcessId -ne $PID -and (
      $_.Name -match '^(agy|agy-cli)(\.exe)?$' -or
      ($_.Name -eq 'chrome.exe' -and $_.CommandLine -and
       $_.CommandLine.IndexOf($profile,[StringComparison]::OrdinalIgnoreCase) -ge 0) -or
      ([string]$_.CommandLine -match '(?i)TTV_AGY_PROMPT|TTV_SESSION_SETTINGS|--output-format\s+stream-json|chrome-devtools-mcp.*9555')
    )
})
if($listen.Count -eq 0 -and $active.Count -eq 0){'ABSENT'}else{'BUSY'}
"""
    try:
        result = subprocess.run([ps, "-NoProfile", "-NonInteractive", "-Command", script],
                                env=env, capture_output=True, text=True, timeout=10)
        return result.returncode == 0 and result.stdout.strip() == "ABSENT"
    except (OSError, subprocess.SubprocessError):
        return False


def _closed_failed_search(profile, run):
    """Separate physical browser custody from an unresolved film result.

    Only a completed CLI search failure, absent dedicated browser/AGY and
    no observed partial download permits release for a different film.
    Keep the original job intact, including late artifacts and terminal.
    Never use a locked History DB as proof of NO_SOURCE or no download.
    """
    try:
        if _completed_search_failure(run) is None or not _closed_subtitle_browser(profile):
            return False
        dest = _download_destination(profile)
        if any(p.is_symlink() or p.suffix.lower() in (".crdownload", ".part", ".tmp", ".download")
               for p in dest.iterdir()):
            return False
        return _closed_subtitle_browser(profile)
    except (OSError, ValueError, TypeError, AttributeError, AgyEnglishUnavailable):
        return False


def _completed_download_failure_idle(profile, run):
    """A completed failed invocation can be retried on a new Owner request.

    Do not require a live CDP session or inspect unrelated Downloads files.
    The existing browser lock and terminal receipt exclude a running CLI;
    preserve active downloads or completed provider downloads for review.
    """
    try:
        wall = _completed_search_failure(run)
        if wall is None:
            return False
        cutoff = int((wall + 11644473600) * 1000000)
        history = profile / "Default/History"
        if not history.is_file() or history.is_symlink():
            return False
        with closing(sqlite3.connect(history.resolve().as_uri() + "?mode=ro", uri=True, timeout=3)) as con:
            rows = con.execute("select id,state from downloads where start_time>=?", (cutoff,))
            for download_id, state in rows:
                if state not in (1, 2, 3):
                    return False
                if state == 1 and _download_refs(row[0] for row in con.execute(
                        "select url from downloads_url_chains where id=? order by chain_index",
                        (download_id,))):
                    return False
        return True
    except (OSError, ValueError, TypeError, AttributeError, sqlite3.Error, AgyEnglishUnavailable):
        return False


def _explicit_reset_browser_idle(profile, run):
    """Explicit new generation, not automatic retry of an unknown request.
    A terminal receipt plus process and download observations prove idle;
    completed artifacts and unknown-result receipts stay in the old namespace.
    """
    from owner_session_bridge import reset_external_idle
    try:
        terminal = _json(run / "terminal.json", 4096)
        if (terminal.get("status") != "RESULT_UNKNOWN_REVIEW_REQUIRED"
                or "ACCESS_BLOCKED" in str(terminal.get("reason", ""))):
            return False
        wall = _json(run / "provider.started.json", 4096).get("started")
        if type(wall) not in (int, float) or not 0 < wall <= time.time():
            return False
        if not reset_external_idle():
            return False
        history = profile / "Default/History"
        if not history.is_file() or history.is_symlink():
            return False
        cutoff = int((wall + 11644473600) * 1000000)
        with closing(sqlite3.connect(history.resolve().as_uri() + "?mode=ro", uri=True, timeout=3)) as con:
            if any(state not in (1, 2, 3) for (state,) in con.execute(
                    "select state from downloads where start_time>=?", (cutoff,))):
                return False
        dest = _download_destination(profile)
        if not dest.is_dir() or any(p.suffix.lower() == ".crdownload" for p in dest.iterdir()):
            return False
        return reset_external_idle()
    except (OSError, ValueError, TypeError, AttributeError, sqlite3.Error, AgyEnglishUnavailable):
        return False


class NativeBrowserProducer:
    """Existing Owner callback. Durable unknown-effect marker blocks replay.

    On success the exact job evidence is retained, so a crash after acquisition
    but before catalog/checkpoint creation does not trigger another AGY request.
    Browser serialization does not serialize the separate LEAN120 workers.
    """
    def __init__(self, *, profile, probe, execute=run_windows):
        self.profile = profile
        self.probe = probe
        self.execute = execute
        self._browser_lock = Lock()
        self._priority_lock = Lock()
        self._g1_waiting = 0

    def __call__(self, request, cache_root):
        # Announce G1 before waiting for the single browser.
        with self._priority_lock:
            self._g1_waiting += 1
        try:
            with self._browser_lock:
                rejection = _read_rejection(cache_root, request.media)
                if rejection is not None:
                    request = replace(request, excluded_candidate_id=rejection["candidate_id"],
                                      excluded_source_sha256=rejection["source_sha256"])
                try:
                    return self._acquire(request, cache_root)
                except ConfirmedCandidateMismatch:
                    if rejection is not None:
                        raise
                    rejection = _read_rejection(cache_root, request.media)
                    if rejection is None:
                        raise
                    retry = replace(request, excluded_candidate_id=rejection["candidate_id"],
                                      excluded_source_sha256=rejection["source_sha256"])
                    return self._acquire(retry, cache_root)
        finally:
            with self._priority_lock:
                self._g1_waiting -= 1

    def reconcile_reset_pending(self, job):
        """Reuse the existing completed-download-failure idle proof only.
        Never remove another film's browser custody or interrupt a process.
        """
        if self.execute is not run_windows or not self._browser_lock.acquire(blocking=False):
            return False
        try:
            pending = job.parent / "browser.pending"
            if (job.is_symlink() or job.parent.is_symlink() or not job.is_dir()
                    or pending.is_symlink() or not pending.is_file()
                    or pending.stat().st_size > 256
                    or pending.read_text("utf-8").strip() != job.name):
                return False
            if not (_completed_download_failure_idle(self.profile, job)
                    or _explicit_reset_browser_idle(self.profile, job)):
                return False
            # Retain the old job and all audit bytes. A reset switches its
            # namespace; if that fails, old acquisition still fails closed.
            pending.unlink()
            return True
        finally:
            self._browser_lock.release()

    def _g1_pending(self):
        with self._priority_lock:
            return self._g1_waiting > 0


    def _acquire(self, request, cache_root):
        run = _job(cache_root, request.media)
        parent = run.parent
        parent.mkdir(parents=True, exist_ok=True)
        if parent.is_symlink() or run.is_symlink():
            _hold("PRIVATE_ROOT_INVALID")
        pending = parent / "browser.pending"
        if run.is_dir() and (run / "verified.json").is_file():
            proof, asset = _retained_verified(run, request.media)
            if proof.media != request.media:
                _hold("RETAINED_MEDIA_MISMATCH")
            # Recover the narrow crash window after a verified receipt but
            # before releasing this job\'s browser claim. Never clear another job.
            if pending.is_file() and not pending.is_symlink() and pending.read_text("utf-8") == run.name:
                pending.unlink()
            return proof
        # A NEW Owner request may recover a completed no-artifact failure.
        # The existing single Owner/browser lock serializes this reconciliation.
        # Never replay an old event, discard a late download, or clear a live claim.
        if self.execute is run_windows and pending.is_file() and not pending.is_symlink():
            prior_key = pending.read_text("utf-8").strip()
            if re.fullmatch(r"[0-9a-f]{64}", prior_key):
                prior = parent / prior_key
                if prior.is_dir() and not prior.is_symlink():
                    if _completed_download_failure_idle(self.profile, prior):
                        if pending.read_text("utf-8").strip() == prior_key:
                            prior.rename(parent / (prior_key + ".download-failed-" + uuid.uuid4().hex))
                            pending.unlink()
                    elif prior_key != run.name and _closed_failed_search(self.profile, prior):
                        # The previous result is still unknown; retain the
                        # whole job in its original namespace. Only release
                        # physical browser custody for a different request.
                        if pending.read_text("utf-8").strip() == prior_key:
                            pending.unlink()
        # Recover only a known no-call attempt and preserve its audit.
        recover = False
        legacy_no_source = False
        if run.exists():
            # A reconciled terminal NO_SOURCE is a stable acquisition result.
            # Resume it without probing, launching AGY or changing the receipt.
            # Unverified terminal/unknown/access-blocked attempts keep HOLD.
            if retained_native_no_source(cache_root, request.media, multilingual=True):
                raise NativeTerminalNoSource("AGY_EN_NATIVE_NO_SOURCE")
            legacy_no_source = (not (run / "search_scope.json").exists()
                                and not (run / "search_scope.json").is_symlink()
                                and retained_native_no_source(cache_root, request.media)
                                and not pending.exists() and not pending.is_symlink())
            terminal = _json(run / "terminal.json", 4096)
            recover = legacy_no_source or (terminal.get("status") == "PRE_PROVIDER_BLOCKED"
                       and not (run / "provider.started.json").exists()
                       and not (run / "provider.started.json").is_symlink()
                       and not pending.exists() and not pending.is_symlink())
            if not recover:
                _hold("PRIOR_ATTEMPT_REVIEW_REQUIRED")
        try:
            duration, fps = self.probe(request.media)
            if not _valid_probe(duration, fps) and (duration, fps) != (None, None):
                raise AgyEnglishUnavailable("AGY_EN_NATIVE_VIDEO_PROBE_REQUIRED")
        except (AgyEnglishUnavailable, OwnerTorrServerReadError, OSError, TimeoutError) as exc:
            if str(exc) in ("AGY_EN_NATIVE_MEDIA_CHANGED", "AGY_EN_NATIVE_MEDIA_ID_INVALID"):
                raise
            raise NativeNoCall("AGY_EN_NATIVE_PRE_PROVIDER_BLOCKED") from None
        # One cross-process browser claim. Do not automatically remove a stale
        # marker: PowerShell timeout may leave a native descendant alive.
        try:
            with pending.open("x", encoding="utf-8") as f:
                f.write(run.name)
                f.flush()
                os.fsync(f.fileno())
        except FileExistsError:
            _hold("BROWSER_BUSY_OR_UNKNOWN")
        completed_artifact = False
        host_read_used = False
        try:
            if recover:
                suffix = ".en-no-source-" if legacy_no_source else ".preprovider-"
                run.rename(parent / (run.name + suffix + uuid.uuid4().hex))
            run.mkdir()
            _write(run / "search_scope.json", {"scope": "all_languages"})
            proof = self.execute(request, run, self.profile, duration, fps)
            # A returned synchronous browser receipt proves the invocation
            # finished. A later source-quality rejection is not an uncertain
            # browser effect. Keep the raw evidence even if the gate rejects.
            completed_artifact = isinstance(proof, BrowserEvidence)
            host_read_used = completed_artifact and proof.host_post_click is not None
            if not completed_artifact or (proof.duration_seconds, proof.fps) != (duration, fps):
                _hold("PROBE_BINDING_MISMATCH")
            with (run / "download.bin").open("xb") as f:
                f.write(proof.download_bytes)
                f.flush()
                os.fsync(f.fileno())
            if (run / "download.bin").read_bytes() != proof.download_bytes:
                _hold("ARTIFACT_READBACK_MISMATCH")
            evidence = {"media": asdict(request.media), "duration": duration,
                "fps": fps, "outcomes": proof.outcomes, "artifacts": proof.artifacts}
            if proof.host_post_click is not None:
                evidence["host_post_click"] = asdict(proof.host_post_click)
            _write(run / "evidence.json", evidence)
            observation = {}
            asset = verify_evidence(request, proof, observation=observation, reject_bound_conflict=True)
            evidence["timeline_observation"] = observation
            _write(run / "evidence.json", evidence)
            _write(run / "verified.json", _receipt(request.media, asset))
            if self.execute is run_windows:
                close_completed_browser(shutil.which("pwsh"), self.profile, 9555, run)
            pending.unlink()
            return proof
        except Exception as exc:
            quota_blocked = (self.execute is run_windows
                             and isinstance(exc, NativeTerminalQuotaBlocked)
                             and not (run / "provider.started.json").exists())
            pre_provider = (self.execute is run_windows and not quota_blocked
                            and not (run / "provider.started.json").exists())
            terminal_no_source = isinstance(exc, NativeTerminalNoSource)
            terminal_access_blocked = isinstance(exc, NativeTerminalAccessBlocked)
            known = (completed_artifact or quota_blocked or pre_provider
                     or terminal_no_source or terminal_access_blocked)
            status = ("QUOTA_BLOCKED" if quota_blocked else
                      "PRE_PROVIDER_BLOCKED" if pre_provider else
                      "ACCESS_BLOCKED" if terminal_access_blocked else
                      "NO_SOURCE" if terminal_no_source else
                      "SOURCE_REJECTED" if completed_artifact else "RESULT_UNKNOWN_REVIEW_REQUIRED")
            if run.is_dir():
                code = str(exc) if isinstance(exc, AgyEnglishUnavailable) and re.fullmatch(r"AGY_EN_[A-Z0-9_]+", str(exc)) else None
                _write(run / "terminal.json", {"status": status,
                    "error_type": type(exc).__name__, "reason": code})
            if known:
                if self.execute is run_windows and (completed_artifact or terminal_no_source or terminal_access_blocked):
                    close_completed_browser(shutil.which("pwsh"), self.profile, 9555, run)
                if (isinstance(exc, ConfirmedCandidateMismatch) and request.excluded_candidate_id is None
                        and not host_read_used):
                    _write(_rejection_path(run), {
                        "schema": "TTV-NATIVE-OWNER-REJECTION-V1", "filename": request.media.filename,
                        "candidate_id": exc.candidate_id, "source_sha256": exc.source_sha256,
                    })
                pending.unlink()
                if isinstance(exc, ConfirmedCandidateMismatch) and not host_read_used:
                    raise
                # A Host-corroborated attempt remains one provider invocation;
                # never promote a post-read rejection into an automatic search.
                if quota_blocked:
                    raise NativeTerminalQuotaBlocked("AGY_EN_NATIVE_QUOTA_EXHAUSTED") from None
                if pre_provider:
                    raise NativeNoCall("AGY_EN_NATIVE_PRE_PROVIDER_BLOCKED") from None
                if terminal_no_source:
                    raise NativeTerminalNoSource("AGY_EN_NATIVE_NO_SOURCE") from None
                if terminal_access_blocked:
                    raise NativeTerminalAccessBlocked("AGY_EN_NATIVE_ACCESS_BLOCKED") from None
                raise AgyEnglishUnavailable("AGY_EN_NATIVE_" + status) from None
            if isinstance(exc, AgyEnglishUnavailable) and str(exc) == "AGY_EN_NATIVE_ACCESS_BLOCKED":
                # Keep the unknown-effect claim, but expose the actual failed boundary.
                raise AgyEnglishUnavailable("AGY_EN_NATIVE_ACCESS_BLOCKED_RESULT_UNKNOWN") from None
            if isinstance(exc, AgyEnglishUnavailable) and str(exc) == "AGY_EN_NATIVE_TOOL_PERMISSION_ACCESS_BLOCKED":
                # Do not reclassify a denied tool as recoverable navigation.
                raise AgyEnglishUnavailable("AGY_EN_NATIVE_TOOL_PERMISSION_ACCESS_BLOCKED") from None
            if isinstance(exc, AgyEnglishUnavailable) and str(exc) == "AGY_EN_NATIVE_NAVIGATION_FAILED":
                raise AgyEnglishUnavailable("AGY_EN_NATIVE_NAVIGATION_FAILED") from None
            raise AgyEnglishUnavailable("AGY_EN_NATIVE_RESULT_UNKNOWN") from None


def owner_native_runner(reader):
    """BT26's dedicated enrolled profile; no new browser or scheduled task."""
    root = Path(os.environ["LOCALAPPDATA"]) / "TorrentTVVietsub/NativeBrowserTest/CDP9555Profile"
    return NativeBrowserProducer(profile=root, probe=lambda media: probe_selected(reader, media))
