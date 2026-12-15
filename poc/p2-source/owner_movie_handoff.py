"""G2.2: local handoff of one already-selected, authorized release.

No discovery, provider, worker, TV launch, subtitle activation or remote ingress.
The trusted Owner/HostOps caller establishes operation scope and release
match before calling; this module does not adjudicate legal rights. OMP contract: src/api/torrserver.ts at
52ab2df11bc54749ad7ad3d8771e2f0ce1f9550f (list/add/get).
The return value is private and is suitable for the existing remote-play path.
"""
from __future__ import annotations

import base64
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import time
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler

_HASH = re.compile(r"[0-9a-f]{40}")
_VIDEO = re.compile(r"\.(mp4|mkv|webm|avi|mov|m4v|ts|m2ts)$", re.I)
_EXTRA = re.compile(r"(?:^|[\\/\s._-])(sample|trailer|extras?|bonus)(?:[\\/\s._-]|$)", re.I)


class HandoffHold(RuntimeError):
    """A fixed local reason, never echo private link, hash or server response."""


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _post(payload, timeout):
    # Distinguish read failures without publishing a private response or URL.
    # ADD callers retain their existing unknown-effect handling and claim.
    action = payload.get("action")
    prefix = "TS_" + (action.upper() if action in ("list", "get", "add") else "REQUEST")
    request = Request("http://127.0.0.1:8090/torrents",
                      data=json.dumps(payload).encode("utf-8"), method="POST",
                      headers={"Content-Type": "application/json", "Accept": "application/json"})
    try:
        with build_opener(ProxyHandler({}), _NoRedirect()).open(request, timeout=timeout) as response:
            raw = response.read(2 * 1024 * 1024 + 1)
            if response.status != 200:
                raise HandoffHold(prefix + "_HTTP")
            if len(raw) > 2 * 1024 * 1024:
                raise HandoffHold(prefix + "_SIZE")
            try:
                return json.loads(raw)
            except (ValueError, UnicodeError):
                raise HandoffHold(prefix + "_JSON") from None
    except HandoffHold:
        raise
    except HTTPError as exc:
        code = exc.code
        suffix = str(code) if type(code) is int and 100 <= code <= 599 else "UNKNOWN"
        raise HandoffHold(prefix + "_HTTP_" + suffix) from None
    except TimeoutError:
        raise HandoffHold(prefix + "_TIMEOUT") from None
    except URLError as exc:
        kind = "TIMEOUT" if isinstance(exc.reason, TimeoutError) else "CONNECT"
        raise HandoffHold(prefix + "_" + kind) from None
    except OSError:
        raise HandoffHold(prefix + "_CONNECT") from None
    except Exception:
        raise HandoffHold(prefix + "_RESPONSE_UNVERIFIED") from None


def _hash(link):
    if not isinstance(link, str) or len(link) > 16384:
        raise HandoffHold("G2_LINK_INVALID")
    try:
        u = urlsplit(link)
        xt = parse_qs(u.query).get("xt", [])
        if u.scheme != "magnet" or u.netloc or u.path or u.fragment or len(xt) != 1:
            raise ValueError
        prefix, value = xt[0][:9], xt[0][9:]
        if prefix.lower() != "urn:btih:":
            raise ValueError
        if re.fullmatch(r"[a-fA-F0-9]{40}", value):
            return value.lower()
        if re.fullmatch(r"[A-Z2-7]{32}", value.upper()):
            return base64.b32decode(value.upper()).hex()
    except (ValueError, TypeError):
        pass
    raise HandoffHold("G2_LINK_INVALID")


@dataclass(frozen=True)
class SelectedRelease:
    link: str
    expected_hash: str
    title: str
    # Existing trusted caller operation scope, not a legal determination.
    source_authorized: bool
    media_authorized: bool
    # The existing Brain selection supplies this only if independently matched.
    release_matched: bool
    file_id: int | None = None


@dataclass(frozen=True)
class LibraryResult:
    status: str
    torrent_hash: str
    file_id: int | None
    added_now: bool


