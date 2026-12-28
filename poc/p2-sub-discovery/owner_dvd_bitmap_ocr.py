"""Manual Embedded DVD/VobSub capture. Bounded subtitle-plane decoding only."""
from dataclasses import replace
from pathlib import Path
import hashlib
import json
import os
import re
import tempfile
from owner_bitmap_ocr import (_run, fail, read_gray_crop, BitmapOCRUnavailable,
                              MAX_WIDTH, MAX_HEIGHT, _FRAME)

MAX_PACKET = 65535
MAX_PRIVATE = 16384
DVD_COMPRESSED_MAX = 262144
MAX_CUES = 8
MAX_DURATION_MS = 60000
ENG_BLOB = "bbef4675053b5b468cdb477053e28b1c698ba08e"
ENG_SHA = "7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2"
INSTALLER_SHA = "bee9e3434bd94fd65387d9be28cd467a41f61b1275383b55b0f59a1331270ae4"


def _sha(raw):
    return hashlib.sha256(raw).hexdigest()


def _fields(raw):
    import owner_embedded_smart_seek as s
    out = {}
    for tag, value, _ in s.children(raw):
        if tag in out:
            fail("DVD_DUPLICATE_FIELD")
        out[tag] = value
    return out


def private_canvas(raw):
    # Matroska S_VOBSUB carries IDX CodecPrivate. Preserve exact bytes for
    # FFmpeg, while requiring one explicit bounded canvas and palette.
    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_PRIVATE:
        fail("DVD_PRIVATE_SIZE")
    try:
        text = raw.decode("ascii", "strict")
    except UnicodeError:
        fail("DVD_PRIVATE_ENCODING")
    if "\0" in text or any(ord(c) < 32 and c not in "\r\n\t" for c in text):
        fail("DVD_PRIVATE_ENCODING")
    sizes = re.findall(r"(?im)^\s*size\s*:\s*(\d+)x(\d+)\s*$", text)
    palettes = re.findall(r"(?im)^\s*palette\s*:\s*(.*?)\s*$", text)
    if len(sizes) != 1 or len(palettes) != 1:
        fail("DVD_PRIVATE_FIELDS")
    # Reject oversized decimal strings before Python int conversion.
    if any(len(x)>4 or not x.isascii() for x in sizes[0]):
        fail("DVD_PRIVATE_PALETTE_OR_CANVAS")
    w, h = map(int, sizes[0])
    palette = [x.strip() for x in palettes[0].split(",")]
    if (not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT or len(palette) != 16
            or any(not re.fullmatch(r"[0-9a-fA-F]{6}", x) for x in palette)):
        fail("DVD_PRIVATE_PALETTE_OR_CANVAS")
    # Accept only non-transforming authoring options. Never interpret
    # external index paths or timing overrides. Actual 1920x1080 metadata
    # uses these neutral directives and an OFF custom palette.
    neutral = {"org": r"0\s*,\s*0", "scale": r"100%\s*,\s*100%",
        "alpha": r"100%", "smooth": r"OFF", "fadein/out": r"0\s*,\s*0",
        "align": r"OFF at LEFT TOP", "time offset": r"[+-]?0",
        "forced subs": r"OFF", "langidx": r"0",
        "custom colors": r"OFF(?:,\s*tridx:\s*[01]{4},\s*colors:\s*[0-9a-fA-F]{6}(?:,\s*[0-9a-fA-F]{6}){3})?"}
    seen = set()
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        name, sep, value = stripped.partition(":")
        name=name.strip().lower()
        if not sep or name in seen:
            fail("DVD_PRIVATE_OPTION_UNSUPPORTED")
        seen.add(name)
        if name not in ("size","palette") and (name not in neutral or not re.fullmatch(neutral[name],value.strip(),re.I)):
            fail("DVD_PRIVATE_OPTION_UNSUPPORTED")
    return w, h


