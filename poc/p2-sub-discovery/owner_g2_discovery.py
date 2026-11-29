"""G2.1 metadata and authorized release selection in the existing Owner AGY session.

The trusted Owner caller establishes C1.5/C5 source and content authority.
Selection mode returns an Owner-private locator for permitted media only.
No download, torrent add, play, network ingress or scheduler here.
Production G2 uses its own browser profile/port and cache; legacy direct calls are unchanged.
"""
from __future__ import annotations

from dataclasses import dataclass, asdict
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import uuid
import time
from itertools import islice
from urllib.parse import urlsplit
from urllib.request import Request, build_opener, ProxyHandler

from agy_owner_warm_session import OwnerAgyWarmSession, WarmSessionError, warm_reason


@dataclass(frozen=True)
class MovieQuery:
    title: str
    year: int
    resolution: str = "1080p"
    select_release: bool = False
    media_authorized: bool = False
    play: bool = False
    codec: str | None = None
    release_contains: str | None = None
    # Optional independently verified release identity from the trusted caller.
    # Never taken from AGY output; only used if the source omits the year.
    verified_release_hash: str | None = None


MAX_BATCH = 2
# Independent budgets, at most two turns, no automatic retries.
TURN_SECONDS = 120


class G2BatchReview(WarmSessionError):
    """A failed batch retains verified completed rows, not a success verdict."""

    def __init__(self, reason, rows, *, browser_restored, cleanup_reason=None):
        super().__init__(reason)
        self.reason = reason
        self.rows = tuple(rows)
        self.browser_restored = browser_restored
        self.cleanup_reason = cleanup_reason


def _source(url):
    u = urlsplit(url)
    if (u.scheme != "https" or not u.hostname or "." not in u.hostname
            or u.username or u.password or u.port not in (None, 443)
            or u.fragment or u.hostname.endswith((".local", ".localhost", ".internal"))):
        raise ValueError("G2_SOURCE_NOT_PUBLIC_HTTPS")
    try:
        ipaddress.ip_address(u.hostname)
    except ValueError:
        return u.hostname.lower()
    raise ValueError("G2_SOURCE_NOT_PUBLIC_HTTPS")


def _query(q):
    if (not isinstance(q, MovieQuery) or not isinstance(q.title, str)
            or not q.title.strip() or len(q.title) > 200
            or type(q.year) is not int or not 1900 <= q.year <= 2100
            or q.resolution not in ("720p", "1080p", "2160p")
            or any(type(v) is not bool for v in (q.select_release, q.media_authorized, q.play))
            or (q.select_release and not q.media_authorized)
            or (not q.select_release and (q.media_authorized or q.play or q.codec is not None or q.release_contains is not None))
            or (q.verified_release_hash is not None and (not q.select_release
                or not isinstance(q.verified_release_hash, str)
                or not re.fullmatch(r"[a-f0-9]{40}", q.verified_release_hash)))
            or (q.codec is not None and q.codec not in ("H264", "H265", "AV1", "VP9"))
            or (q.release_contains is not None and (not isinstance(q.release_contains, str)
                or not q.release_contains.strip() or len(q.release_contains) > 160))):
        raise ValueError("G2_QUERY_INVALID")
    return q


def _normalized(s):
    return " ".join(s.casefold().split())


def _identity_matches(row, query, picked=None):
    title, year = row.get("title"), row.get("year")
    if not isinstance(title, str) or _normalized(title) != _normalized(query.title):
        return False
    if type(year) is int and year == query.year:
        return True
    # Null year is missing metadata, not evidence of another film. Allow
    # independently bound exact release only; never override a conflicting year.
    if year is not None or not query.select_release or not query.verified_release_hash:
        return False
    link = row.get("link")
    if link is None and isinstance(picked, dict) and picked.get("release_name") == row.get("release_name"):
        link = picked.get("link")
    return _link_hash(link) == query.verified_release_hash


def _metadata(payload, query, request_id):
    if payload.get("request_id") != request_id:
        raise WarmSessionError("G2_RESULT_REQUEST_MISMATCH")
    status = payload.get("status")
    if status not in ("MATCH_FOUND", "NO_MATCH", "ACCESS_BLOCKED", "UNKNOWN"):
        raise WarmSessionError("G2_RESULT_STATUS_INVALID")
    candidates = payload.get("candidates")
    if not isinstance(candidates, list) or len(candidates) > 100:
        raise WarmSessionError("G2_RESULT_CANDIDATES_INVALID")
    rows = []
    for row in candidates:
        if not isinstance(row, dict):
            raise WarmSessionError("G2_RESULT_ROW_INVALID")
        if not _identity_matches(row, query, payload.get("selected")):
            continue
        def number(key):
            value = row.get(key)
            return value if type(value) is int and value >= 0 else None
        resolution = row.get("resolution")
        resolution = resolution if resolution in ("720p", "1080p", "2160p") else None
        codec = row.get("codec")
        codec = codec if codec in ("H264", "H265", "AV1", "VP9") else None
        size, seeds = number("size_mb"), number("seeds")
        rows.append({"title": query.title, "year": query.year, "resolution": resolution,
                     "size_mb": size, "seeds": seeds, "codec": codec,
                     "requested_resolution": resolution == query.resolution,
                     "preferred_size": size is not None and 5000 <= size <= 12000})
    rows.sort(key=lambda r: _release_rank(r, query), reverse=True)
    if status != "MATCH_FOUND":
        rows = []
    if status == "MATCH_FOUND" and not rows:
        status = "NO_EXACT_MATCH_REPORTED"
    return {"status": status, "candidates": rows, "evidence": "MODEL_REPORTED_METADATA"}