def _listed(rows, target):
    if rows is None:
        rows = []
    if not isinstance(rows, list) or any(not isinstance(x, dict) or
            not isinstance(x.get("hash"), str) for x in rows):
        raise HandoffHold("TS_LIBRARY_SCHEMA")
    matches = [x for x in rows if x["hash"].lower() == target]
    if len(matches) > 1:
        raise HandoffHold("TS_DUPLICATE_HASH")
    return bool(matches)


def _file_rows(meta, target):
    if not isinstance(meta, dict) or str(meta.get("hash", "")).lower() != target:
        raise HandoffHold("TS_METADATA_HASH_MISMATCH")
    rows = meta.get("file_stats")
    if not isinstance(rows, list) or not rows:
        try:
            rows = json.loads(meta.get("data") or "{}")["TorrServer"]["Files"]
        except (ValueError, KeyError, TypeError):
            return None
    if not isinstance(rows, list) or len(rows) > 4096:
        raise HandoffHold("TS_FILE_SCHEMA")
    return rows


def _title_tokens(value):
    tokens = re.findall(r"[^\W_]+", value.casefold())
    # Part numbers may be spelled as Roman numerals or zero-padded.
    aliases = {"i": "1", "01": "1", "ii": "2", "02": "2",
               "iii": "3", "03": "3", "iv": "4", "04": "4"}
    for i in range(1, len(tokens)):
        if tokens[i-1] == "part":
            tokens[i] = aliases.get(tokens[i], tokens[i])
    return tokens


def _select_file(rows, expected_file, title=None):
    ids = set()
    primary = []
    paths = {}
    for row in rows:
        if not isinstance(row, dict) or type(row.get("id")) is not int or row["id"] < 0 or not isinstance(row.get("path"), str):
            raise HandoffHold("TS_FILE_SCHEMA")
        i, path = row["id"], row["path"]
        if i in ids:
            raise HandoffHold("TS_FILE_ID_DUPLICATE")
        ids.add(i)
        if _VIDEO.search(path) and not _EXTRA.search(path):
            primary.append(i)
            paths[i] = path
    if expected_file is not None:
        if expected_file not in primary:
            raise HandoffHold("TS_SELECTED_FILE_MISMATCH")
        return expected_file
    if len(primary) == 1:
        return primary[0]
    if not isinstance(title, str) or not title.strip():
        return None
    wanted = _title_tokens(title)
    if not wanted:
        return None
    matches = []
    for i in primary:
        # A collection directory may contain the same title for every video.
        # Match only the basename and the complete ordered title token span.
        basename = paths[i].replace(chr(92), "/").rsplit("/", 1)[-1]
        name = _title_tokens(basename.rsplit(".", 1)[0])
        if any(name[j:j+len(wanted)] == wanted
               for j in range(len(name)-len(wanted)+1)):
            matches.append(i)
    return matches[0] if len(matches) == 1 else None


def _file(meta, target, expected_file, title=None):
    rows = _file_rows(meta, target)
    return None if rows is None else _select_file(rows, expected_file, title)


def _wait_for_file(post, target, expected_file, title=None):
    """Wait only for missing metadata; never re-add or guess ambiguous files."""
    deadline = time.monotonic() + 120.0
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None
        rows = _file_rows(post({"action": "get", "hash": target}, min(5.0, remaining)), target)
        if rows:
            return _select_file(rows, expected_file, title)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None
        time.sleep(min(2.0, remaining))


def resolve_existing_file(torrent_hash: str, file_id: int | None = None, *, title=None, post=_post):
    """Read back an already-authorized Library selection without adding or playing.

    The trusted caller supplies the exact private media identity, not a title
    guess or model-generated authorization. Reuse the same list/get and file
    checks as the add path; never expose private locators in public receipts.
    """
    if not isinstance(torrent_hash, str) or not _HASH.fullmatch(torrent_hash.lower()):
        raise HandoffHold("TS_SELECTED_HASH_INVALID")
    if file_id is not None and (type(file_id) is not int or file_id < 0):
        raise HandoffHold("TS_SELECTED_FILE_INVALID")
    if post is _post and (os.name != "nt" or os.environ.get("GITHUB_ACTIONS", "").lower() == "true"):
        raise HandoffHold("G2_OWNER_WINDOWS_REQUIRED")
    target = torrent_hash.lower()
    if not _listed(post({"action": "list"}, 5), target):
        return LibraryResult("LIBRARY_NOT_FOUND", target, None, False)
    selected = _file(post({"action": "get", "hash": target}, 5), target, file_id, title)
    return LibraryResult("LIBRARY_READY" if selected is not None else "FILE_SELECTION_PENDING",
                         target, selected, False)


