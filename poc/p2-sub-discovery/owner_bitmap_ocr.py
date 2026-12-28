"""Bounded PGS -> timed text acquisition prototype (no provider/TV effects).

Use FFmpeg's PGS decoder, not video frames. SUP timestamps are 90 kHz.
The prefix contains only closed displays; it is never a full-film claim.
"""
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import tempfile

MAX_SUP = 32 * 1024 * 1024
MAX_CUES = 8
MAX_WIDTH = 4096
MAX_HEIGHT = 2160


class BitmapOCRUnavailable(ValueError):
    pass


def fail(code):
    raise BitmapOCRUnavailable("BITMAP_OCR_" + code)


@dataclass(frozen=True)
class BitmapCue:
    start_ms: int
    end_ms: int
    text: str


def closed_prefix(raw, *, max_cues=MAX_CUES):
    """Return SUP through a complete END and closed (start, stop) 90k ticks.

    Never invent an end time for the last open display. Epoch/palette/object
    assembly is handled by the FFmpeg decoder, not by individual OCR calls.
    """
    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_SUP:
        fail("SUP_SIZE")
    if type(max_cues) is not int or not 1 <= max_cues <= 64:
        fail("CUE_LIMIT")
    pos = 0
    pcs = None
    active = None
    last = -1
    spans = []
    safe = 0
    while pos < len(raw):
        if pos + 13 > len(raw) or raw[pos:pos+2] != b"PG":
            fail("SUP_HEADER")
        pts = int.from_bytes(raw[pos+2:pos+6], "big")
        kind = raw[pos+10]
        size = int.from_bytes(raw[pos+11:pos+13], "big")
        end = pos + 13 + size
        if end > len(raw):
            fail("SUP_TRUNCATED")
        body = raw[pos+13:end]
        if kind == 0x16:
            if pcs is not None or len(body) < 11:
                fail("PCS_INVALID")
            w = int.from_bytes(body[:2], "big")
            h = int.from_bytes(body[2:4], "big")
            if not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT:
                fail("CANVAS_LIMIT")
            if pts < last:
                fail("PTS_ORDER")
            pcs = pts, bool(body[10])
        elif kind == 0x80:
            if pcs is None or body:
                fail("DISPLAY_END_INVALID")
            stamp, visible = pcs
            if active is not None and stamp > active:
                spans.append((active, stamp))
                if len(spans) == max_cues:
                    return raw[:end], tuple(spans)
            active = stamp if visible else None
            last = stamp
            pcs = None
            safe = end
        elif kind not in (0x14, 0x15, 0x17):
            fail("SEGMENT_UNSUPPORTED")
        pos = end
    if not spans:
        fail("NO_CLOSED_CUES")
    return raw[:safe], tuple(spans)


_FRAME = re.compile(r"\bn:\s*(\d+)\s+pts:\s*(-?\d+)\s+pts_time:")


def read_gray_crop(raw):
    """FFmpeg PGM -> inverted, cropped PGM with white margin for OCR."""
    try:
        magic, dims, depth, pixels = raw.split(b"\n", 3)
        w, h = map(int, dims.split())
    except (ValueError, TypeError):
        fail("PGM_HEADER")
    if magic != b"P5" or depth != b"255" or not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT or len(pixels) != w*h:
        fail("PGM_SIZE")
    left, top, right, bottom = w, h, 0, 0
    for y in range(h):
        row = pixels[y*w:(y+1)*w]
        if not row.strip(b"\0"):
            continue
        left = min(left, w-len(row.lstrip(b"\0")))
        right = max(right, len(row.rstrip(b"\0")))
        top = min(top, y)
        bottom = y+1
    if bottom <= top or right <= left:
        return None
    pad = 12
    width = right-left+2*pad
    height = bottom-top+2*pad
    white = b"\xff" * width
    invert = bytes(range(255, -1, -1))
    rows = [white]*pad
    for y in range(top, bottom):
        rows.append(b"\xff"*pad + pixels[y*w+left:y*w+right].translate(invert) + b"\xff"*pad)
    rows.extend([white]*pad)
    return f"P5\n{width} {height}\n255\n".encode("ascii") + b"".join(rows)