def read_indexed_dvd(reader):
    import owner_embedded_smart_seek as s
    picked = []
    def choose(raw, **_):
        choices = []
        seen = set()
        for ident, payload, _ in s.children(raw):
            if ident != 0xAE:
                continue
            f = _fields(payload)
            n = s.number(f.get(0xD7, b"\0"))
            if not n or n in seen:
                fail("DVD_TRACK_IDENTITY")
            seen.add(n)
            if (s.number(f.get(0x83, b"\0")) != 17 or f.get(0x86) != b"S_VOBSUB"
                    or s.number(f.get(0xB9, b"\1")) != 1
                    or s.number(f.get(0x55AA, b"\0")) != 0):
                continue
            # Matroska Language default is eng only when both elements
            # are absent. The explicit BCP47 element takes precedence.
            if s._source_language(f.get(0x22B59D, f.get(0x22B59C, b"eng"))) == "en":
                choices.append((n, f))
        if len(choices) != 1:
            fail("DVD_EN_TRACK_UNVERIFIED")
        n, f = choices[0]
        if 0x23314F in f:
            fail("DVD_ENCODING_UNSUPPORTED")
        from owner_bitmap_ocr import pgs_track_compression
        compression=pgs_track_compression(f)
        private = f.get(0x63A2)
        canvas = private_canvas(private)
        picked.append((private, canvas, compression))
        return n, "en"
    # Reuse exact verified file's existing index and bounded direct metadata
    # reads. No title lookup, cache mutation, library search or FFprobe URL.
    idx = s.read_index(reader, multilingual=True, track_selector=choose,
                       manual_text_index=True)
    if idx.scale != 1000000:
        fail("DVD_TIMESTAMP_SCALE")
    private, canvas, compression = picked[0]
    return idx, private, canvas, compression


def spu_timing(raw, canvas):
    """Require one visible start and one explicit stop, no guessed duration.

    DVD DCSQ dates use 1024/90000 seconds; FFmpeg rounds down to integer ms.
    Support standard palette, alpha, rectangle and field offsets. Reject
    forced displays, dynamic color changes and unknown commands for now.
    """
    if not isinstance(raw, bytes) or not 4 <= len(raw) <= MAX_PACKET:
        fail("DVD_SPU_SIZE")
    def u16(i):
        if i + 2 > len(raw):
            fail("DVD_SPU_TRUNCATED")
        return int.from_bytes(raw[i:i+2], "big")
    if u16(0) != len(raw):
        fail("DVD_SPU_SIZE")
    ctl = u16(2)
    if not 4 < ctl <= len(raw)-6:
        fail("DVD_CONTROL_OFFSET")
    pos = ctl
    seen = set()
    start = stop = None
    bbox = offsets = None
    palette = alpha = False
    last = -1
    while True:
        if pos in seen or len(seen) >= 16 or not ctl <= pos <= len(raw)-6:
            fail("DVD_CONTROL_CHAIN")
        seen.add(pos)
        stamp, nxt = u16(pos), u16(pos+2)
        if stamp < last or (nxt != pos and not pos+4 < nxt <= len(raw)-6):
            fail("DVD_CONTROL_CHAIN")
        last = stamp
        end = len(raw) if nxt == pos else nxt
        i = pos+4
        closed = False
        while i < end:
            op = raw[i]; i += 1
            if op == 255:
                if i != end:
                    fail("DVD_CONTROL_TRAILING")
                closed = True
                break
            if op == 1:
                if start is not None or stop is not None:
                    fail("DVD_DISPLAY_SEQUENCE")
                start = stamp
                continue
            if op == 2:
                if start is None or stop is not None:
                    fail("DVD_DISPLAY_SEQUENCE")
                stop = stamp
                continue
            n = {3:2,4:2,5:6,6:4}.get(op)
            if n is None or i+n > end or stop is not None:
                fail("DVD_CONTROL_UNSUPPORTED")
            if op == 3:
                if palette:
                    fail("DVD_DYNAMIC_PALETTE")
                palette = True
            elif op == 4:
                if alpha:
                    fail("DVD_DYNAMIC_ALPHA")
                alpha = True
            elif op == 5:
                if bbox is not None:
                    fail("DVD_DYNAMIC_POSITION")
                x = int.from_bytes(raw[i:i+3],"big"); y = int.from_bytes(raw[i+3:i+6],"big")
                bbox = x>>12,x&4095,y>>12,y&4095
            elif op == 6:
                if offsets is not None:
                    fail("DVD_DYNAMIC_OFFSET")
                offsets = u16(i),u16(i+2)
            i += n
        if not closed:
            fail("DVD_CONTROL_UNCLOSED")
        if nxt == pos:
            break
        pos = nxt
    if (start != 0 or stop is None or stop <= start or not palette or not alpha
            or bbox is None or offsets is None):
        fail("DVD_DISPLAY_DURATION_UNVERIFIED")
    w,h=canvas; a,b,c,d=bbox; p,q=offsets
    # Both field addresses must point into the bounded pixel payload.
    if not(0 <= a <= b < w and 0 <= c <= d < h and 4 <= p < ctl and 4 <= q < ctl):
        fail("DVD_BITMAP_BOUNDS")
    duration = stop*1024//90
    if not 0 < duration <= MAX_DURATION_MS:
        fail("DVD_DURATION_LIMIT")
    return duration


