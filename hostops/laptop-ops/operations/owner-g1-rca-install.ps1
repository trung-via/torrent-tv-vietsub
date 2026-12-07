# AVD-13: one Smart Seek module; preserve blocked events and durable checkpoints.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sourceCommit='29302214e1382f3f8019eae58f4d6f2fcca8e0e0'
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$installed=Join-Path $owner 'app\poc'
$entryRoot=Join-Path $installed 'p2-sub-discovery'
$stateRoot=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\P2\auto-lean120-state'
$taskName='TorrentTV-Vietsub-OwnerAgent'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '^[0-9a-f]{32}$'){throw 'G1_RCA_REQUEST_INVALID'}
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$stage=$null;$backup=$null;$stopped=$false;$touched=$false;$oldPid=0L
$phase='PREFLIGHT';$code='UNKNOWN';$count=0;$newPid=0L
$recipe=@'
[{"path":"p2-sub-discovery/owner_embedded_smart_seek.py","old":"fb9ed73f70971c03256d9305f9873c9bc5495085","sha":"b95ef78b17fd14ba3454cd00d73fa36d210b7021","source":"\"\"\"Bounded, source-agnostic MKV subtitle reader (warm or explicit direct).\nPort of EF-R03I Smart Seek (d4a52b20); no service, worker or provider.\nThe caller supplies the verified selected file, not a title search.\nThe Cues index is a partial coverage map, never proof of full-film subtitles.\n\"\"\"\nfrom __future__ import annotations\n\nfrom dataclasses import dataclass\nimport hashlib\nimport json\nimport re\nimport time\nfrom pathlib import Path\nfrom dataclasses import asdict\nfrom urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler\nfrom urllib.error import HTTPError, URLError\nfrom http.client import HTTPException\n\nWINDOW = 65536\nSTARTUP_CUES = 8\nMAX_PAYLOAD = 16 * 1024 * 1024\nMAX_INDEX = 2 * 1024 * 1024\nMAX_POINTS = 20000\n# MatriX.152 Stream wraps the selected file reader in a 1 MiB bufio.Reader.\n# Account for internal read-ahead, including a possible file-boundary crossing.\nSTREAM_BUFFER = 1 << 20\nMAX_CHECKPOINT_BYTES = 16 * 1024 * 1024\n_HASH = re.compile(r\"(?:[0-9a-f]{40}|[0-9a-f]{64})\\Z\")\n\n\nclass SmartSeekUnavailable(ValueError):\n    @property\n    def code(self):\n        return str(self)\n\n\ndef vint(buf, offset, *, size):\n    if offset >= len(buf):\n        raise SmartSeekUnavailable(\"TRUNCATED_EBML\")\n    first = buf[offset]\n    if first == 0:\n        raise SmartSeekUnavailable(\"INVALID_VINT\")\n    width = 9 - first.bit_length()\n    if width > (8 if size else 4) or offset + width > len(buf):\n        raise SmartSeekUnavailable(\"INVALID_VINT\")\n    raw = int.from_bytes(buf[offset:offset + width], \"big\")\n    if size:\n        raw &= (1 << (width * 7)) - 1\n        if raw == (1 << (width * 7)) - 1:\n            raise SmartSeekUnavailable(\"UNKNOWN_ELEMENT_SIZE\")\n    return raw, width\n\n\ndef children(data):\n    position = 0\n    while position < len(data):\n        eid, ilen = vint(data, position, size=False)\n        length, slen = vint(data, position + ilen, size=True)\n        start = position + ilen + slen\n        end = start + length\n        if end > len(data):\n            raise SmartSeekUnavailable(\"TRUNCATED_EBML\")\n        yield eid, data[start:end], position\n        position = end\n\n\ndef fields(data):\n    return {eid: value for eid, value, _ in children(data)}\n\n\ndef number(data):\n    return int.from_bytes(data, \"big\")\n\n\nclass _NoRedirect(HTTPRedirectHandler):\n    def redirect_request(self, *args):\n        return None\n\n\ndef _opener():\n    return build_opener(ProxyHandler({}), _NoRedirect())\n\n\ndef _post(base, path, body, cap):\n    try:\n        req = Request(base + path, data=json.dumps(body).encode(\"ascii\"),\n                      headers={\"Content-Type\": \"application/json\",\n                               \"Cache-Control\": \"no-store\"})\n        with _opener().open(req, timeout=2) as response:\n            raw = response.read(cap + 1)\n            if response.status != 200 or len(raw) > cap:\n                raise SmartSeekUnavailable(\"SMART_SEEK_METADATA_SIZE\")\n            return json.loads(raw)\n    except (HTTPError, URLError, OSError, TimeoutError, UnicodeError):\n        raise SmartSeekUnavailable(\"SMART_SEEK_METADATA_UNAVAILABLE\") from None\n    except (ValueError, RecursionError) as exc:\n        if isinstance(exc, SmartSeekUnavailable):\n            raise\n        raise SmartSeekUnavailable(\"SMART_SEEK_METADATA_INVALID\") from None\n\n\ndef is_range_transient(code):\n    \"\"\"Transport failures can retry; an invalid identity/range cannot.\"\"\"\n    return (code in (\"SMART_SEEK_RANGE_UNAVAILABLE\", \"SMART_SEEK_RANGE_SHORT\",\n                     \"SMART_SEEK_RANGE_TIMEOUT\", \"SMART_SEEK_RANGE_CONNECT\",\n                     \"SMART_SEEK_RANGE_IO\")\n            or re.fullmatch(r\"SMART_SEEK_RANGE_HTTP_[1-5][0-9]{2}\", code) is not None)\n\n\ndef _range(base, torrent_hash, file_index, size, lo, hi):\n    try:\n        request = Request(base + \"/play/\" + torrent_hash + \"/\" + str(file_index),\n                          headers={\"Range\": f\"bytes={lo}-{hi}\",\n                                   \"Connection\": \"close\",\n                                   \"Accept-Encoding\": \"identity\",\n                                   \"Cache-Control\": \"no-store\"})\n        with _opener().open(request, timeout=4) as response:\n            if (response.status != 206 or\n                    response.headers.get(\"Content-Range\") != f\"bytes {lo}-{hi}/{size}\"):\n                raise SmartSeekUnavailable(\"SMART_SEEK_RANGE_MISMATCH\")\n            return response.read(hi - lo + 1)\n    except HTTPError as exc:\n        raise SmartSeekUnavailable(f\"SMART_SEEK_RANGE_HTTP_{exc.code}\") from None\n    except URLError as exc:\n        raise SmartSeekUnavailable(\n            \"SMART_SEEK_RANGE_TIMEOUT\" if isinstance(exc.reason, TimeoutError)\n            else \"SMART_SEEK_RANGE_CONNECT\") from None\n    except TimeoutError:\n        raise SmartSeekUnavailable(\"SMART_SEEK_RANGE_TIMEOUT\") from None\n    except (OSError, HTTPException):\n        raise SmartSeekUnavailable(\"SMART_SEEK_RANGE_IO\") from None\n\n\ndef selected_file_layout(doc, torrent_hash, file_index, path, size):\n    \"\"\"Validate complete inventory; return torrent length, NOT a guessed offset.\n\n    MatriX.152 Status sorts FileStats by path before assigning IDs. The pinned\n    tsynik/torrent v1.2.34 initFiles accumulates original metainfo lengths.\n    Thus the selected file starts somewhere in [0, total - size]. The public\n    API does not expose exact offsets. Requiring the union of possible pieces\n    to be warm is conservative and needs no metainfo database or new service.\n    \"\"\"\n    if not isinstance(doc, dict) or doc.get(\"hash\") != torrent_hash:\n        raise SmartSeekUnavailable(\"SMART_SEEK_MEDIA_CHANGED\")\n    files, total = doc.get(\"file_stats\"), doc.get(\"torrent_size\")\n    if (not isinstance(files, list) or not 0 < len(files) <= 4096\n            or type(total) is not int or total < size):\n        raise SmartSeekUnavailable(\"SMART_SEEK_PIECE_MAPPING_UNVERIFIED\")\n    ids, names, lengths, selected = set(), set(), 0, None\n    for f in files:\n        if (not isinstance(f, dict) or type(f.get(\"id\")) is not int\n                or not 1 <= f[\"id\"] <= len(files) or f[\"id\"] in ids\n                or not isinstance(f.get(\"path\"), str) or not f[\"path\"]\n                or f[\"path\"] in names or type(f.get(\"length\")) is not int\n                or f[\"length\"] < 0):\n            raise SmartSeekUnavailable(\"SMART_SEEK_PIECE_MAPPING_UNVERIFIED\")\n        ids.add(f[\"id\"])\n        names.add(f[\"path\"])\n        lengths += f[\"length\"]\n        if f[\"id\"] == file_index:\n            selected = f\n    if lengths != total:\n        raise SmartSeekUnavailable(\"SMART_SEEK_PIECE_MAPPING_UNVERIFIED\")\n    if selected is None or selected[\"path\"] != path or selected[\"length\"] != size:\n        raise SmartSeekUnavailable(\"SMART_SEEK_MEDIA_CHANGED\")\n    return total\n\n\nclass WarmRangeReader:\n    def __init__(self, *, size, torrent_hash, source_fingerprint, cache_fetch, range_fetch,\n                 torrent_size=None, stream_buffer=0, direct_ranges=False):\n        if (type(size) is not int or size <= 0 or not isinstance(torrent_hash, str)\n                or not _HASH.fullmatch(torrent_hash) or not isinstance(source_fingerprint, str)\n                or not re.fullmatch(r\"[0-9a-f]{64}\", source_fingerprint)):\n\n            raise SmartSeekUnavailable(\"SMART_SEEK_MEDIA_INVALID\")\n        total = size if torrent_size is None else torrent_size\n        if type(total) is not int or total < size or stream_buffer not in (0, STREAM_BUFFER):\n            raise SmartSeekUnavailable(\"SMART_SEEK_PIECE_MAPPING_UNVERIFIED\")\n        self.size = size\n        self.torrent_size = total\n        self.max_offset = total - size\n        self.stream_buffer = stream_buffer\n        self.direct_ranges = direct_ranges\n        self.hash = torrent_hash\n        self.source_fingerprint = source_fingerprint\n        self._cache_fetch = cache_fetch\n        self._range_fetch = range_fetch\n        self.deadline = time.monotonic() + 40\n        self.requests = self.bytes = 0\n        self.windows = {}\n        self.failed_windows = {}  # this capture only; never persisted\n        self.cache = None\n        self.piece_length = None\n        self.piece_count = None\n        self.refresh()\n\n    def refresh(self):\n        if time.monotonic() > self.deadline:\n            raise SmartSeekUnavailable(\"SMART_SEEK_TIME_BUDGET\")\n        c = self._cache_fetch()\n        if not isinstance(c, dict) or str(c.get(\"Hash\", \"\")).lower() != self.hash:\n            raise SmartSeekUnavailable(\"SMART_SEEK_CACHE_IDENTITY\")\n        p, count = c.get(\"PiecesLength\"), c.get(\"PiecesCount\")\n        if (type(p) is not int or not 0 < p <= 64 * 1024 * 1024 or\n                type(count) is not int or count != (self.torrent_size + p - 1) // p or\n                not isinstance(c.get(\"Pieces\"), dict)):\n            raise SmartSeekUnavailable(\"SMART_SEEK_PIECE_MAPPING_UNVERIFIED\")\n        if self.piece_length is not None and (p, count) != (self.piece_length, self.piece_count):\n            raise SmartSeekUnavailable(\"SMART_SEEK_PIECE_MAPPING_CHANGED\")\n        self.piece_length, self.piece_count, self.cache = p, count, c\n\n    def warm(self, lo, hi):\n        if not 0 <= lo <= hi < self.size:\n            raise SmartSeekUnavailable(\"SMART_SEEK_RANGE_INVALID\")\n        p = self.piece_length\n        # File-relative HTTP range stays exact. Only cache readiness uses\n        # the conservative global offset envelope and possible server read-ahead.\n        first = lo // p\n        last = min(self.torrent_size - 1, self.max_offset + hi + max(0, self.stream_buffer - 1)) // p\n        pieces = self.cache[\"Pieces\"]\n        if last - first + 1 > len(pieces):\n            return False\n        for i in range(first, last + 1):\n            piece = pieces.get(str(i))\n            if piece is None:\n                return False\n            if not isinstance(piece, dict) or type(piece.get(\"Id\")) is not int or piece[\"Id\"] != i:\n                raise SmartSeekUnavailable(\"SMART_SEEK_CACHE_PIECE_INVALID\")\n            if piece.get(\"Completed\") is not True:\n                return False\n        return True\n\n    def get(self, at, count):\n        if type(at) is not int or type(count) is not int or at < 0 or count < 0 or at + count > self.size:\n            raise SmartSeekUnavailable(\"SMART_SEEK_RANGE_INVALID\")\n        out = bytearray()\n        while count:\n            if time.monotonic() > self.deadline:\n                raise SmartSeekUnavailable(\"SMART_SEEK_TIME_BUDGET\")\n            lo = (at // WINDOW) * WINDOW\n            hi = min(lo + WINDOW, self.size) - 1\n            raw = self.windows.get(lo)\n            if self.direct_ranges and lo in self.failed_windows:\n                raise SmartSeekUnavailable(self.failed_windows[lo])\n            if raw is None:\n                length = hi - lo + 1\n                if self.bytes + length > MAX_PAYLOAD or self.requests >= 300:\n                    raise SmartSeekUnavailable(\"SMART_SEEK_READ_BUDGET\")\n                # Keep identity/layout validation in both modes. Only explicit\n                # manual Embedded intent may demand a cold selected-file range.\n                self.refresh()\n                if not self.direct_ranges and not self.warm(lo, hi):\n                    raise SmartSeekUnavailable(\"SMART_SEEK_WAIT_CACHE\")\n                self.requests += 1\n                # Charge attempted bytes even if the server times out.\n                self.bytes += length\n                try:\n                    raw = self._range_fetch(lo, hi)\n                    if not isinstance(raw, bytes) or len(raw) != length:\n                        raise SmartSeekUnavailable(\"SMART_SEEK_RANGE_SHORT\")\n                except SmartSeekUnavailable as exc:\n                    if self.direct_ranges and is_range_transient(exc.code):\n                        self.failed_windows[lo] = exc.code\n                    raise\n                # Warm-only callers still reject observed eviction. Direct\n                # callers admit only the exact, complete HTTP range after\n                # revalidating identity; cache residency is not a prerequisite.\n                self.refresh()\n                if not self.direct_ranges and not self.warm(lo, hi):\n                    raise SmartSeekUnavailable(\"SMART_SEEK_WAIT_CACHE\")\n                self.windows[lo] = raw\n            n = min(count, hi - at + 1)\n            out.extend(raw[at - lo:at - lo + n])\n            at += n\n            count -= n\n        return bytes(out)\n\n    def header(self, at):\n        raw = self.get(at, min(12, self.size - at))\n        eid, a = vint(raw, 0, size=False)\n        if a >= len(raw) or not raw[a]:\n            raise SmartSeekUnavailable(\"SMART_SEEK_SIZE_INVALID\")\n        width = 9 - raw[a].bit_length()\n        if width > 8 or a + width > len(raw):\n            raise SmartSeekUnavailable(\"SMART_SEEK_SIZE_INVALID\")\n        n = int.from_bytes(raw[a:a + width], \"big\") & ((1 << (7 * width)) - 1)\n        return eid, at + a + width, None if n == (1 << (7 * width)) - 1 else n\n\n    def payload(self, at, n, cap=262144):\n        if n is None or not 0 <= n <= cap:\n            raise SmartSeekUnavailable(\"SMART_SEEK_PAYLOAD_UNSUPPORTED\")\n        return self.get(at, n)\n\n\n@dataclass(frozen=True)\nclass EmbeddedIndex:\n    source_fingerprint: str\n    file_size: int\n    track: int\n    scale: int\n    segment: int\n    segment_end: int\n    sha256: str\n    points: tuple[tuple[int, int, int], ...]\n\n\n@dataclass(frozen=True)\nclass EmbeddedCapture:\n    index: EmbeddedIndex\n    # Each tuple is (zero-based Cues ordinal, start_ms, end_ms, EN text).\n    cues: tuple[tuple[int, int, int, str], ...]\n    state: str\n    new_cues: int\n    range_reason: str | None = None  # per-step diagnostic; not a checkpoint field\n\n\ndef _end(q, n, limit):\n    if n is None or n < 0 or q + n > limit:\n        raise SmartSeekUnavailable(\"SMART_SEEK_ELEMENT_SIZE_UNSUPPORTED\")\n    return q + n\n\n\ndef _track(raw):\n    choices = []\n    seen = set()\n    for eid, value, _ in children(raw):\n        if eid != 0xAE:\n            continue\n        f = fields(value)\n        n = number(f.get(0xD7, b\"\\0\"))\n        if not n or n in seen:\n            raise SmartSeekUnavailable(\"SMART_SEEK_TRACK_NUMBER_INVALID\")\n        seen.add(n)\n        if number(f.get(0x83, b\"\\0\")) != 17 or f.get(0x86) != b\"S_TEXT/UTF8\":\n            continue\n        lang = f.get(0x22B59D, f.get(0x22B59C, b\"eng\")).decode(\"utf-8\", \"strict\").lower()\n        if lang.split(\"-\", 1)[0] not in (\"en\", \"eng\"):\n            continue\n        if (number(f.get(0x55AA, b\"\\0\")) != 0 or number(f.get(0xB9, b\"\\1\")) != 1\n                or 0x6D80 in f or 0x23314F in f or number(f.get(0x56AA, b\"\\0\")) != 0):\n            continue\n        # Older muxers often omit FlagHearingImpaired but name the track SDH.\n        name = f.get(0x536E, b\"\").decode(\"utf-8\", \"replace\")\n        sdh = (number(f.get(0x55AB, b\"\\0\")) == 1 or\n               re.search(r\"\\b(?:sdh|cc|hearing[\\s-]+impaired|closed[\\s-]+captions?)\\b\",\n                         name, re.IGNORECASE) is not None)\n        rank = (sdh, number(f.get(0x88, b\"\\1\")) != 1)\n        choices.append((rank, n))\n    if not choices:\n        raise SmartSeekUnavailable(\"SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND\")\n    choices.sort()\n    if len(choices) > 1 and choices[0][0] == choices[1][0]:\n        raise SmartSeekUnavailable(\"SMART_SEEK_EN_TRACK_AMBIGUOUS\")\n    return choices[0][1]\n\n\ndef read_index(reader):\n    eid, q, n = reader.header(0)\n    if eid != 0x1A45DFA3:\n        raise SmartSeekUnavailable(\"SMART_SEEK_NOT_MATROSKA\")\n    eid, segment, n = reader.header(_end(q, n, reader.size))\n    if eid != 0x18538067:\n        raise SmartSeekUnavailable(\"SMART_SEEK_SEGMENT_INVALID\")\n    end = reader.size if n is None else _end(segment, n, reader.size)\n    pos = segment\n    seeks = {}\n    bodies = {}\n    wanted = (0x1549A966, 0x1654AE6B, 0x1C53BB6B)\n    # Only metadata element headers before first Cluster, no linear scan of AV.\n    for _ in range(128):\n        if pos >= end:\n            break\n        eid, q, n = reader.header(pos)\n        if eid == 0x1F43B675:\n            break\n        nxt = _end(q, n, end)\n        if eid == 0x114D9B74:\n            for ident, entry, _ in children(reader.payload(q, n)):\n                if ident != 0x4DBB:\n                    continue\n                f = fields(entry)\n                ident = number(f.get(0x53AB, b\"\\0\"))\n                if ident in wanted and 0x53AC in f:\n                    at = segment + number(f[0x53AC])\n                    if not segment <= at < end or (ident in seeks and seeks[ident] != at):\n                        raise SmartSeekUnavailable(\"SMART_SEEK_SEEKHEAD_INVALID\")\n                    seeks[ident] = at\n        elif eid in wanted:\n            bodies[eid] = reader.payload(q, n, MAX_INDEX if eid == wanted[2] else 262144)\n        if all(x in bodies or x in seeks for x in wanted):\n            break\n        pos = nxt\n    for ident in wanted:\n        if ident in bodies:\n            continue\n        if ident not in seeks:\n            raise SmartSeekUnavailable(\"SMART_SEEK_INDEX_METADATA_MISSING\")\n        got, q, n = reader.header(seeks[ident])\n        if got != ident:\n            raise SmartSeekUnavailable(\"SMART_SEEK_SEEKHEAD_MISMATCH\")\n        _end(q, n, end)\n        bodies[ident] = reader.payload(q, n, MAX_INDEX if ident == wanted[2] else 262144)\n    scale = number(fields(bodies[wanted[0]]).get(0x2AD7B1, b\"\\x0f\\x42\\x40\"))\n    if not 0 < scale <= 1000000000:\n        raise SmartSeekUnavailable(\"SMART_SEEK_TIMESTAMP_SCALE_INVALID\")\n    track = _track(bodies[wanted[1]])\n    raw = bodies[wanted[2]]\n    points = []\n    for ident, point, _ in children(raw):\n        if ident != 0xBB:\n            continue\n        f = fields(point)\n        if 0xB3 not in f:\n            raise SmartSeekUnavailable(\"SMART_SEEK_CUE_TIME_MISSING\")\n        ct = number(f[0xB3])\n        for sub, body, _ in children(point):\n            if sub != 0xB7:\n                continue\n            v = fields(body)\n            if number(v.get(0xF7, b\"\\0\")) != track:\n                continue\n            if 0xF1 not in v or 0xF0 not in v:\n                raise SmartSeekUnavailable(\"SMART_SEEK_CUE_POSITION_MISSING\")\n            co, rel = number(v[0xF1]), number(v[0xF0])\n            if not segment <= segment + co < end or segment + co + rel >= end:\n                raise SmartSeekUnavailable(\"SMART_SEEK_CUE_POSITION_INVALID\")\n            points.append((ct, co, rel))\n            if len(points) > MAX_POINTS:\n                raise SmartSeekUnavailable(\"SMART_SEEK_INDEX_TOO_LARGE\")\n    points = tuple(sorted(set(points)))\n    if not points:\n        raise SmartSeekUnavailable(\"SMART_SEEK_NO_INDEX_POINTS\")\n    return EmbeddedIndex(reader.source_fingerprint, reader.size, track, scale, segment, end,\n                         hashlib.sha256(raw).hexdigest(), points)\n\n\ndef _cue(reader, index, point, clusters):\n    ct, co, rel = point\n    if co not in clusters:\n        eid, q, n = reader.header(index.segment + co)\n        if eid != 0x1F43B675:\n            raise SmartSeekUnavailable(\"SMART_SEEK_CLUSTER_INVALID\")\n        end = _end(q, n, index.segment_end)\n        pos = q\n        stamp = None\n        for _ in range(16):\n            if pos >= end:\n                break\n            eid, bq, bn = reader.header(pos)\n            pos = _end(bq, bn, end)\n            if eid == 0xE7:\n                stamp = number(reader.payload(bq, bn, 8))\n                break\n        if stamp is None:\n            raise SmartSeekUnavailable(\"SMART_SEEK_CLUSTER_TIME_MISSING\")\n        clusters[co] = q, end, stamp\n    q, end, stamp = clusters[co]\n    pos = q + rel\n    if not q <= pos < end:\n        raise SmartSeekUnavailable(\"SMART_SEEK_RELATIVE_INVALID\")\n    eid, bq, bn = reader.header(pos)\n    if eid != 0xA0:\n        raise SmartSeekUnavailable(\"SMART_SEEK_BLOCKGROUP_REQUIRED\")\n    end = _end(bq, bn, end)\n    block = duration = None\n    pos = bq\n    while pos < end:\n        eid, bq, bn = reader.header(pos)\n        pos = _end(bq, bn, end)\n        if eid == 0xA1:\n            if block is not None:\n                raise SmartSeekUnavailable(\"SMART_SEEK_DUPLICATE_BLOCK\")\n            block = reader.payload(bq, bn, 65536)\n        elif eid == 0x9B:\n            if duration is not None:\n                raise SmartSeekUnavailable(\"SMART_SEEK_DUPLICATE_DURATION\")\n            duration = number(reader.payload(bq, bn, 8))\n    if block is None or duration is None or duration <= 0:\n        raise SmartSeekUnavailable(\"SMART_SEEK_CUE_DURATION_UNVERIFIED\")\n    track, width = vint(block, 0, size=True)\n    if len(block) < width + 3 or track != index.track or block[width + 2] & 6:\n        raise SmartSeekUnavailable(\"SMART_SEEK_BLOCK_INVALID\")\n    relative = int.from_bytes(block[width:width + 2], \"big\", signed=True)\n    if stamp + relative != ct:\n        raise SmartSeekUnavailable(\"SMART_SEEK_CUE_TIMESTAMP_MISMATCH\")\n    start = round(ct * index.scale / 1000000)\n    stop = round((ct + duration) * index.scale / 1000000)\n    txt = block[width + 3:].decode(\"utf-8\", \"strict\").replace(\"\\r\\n\", \"\\n\")\n    if start < 0 or stop <= start or not txt.strip() or \"\\0\" in txt:\n        raise SmartSeekUnavailable(\"SMART_SEEK_CUE_INVALID\")\n    return start, stop, txt\n\n\ndef _validate_capture(saved, fingerprint, size):\n    if not isinstance(saved, EmbeddedCapture) or not isinstance(saved.index, EmbeddedIndex):\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_INVALID\")\n    idx = saved.index\n    if (idx.source_fingerprint != fingerprint or idx.file_size != size):\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_IDENTITY\")\n    if (type(idx.track) is not int or idx.track <= 0 or\n            type(idx.scale) is not int or not 0 < idx.scale <= 1000000000 or\n            type(idx.segment) is not int or type(idx.segment_end) is not int or\n            not 0 <= idx.segment < idx.segment_end <= size or\n            not isinstance(idx.sha256, str) or not re.fullmatch(r\"[0-9a-f]{64}\", idx.sha256) or\n            not isinstance(idx.points, tuple) or not 0 < len(idx.points) <= MAX_POINTS):\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_INDEX_INVALID\")\n    for point in idx.points:\n        if (not isinstance(point, tuple) or len(point) != 3 or\n                any(type(x) is not int or x < 0 for x in point) or\n                not idx.segment <= idx.segment + point[1] < idx.segment_end or\n                idx.segment + point[1] + point[2] >= idx.segment_end):\n            raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_INDEX_INVALID\")\n    if tuple(sorted(set(idx.points))) != idx.points:\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_INDEX_INVALID\")\n    found = {}\n    for ordinal, start, end, txt in saved.cues:\n        if (type(ordinal) is not int or not 0 <= ordinal < len(idx.points) or\n                ordinal in found or type(start) is not int or type(end) is not int or\n                start != round(idx.points[ordinal][0] * idx.scale / 1000000) or\n                end <= start or not isinstance(txt, str) or not txt.strip() or\n                \"\\0\" in txt or len(txt.encode(\"utf-8\")) > 65536):\n            raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_CUE_INVALID\")\n        found[ordinal] = start, end, txt\n    if tuple(found) != tuple(sorted(found)):\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_CUE_INVALID\")\n    return found\n\n\ndef _checkpoint_dir(root, fingerprint):\n    if (not isinstance(root, Path) or not root.is_absolute() or root.is_symlink()\n            or not isinstance(fingerprint, str) or not re.fullmatch(r\"[0-9a-f]{64}\", fingerprint)):\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_ROOT_INVALID\")\n    parent = root / \".embedded-en\"\n    folder = parent / fingerprint\n    if parent.is_symlink() or folder.is_symlink():\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_ROOT_INVALID\")\n    return folder\n\n\ndef load_capture(root, fingerprint, size):\n    from automatic_lean120_worker import _json_bytes\n    folder = _checkpoint_dir(root, fingerprint)\n    if not folder.exists():\n        return None\n    if not folder.is_dir():\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_ROOT_INVALID\")\n    choices = []\n    for file in folder.glob(\"capture-*.json\"):\n        m = re.fullmatch(r\"capture-([0-9]{5})\\.json\", file.name)\n        if not m:\n            raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_INVALID\")\n        choices.append((int(m[1]), file))\n    if not choices:\n        return None\n    count, path = max(choices, key=lambda item: item[0])\n    try:\n        if (path.is_symlink() or not path.is_file() or\n                not 0 < path.stat().st_size <= MAX_CHECKPOINT_BYTES or count > MAX_POINTS):\n            raise ValueError()\n        doc = json.loads(path.read_bytes())\n        if set(doc) != {\"payload\", \"sha256\"}:\n            raise ValueError()\n        payload = doc[\"payload\"]\n        if (hashlib.sha256(_json_bytes(payload)).hexdigest() != doc[\"sha256\"] or\n                set(payload) != {\"schema\", \"index\", \"cues\"} or\n                payload[\"schema\"] != \"TTV-EMBEDDED-EN-CAPTURE-V1\"):\n            raise ValueError()\n        d = dict(payload[\"index\"])\n        d[\"points\"] = tuple(tuple(x) for x in d[\"points\"])\n        idx = EmbeddedIndex(**d)\n        cues = tuple(tuple(x) for x in payload[\"cues\"])\n        if len(cues) != count:\n            raise ValueError()\n        saved = EmbeddedCapture(idx, cues, \"SMART_SEEK_RESTORED\", 0)\n        _validate_capture(saved, fingerprint, size)\n        return saved\n    except SmartSeekUnavailable:\n        raise\n    except (OSError, ValueError, TypeError, KeyError, UnicodeError, RecursionError):\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_INVALID\") from None\n\n\ndef save_capture(root, saved):\n    \"\"\"Immutable snapshots; earlier EN is never overwritten or discarded.\"\"\"\n    from automatic_lean120_worker import _json_bytes, _commit_new\n    fingerprint, size = saved.index.source_fingerprint, saved.index.file_size\n    found = _validate_capture(saved, fingerprint, size)\n    folder = _checkpoint_dir(root, fingerprint)\n    old = load_capture(root, fingerprint, size)\n    if old is not None:\n        if old.index != saved.index or any(found.get(n) != (a, b, text)\n                                          for n, a, b, text in old.cues):\n            raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_CONFLICT\")\n        if len(old.cues) == len(saved.cues):\n            return\n    payload = {\"schema\": \"TTV-EMBEDDED-EN-CAPTURE-V1\",\n               \"index\": asdict(saved.index), \"cues\": saved.cues}\n    raw = _json_bytes({\"payload\": payload,\n                      \"sha256\": hashlib.sha256(_json_bytes(payload)).hexdigest()})\n    if len(raw) > MAX_CHECKPOINT_BYTES:\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_SIZE\")\n    try:\n        folder.mkdir(parents=True, exist_ok=True, mode=0o700)\n        _commit_new(folder / (\"capture-%05d.json\" % len(saved.cues)), raw)\n    except OSError:\n        raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_COMMIT_FAILED\") from None\n\n\ndef capture(reader, *, prior=None, max_new=120):\n    if type(max_new) is not int or not 1 <= max_new <= 120:\n        raise SmartSeekUnavailable(\"SMART_SEEK_CAPTURE_LIMIT\")\n    if prior is None:\n        index = read_index(reader)\n        found = {}\n    else:\n        # The verified torrent/file identity is immutable. The private\n        # checkpoint includes the validated index, so resume need not request\n        # header/Cues ranges that playback has already evicted.\n        found = _validate_capture(prior, reader.source_fingerprint, reader.size)\n        index = prior.index\n    before = len(found)\n    reader.refresh()\n    p = reader.piece_length\n    # Only unique Reader position may set priority; otherwise chronological.\n    rs = reader.cache.get(\"Readers\")\n    rp = None\n    if reader.max_offset == 0 and isinstance(rs, list) and len(rs) == 1 and isinstance(rs[0], dict):\n        v = rs[0].get(\"Reader\")\n        if type(v) is int and 0 <= v < reader.piece_count:\n            rp = v\n    def aligned_warm(lo, hi):\n        return reader.warm(lo // WINDOW * WINDOW,\n                           min(reader.size - 1, (hi // WINDOW + 1) * WINDOW - 1))\n    ready = []\n    warm_ordinals = set()\n    for ordinal, (_, co, rel) in enumerate(index.points):\n        if ordinal in found:\n            continue\n        at = index.segment + co\n        # Bounds on the relative hint are checked before using it for ranking.\n        # The actual cluster header/BlockGroup are always validated by _cue.\n        if (at + 5 + rel < reader.size and\n                aligned_warm(at, min(reader.size - 1, at + WINDOW - 1)) and\n                aligned_warm(at + 5 + rel, min(reader.size - 1, at + 12 + rel + WINDOW - 1))):\n            warm_ordinals.add(ordinal)\n        if reader.direct_ranges or ordinal in warm_ordinals:\n            ready.append(ordinal)\n    if reader.direct_ranges:\n        # Prefer available windows, then the existing unique Reader hint\n        # (not an attested TV playhead); unknown/multi-file stays chronological.\n        ready.sort(key=lambda i: (i not in warm_ordinals,\n                    abs((index.segment + index.points[i][1]) // p - rp)\n                    if rp is not None else 0, i))\n    elif rp is not None:\n        ready.sort(key=lambda i: (abs((index.segment + index.points[i][1]) // p - rp), i))\n    clusters = {}\n    state = \"SMART_SEEK_WAIT_CACHE\"\n    range_reason = None\n    # AVD-13: a productive direct continuation should not spend its\n    # remaining step on a run of stalled cold windows. The existing\n    # durable progress retry resumes it; startup/no-progress stay unchanged.\n    yield_after_progress = reader.direct_ranges and before > 0 and max_new == 120\n    cold_timeout_streak = 0\n    for ordinal in ready:\n        if len(found) - before >= max_new:\n            break\n        failures_before = len(reader.failed_windows) if yield_after_progress else 0\n        try:\n            found[ordinal] = _cue(reader, index, index.points[ordinal], clusters)\n            cold_timeout_streak = 0\n        except SmartSeekUnavailable as exc:\n            if exc.code == \"SMART_SEEK_WAIT_CACHE\":\n                continue\n            if reader.direct_ranges and exc.code == \"INVALID_VINT\":\n                # A malformed cue-local EBML VINT cannot invalidate other\n                # verified points. Do not admit this cue or mark it complete.\n                state = \"SMART_SEEK_CUE_INVALID_VINT\"\n                if range_reason is None:\n                    range_reason = state\n                continue\n            if is_range_transient(exc.code):\n                # A local range failure is not a global stop in manual mode.\n                # Earlier/later verified ordinals keep their immutable identity.\n                # The failed window is retried only by the next normal step.\n                state = exc.code\n                if range_reason is None:\n                    range_reason = exc.code\n                if reader.direct_ranges:\n                    if (yield_after_progress and len(found) > before\n                            and ordinal not in warm_ordinals\n                            and exc.code == \"SMART_SEEK_RANGE_TIMEOUT\"\n                            and len(reader.failed_windows) > failures_before):\n                        cold_timeout_streak += 1\n                        if cold_timeout_streak >= 2:\n                            break\n                    continue\n                break\n            if exc.code in (\"SMART_SEEK_TIME_BUDGET\", \"SMART_SEEK_READ_BUDGET\",\n                            \"SMART_SEEK_METADATA_UNAVAILABLE\"):\n                state = exc.code\n                break\n            raise\n    if len(found) == len(index.points):\n        state = \"SMART_SEEK_INDEX_CAPTURED\"\n    elif len(found) > before and state == \"SMART_SEEK_WAIT_CACHE\":\n        state = \"SMART_SEEK_PARTIAL\"\n    return EmbeddedCapture(index, tuple((i, *found[i]) for i in sorted(found)),\n                           state, len(found) - before, range_reason)\n\n\n\n@dataclass(frozen=True)\nclass EmbeddedSegment:\n    number: int\n    ordinals: tuple[int, ...]\n    handoff: object\n    job: str\n\n\n@dataclass(frozen=True)\nclass EmbeddedAggregate:\n    source_fingerprint: str\n    index_sha256: str\n    track: int\n    ordinals: tuple[int, ...]\n    indexed_count: int\n    sha256: str\n    payload: bytes\n    voice_runs: tuple[tuple[int, ...], ...] = ()\n\n    @property\n    def index_complete(self):\n        # Matroska Cues coverage is NOT proof of full-film subtitle coverage.\n        return len(self.ordinals) == self.indexed_count\n\n\ndef _segment_handoff(index, found, ordinals):\n    from assumed_source_handoff import AssumedEnglishSubtitle\n    from automatic_lean120_worker import _json_bytes\n    from cue_pipeline import Cue, render\n    # A segment's identity includes exact track/index and ordinal membership,\n    # not its position in the growing aggregate or a mutable SRT filename.\n    key = hashlib.sha256(_json_bytes({\n        \"schema\": \"TTV-EMBEDDED-SEGMENT-V1\",\n        \"source\": index.source_fingerprint, \"track\": index.track,\n        \"index\": index.sha256, \"ordinals\": ordinals,\n    })).hexdigest()\n    data = render(tuple(Cue(i, *found[o])\n                        for i, o in enumerate(ordinals, 1)), \"srt\")\n    return AssumedEnglishSubtitle.from_supplied(\n        media_key=\"media.\" + key, fmt=\"srt\", source_bytes=data)\n\n\ndef _segment_record(segment):\n    return {\"schema\": \"TTV-EMBEDDED-SEGMENT-V1\",\n            \"number\": segment.number, \"ordinals\": list(segment.ordinals),\n            \"source_sha256\": segment.handoff.source_sha256,\n            \"media_key\": segment.handoff.media_key, \"job\": segment.job}\n\n\ndef _segment_from_capture(saved, found, worker, number, ordinals):\n    if (type(number) is not int or number < 1\n            or not isinstance(ordinals, tuple)\n            or not 0 < len(ordinals) <= (20 if number == 1 else 120)\n            or any(type(o) is not int or o not in found for o in ordinals)\n            or tuple(sorted(set(ordinals))) != ordinals):\n        raise SmartSeekUnavailable(\"SMART_SEEK_SEGMENT_ORDINAL_INVALID\")\n    handoff = _segment_handoff(saved.index, found, ordinals)\n    return EmbeddedSegment(number, ordinals, handoff,\n                           worker.job_fingerprint(handoff))\n\n\ndef read_segments(root, saved, worker):\n    \"\"\"Read-only replay of immutable EN membership and pinned LEAN120 job IDs.\"\"\"\n    found = _validate_capture(saved, saved.index.source_fingerprint,\n                              saved.index.file_size)\n    folder = _checkpoint_dir(root, saved.index.source_fingerprint)\n    used = set()\n    result = []\n    for n, path in enumerate(sorted(folder.glob(\"segment-*.json\")), 1):\n        try:\n            if (path.name != \"segment-%05d.json\" % n\n                    or path.is_symlink() or not path.is_file()\n                    or not 0 < path.stat().st_size <= 8192):\n                raise ValueError()\n            row = json.loads(path.read_bytes())\n            if not isinstance(row, dict) or not isinstance(row.get(\"ordinals\"), list):\n                raise ValueError()\n            seg = _segment_from_capture(saved, found, worker, n,\n                                        tuple(row[\"ordinals\"]))\n            # Refuse profile/job drift rather than creating another paid job.\n            if row != _segment_record(seg) or used.intersection(seg.ordinals):\n                raise ValueError()\n            used.update(seg.ordinals)\n            result.append(seg)\n        except (OSError, ValueError, TypeError, KeyError, RecursionError):\n            raise SmartSeekUnavailable(\"SMART_SEEK_SEGMENT_CHECKPOINT_INVALID\") from None\n    return tuple(result)\n\n\ndef prepare_segments(root, saved, worker, *, fast_start=False):\n    \"\"\"Freeze new ordinal groups BEFORE any translation; no provider here.\n\n    Caller is the existing single Owner for this media. EN snapshots must be\n    durable first. Leave small continuation tails pending until the index\n    is captured; explicit manual startup can freeze up to eight available cues.\n    \"\"\"\n    from automatic_lean120_worker import _commit_new, _json_bytes\n    durable = load_capture(root, saved.index.source_fingerprint,\n                           saved.index.file_size)\n    if durable is None or durable.index != saved.index or durable.cues != saved.cues:\n        raise SmartSeekUnavailable(\"SMART_SEEK_SEGMENT_CAPTURE_NOT_COMMITTED\")\n    found = _validate_capture(saved, saved.index.source_fingerprint,\n                              saved.index.file_size)\n    result = list(read_segments(root, saved, worker))\n    used = {o for seg in result for o in seg.ordinals}\n    pending = sorted(set(found) - used)\n    folder = _checkpoint_dir(root, saved.index.source_fingerprint)\n    while pending:\n        startup = fast_start and not result\n        limit = STARTUP_CUES if startup else 20 if not result else 120\n        # The first manual segment can use already validated partial EN.\n        # Historical segments retain their exact immutable membership.\n        if not startup and len(pending) < limit and len(found) != len(saved.index.points):\n            break\n        seg = _segment_from_capture(saved, found, worker, len(result) + 1,\n                                    tuple(pending[:limit]))\n        _commit_new(folder / (\"segment-%05d.json\" % seg.number),\n                    _json_bytes(_segment_record(seg)))\n        result.append(seg)\n        del pending[:limit]\n    return tuple(result)\n\n\ndef aggregate_segments(root, saved, worker):\n    \"\"\"Restore VI only from existing durable LEAN120 commits, no model call.\n\n    The aggregate is independent of the ordinary prefix feed. Ordinal\n    membership survives insertion before/between/after previous cues.\n    \"\"\"\n    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry\n    from cue_pipeline import Cue, parse_cues, render\n    found = _validate_capture(saved, saved.index.source_fingerprint,\n                              saved.index.file_size)\n    translated = {}\n    voice_runs = []\n    for seg in read_segments(root, saved, worker):\n        revision = R2OwnerProgressiveRegistry._committed_revision(worker, seg.handoff)\n        if revision is None:\n            continue\n        cues = parse_cues(revision.payload, \"srt\")\n        if len(cues) != revision.translated_count or len(cues) > len(seg.ordinals):\n            raise SmartSeekUnavailable(\"SMART_SEEK_SEGMENT_VI_INVALID\")\n        for ordinal, cue in zip(seg.ordinals, cues):\n            start, end, _ = found[ordinal]\n            if (cue.start_ms, cue.end_ms) != (start, end) or ordinal in translated:\n                raise SmartSeekUnavailable(\"SMART_SEEK_SEGMENT_VI_INVALID\")\n            translated[ordinal] = cue\n        # Freeze narration grouping at immutable completed segment boundaries.\n        # Never group across missing ordinals or a later inserted segment.\n        if revision.complete:\n            run = []\n            for ordinal in seg.ordinals:\n                if run and ordinal != run[-1] + 1:\n                    voice_runs.append(tuple(run))\n                    run = []\n                run.append(ordinal)\n            if run:\n                voice_runs.append(tuple(run))\n    if not translated:\n        return None\n    ordinals = tuple(sorted(translated))\n    payload = render(tuple(Cue(i, translated[o].start_ms,\n                               translated[o].end_ms, translated[o].text)\n                           for i, o in enumerate(ordinals, 1)), \"srt\")\n    parse_cues(payload, \"srt\")\n    return EmbeddedAggregate(saved.index.source_fingerprint, saved.index.sha256,\n                             saved.index.track, ordinals, len(saved.index.points),\n                             hashlib.sha256(payload).hexdigest(), payload,\n                             tuple(sorted(voice_runs)))\n\n\ndef translate_segments(root, saved, worker, *, on_aggregate=None, fast_start=False):\n    \"\"\"Run only the existing checkpointed worker on committed EN segments.\n\n    This candidate helper is not an Owner lifecycle entry point. Caller\n    owns the already-authorized request; no acquisition/provider fallback.\n    \"\"\"\n    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry\n    if on_aggregate is not None and not callable(on_aggregate):\n        raise SmartSeekUnavailable(\"SMART_SEEK_AGGREGATE_CALLBACK_INVALID\")\n    plans = prepare_segments(root, saved, worker, fast_start=fast_start)\n    for seg in plans:\n        if worker.job_fingerprint(seg.handoff) != seg.job:\n            raise SmartSeekUnavailable(\"SMART_SEEK_SEGMENT_JOB_CHANGED\")\n        prior = R2OwnerProgressiveRegistry._committed_revision(worker, seg.handoff)\n        if prior is not None and prior.complete:\n            continue\n\n        def publish(_revision):\n            if on_aggregate is not None:\n                on_aggregate(aggregate_segments(root, saved, worker))\n\n        worker.run_embedded_segment(seg.handoff, continuation=seg.number > 1,\n                                    on_revision=publish)\n    return aggregate_segments(root, saved, worker)\n\n\ndef selected_capture(config, media, selected, *, private_root=None, prior=None,\n                     direct_ranges=False):\n    \"\"\"Entry seam for Owner: caller already authenticated the selected film.\n    No global state, no title enumeration, no /ffp or FFmpeg.\n    \"\"\"\n    from matcher import Media\n    from owner_selected_file_resolver import TorrServerSelectedFile, _fingerprint\n    from owner_torrserver_readonly import OwnerLocalTorrServer\n    if (not isinstance(media, Media) or not isinstance(config, OwnerLocalTorrServer)\n            or not isinstance(selected, TorrServerSelectedFile)\n            or media.server_profile_id != config.profile_id or\n            not _HASH.fullmatch(media.torrent_hash) or\n            type(media.file_index) is not int or not 0 <= media.file_index < 4096 or\n            selected.id != media.file_index or type(selected.length) is not int or selected.length <= 0 or\n            selected.path.rsplit(\"/\", 1)[-1] != media.filename or\n            not selected.path.lower().endswith(\".mkv\")):\n        raise SmartSeekUnavailable(\"SMART_SEEK_SELECTED_MEDIA_INVALID\")\n    base = \"http://127.0.0.1:\" + str(config.localhost_port)\n    h = media.torrent_hash\n    doc = _post(base, \"/torrents\", {\"action\": \"get\", \"hash\": h}, MAX_INDEX)\n    total = selected_file_layout(doc, h, selected.id, selected.path, selected.length)\n    fingerprint = _fingerprint(config.profile_id, h, selected.id)\n    if private_root is not None:\n        if prior is not None:\n            raise SmartSeekUnavailable(\"SMART_SEEK_CHECKPOINT_SOURCE_AMBIGUOUS\")\n        prior = load_capture(private_root, fingerprint, selected.length)\n    if prior is not None and len(prior.cues) == len(prior.index.points):\n        _validate_capture(prior, fingerprint, selected.length)\n        # All indexed EN is durable; no cache endpoint or range needed.\n        return EmbeddedCapture(prior.index, prior.cues, \"SMART_SEEK_INDEX_CAPTURED\", 0)\n\n    def current_cache():\n        c = _post(base, \"/cache\", {\"action\": \"get\", \"hash\": h}, 8*1024*1024)\n        if not isinstance(c, dict) or not isinstance(c.get(\"Torrent\"), dict):\n            raise SmartSeekUnavailable(\"SMART_SEEK_METADATA_UNAVAILABLE\")\n        if selected_file_layout(c[\"Torrent\"], h, selected.id, selected.path, selected.length) != total:\n            raise SmartSeekUnavailable(\"SMART_SEEK_PIECE_MAPPING_CHANGED\")\n        return c\n\n    # Only new explicitly requested Embedded jobs take the startup path.\n    # A retained first segment (including legacy 20) is never rechunked.\n    startup = (direct_ranges and private_root is not None and\n               not (_checkpoint_dir(private_root, fingerprint) /\n                    \"segment-00001.json\").exists())\n    if startup and prior is not None and prior.cues:\n        # Release already durable EN before doing another cold read.\n        # The normal segment validator still owns membership and job IDs.\n        return prior\n\n    rd = WarmRangeReader(size=selected.length, torrent_hash=h, torrent_size=total,\n                         stream_buffer=STREAM_BUFFER, source_fingerprint=fingerprint,\n                         direct_ranges=direct_ranges,\n                         cache_fetch=current_cache,\n                         range_fetch=lambda lo, hi: _range(base, h, selected.id, selected.length, lo, hi))\n    saved = capture(rd, prior=prior, max_new=STARTUP_CUES if startup else 120)\n    if private_root is not None:\n        save_capture(private_root, saved)\n    return saved\n"}]
'@ | ConvertFrom-Json
function Fail([string]$reason) { throw ('SELECTOR_' + $reason) }
function Hash([string]$file) {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes([IO.File]::ReadAllText($file).Replace("`r`n","`n"))
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}
function BlobHash([string]$file) {
    $raw = [Text.UTF8Encoding]::new($false).GetBytes([IO.File]::ReadAllText($file).Replace("`r`n","`n"))
    $header = [Text.Encoding]::ASCII.GetBytes(('blob '+$raw.Length+[char]0))
    [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header+$raw))).ToLowerInvariant()
}
function ExactFile([string]$file) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
        ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Fail 'UNTRUSTED_SOURCE'
    }
}
function Task {
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    $taskSid = [string]$task.Principal.UserId
    if ($taskSid -notmatch '^S-\d+(?:-\d+){2,}$') {
        $taskSid = ([Security.Principal.NTAccount]::new($taskSid).Translate(
            [Security.Principal.SecurityIdentifier])).Value
    }
    if ($taskSid -cne $sid -or [string]$task.Principal.LogonType -ine 'Interactive' -or
        @($task.Actions).Count -ne 1 -or
        [string]$task.Actions[0].Arguments -notmatch '(?i)start-owner-session-agent\.ps1') {
        Fail 'TASK_IDENTITY_DRIFT'
    }
    return $task
}
function Workers {
    @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('python.exe','pythonw.exe','py.exe') -and
        [string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'
    })
}
function NoWork([int]$minimumSeconds=0,[switch]$AfterStop) {
    $claim = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\subtitle-trials\.native-v13\browser.pending'
    if (Test-Path -LiteralPath $claim) { Fail 'NATIVE_BROWSER_CLAIM_PRESENT' }
    $inbox = Join-Path $owner 'inbox'
    if (-not (Test-Path -LiteralPath $inbox -PathType Container)) { Fail 'INBOX_MISSING' }
    NoP2InFlight
    $pending = @(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json' | Sort-Object Name)
    if ($pending.Count -eq 0) { return 'IDLE' }
    if ($pending.Count -gt 2) { Fail 'PENDING_OWNER_EVENT' }
    $snapshots = @()
    foreach ($file in $pending) {
        ExactFile $file.FullName
        if ($file.Name -cnotmatch '^event-([a-f0-9]{32})\.json$' -or $file.Length -gt 768) { Fail 'PENDING_OWNER_EVENT' }
        $id=$Matches[1]
        $claimFile=Join-Path $inbox ('claim-'+$id)
        if(Test-Path -LiteralPath $claimFile){Fail 'EMBEDDED_ACTIVE_CLAIM'}
        $retry=Join-Path $inbox ('preprovider-retry-'+$id+'.json')
        if(!(Test-Path -LiteralPath $retry -PathType Leaf)){Fail 'PENDING_OWNER_EVENT'}
        ExactFile $retry
        if((Get-Item -LiteralPath $retry).Length -gt 256){Fail 'PENDING_OWNER_EVENT'}
        $eventHash=Hash $file.FullName
        $retryHash=Hash $retry
        $event=Get-Content -LiteralPath $file.FullName -Raw|ConvertFrom-Json
        $record=Get-Content -LiteralPath $retry -Raw|ConvertFrom-Json
        if($event.schema -cne 'TTV-OWNER-VIDEO-EVENT-V4' -or $event.event_id -cne $id -or
           $event.authorized_selection.source_mode -cnotin @('embedded','f3') -or
           $event.tv_session_id -cnotmatch '^[A-Za-z0-9_-]{1,128}$' -or
           $event.source_fingerprint -cnotmatch '^[a-f0-9]{64}$' -or
           $record.schema -cne 'TTV-OWNER-EMBEDDED-RESUME-V1' -or
           (@($record.PSObject.Properties.Name|Sort-Object) -join ',') -cne 'attempts,not_before_epoch,schema' -or
           $record.attempts -isnot [ValueType] -or [long]$record.attempts -lt 1 -or [long]$record.attempts -gt 3 -or
           $record.not_before_epoch -isnot [ValueType]){Fail 'PENDING_OWNER_EVENT'}
        $snapshots += [pscustomobject]@{id=$id;file=$file.FullName;retry=$retry;claim=$claimFile;eventHash=$eventHash;retryHash=$retryHash;notBefore=[long]$record.not_before_epoch}
    }
    # Check the same complete set of pending events, claims and retry bytes
    # immediately before granting a common maintenance window.
    if(((@(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json'|Sort-Object Name|ForEach-Object{$_.Name})) -join ',') -cne (($pending|ForEach-Object{$_.Name}) -join ',')){Fail 'EMBEDDED_WINDOW_CHANGED'}
    foreach($v in $snapshots){
        if((Test-Path -LiteralPath $v.claim) -or (Hash $v.file) -cne $v.eventHash -or (Hash $v.retry) -cne $v.retryHash){Fail 'EMBEDDED_ACTIVE_CLAIM'}
    }
    NoP2InFlight
    if(Test-Path -LiteralPath $claim){Fail 'NATIVE_BROWSER_CLAIM_PRESENT'}
    if(!$AfterStop){
        $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        foreach($v in $snapshots){
            $remaining=$v.notBefore-$now
            if($remaining -lt $minimumSeconds -or $remaining -gt 30){Fail 'EMBEDDED_RETRY_WINDOW'}
        }
    }
    return (($snapshots|ForEach-Object{'EMBEDDED:'+ $_.id + ':' + $_.eventHash + ':' + $_.retryHash}) -join '|')
}
function WaitMaintenanceWindow {
    # Read-only admission wait, once within this install; never retry an install.
    $deadline=[DateTimeOffset]::UtcNow.AddSeconds(120)
    do {
        try { return (NoWork 20) }
        catch {
            if($_.Exception.Message -cnotin @('SELECTOR_EMBEDDED_RETRY_WINDOW','SELECTOR_EMBEDDED_ACTIVE_CLAIM','SELECTOR_P2_ACTIVE_OR_UNCERTAIN','SELECTOR_EMBEDDED_WINDOW_CHANGED')){throw}
            if([DateTimeOffset]::UtcNow -ge $deadline){throw}
            Start-Sleep -Milliseconds 500
        }
    } while ($true)
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        # Active lock spans provider admission, all futures and final drain.
        # Retained inflight/results are durable per-job unknown-effect evidence,
        # not live locks. Leave them untouched; worker still refuses replay.
        if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter 'active.lock').Count -gt 0) {
            Fail 'P2_ACTIVE_OR_UNCERTAIN'
        }
    }
}
function WaitOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 1
        if ([string](Task).State -cne 'Running') { continue }
        $healthPath = Join-Path $owner 'agent-health.json'
        if (-not (Test-Path -LiteralPath $healthPath -PathType Leaf)) { continue }
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw | ConvertFrom-Json
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            if ($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or
                $health.state -cne 'READY' -or [long]$health.pid -le 0 -or
                [long]$health.pid -eq $oldPid -or
                [long]$health.observed_utc_epoch -lt ($since - 2) -or
                $now - [long]$health.observed_utc_epoch -gt 30 -or
                [long]$health.observed_utc_epoch -gt $now) { continue }
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$health.pid)
            if ($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $identity = Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            if ($identity.ReturnValue -eq 0 -and $identity.Sid -ceq $sid) { return $true }
        } catch { continue }
    }
    return $false
}
function Quiesce {
    $window=WaitMaintenanceWindow
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    try {
        if((NoWork 12) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
    } catch {
        Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
        throw
    }
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) {
            if((NoWork -AfterStop) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
            return
        }
        Start-Sleep -Seconds 1
    }
    # Windows may stop the scheduled-task wrapper yet leave its child Python
    # Owner process alive. The old six-file installer already handled this.
    # Stop only an exact, identity-verified Owner process, never arbitrary py.
    $left = @(Workers)
    if ($left.Count -gt 3) { Fail 'RESIDUAL_WORKER_COUNT_UNVERIFIED' }
    $allowed = @((Join-Path $entryRoot 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $entryRoot 'owner_session_bridge.py'))
    foreach ($worker in $left) {
        $matching = @($allowed | Where-Object {
            [string]$worker.CommandLine -and
            $worker.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
        if ($matching.Count -ne 1 -or $null -eq $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_IDENTITY_UNVERIFIED'
        }
    }
    foreach ($worker in $left) {
        NoP2InFlight
        if ([string](Task).State -ne 'Disabled') { Fail 'TASK_REENABLED_DURING_STOP' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
        if ($live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_CHANGED'
        }
        if((NoWork 3) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) {
            if((NoWork -AfterStop) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
            return
        }
        Start-Sleep -Seconds 1
    }
    Fail 'OWNER_WORKER_STILL_RUNNING'
}

function Destination($row){Join-Path $installed ([string]$row.path)}
function CurrentBlob([string]$file){
    if(!(Test-Path -LiteralPath $file)){return 'ABSENT'}
    ExactFile $file
    return BlobHash $file
}
function ReadReadyPid {
    $health=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$health.observed_utc_epoch
    if($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or $health.state -cne 'READY' -or $age -lt 0 -or $age -gt 30 -or [long]$health.pid -le 0){Fail 'OWNER_HEALTH_NOT_READY'}
    $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$health.pid)
    if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){Fail 'OWNER_PID_NOT_READY'}
    return [long]$health.pid
}
function RestoreOriginal {
    if(@(Workers).Count -ne 0){Quiesce}
    $null=NoWork -AfterStop
    foreach($row in $recipe){
        $dest=Destination $row;$before=$original[$row.path];$actual=CurrentBlob $dest
        if($actual -ceq $before){continue}
        if($actual -cne $row.sha){Fail 'ROLLBACK_TARGET_DRIFT'}
        if($before -ceq 'ABSENT'){Remove-Item -LiteralPath $dest -Force;continue}
        $saved=Join-Path $backup $row.path
        if((CurrentBlob $saved) -cne $before){Fail 'ROLLBACK_BACKUP_DRIFT'}
        $temp=$dest+'.g1-rca-restore-'+[Guid]::NewGuid().ToString('N')
        [IO.File]::Copy($saved,$temp,$false)
        [IO.File]::Replace($temp,$dest,(Join-Path $backup ($row.path+'.failed')))
        if((CurrentBlob $dest) -cne $before){Fail 'ROLLBACK_HASH_DRIFT'}
    }
    if(!(WaitOwner $oldPid)){Fail 'ROLLBACK_OWNER_NOT_READY'}
}
$original=[ordered]@{}
try{
    $task=Task
    if([string]$task.State -notin @('Running','Ready')){Fail 'TASK_NOT_RUNNABLE'}
    $oldPid=ReadReadyPid
    $phase='BASELINE'
    foreach($row in $recipe){
        $dest=Destination $row;$actual=CurrentBlob $dest
        $expected=if($null -eq $row.old){'ABSENT'}else{[string]$row.old}
        if($actual -cne $expected -and $actual -cne $row.sha){Fail 'INSTALLED_BASELINE_DRIFT'}
        $original[$row.path]=$actual
        if($actual -ceq $row.sha){$count++}
    }
    if($count -eq $recipe.Count){
        $code='ALREADY_INSTALLED';$newPid=$oldPid
    }
    elseif($count -ne 0){Fail 'PARTIAL_INSTALL_NEEDS_RECONCILIATION'}
    else{
        # Stage and back up source before waiting for the short retry window.
        $phase='STAGE'
        $stage=Join-Path $env:TEMP ('ttv-avd13-install-'+$request.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        foreach($row in $recipe){
            $file=Join-Path $stage $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::WriteAllText($file,[string]$row.source,[Text.UTF8Encoding]::new($false))
            if((CurrentBlob $file) -cne $row.sha){Fail 'SOURCE_HASH_DRIFT'}
        }
        $phase='BACKUP'
        $backup=Join-Path $owner ('backups\owner-avd13-'+$request.nonce)
        [IO.Directory]::CreateDirectory($backup)|Out-Null
        foreach($row in $recipe){
            if($original[$row.path] -eq 'ABSENT'){continue}
            $file=Join-Path $backup $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::Copy((Destination $row),$file,$false)
            if((CurrentBlob $file) -cne $original[$row.path]){Fail 'BACKUP_HASH_MISMATCH'}
        }
        [IO.File]::WriteAllText((Join-Path $backup 'recovery.json'),(@{source_commit=$sourceCommit;original=$original;target=@($recipe|ForEach-Object{@{path=$_.path;sha=$_.sha}})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $phase='STOP';Quiesce; $null=NoWork -AfterStop
        $phase='APPLY'
        foreach($row in $recipe){
            $dest=Destination $row
            if((CurrentBlob $dest) -cne $original[$row.path]){Fail 'BASELINE_CHANGED'}
            $tmp=$dest+'.g1-rca-'+[Guid]::NewGuid().ToString('N')
            [IO.File]::Copy((Join-Path $stage $row.path),$tmp,$false)
            if((CurrentBlob $tmp) -cne $row.sha){Fail 'STAGE_HASH_DRIFT'}
            $touched=$true
            if($original[$row.path] -ceq 'ABSENT'){[IO.File]::Move($tmp,$dest)}
            else{[IO.File]::Replace($tmp,$dest,(Join-Path $backup ($row.path+'.displaced')))}
            if((CurrentBlob $dest) -cne $row.sha){Fail 'INSTALLED_HASH_DRIFT'}
        }
        $phase='START'
        if(!(WaitOwner $oldPid)){Fail 'NEW_OWNER_NOT_READY'}
        $newPid=ReadReadyPid
        foreach($row in $recipe){if((CurrentBlob (Destination $row)) -cne $row.sha){Fail 'POSTSTART_HASH_DRIFT'}}
        $count=$recipe.Count;$code='INSTALLED_OWNER_READY'
    }
}catch{
    $reason=[string]$_.Exception.Message
    if($stopped){
        try{
            if($touched){RestoreOriginal}
            elseif(@(Workers).Count -eq 0){if(!(WaitOwner $oldPid)){Fail 'OLD_OWNER_NOT_READY'}}
            else{
                # No source was replaced. Restore scheduling without starting
                # a duplicate while an exact Owner worker may still be alive.
                Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
                Fail 'OWNER_STOP_UNCERTAIN'
            }
            $code='ROLLED_BACK_OWNER_READY';$count=0
        }catch{$code='ROLLBACK_UNCERTAIN';$count=0}
    }else{
        $code=if($reason -cmatch '^SELECTOR_[A-Z0-9_]{1,80}$'){$reason}else{'PRESTOP_'+$phase}
        $count=0
    }
}finally{
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
}
$target=Join-Path $spool ('Receipts\g1-rca-install-'+$request.nonce+'.json')
$record=@{schema='TTV-G1-RCA-OWNER-INSTALL-V1';nonce=$request.nonce;source=$sourceCommit;result=$code;phase=$phase;count=$count;old_pid=$oldPid;new_pid=$newPid;profile_sha256=''}
[IO.File]::WriteAllText($target,($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G1_RCA_OWNER_INSTALL='+$code)