def _run(args, *, timeout, data=None):
    try:
        result = subprocess.run(args, input=data, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired):
        fail("TOOL_UNAVAILABLE")
    if result.returncode:
        fail("TOOL_FAILED")
    return result


def tesseract_text(image, language, *, executable="tesseract"):
    if not isinstance(language, str) or not re.fullmatch(r"[a-z]{3}(?:_vert)?", language):
        fail("OCR_LANGUAGE")
    result = _run([executable, "stdin", "stdout", "-l", language, "--psm", "5" if language.endswith("_vert") else "6"], timeout=15, data=image)
    try:
        text = result.stdout.decode("utf-8", "strict").strip()
    except UnicodeError:
        fail("TEXT_ENCODING")
    if not text or "\0" in text or len(text.encode("utf-8")) > 65536:
        fail("TEXT_EMPTY_OR_INVALID")
    return text


def recognize_sup_prefix(raw, *, language, private_root, max_cues=MAX_CUES,
                         ffmpeg="ffmpeg", ocr=tesseract_text, only_starts=None):
    """Decode and OCR only a bounded, closed prefix; input stays owner-local."""
    prefix, spans = closed_prefix(raw, max_cues=max_cues)
    if not isinstance(private_root, Path) or not private_root.is_absolute() or private_root.is_symlink() or not private_root.is_dir():
        fail("PRIVATE_ROOT")
    if not callable(ocr):
        fail("OCR_CALLBACK")
    with tempfile.TemporaryDirectory(prefix=".pgs-ocr-", dir=private_root) as tmp:
        folder = Path(tmp)
        src = folder/"source.sup"
        src.write_bytes(prefix)
        # showinfo timestamps map the decoder's duplicate/clear frames to
        # the real SUP timeline. Do not treat frame number as a cue number.
        frame_limit = 4*len(spans)+8
        result = _run([ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "info",
                       "-copyts", "-i", str(src), "-filter_complex",
                       "[0:s:0]format=gray,showinfo", "-fps_mode", "passthrough",
                       "-frames:v", str(frame_limit), "-c:v", "pgm", "-threads", "1",
                       str(folder/"frame-%05d.pgm")], timeout=30)
        log = result.stderr.decode("utf-8", "replace")
        if "config in time_base: 1/1000000," not in log:
            fail("DECODER_TIME_BASE")
        frames = [(int(n), int(t)) for n, t in _FRAME.findall(log)]
        if not frames or [n for n,_ in frames] != list(range(len(frames))):
            fail("DECODER_FRAME_MAP")
        files = sorted(folder.glob("frame-*.pgm"))
        if len(files) != len(frames) or len(files) > frame_limit:
            fail("DECODER_FRAME_COUNT")
        cues = []
        for start, stop in spans:
            if only_starts is not None and start not in only_starts:
                continue
            pts = (start*1000000+45000)//90000
            # A duplicate at PTS-1 is a hold frame, not the new display.
            hits = [n for n,t in frames if t == pts]
            if not hits:
                fail("DISPLAY_FRAME_MISSING")
            frame = files[hits[-1]]
            if frame.stat().st_size > MAX_WIDTH*MAX_HEIGHT+128:
                fail("PGM_SIZE")
            image = read_gray_crop(frame.read_bytes())
            if image is None:
                fail("DISPLAY_EMPTY")
            text = ocr(image, language)
            if not isinstance(text, str) or not text.strip() or "\0" in text or len(text.encode("utf-8")) > 65536:
                fail("TEXT_EMPTY_OR_INVALID")
            a, b = (start+45)//90, (stop+45)//90
            if b <= a:
                fail("CUE_DURATION")
            cues.append(BitmapCue(a,b,text.strip()))
        return tuple(cues)