def add_selected_release(selection: SelectedRelease, private_root: Path, *, post=_post):
    """One add at most for a selected hash; reconcile by list/get, never replay uncertain add.

    A missing file list is pending, not permission to pick the largest video.
    The durable hash claim is retained across calls. No automatic play.
    The live caller supplies a private Owner-owned directory, never Git/CI.
    """
    if (not isinstance(selection, SelectedRelease) or
            selection.source_authorized is not True or selection.media_authorized is not True or
            selection.release_matched is not True):
        raise HandoffHold("G2_SELECTION_AUTHORITY_REQUIRED")
    target = _hash(selection.link)
    if (not isinstance(selection.expected_hash, str) or
            not _HASH.fullmatch(selection.expected_hash.lower()) or target != selection.expected_hash.lower()):
        raise HandoffHold("G2_SELECTED_HASH_MISMATCH")
    if (not isinstance(selection.title, str) or not selection.title.strip() or len(selection.title) > 200 or
            (selection.file_id is not None and (type(selection.file_id) is not int or selection.file_id < 0))):
        raise HandoffHold("G2_SELECTION_INVALID")
    # Fake transports are for offline unit tests only.
    if post is _post and (os.name != "nt" or os.environ.get("GITHUB_ACTIONS", "").lower() == "true"):
        raise HandoffHold("G2_OWNER_WINDOWS_REQUIRED")
    root = Path(private_root)
    if not root.is_absolute() or not root.is_dir() or root.is_symlink():
        raise HandoffHold("G2_PRIVATE_ROOT_REQUIRED")
    exists = _listed(post({"action": "list"}, 5), target)
    added = False
    if not exists:
        claim = root / ("g22-" + target + ".claim")
        try:
            with claim.open("x", encoding="ascii") as stream:
                stream.write("ADD_STARTED_DO_NOT_REPLAY\n")
                stream.flush()
                os.fsync(stream.fileno())
        except FileExistsError:
            raise HandoffHold("TS_PRIOR_ADD_REVIEW_REQUIRED") from None
        # Reconcile concurrent library changes before the sole add call.
        if not _listed(post({"action": "list"}, 5), target):
            try:
                result = post({"action": "add", "link": selection.link,
                               "title": selection.title, "poster": "", "category": "",
                               "save_to_db": True}, 30)
            except Exception:
                raise HandoffHold("TS_ADD_EFFECT_UNVERIFIED") from None
            if not isinstance(result, dict) or str(result.get("hash", "")).lower() != target:
                raise HandoffHold("TS_ADD_EFFECT_UNVERIFIED")
            added = True
        if not _listed(post({"action": "list"}, 5), target):
            raise HandoffHold("TS_LIBRARY_READBACK_PENDING")
    file_id = _wait_for_file(post, target, selection.file_id, selection.title)
    return LibraryResult("LIBRARY_READY" if file_id is not None else "FILE_SELECTION_PENDING",
                         target, file_id, added)