def _link_hash(link):
    """Validate the same v1 BTIH magnet representation accepted by G2.2."""
    import base64
    from urllib.parse import parse_qs
    if not isinstance(link, str) or len(link) > 16384 or any(ord(c) <= 32 for c in link):
        return None
    try:
        u = urlsplit(link)
        xt = parse_qs(u.query).get("xt", [])
        if u.scheme != "magnet" or u.netloc or u.path or u.fragment or len(xt) != 1:
            return None
        prefix, value = xt[0][:9], xt[0][9:]
        if prefix.lower() != "urn:btih:":
            return None
        if re.fullmatch(r"[a-fA-F0-9]{40}", value):
            return value.lower()
        if re.fullmatch(r"[A-Z2-7]{32}", value.upper()):
            return base64.b32decode(value.upper()).hex()
    except (ValueError, TypeError):
        pass
    return None


def _observed_locator(trace, source_host, release_name, link, *, verified_release_hash=None):
    """Check the actual same-turn, page-bound browser output, not AGY's final prose.

    This attests that the locator and release label were reported in a fresh
    source read. An independently verified release hash permits plain source
    output; otherwise require a release/link pair from the same source row.
    This does not establish media rights, actual bytes or peer rate.
    """
    from agy_owner_warm_session import _page_argument, _source_page
    from html import unescape
    target = _link_hash(link)
    if target is None or not isinstance(release_name, str) or not release_name.strip():
        return False
    independently_bound = verified_release_hash is not None and target == verified_release_hash
    pending = None
    page = None
    if not trace.is_file() or trace.is_symlink() or trace.stat().st_size > 16 * 1024 * 1024:
        return False
    with trace.open(encoding="utf-8") as stream:
        for line in stream:
            try:
                st = json.loads(line).get("step_update")
            except (ValueError, AttributeError):
                continue
            if not isinstance(st, dict) or st.get("tool_name") != "call_mcp_tool":
                continue
            info = st.get("tool_info")
            if not isinstance(info, dict):
                continue
            params = info.get("parameters")
            if isinstance(params, dict) and params.get("ToolName"):
                server = next((params[k] for k in ("ServerName", "Server", "serverName", "server")
                               if isinstance(params.get(k), str)), None)
                pending = (params["ToolName"], server, _page_argument(params))
            if "output" not in info and not info.get("error"):
                continue
            if pending and pending[1] == "ttv-browser" and not (info.get("error") or st.get("error")):
                output = info.get("output")
                if pending[0] == "list_pages":
                    page = _source_page(output, source_host)
                elif (pending[0] in ("evaluate_script", "take_snapshot") and page is not None
                      and pending[2] == page and isinstance(output, str)):
                    visible = unescape(output)
                    # Actual native trace may be a snapshot, not JSON. The
                    # independently verified identity binds this exact locator.
                    if independently_bound and _normalized(release_name) in _normalized(visible) and link in visible:
                        return True
                    # Without independent identity, accept an explicit source
                    # row only, never unrelated labels/links on a whole page.
                    # MCP tools may wrap JSON in a text/code-fence envelope.
                    # Ordinary Markdown link or same-row table text also binds
                    # a release label and locator, without a JSON-only recipe.
                    if any(_normalized(m.group(1)) == _normalized(release_name)
                           and m.group(2) == link for m in re.finditer(r'\[([^\]\r\n]+)\]\((magnet:[^\s)]+)\)', visible)):
                        return True
                    decoder = json.JSONDecoder()
                    for start in re.finditer(r"\{", output):
                        try:
                            observed, _ = decoder.raw_decode(output, start.start())
                        except ValueError:
                            continue
                        if (isinstance(observed, dict)
                                and isinstance(observed.get("release_name"), str)
                                and isinstance(observed.get("link"), str)
                                and _normalized(observed["release_name"]) == _normalized(release_name)
                                and unescape(observed["link"]) == link):
                            return True
            pending = None
    return False


def _release_rank(row, query):
    # Lexicographic priority: quality, then reported seeds, then soft size.
    # Exact resolution wins; otherwise nearest known height, then unknown.
    # At an equal distance prefer the lower height for easier playback.
    heights = {"720p": 720, "1080p": 1080, "2160p": 2160}
    requested = heights[query.resolution]
    height = heights.get(row.get("resolution")) if isinstance(row.get("resolution"), str) else None
    quality = (height is not None, -abs(height-requested) if height is not None else -9999,
               height is not None and height <= requested,
               query.codec is None or row.get("codec") == query.codec)
    seeds = row.get("seeds")
    seeds = seeds if type(seeds) is int and seeds >= 0 else -1
    size = row.get("size_mb")
    preferred = type(size) is int and 5000 <= size <= 12000
    if query.select_release and query.media_authorized is True:
        # 1080p and 4K are peers in the preferred class. Reported seeds
        # outrank the soft size preference; neither is an admission gate.
        # Preserve the existing requested-resolution/codec tie break.
        return (height in (1080, 2160), seeds, preferred, quality)
    return (quality, seeds, preferred)