# Indexed acquisition experiment: retain raw packet ordinals separately from
# actual visible cues. In particular, clear packets never become text cues.
MAX_PACKET = 262144
MAX_INDEXED_PACKETS = 64


@dataclass(frozen=True)
class IndexedPGSTrack:
    index: object
    compression: str


@dataclass(frozen=True)
class IndexedPGSCue:
    ordinal: int
    cue: BitmapCue


def pgs_track_compression(fields):
    """Only unencoded or single, frame-scoped zlib compression in R2."""
    import owner_embedded_smart_seek as s
    if 0x6D80 not in fields:
        return "none"
    encodings = [s.fields(v) for k, v, _ in s.children(fields[0x6D80]) if k == 0x6240]
    if len(encodings) != 1:
        fail("ENCODING_UNSUPPORTED")
    e = encodings[0]
    if (s.number(e.get(0x5031, b"\0")) != 0
            or s.number(e.get(0x5032, b"\1")) != 1
            or s.number(e.get(0x5033, b"\0")) != 0
            or 0x5034 not in e or 0x5035 in e):
        fail("ENCODING_UNSUPPORTED")
    comp = s.fields(e[0x5034])
    if s.number(comp.get(0x4254, b"\0")) != 0 or comp.get(0x4255, b""):
        fail("ENCODING_UNSUPPORTED")
    return "zlib"


def read_indexed_pgs(reader):
    """Use the existing bounded Matroska index reader, no global override."""
    import owner_embedded_smart_seek as s
    selected = []

    def choose(raw, **_):
        choices = []
        dvd_bitmap_present = False
        seen = set()
        for ident, body, _ in s.children(raw):
            if ident != 0xAE:
                continue
            f = s.fields(body)
            n = s.number(f.get(0xD7, b"\0"))
            if not n or n in seen:
                fail("TRACK_IDENTITY")
            seen.add(n)
            if (s.number(f.get(0x83, b"\0")) != 17
                    or s.number(f.get(0xB9, b"\1")) != 1
                    or s.number(f.get(0x55AA, b"\0")) != 0):
                continue
            codec = f.get(0x86)
            if codec == b"S_VOBSUB":
                # DVD bitmap packets use a different decoder, palette/CodecPrivate
                # and display duration semantics. Never treat them as SUP/PGS.
                # This is codec presence evidence, not selection or language proof.
                dvd_bitmap_present = True
            elif (codec == b"S_HDMV/PGS"
                  and s._source_language(f.get(0x22B59D, f.get(0x22B59C, b"und"))) == "ja"):
                choices.append((n, f))
        # Keep the verified Japanese PGS scope and ambiguity rules intact.
        if not choices and dvd_bitmap_present:
            fail("DVD_SUBTITLE_UNSUPPORTED")
        if len(choices) != 1:
            fail("TRACK_UNVERIFIED")
        n, f = choices[0]
        selected.append(pgs_track_compression(f))
        return n, "ja"

    idx = s.read_index(reader, multilingual=True, track_selector=choose)
    return IndexedPGSTrack(idx, selected[0])