def handoff_private_request(private_root: Path, request_id: str, *, post=_post):
    """Trusted local caller supplies authorization, never AGY/web text."""
    import hashlib
    if not isinstance(request_id, str) or not re.fullmatch(r"[a-f0-9]{32}", request_id):
        raise HandoffHold("G2_REQUEST_ID_INVALID")
    root = Path(private_root)
    if not root.is_absolute() or not root.is_dir() or root.is_symlink():
        raise HandoffHold("G2_PRIVATE_ROOT_REQUIRED")
    source = root / ("g2-" + request_id + ".selected.json")
    receipt = root / ("g2-" + request_id + ".library.json")
    if source.is_symlink() or not source.is_file() or not 0 < source.stat().st_size <= 32768:
        raise HandoffHold("G2_SELECTED_REQUEST_MISSING")
    try:
        payload = json.loads(source.read_text(encoding="utf-8"))
        if (payload["schema"] != "TTV-G2-SELECTED-RELEASE-V1" or
                payload["request_id"] != request_id or type(payload["play"]) is not bool
                or type(payload.get("auto_vietsub", False)) is not bool
                or payload.get("auto_vietsub", False) and not payload["play"]):
            raise ValueError
        selection = SelectedRelease(**payload["selection"])
    except (OSError, ValueError, TypeError, KeyError):
        raise HandoffHold("G2_SELECTED_REQUEST_INVALID") from None
    digest = hashlib.sha256(json.dumps(payload, sort_keys=True,
                                      separators=(",", ":")).encode("utf-8")).hexdigest()
    if receipt.is_symlink():
        raise HandoffHold("G2_LIBRARY_RECEIPT_INVALID")
    if receipt.exists():
        try:
            prior = json.loads(receipt.read_text(encoding="utf-8"))
            if prior.get("selection_digest") != digest:
                raise ValueError
            if prior.get("status") == "LIBRARY_READY":
                return prior["status"]
        except (OSError, ValueError, TypeError, AttributeError):
            raise HandoffHold("G2_LIBRARY_RECEIPT_CONFLICT") from None
    result = add_selected_release(selection, root, post=post)
    row = {"schema": "TTV-G2-LIBRARY-RECEIPT-V1", "request_id": request_id,
           "selection_digest": digest, "status": result.status,
           "torrent_hash": result.torrent_hash, "file_id": result.file_id,
           "play": payload["play"]}
    if payload.get("auto_vietsub", False):
        row["auto_vietsub"] = True
    tmp = receipt.with_suffix(".json.tmp")
    with tmp.open("x", encoding="utf-8") as stream:
        json.dump(row, stream, separators=(",", ":"))
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(tmp, receipt)
    return result.status


def publish_library_receipt(private_root: Path, request_id: str, *, post=_post, outbox=None):
    """Reuse enrolled HostOps Receipts. Owner writes; the paired runner reads.

    No locator or credential crosses the account boundary. A ready receipt is
    immutable per request, and only a trusted, already authorized selection is
    accepted by handoff_private_request. No ACL or service changes.
    """
    if outbox is None:
        program_data = os.environ.get("ProgramData")
        if os.name != "nt" or not program_data:
            raise HandoffHold("G2_OWNER_WINDOWS_REQUIRED")
        outbox = Path(program_data)/"TorrentTVVietsub"/"LaptopHostOps"/"Receipts"
    dest = Path(outbox)
    if not dest.is_absolute() or not dest.is_dir() or dest.is_symlink():
        raise HandoffHold("G2_HOSTOPS_RECEIPTS_UNAVAILABLE")
    status = handoff_private_request(private_root, request_id, post=post)
    if status != "LIBRARY_READY":
        return status
    name = "g2-" + request_id + ".library.json"
    source = Path(private_root)/name
    raw = source.read_bytes()
    if not 0 < len(raw) <= 8192:
        raise HandoffHold("G2_LIBRARY_RECEIPT_INVALID")
    target = dest/name
    if target.is_symlink():
        raise HandoffHold("G2_HOSTOPS_RECEIPT_CONFLICT")
    if target.exists():
        if target.read_bytes() != raw:
            raise HandoffHold("G2_HOSTOPS_RECEIPT_CONFLICT")
        return status
    # Windows rename without replacement prevents overwriting another result.
    # Unique temporary file means a prior interrupted copy does not block reads.
    import tempfile
    fd, temp = tempfile.mkstemp(prefix="g2-publish-", suffix=".tmp", dir=dest)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
        if os.name == "nt":
            try:
                os.rename(temp, target)
            except FileExistsError:
                if target.is_symlink() or target.read_bytes() != raw:
                    raise HandoffHold("G2_HOSTOPS_RECEIPT_CONFLICT") from None
        else:
            # Offline test transport only; hard link publishes without replace.
            try:
                os.link(temp, target)
            except FileExistsError:
                if target.is_symlink() or target.read_bytes() != raw:
                    raise HandoffHold("G2_HOSTOPS_RECEIPT_CONFLICT") from None
    finally:
        Path(temp).unlink(missing_ok=True)
    return status



