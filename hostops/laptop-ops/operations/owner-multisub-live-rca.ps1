Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import ast,hashlib,json,os,pathlib,re,sys,time
from urllib.request import Request,build_opener,ProxyHandler,HTTPRedirectHandler
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
out=dict(health="UNVERIFIED",modules=0,event="NONE",mode="NONE",age=-1,claim=0,reason="NONE",capture="NONE",trace="NONE",source_cues=-1,vi_cues=-1,ffp="NOT_RUN",en_text=0,other_text=0,unknown_text=0,bitmap=0,ass=0,vi_text=0,container="UNKNOWN",p4_200=0,lang="UNKNOWN",bitmap_codec="NONE",bitmap_lang="UNKNOWN",tesseract="MISSING",ffmpeg="MISSING",pyav="MISSING",sample="NOT_RUN",sample_ms=-1,sample_bytes=0,sample_cues=0,sample_first_ms=-1,sample_last_ms=-1,decode_ms=-1,index_state="NOT_RUN",index_points=0,index_ms=-1,index_first_ms=-1,index_last_ms=-1,index_samples=0,index_groups=0,index_simple=0,index_duration=0,index_visible=0,index_clear=0,index_end=0,index_epoch=0,index_compression="NONE",index_decoded=0,index_raw_invalid=0,index_pts_match=0,index_first_kind="NONE",candidate="NOT_RUN",candidate_cues=0,candidate_japanese=0,candidate_ms=-1,candidate_first_ms=-1,candidate_last_ms=-1,seek="NOT_RUN",seek_cues=0,seek_overlap=0)
def read(p,cap=8192):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return json.loads(p.read_bytes())
class NR(HTTPRedirectHandler):
    def redirect_request(self,*args):return None