def unpack_display(body, compression):
    """Decode one full PGS display packet, bounded after zlib expansion."""
    if not isinstance(body, bytes) or not 0 < len(body) <= MAX_PACKET:
        fail("PACKET_SIZE")
    if compression == "zlib":
        import zlib
        try:
            decoder = zlib.decompressobj()
            body = decoder.decompress(body, MAX_PACKET + 1)
        except zlib.error:
            fail("ZLIB_INVALID")
        if (not decoder.eof or decoder.unconsumed_tail or decoder.unused_data
                or not 0 < len(body) <= MAX_PACKET):
            fail("ZLIB_INVALID")
    elif compression != "none":
        fail("ENCODING_UNSUPPORTED")
    pos = 0
    rows = []
    while pos < len(body):
        if pos + 3 > len(body):
            fail("PACKET_TRUNCATED")
        kind = body[pos]
        n = int.from_bytes(body[pos+1:pos+3], "big")
        end = pos+3+n
        if end > len(body) or kind not in (0x14, 0x15, 0x16, 0x17, 0x80):
            fail("PACKET_SEGMENT_INVALID")
        rows.append((kind, body[pos+3:end]))
        pos = end
    if (not rows or rows[0][0] != 0x16 or len(rows[0][1]) < 11
            or rows[-1] != (0x80, b"")
            or any(k in (0x16, 0x80) for k,_ in rows[1:-1])):
        fail("DISPLAY_PACKET_INCOMPLETE")
    pcs = rows[0][1]
    if (not 0 < int.from_bytes(pcs[:2], "big") <= MAX_WIDTH
            or not 0 < int.from_bytes(pcs[2:4], "big") <= MAX_HEIGHT):
        fail("CANVAS_LIMIT")
    return tuple(rows), pcs[7] == 0x80, bool(pcs[10])


def read_indexed_display(reader, track, ordinal, clusters):
    """Read exact indexed SimpleBlock; explicit BlockDuration is not guessed."""
    import owner_embedded_smart_seek as s
    idx = track.index
    if (type(ordinal) is not int or not 0 <= ordinal < len(idx.points)
            or idx.file_size != reader.size
            or idx.source_fingerprint != reader.source_fingerprint):
        fail("INDEX_IDENTITY")
    ct, co, rel = idx.points[ordinal]
    if co not in clusters:
        eid, q, n = reader.header(idx.segment+co)
        if eid != 0x1F43B675:
            fail("CLUSTER_INVALID")
        end = s._end(q,n,idx.segment_end)
        pos = q
        stamp = None
        for _ in range(16):
            if pos >= end:
                break
            eid,bq,bn = reader.header(pos)
            pos = s._end(bq,bn,end)
            if eid == 0xE7:
                stamp = s.number(reader.payload(bq,bn,8))
                break
        if stamp is None:
            fail("CLUSTER_TIME_MISSING")
        clusters[co] = q,end,stamp
    q,end,stamp = clusters[co]
    if not q <= q+rel < end:
        fail("RELATIVE_INVALID")
    eid,bq,bn = reader.header(q+rel)
    if eid != 0xA3:
        fail("BLOCK_TYPE_UNSUPPORTED")
    s._end(bq,bn,end)
    block = reader.payload(bq,bn,MAX_PACKET)
    number,width = s.vint(block,0,size=True)
    if len(block) < width+3 or number != idx.track or block[width+2] & 6:
        fail("BLOCK_INVALID")
    delta = int.from_bytes(block[width:width+2],"big",signed=True)
    if stamp+delta != ct:
        fail("TIMESTAMP_MISMATCH")
    # SUP's unsigned 32-bit 90k clock cannot represent a wrap safely here.
    pts = (ct*idx.scale*90 + 500000)//1000000
    if not 0 <= pts <= 0xffffffff:
        fail("PTS_LIMIT")
    rows,epoch,visible = unpack_display(block[width+3:],track.compression)
    return pts,rows,epoch,visible