def _selected_metadata(payload, query, request_id, source_host, trace):
    """Choose the best available, authorized, source-observed exact-film release.

    Quality and size are preferences, never elimination conditions.
    If AGY's nominated winner is unusable, select the next observed release
    from this same turn rather than discard a viable exact-film candidate.
    """
    meta = _metadata(payload, query, request_id)
    if not query.select_release or query.media_authorized is not True:
        raise WarmSessionError("G2_MEDIA_AUTHORITY_REQUIRED")
    if meta["status"] in ("ACCESS_BLOCKED", "UNKNOWN"):
        return meta
    picked = payload.get("selected")
    ranked = []
    for row in payload["candidates"]:
        name = row.get("release_name")
        if (not _identity_matches(row, query, picked)
                or not isinstance(name, str) or not name.strip() or len(name) > 300):
            continue
        # Explicit release marker identifies the requested release, if supplied.
        if (query.release_contains is not None and
                _normalized(query.release_contains) not in _normalized(name)):
            continue
        link = row.get("link")
        if link is None and isinstance(picked, dict) and picked.get("release_name") == name:
            link = picked.get("link")
        target = _link_hash(link)
        if target is not None:
            ranked.append((_release_rank(row, query), name, link, target, row))
    # Stable source-independent tie break; no extra provider request.
    ranked.sort(key=lambda x: (x[1].casefold(), x[3]))
    ranked.sort(key=lambda x: x[0], reverse=True)
    for _, name, link, target, row in ranked:
        if not _observed_locator(trace, source_host, name, link,
                                 verified_release_hash=query.verified_release_hash):
            continue
        resolution = row.get("resolution")
        if resolution not in ("720p", "1080p", "2160p"):
            resolution = None
        return {**meta, "status": "SELECTION_READY", "release_name": name,
                "evidence": "MODEL_REPORTED_METADATA_BOUND_LOCATOR",
                "identity_evidence": ("TRUSTED_RELEASE_HASH" if row.get("year") is None
                                      else "REPORTED_TITLE_YEAR"),
                "selected_resolution": resolution,
                "quality_fallback": resolution != query.resolution,
                "selection": {"link": link, "expected_hash": target,
                              "title": query.title, "source_authorized": True,
                              "media_authorized": True, "release_matched": True,
                              "file_id": None}}
    # No usable locator is fundamentally different from a quality compromise.
    if meta["status"] == "MATCH_FOUND" or ranked:
        return {**meta, "status": "SELECTED_LOCATOR_UNVERIFIED"}
    return meta



def _cold_context(query, *, source_url, authorized_source, process_state):
    query = _query(query)
    if (authorized_source is not True or not query.select_release
            or query.media_authorized is not True or query.play):
        raise ValueError("G2_COLD_SELECTION_AUTHORITY_REQUIRED")
    source_host = _source(source_url)
    if process_state != "EXITED":
        raise WarmSessionError("G2_COLD_PROCESS_UNVERIFIED")
    return query, source_host


def _cold_final(trace):
    if not trace.is_file() or trace.is_symlink() or trace.stat().st_size > 16 * 1024 * 1024:
        raise WarmSessionError("G2_COLD_TRACE_INVALID")
    finals = []
    with trace.open(encoding="utf-8") as stream:
        for line in stream:
            try:
                event = json.loads(line)
            except ValueError as exc:
                raise WarmSessionError("G2_COLD_TRACE_INVALID") from exc
            if not isinstance(event, dict) or event.get("event") != "result":
                continue
            result = event.get("result")
            response = result.get("response") if isinstance(result, dict) else None
            if not isinstance(response, str):
                raise WarmSessionError("G2_COLD_FINAL_INVALID")
            finals.append(response)
    if len(finals) != 1:
        raise WarmSessionError("G2_COLD_FINAL_AMBIGUOUS")
    return finals[0]


def _review_cold_payload(payload, query, request_id, source_host, trace):
    if not isinstance(payload, dict):
        raise WarmSessionError("G2_COLD_FINAL_INVALID")
    # A contradictory NO_MATCH is not authority to select a release.
    if payload.get("status") != "MATCH_FOUND":
        return _metadata(payload, query, request_id)
    result = _selected_metadata(payload, query, request_id, source_host, trace)
    picked = payload.get("selected")
    nomination = picked.get("release_name") if isinstance(picked, dict) else None
    # Internal comparison only; do not publish release names or locators.
    result["cold_review"] = {
        "reported_count": len(payload["candidates"]),
        "exact_identity_count": len(result["candidates"]),
        "model_nomination_matches_owner": (
            isinstance(nomination, str)
            and _normalized(nomination) == _normalized(result["release_name"])
            and _link_hash(picked.get("link")) == result["selection"]["expected_hash"]
            if result.get("status") == "SELECTION_READY" and isinstance(picked, dict) else None
        ),
    }
    # Metadata-only diagnostic: one row per reported candidate in input order.
    # No private identifiers, locator details, ranking changes or extra reads.
    result["cold_review"]["candidate_dispositions"] = [
        {"index": index, "metadata_identity": (
            "MATCH" if _identity_matches(row, query, picked) else "MISMATCH")}
        for index, row in enumerate(payload["candidates"])
    ]
    return result


