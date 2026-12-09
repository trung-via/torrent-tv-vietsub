Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
# Isolated, version-pinned experimental OCR runtime. No system PATH, services or installer execution.
$ocrRoot=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OCR'
$ocrDest=Join-Path $ocrRoot 'tesseract-5.5.3-lab'
$env:TTV_OCR_STATE='NOT_RUN'
$env:TTV_OCR_EXE=''
$expected='bee9e3434bd94fd65387d9be28cd467a41f61b1275383b55b0f59a1331270ae4'
$modelBlob='c4178f89991bde90b7fdc647e3e1901868423bd0'
function ModelBlob([string]$file) {
    $raw=[IO.File]::ReadAllBytes($file)
    $header=[Text.Encoding]::ASCII.GetBytes(('blob '+$raw.Length+[char]0))
    [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header+$raw))).ToLowerInvariant()
}
$stage=$null
try {
    if(Test-Path -LiteralPath $ocrDest) {
        $env:TTV_OCR_STATE='EXISTING_REQUIRES_RECEIPT'
        $receipt=Get-Content -LiteralPath (Join-Path $ocrDest 'ttv-lab-receipt.json') -Raw|ConvertFrom-Json
        if($receipt.installer_sha256 -cne $expected -or $receipt.model_blob -cne $modelBlob -or
           $receipt.exe_sha256 -cne (Get-FileHash -LiteralPath (Join-Path $ocrDest 'tesseract.exe') -Algorithm SHA256).Hash.ToLowerInvariant() -or
           (ModelBlob (Join-Path $ocrDest 'tessdata\jpn.traineddata')) -cne $modelBlob){throw 'EXISTING_DRIFT'}
    } else {
        $env:TTV_OCR_STATE='EXTRACTOR_MISSING'
        $zip=Get-Command 7z.exe -ErrorAction SilentlyContinue
        $zipPath=if($zip){$zip.Source}else{Join-Path $env:ProgramFiles '7-Zip\7z.exe'}
        [IO.Directory]::CreateDirectory($ocrRoot)|Out-Null
        $stage=Join-Path $ocrRoot ('.stage-'+$rq.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        if(!(Test-Path -LiteralPath $zipPath -PathType Leaf)){
            $env:TTV_OCR_STATE='EXTRACTOR_DOWNLOAD_FAILED'
            $zr=Join-Path $stage '7zr.exe'
            $zs=Join-Path $stage '7z2606-x64.exe'
            Invoke-WebRequest -Uri 'https://github.com/ip7z/7zip/releases/download/26.06/7zr.exe' -OutFile $zr -TimeoutSec 60
            Invoke-WebRequest -Uri 'https://github.com/ip7z/7zip/releases/download/26.06/7z2606-x64.exe' -OutFile $zs -TimeoutSec 60
            $env:TTV_OCR_STATE='EXTRACTOR_HASH_MISMATCH'
            if((Get-FileHash -LiteralPath $zr -Algorithm SHA256).Hash.ToLowerInvariant() -cne 'e80db2dad715a6c5adabe292d31ed54e11f4e9b99ca349827b50573b175891bc' -or (Get-FileHash -LiteralPath $zs -Algorithm SHA256).Hash.ToLowerInvariant() -cne '9b697f65ecc2d9b0152f5ee96d72dde522a7827690349d9307935dacf40f42ec'){throw 'EXTRACTOR_HASH_MISMATCH'}
            $env:TTV_OCR_STATE='EXTRACTOR_UNPACK_FAILED'
            $seven=Join-Path $stage 'seven'
            [IO.Directory]::CreateDirectory($seven)|Out-Null
            & $zr x -y "-o$seven" $zs '7z.exe' '7z.dll' *> $null
            $zipPath=Join-Path $seven '7z.exe'
            if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $zipPath -PathType Leaf) -or !(Test-Path -LiteralPath (Join-Path $seven '7z.dll') -PathType Leaf)){throw 'EXTRACTOR_UNPACK_FAILED'}
        }
        $env:TTV_OCR_STATE='DOWNLOAD_FAILED'
        $download=Join-Path $stage 'upstream.exe'
        Invoke-WebRequest -Uri 'https://github.com/tesseract-ocr/tesseract/releases/download/5.5.3/tesseract-ocr-w64-setup-5.5.3.20260724.exe' -OutFile $download -TimeoutSec 90
        $env:TTV_OCR_STATE='INSTALLER_HASH_MISMATCH'
        if((Get-Item -LiteralPath $download).Length -ne 26573224 -or (Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'INSTALLER_HASH_MISMATCH'}
        $files=Join-Path $stage 'runtime'
        [IO.Directory]::CreateDirectory($files)|Out-Null
        $env:TTV_OCR_STATE='EXTRACTION_FAILED'
        & $zipPath x -y "-o$files" $download *> $null
        if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath (Join-Path $files 'tesseract.exe') -PathType Leaf)){throw 'EXTRACTION_FAILED'}
        $td=Join-Path $files 'tessdata'
        [IO.Directory]::CreateDirectory($td)|Out-Null
        $jp=Join-Path $td 'jpn.traineddata'
        $env:TTV_OCR_STATE='MODEL_DOWNLOAD_FAILED'
        Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/87416418657359cb625c412a48b6e1d6d41c29bd/jpn.traineddata' -OutFile $jp -TimeoutSec 60
        $env:TTV_OCR_STATE='MODEL_HASH_MISMATCH'
        if((Get-Item -LiteralPath $jp).Length -ne 2471260 -or (ModelBlob $jp) -cne $modelBlob){throw 'MODEL_HASH_MISMATCH'}
        $env:TTV_OCR_STATE='RUNTIME_PROBE_FAILED'
        $env:TESSDATA_PREFIX=$td
        $exe=Join-Path $files 'tesseract.exe'
        $version=@(& $exe --version 2>$null)
        if($LASTEXITCODE -ne 0 -or ($version -join ' ') -notmatch 'tesseract\s+v?5\.5\.3'){throw 'VERSION_MISMATCH'}
        $langs=@(& $exe --list-langs 2>$null)
        if($LASTEXITCODE -ne 0 -or 'jpn' -cnotin $langs){throw 'MODEL_UNAVAILABLE'}
        $record=@{installer_sha256=$expected;model_blob=$modelBlob;exe_sha256=(Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()}
        [IO.File]::WriteAllText((Join-Path $files 'ttv-lab-receipt.json'),($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        [IO.Directory]::Move($files,$ocrDest)
    }
    $env:TESSDATA_PREFIX=Join-Path $ocrDest 'tessdata'
    $env:TTV_OCR_EXE=Join-Path $ocrDest 'tesseract.exe'
    $env:TTV_OCR_STATE='PORTABLE_READY'
} catch {
    # Do not print private paths or re-run an uncertain install.
    $env:TTV_OCR_EXE=''
} finally {
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
}
$py=@'
import ast,hashlib,json,os,pathlib,re,sys,time
from urllib.request import Request,build_opener,ProxyHandler,HTTPRedirectHandler
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
out=dict(health="UNVERIFIED",modules=0,event="NONE",mode="NONE",age=-1,claim=0,reason="NONE",capture="NONE",trace="NONE",source_cues=-1,vi_cues=-1,ffp="NOT_RUN",en_text=0,other_text=0,unknown_text=0,bitmap=0,ass=0,vi_text=0,container="UNKNOWN",p4_200=0,lang="UNKNOWN",bitmap_codec="NONE",bitmap_lang="UNKNOWN",tesseract="MISSING",ffmpeg="MISSING",pyav="MISSING",sample="NOT_RUN",sample_ms=-1,sample_bytes=0,sample_cues=0,sample_first_ms=-1,sample_last_ms=-1,decode_ms=-1,ocr_state=os.environ.get("TTV_OCR_STATE","NOT_RUN"),ocr_count=0,ocr_japanese=0,ocr_chars=0,ocr_ms=-1)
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
        # Read only a bounded subtitle prefix of the exact blocked selected file.
        # Actual local OCR only; no provider or translation job.
        if out["event"]!="BLOCKED" or out["mode"]!="EMBEDDED" or out["reason"]!="SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND" or out["bitmap"]!=1 or len(pgs)!=1 or not 0<=pgs[0]<128:
            return
        import subprocess,tempfile,types
        name="ttv_bitmap_ocr_probe"
        m=types.ModuleType(name)
        sys.modules[name]=m
        exec(compile("\"\"\"Bounded PGS -> timed text acquisition prototype (no provider/TV effects).\n\nUse FFmpeg's PGS decoder, not video frames. SUP timestamps are 90 kHz.\nThe prefix contains only closed displays; it is never a full-film claim.\n\"\"\"\nfrom dataclasses import dataclass\nfrom pathlib import Path\nimport re\nimport subprocess\nimport tempfile\n\nMAX_SUP = 32 * 1024 * 1024\nMAX_CUES = 8\nMAX_WIDTH = 4096\nMAX_HEIGHT = 2160\n\n\nclass BitmapOCRUnavailable(ValueError):\n    pass\n\n\ndef fail(code):\n    raise BitmapOCRUnavailable(\"BITMAP_OCR_\" + code)\n\n\n@dataclass(frozen=True)\nclass BitmapCue:\n    start_ms: int\n    end_ms: int\n    text: str\n\n\ndef closed_prefix(raw, *, max_cues=MAX_CUES):\n    \"\"\"Return SUP through a complete END and closed (start, stop) 90k ticks.\n\n    Never invent an end time for the last open display. Epoch/palette/object\n    assembly is handled by the FFmpeg decoder, not by individual OCR calls.\n    \"\"\"\n    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_SUP:\n        fail(\"SUP_SIZE\")\n    if type(max_cues) is not int or not 1 <= max_cues <= MAX_CUES:\n        fail(\"CUE_LIMIT\")\n    pos = 0\n    pcs = None\n    active = None\n    last = -1\n    spans = []\n    safe = 0\n    while pos < len(raw):\n        if pos + 13 > len(raw) or raw[pos:pos+2] != b\"PG\":\n            fail(\"SUP_HEADER\")\n        pts = int.from_bytes(raw[pos+2:pos+6], \"big\")\n        kind = raw[pos+10]\n        size = int.from_bytes(raw[pos+11:pos+13], \"big\")\n        end = pos + 13 + size\n        if end > len(raw):\n            fail(\"SUP_TRUNCATED\")\n        body = raw[pos+13:end]\n        if kind == 0x16:\n            if pcs is not None or len(body) < 11:\n                fail(\"PCS_INVALID\")\n            w = int.from_bytes(body[:2], \"big\")\n            h = int.from_bytes(body[2:4], \"big\")\n            if not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT:\n                fail(\"CANVAS_LIMIT\")\n            if pts < last:\n                fail(\"PTS_ORDER\")\n            pcs = pts, bool(body[10])\n        elif kind == 0x80:\n            if pcs is None or body:\n                fail(\"DISPLAY_END_INVALID\")\n            stamp, visible = pcs\n            if active is not None and stamp > active:\n                spans.append((active, stamp))\n                if len(spans) == max_cues:\n                    return raw[:end], tuple(spans)\n            active = stamp if visible else None\n            last = stamp\n            pcs = None\n            safe = end\n        elif kind not in (0x14, 0x15, 0x17):\n            fail(\"SEGMENT_UNSUPPORTED\")\n        pos = end\n    if not spans:\n        fail(\"NO_CLOSED_CUES\")\n    return raw[:safe], tuple(spans)\n\n\n_FRAME = re.compile(r\"\\bn:\\s*(\\d+)\\s+pts:\\s*(-?\\d+)\\s+pts_time:\")\n\n\ndef read_gray_crop(raw):\n    \"\"\"FFmpeg PGM -> inverted, cropped PGM with white margin for OCR.\"\"\"\n    try:\n        magic, dims, depth, pixels = raw.split(b\"\\n\", 3)\n        w, h = map(int, dims.split())\n    except (ValueError, TypeError):\n        fail(\"PGM_HEADER\")\n    if magic != b\"P5\" or depth != b\"255\" or not 0 < w <= MAX_WIDTH or not 0 < h <= MAX_HEIGHT or len(pixels) != w*h:\n        fail(\"PGM_SIZE\")\n    left, top, right, bottom = w, h, 0, 0\n    for y in range(h):\n        row = pixels[y*w:(y+1)*w]\n        if not row.strip(b\"\\0\"):\n            continue\n        left = min(left, w-len(row.lstrip(b\"\\0\")))\n        right = max(right, len(row.rstrip(b\"\\0\")))\n        top = min(top, y)\n        bottom = y+1\n    if bottom <= top or right <= left:\n        return None\n    pad = 12\n    width = right-left+2*pad\n    height = bottom-top+2*pad\n    white = b\"\\xff\" * width\n    invert = bytes(range(255, -1, -1))\n    rows = [white]*pad\n    for y in range(top, bottom):\n        rows.append(b\"\\xff\"*pad + pixels[y*w+left:y*w+right].translate(invert) + b\"\\xff\"*pad)\n    rows.extend([white]*pad)\n    return f\"P5\\n{width} {height}\\n255\\n\".encode(\"ascii\") + b\"\".join(rows)\n\n\ndef _run(args, *, timeout, data=None):\n    try:\n        result = subprocess.run(args, input=data, stdout=subprocess.PIPE,\n                                stderr=subprocess.PIPE, timeout=timeout, check=False)\n    except (OSError, subprocess.TimeoutExpired):\n        fail(\"TOOL_UNAVAILABLE\")\n    if result.returncode:\n        fail(\"TOOL_FAILED\")\n    return result\n\n\ndef tesseract_text(image, language, *, executable=\"tesseract\"):\n    if not isinstance(language, str) or not re.fullmatch(r\"[a-z]{3}(?:_vert)?\", language):\n        fail(\"OCR_LANGUAGE\")\n    result = _run([executable, \"stdin\", \"stdout\", \"-l\", language, \"--psm\", \"5\" if language.endswith(\"_vert\") else \"6\"], timeout=15, data=image)\n    try:\n        text = result.stdout.decode(\"utf-8\", \"strict\").strip()\n    except UnicodeError:\n        fail(\"TEXT_ENCODING\")\n    if not text or \"\\0\" in text or len(text.encode(\"utf-8\")) > 65536:\n        fail(\"TEXT_EMPTY_OR_INVALID\")\n    return text\n\n\ndef recognize_sup_prefix(raw, *, language, private_root, max_cues=MAX_CUES,\n                         ffmpeg=\"ffmpeg\", ocr=tesseract_text):\n    \"\"\"Decode and OCR only a bounded, closed prefix; input stays owner-local.\"\"\"\n    prefix, spans = closed_prefix(raw, max_cues=max_cues)\n    if not isinstance(private_root, Path) or not private_root.is_absolute() or private_root.is_symlink() or not private_root.is_dir():\n        fail(\"PRIVATE_ROOT\")\n    if not callable(ocr):\n        fail(\"OCR_CALLBACK\")\n    with tempfile.TemporaryDirectory(prefix=\".pgs-ocr-\", dir=private_root) as tmp:\n        folder = Path(tmp)\n        src = folder/\"source.sup\"\n        src.write_bytes(prefix)\n        # showinfo timestamps map the decoder's duplicate/clear frames to\n        # the real SUP timeline. Do not treat frame number as a cue number.\n        frame_limit = 4*max_cues+8\n        result = _run([ffmpeg, \"-nostdin\", \"-hide_banner\", \"-loglevel\", \"info\",\n                       \"-copyts\", \"-i\", str(src), \"-filter_complex\",\n                       \"[0:s:0]format=gray,showinfo\", \"-fps_mode\", \"passthrough\",\n                       \"-frames:v\", str(frame_limit), \"-c:v\", \"pgm\", \"-threads\", \"1\",\n                       str(folder/\"frame-%05d.pgm\")], timeout=30)\n        log = result.stderr.decode(\"utf-8\", \"replace\")\n        if \"config in time_base: 1/1000000,\" not in log:\n            fail(\"DECODER_TIME_BASE\")\n        frames = [(int(n), int(t)) for n, t in _FRAME.findall(log)]\n        if not frames or [n for n,_ in frames] != list(range(len(frames))):\n            fail(\"DECODER_FRAME_MAP\")\n        files = sorted(folder.glob(\"frame-*.pgm\"))\n        if len(files) != len(frames) or len(files) > frame_limit:\n            fail(\"DECODER_FRAME_COUNT\")\n        cues = []\n        for start, stop in spans:\n            pts = (start*1000000+45000)//90000\n            # A duplicate at PTS-1 is a hold frame, not the new display.\n            hits = [n for n,t in frames if t == pts]\n            if not hits:\n                fail(\"DISPLAY_FRAME_MISSING\")\n            frame = files[hits[-1]]\n            if frame.stat().st_size > MAX_WIDTH*MAX_HEIGHT+128:\n                fail(\"PGM_SIZE\")\n            image = read_gray_crop(frame.read_bytes())\n            if image is None:\n                fail(\"DISPLAY_EMPTY\")\n            text = ocr(image, language)\n            if not isinstance(text, str) or not text.strip() or \"\\0\" in text or len(text.encode(\"utf-8\")) > 65536:\n                fail(\"TEXT_EMPTY_OR_INVALID\")\n            a, b = (start+45)//90, (stop+45)//90\n            if b <= a:\n                fail(\"CUE_DURATION\")\n            cues.append(BitmapCue(a,b,text.strip()))\n        return tuple(cues)\n","owner_bitmap_ocr.py","exec"),m.__dict__)
        with tempfile.TemporaryDirectory(prefix=".pgs-source-probe-",dir=root) as temp:
            folder=pathlib.Path(temp)
            target=folder/"prefix.sup"
            play="http://127.0.0.1:"+str(port)+"/play/"+a["torrent_hash"]+"/"+str(a["file_index"])
            started=time.monotonic()
            out["sample"]="EXTRACTING"
            try:
                proc=subprocess.run(["ffmpeg","-nostdin","-hide_banner","-loglevel","error","-copyts","-i",play,
                    "-map","0:"+str(pgs[0]),"-vn","-an","-dn","-c:s","copy","-t","120","-fs","16777216","-f","sup",str(target)],
                    stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=45,check=False)
            except subprocess.TimeoutExpired:
                out["sample"]="EXTRACT_TIMEOUT";out["sample_ms"]=round((time.monotonic()-started)*1000);return
            except OSError:out["sample"]="EXTRACT_UNAVAILABLE";return
            out["sample_ms"]=round((time.monotonic()-started)*1000)
            if proc.returncode!=0 or not target.is_file() or not 0<target.stat().st_size<=16777216:
                out["sample"]="EXTRACT_FAILED_OR_EMPTY";return
            raw=target.read_bytes()
            out["sample_bytes"]=len(raw)
            started=time.monotonic()
            try:
                exe=os.environ.get("TTV_OCR_EXE","")
                if not exe:
                    out["sample"]="OCR_RUNTIME_UNAVAILABLE";return
                def recognize(image,lang):
                    t=time.monotonic()
                    text=m.tesseract_text(image,lang,executable=exe)
                    elapsed=round((time.monotonic()-t)*1000)
                    out["ocr_ms"]=max(0,out["ocr_ms"])+elapsed
                    out["ocr_count"]+=1
                    out["ocr_chars"]+=len(text)
                    out["ocr_japanese"]+=int(bool(re.search(r"[\u3040-\u30ff\u3400-\u9fff]",text)))
                    return text
                cues=m.recognize_sup_prefix(raw,language="jpn",private_root=folder,ocr=recognize)
                out["sample_cues"]=len(cues)
                out["sample_first_ms"]=cues[0].start_ms
                out["sample_last_ms"]=cues[-1].end_ms
                out["sample"]="OCR_COMPLETE_NOT_QA"
            except m.BitmapOCRUnavailable as exc:
                code=str(exc)
                out["sample"]=code if re.fullmatch(r"BITMAP_OCR_[A-Z0-9_]{1,80}",code) else "DECODER_UNAVAILABLE"
            out["decode_ms"]=round((time.monotonic()-started)*1000)
    except Exception:out["ffp"]="UNAVAILABLE"
try:main()
except Exception:out["trace"]="READ_INCOMPLETE"
print(json.dumps(out,separators=(",",":")))
'@
$lines=@(& py -3 -I -B -c $py 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'MULTISUB_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-MULTISUB-LIVE-RCA-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\multisub-live-rca-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'MULTISUB_LIVE_RCA_READ_COMPLETE'