def indexed_sup_prefix(reader, track, *, start_ordinal=0, max_packets=MAX_INDEXED_PACKETS,
                       max_cues=MAX_CUES):
    """Decode from an exact epoch, close only visible intervals, map to ordinals.

    This experiment does not persist an artificial whole-film cue index.
    Clear-only ordinals and still-open tail remain separate from text coverage.
    """
    import struct
    if (type(start_ordinal) is not int or not 0 <= start_ordinal < len(track.index.points)
            or type(max_packets) is not int or not 2 <= max_packets <= MAX_INDEXED_PACKETS
            or type(max_cues) is not int or not 1 <= max_cues <= MAX_CUES):
        fail("INDEXED_LIMIT")
    raw = bytearray()
    starts = {}
    active = None
    count = 0
    last = -1
    clusters = {}
    for ordinal in range(start_ordinal,min(len(track.index.points),start_ordinal+max_packets)):
        pts,rows,epoch,visible = read_indexed_display(reader,track,ordinal,clusters)
        if ordinal == start_ordinal and not epoch:
            fail("EPOCH_REQUIRED")
        if pts <= last:
            fail("INDEXED_PTS_ORDER")
        last = pts
        for kind,body in rows:
            raw.extend(b"PG"+struct.pack(">IIBH",pts,pts,kind,len(body))+body)
            if len(raw)>MAX_SUP:
                fail("SUP_SIZE")
        if active is not None:
            count += 1
        active = pts if visible else None
        if visible:
            starts[pts] = ordinal
        if count == max_cues:
            break
    prefix,spans = closed_prefix(bytes(raw),max_cues=max_cues)
    return prefix, tuple(starts[a] for a,_ in spans), spans