def review_cold_selection(trace, query, request_id, *, source_url,
                          authorized_source, process_state):
    """Offline consumer for one completed, authorized Cold JSON-final receipt."""
    query, source_host = _cold_context(
        query, source_url=source_url, authorized_source=authorized_source,
        process_state=process_state)
    trace = Path(trace)
    try:
        payload = json.loads(_cold_final(trace))
    except ValueError as exc:
        raise WarmSessionError("G2_COLD_FINAL_INVALID") from exc
    return _review_cold_payload(payload, query, request_id, source_host, trace)


def _cold_output(request_id, review):
    if review["status"] != "SELECTION_READY":
        return review, None
    # Reuse the existing selection object and downstream request schema.
    # Cold evaluation is search-only: this adapter never enables playback.
    payload = {
        "schema": "TTV-G2-SELECTED-RELEASE-V1",
        "request_id": request_id,
        "play": False,
        "selection": review["selection"],
    }
    return review, (json.dumps(payload, sort_keys=True, ensure_ascii=True,
                               separators=(",", ":"), allow_nan=False) + "\n").encode("utf-8")


def _cold_output_request_id(request_id):
    if not isinstance(request_id, str) or not re.fullmatch(r"[a-f0-9]{32}", request_id):
        raise ValueError("G2_REQUEST_ID_INVALID")


def prepare_cold_selection_output(trace, query, request_id, *, source_url,
                                  authorized_source, process_state):
    """Serialize the existing completed JSON-final contract, without publication."""
    _cold_output_request_id(request_id)
    review = review_cold_selection(
        trace, query, request_id, source_url=source_url,
        authorized_source=authorized_source, process_state=process_state)
    return _cold_output(request_id, review)


def prepare_cold_snapshot_output(trace, query, request_id, *, snapshot,
                                 source_url, authorized_source, process_state):
    """Consume a trusted Owner-captured structured snapshot and a completed ACK.

    Snapshot is supplied by the trusted caller for this exact request, not
    sourced from model prose or a different run. Existing review/authority and
    source evidence checks are retained. This function never starts acquisition,
    publishes a handoff file, or runs a provider. The capture producer remains
    separate; callers must not convert an ACK into a successful snapshot.
    """
    _cold_output_request_id(request_id)
    query, source_host = _cold_context(
        query, source_url=source_url, authorized_source=authorized_source,
        process_state=process_state)
    trace = Path(trace)
    if _cold_final(trace).strip() != "SNAPSHOT_RECEIVED":
        raise WarmSessionError("G2_COLD_SNAPSHOT_ACK_INVALID")
    if not isinstance(snapshot, dict):
        raise WarmSessionError("G2_COLD_SNAPSHOT_INVALID")
    # No model nomination is required in snapshot mode. Preserve the existing
    # request binding, negative statuses and authority-aware evaluator.
    review = _review_cold_payload(snapshot, query, request_id, source_host, trace)
    return _cold_output(request_id, review)


def prepare_cold_captured_output(run, query, request_id, *, source_url,
                                 authorized_source, process_exit_code):
    """Read the completed capture producer's private run artifacts.

    The Owner supplies the observed exit code, request-specific run directory,
    and existing source/content authority. Acknowledgement alone is not data.
    Never start a provider, publish a handoff or add media from this adapter.
    """
    if type(process_exit_code) is not int or process_exit_code != 0:
        raise WarmSessionError("G2_COLD_PROCESS_UNVERIFIED")
    _cold_output_request_id(request_id)
    run = Path(run)
    if not run.is_dir() or run.is_symlink():
        raise WarmSessionError("G2_COLD_CAPTURE_INVALID")
    return prepare_cold_snapshot_output(
        run / "agy-stdout.jsonl", query, request_id,
        snapshot=_read_cold_capture(run), source_url=source_url,
        authorized_source=authorized_source, process_state="EXITED")


def _read_cold_capture(run):
    snapshot = run / "captured-snapshot.json"
    try:
        if snapshot.is_symlink() or not snapshot.is_file():
            raise ValueError
        with snapshot.open("rb") as stream:
            raw = stream.read(16 * 1024 * 1024 + 1)
        if not raw or len(raw) > 16 * 1024 * 1024:
            raise ValueError
        payload = json.loads(raw)
    except (OSError, ValueError) as exc:
        raise WarmSessionError("G2_COLD_CAPTURE_INVALID") from exc
    return payload


def _autonomous_metadata(payload, query, request_id):
    """Validate the AI's final metadata report without deciding or ranking candidates."""
    if not isinstance(payload, dict) or payload.get("request_id") != request_id:
        raise WarmSessionError("G2_RESULT_REQUEST_MISMATCH")
    if set(payload) != {"request_id", "status", "candidates"}:
        raise WarmSessionError("G2_COLD_FINAL_INVALID")
    status, rows = payload["status"], payload["candidates"]
    if status not in ("MATCH_FOUND", "NO_MATCH", "ACCESS_BLOCKED", "UNKNOWN"):
        raise WarmSessionError("G2_RESULT_STATUS_INVALID")
    if not isinstance(rows, list) or len(rows) > 100 or bool(rows) != (status == "MATCH_FOUND"):
        raise WarmSessionError("G2_RESULT_CANDIDATES_INVALID")
    allowed = {"title", "year", "resolution", "size_mb", "seeds", "codec"}
    for row in rows:
        if (not isinstance(row, dict) or not set(row) <= allowed
                or not isinstance(row.get("title"), str) or not row["title"].strip()
                or len(row["title"]) > 300 or "year" not in row):
            raise WarmSessionError("G2_RESULT_ROW_INVALID")
        year = row["year"]
        if year is not None and (type(year) is not int or not 1900 <= year <= 2100):
            raise WarmSessionError("G2_RESULT_ROW_INVALID")
        for k in ("size_mb", "seeds"):
            v = row.get(k)
            if v is not None and (type(v) is not int or v < 0):
                raise WarmSessionError("G2_RESULT_ROW_INVALID")
        if row.get("resolution") not in (None, "720p", "1080p", "2160p") or row.get("codec") not in (None, "H264", "H265", "AV1", "VP9"):
            raise WarmSessionError("G2_RESULT_ROW_INVALID")
    # Preserve the model's decision, metadata and ordering, including uncertainty.
    return {"status": status, "candidates": rows, "evidence": "MODEL_REPORTED_METADATA"}