def publish_observed_selection(private_root: Path, request_id: str, observation: dict,
                               selection: SelectedRelease, *, release_label: str,
                               play: bool, auto_vietsub: bool = False,
                               post=_post, outbox=None):
    """Join an observed model choice to a trusted, already authorized local source.

    The caller, not AGY or the observation, supplies SelectedRelease and the
    matched release label. No discovery, acquisition of locators, ranking or
    additional service. Reuse the existing immutable request and ADD receipt.
    """
    if not isinstance(request_id, str) or not re.fullmatch(r"[a-f0-9]{32}", request_id):
        raise HandoffHold("G2_REQUEST_ID_INVALID")
    if type(play) is not bool or type(auto_vietsub) is not bool or (auto_vietsub and not play):
        raise HandoffHold("G2_SELECTED_REQUEST_INVALID")
    if (not isinstance(observation, dict) or observation.get("request_id") != request_id
            or type(observation.get("cli_exit")) is not int or observation["cli_exit"] != 0
            or observation.get("site_evidence") != "SITE_READ"):
        raise HandoffHold("G2_OBSERVATION_UNBOUND")
    final = observation.get("model_final")
    if (not isinstance(final, dict) or final.get("request_id") != request_id
            or final.get("status") != "CANDIDATE_SELECTED"):
        raise HandoffHold("G2_OBSERVATION_UNBOUND")
    candidate = final.get("candidate")
    if (not isinstance(candidate, dict) or not isinstance(release_label, str)
            or not release_label.strip() or candidate.get("release") != release_label):
        raise HandoffHold("G2_RELEASE_LABEL_MISMATCH")
    if (not isinstance(selection, SelectedRelease) or
            selection.source_authorized is not True or selection.media_authorized is not True
            or selection.release_matched is not True):
        raise HandoffHold("G2_SELECTION_AUTHORITY_REQUIRED")
    if selection.title != final.get("title"):
        raise HandoffHold("G2_SELECTION_TITLE_MISMATCH")
    if (not isinstance(selection.title, str) or not selection.title.strip() or len(selection.title) > 200
            or (selection.file_id is not None and (type(selection.file_id) is not int or selection.file_id < 0))):
        raise HandoffHold("G2_SELECTION_INVALID")
    target = _hash(selection.link)
    if not isinstance(selection.expected_hash, str) or target != selection.expected_hash.lower():
        raise HandoffHold("G2_SELECTED_HASH_MISMATCH")
    root = Path(private_root)
    if not root.is_absolute() or not root.is_dir() or root.is_symlink():
        raise HandoffHold("G2_PRIVATE_ROOT_REQUIRED")
    if post is _post and (os.name != "nt" or os.environ.get("GITHUB_ACTIONS", "").lower() == "true"):
        raise HandoffHold("G2_OWNER_WINDOWS_REQUIRED")
    from dataclasses import asdict
    import tempfile
    payload = {"schema": "TTV-G2-SELECTED-RELEASE-V1", "request_id": request_id,
               "selection": asdict(selection), "play": play, "auto_vietsub": auto_vietsub,
               "observed_release": release_label, "observed_year": final.get("year")}
    raw = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")
    if not 0 < len(raw) <= 32768:
        raise HandoffHold("G2_SELECTED_REQUEST_INVALID")
    source = root / ("g2-" + request_id + ".selected.json")
    # No replacement of an existing request, including an interrupted effect.
    fd, tmp = tempfile.mkstemp(prefix="g2-selected-", suffix=".tmp", dir=root)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
        try:
            if os.name == "nt":
                os.rename(tmp, source)
            else:
                os.link(tmp, source)
        except FileExistsError:
            try:
                if (source.is_symlink() or not source.is_file()
                        or not 0 < source.stat().st_size <= 32768):
                    raise ValueError
                saved = json.loads(source.read_text(encoding="utf-8"))
                if json.dumps(saved, sort_keys=True, separators=(",", ":")).encode("utf-8") != raw:
                    raise ValueError
            except (OSError, ValueError, TypeError):
                raise HandoffHold("G2_SELECTED_REQUEST_CONFLICT") from None
    finally:
        Path(tmp).unlink(missing_ok=True)
    return publish_library_receipt(root, request_id, post=post, outbox=outbox)