def recognize_indexed_prefix(reader, track, *, private_root, start_ordinal=0,
                             max_packets=MAX_INDEXED_PACKETS, max_cues=MAX_CUES,
                             ffmpeg="ffmpeg", ocr=tesseract_text):
    raw, ordinals, spans = indexed_sup_prefix(reader,track,start_ordinal=start_ordinal,
                    max_packets=max_packets,max_cues=max_cues)
    cues = recognize_sup_prefix(raw,language="jpn",private_root=private_root,
                                max_cues=max_cues,ffmpeg=ffmpeg,ocr=ocr)
    if len(cues) != len(ordinals):
        fail("INDEXED_CUE_COUNT")
    for cue,(a,b) in zip(cues,spans):
        if (cue.start_ms,cue.end_ms) != ((a+45)//90,(b+45)//90):
            fail("INDEXED_CUE_TIMING")
    return tuple(IndexedPGSCue(o,cue) for o,cue in zip(ordinals,cues))


def _local_ocr():
    """Reuse the verified per-user portable runtime, without global PATH."""
    import hashlib
    import json
    import os
    home = os.environ.get("LOCALAPPDATA")
    if not home:
        fail("RUNTIME_UNAVAILABLE")
    folder = Path(home)/"TorrentTVVietsub"/"OCR"/"tesseract-5.5.3-lab"
    exe = folder/"tesseract.exe"
    model = folder/"tessdata"/"jpn.traineddata"
    record = folder/"ttv-lab-receipt.json"
    try:
        info = json.loads(record.read_bytes())
        if (info["installer_sha256"] != "bee9e3434bd94fd65387d9be28cd467a41f61b1275383b55b0f59a1331270ae4"
                or info["model_blob"] != "c4178f89991bde90b7fdc647e3e1901868423bd0"
                or hashlib.sha256(exe.read_bytes()).hexdigest() != info["exe_sha256"]):
            fail("RUNTIME_DRIFT")
        raw = model.read_bytes()
        if len(raw) != 2471260 or hashlib.sha1(("blob %d\0"%len(raw)).encode()+raw).hexdigest() != info["model_blob"]:
            fail("RUNTIME_DRIFT")
    except (OSError,ValueError,KeyError,TypeError):
        fail("RUNTIME_UNAVAILABLE")

    def recognize(image, language):
        result = _run([str(exe),"stdin","stdout","--tessdata-dir",str(model.parent),
                       "-l",language,"--psm","6"],timeout=15,data=image)
        try:
            text = result.stdout.decode("utf-8","strict").strip()
        except UnicodeError:
            fail("TEXT_ENCODING")
        if not text or "\0" in text or len(text.encode("utf-8"))>65536:
            fail("TEXT_EMPTY_OR_INVALID")
        return text
    return recognize


def capture_indexed_pgs(reader, private_root, *, prior=None, ocr=None):
    """One chronological bounded step in the existing Embedded checkpoint."""
    import struct
    from dataclasses import replace
    import owner_embedded_smart_seek as s
    try:
        if prior is None:
            track = read_indexed_pgs(reader)
            original = track.index
            index = replace(original, source_fingerprint=s._pgs_fingerprint(original.source_fingerprint),
                            bitmap_compression=track.compression)
            found = {}
            cleared = set()
            reader.source_fingerprint = index.source_fingerprint
        else:
            index = prior.index
            found = s._validate_capture(prior, reader.source_fingerprint, reader.size)
            cleared = set(prior.cleared)
        track = IndexedPGSTrack(index,index.bitmap_compression)
        before = len(found)
        cursor = len(found)+len(cleared)
        if cursor == len(index.points):
            return replace(prior,state="SMART_SEEK_INDEX_CAPTURED",new_cues=0,range_reason=None)
        if ocr is None:
            ocr = _local_ocr()
        clusters = {}
        packets = {}
        def get(o):
            if o not in packets:
                packets[o] = read_indexed_display(reader,track,o,clusters)
            return packets[o]
        start = cursor
        while not get(start)[2]:
            if start == 0 or cursor-start >= 32:
                fail("EPOCH_CONTEXT_UNAVAILABLE")
            start -= 1
        raw = bytearray()
        active = None
        closed = {}
        new_clear = set()
        last = -1
        for o in range(start,min(len(index.points),start+MAX_INDEXED_PACKETS)):
            pts,rows,epoch,visible = get(o)
            if pts <= last:
                fail("INDEXED_PTS_ORDER")
            last = pts
            for kind,body in rows:
                raw.extend(b"PG"+struct.pack(">IIBH",pts,pts,kind,len(body))+body)
                if len(raw)>MAX_SUP:
                    fail("SUP_SIZE")
            if active is not None:
                a,stamp = active
                if a >= cursor:
                    closed[a] = stamp,pts
                elif a in found and found[a][:2] != ((stamp+45)//90,(pts+45)//90):
                    fail("RESUME_TIMING_CHANGED")
                elif a in cleared:
                    fail("RESUME_CLASSIFICATION_CHANGED")
            active = (o,pts) if visible else None
            if not visible:
                if o in found:
                    fail("RESUME_CLASSIFICATION_CHANGED")
                if o >= cursor:
                    new_clear.add(o)
            if len(closed) >= MAX_CUES:
                break
        classified = set(closed).union(new_clear)
        end = cursor
        while end in classified:
            end += 1
        if end == cursor:
            fail("NO_CLOSED_PROGRESS")
        closed = {o:span for o,span in closed.items() if o<end}
        new_clear = {o for o in new_clear if o<end}
        if closed:
            cues = recognize_sup_prefix(bytes(raw),language="jpn",private_root=private_root,
                     max_cues=MAX_INDEXED_PACKETS,ocr=ocr,
                     only_starts={a for a,b in closed.values()})
            by_start = {c.start_ms:c for c in cues}
            if len(by_start)!=len(closed):
                fail("INDEXED_CUE_COUNT")
            for o,(a,b) in closed.items():
                cue = by_start.get((a+45)//90)
                if cue is None or cue.end_ms!=(b+45)//90:
                    fail("INDEXED_CUE_TIMING")
                found[o] = (cue.start_ms,cue.end_ms,cue.text)
        cleared.update(new_clear)
        state = "SMART_SEEK_INDEX_CAPTURED" if end==len(index.points) else "SMART_SEEK_PARTIAL"
        saved = s.EmbeddedCapture(index,tuple((o,*found[o]) for o in sorted(found)),
                    state,len(found)-before,cleared=tuple(sorted(cleared)))
        s._validate_capture(saved,index.source_fingerprint,index.file_size)
        return saved
    except BitmapOCRUnavailable as exc:
        raise s.SmartSeekUnavailable("SMART_SEEK_"+str(exc)) from None