def run_cold_metadata_capture(root, query, request_id, *, capture):
    """One cold invocation; consume the unique final AI JSON, never a DOM snapshot."""
    query = _query(query)
    if query.select_release or query.play:
        raise ValueError("G2_METADATA_ONLY_REQUIRED")
    _cold_output_request_id(request_id)
    root = Path(root)
    if not root.is_dir() or root.is_symlink():
        raise WarmSessionError("G2_COLD_CAPTURE_INVALID")
    run = root / request_id
    run.mkdir(exist_ok=False)
    exit_code = capture(run)
    if type(exit_code) is not int or exit_code != 0:
        raise WarmSessionError("G2_COLD_PROCESS_UNVERIFIED")
    response = _cold_final(run / "agy-stdout.jsonl").strip()
    fence = re.fullmatch(r"\x60{3}(?:json)?\s*(.*?)\s*\x60{3}", response, re.S)
    try:
        payload = json.loads(fence[1] if fence else response)
    except ValueError as exc:
        raise WarmSessionError("G2_COLD_FINAL_INVALID") from exc
    return _autonomous_metadata(payload, query, request_id)


def _capture_cold_metadata(run, query, request_id, *, ps, env, source_url, on_exit):
    """Cold V4: preserve trained search; AI owns all post-search candidate decisions."""
    import subprocess
    from agy_owner_warm_session import _page_argument, _source_page, _DENIAL
    source_host = _source(source_url)
    prompt = (
        "You are Hydrogen Low, G2.1 Student V4. Use only the approved ttv-browser "
        "MCP task page on the dedicated CDP 9556 browser. Trained search recipe: "
        "list_pages, then select_page with the exact pageId as a JSON number; "
        "pass that SAME explicit numeric pageId to every page-specific call, "
        "including take_snapshot and evaluate_script (never omit it or use a quoted string). "
        "Prefer one compact read-only DOM extraction to read visible title/year together if already available. "
        "If an ordinary public catalog query is necessary, search by film name using the visible interface "
        "and only the minimum necessary calls. Do not assume three calls are sufficient. "
        "After search, autonomously inspect the results, identify the correct film and year, "
        "evaluate and choose candidates using your judgment and observed metadata. "
        "Use DOM reads, snapshots or detail pages as needed; no prescribed extraction or matching algorithm. "
        "Prefer available 1080p or 2160p, higher observed reported seeds, then soft size 5000-12000 MB. "
        "Never reject a matching candidate solely for quality or size. Report unknown metadata as null. "
        "Only include candidates you can identify as the requested film; if uncertain, report UNKNOWN. "
        "Return the chosen candidate first and alternatives in your preferred order; do not merely copy raw rows. "
        "Return your own final compact JSON, not an acknowledgment of a tool output. "
        "Read-only public metadata only: no links, identifiers, downloads, add, playback, login, "
        "challenge solving, bypass, other sources, shell or private tabs. Stop on access restrictions; no retries. "
        "Query: " + json.dumps(asdict(query), ensure_ascii=False) + ". Source: " +
        json.dumps(source_url) + ". Request ID: " + request_id + ". "
        "JSON keys: request_id, status (MATCH_FOUND, NO_MATCH, ACCESS_BLOCKED, UNKNOWN), "
        "candidates [{title,year,resolution,codec,size_mb,seeds}]. "
        "Use canonical title, year integer or null, resolution 720p/1080p/2160p or null, "
        "codec H264/H265/AV1/VP9 or null, nonnegative integers or null for size_mb and seeds. "
        "Return empty candidates for a non-match status; never invent evidence or imply seeds guarantee speed."
    )
    prompt_path = run / "capture-prompt.txt"
    prompt_path.write_text(prompt, encoding="utf-8")
    child_env = dict(env, TTV_AGY_PROMPT=str(prompt_path))
    cmd = ("$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath "
           "$env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model "
           "$env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS "
           "--output-format stream-json -p $p; exit $LASTEXITCODE")
    trace = run / "agy-stdout.jsonl"
    with trace.open("x", encoding="utf-8") as stdout, \
            (run / "agy-stderr.txt").open("x", encoding="utf-8") as stderr:
        proc = subprocess.run([ps, "-NoProfile", "-NonInteractive", "-Command", cmd],
                              env=child_env, cwd=Path(env["TTV_SESSION_SETTINGS"]).parent,
                              stdout=stdout, stderr=stderr, check=False)
    on_exit()
    if proc.returncode != 0:
        return proc.returncode
    _cold_final(trace)
    page = None
    pending = None
    bound_read = False
    with trace.open(encoding="utf-8") as stream:
        for line in stream:
            event = json.loads(line)
            step = event.get("step_update") if isinstance(event, dict) else None
            if not isinstance(step, dict) or step.get("tool_name") != "call_mcp_tool":
                continue
            info = step.get("tool_info")
            if not isinstance(info, dict):
                continue
            params = info.get("parameters")
            if isinstance(params, dict) and params.get("ToolName"):
                pending = (params["ToolName"], next(
                    (params[k] for k in ("ServerName", "Server", "serverName", "server")
                     if isinstance(params.get(k), str)), None), _page_argument(params))
            if "output" not in info and not info.get("error"):
                continue
            call, pending = pending, None
            if not call or call[1] != "ttv-browser" or info.get("error") or step.get("error"):
                continue
            output = info.get("output")
            if _DENIAL.search(str(output)):
                raise WarmSessionError("AGY_STREAM_ACCESS_BLOCKED")
            if call[0] == "list_pages":
                page = _source_page(output, source_host)
                bound_read = False
            elif call[0] in ("evaluate_script", "take_snapshot") and page is not None and call[2] == page:
                bound_read = True
    if not bound_read:
        raise WarmSessionError("AGY_STREAM_SOURCE_PAGE_UNBOUND")
    return proc.returncode