def publish_observed_request(private_root: Path, request_id: str,
                             observation_path: Path, *, post=_post, outbox=None):
    """Existing local CLI: consume the private trusted selected request and AGY result.

    The Owner's trusted caller must already supply the authorized selection.
    The AGY observation does not create or grant that authority.
    No additional input queue, ranking, browser call or worker.
    """
    root = Path(private_root)
    if not isinstance(request_id, str) or not re.fullmatch(r"[a-f0-9]{32}", request_id):
        raise HandoffHold("G2_REQUEST_ID_INVALID")
    if not root.is_absolute() or not root.is_dir() or root.is_symlink():
        raise HandoffHold("G2_PRIVATE_ROOT_REQUIRED")
    source = root / ("g2-" + request_id + ".selected.json")
    observation_path = Path(observation_path)
    for path, limit in ((source, 32768), (observation_path, 262144)):
        if (not path.is_absolute() or path.is_symlink() or not path.is_file()
                or not 0 < path.stat().st_size <= limit):
            raise HandoffHold("G2_OBSERVED_INPUT_MISSING")
    try:
        payload = json.loads(source.read_text(encoding="utf-8"))
        observation = json.loads(observation_path.read_text(encoding="utf-8"))
        if (not isinstance(payload, dict) or
                set(payload) != {"schema", "request_id", "selection", "play", "auto_vietsub",
                                 "observed_release", "observed_year"} or
                payload["schema"] != "TTV-G2-SELECTED-RELEASE-V1" or
                payload["request_id"] != request_id):
            raise ValueError
        selection = SelectedRelease(**payload["selection"])
        if not isinstance(observation, dict) or not isinstance(observation.get("model_final"), dict):
            raise ValueError
        if (type(payload["observed_year"]) is not type(observation["model_final"].get("year"))
                or payload["observed_year"] != observation["model_final"].get("year")):
            raise ValueError
    except (OSError, ValueError, TypeError, KeyError):
        raise HandoffHold("G2_OBSERVED_INPUT_INVALID") from None
    return publish_observed_selection(root, request_id, observation, selection,
                                      release_label=payload["observed_release"],
                                      play=payload["play"], auto_vietsub=payload["auto_vietsub"],
                                      post=post, outbox=outbox)



def publish_observed_magnet(private_root: Path, request_id: str, observation: dict,
                            *, title: str, year: int | None, play: bool,
                            auto_vietsub: bool = False, source_authorized: bool,
                            media_authorized: bool, release_matched: bool,
                            post=_post, outbox=None):
    """Consume one observed choice in the existing trusted Owner context.

    Title/year and intent come from the original request; existing authority
    and same-release evidence come from the trusted caller, not model text.
    Derive the hash from the magnet, not from a duplicate descriptor.
    This hash identifies the torrent; it is not independent proof of its title.
    Reuse the existing persistence and ADD/receipt path without another file.
    """
    if not isinstance(observation, dict):
        raise HandoffHold("G2_OBSERVED_INPUT_INVALID")
    final = observation.get("model_final")
    if (not isinstance(final, dict) or final.get("title") != title or
            "year" not in final or type(final["year"]) is not type(year) or
            final["year"] != year):
        raise HandoffHold("G2_OBSERVED_INPUT_INVALID")
    candidate = final.get("candidate")
    if not isinstance(candidate, dict):
        raise HandoffHold("G2_OBSERVED_INPUT_INVALID")
    link = candidate.get("magnet")
    selection = SelectedRelease(link=link, expected_hash=_hash(link), title=title,
                                source_authorized=source_authorized,
                                media_authorized=media_authorized,
                                release_matched=release_matched)
    return publish_observed_selection(private_root, request_id, observation, selection,
                                      release_label=candidate.get("release"),
                                      play=play, auto_vietsub=auto_vietsub,
                                      post=post, outbox=outbox)


def main(argv=None, *, post=_post, outbox=None):
    import sys
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if len(args) == 2:
            status = publish_library_receipt(Path(args[0]), args[1], post=post, outbox=outbox)
        elif len(args) == 4 and args[2] == "--observed":
            status = publish_observed_request(Path(args[0]), args[1], Path(args[3]),
                                              post=post, outbox=outbox)
        else:
            raise HandoffHold("G2_ARGUMENTS_INVALID")
        print(status)
        return 0
    except HandoffHold as exc:
        print(str(exc))
        return 1
    except Exception:
        print("G2_LIBRARY_HANDOFF_REVIEW_REQUIRED")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