def indexed_packet(reader, index, ordinal, canvas, clusters):
    import owner_embedded_smart_seek as s
    if (type(ordinal) is not int or not 0 <= ordinal < len(index.points)
            or reader.source_fingerprint != index.source_fingerprint
            or reader.size != index.file_size):
        fail("DVD_INDEX_IDENTITY")
    ct, co, rel = index.points[ordinal]
    if co not in clusters:
        eid,q,n=reader.header(index.segment+co)
        if eid != 0x1f43b675:
            fail("DVD_CLUSTER")
        end=s._end(q,n,index.segment_end); pos=q; stamp=None
        for _ in range(16):
            if pos >= end:
                break
            k,v,l=reader.header(pos); pos=s._end(v,l,end)
            if k==0xe7:
                stamp=s.number(reader.payload(v,l,8)); break
        if stamp is None:
            fail("DVD_CLUSTER_TIME")
        clusters[co]=q,end,stamp
    q,end,stamp=clusters[co]
    if not q <= q+rel < end:
        fail("DVD_RELATIVE_POSITION")
    k,v,l=reader.header(q+rel); s._end(v,l,end)
    duration=None
    if k==0xa0:
        group=_fields(reader.payload(v,l,DVD_COMPRESSED_MAX+128))
        if set(group)-{0xa1,0x9b} or 0xa1 not in group:
            fail("DVD_BLOCKGROUP_UNSUPPORTED")
        block=group[0xa1]
        if 0x9b in group:
            duration=s.number(group[0x9b])
    elif k==0xa3:
        block=reader.payload(v,l,DVD_COMPRESSED_MAX+16)
    else:
        fail("DVD_BLOCK_TYPE")
    n,width=s.vint(block,0,size=True)
    if n!=index.track or len(block)<=width+3 or block[width+2]&6:
        fail("DVD_BLOCK_IDENTITY")
    delta=int.from_bytes(block[width:width+2],"big",signed=True)
    if stamp+delta!=ct:
        fail("DVD_TIMESTAMP_MISMATCH")
    packet=block[width+3:]
    if index.bitmap_compression=="dvd-zlib":
        import zlib
        try:
            dec=zlib.decompressobj()
            packet=dec.decompress(packet,MAX_PACKET+1)
            if len(packet)>MAX_PACKET or dec.unconsumed_tail or dec.unused_data or not dec.eof:
                fail("DVD_ZLIB_INVALID")
        except zlib.error:
            fail("DVD_ZLIB_INVALID")
    elif index.bitmap_compression!="dvd-none":
        fail("DVD_ENCODING_UNSUPPORTED")
    stop=spu_timing(packet,canvas)
    # Matroska muxers may round the DVD 1024/90ms clock up by one ms.
    # Preserve the independently decoded SPU floor; larger disagreements fail.
    if duration is not None and duration not in (stop, stop+1):
        fail("DVD_DURATION_MISMATCH")
    if ordinal+1 < len(index.points) and index.points[ordinal+1][0] < ct+stop:
        fail("DVD_OVERLAP_UNSUPPORTED")
    return ct,stop,packet