def _prompt(query, source_url, request_id):
    if query.select_release:
        return (
            "Find one best available authorized release of this exact film. "
            "Use only the approved source and ttv-browser task tab: list_pages, "
            "select the approved tab, then pass its explicit numeric pageId to every page-specific call. "
            "Prefer compact fresh reads; compare visible authorized alternatives before choosing, no exhaustive search. "
            "Prefer 1080p or 2160p equally as a resolution class, then higher observed reported seeds, "
            "then soft 5000-12000 MB, then nearest requested resolution and requested codec. "
            "Fallback to other available exact-film authorized releases if necessary. "
            "Unknown seed counts rank below known counts; seed count does not guarantee speed. "
            "Never reject an exact-film release solely for quality, seed or size. "
            "Read the release label and direct magnet from its source row; normal snapshot is enough. "
            "Unknown metadata including year is null, never invent. Match explicit release_contains. "
            "Stop if rights or access unclear. No bypass, login, other source, download, add, playback or shell. "
            "Query: " + json.dumps({k: v for k, v in asdict(query).items()
                                    if k not in ("verified_release_hash", "play", "select_release", "media_authorized")
                                    and v is not None}, ensure_ascii=False) +
            ". Source: " + json.dumps(source_url) + ". Request ID: " + request_id + ". "
            "Return compact JSON: request_id, status (MATCH_FOUND, NO_MATCH, ACCESS_BLOCKED, UNKNOWN), "
            "candidates [{title,year,resolution,codec,size_mb,seeds,release_name,link}], "
            "selected {release_name,link}. One best observed release plus usable alternatives if already seen. "
            "No prose; no fabricated links."
        )
    return (
        "Torrent TV G2.1 authorized read-only metadata request. "
        "Use only ttv-browser MCP on the dedicated task tab for this approved HTTPS source. "
        "Every turn list_pages, select the one matching source tab, and pass its numeric pageId explicitly to evaluate_script or take_snapshot. Use ordinary visible search controls and compact DOM reads. "
        "Read current page evidence each turn; prior conversation is not evidence. "
        "Stop on access restrictions; no login, bypass, download, magnet, add, playback, shell, "
        "private tabs, or other sources. Return immediately with compact JSON, no prose. "
        "Query: " + json.dumps(asdict(query), ensure_ascii=False) + ". Source: " +
        json.dumps(source_url) + ". Request ID: " + request_id + ". "
        'JSON keys: request_id, status (MATCH_FOUND, NO_MATCH, ACCESS_BLOCKED, UNKNOWN), candidates. '
        'Each candidate has canonical title, year, resolution (720p/1080p/2160p or null), '
        'size_mb and seeds (nonnegative integer or null), codec (H264/H265/AV1/VP9 or null). '
        'Only include observed data; unknown is null. No URLs or identifiers in candidates. '
        'Prefer exact requested resolution, then highest reported seeds, then soft 5000-12000 MB. '
        'Do not imply seed count guarantees speed.'
    )


