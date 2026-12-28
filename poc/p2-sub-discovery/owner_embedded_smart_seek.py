"""Bounded, source-agnostic MKV subtitle reader (warm or explicit direct).
Port of EF-R03I Smart Seek (d4a52b20); no service, worker or provider.
The caller supplies the verified selected file, not a title search.
The Cues index is a partial coverage map, never proof of full-film subtitles.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import re
import time
from pathlib import Path
from dataclasses import asdict, replace
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler
from urllib.error import HTTPError, URLError
from http.client import HTTPException

WINDOW = 65536
WARM_GROUP_WINDOWS = 4
STARTUP_CUES = 8
SECOND_BUFFER_CUES = 30
THIRD_BUFFER_CUES = 70
MAX_PAYLOAD = 16 * 1024 * 1024
MAX_INDEX = 2 * 1024 * 1024
# The selected-file manual text path can encounter much larger indexed movies.
# Keep general metadata/API limits unchanged and leave room in MAX_PAYLOAD for
# the first real subtitle clusters under the same time/request budget.
_MANUAL_TEXT_TRACKS_LIMIT = 1 * 1024 * 1024
_MANUAL_TEXT_CUES_LIMIT = 8 * 1024 * 1024
MAX_POINTS = 20000
# MatriX.152 Stream wraps the selected file reader in a 1 MiB bufio.Reader.
# Account for internal read-ahead, including a possible file-boundary crossing.
STREAM_BUFFER = 1 << 20
MAX_CHECKPOINT_BYTES = 16 * 1024 * 1024
_HASH = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})\Z")


class SmartSeekUnavailable(ValueError):
    @property
    def code(self):
        return str(self)


def vint(buf, offset, *, size):
    if offset >= len(buf):
        raise SmartSeekUnavailable("TRUNCATED_EBML")
    first = buf[offset]
    if first == 0:
        raise SmartSeekUnavailable("INVALID_VINT")
    width = 9 - first.bit_length()
    if width > (8 if size else 4) or offset + width > len(buf):
        raise SmartSeekUnavailable("INVALID_VINT")
    raw = int.from_bytes(buf[offset:offset + width], "big")
    if size:
        raw &= (1 << (width * 7)) - 1
        if raw == (1 << (width * 7)) - 1:
            raise SmartSeekUnavailable("UNKNOWN_ELEMENT_SIZE")
    return raw, width


def children(data):
    position = 0
    while position < len(data):
        eid, ilen = vint(data, position, size=False)
        length, slen = vint(data, position + ilen, size=True)
        start = position + ilen + slen
        end = start + length
        if end > len(data):
            raise SmartSeekUnavailable("TRUNCATED_EBML")
        yield eid, data[start:end], position
        position = end


def fields(data):
    return {eid: value for eid, value, _ in children(data)}


def number(data):
    return int.from_bytes(data, "big")


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def _opener():
    return build_opener(ProxyHandler({}), _NoRedirect())


def _post(base, path, body, cap):
    try:
        req = Request(base + path, data=json.dumps(body).encode("ascii"),
                      headers={"Content-Type": "application/json",
                               "Cache-Control": "no-store"})
        with _opener().open(req, timeout=2) as response:
            raw = response.read(cap + 1)
            if response.status != 200 or len(raw) > cap:
                raise SmartSeekUnavailable("SMART_SEEK_METADATA_SIZE")
            return json.loads(raw)
    except (HTTPError, URLError, OSError, TimeoutError, UnicodeError):
        raise SmartSeekUnavailable("SMART_SEEK_METADATA_UNAVAILABLE") from None
    except (ValueError, RecursionError) as exc:
        if isinstance(exc, SmartSeekUnavailable):
            raise
        raise SmartSeekUnavailable("SMART_SEEK_METADATA_INVALID") from None


def is_range_transient(code):
    """Transport failures can retry; an invalid identity/range cannot."""
    return (code in ("SMART_SEEK_RANGE_UNAVAILABLE", "SMART_SEEK_RANGE_SHORT",
                     "SMART_SEEK_RANGE_TIMEOUT", "SMART_SEEK_RANGE_CONNECT",
                     "SMART_SEEK_RANGE_IO")
            or re.fullmatch(r"SMART_SEEK_RANGE_HTTP_[1-5][0-9]{2}", code) is not None)


def _range(base, torrent_hash, file_index, size, lo, hi):
    try:
        request = Request(base + "/play/" + torrent_hash + "/" + str(file_index),
                          headers={"Range": f"bytes={lo}-{hi}",
                                   "Connection": "close",
                                   "Accept-Encoding": "identity",
                                   "Cache-Control": "no-store"})
        with _opener().open(request, timeout=4) as response:
            if (response.status != 206 or
                    response.headers.get("Content-Range") != f"bytes {lo}-{hi}/{size}"):
                raise SmartSeekUnavailable("SMART_SEEK_RANGE_MISMATCH")
            return response.read(hi - lo + 1)
    except HTTPError as exc:
        raise SmartSeekUnavailable(f"SMART_SEEK_RANGE_HTTP_{exc.code}") from None
    except URLError as exc:
        raise SmartSeekUnavailable(
            "SMART_SEEK_RANGE_TIMEOUT" if isinstance(exc.reason, TimeoutError)
            else "SMART_SEEK_RANGE_CONNECT") from None
    except TimeoutError:
        raise SmartSeekUnavailable("SMART_SEEK_RANGE_TIMEOUT") from None
    except (OSError, HTTPException):
        raise SmartSeekUnavailable("SMART_SEEK_RANGE_IO") from None


def selected_file_layout(doc, torrent_hash, file_index, path, size, *, defer_missing=False):
    """Validate complete inventory; return torrent length, NOT a guessed offset.

    MatriX.152 Status sorts FileStats by path before assigning IDs. The pinned
    tsynik/torrent v1.2.34 initFiles accumulates original metainfo lengths.
    Thus the selected file starts somewhere in [0, total - size]. The public
    API does not expose exact offsets. Requiring the union of possible pieces
    to be warm is conservative and needs no metainfo database or new service.
    """
    if not isinstance(doc, dict) or doc.get("hash") != torrent_hash:
        raise SmartSeekUnavailable("SMART_SEEK_MEDIA_CHANGED")
    files, total = doc.get("file_stats"), doc.get("torrent_size")
    # AVD-14: absent inventory is not an identity contradiction. Explicit
    # direct capture may wait for native metadata, but never infer offsets
    # from the cached data.TorrServer.Files fallback or admit any bytes.
    pending_total = defer_missing and (total is None or
                                       (type(total) is int and total == 0))
    if (defer_missing and (files is None or files == []) and
            (pending_total or (type(total) is int and total >= size))):
        raise SmartSeekUnavailable("SMART_SEEK_METADATA_UNAVAILABLE")
    if (not isinstance(files, list) or not 0 < len(files) <= 4096
            or (not pending_total and (type(total) is not int or total < size))):
        raise SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_UNVERIFIED")
    ids, names, lengths, selected = set(), set(), 0, None
    for f in files:
        if (not isinstance(f, dict) or type(f.get("id")) is not int
                or not 1 <= f["id"] <= len(files) or f["id"] in ids
                or not isinstance(f.get("path"), str) or not f["path"]
                or f["path"] in names or type(f.get("length")) is not int
                or f["length"] < 0):
            raise SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_UNVERIFIED")
        ids.add(f["id"])
        names.add(f["path"])
        lengths += f["length"]
        if f["id"] == file_index:
            selected = f
    if not pending_total and lengths != total:
        raise SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_UNVERIFIED")
    if selected is None or selected["path"] != path or selected["length"] != size:
        raise SmartSeekUnavailable("SMART_SEEK_MEDIA_CHANGED")
    if pending_total:
        raise SmartSeekUnavailable("SMART_SEEK_METADATA_UNAVAILABLE")
    return total


class WarmRangeReader:
    def __init__(self, *, size, torrent_hash, source_fingerprint, cache_fetch, range_fetch,
                 torrent_size=None, stream_buffer=0, direct_ranges=False,
                 optimize=False):
        if (type(size) is not int or size <= 0 or not isinstance(torrent_hash, str)
                or not _HASH.fullmatch(torrent_hash) or not isinstance(source_fingerprint, str)
                or not re.fullmatch(r"[0-9a-f]{64}", source_fingerprint)):

            raise SmartSeekUnavailable("SMART_SEEK_MEDIA_INVALID")
        total = size if torrent_size is None else torrent_size
        if type(total) is not int or total < size or stream_buffer not in (0, STREAM_BUFFER):
            raise SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_UNVERIFIED")
        self.size = size
        self.torrent_size = total
        self.max_offset = total - size
        self.stream_buffer = stream_buffer
        self.direct_ranges = direct_ranges
        self.optimize = bool(optimize and direct_ranges)
        self.group_hints = set()  # per-step indexed demand, never persisted
        self.metrics = dict(cache_calls=0, cache_ms=0, range_ms=0,
                            warm_requests=0, cold_requests=0, unclassified_requests=0, timeouts=0,
                            coalesced=0, fallback=0)
        self.hash = torrent_hash
        self.source_fingerprint = source_fingerprint
        self._cache_fetch = cache_fetch
        self._range_fetch = range_fetch
        self.deadline = time.monotonic() + 40
        self.requests = self.bytes = 0
        self.windows = {}
        self.failed_windows = {}  # this capture only; never persisted
        self.cache = None
        self.piece_length = None
        self.piece_count = None
        self.refresh()

    def refresh(self):
        if time.monotonic() > self.deadline:
            raise SmartSeekUnavailable("SMART_SEEK_TIME_BUDGET")
        started = time.perf_counter()
        self.metrics["cache_calls"] += 1
        try:
            c = self._cache_fetch()
        finally:
            self.metrics["cache_ms"] += round((time.perf_counter()-started)*1000)
        if not isinstance(c, dict) or str(c.get("Hash", "")).lower() != self.hash:
            raise SmartSeekUnavailable("SMART_SEEK_CACHE_IDENTITY")
        p, count = c.get("PiecesLength"), c.get("PiecesCount")
        if (type(p) is not int or not 0 < p <= 64 * 1024 * 1024 or
                type(count) is not int or count != (self.torrent_size + p - 1) // p or
                not isinstance(c.get("Pieces"), dict)):
            raise SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_UNVERIFIED")
        if self.piece_length is not None and (p, count) != (self.piece_length, self.piece_count):
            raise SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_CHANGED")
        self.piece_length, self.piece_count, self.cache = p, count, c

    def warm(self, lo, hi):
        if not 0 <= lo <= hi < self.size:
            raise SmartSeekUnavailable("SMART_SEEK_RANGE_INVALID")
        p = self.piece_length
        # File-relative HTTP range stays exact. Only cache readiness uses
        # the conservative global offset envelope and possible server read-ahead.
        first = lo // p
        last = min(self.torrent_size - 1, self.max_offset + hi + max(0, self.stream_buffer - 1)) // p
        pieces = self.cache["Pieces"]
        if last - first + 1 > len(pieces):
            return False
        for i in range(first, last + 1):
            piece = pieces.get(str(i))
            if piece is None:
                return False
            if not isinstance(piece, dict) or type(piece.get("Id")) is not int or piece["Id"] != i:
                raise SmartSeekUnavailable("SMART_SEEK_CACHE_PIECE_INVALID")
            if piece.get("Completed") is not True:
                return False
        return True

    def get(self, at, count):
        if type(at) is not int or type(count) is not int or at < 0 or count < 0 or at + count > self.size:
            raise SmartSeekUnavailable("SMART_SEEK_RANGE_INVALID")
        out = bytearray()
        while count:
            if time.monotonic() > self.deadline:
                raise SmartSeekUnavailable("SMART_SEEK_TIME_BUDGET")
            lo = (at // WINDOW) * WINDOW
            hi = min(lo + WINDOW, self.size) - 1
            raw = self.windows.get(lo)
            if self.direct_ranges and lo in self.failed_windows:
                raise SmartSeekUnavailable(self.failed_windows[lo])
            if raw is None:
                length = hi - lo + 1
                if self.bytes + length > MAX_PAYLOAD or self.requests >= 300:
                    raise SmartSeekUnavailable("SMART_SEEK_READ_BUDGET")
                # Keep identity/layout validation in both modes. Only explicit
                # manual Embedded intent may demand a cold selected-file range.
                self.refresh()
                if not self.direct_ranges and not self.warm(lo, hi):
                    raise SmartSeekUnavailable("SMART_SEEK_WAIT_CACHE")
                # Coalesce only a fully warm aligned group, within the
                # existing byte/request budget. Cold requests remain 64 KiB.
                end = hi
                if self.optimize and self.warm(lo, hi):
                    for j in range(1, WARM_GROUP_WINDOWS):
                        nxt = hi + 1 + (j-1)*WINDOW
                        candidate = min(nxt+WINDOW-1, self.size-1)
                        if (nxt >= self.size or nxt not in self.group_hints
                                or nxt in self.windows or nxt in self.failed_windows
                                or self.bytes+candidate-lo+1 > MAX_PAYLOAD
                                or not self.warm(lo, candidate)):
                            break
                        end = candidate
                def fetch(last):
                    size = last-lo+1
                    if self.bytes+size > MAX_PAYLOAD or self.requests >= 300:
                        raise SmartSeekUnavailable("SMART_SEEK_READ_BUDGET")
                    self.requests += 1
                    self.bytes += size
                    # Diagnostic classification cannot impose new admission
                    # checks on legacy/direct startup or bitmap readers.
                    try:
                        category = "warm_requests" if self.warm(lo,last) else "cold_requests"
                    except SmartSeekUnavailable:
                        category = "unclassified_requests"
                    self.metrics[category] += 1
                    started = time.perf_counter()
                    try:
                        data = self._range_fetch(lo,last)
                        if not isinstance(data,bytes) or len(data)!=size:
                            raise SmartSeekUnavailable("SMART_SEEK_RANGE_SHORT")
                        return data
                    except SmartSeekUnavailable as exc:
                        self.metrics["timeouts"] += int(exc.code=="SMART_SEEK_RANGE_TIMEOUT")
                        raise
                    finally:
                        self.metrics["range_ms"] += round((time.perf_counter()-started)*1000)
                try:
                    try:
                        group = fetch(end)
                    except SmartSeekUnavailable as exc:
                        if end == hi or not is_range_transient(exc.code):
                            raise
                        # A warm group may be evicted. Retry the requested
                        # original window only; never admit incomplete bytes.
                        self.metrics["fallback"] += 1
                        self.refresh()
                        end = hi
                        group = fetch(end)
                except SmartSeekUnavailable as exc:
                    if self.direct_ranges and is_range_transient(exc.code):
                        self.failed_windows[lo] = exc.code
                    raise
                self.refresh()
                if not self.direct_ranges and not self.warm(lo, hi):
                    raise SmartSeekUnavailable("SMART_SEEK_WAIT_CACHE")
                if end > hi:
                    self.metrics["coalesced"] += 1
                for offset in range(lo,end+1,WINDOW):
                    self.windows[offset] = group[offset-lo:offset-lo+WINDOW]
                raw = self.windows[lo]
            n = min(count, hi - at + 1)
            out.extend(raw[at - lo:at - lo + n])
            at += n
            count -= n
        return bytes(out)

    def header(self, at):
        raw = self.get(at, min(12, self.size - at))
        eid, a = vint(raw, 0, size=False)
        if a >= len(raw) or not raw[a]:
            raise SmartSeekUnavailable("SMART_SEEK_SIZE_INVALID")
        width = 9 - raw[a].bit_length()
        if width > 8 or a + width > len(raw):
            raise SmartSeekUnavailable("SMART_SEEK_SIZE_INVALID")
        n = int.from_bytes(raw[a:a + width], "big") & ((1 << (7 * width)) - 1)
        return eid, at + a + width, None if n == (1 << (7 * width)) - 1 else n

    def payload(self, at, n, cap=262144):
        if n is None or not 0 <= n <= cap:
            raise SmartSeekUnavailable("SMART_SEEK_PAYLOAD_UNSUPPORTED")
        return self.get(at, n)


@dataclass(frozen=True)
class EmbeddedIndex:
    source_fingerprint: str
    file_size: int
    track: int
    scale: int
    segment: int
    segment_end: int
    sha256: str
    points: tuple[tuple[int, int, int], ...]
    source_language: str = "en"
    bitmap_compression: str | None = None
    dvd_codecprivate_sha256: str | None = None


@dataclass(frozen=True)
class EmbeddedCapture:
    index: EmbeddedIndex
    # Each tuple is (zero-based Cues ordinal, start_ms, end_ms, EN text).
    cues: tuple[tuple[int, int, int, str], ...]
    state: str
    new_cues: int
    range_reason: str | None = None  # per-step diagnostic; not a checkpoint field
    cleared: tuple[int, ...] = ()
    dvd_packet_hashes: tuple[str, ...] = ()

    @property
    def classified_count(self):
        return len(self.cues) + len(self.cleared)

    @property
    def index_complete(self):
        return self.classified_count == len(self.index.points)


def _end(q, n, limit):
    if n is None or n < 0 or q + n > limit:
        raise SmartSeekUnavailable("SMART_SEEK_ELEMENT_SIZE_UNSUPPORTED")
    return q + n


def _source_language(raw):
    # ISO-639 aliases preserve existing IDs; other bounded tags are accepted.
    from translator_gateway import valid_source_language
    parts = raw.decode("utf-8", "replace").strip().lower().replace("_", "-").split("-")
    base = parts[0]
    if base in ("vi", "vie", "vn", "vietnamese", "zxx"):
        return None  # Native Vietnamese is not a translation source.
    if base in ("zh", "zho", "chi", "cmn"):
        if any(p in ("hans", "cn", "sg") for p in parts[1:]):
            return "zh-Hans"
        if any(p in ("hant", "tw", "hk", "mo") for p in parts[1:]):
            return "zh-Hant"
        return "zh"
    aliases = {"eng": "en", "english": "en", "jpn": "ja", "kor": "ko",
               "tha": "th", "fra": "fr", "fre": "fr", "deu": "de", "ger": "de",
               "rus": "ru", "spa": "es", "por": "pt", "ita": "it", "ara": "ar",
               "hin": "hi", "pol": "pl", "ind": "id", "msa": "ms", "may": "ms",
               "nld": "nl", "dut": "nl", "tur": "tr", "ukr": "uk"}
    base = aliases.get(base, base)
    if base in ("en", "ja", "ko", "th"):
        return base
    tag = "-".join((base, *parts[1:]))
    return tag if valid_source_language(tag) else "und"


def _track(raw):
    return _select_track(raw)[0]


def _select_track(raw, *, multilingual=False):
    choices = []
    fallback = []
    original_audio = set()
    default_audio = set()
    seen = set()
    for eid, value, _ in children(raw):
        if eid != 0xAE:
            continue
        f = fields(value)
        n = number(f.get(0xD7, b"\0"))
        if not n or n in seen:
            raise SmartSeekUnavailable("SMART_SEEK_TRACK_NUMBER_INVALID")
        seen.add(n)
        kind = number(f.get(0x83, b"\0"))
        if multilingual and kind == 2 and number(f.get(0xB9, b"\1")) == 1:
            audio = _source_language(f.get(0x22B59D, f.get(0x22B59C, b"")))
            if audio and audio != "und":
                if number(f.get(0x55AE, b"\0")) == 1:
                    original_audio.add(audio.split("-")[0])
                if number(f.get(0x88, b"\1")) == 1:
                    default_audio.add(audio.split("-")[0])
        if kind != 17 or f.get(0x86) != b"S_TEXT/UTF8":
            continue
        raw_lang = f.get(0x22B59D, f.get(0x22B59C, b"und" if multilingual else b"eng"))
        lang = _source_language(raw_lang)
        if lang != "en" and not multilingual:
            continue
        if (number(f.get(0x55AA, b"\0")) != 0 or number(f.get(0xB9, b"\1")) != 1
                or 0x6D80 in f or 0x23314F in f or number(f.get(0x56AA, b"\0")) != 0):
            continue
        # Older muxers often omit FlagHearingImpaired but name the track SDH.
        name = f.get(0x536E, b"").decode("utf-8", "replace")
        sdh = (number(f.get(0x55AB, b"\0")) == 1 or
               re.search(r"(?<![a-z0-9])(?:sdh|hi|cc|hearing[\s_.-]+impaired|closed[\s_.-]+captions?)(?![a-z0-9])",
                         name, re.IGNORECASE) is not None)
        rank = (sdh, number(f.get(0x88, b"\1")) != 1)
        if lang == "en":
            choices.append((rank, n))
        elif lang is not None:
            fallback.append((rank, n, lang))
    if choices:
        choices.sort()
        if not multilingual and len(choices) > 1 and choices[0][0] == choices[1][0]:
            raise SmartSeekUnavailable("SMART_SEEK_EN_TRACK_AMBIGUOUS")
        return choices[0][1], "en"
    if not multilingual:
        raise SmartSeekUnavailable("SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND")
    if not fallback:
        raise SmartSeekUnavailable("SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND")
    preferred = original_audio if len(original_audio) == 1 else default_audio
    if len(preferred) != 1:
        preferred = set()
    fallback.sort(key=lambda item: (item[2] == "und",
                                    item[2].split("-")[0] not in preferred,
                                    item[0], item[1]))
    return fallback[0][1], fallback[0][2]


def read_index(reader, *, multilingual=False, track_selector=None, manual_text_index=False):
    eid, q, n = reader.header(0)
    if eid != 0x1A45DFA3:
        raise SmartSeekUnavailable("SMART_SEEK_NOT_MATROSKA")
    eid, segment, n = reader.header(_end(q, n, reader.size))
    if eid != 0x18538067:
        raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_INVALID")
    end = reader.size if n is None else _end(segment, n, reader.size)
    pos = segment
    seeks = {}
    bodies = {}
    wanted = (0x1549A966, 0x1654AE6B, 0x1C53BB6B)

    def index_payload(ident, at, size):
        cap = MAX_INDEX if ident == wanted[2] else 262144
        if manual_text_index and multilingual and getattr(reader, "direct_ranges", False):
            if ident == wanted[1]:
                cap = _MANUAL_TEXT_TRACKS_LIMIT
            elif ident == wanted[2]:
                cap = _MANUAL_TEXT_CUES_LIMIT
        return reader.payload(at, size, cap)
    # Only metadata element headers before first Cluster, no linear scan of AV.
    for _ in range(128):
        if pos >= end:
            break
        eid, q, n = reader.header(pos)
        if eid == 0x1F43B675:
            break
        nxt = _end(q, n, end)
        if eid == 0x114D9B74:
            for ident, entry, _ in children(reader.payload(q, n)):
                if ident != 0x4DBB:
                    continue
                f = fields(entry)
                ident = number(f.get(0x53AB, b"\0"))
                if ident in wanted and 0x53AC in f:
                    at = segment + number(f[0x53AC])
                    if not segment <= at < end or (ident in seeks and seeks[ident] != at):
                        raise SmartSeekUnavailable("SMART_SEEK_SEEKHEAD_INVALID")
                    seeks[ident] = at
        elif eid in wanted:
            bodies[eid] = index_payload(eid, q, n)
        if all(x in bodies or x in seeks for x in wanted):
            break
        pos = nxt
    for ident in wanted:
        if ident in bodies:
            continue
        if ident not in seeks:
            raise SmartSeekUnavailable("SMART_SEEK_INDEX_METADATA_MISSING")
        got, q, n = reader.header(seeks[ident])
        if got != ident:
            raise SmartSeekUnavailable("SMART_SEEK_SEEKHEAD_MISMATCH")
        _end(q, n, end)
        bodies[ident] = index_payload(ident, q, n)
    scale = number(fields(bodies[wanted[0]]).get(0x2AD7B1, b"\x0f\x42\x40"))
    if not 0 < scale <= 1000000000:
        raise SmartSeekUnavailable("SMART_SEEK_TIMESTAMP_SCALE_INVALID")
    select = _select_track if track_selector is None else track_selector
    track, language = select(bodies[wanted[1]], multilingual=multilingual)
    raw = bodies[wanted[2]]
    points = []
    for ident, point, _ in children(raw):
        if ident != 0xBB:
            continue
        f = fields(point)
        if 0xB3 not in f:
            raise SmartSeekUnavailable("SMART_SEEK_CUE_TIME_MISSING")
        ct = number(f[0xB3])
        for sub, body, _ in children(point):
            if sub != 0xB7:
                continue
            v = fields(body)
            if number(v.get(0xF7, b"\0")) != track:
                continue
            if 0xF1 not in v or 0xF0 not in v:
                raise SmartSeekUnavailable("SMART_SEEK_CUE_POSITION_MISSING")
            co, rel = number(v[0xF1]), number(v[0xF0])
            if not segment <= segment + co < end or segment + co + rel >= end:
                raise SmartSeekUnavailable("SMART_SEEK_CUE_POSITION_INVALID")
            points.append((ct, co, rel))
            if len(points) > MAX_POINTS:
                raise SmartSeekUnavailable("SMART_SEEK_INDEX_TOO_LARGE")
    points = tuple(sorted(set(points)))
    if not points:
        raise SmartSeekUnavailable("SMART_SEEK_NO_INDEX_POINTS")
    return EmbeddedIndex(reader.source_fingerprint, reader.size, track, scale, segment, end,
                         hashlib.sha256(raw).hexdigest(), points, language)


def _cue(reader, index, point, clusters):
    ct, co, rel = point
    if co not in clusters:
        eid, q, n = reader.header(index.segment + co)
        if eid != 0x1F43B675:
            raise SmartSeekUnavailable("SMART_SEEK_CLUSTER_INVALID")
        end = _end(q, n, index.segment_end)
        pos = q
        stamp = None
        for _ in range(16):
            if pos >= end:
                break
            eid, bq, bn = reader.header(pos)
            pos = _end(bq, bn, end)
            if eid == 0xE7:
                stamp = number(reader.payload(bq, bn, 8))
                break
        if stamp is None:
            raise SmartSeekUnavailable("SMART_SEEK_CLUSTER_TIME_MISSING")
        clusters[co] = q, end, stamp
    q, end, stamp = clusters[co]
    pos = q + rel
    if not q <= pos < end:
        raise SmartSeekUnavailable("SMART_SEEK_RELATIVE_INVALID")
    eid, bq, bn = reader.header(pos)
    if eid != 0xA0:
        raise SmartSeekUnavailable("SMART_SEEK_BLOCKGROUP_REQUIRED")
    end = _end(bq, bn, end)
    block = duration = None
    pos = bq
    while pos < end:
        eid, bq, bn = reader.header(pos)
        pos = _end(bq, bn, end)
        if eid == 0xA1:
            if block is not None:
                raise SmartSeekUnavailable("SMART_SEEK_DUPLICATE_BLOCK")
            block = reader.payload(bq, bn, 65536)
        elif eid == 0x9B:
            if duration is not None:
                raise SmartSeekUnavailable("SMART_SEEK_DUPLICATE_DURATION")
            duration = number(reader.payload(bq, bn, 8))
    if block is None or duration is None or duration <= 0:
        raise SmartSeekUnavailable("SMART_SEEK_CUE_DURATION_UNVERIFIED")
    track, width = vint(block, 0, size=True)
    if len(block) < width + 3 or track != index.track or block[width + 2] & 6:
        raise SmartSeekUnavailable("SMART_SEEK_BLOCK_INVALID")
    relative = int.from_bytes(block[width:width + 2], "big", signed=True)
    if stamp + relative != ct:
        raise SmartSeekUnavailable("SMART_SEEK_CUE_TIMESTAMP_MISMATCH")
    start = round(ct * index.scale / 1000000)
    stop = round((ct + duration) * index.scale / 1000000)
    txt = block[width + 3:].decode("utf-8", "strict").replace("\r\n", "\n")
    if start < 0 or stop <= start or not txt.strip() or "\0" in txt:
        raise SmartSeekUnavailable("SMART_SEEK_CUE_INVALID")
    return start, stop, txt


def _validate_capture(saved, fingerprint, size):
    if not isinstance(saved, EmbeddedCapture) or not isinstance(saved.index, EmbeddedIndex):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_INVALID")
    idx = saved.index
    if (idx.source_fingerprint != fingerprint or idx.file_size != size):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
    from translator_gateway import valid_source_language
    if (not valid_source_language(idx.source_language) or
            type(idx.track) is not int or idx.track <= 0 or
            type(idx.scale) is not int or not 0 < idx.scale <= 1000000000 or
            type(idx.segment) is not int or type(idx.segment_end) is not int or
            not 0 <= idx.segment < idx.segment_end <= size or
            not isinstance(idx.sha256, str) or not re.fullmatch(r"[0-9a-f]{64}", idx.sha256) or
            not isinstance(idx.points, tuple) or not 0 < len(idx.points) <= MAX_POINTS):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_INDEX_INVALID")
    for point in idx.points:
        if (not isinstance(point, tuple) or len(point) != 3 or
                any(type(x) is not int or x < 0 for x in point) or
                not idx.segment <= idx.segment + point[1] < idx.segment_end or
                idx.segment + point[1] + point[2] >= idx.segment_end):
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_INDEX_INVALID")
    if tuple(sorted(set(idx.points))) != idx.points:
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_INDEX_INVALID")
    found = {}
    for ordinal, start, end, txt in saved.cues:
        if (type(ordinal) is not int or not 0 <= ordinal < len(idx.points) or
                ordinal in found or type(start) is not int or type(end) is not int or
                start != round(idx.points[ordinal][0] * idx.scale / 1000000) or
                end <= start or not isinstance(txt, str) or not txt.strip() or
                "\0" in txt or len(txt.encode("utf-8")) > 65536):
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_CUE_INVALID")
        found[ordinal] = start, end, txt
    if tuple(found) != tuple(sorted(found)):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_CUE_INVALID")
    cleared = saved.cleared
    if (not isinstance(cleared, tuple) or
            any(type(o) is not int or not 0 <= o < len(idx.points) for o in cleared) or
            tuple(sorted(set(cleared))) != cleared or set(cleared).intersection(found)):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_CLEAR_INVALID")
    if idx.bitmap_compression in ("dvd-none", "dvd-zlib"):
        if (idx.source_language != "en" or cleared
                or not isinstance(idx.dvd_codecprivate_sha256,str)
                or not re.fullmatch(r"[0-9a-f]{64}",idx.dvd_codecprivate_sha256)
                or not isinstance(saved.dvd_packet_hashes,tuple)
                or len(saved.dvd_packet_hashes)!=len(found)
                or any(not isinstance(x,str) or not re.fullmatch(r"[0-9a-f]{64}",x)
                       for x in saved.dvd_packet_hashes)
                or any(found[a][1]>found[b][0] for a,b in zip(found,tuple(found)[1:]))):
            raise SmartSeekUnavailable("SMART_SEEK_DVD_CHECKPOINT_INVALID")
    else:
        if idx.dvd_codecprivate_sha256 is not None or saved.dvd_packet_hashes:
            raise SmartSeekUnavailable("SMART_SEEK_DVD_CHECKPOINT_INVALID")
        if idx.bitmap_compression is None:
            if cleared:
                raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_CLEAR_INVALID")
        elif (idx.bitmap_compression not in ("none","zlib") or idx.source_language != "ja"
              or set(found).union(cleared) != set(range(saved.classified_count))):
            raise SmartSeekUnavailable("SMART_SEEK_PGS_CHECKPOINT_INVALID")
    return found


def _checkpoint_dir(root, fingerprint):
    if (not isinstance(root, Path) or not root.is_absolute() or root.is_symlink()
            or not isinstance(fingerprint, str) or not re.fullmatch(r"[0-9a-f]{64}", fingerprint)):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_ROOT_INVALID")
    parent = root / ".embedded-en"
    folder = parent / fingerprint
    if parent.is_symlink() or folder.is_symlink():
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_ROOT_INVALID")
    return folder


def load_capture(root, fingerprint, size):
    from automatic_lean120_worker import _json_bytes
    folder = _checkpoint_dir(root, fingerprint)
    if not folder.exists():
        return None
    if not folder.is_dir():
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_ROOT_INVALID")
    choices = []
    for file in folder.glob("capture-*.json"):
        m = re.fullmatch(r"capture-([0-9]{5})\.json", file.name)
        if not m:
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_INVALID")
        choices.append((int(m[1]), file))
    if not choices:
        return None
    count, path = max(choices, key=lambda item: item[0])
    try:
        if (path.is_symlink() or not path.is_file() or
                not 0 < path.stat().st_size <= MAX_CHECKPOINT_BYTES or count > MAX_POINTS):
            raise ValueError()
        doc = json.loads(path.read_bytes())
        if set(doc) != {"payload", "sha256"}:
            raise ValueError()
        payload = doc["payload"]
        if (hashlib.sha256(_json_bytes(payload)).hexdigest() != doc["sha256"] or
                (payload["schema"], frozenset(payload)) not in (
                    ("TTV-EMBEDDED-EN-CAPTURE-V1", frozenset(("schema","index","cues"))),
                    ("TTV-EMBEDDED-PGS-CAPTURE-V1", frozenset(("schema","index","cues","cleared"))),
                    ("TTV-EMBEDDED-DVD-CAPTURE-V1", frozenset(("schema","index","cues","dvd_packet_hashes"))))):
            raise ValueError()
        d = dict(payload["index"])
        d["points"] = tuple(tuple(x) for x in d["points"])
        idx = EmbeddedIndex(**d)
        cues = tuple(tuple(x) for x in payload["cues"])
        cleared = tuple(payload.get("cleared", ()))
        dvd_hashes=tuple(payload.get("dvd_packet_hashes",()))
        expected_schema=("TTV-EMBEDDED-DVD-CAPTURE-V1" if idx.bitmap_compression in ("dvd-none","dvd-zlib")
                         else "TTV-EMBEDDED-PGS-CAPTURE-V1" if idx.bitmap_compression is not None
                         else "TTV-EMBEDDED-EN-CAPTURE-V1")
        if payload["schema"]!=expected_schema or len(cues)+len(cleared)!=count:
            raise ValueError()
        saved = EmbeddedCapture(idx, cues, "SMART_SEEK_RESTORED", 0, cleared=cleared,
                                 dvd_packet_hashes=dvd_hashes)
        _validate_capture(saved, fingerprint, size)
        return saved
    except SmartSeekUnavailable:
        raise
    except (OSError, ValueError, TypeError, KeyError, UnicodeError, RecursionError):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_INVALID") from None


def _manual_fallback_fingerprint(fingerprint):
    return hashlib.sha256(("TTV-MANUAL-EMBEDDED-MULTI-V1:" + fingerprint).encode("ascii")).hexdigest()


def _pgs_fingerprint(fingerprint):
    return hashlib.sha256(("TTV-EMBEDDED-PGS-JPN-V1:" + fingerprint).encode("ascii")).hexdigest()


def _dvd_fingerprint(fingerprint):
    return hashlib.sha256(("TTV-EMBEDDED-DVD-ENG-V1:" + fingerprint).encode("ascii")).hexdigest()


def load_manual_capture(root, fingerprint, size, *, allow_pgs=False):
    if allow_pgs:
        saved = load_capture(root, _pgs_fingerprint(fingerprint), size)
        if saved is not None:
            if saved.index.bitmap_compression not in ("none","zlib"):
                raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
            return saved
        saved=load_capture(root,_dvd_fingerprint(fingerprint),size)
        if saved is not None:
            if saved.index.bitmap_compression not in ("dvd-none","dvd-zlib"):
                raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
            return saved
    saved = load_capture(root, _manual_fallback_fingerprint(fingerprint), size)
    if saved is not None:
        if saved.index.source_language == "en" or saved.index.bitmap_compression is not None:
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
        return saved
    saved = load_capture(root, fingerprint, size)
    if saved is not None and (saved.index.source_language != "en" or saved.index.bitmap_compression is not None):
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
    return saved


def save_capture(root, saved):
    """Immutable snapshots; earlier EN is never overwritten or discarded."""
    from automatic_lean120_worker import _json_bytes, _commit_new
    fingerprint, size = saved.index.source_fingerprint, saved.index.file_size
    found = _validate_capture(saved, fingerprint, size)
    folder = _checkpoint_dir(root, fingerprint)
    old = load_capture(root, fingerprint, size)
    if old is not None:
        if (old.index != saved.index or not set(old.cleared).issubset(saved.cleared)
                or any(dict(zip(found,saved.dvd_packet_hashes)).get(o)!=h
                       for (o,_,_,_),h in zip(old.cues,old.dvd_packet_hashes))
                or any(found.get(n) != (a, b, text) for n, a, b, text in old.cues)):
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_CONFLICT")
        if old.classified_count == saved.classified_count:
            return
    index_data = asdict(saved.index)
    if saved.index.source_language == "en":
        index_data.pop("source_language")
    if saved.index.dvd_codecprivate_sha256 is None:
        index_data.pop("dvd_codecprivate_sha256")
    if saved.index.bitmap_compression is None:
        index_data.pop("bitmap_compression")
        payload = {"schema": "TTV-EMBEDDED-EN-CAPTURE-V1",
                   "index": index_data, "cues": saved.cues}
    elif saved.index.bitmap_compression in ("dvd-none","dvd-zlib"):
        payload={"schema":"TTV-EMBEDDED-DVD-CAPTURE-V1","index":index_data,
                 "cues":saved.cues,"dvd_packet_hashes":saved.dvd_packet_hashes}
    else:
        payload = {"schema": "TTV-EMBEDDED-PGS-CAPTURE-V1",
                   "index": index_data, "cues": saved.cues, "cleared": saved.cleared}
    raw = _json_bytes({"payload": payload,
                      "sha256": hashlib.sha256(_json_bytes(payload)).hexdigest()})
    if len(raw) > MAX_CHECKPOINT_BYTES:
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_SIZE")
    try:
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        _commit_new(folder / ("capture-%05d.json" % saved.classified_count), raw)
    except OSError:
        raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_COMMIT_FAILED") from None


def capture(reader, *, prior=None, max_new=120, multilingual=False,
            buffered_continuation=False, playback_position=None, stop_capture=None, manual_text_index=False):
    if type(max_new) is not int or not 1 <= max_new <= 120:
        raise SmartSeekUnavailable("SMART_SEEK_CAPTURE_LIMIT")
    if prior is None:
        index = read_index(reader, multilingual=multilingual, **(
            {"manual_text_index": True} if manual_text_index else {}))
        if index.source_language != "en":
            index = replace(index, source_fingerprint=_manual_fallback_fingerprint(
                index.source_fingerprint))
        found = {}
    else:
        # The verified torrent/file identity is immutable. The private
        # checkpoint includes the validated index, so resume need not request
        # header/Cues ranges that playback has already evicted.
        found = _validate_capture(prior, reader.source_fingerprint, reader.size)
        index = prior.index
        if index.source_language != "en" and not multilingual:
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
    before = len(found)
    reader.refresh()
    p = reader.piece_length
    # Only unique Reader position may set priority; otherwise chronological.
    rs = reader.cache.get("Readers")
    rp = None
    if reader.max_offset == 0 and isinstance(rs, list) and len(rs) == 1 and isinstance(rs[0], dict):
        v = rs[0].get("Reader")
        if type(v) is int and 0 <= v < reader.piece_count:
            rp = v
    def aligned_warm(lo, hi):
        return reader.warm(lo // WINDOW * WINDOW,
                           min(reader.size - 1, (hi // WINDOW + 1) * WINDOW - 1))
    ready = []
    warm_ordinals = set()
    for ordinal, (_, co, rel) in enumerate(index.points):
        if ordinal in found:
            continue
        at = index.segment + co
        # Bounds on the relative hint are checked before using it for ranking.
        # The actual cluster header/BlockGroup are always validated by _cue.
        if (at + 5 + rel < reader.size and
                aligned_warm(at, min(reader.size - 1, at + WINDOW - 1)) and
                aligned_warm(at + 5 + rel, min(reader.size - 1, at + 12 + rel + WINDOW - 1))):
            warm_ordinals.add(ordinal)
        if reader.direct_ranges or ordinal in warm_ordinals:
            ready.append(ordinal)
    if reader.direct_ranges:
        # Prefer available windows, then the existing unique Reader hint
        # (not an attested TV playhead); unknown/multi-file stays chronological.
        def near_playback(i):
            if playback_position is None:
                return False
            stamp = round(index.points[i][0]*index.scale/1000000)
            return playback_position-10000 <= stamp <= playback_position+120000
        ready.sort(key=lambda i: (i not in warm_ordinals,
                    abs((index.segment + index.points[i][1]) // p - rp)
                    if rp is not None else 0, i))
        # Preserve the existing next-cohort membership whenever its reads
        # succeed. Playback is advisory read priority INSIDE that cohort,
        # not permission to move a later cue into a new paid segment.
        if playback_position is not None:
            ready[:max_new] = sorted(ready[:max_new],
                key=lambda i: (i not in warm_ordinals, not near_playback(i)))
    elif rp is not None:
        ready.sort(key=lambda i: (abs((index.segment + index.points[i][1]) // p - rp), i))
    if reader.optimize:
        # Only windows predicted by the indexed demand of this bounded step.
        # Hints cannot authorize a read or substitute for actual EBML validation.
        for ordinal in ready[:max_new]:
            _, co, rel = index.points[ordinal]
            at = index.segment + co
            for hint in (at, at+11, at+5+rel, at+12+rel):
                if 0 <= hint < reader.size:
                    reader.group_hints.add(hint//WINDOW*WINDOW)
    clusters = {}
    state = "SMART_SEEK_WAIT_CACHE"
    range_reason = None
    # AVD-13: a productive direct continuation should not spend its
    # remaining step on a run of stalled cold windows. The existing
    # durable progress retry resumes it; startup/no-progress stay unchanged.
    yield_after_progress = (reader.direct_ranges and before > 0
                            and (max_new == 120 or buffered_continuation))
    cold_timeout_streak = 0
    for ordinal in ready:
        if (len(found) - before >= max_new or
                (stop_capture is not None and stop_capture())):
            break
        failures_before = len(reader.failed_windows) if yield_after_progress else 0
        try:
            found[ordinal] = _cue(reader, index, index.points[ordinal], clusters)
            cold_timeout_streak = 0
        except SmartSeekUnavailable as exc:
            if exc.code == "SMART_SEEK_WAIT_CACHE":
                continue
            if reader.direct_ranges and exc.code == "INVALID_VINT":
                # A malformed cue-local EBML VINT cannot invalidate other
                # verified points. Do not admit this cue or mark it complete.
                state = "SMART_SEEK_CUE_INVALID_VINT"
                if range_reason is None:
                    range_reason = state
                continue
            if is_range_transient(exc.code):
                # A local range failure is not a global stop in manual mode.
                # Earlier/later verified ordinals keep their immutable identity.
                # The failed window is retried only by the next normal step.
                state = exc.code
                if range_reason is None:
                    range_reason = exc.code
                if reader.direct_ranges:
                    if (yield_after_progress and len(found) > before
                            and ordinal not in warm_ordinals
                            and exc.code == "SMART_SEEK_RANGE_TIMEOUT"
                            and len(reader.failed_windows) > failures_before):
                        cold_timeout_streak += 1
                        if cold_timeout_streak >= 2:
                            break
                    continue
                break
            if exc.code in ("SMART_SEEK_TIME_BUDGET", "SMART_SEEK_READ_BUDGET",
                            "SMART_SEEK_METADATA_UNAVAILABLE"):
                state = exc.code
                break
            raise
    if len(found) == len(index.points):
        state = "SMART_SEEK_INDEX_CAPTURED"
    elif len(found) > before and state == "SMART_SEEK_WAIT_CACHE":
        state = "SMART_SEEK_PARTIAL"
    return EmbeddedCapture(index, tuple((i, *found[i]) for i in sorted(found)),
                           state, len(found) - before, range_reason)



@dataclass(frozen=True)
class EmbeddedSegment:
    number: int
    ordinals: tuple[int, ...]
    handoff: object
    job: str
    source_projected: bool = False


@dataclass(frozen=True)
class EmbeddedAggregate:
    source_fingerprint: str
    index_sha256: str
    track: int
    ordinals: tuple[int, ...]
    indexed_count: int
    sha256: str
    payload: bytes
    voice_runs: tuple[tuple[int, ...], ...] = ()
    cleared_count: int = 0
    source_projected_ordinals: tuple[int, ...] = ()

    @property
    def index_complete(self):
        # Matroska Cues coverage is NOT proof of full-film subtitle coverage.
        return len(self.ordinals) + self.cleared_count == self.indexed_count


def _segment_handoff(index, found, ordinals, *, project_source=False):
    from assumed_source_handoff import AssumedEnglishSubtitle
    from automatic_lean120_worker import _json_bytes
    from cue_pipeline import Cue, render
    # A segment's identity includes exact track/index and ordinal membership,
    # not its position in the growing aggregate or a mutable SRT filename.
    key = hashlib.sha256(_json_bytes({
        "schema": "TTV-EMBEDDED-SEGMENT-V1",
        "source": index.source_fingerprint, "track": index.track,
        "index": index.sha256, "ordinals": ordinals,
    })).hexdigest()
    def cue_for_handoff(i, ordinal):
        start, end, text = found[ordinal]
        if project_source:
            text = _source_dialogue(text)
            if text is None:
                raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_SOUND_ONLY")
        if index.bitmap_compression is not None:
            # OCR may include blank layout lines inside one visible cue. SRT
            # treats those as separators. Repair only the handoff projection:
            # retain immutable captures and byte-identical valid segment jobs.
            lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
            if any(not line.strip() for line in lines):
                text = "\n".join(line for line in lines if line.strip())
        return Cue(i, start, end, text)

    data = render(tuple(cue_for_handoff(i, o)
                        for i, o in enumerate(ordinals, 1)), "srt")
    return AssumedEnglishSubtitle.from_supplied(
        media_key="media." + key, fmt="srt", source_bytes=data,
        source_language=index.source_language)


def _segment_record(segment):
    return {"schema": ("TTV-EMBEDDED-SEGMENT-SDH-R3" if segment.source_projected
                       else "TTV-EMBEDDED-SEGMENT-V1"),
            "number": segment.number, "ordinals": list(segment.ordinals),
            "source_sha256": segment.handoff.source_sha256,
            "media_key": segment.handoff.media_key, "job": segment.job}


def _segment_from_capture(saved, found, worker, number, ordinals, *, project_source=False):
    if (type(number) is not int or number < 1
            or not isinstance(ordinals, tuple)
            or not 0 < len(ordinals) <= (20 if number == 1 else 120)
            or any(type(o) is not int or o not in found for o in ordinals)
            or tuple(sorted(set(ordinals))) != ordinals):
        raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_ORDINAL_INVALID")
    projected = (project_source and _source_projection_enabled(saved) and
                 any(_source_dialogue(found[o][2]) != found[o][2] for o in ordinals))
    handoff = _segment_handoff(saved.index, found, ordinals, project_source=projected)
    return EmbeddedSegment(number, ordinals, handoff,
                           worker.job_fingerprint(handoff), projected)


def read_segments(root, saved, worker):
    """Read-only replay of immutable EN membership and pinned LEAN120 job IDs."""
    found = _validate_capture(saved, saved.index.source_fingerprint,
                              saved.index.file_size)
    folder = _checkpoint_dir(root, saved.index.source_fingerprint)
    used = set()
    result = []
    for n, path in enumerate(sorted(folder.glob("segment-*.json")), 1):
        try:
            if (path.name != "segment-%05d.json" % n
                    or path.is_symlink() or not path.is_file()
                    or not 0 < path.stat().st_size <= 8192):
                raise ValueError()
            row = json.loads(path.read_bytes())
            if not isinstance(row, dict) or not isinstance(row.get("ordinals"), list):
                raise ValueError()
            # Replay V1 source bytes exactly; only newly committed R3
            # segments use the source projection. Existing paid jobs survive.
            seg = _segment_from_capture(saved, found, worker, n,
                                        tuple(row["ordinals"]),
                                        project_source=row.get("schema") == "TTV-EMBEDDED-SEGMENT-SDH-R3")
            # Refuse profile/job drift rather than creating another paid job.
            if row != _segment_record(seg) or used.intersection(seg.ordinals):
                raise ValueError()
            used.update(seg.ordinals)
            result.append(seg)
        except (OSError, ValueError, TypeError, KeyError, RecursionError):
            raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_CHECKPOINT_INVALID") from None
    return tuple(result)


def adaptive_membership(root, saved, worker, playback, capture_sample, *, now=None):
    """Return only a new, short, useful continuation; no writes/provider.

    Estimates use actual same-source capture and completed provider-window
    measurements, scaled for a larger candidate (not a measured SLA).
    At most one discretionary short continuation per immutable index, inferred
    from retained membership. Missing data preserves the existing 8/20/120 plan.
    """
    if saved is None or saved.index_complete or not callable(playback):
        return ()
    measure = getattr(worker, "last_provider_window", None)
    if capture_sample is None or measure is None:
        return ()
    now = time.monotonic() if now is None else now
    fp, index_sha, n, capture_ms, measured_at = capture_sample
    job, previous_count, previous_chars, translate_ms, translated_at = measure
    if ((fp, index_sha) != (saved.index.source_fingerprint, saved.index.sha256)
            or not 0 <= now - measured_at <= 300
            or not 0 <= now - translated_at <= 300
            or n <= 0 or capture_ms <= 0 or translate_ms <= 0
            or previous_count <= 0 or previous_chars <= 0):
        return ()
    found = _validate_capture(saved, fp, saved.index.file_size)
    plans = read_segments(root, saved, worker)
    if not plans or plans[-1].job != job:
        return ()
    if any(len(seg.ordinals) < 120 for seg in plans[1:]):
        return ()
    used = {o for seg in plans for o in seg.ordinals}
    pending = pending_dialogue_ordinals(saved, used)
    if not 0 < len(pending) < 120:
        return ()
    # Membership alone is not a paid/complete translation receipt.
    aggregate = aggregate_segments(root, saved, worker)
    if aggregate is None or set(aggregate.ordinals) != used:
        return ()
    try:
        candidate = _segment_from_capture(saved, found, worker, len(plans)+1, pending,
                                          project_source=True)
        if worker.profile_for_source(candidate.handoff) != worker.profile_for_source(plans[-1].handoff):
            return ()
        windows = worker.progressive_session(candidate.handoff,
                                             embedded_continuation=True).windows
    except (ValueError, AttributeError):
        return ()
    # Cost budget: one discretionary boundary for this index, one real
    # LEAN120 window now. Compare projected cue-only calls across the remaining
    # index; unclassified points may later be cleared, and future text lengths
    # are unknown. This is NOT a token/price or whole-film window guarantee.
    remaining = len(saved.index.points) - len(used) - len(saved.cleared)
    if len(windows) != 1 or remaining < len(pending):
        return ()
    baseline = (remaining + 119) // 120
    projected = len(windows) + (remaining - len(pending) + 119) // 120
    if projected - baseline > 1:
        return ()
    chars = sum(len(c.text) for c in windows[0].target)
    # Startup 8 is a timing sample, NOT a ceiling on the next segment size.
    # Conservative linear scaling of both observed cue and character load;
    # retain the sample duration floor for smaller windows. Only an estimate.
    estimate_ms = translate_ms * max(1, len(pending) / previous_count,
                                     chars / previous_chars)
    try:
        hint = playback()
    except Exception:
        return ()  # optional telemetry, not a new prerequisite for translation
    if hint is None:
        return ()
    position, age_ms = hint
    if position < 0 or age_ms < 0:
        return ()
    cleared = set(saved.cleared)
    deadline_ms = None
    for ordinal in range(len(saved.index.points)):
        # An unresolved indexed point might still overlap the playhead.
        # Never classify it as silence, or reorder a retained segment.
        if ordinal in cleared:
            continue
        if ordinal not in found:
            return ()
        start, end, _ = found[ordinal]
        if ordinal not in used and end > position:
            deadline_ms = max(0, (start - position) / 1.25 - age_ms)
            break
    if deadline_ms is None:
        return ()
    wait_ms = capture_ms * (120-len(pending)) / n
    # Compare the estimated candidate duration now vs after capture wait.
    # Earlier admission may reduce delay even when neither path meets deadline.
    return pending if deadline_ms < wait_ms + estimate_ms else ()


def next_segment_limit(plans, *, fast_start=False, buffered=False):
    """Derive the next target from immutable membership, never retry count."""
    if not plans:
        return STARTUP_CUES if fast_start else 20
    if fast_start and buffered and len(plans[0].ordinals) <= STARTUP_CUES:
        if len(plans) == 1:
            return SECOND_BUFFER_CUES
        # Only the new 30-cue boundary leads to the 70-cue buffer.
        # A retained 60/90/120 or other historical boundary is not split.
        if len(plans) == 2 and len(plans[1].ordinals) == SECOND_BUFFER_CUES:
            return THIRD_BUFFER_CUES
    return 120


def prepare_segments(root, saved, worker, *, fast_start=False, early_ordinals=(),
                     buffered=False):
    """Freeze new ordinal groups BEFORE any translation; no provider here.

    Caller is the existing single Owner for this media. EN snapshots must be
    durable first. Leave small continuation tails pending until the index
    is captured; explicit manual startup can freeze up to eight available cues.
    """
    from automatic_lean120_worker import _commit_new, _json_bytes
    durable = load_capture(root, saved.index.source_fingerprint,
                           saved.index.file_size)
    if (durable is None or durable.index != saved.index or durable.cues != saved.cues
            or durable.cleared != saved.cleared
            or durable.dvd_packet_hashes != saved.dvd_packet_hashes):
        raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_CAPTURE_NOT_COMMITTED")
    found = _validate_capture(saved, saved.index.source_fingerprint,
                              saved.index.file_size)
    result = list(read_segments(root, saved, worker))
    used = {o for seg in result for o in seg.ordinals}
    pending = list(pending_dialogue_ordinals(saved, used))
    folder = _checkpoint_dir(root, saved.index.source_fingerprint)
    while pending:
        startup = fast_start and not result
        limit = next_segment_limit(result, fast_start=fast_start,
                                   buffered=buffered and saved.index.bitmap_compression is None)
        # The first manual segment can use already validated partial EN.
        # Historical segments retain their exact immutable membership.
        if not startup and len(pending) < limit and not saved.index_complete:
            # Only the exact newly eligible continuation can be frozen early.
            # Never split/rewrite a pre-existing segment or allow a stale hint
            # to change membership after another capture.
            if (limit in (SECOND_BUFFER_CUES, THIRD_BUFFER_CUES) or not fast_start or not result or tuple(pending) != early_ordinals
                    or any(len(seg.ordinals) < 120 for seg in result[1:])):
                break
        seg = _segment_from_capture(saved, found, worker, len(result) + 1,
                                    tuple(pending[:limit]), project_source=True)
        _commit_new(folder / ("segment-%05d.json" % seg.number),
                    _json_bytes(_segment_record(seg)))
        result.append(seg)
        del pending[:limit]
    return tuple(result)


def aggregate_segments(root, saved, worker):
    """Restore VI only from existing durable LEAN120 commits, no model call.

    The aggregate is independent of the ordinary prefix feed. Ordinal
    membership survives insertion before/between/after previous cues.
    """
    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
    from cue_pipeline import Cue, parse_cues, render
    found = _validate_capture(saved, saved.index.source_fingerprint,
                              saved.index.file_size)
    translated = {}
    voice_runs = []
    plans = read_segments(root, saved, worker)
    source_projected = set()
    used = {o for seg in plans for o in seg.ordinals}
    for seg in plans:
        revision = R2OwnerProgressiveRegistry._committed_revision(worker, seg.handoff)
        if revision is None:
            continue
        cues = parse_cues(revision.payload, "srt")
        if len(cues) != revision.translated_count or len(cues) > len(seg.ordinals):
            raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_VI_INVALID")
        for ordinal, cue in zip(seg.ordinals, cues):
            start, end, _ = found[ordinal]
            if (cue.start_ms, cue.end_ms) != (start, end) or ordinal in translated:
                raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_VI_INVALID")
            translated[ordinal] = cue
            if seg.source_projected:
                source_projected.add(ordinal)
        # Freeze narration grouping at immutable completed segment boundaries.
        # Never group across missing ordinals or a later inserted segment.
        if revision.complete:
            run = []
            for ordinal in seg.ordinals:
                if run and ordinal != run[-1] + 1:
                    voice_runs.append(tuple(run))
                    run = []
                run.append(ordinal)
            if run:
                voice_runs.append(tuple(run))
    if not translated:
        return None
    ordinals = tuple(sorted(translated))
    payload = render(tuple(Cue(i, translated[o].start_ms,
                               translated[o].end_ms, translated[o].text)
                           for i, o in enumerate(ordinals, 1)), "srt")
    parse_cues(payload, "srt")
    return EmbeddedAggregate(saved.index.source_fingerprint, saved.index.sha256,
                             saved.index.track, ordinals, len(saved.index.points),
                             hashlib.sha256(payload).hexdigest(), payload,
                             tuple(sorted(voice_runs)),
                             len(saved.cleared) + len(set(found) - used) -
                             len(pending_dialogue_ordinals(saved, used)),
                             tuple(sorted(source_projected)))


# Conservative presentation-only SDH projection. Keep source and LEAN120
# checkpoints byte-identical; do not infer SDH from parentheses alone.
_SDH_EN = re.compile(
    r"(?:(?:distant |loud |soft |faint |dramatic |tense |ominous |"
    r"upbeat |gentle |background |suspenseful |indistinct )*"
    r"(?:music(?: plays| continues| stops| fades(?: out| in)?)?|"
    r"gunfire|gunshots?|explosions?|footsteps?|thunder|applause|"
    r"cheering|clapping|screaming|whispering|inaudible|"
    r"(?:engine|motor|vehicle|car|truck)s? (?:revving|revs|roaring|roars|"
    r"starts?|stops?|rumbling|rumbles|idling|humming)|"
    r"(?:door|phone|bell|alarm|siren)s? (?:closes?|closing|opens?|opening|"
    r"slams?|slamming|rings?|ringing|sounds?|blaring|beeps?|beeping)|"
    r"(?:laugh(?:s|ing|ter)?|chuckl(?:es|ing)|sigh(?:s|ing)?|gasp(?:s|ing)?|"
    r"grunt(?:s|ing)?|groan(?:s|ing)?|cough(?:s|ing)?|pant(?:s|ing)?|"
    r"breath(?:ing|es)|sniff(?:s|ing)?|sob(?:s|bing)?)))", re.I)


# In the embedded English caption convention, square-bracketed stage
# notes are metadata, not dialogue. Mutiny's residual audit found 269
# such notes and no parenthetical notes. Do not classify arbitrary
# parenthetical text or remove obvious bracketed speech/on-screen text.
_SDH_EN_PROTECTED = re.compile(
    r"(?:\b(?:i|you|we|he|she|they|it|me|us|him|her|them|my|your|"
    r"our|their|mine|yours|ours|theirs|not|never|don't|can't|won't|"
    r"isn't|wasn't|what|why|where|when|who|how)\b|"
    r"^(?:please|yes|no|hello|hi|hey|okay|ok|wait|stop|go|come|"
    r"look|listen|play|turn|put|take|give|tell|keep|let|welcome|"
    r"help|run|leave|open|close|get|do|say|read|exit|entrance|danger|"
    r"chapter|title|sign|text|on[- ]screen|translation|written|"
    r"subtitles?|caption|copyright|the end)\b|"
    r"[:?\"“”♪♫]|\d)", re.I)
_SDH_VI_PROTECTED = re.compile(
    r"(?:\b(?:tôi|chúng tôi|chúng ta|chúng mình|mình|bạn|"
    r"của tôi|của anh|của em|của bạn|đừng|hãy|tại sao|"
    r"làm gì|bao giờ|ở đâu|là gì|đúng không)\b|"
    r"^(?:xin chào|chào|vâng|dạ|không|có|được|đi|đến|đợi|"
    r"dừng|mở|đóng|nghe|nhìn|chơi|cứu|chú ý|lối ra|lối vào|"
    r"cấm|chương|tiêu đề|biển báo|dòng chữ|văn bản|trên màn hình|"
    r"bản dịch|hết phim)\b|[:?\"“”♪♫]|\d)", re.I)
_ANNOTATION = re.compile(r"\[([^\[\]\n]+)\]|\(([^()\n]+)\)")
_STYLE = re.compile(r"</?(?:i|b|u)\s*>", re.I)
# Do not infer a stage note from punctuation alone: only the explicit
# square-bracket convention plus a bounded non-sentence note shape.
_SDH_SQUARE_NOTE = re.compile(r"[\w][\w\s'’&,./-]{0,159}\Z")


def _square_stage_note(match, protected):
    if match.group(1) is None:
        return False
    raw = " ".join(_STYLE.sub("", match.group(1)).split())
    if not raw or protected.search(raw) or "!" in raw:
        return False
    return _SDH_SQUARE_NOTE.fullmatch(raw.rstrip("., ")) is not None


# Numbers are not intrinsically dialogue. Classify caption labels by
# actor + ordinal + optional stage action, not by the mere presence of a
# digit. A descriptor before a known role is allowed for stage actions;
# unqualified numbers, signage and quoted/actual speech stay protected.
_NUMBERED_EN_ROLE = r"(?:man|men|woman|women|boy|girl|guy|person|voice|speaker|guard|soldier|officer|policeman|policewoman|cop|henchman|henchmen|thug|fighter|driver|worker|passenger|crewman|crew|doctor|nurse|reporter|agent|attacker|customer|bystander|male|female|inmate|prisoner|sailor|mercenary|character|announcer|operator|voiceover|bodyguard|gunman|gunmen|goon|gangster|sentry|pilot|narrator|assistant|captain|sergeant|merc|bouncer)"
_NUMBERED_EN_ACTION = r"(?:grunt\w*|groan\w*|breath\w*|pant\w*|gasp\w*|sigh\w*|cough\w*|laugh\w*|chuckl\w*|sniff\w*|sob\w*|cry\w*|whisper\w*|scream\w*|shout\w*|yell\w*|mutter\w*|murmur\w*|speak\w*|talk\w*|chatter\w*|sing\w*|humm\w*|whistl\w*|snarl\w*|growl\w*|struggl\w*|chok\w*|moan\w*|whimper\w*|exclaim\w*|curs\w*|react\w*|gurg\w*|retch\w*|scoff\w*|inhale\w*|exhale\w*|spit\w*|clear(?:s|ing)?\s+(?:his|her|their)?\s*throat)"
_NUMBERED_EN_LABEL = _NUMBERED_EN_ROLE + r"\s*#?\s*\d{1,2}"
# A descriptor is bounded and permitted only where the role/ordinal and
# stage action or language qualifier provide positive evidence.
_NUMBERED_EN_DESC = r"(?:[a-z][a-z'-]*\s+){0,2}"
_NUMBERED_EN_LANGUAGE = r"(?:english|spanish|french|russian|arabic|german|hindi|urdu|mandarin|chinese|cantonese|japanese|korean|italian|portuguese|polish|foreign|language|dialect|background|distance|unison)"
_NUMBERED_EN_STAGE = re.compile(
    r"(?:" + _NUMBERED_EN_LABEL + r")(?:\s*(?:,|&|and)\s*" +
    _NUMBERED_EN_LABEL + r")*|" +
    _NUMBERED_EN_DESC + _NUMBERED_EN_LABEL +
    r"(?:\s+(?:" + _NUMBERED_EN_ACTION +
    r")(?:\s+[a-z][a-z'-]*){0,6}(?:\s*[,;&]\s*(?:" +
    _NUMBERED_EN_ACTION + r")(?:\s+[a-z][a-z'-]*){0,4})*"
    r"|\s+in\s+" + _NUMBERED_EN_LANGUAGE + r")", re.I)
_NUMBERED_VI_ROLE = r"(?:người đàn ông|người phụ nữ|người nói|giọng nói|giọng nam|giọng nữ|nam|nữ|người|anh chàng|cô gái|chàng trai|lính|binh sĩ|cảnh sát|bảo vệ|tay súng|tên côn đồ|tên lính|người lính|tài xế|nhân viên|đặc vụ|nhân vật|giọng|phát thanh viên|vệ sĩ|lính đánh thuê|kẻ tấn công|tên lưu manh)"
_NUMBERED_VI_LABEL = _NUMBERED_VI_ROLE + r"\s*(?:số\s*)?#?\s*\d{1,2}"
_NUMBERED_VI_STAGE = re.compile(
    r"(?:" + _NUMBERED_VI_LABEL + r")(?:\s*(?:,|&|và)\s*" +
    _NUMBERED_VI_LABEL + r")*(?:\s+(?:rên|thở|hổn hển|cười|ho|khóc|hét|la|nói|thì thầm|lẩm bẩm|gầm|rít|gào|rên rỉ|hú|gọi|chửi|kêu)(?:\s+[\w’'-]+){0,8})?", re.I)


def _numbered_stage(match, grammar):
    if match.group(1) is None:
        return False
    text = " ".join(_STYLE.sub("", match.group(1)).split()).rstrip("., ")
    # Retain real dialogue cues even when a label and a stage verb occur.
    guard = _SDH_EN_PROTECTED if grammar is _NUMBERED_EN_STAGE else _SDH_VI_PROTECTED
    without_digits = re.sub(r"#?\d+", "", text)
    return (grammar.fullmatch(text) is not None and
            not guard.search(without_digits))


def _numbered_source_target(source_note, target_note):
    """Source-proven role ordinal can align translated metadata despite
    localized actor labels. Never treat a free-standing number as SDH.
    """
    if not _numbered_stage(source_note, _NUMBERED_EN_STAGE) or target_note.group(1) is None:
        return False
    en = source_note.group(1)
    vi = " ".join(_STYLE.sub("", target_note.group(1)).split())
    ids = re.findall(r"\d+", en)
    if not ids or re.findall(r"\d+", vi) != ids:
        return False
    # The exact EN caption role and equal ordinals are positive evidence;
    # still keep quotes, questions, visible text and protected speech.
    return not _SDH_VI_PROTECTED.search(re.sub(r"#?\d+", "", vi)) and \
        _SDH_SQUARE_NOTE.fullmatch(vi.rstrip("., ").replace("#", "")) is not None


def _sound_note(match):
    note = " ".join((match.group(1) or match.group(2)).split()).rstrip(".!,")
    if _SDH_EN.fullmatch(note) is not None:
        return True
    return (_numbered_stage(match, _NUMBERED_EN_STAGE) or
            _square_stage_note(match, _SDH_EN_PROTECTED))


def _source_dialogue(source):
    """Classify against immutable EN; None means a sound-only cue."""
    normalized = _STYLE.sub("", source)
    if not any(_sound_note(m) for m in _ANNOTATION.finditer(normalized)):
        return source
    cleaned = _ANNOTATION.sub(lambda m: "" if _sound_note(m) else m.group(), normalized)
    return "\n".join(line.strip() for line in cleaned.splitlines() if line.strip()) or None


def _source_projection_enabled(saved):
    return saved.index.source_language == "en" and saved.index.bitmap_compression is None


def pending_dialogue_ordinals(saved, used):
    """New work only; immutable historical segment membership is never changed."""
    enabled = _source_projection_enabled(saved)
    return tuple(o for o, _, _, text in saved.cues
                 if o not in used and (not enabled or _source_dialogue(text) is not None))


_SDH_VI = re.compile(
    r"^(?:tiếng(?:\s+.+)?|âm thanh(?:\s+.+)?|nhạc(?:\s+.+)?|"
    r"(?:nhạc nền|bản nhạc|động cơ|máy móc|kim loại|còi|chuông)"
    r"(?:\s+.+)?|(?:cả hai|mọi người|người đàn ông|người phụ nữ|"
    r"ai đó|đám đông)\s+(?:rên|thở|cười|ho|khóc|hét|nói không rõ|"
    r"nói lí nhí|lẩm bẩm)(?:\s+.+)?|"
    r"(?:rồ ga|thở dốc|thở dài|thở hổn hển|cười khúc khích|"
    r"cười lớn|cười|ho|khóc|rên|hét|vỗ tay|không nghe rõ|"
    r"nói không rõ|nói lí nhí|lẩm bẩm|lạch cạch|leng keng|"
    r"rầm rầm|ầm ầm|rì rầm|xì xào|rít lên|gầm rú)"
    r"(?:\s+(?:lớn|nhẹ|khẽ|to|liên tục|từ xa|ở xa|không rõ))?)$",
    re.I)


def _vi_sound_note(match):
    note = " ".join(_STYLE.sub("", match.group(1) or match.group(2)).split())
    if _numbered_stage(match, _NUMBERED_VI_STAGE):
        return True
    if _SDH_VI_PROTECTED.search(note):
        return False
    if _SDH_VI.fullmatch(note.rstrip(".!,")) is not None:
        return True
    return _square_stage_note(match, _SDH_VI_PROTECTED)

def _aligned_sdh_target(source_note, target_note):
    # A target number can carry meaning. Require source-proven equal
    # actor ordinals rather than treating any numbered VI label as noise.
    if re.search(r"\d", target_note.group()):
        return _numbered_source_target(source_note, target_note)
    return _vi_sound_note(target_note)


def _sdh_projection_text(source, translated):
    """Project paired EN/VI cues; never rewrite the stored translation."""
    source = _STYLE.sub("", source)
    annotations = list(_ANNOTATION.finditer(source))
    notes = [m for m in annotations if _sound_note(m)]
    if not notes:
        return translated
    if _source_dialogue(source) is None:
        return None
    targets = list(_ANNOTATION.finditer(translated))
    remove = set()
    if len(targets) == len(annotations):
        remove.update(t.start() for a, t in zip(annotations, targets)
                      if _sound_note(a) and _aligned_sdh_target(a, t))
    elif len(notes) == len(annotations):
        # Translation may split one sound annotation into several, or omit
        # some of them. All EN annotations are known SDH; remove only
        # independently recognizable VI sound descriptions.
        remove.update(t.start() for t in targets if
                      any(_aligned_sdh_target(a, t) for a in notes))
    if not remove:
        return translated
    clean = _ANNOTATION.sub(lambda m: "" if m.start() in remove else m.group(), translated)
    clean = "\n".join(line.strip() for line in clean.splitlines()
                      if _STYLE.sub("", line).strip())
    # Never erase a mixed cue if the translation did not retain dialogue.
    return clean if _STYLE.sub("", clean).strip() else translated

def clean_embedded_display(saved, aggregate):
    """Project already verified EN/VI pairs for P4 and narration only.
    Raw aggregate coverage and every persisted translation remain unchanged.
    """
    from cue_pipeline import Cue, parse_cues, render
    if aggregate is None or saved.index.source_language != "en":
        return aggregate
    found = _validate_capture(saved, saved.index.source_fingerprint,
                              saved.index.file_size)
    raw = parse_cues(aggregate.payload, "srt")
    if len(raw) != len(aggregate.ordinals):
        raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_VI_INVALID")
    visible = {}
    for ordinal, cue in zip(aggregate.ordinals, raw):
        start, end, source = found[ordinal]
        if (start, end) != (cue.start_ms, cue.end_ms):
            raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_VI_INVALID")
        # New segments already translated the clean EN dialogue. Do not
        # map the old source's discarded annotations onto translated speech.
        if ordinal in aggregate.source_projected_ordinals:
            source = _source_dialogue(source)
            if source is None:
                raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_SOUND_ONLY")
        text = _sdh_projection_text(source, cue.text)
        if text is not None:
            visible[ordinal] = replace(cue, text=text)
    if not visible:
        return None
    ordinals = tuple(sorted(visible))
    runs = []
    for run in aggregate.voice_runs:
        current = []
        for ordinal in run:
            if ordinal not in visible:
                if current:
                    runs.append(tuple(current))
                    current = []
            else:
                current.append(ordinal)
        if current:
            runs.append(tuple(current))
    payload = render(tuple(Cue(i, visible[o].start_ms, visible[o].end_ms,
                               visible[o].text)
                           for i, o in enumerate(ordinals, 1)), "srt")
    parse_cues(payload, "srt")
    return replace(aggregate, ordinals=ordinals, payload=payload,
                   sha256=hashlib.sha256(payload).hexdigest(),
                   voice_runs=tuple(runs),
                   cleared_count=aggregate.cleared_count+len(raw)-len(visible))


def translate_segments(root, saved, worker, *, on_aggregate=None, fast_start=False,
                       early_ordinals=(), buffered=False, on_capture_next=None,
                       capture_done=None):
    """Run only the existing checkpointed worker on committed EN segments.

    This candidate helper is not an Owner lifecycle entry point. Caller
    owns the already-authorized request; no acquisition/provider fallback.
    """
    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
    if on_aggregate is not None and not callable(on_aggregate):
        raise SmartSeekUnavailable("SMART_SEEK_AGGREGATE_CALLBACK_INVALID")
    plans = prepare_segments(root, saved, worker, fast_start=fast_start,
                             early_ordinals=early_ordinals, buffered=buffered)
    for seg in plans:
        if worker.job_fingerprint(seg.handoff) != seg.job:
            raise SmartSeekUnavailable("SMART_SEEK_SEGMENT_JOB_CHANGED")
        prior = R2OwnerProgressiveRegistry._committed_revision(worker, seg.handoff)
        if prior is not None and prior.complete:
            continue

        def publish(_revision):
            if on_aggregate is not None:
                on_aggregate(aggregate_segments(root, saved, worker))

        capture_next = ({"capture_next": lambda: on_capture_next(plans)}
                        if on_capture_next is not None and seg == plans[-1] else {})
        if capture_next and capture_done is not None:
            capture_next["capture_done"] = capture_done
        route = {"first_segment": plans[0].handoff} if seg.number > 1 else {}
        worker.run_embedded_segment(seg.handoff, continuation=seg.number > 1,
                                    on_revision=publish, **capture_next, **route)
    return aggregate_segments(root, saved, worker)


def selected_capture(config, media, selected, *, private_root=None, prior=None,
                     direct_ranges=False, multilingual=False, allow_pgs=False,
                     capture_limit=None, playback_position=None, stop_capture=None, manual_text_index=False):
    """Entry seam for Owner: caller already authenticated the selected film.
    No global state, no title enumeration, no /ffp or FFmpeg.
    """
    from matcher import Media
    from owner_selected_file_resolver import TorrServerSelectedFile, _fingerprint
    from owner_torrserver_readonly import OwnerLocalTorrServer
    if (not isinstance(media, Media) or not isinstance(config, OwnerLocalTorrServer)
            or not isinstance(selected, TorrServerSelectedFile)
            or media.server_profile_id != config.profile_id or
            not _HASH.fullmatch(media.torrent_hash) or
            type(media.file_index) is not int or not 0 <= media.file_index < 4096 or
            selected.id != media.file_index or type(selected.length) is not int or selected.length <= 0 or
            selected.path.rsplit("/", 1)[-1] != media.filename or
            not selected.path.lower().endswith(".mkv")):
        raise SmartSeekUnavailable("SMART_SEEK_SELECTED_MEDIA_INVALID")
    base = "http://127.0.0.1:" + str(config.localhost_port)
    h = media.torrent_hash
    doc = _post(base, "/torrents", {"action": "get", "hash": h}, MAX_INDEX)
    total = selected_file_layout(doc, h, selected.id, selected.path, selected.length,
                                 defer_missing=direct_ranges)
    fingerprint = _fingerprint(config.profile_id, h, selected.id)
    if private_root is not None:
        from owner_selected_file_resolver import history_key
        fingerprint = history_key(private_root, fingerprint)
        if prior is not None:
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_SOURCE_AMBIGUOUS")
        prior = (load_manual_capture(private_root, fingerprint, selected.length, allow_pgs=allow_pgs)
                 if multilingual else load_capture(private_root, fingerprint, selected.length))
    if prior is not None:
        if prior.index.bitmap_compression is not None:
            if not allow_pgs or not direct_ranges or not multilingual:
                raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
            expected = (_dvd_fingerprint(fingerprint) if prior.index.bitmap_compression in ("dvd-none","dvd-zlib")
                        else _pgs_fingerprint(fingerprint))
        else:
            expected = (_manual_fallback_fingerprint(fingerprint)
                        if multilingual and prior.index.source_language != "en" else fingerprint)
        _validate_capture(prior, expected, selected.length)
        if prior.index.source_language != "en" and not multilingual:
            raise SmartSeekUnavailable("SMART_SEEK_CHECKPOINT_IDENTITY")
        fingerprint = expected
    if prior is not None and prior.index_complete:
        _validate_capture(prior, fingerprint, selected.length)
        # All indexed EN is durable; no cache endpoint or range needed.
        return replace(prior, state="SMART_SEEK_INDEX_CAPTURED", new_cues=0, range_reason=None)

    def current_cache():
        c = _post(base, "/cache", {"action": "get", "hash": h}, 8*1024*1024)
        if not isinstance(c, dict) or not isinstance(c.get("Torrent"), dict):
            raise SmartSeekUnavailable("SMART_SEEK_METADATA_UNAVAILABLE")
        if selected_file_layout(c["Torrent"], h, selected.id, selected.path, selected.length,
                                defer_missing=direct_ranges) != total:
            raise SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_CHANGED")
        return c

    # Only new explicitly requested Embedded jobs take the startup path.
    # A retained first segment (including legacy 20) is never rechunked.
    startup = (direct_ranges and private_root is not None and
               not (_checkpoint_dir(private_root, fingerprint) /
                    "segment-00001.json").exists())
    if startup and prior is not None and prior.cues:
        # Release already durable EN before doing another cold read.
        # The normal segment validator still owns membership and job IDs.
        return prior

    rd = WarmRangeReader(size=selected.length, torrent_hash=h, torrent_size=total,
                         stream_buffer=STREAM_BUFFER, source_fingerprint=fingerprint,
                         direct_ranges=direct_ranges,
                         optimize=(capture_limit is not None and prior is not None
                                   and prior.index.bitmap_compression is None),
                         cache_fetch=current_cache,
                         range_fetch=lambda lo, hi: _range(base, h, selected.id, selected.length, lo, hi))
    saved = None
    failure = None
    try:
        if prior is not None and prior.index.bitmap_compression is not None:
            if prior.index.bitmap_compression in ("dvd-none","dvd-zlib"):
                from owner_dvd_bitmap_ocr import capture_indexed_dvd
                saved=capture_indexed_dvd(rd,private_root,prior=prior,
                    max_cues=min(8,capture_limit) if capture_limit is not None else 8,stop_capture=stop_capture,playback_position=playback_position)
            else:
                from owner_bitmap_ocr import capture_indexed_pgs
                saved = capture_indexed_pgs(rd, private_root, prior=prior)
        else:
            try:
                limit = STARTUP_CUES if startup else 120
                if capture_limit is not None:
                    if not direct_ranges or type(capture_limit) is not int or not 1 <= capture_limit <= 120:
                        raise SmartSeekUnavailable("SMART_SEEK_CAPTURE_LIMIT")
                    limit = min(limit, capture_limit)
                saved = capture(rd, prior=prior, max_new=limit, multilingual=multilingual,
                                buffered_continuation=(capture_limit is not None and not startup),
                                playback_position=playback_position if not startup else None,
                                stop_capture=stop_capture,
                                **({"manual_text_index": True} if manual_text_index else {}))
            except SmartSeekUnavailable as exc:
                if (not allow_pgs or not direct_ranges or not multilingual or prior is not None
                        or private_root is None or exc.code != "SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND"):
                    raise
                from owner_bitmap_ocr import capture_indexed_pgs
                try:
                    saved = capture_indexed_pgs(rd, private_root)
                except SmartSeekUnavailable as bitmap_error:
                    if bitmap_error.code!="SMART_SEEK_BITMAP_OCR_DVD_SUBTITLE_UNSUPPORTED":
                        raise
                    from owner_dvd_bitmap_ocr import capture_indexed_dvd
                    saved=capture_indexed_dvd(rd,private_root,
                        max_cues=min(8,capture_limit) if capture_limit is not None else 8,stop_capture=stop_capture,playback_position=playback_position)
        if private_root is not None:
            save_capture(private_root, saved)
        return saved
    except SmartSeekUnavailable as exc:
        failure = exc.code
        raise
    finally:
        if capture_limit is not None:
            try:
                from owner_session_bridge import owner_full_trace
                owner_full_trace("P2_SMART_SEEK_RANGE_TIMING",
                    source_fingerprint=_fingerprint(config.profile_id,h,selected.id),
                    requests=rd.requests, attempted_bytes=rd.bytes,
                    new_cues=saved.new_cues if saved is not None and failure is None else 0,
                    reason=failure or ((saved.range_reason or saved.state)
                                      if saved is not None else "SMART_SEEK_UNEXPECTED_ERROR"),
                    **rd.metrics)
            except Exception:
                pass