def _element(tag, data):
    ident=tag.to_bytes((tag.bit_length()+7)//8,"big")
    width=next(w for w in range(1,9) if len(data)<(1<<(7*w))-1)
    return ident+((1<<(7*width))|len(data)).to_bytes(width,"big")+data

def _uint(tag,val):
    return _element(tag,val.to_bytes(max(1,(val.bit_length()+7)//8),"big"))

def _ascii(tag,val):
    return _element(tag,val.encode("ascii"))


def remux(private, rows):
    """Build subtitle-only bounded temporary Matroska, no AV bytes."""
    if not 0 < len(rows) <= MAX_CUES:
        fail("DVD_CUE_LIMIT")
    header=_element(0x1a45dfa3,_uint(0x4286,1)+_uint(0x42f7,1)+_uint(0x42f2,4)+_uint(0x42f3,8)+
                    _ascii(0x4282,"matroska")+_uint(0x4287,4)+_uint(0x4285,2))
    info=_element(0x1549a966,_uint(0x2ad7b1,1000000)+_ascii(0x4d80,"TTV")+_ascii(0x5741,"TTV"))
    track=_element(0xae,_uint(0xd7,3)+_uint(0x73c5,3)+_uint(0x83,17)+
                   _ascii(0x86,"S_VOBSUB")+_ascii(0x22b59c,"eng")+_element(0x63a2,private))
    clusters=[]
    for start,duration,packet in rows:
        block=_element(0xa1,b"\x83\0\0\0"+packet)
        clusters.append(_element(0x1f43b675,_uint(0xe7,start)+
                                  _element(0xa0,block+_uint(0x9b,duration))))
    return header+_element(0x18538067,info+_element(0x1654ae6b,track)+b"".join(clusters))


def local_dvd_ocr():
    home=os.environ.get("LOCALAPPDATA")
    if not home:
        fail("DVD_OCR_RUNTIME_UNAVAILABLE")
    folder=Path(home)/"TorrentTVVietsub"/"OCR"/"tesseract-5.5.3-lab"
    exe=folder/"tesseract.exe"; model=folder/"tessdata"/"eng.traineddata"
    try:
        info=json.loads((folder/"ttv-lab-receipt.json").read_bytes())
        raw=model.read_bytes()
        if (info["installer_sha256"]!=INSTALLER_SHA or _sha(exe.read_bytes())!=info["exe_sha256"]
                or len(raw)!=4113088 or _sha(raw)!=ENG_SHA
                or hashlib.sha1((f"blob {len(raw)}\0").encode()+raw).hexdigest()!=ENG_BLOB):
            fail("DVD_OCR_RUNTIME_DRIFT")
    except (OSError,ValueError,KeyError,TypeError):
        fail("DVD_OCR_RUNTIME_UNAVAILABLE")
    def ocr(image,language):
        if language!="eng":
            fail("DVD_OCR_LANGUAGE")
        result=_run([str(exe),"stdin","stdout","--tessdata-dir",str(model.parent),"-l","eng","--psm","6"],
                    timeout=15,data=image)
        try:
            text=result.stdout.decode("utf-8","strict").strip()
        except UnicodeError:
            fail("TEXT_ENCODING")
        if not text or "\0" in text or len(text.encode("utf-8"))>65536:
            fail("TEXT_EMPTY_OR_INVALID")
        return text
    return ocr


def recognize(private, rows, private_root, *, ocr=None, ffmpeg="ffmpeg",stop_capture=None):
    if not isinstance(private_root,Path) or not private_root.is_absolute() or private_root.is_symlink() or not private_root.is_dir():
        fail("PRIVATE_ROOT")
    if ocr is None:
        ocr=local_dvd_ocr()
    if not callable(ocr):
        fail("OCR_CALLBACK")
    with tempfile.TemporaryDirectory(prefix=".dvd-ocr-",dir=private_root) as tmp:
        folder=Path(tmp); src=folder/"source.mkv"
        src.write_bytes(remux(private,rows))
        frame_limit=4*len(rows)+8
        result=_run([ffmpeg,"-nostdin","-hide_banner","-loglevel","info","-copyts","-i",str(src),
            "-filter_complex","[0:s:0]format=gray,showinfo","-fps_mode","passthrough","-frames:v",
            str(frame_limit),"-c:v","pgm","-threads","1",str(folder/"frame-%05d.pgm")],timeout=30)
        log=result.stderr.decode("utf-8","replace")
        if "config in time_base: 1/1000000," not in log:
            fail("DVD_DECODER_TIME_BASE")
        frames=[(int(n),int(t)) for n,t in _FRAME.findall(log)]
        files=sorted(folder.glob("frame-*.pgm"))
        if (not frames or [n for n,_ in frames]!=list(range(len(frames)))
                or len(files)!=len(frames) or len(files)>frame_limit):
            fail("DVD_DECODER_FRAME_MAP")
        canvas=private_canvas(private)
        images={}
        starts={start*1000 for start,_,_ in rows}
        ends={(start+duration)*1000 for start,duration,_ in rows}
        for n,t in frames:
            frame=files[n]
            if frame.stat().st_size > canvas[0]*canvas[1]+128:
                fail("PGM_SIZE")
            raw=frame.read_bytes()
            try:
                _,dims,_,_=raw.split(b"\n",3)
                actual=tuple(map(int,dims.split()))
            except (ValueError,TypeError):
                fail("PGM_HEADER")
            if actual!=canvas:
                fail("DVD_DECODER_CANVAS_CHANGED")
            image=read_gray_crop(raw)
            if t in starts or t in ends:
                images[n]=image
            elif image is not None and not any(start*1000<=t<(start+duration)*1000 for start,duration,_ in rows):
                fail("DVD_DECODER_UNEXPECTED_DISPLAY")
        output=[]
        for start,duration,_ in rows:
            if stop_capture is not None and stop_capture():
                break
            hits=[n for n,t in frames if t==start*1000 and images.get(n) is not None]
            clears=[n for n,t in frames if t==(start+duration)*1000 and n in images and images[n] is None]
            # A duplicate empty start frame is allowed; guessing an end or
            # choosing among multiple visible compositions is not.
            # At an exact adjacent boundary FFmpeg may emit a hold at
            # end-1us and the next visible display at end, without a blank.
            # The independently verified next SPU start is then the closure.
            next_visible=[n for n,t in frames if t==(start+duration)*1000 and images.get(n) is not None]
            adjacent=(start+duration)*1000 in starts and len(next_visible)==1
            if len(hits)!=1 or (not clears and not adjacent):
                fail("DVD_DECODER_TIMING_UNVERIFIED")
            text=ocr(images[hits[0]],"eng")
            if not isinstance(text,str) or not text.strip() or "\0" in text or len(text.encode("utf-8"))>65536:
                fail("TEXT_EMPTY_OR_INVALID")
            output.append((start,start+duration,text.strip()))
        return tuple(output)


def _point_local(exc):
    # This predicate is used ONLY around one indexed packet, never around the
    # index/track/CodecPrivate, authentication, or checkpoint validations.
    import owner_embedded_smart_seek as s
    if isinstance(exc,BitmapOCRUnavailable):
        return str(exc).startswith("BITMAP_OCR_DVD_") and str(exc) not in (
            "BITMAP_OCR_DVD_INDEX_IDENTITY", "BITMAP_OCR_DVD_ENCODING_UNSUPPORTED")
    return isinstance(exc,s.SmartSeekUnavailable) and exc.code in (
        "SMART_SEEK_ELEMENT_SIZE_UNSUPPORTED", "TRUNCATED_EBML", "INVALID_VINT",
        "SMART_SEEK_SIZE_INVALID", "SMART_SEEK_PAYLOAD_UNSUPPORTED")


def capture_indexed_dvd(reader, private_root, *, prior=None, ocr=None, max_cues=MAX_CUES, stop_capture=None, playback_position=None):
    import owner_embedded_smart_seek as s
    try:
        if type(max_cues) is not int or not 1 <= max_cues <= MAX_CUES:
            fail("DVD_CUE_LIMIT")
        raw_index,private,canvas,compression=read_indexed_dvd(reader)
        if prior is None:
            index=replace(raw_index,source_fingerprint=s._dvd_fingerprint(raw_index.source_fingerprint),
                          bitmap_compression="dvd-"+compression,dvd_codecprivate_sha256=_sha(private))
            found={}; hashes={}
            reader.source_fingerprint=index.source_fingerprint
        else:
            index=prior.index
            actual=replace(raw_index,bitmap_compression="dvd-"+compression,dvd_codecprivate_sha256=_sha(private))
            if actual!=index:
                fail("DVD_RESUME_INDEX_CHANGED")
            found=s._validate_capture(prior,reader.source_fingerprint,reader.size)
            hashes=dict(zip(found,prior.dvd_packet_hashes))
        clusters={}; range_reason=None
        if found:
            last=max(found)
            try:
                a,d,packet=indexed_packet(reader,index,last,canvas,clusters)
            except (s.SmartSeekUnavailable,BitmapOCRUnavailable) as exc:
                if not(reader.direct_ranges and _point_local(exc)):
                    raise
                # Keep prior exact validated bytes immutable; unreadable is not
                # a contradiction or proof of a new packet. Re-read next step.
                range_reason="SMART_SEEK_WAIT_CACHE"
            else:
                if (a,a+d)!=found[last][:2] or _sha(packet)!=hashes[last]:
                    fail("DVD_RESUME_PACKET_CHANGED")
        if len(found)==len(index.points):
            return replace(prior,state="SMART_SEEK_INDEX_CAPTURED",new_cues=0,range_reason=None)
        # A cue-local invalid EBML block does not invalidate independently indexed
        # valid cues. Keep holes unclassified and attempt them again alongside
        # later ordinals, rather than repeatedly blocking the whole movie.
        frontier=max(found,default=-1)+1
        holes=[i for i in range(frontier) if i not in found]
        fresh=list(range(frontier,min(len(index.points),frontier+max_cues)))
        # At least one new point can advance each normal step; at the end retry
        # up to max_cues missing points. Each step remains bounded by max_cues.
        retry_count=min(len(holes),max(0,max_cues-1),2) if fresh else max_cues
        candidates=holes[:retry_count]+fresh[:max_cues-retry_count]
        if (reader.direct_ranges and type(playback_position) is int
                and playback_position >= 0):
            # Owner passes only signed advancing Redmi clock hints. Choose
            # nearby valid indexed demand, not a guessed torrent offset.
            near=[i for i,(t,_,_) in enumerate(index.points) if i not in found
                  and playback_position-10000 <= t <= playback_position+120000]
            near.sort(key=lambda i:(abs(index.points[i][0]-playback_position),i))
            candidates=list(dict.fromkeys(near+candidates))[:max_cues]
        rows=[]; ordinals=[]
        for ordinal in sorted(candidates):
            if stop_capture is not None and stop_capture():
                break
            try:
                rows.append(indexed_packet(reader,index,ordinal,canvas,clusters))
                ordinals.append(ordinal)
            except (s.SmartSeekUnavailable,BitmapOCRUnavailable) as exc:
                if reader.direct_ranges and _point_local(exc):
                    range_reason="SMART_SEEK_WAIT_CACHE"
                    continue
                if isinstance(exc,s.SmartSeekUnavailable) and s.is_range_transient(exc.code):
                    range_reason=exc.code
                    if rows:
                        break
                raise
        if not rows:
            if prior is not None:
                return replace(prior,state="SMART_SEEK_PARTIAL",new_cues=0,range_reason=range_reason)
            raise s.SmartSeekUnavailable("SMART_SEEK_WAIT_CACHE")
        # Preserve the ordinary single decode; if a local image/timing defect
        # invalidates the batch, isolate at most eight individual displays.
        # Global FFmpeg/OCR runtime, canvas or identity errors remain failures.
        local_ocr={"BITMAP_OCR_DVD_DECODER_TIMING_UNVERIFIED",
                   "BITMAP_OCR_DVD_DECODER_UNEXPECTED_DISPLAY",
                   "BITMAP_OCR_DVD_DECODER_FRAME_MAP",
                   "BITMAP_OCR_TEXT_EMPTY_OR_INVALID"}
        try:
            recognized=recognize(private,rows,private_root,ocr=ocr,stop_capture=stop_capture)
        except BitmapOCRUnavailable as exc:
            if not(reader.direct_ranges and str(exc) in local_ocr):
                raise
            recognized=[]; range_reason="SMART_SEEK_WAIT_CACHE"
            for i,row in enumerate(rows):
                if stop_capture is not None and stop_capture():
                    break
                try:
                    one=recognize(private,[row],private_root,ocr=ocr,stop_capture=stop_capture)
                except BitmapOCRUnavailable as local:
                    if str(local) in local_ocr:
                        continue
                    raise
                if len(one)==1:
                    recognized.append((i,one[0]))
                elif not (len(one)==0 and stop_capture is not None and stop_capture()):
                    fail("DVD_CUE_COUNT")
        else:
            if len(recognized)>len(rows) or (len(recognized)<len(rows) and
                    (stop_capture is None or not stop_capture())):
                fail("DVD_CUE_COUNT")
            recognized=list(enumerate(recognized))
        if not recognized:
            if prior is not None:
                return replace(prior,state="SMART_SEEK_PARTIAL",new_cues=0,range_reason=range_reason)
            raise s.SmartSeekUnavailable("SMART_SEEK_WAIT_CACHE")
        for i,(a,b,text) in recognized:
            if (a,b)!=(rows[i][0],rows[i][0]+rows[i][1]):
                fail("DVD_CUE_TIMING")
            ordinal=ordinals[i]
            found[ordinal]=(a,b,text)
            hashes[ordinal]=_sha(rows[i][2])
        state="SMART_SEEK_INDEX_CAPTURED" if len(found)==len(index.points) else "SMART_SEEK_PARTIAL"
        saved=s.EmbeddedCapture(index,tuple((o,*found[o]) for o in sorted(found)),state,len(recognized),
                                 range_reason=range_reason,dvd_packet_hashes=tuple(hashes[o] for o in sorted(found)))
        s._validate_capture(saved,index.source_fingerprint,index.file_size)
        return saved
    except BitmapOCRUnavailable as exc:
        raise s.SmartSeekUnavailable("SMART_SEEK_"+str(exc)) from None