def discover_movie_batch(profile, queries, cache_root, *, source_url, authorized_source,
                         model="gemini-4-hydrogen-low", thinking_level="low",
                         session_factory=OwnerAgyWarmSession, should_yield=lambda: False,
                         owner_request_id=None, browser_port=9555, cold_metadata=False):
    """Call under the lane-local browser lock; no runtime startup effect."""
    if browser_port not in (9555, 9556):
        raise ValueError("G2_BROWSER_PORT")
    if authorized_source is not True:
        raise ValueError("G2_SOURCE_AUTHORITY_REQUIRED")
    source_host = _source(source_url)
    queries = tuple(_query(q) for q in islice(queries, MAX_BATCH + 1))
    if len(queries) > MAX_BATCH:
        raise ValueError("G2_BATCH_LIMIT")
    if any(q.select_release for q in queries) and len(queries) != 1:
        raise ValueError("G2_SINGLE_SELECTION_REQUIRED")
    if cold_metadata and (browser_port != 9556 or len(queries) != 1 or queries[0].select_release or queries[0].play):
        raise ValueError("G2_METADATA_ONLY_REQUIRED")
    if not queries:
        return []
    if os.name != "nt" or any(os.environ.get(k, "").lower() == "true" for k in ("CI", "GITHUB_ACTIONS")):
        raise WarmSessionError("G2_WINDOWS_OWNER_REQUIRED")
    ps = shutil.which("pwsh")
    profile = Path(profile)
    # Lazy allocation only on an explicit movie-search job; never touch G1.
    if (browser_port == 9556 and profile.name == "CDP9556MovieProfile"
            and ps and profile.parent.is_dir() and not profile.parent.is_symlink()
            and not profile.is_symlink()):
        profile.mkdir(exist_ok=True)
    if not ps or not profile.is_dir() or profile.is_symlink():
        raise WarmSessionError("G2_BROWSER_PROFILE_REQUIRED")
    # The main-targeted source slice has no live Owner runtime of its own.
    # Resolve the existing Owner dependencies only at the native call boundary.
    try:
        from owner_g2_support import (_ensure_browser_listener, _session_settings, _write,
                                      preflight_antigravity, _validated_antigravity_alias)
    except ImportError as exc:
        raise WarmSessionError("G2_OWNER_RUNTIME_DEPENDENCY_MISSING") from exc
    parent = Path(cache_root) / ".native-v13"
    parent.mkdir(parents=True, exist_ok=True)
    if parent.is_symlink():
        raise WarmSessionError("G2_PRIVATE_ROOT_INVALID")
    # The inbox request determines the durable directory even if the process
    # crashes before the consumer receipt. Direct callers get a fresh identity.
    if owner_request_id is None:
        owner_request_id = uuid.uuid4().hex
    if not isinstance(owner_request_id, str) or not re.fullmatch(r"[a-f0-9]{32}", owner_request_id):
        raise WarmSessionError("G2_OWNER_REQUEST_ID_INVALID")
    run = parent / ("g2-" + owner_request_id)
    if run.exists() or run.is_symlink():
        raise WarmSessionError("G2_PRIOR_BATCH_REVIEW_REQUIRED")
    pending = parent / "browser.pending"
    try:
        with pending.open("x", encoding="utf-8") as f:
            f.write(run.name)
            f.flush()
            os.fsync(f.fileno())
    except FileExistsError:
        raise WarmSessionError("G2_BROWSER_BUSY_OR_UNKNOWN") from None
    target = None
    initial_ids = set()
    baseline = {}
    browser_identity = None
    session = None
    cold_invoked = False
    cold_process_exited = False
    cold_complete = False

    def note_cold_exit():
        nonlocal cold_process_exited
        cold_process_exited = True
    effects_started = False
    restored = False
    finished = False
    rows = []
    failure = None
    cleanup_reason = None
    started_at = time.monotonic()
    opener = build_opener(ProxyHandler({}))

    def cdp(path, method="GET"):
        with opener.open(Request(f"http://127.0.0.1:{browser_port}" + path, method=method), timeout=5) as f:
            return f.read(262144)

    def pages():
        return [p for p in json.loads(cdp("/json/list")) if p.get("type") == "page"]

    def browser_id():
        version = json.loads(cdp("/json/version"))
        identity = version.get("webSocketDebuggerUrl", "")
        if (not str(version.get("Browser", "")).startswith("Chrome/")
                or not isinstance(identity, str)
                or not identity.startswith(f"ws://127.0.0.1:{browser_port}/devtools/browser/")):
            raise WarmSessionError("G2_BROWSER_IDENTITY")
        return identity

    def snapshot():
        result = {}
        for page in pages():
            i, url = page.get("id"), page.get("url")
            if (not isinstance(i, str) or not re.fullmatch(r"[A-Fa-f0-9]{32}", i)
                    or i in result or not isinstance(url, str)):
                raise WarmSessionError("G2_PAGE_IDENTITY")
            result[i] = url
        return result

    def task_page():
        current = snapshot()
        if (set(current) != initial_ids | {target}
                or any(current.get(i) != url for i, url in baseline.items())
                or urlsplit(current[target]).scheme != "https"
                or urlsplit(current[target]).hostname != source_host):
            raise WarmSessionError("G2_TASK_SOURCE_CHANGED")

    try:
        run.mkdir()
        _write(run / "request.json", {"owner_request_id": owner_request_id,
               "queries": [asdict(q) for q in queries], "source_url": source_url})
        cli = preflight_antigravity()
        # Reuse the enrolled Chrome, not G1's page-specific precondition.
        # An idle blank/new-tab or existing OpenSubtitles tab is sufficient;
        # do not navigate it, read its content or change G1's rules.
        if browser_port == 9555:
            _ensure_browser_listener(ps, profile)
        else:
            _ensure_browser_listener(ps, profile, browser_port)
        browser_identity = browser_id()
        baseline = snapshot()
        initial_ids = set(baseline)
        if len(initial_ids) != 1:
            raise WarmSessionError("G2_BASE_TAB_AMBIGUOUS")
        base_url = next(iter(baseline.values()))
        base = urlsplit(base_url)
        if (base_url not in ("about:blank", "chrome://newtab/", "chrome://new-tab-page/")
                and not (base.scheme == "https" and base.hostname in
                         ("opensubtitles.org", "www.opensubtitles.org"))):
            raise WarmSessionError("G2_BASE_TAB_UNRELATED")
        if base.hostname == source_host:
            raise WarmSessionError("G2_BASE_SOURCE_AMBIGUOUS")
        override = (_session_settings(run, Path.home()) if browser_port == 9555
                    else _session_settings(run, Path.home(), browser_port))
        env = dict(os.environ)
        for k in ("GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GEMINI_BASE_URL",
                  "AGY_ADC_AUTH", "GOOGLE_CLOUD_PROJECT", "GOOGLE_CLOUD_QUOTA_PROJECT"):
            env.pop(k, None)
        env.update(TTV_AGY_CLI=str(cli),
                   TTV_AGY_MODEL=_validated_antigravity_alias(model, thinking_level),
                   TTV_SESSION_SETTINGS=str(override))
        _write(run / "browser.started.json", {"operation": "G2_METADATA"})
        effects_started = True
        tab = json.loads(cdp("/json/new?" + source_url, "PUT"))
        tab_id = tab.get("id")
        if (not isinstance(tab_id, str) or not re.fullmatch(r"[A-Fa-f0-9]{32}", tab_id)
                or tab_id in initial_ids):
            raise WarmSessionError("G2_TASK_TAB_UNVERIFIED")
        target = tab_id
        if urlsplit(tab.get("url", "")).hostname != source_host:
            # Chrome can report about:blank while the new tab starts; require a verified page.
            current = next((p for p in pages() if p.get("id") == target), {})
            if urlsplit(current.get("url", "")).hostname != source_host:
                raise WarmSessionError("G2_TASK_SOURCE_UNVERIFIED")
        from contextlib import nullcontext
        if not cold_metadata:
            session = session_factory(ps=ps, env=env, root=run)
        with (nullcontext() if cold_metadata else session):
            for index, q in enumerate(queries):
                if rows and should_yield():
                    break
                task_page()
                request_id = uuid.uuid4().hex
                if cold_metadata:
                    cold_invoked = True
                    started = time.monotonic()
                    row = run_cold_metadata_capture(
                        run, q, request_id,
                        capture=lambda work: _capture_cold_metadata(
                            work, q, request_id, ps=ps, env=env, source_url=source_url,
                            on_exit=note_cold_exit))
                    cold_complete = True
                    task_page()
                    row["timing"] = {"cold_total_ms": round((time.monotonic() - started) * 1000)}
                else:
                    session.timeout = TURN_SECONDS
                    result = session.turn(_prompt(q, source_url, request_id), run / request_id,
                                          source_host=source_host)
                    task_page()
                    row = (_selected_metadata(result.response, q, request_id, source_host,
                                              run / request_id / "agy-stdout.jsonl")
                           if q.select_release else _metadata(result.response, q, request_id))
                    row["timing"] = {"first_mcp_ms": result.first_mcp_ms,
                                     "final_ms": result.final_ms,
                                     "mcp_outcomes": result.mcp_outcomes,
                                     "mcp_errors": result.mcp_errors}
                row["owner_request_id"] = owner_request_id
                row["turn_index"] = index
                row["turn_request_id"] = request_id
                row["query"] = asdict(q)
                _write(run / request_id / "result.json", row)
                rows.append(row)
                _write(run / "checkpoint.json", {"status": "IN_PROGRESS", "owner_request_id": owner_request_id,
                       "results": rows, "requested_count": len(queries)})
                if row["status"] in ("ACCESS_BLOCKED", "UNKNOWN"):
                    break
        finished = True
    except Exception as exc:
        failure = warm_reason(exc)
    finally:
        # Only close this job's temporary tab after the owned CLI is known exited.
        safe_exit = ((not cold_invoked or cold_process_exited) if cold_metadata else
                     (session is None or not session.started or session.clean_exit))
        if target is not None and safe_exit:
            try:
                if browser_id() == browser_identity:
                    current = snapshot()
                    if (set(current) == initial_ids | {target}
                            and all(current.get(i) == url for i, url in baseline.items())):
                        cdp("/json/close/" + target)
                    restored = snapshot() == baseline and browser_id() == browser_identity
            except Exception:
                restored = False
        if effects_started and not restored:
            cleanup_reason = "G2_BROWSER_EFFECT_REVIEW_REQUIRED"
            failure = failure or cleanup_reason
        try:
            if finished and restored and failure is None:
                _write(run / "completed.json", {"owner_request_id": owner_request_id, "results": rows, "clean_exit": (cold_complete if cold_metadata else session.clean_exit),
                      "status": "COMPLETE" if len(rows) == len(queries) else "PARTIAL"})
            elif failure is not None and run.is_dir():
                _write(run / "terminal.json", {"status": "REVIEW_REQUIRED", "reason": failure,
                       "cleanup_reason": cleanup_reason, "owner_request_id": owner_request_id,
                       "results": rows, "requested_count": len(queries), "browser_restored": restored,
                       "elapsed_ms": round((time.monotonic() - started_at) * 1000)})
            if (not effects_started or restored) and pending.is_file() and not pending.is_symlink():
                if pending.read_text("utf-8") == run.name:
                    pending.unlink()
        except Exception as exc:
            failure = failure or warm_reason(exc)
    if failure is not None:
        raise G2BatchReview(failure, rows, browser_restored=restored,
                            cleanup_reason=cleanup_reason)
    return rows