def main():
    import shutil,importlib.util
    out["tesseract"]="AVAILABLE" if shutil.which("tesseract") or (pathlib.Path(os.environ.get("ProgramFiles","C:/Program Files"))/"Tesseract-OCR"/"tesseract.exe").is_file() else "MISSING"
    out["ffmpeg"]="AVAILABLE" if shutil.which("ffmpeg") else "MISSING"
    out["pyav"]="AVAILABLE" if importlib.util.find_spec("av") else "MISSING"
    recipe=[["p2-aisub/assumed_source_handoff.py","0265677f480b3da3e9216163dbc586f4478c4ff7"],["p2-aisub/translator_gateway.py","8263f1fb7f6857c6f8a0b6715ac085cd06011ad6"],["p2-sub-discovery/automatic_vietsub_flow.py","5bbcde4b273ce1b5257dd5e233aeeaaac780ae66"],["p2-sub-discovery/dual_subtitle_catalog.py","1411d5ed69c82608f9c2d855b1a078fe70f9c6ee"],["p2-sub-discovery/owner_embedded_smart_seek.py","a715d3fa7efc323aa8d94ca089c9142d42ea7ce6"],["p2-sub-discovery/owner_torrserver_embedded_en.py","c1b02fef2463b80a74fb9d84b6bdceac6d455be7"],["p2-sub-discovery/owner_torrserver_ffp_tracks.py","1f059566674602973680e7e74230df929a8bc824"]]
    for rel,expected in recipe:
        p=root/"app"/"poc"/rel
        b=p.read_text(encoding="utf-8-sig").encode("utf-8")
        out["modules"]+=int(hashlib.sha1(("blob %d\0"%len(b)).encode()+b).hexdigest()==expected)
    h=read(root/"agent-health.json")
    if h.get("schema")!="TTV-OWNER-AGENT-HEALTH-V1" or h.get("state")!="READY" or not 0<=time.time()-h["observed_utc_epoch"]<=30:return
    out["health"]="READY_FRESH"
    log=root/"diagnostics"/"owner-full.log"
    with log.open("rb") as f:
        size=f.seek(0,2);off=max(0,size-8388608);f.seek(off);raw=f.read(8388608)
    if off:raw=raw.partition(b"\n")[2]
    ls=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(ls) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:return
    ls=ls[starts[-1]+1:];out["trace"]="CURRENT_PID"
    hits=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".json",".blocked",".review",".done"):continue
        try:
            e=read(p);a=e.get("authorized_selection",{});eid=e.get("event_id","");fp=e.get("source_fingerprint","")
            if e.get("schema")!="TTV-OWNER-VIDEO-EVENT-V4" or p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{32}",eid) or a.get("source_mode") not in ("embedded","f3","auto"):continue
            if not re.fullmatch("[a-f0-9]{40}|[a-f0-9]{64}",a.get("torrent_hash","")) or type(a.get("file_index")) is not int or not 0<=a["file_index"]<4096:continue
            if hashlib.sha256("\0".join((a["server_id"],a["torrent_hash"].lower(),str(a["file_index"]))).encode()).hexdigest()!=fp:continue
            hits.append((p.stat().st_mtime,p,e,a))
        except Exception:continue
    if not hits:return
    t,p,e,a=max(hits,key=lambda x:x[0]);eid=e["event_id"];fp=e["source_fingerprint"];session=e.get("tv_session_id")
    out.update(event={".json":"PENDING",".blocked":"BLOCKED",".review":"REVIEW",".done":"DONE"}[p.suffix],mode=a["source_mode"].upper(),age=max(0,round(time.time()-t)),claim=int((p.parent/("claim-"+eid)).exists()),container="MKV" if e.get("selected_video_filename","").lower().endswith(".mkv") else "OTHER")
    for i,l in enumerate(ls):
        if not l.startswith("OWNER_FULL_TRACE "):continue
        try:
            k,ctx=l.split(" ",2)[1:];v=ast.literal_eval(ctx)
            if v.get("event_id")!=eid:continue
            if v.get("source_fingerprint",fp)!=fp or v.get("tv_session_id",session)!=session:continue
            if k=="'P2_EVENT_CLAIMED'":out["trace"]="EVENT_CLAIMED"
            if k=="'P2_EMBEDDED_CAPTURE'":
                code=v.get("reason","")
                if re.fullmatch(r"SMART_SEEK_[A-Z0-9_]{1,80}",code):out["capture"]=code
                out["source_cues"]=int(v.get("en",-1));out["vi_cues"]=int(v.get("vi",-1))
            if k in ("'P2_EVENT_BLOCKED'","'P2_PREPROVIDER_TRANSIENT'"):
                out["trace"]="EVENT_BLOCKED" if "BLOCKED" in k else "EVENT_DEFERRED"
                for z in ls[i+1:i+100]:
                    if z.startswith("OWNER_FULL_TRACE "):break
                    m=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*): ((?:SMART_SEEK|EMBEDDED_EN|AUTO_LEAN120|LEAN120|P4|V3|DUAL|AGY|OWNER_BRIDGE|AUTO|ASSUMED_SOURCE)_[A-Z0-9_]{1,80}|INVALID_VINT|TRUNCATED_EBML)",z.strip())
                    if m:out["reason"]=m.group(1)
            if k=="'P2_EVENT_FINISHED'":out["trace"]="EVENT_FINISHED"
        except Exception:continue
    # P4 counter is PID scoped, not proof of delivery for the selected event.
    out["p4_200"]=sum("P4_DELIVERY_STATUS" in l and "'code': 'P4_REVISION_HTTP_200'" in l for l in ls)
    try:
        pol=read(root/"p3-p4-policy.json")
        port=pol["torrserver_port"]
        if type(port) is not int or not 1024<=port<=65535 or pol["profile_id"]!=a["server_id"]:return
        url="http://127.0.0.1:"+str(port)+"/ffp/"+a["torrent_hash"]+"/"+str(a["file_index"])
        with build_opener(ProxyHandler({}),NR()).open(Request(url,headers={"Accept":"application/json"}),timeout=5) as f:
            b=f.read(65537)
        if len(b)>65536:raise ValueError("SIZE")
        streams=json.loads(b)["streams"];out["ffp"]="OK"
        pgs=[]
        for tr in streams:
            if tr.get("codec_type")!="subtitle":continue
            codec=tr.get("codec_name");tag=str(tr.get("tags",{}).get("language","und")).lower().split("-")[0]
            if codec in ("hdmv_pgs_subtitle","dvd_subtitle","dvb_subtitle","xsub"):
                out["bitmap"]+=1
                if codec=="hdmv_pgs_subtitle" and tag=="jpn" and type(tr.get("index")) is int:pgs.append(tr["index"])
                out["bitmap_codec"]=codec.upper() if out["bitmap"]==1 else "MULTIPLE"
                out["bitmap_lang"]=tag.upper() if re.fullmatch("[a-z]{2,3}",tag) else "UNKNOWN"
                continue
            if codec in ("ass","ssa"):out["ass"]+=1
            if codec not in ("subrip","text","ass","ssa","webvtt","mov_text"):continue
            key="en_text" if tag in ("en","eng","english") else "vi_text" if tag in ("vi","vie","vn") else "unknown_text" if tag in ("","und","mul") else "other_text"
            out[key]+=1
            if key=="other_text" and re.fullmatch("[a-z]{2,3}",tag):out["lang"]=tag.upper()
        if out["event"]!="BLOCKED" or out["mode"]!="EMBEDDED" or out["reason"]!="SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND" or len(pgs)!=1 or out["modules"]!=7:return
        started=time.monotonic()
        try:
            for name in ("p2-aisub","p2-sub-discovery"):sys.path.insert(0,str(root/"app"/"poc"/name))
            import owner_embedded_smart_seek as s
            base="http://127.0.0.1:"+str(port)
            th=a["torrent_hash"].lower();idx=a["file_index"]
            doc=s._post(base,"/torrents",{"action":"get","hash":th},s.MAX_INDEX)
            rows=[f for f in doc.get("file_stats",[]) if f.get("id")==idx]
            if len(rows)!=1 or rows[0]["path"].rsplit("/",1)[-1]!=e["selected_video_filename"]:raise s.SmartSeekUnavailable("SMART_SEEK_MEDIA_CHANGED")
            row=rows[0];size=row["length"]
            total=s.selected_file_layout(doc,th,idx,row["path"],size,defer_missing=True)
            def cache():
                c=s._post(base,"/cache",{"action":"get","hash":th},8*1024*1024)
                if s.selected_file_layout(c["Torrent"],th,idx,row["path"],size,defer_missing=True)!=total:raise s.SmartSeekUnavailable("SMART_SEEK_PIECE_MAPPING_CHANGED")
                return c
            reader=s.WarmRangeReader(size=size,torrent_hash=th,torrent_size=total,stream_buffer=s.STREAM_BUFFER,source_fingerprint=fp,direct_ranges=True,cache_fetch=cache,range_fetch=lambda lo,hi:s._range(base,th,idx,size,lo,hi))
            # Candidate code runs only in this disposable process. Verify
            # source blobs against pinned GitHub artifacts before execution.
            import types,tempfile
            def load_candidate(name,source,expected):
                raw=source.encode("utf-8")
                if hashlib.sha1(("blob %d\0"%len(raw)).encode()+raw).hexdigest()!=expected:raise ValueError("CANDIDATE_HASH")
                module=types.ModuleType(name)
                sys.modules[name]=module
                exec(compile(source,name+".py","exec"),module.__dict__)
                return module
            # Existing installed smart file plus exact two-line candidate seam.
            src=(root/"app"/"poc"/"p2-sub-discovery"/"owner_embedded_smart_seek.py").read_text(encoding="utf-8-sig")
            src=src.replace("def read_index(reader, *, multilingual=False):","def read_index(reader, *, multilingual=False, track_selector=None):").replace("    track, language = _select_track(bodies[wanted[1]], multilingual=multilingual)","    select = _select_track if track_selector is None else track_selector\n    track, language = select(bodies[wanted[1]], multilingual=multilingual)")
            s=load_candidate("owner_embedded_smart_seek",src,"7aaa1b89f27a54bb456399e765485b2cfbc5dae6")
            m=load_candidate("owner_bitmap_ocr","\"\"\"Bounded PGS -> timed text acquisition prototype (no provider/TV effects).\n\nUse FFmpeg's PGS decoder, not video frames. SUP timestamps are 90 kHz.\nThe prefix contains only closed displays; it is never a full-film claim.\n\"\"\"\nfrom dataclasses import dataclass\nfrom pathlib import Path\nimport re\nimport subprocess\nimport tempfile\n\nMAX_SUP = 32 * 1024 * 1024\nMAX_CUES = 8\nMAX_WIDTH = 4096\nMAX_HEIGHT = 2160\n\n\nclass BitmapOCRUnavailable(ValueError):\n    pass\n\n\ndef fail(code):\n    raise BitmapOCRUnavailable(\"BITMAP_OCR_\" + code)\n\n\n@dataclass(frozen=True)\nclass BitmapCue:\n    start_ms: int\n    end_ms: int\n    text: str\n\n\ndef closed_prefix(raw, *, max_cues=MAX_CUES):\n    \"\"\"Return SUP through a complete END and closed (start, stop) 90k ticks.\n\n    Never invent an end time for the last open display. Epoch/palette/object\n    assembly is handled by the FFmpeg decoder, not by individual OCR calls.\n    \"\"\"\n    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_SUP:\n        fail(\"SUP_SIZE\")\n    if type(max_cues) is not int or not 1 <= max_cues <= MAX_CUES:\n        fail(\"CUE_LIMIT\")\n    pos = 0\n    pcs = None\n    active = None\n    last = -1\n    spans = []\n    safe = 0\n    while pos < len(raw):\n        if pos + 13 > len(raw) or raw[pos:pos+2] != b\"PG\":\n            fail(\"SUP_HEADER\")\n        pts = int.from_bytes(raw[pos+2:pos+6], \"big\")\n        kind = raw[pos+10]\n        size = int.from_bytes(raw[pos+11:pos+13], \"big\")\n        end = pos + 13 + size\n        if end > len(raw):\n            fail(\"SUP_TRUNCATED\")\n        body = raw[pos+13:end]\n        if kind == 0x16:\n            if pcs is not None or len(body) < 11:\n                fail(\"PCS_INVALID\")\n            w = int.from_bytes(body[:2], \"big\")\n            h = int.from_bytes(body[2:4], \"big\")\n            if not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT:\n                fail(\"CANVAS_LIMIT\")\n            if pts < last:\n                fail(\"PTS_ORDER\")\n            pcs = pts, bool(body[10])\n        elif kind == 0x80:\n            if pcs is None or body:\n                fail(\"DISPLAY_END_INVALID\")\n            stamp, visible = pcs\n            if active is not None and stamp > active:\n                spans.append((active, stamp))\n                if len(spans) == max_cues:\n                    return raw[:end], tuple(spans)\n            active = stamp if visible else None\n            last = stamp\n            pcs = None\n            safe = end\n        elif kind not in (0x14, 0x15, 0x17):\n            fail(\"SEGMENT_UNSUPPORTED\")\n        pos = end\n    if not spans:\n        fail(\"NO_CLOSED_CUES\")\n    return raw[:safe], tuple(spans)\n\n\n_FRAME = re.compile(r\"\\bn:\\s*(\\d+)\\s+pts:\\s*(-?\\d+)\\s+pts_time:\")\n\n\ndef read_gray_crop(raw):\n    \"\"\"FFmpeg PGM -> inverted, cropped PGM with white margin for OCR.\"\"\"\n    try:\n        magic, dims, depth, pixels = raw.split(b\"\\n\", 3)\n        w, h = map(int, dims.split())\n    except (ValueError, TypeError):\n        fail(\"PGM_HEADER\")\n    if magic != b\"P5\" or depth != b\"255\" or not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT or len(pixels) != w*h:\n        fail(\"PGM_SIZE\")\n    left, top, right, bottom = w, h, 0, 0\n    for y in range(h):\n        row = pixels[y*w:(y+1)*w]\n        if not row.strip(b\"\\0\"):\n            continue\n        left = min(left, w-len(row.lstrip(b\"\\0\")))\n        right = max(right, len(row.rstrip(b\"\\0\")))\n        top = min(top, y)\n        bottom = y+1\n    if bottom <= top or right <= left:\n        return None\n    pad = 12\n    width = right-left+2*pad\n    height = bottom-top+2*pad\n    white = b\"\\xff\" * width\n    invert = bytes(range(255, -1, -1))\n    rows = [white]*pad\n    for y in range(top, bottom):\n        rows.append(b\"\\xff\"*pad + pixels[y*w+left:y*w+right].translate(invert) + b\"\\xff\"*pad)\n    rows.extend([white]*pad)\n    return f\"P5\\n{width} {height}\\n255\\n\".encode(\"ascii\") + b\"\".join(rows)\n\n\ndef _run(args, *, timeout, data=None):\n    try:\n        result = subprocess.run(args, input=data, stdout=subprocess.PIPE,\n                                stderr=subprocess.PIPE, timeout=timeout, check=False)\n    except (OSError, subprocess.TimeoutExpired):\n        fail(\"TOOL_UNAVAILABLE\")\n    if result.returncode:\n        fail(\"TOOL_FAILED\")\n    return result\n\n\ndef tesseract_text(image, language, *, executable=\"tesseract\"):\n    if not isinstance(language, str) or not re.fullmatch(r\"[a-z]{3}(?:_vert)?\", language):\n        fail(\"OCR_LANGUAGE\")\n    result = _run([executable, \"stdin\", \"stdout\", \"-l\", language, \"--psm\", \"5\" if language.endswith(\"_vert\") else \"6\"], timeout=15, data=image)\n    try:\n        text = result.stdout.decode(\"utf-8\", \"strict\").strip()\n    except UnicodeError:\n        fail(\"TEXT_ENCODING\")\n    if not text or \"\\0\" in text or len(text.encode(\"utf-8\")) > 65536:\n        fail(\"TEXT_EMPTY_OR_INVALID\")\n    return text\n\n\ndef recognize_sup_prefix(raw, *, language, private_root, max_cues=MAX_CUES,\n                         ffmpeg=\"ffmpeg\", ocr=tesseract_text):\n    \"\"\"Decode and OCR only a bounded, closed prefix; input stays owner-local.\"\"\"\n    prefix, spans = closed_prefix(raw, max_cues=max_cues)\n    if not isinstance(private_root, Path) or not private_root.is_absolute() or private_root.is_symlink() or not private_root.is_dir():\n        fail(\"PRIVATE_ROOT\")\n    if not callable(ocr):\n        fail(\"OCR_CALLBACK\")\n    with tempfile.TemporaryDirectory(prefix=\".pgs-ocr-\", dir=private_root) as tmp:\n        folder = Path(tmp)\n        src = folder/\"source.sup\"\n        src.write_bytes(prefix)\n        # showinfo timestamps map the decoder's duplicate/clear frames to\n        # the real SUP timeline. Do not treat frame number as a cue number.\n        frame_limit = 4*max_cues+8\n        result = _run([ffmpeg, \"-nostdin\", \"-hide_banner\", \"-loglevel\", \"info\",\n                       \"-copyts\", \"-i\", str(src), \"-filter_complex\",\n                       \"[0:s:0]format=gray,showinfo\", \"-fps_mode\", \"passthrough\",\n                       \"-frames:v\", str(frame_limit), \"-c:v\", \"pgm\", \"-threads\", \"1\",\n                       str(folder/\"frame-%05d.pgm\")], timeout=30)\n        log = result.stderr.decode(\"utf-8\", \"replace\")\n        if \"config in time_base: 1/1000000,\" not in log:\n            fail(\"DECODER_TIME_BASE\")\n        frames = [(int(n), int(t)) for n, t in _FRAME.findall(log)]\n        if not frames or [n for n,_ in frames] != list(range(len(frames))):\n            fail(\"DECODER_FRAME_MAP\")\n        files = sorted(folder.glob(\"frame-*.pgm\"))\n        if len(files) != len(frames) or len(files) > frame_limit:\n            fail(\"DECODER_FRAME_COUNT\")\n        cues = []\n        for start, stop in spans:\n            pts = (start*1000000+45000)//90000\n            # A duplicate at PTS-1 is a hold frame, not the new display.\n            hits = [n for n,t in frames if t == pts]\n            if not hits:\n                fail(\"DISPLAY_FRAME_MISSING\")\n            frame = files[hits[-1]]\n            if frame.stat().st_size > MAX_WIDTH*MAX_HEIGHT+128:\n                fail(\"PGM_SIZE\")\n            image = read_gray_crop(frame.read_bytes())\n            if image is None:\n                fail(\"DISPLAY_EMPTY\")\n            text = ocr(image, language)\n            if not isinstance(text, str) or not text.strip() or \"\\0\" in text or len(text.encode(\"utf-8\")) > 65536:\n                fail(\"TEXT_EMPTY_OR_INVALID\")\n            a, b = (start+45)//90, (stop+45)//90\n            if b <= a:\n                fail(\"CUE_DURATION\")\n            cues.append(BitmapCue(a,b,text.strip()))\n        return tuple(cues)\n\n\n# Indexed acquisition experiment: retain raw packet ordinals separately from\n# actual visible cues. In particular, clear packets never become text cues.\nMAX_PACKET = 262144\nMAX_INDEXED_PACKETS = 64\n\n\n@dataclass(frozen=True)\nclass IndexedPGSTrack:\n    index: object\n    compression: str\n\n\n@dataclass(frozen=True)\nclass IndexedPGSCue:\n    ordinal: int\n    cue: BitmapCue\n\n\ndef pgs_track_compression(fields):\n    \"\"\"Only unencoded or single, frame-scoped zlib compression in R2.\"\"\"\n    import owner_embedded_smart_seek as s\n    if 0x6D80 not in fields:\n        return \"none\"\n    encodings = [s.fields(v) for k, v, _ in s.children(fields[0x6D80]) if k == 0x6240]\n    if len(encodings) != 1:\n        fail(\"ENCODING_UNSUPPORTED\")\n    e = encodings[0]\n    if (s.number(e.get(0x5031, b\"\\0\")) != 0\n            or s.number(e.get(0x5032, b\"\\1\")) != 1\n            or s.number(e.get(0x5033, b\"\\0\")) != 0\n            or 0x5034 not in e or 0x5035 in e):\n        fail(\"ENCODING_UNSUPPORTED\")\n    comp = s.fields(e[0x5034])\n    if s.number(comp.get(0x4254, b\"\\0\")) != 0 or comp.get(0x4255, b\"\"):\n        fail(\"ENCODING_UNSUPPORTED\")\n    return \"zlib\"\n\n\ndef read_indexed_pgs(reader):\n    \"\"\"Use the existing bounded Matroska index reader, no global override.\"\"\"\n    import owner_embedded_smart_seek as s\n    selected = []\n\n    def choose(raw, **_):\n        choices = []\n        seen = set()\n        for ident, body, _ in s.children(raw):\n            if ident != 0xAE:\n                continue\n            f = s.fields(body)\n            n = s.number(f.get(0xD7, b\"\\0\"))\n            if not n or n in seen:\n                fail(\"TRACK_IDENTITY\")\n            seen.add(n)\n            if (s.number(f.get(0x83, b\"\\0\")) == 17\n                    and f.get(0x86) == b\"S_HDMV/PGS\"\n                    and s.number(f.get(0xB9, b\"\\1\")) == 1\n                    and s.number(f.get(0x55AA, b\"\\0\")) == 0\n                    and s._source_language(f.get(0x22B59D, f.get(0x22B59C, b\"und\"))) == \"ja\"):\n                choices.append((n, f))\n        # R2 deliberately scopes to the observed Japanese source. Native\n        # language selection and other bitmap codecs remain unchanged.\n        if len(choices) != 1:\n            fail(\"TRACK_UNVERIFIED\")\n        n, f = choices[0]\n        selected.append(pgs_track_compression(f))\n        return n, \"ja\"\n\n    idx = s.read_index(reader, multilingual=True, track_selector=choose)\n    return IndexedPGSTrack(idx, selected[0])\n\n\ndef unpack_display(body, compression):\n    \"\"\"Decode one full PGS display packet, bounded after zlib expansion.\"\"\"\n    if not isinstance(body, bytes) or not 0 < len(body) <= MAX_PACKET:\n        fail(\"PACKET_SIZE\")\n    if compression == \"zlib\":\n        import zlib\n        try:\n            decoder = zlib.decompressobj()\n            body = decoder.decompress(body, MAX_PACKET + 1)\n        except zlib.error:\n            fail(\"ZLIB_INVALID\")\n        if (not decoder.eof or decoder.unconsumed_tail or decoder.unused_data\n                or not 0 < len(body) <= MAX_PACKET):\n            fail(\"ZLIB_INVALID\")\n    elif compression != \"none\":\n        fail(\"ENCODING_UNSUPPORTED\")\n    pos = 0\n    rows = []\n    while pos < len(body):\n        if pos + 3 > len(body):\n            fail(\"PACKET_TRUNCATED\")\n        kind = body[pos]\n        n = int.from_bytes(body[pos+1:pos+3], \"big\")\n        end = pos+3+n\n        if end > len(body) or kind not in (0x14, 0x15, 0x16, 0x17, 0x80):\n            fail(\"PACKET_SEGMENT_INVALID\")\n        rows.append((kind, body[pos+3:end]))\n        pos = end\n    if (not rows or rows[0][0] != 0x16 or len(rows[0][1]) < 11\n            or rows[-1] != (0x80, b\"\")\n            or any(k in (0x16, 0x80) for k,_ in rows[1:-1])):\n        fail(\"DISPLAY_PACKET_INCOMPLETE\")\n    pcs = rows[0][1]\n    if (not 0 < int.from_bytes(pcs[:2], \"big\") <= MAX_WIDTH\n            or not 0 < int.from_bytes(pcs[2:4], \"big\") <= MAX_HEIGHT):\n        fail(\"CANVAS_LIMIT\")\n    return tuple(rows), pcs[7] == 0x80, bool(pcs[10])\n\n\ndef read_indexed_display(reader, track, ordinal, clusters):\n    \"\"\"Read exact indexed SimpleBlock; explicit BlockDuration is not guessed.\"\"\"\n    import owner_embedded_smart_seek as s\n    idx = track.index\n    if (type(ordinal) is not int or not 0 <= ordinal < len(idx.points)\n            or idx.file_size != reader.size\n            or idx.source_fingerprint != reader.source_fingerprint):\n        fail(\"INDEX_IDENTITY\")\n    ct, co, rel = idx.points[ordinal]\n    if co not in clusters:\n        eid, q, n = reader.header(idx.segment+co)\n        if eid != 0x1F43B675:\n            fail(\"CLUSTER_INVALID\")\n        end = s._end(q,n,idx.segment_end)\n        pos = q\n        stamp = None\n        for _ in range(16):\n            if pos >= end:\n                break\n            eid,bq,bn = reader.header(pos)\n            pos = s._end(bq,bn,end)\n            if eid == 0xE7:\n                stamp = s.number(reader.payload(bq,bn,8))\n                break\n        if stamp is None:\n            fail(\"CLUSTER_TIME_MISSING\")\n        clusters[co] = q,end,stamp\n    q,end,stamp = clusters[co]\n    if not q <= q+rel < end:\n        fail(\"RELATIVE_INVALID\")\n    eid,bq,bn = reader.header(q+rel)\n    if eid != 0xA3:\n        fail(\"BLOCK_TYPE_UNSUPPORTED\")\n    s._end(bq,bn,end)\n    block = reader.payload(bq,bn,MAX_PACKET)\n    number,width = s.vint(block,0,size=True)\n    if len(block) < width+3 or number != idx.track or block[width+2] & 6:\n        fail(\"BLOCK_INVALID\")\n    delta = int.from_bytes(block[width:width+2],\"big\",signed=True)\n    if stamp+delta != ct:\n        fail(\"TIMESTAMP_MISMATCH\")\n    # SUP's unsigned 32-bit 90k clock cannot represent a wrap safely here.\n    pts = (ct*idx.scale*90 + 500000)//1000000\n    if not 0 <= pts <= 0xffffffff:\n        fail(\"PTS_LIMIT\")\n    rows,epoch,visible = unpack_display(block[width+3:],track.compression)\n    return pts,rows,epoch,visible\n\n\ndef indexed_sup_prefix(reader, track, *, start_ordinal=0, max_packets=MAX_INDEXED_PACKETS,\n                       max_cues=MAX_CUES):\n    \"\"\"Decode from an exact epoch, close only visible intervals, map to ordinals.\n\n    This experiment does not persist an artificial whole-film cue index.\n    Clear-only ordinals and still-open tail remain separate from text coverage.\n    \"\"\"\n    import struct\n    if (type(start_ordinal) is not int or not 0 <= start_ordinal < len(track.index.points)\n            or type(max_packets) is not int or not 2 <= max_packets <= MAX_INDEXED_PACKETS\n            or type(max_cues) is not int or not 1 <= max_cues <= MAX_CUES):\n        fail(\"INDEXED_LIMIT\")\n    raw = bytearray()\n    starts = {}\n    active = None\n    count = 0\n    last = -1\n    clusters = {}\n    for ordinal in range(start_ordinal,min(len(track.index.points),start_ordinal+max_packets)):\n        pts,rows,epoch,visible = read_indexed_display(reader,track,ordinal,clusters)\n        if ordinal == start_ordinal and not epoch:\n            fail(\"EPOCH_REQUIRED\")\n        if pts <= last:\n            fail(\"INDEXED_PTS_ORDER\")\n        last = pts\n        for kind,body in rows:\n            raw.extend(b\"PG\"+struct.pack(\">IIBH\",pts,pts,kind,len(body))+body)\n            if len(raw)>MAX_SUP:\n                fail(\"SUP_SIZE\")\n        if active is not None:\n            count += 1\n        active = pts if visible else None\n        if visible:\n            starts[pts] = ordinal\n        if count == max_cues:\n            break\n    prefix,spans = closed_prefix(bytes(raw),max_cues=max_cues)\n    return prefix, tuple(starts[a] for a,_ in spans), spans\n\n\ndef recognize_indexed_prefix(reader, track, *, private_root, start_ordinal=0,\n                             max_packets=MAX_INDEXED_PACKETS, max_cues=MAX_CUES,\n                             ffmpeg=\"ffmpeg\", ocr=tesseract_text):\n    raw, ordinals, spans = indexed_sup_prefix(reader,track,start_ordinal=start_ordinal,\n                    max_packets=max_packets,max_cues=max_cues)\n    cues = recognize_sup_prefix(raw,language=\"jpn\",private_root=private_root,\n                                max_cues=max_cues,ffmpeg=ffmpeg,ocr=ocr)\n    if len(cues) != len(ordinals):\n        fail(\"INDEXED_CUE_COUNT\")\n    for cue,(a,b) in zip(cues,spans):\n        if (cue.start_ms,cue.end_ms) != ((a+45)//90,(b+45)//90):\n            fail(\"INDEXED_CUE_TIMING\")\n    return tuple(IndexedPGSCue(o,cue) for o,cue in zip(ordinals,cues))\n","6180828c09f0a0fcb8d6ff32d436f885f0362db1")
            track=m.read_indexed_pgs(reader)
            ix=track.index
            out.update(index_points=len(ix.points),index_first_ms=round(ix.points[0][0]*ix.scale/1000000),index_last_ms=round(ix.points[-1][0]*ix.scale/1000000),index_state="INDEX_READ",index_compression=track.compression.upper())
            ocrroot=root.parent/"OCR"/"tesseract-5.5.3-lab"
            exe=ocrroot/"tesseract.exe"
            receipt=read(ocrroot/"ttv-lab-receipt.json")
            if hashlib.sha256(exe.read_bytes()).hexdigest()!=receipt["exe_sha256"]:raise ValueError("OCR_RUNTIME_DRIFT")
            os.environ["TESSDATA_PREFIX"]=str(ocrroot/"tessdata")
            def ocr(img,lang):
                return m.tesseract_text(img,lang,executable=str(exe))
            started2=time.monotonic()
            with tempfile.TemporaryDirectory(prefix=".pgs-indexed-probe-",dir=root) as tmp:
                folder=pathlib.Path(tmp)
                out["candidate"]="RUNNING"
                cues=m.recognize_indexed_prefix(reader,track,private_root=folder,max_packets=32,ocr=ocr)
                out.update(candidate="INDEXED_OCR_NOT_QA",candidate_cues=len(cues),candidate_japanese=sum(bool(re.search(r"[\u3040-\u30ff\u3400-\u9fff]",v.cue.text)) for v in cues),candidate_first_ms=cues[0].cue.start_ms,candidate_last_ms=cues[-1].cue.end_ms,candidate_ms=round((time.monotonic()-started2)*1000))
                # Find a second epoch inside the already recognized prefix;
                # verify overlap matches original ordinal, text and timings.
                clusters={}
                start=None
                for v in cues[1:]:
                    if m.read_indexed_display(reader,track,v.ordinal,clusters)[2]:
                        start=v.ordinal;break
                if start is not None:
                    repeated=m.recognize_indexed_prefix(reader,track,private_root=folder,start_ordinal=start,max_packets=32,max_cues=3,ocr=ocr)
                    original={v.ordinal:v.cue for v in cues}
                    overlap=[v for v in repeated if v.ordinal in original]
                    out.update(seek="OVERLAP_MATCH" if overlap and all(v.cue==original[v.ordinal] for v in overlap) else "OVERLAP_MISMATCH",seek_cues=len(repeated),seek_overlap=len(overlap))
                else:out["seek"]="NO_SECOND_EPOCH"
        except Exception as exc:
            code=getattr(exc,"code",None) or str(exc)
            if re.fullmatch(r"BITMAP_OCR_[A-Z0-9_]{1,80}",code):out["candidate"]=code
            out["index_state"]=code if isinstance(code,str) and re.fullmatch(r"SMART_SEEK_[A-Z0-9_]{1,80}",code) else "INDEX_READ_UNAVAILABLE"
        out["index_ms"]=round((time.monotonic()-started)*1000)
    except Exception:out["ffp"]="UNAVAILABLE"
try:main()
except Exception:out["trace"]="READ_INCOMPLETE"
print(json.dumps(out,separators=(",",":")))
'@
$tempPy=Join-Path $env:TEMP ('ttv-pgs-indexed-'+$rq.nonce+'.py')
try {
    [IO.File]::WriteAllText($tempPy,$py,[Text.UTF8Encoding]::new($false))
    $lines=@(& py -3 -I -B $tempPy 2>$null)
    $pythonExit=$LASTEXITCODE
} finally {Remove-Item -LiteralPath $tempPy -Force -ErrorAction SilentlyContinue}

if($pythonExit -ne 0 -or $lines.Count -ne 1){throw 'MULTISUB_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-MULTISUB-LIVE-RCA-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\multisub-live-rca-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'MULTISUB_LIVE_RCA_READ_COMPLETE'
