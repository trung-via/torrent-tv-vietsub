# Research only: existing Owner Laptop HostOps; no install, playback command or provider.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '^[0-9a-f]{32}$'){throw 'EF_R03_REQUEST_INVALID'}
$code=@'
import os, sys, re, json, time, hashlib, shutil, subprocess, tempfile
from pathlib import Path
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler
from urllib.error import HTTPError, URLError

class DiagnosticStop(Exception):
    def __init__(self, code): self.code=code

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self,*args): return None
OP=build_opener(ProxyHandler({}),NoRedirect())
BASE=None
CAP=64*1024*1024
WINDOW=262144
EN={"en","eng","en-us","en-gb","english"}

def vint(buf, offset, *, size):
    if offset >= len(buf):
        raise DiagnosticStop("TRUNCATED_EBML")
    first = buf[offset]
    if first == 0:
        raise DiagnosticStop("INVALID_VINT")
    width = 9 - first.bit_length()
    if width > (8 if size else 4) or offset + width > len(buf):
        raise DiagnosticStop("INVALID_VINT")
    raw = int.from_bytes(buf[offset:offset + width], "big")
    if size:
        raw &= (1 << (width * 7)) - 1
        if raw == (1 << (width * 7)) - 1:
            raise DiagnosticStop("UNKNOWN_ELEMENT_SIZE")
    return raw, width


def children(data):
    position = 0
    while position < len(data):
        eid, ilen = vint(data, position, size=False)
        length, slen = vint(data, position + ilen, size=True)
        start = position + ilen + slen
        end = start + length
        if end > len(data):
            raise DiagnosticStop("TRUNCATED_EBML")
        yield eid, data[start:end], position
        position = end


def fields(data):
    return {eid: value for eid, value, _ in children(data)}


def number(data):
    return int.from_bytes(data, "big")



def api(path, body=None, cap=8388608, timeout=4):
    h={"Cache-Control":"no-store"}
    if body is not None: h["Content-Type"]="application/json"
    try:
        with OP.open(Request(BASE+path,headers=h,data=json.dumps(body).encode() if body is not None else None),timeout=timeout) as f:
            data=f.read(cap+1)
            if f.status!=200 or len(data)>cap: raise DiagnosticStop("API_SIZE_OR_STATUS")
            return json.loads(data)
    except HTTPError as e: raise DiagnosticStop("API_HTTP_"+str(e.code)) from None
    except (URLError, OSError, TimeoutError): raise DiagnosticStop("API_CONNECTION_ERROR") from None
    except (ValueError, UnicodeError): raise DiagnosticStop("API_JSON_INVALID") from None

def selected():
    # Explicit human selection for this single research run, not production.
    # No need to press Vietsub AI; do not consume stale unrelated Owner events.
    owner=Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
    policy=json.loads((owner/"p3-p4-policy.json").read_text("utf-8-sig"))
    global BASE
    port=policy.get("torrserver_port")
    if type(port) is not int or not 1024<=port<=65535:raise DiagnosticStop("OWNER_POLICY_INVALID")
    BASE="http://127.0.0.1:"+str(port)
    rows=api("/torrents",{"action":"list"})
    if not isinstance(rows,list):raise DiagnosticStop("LIST_INVALID")
    def title_match(v):
        return isinstance(v,str) and re.search(r"(?<![A-Za-z0-9])whalefall(?![A-Za-z0-9])",v,re.I) is not None
    def files(t):
        f=t.get("file_stats")
        if not isinstance(f,list) or not f:
            try:f=json.loads(t.get("data","{}"))["TorrServer"]["Files"]
            except (ValueError,TypeError,KeyError):return []
        return f if isinstance(f,list) and len(f)<=4096 else []
    matched=[]
    named_count=0
    for t in rows:
        if not isinstance(t,dict):continue
        h=t.get("hash")
        if not isinstance(h,str) or not re.fullmatch("[0-9a-fA-F]{40}|[0-9a-fA-F]{64}",h):continue
        fs=files(t)
        name_match=any(title_match(t.get(k)) for k in ("name","title"))
        mkvs=[f for f in fs if isinstance(f,dict) and type(f.get("id")) is int and isinstance(f.get("path"),str) and f["path"].lower().endswith(".mkv")]
        exact=[f for f in mkvs if title_match(f["path"].replace("\\","/").rsplit("/",1)[-1])]
        if name_match or exact:named_count+=1
        # Match a named video, or named torrent with exactly one MKV.
        for f in exact if exact else (mkvs if name_match and len(mkvs)==1 else []):
            matched.append((h,f["id"],f["path"]))
    matches=list(dict.fromkeys(matched))
    if not matches:raise DiagnosticStop("WHALEFALL_MKV_METADATA_MISSING" if named_count else "WHALEFALL_NOT_IN_LIBRARY")
    active=[]
    for h,idx,path in matches:
        doc=api("/torrents",{"action":"get","hash":h})
        if not isinstance(doc,dict) or str(doc.get("hash","")).lower()!=h.lower():raise DiagnosticStop("MEDIA_CHANGED")
        fs=files(doc)
        exact=[f for f in fs if isinstance(f,dict) and f.get("id")==idx and f.get("path")==path]
        if len(exact)!=1 or type(exact[0].get("length")) is not int or exact[0]["length"]<=0:raise DiagnosticStop("FILE_SIZE_UNVERIFIED")
        # Activity is evidence, not a hard-coded enum of the installed server.
        # Require an existing reader, or server reporting Working; no add/start.
        try:cache=api("/cache",{"action":"get","hash":h})
        except DiagnosticStop:cache={}
        readers=cache.get("Readers") if isinstance(cache,dict) else None
        # A torrent reader does not identify an individual file in multi-file
        # torrents; only one matching MKV may be measured.
        if (isinstance(readers,list) and len(readers)>0) or doc.get("stat")==3:
            active.append((h,idx,exact[0]["length"],len(fs)==1))
    if len(active)!=1:raise DiagnosticStop("WHALEFALL_ACTIVE_AMBIGUOUS" if len(active)>1 else "WHALEFALL_NO_ACTIVE_TORRENT")
    return active[0]

def version(exe):
    if not exe:return "UNAVAILABLE"
    try:
        p=subprocess.run([exe,"-version"],capture_output=True,timeout=5)
        m=re.match(rb"^\w+ version ([A-Za-z0-9._+\-]{1,80})",p.stdout)
        return m[1].decode("ascii") if p.returncode==0 and m else "LAUNCH_FAILED"
    except (OSError,subprocess.TimeoutExpired):return "LAUNCH_FAILED"

class Reader:
    # One aligned read window; skip payload by element length, not by Cues.
    def __init__(self,size,url=None,file=None):
        self.size=size;self.url=url;self.file=file;self.at=-1;self.buf=b""
        self.bytes=0;self.requests=0;self.start=time.monotonic();self.deadline=self.start+40
        self.spans=set()
    def get(self,at,n):
        if at<0 or n<0 or at+n>self.size:raise DiagnosticStop("OUT_OF_RANGE")
        out=bytearray()
        while n:
            if time.monotonic()>self.deadline:raise DiagnosticStop("TIME_BUDGET")
            if not self.at<=at<self.at+len(self.buf):
                lo=at//WINDOW*WINDOW; hi=min(lo+WINDOW,self.size); length=hi-lo
                if self.bytes+length>CAP or self.requests>=300:raise DiagnosticStop("READ_BUDGET")
                self.requests+=1
                if self.file:
                    self.file.seek(lo);data=self.file.read(length)
                else:
                    try:
                        q=Request(self.url,headers={"Range":f"bytes={lo}-{hi-1}","Connection":"close","Cache-Control":"no-store","Accept-Encoding":"identity"})
                        with OP.open(q,timeout=4) as f:
                            if f.status!=206 or f.headers.get("Content-Range")!=f"bytes {lo}-{hi-1}/{self.size}":raise DiagnosticStop("RANGE_MISMATCH")
                            data=f.read(length)
                    except HTTPError as e:raise DiagnosticStop("RANGE_HTTP_"+str(e.code)) from None
                    except (URLError,OSError,TimeoutError):raise DiagnosticStop("RANGE_CONNECTION_OR_TIMEOUT") from None
                self.bytes+=len(data)
                if len(data)!=length:raise DiagnosticStop("RANGE_SHORT_READ")
                self.spans.add((lo,hi-1)); self.at=lo;self.buf=data
            k=min(n,self.at+len(self.buf)-at)
            out.extend(self.buf[at-self.at:at-self.at+k]);at+=k;n-=k
        return bytes(out)
    def header(self,at):
        b=self.get(at,min(12,self.size-at))
        eid,a=vint(b,0,size=False)
        if a>=len(b) or not b[a]:raise DiagnosticStop("SIZE_INVALID")
        w=9-b[a].bit_length()
        if w>8 or a+w>len(b):raise DiagnosticStop("SIZE_INVALID")
        n=int.from_bytes(b[a:a+w],"big")&((1<<(7*w))-1)
        q=at+a+w
        return eid,q,None if n==(1<<(7*w))-1 else n
    def payload(self,q,n,cap=262144):
        if n is None or n>cap:raise DiagnosticStop("PAYLOAD_UNSUPPORTED")
        return self.get(q,n)
    def elapsed(self):return int((time.monotonic()-self.start)*1000)

def scan(reader,target):
    cues=[]; marks={}; clusters=0; track=None; scale=1000000; state="NOT_RUN"
    reader.track_diag=dict(en_tracks=0,en_utf8_tracks=0,en_text_other=0,en_forced=0,en_eligible=0,en_default=0,track_choice="NOT_RUN",sub_tracks=0,sub_utf8=0,sub_other_text=0,sub_bitmap=0,sub_unknown_lang=0,sub_default_lang=0,en_name_only=0,sub_langs="NONE")
    def stop(code):raise DiagnosticStop(code)
    def boundary(q,n,end):
        if n is None or q+n>end:stop("ELEMENT_SIZE_UNSUPPORTED")
        return q+n
    def block(q,n):
        raw=reader.get(q,min(n,12))
        tr,w=vint(raw,0,size=True)
        if tr!=track:return None
        if n< w+3 or n>65536:stop("BLOCK_SIZE_INVALID")
        raw=reader.get(q,n)
        if raw[w+2]&6:stop("LACING_UNSUPPORTED")
        return int.from_bytes(raw[w:w+2],"big",signed=True),raw[w+3:].decode("utf-8","strict").replace("\r\n","\n")
    try:
        eid,q,n=reader.header(0)
        if eid!=0x1A45DFA3:stop("NOT_MATROSKA")
        pos=boundary(q,n,reader.size);eid,q,n=reader.header(pos)
        if eid!=0x18538067:stop("SEGMENT_INVALID")
        end=reader.size if n is None else boundary(q,n,reader.size)
        pos=q
        while pos<end:
            eid,q,n=reader.header(pos); nxt=boundary(q,n,end)
            if eid==0x1549A966:
                f=fields(reader.payload(q,n));scale=number(f.get(0x2AD7B1,b"\x0f\x42\x40"))
                if not 0<scale<=1000000000:stop("TIMESTAMP_SCALE_INVALID")
            elif eid==0x1654AE6B:
                tracks=[]
                diag=reader.track_diag
                for ident,data,_ in children(reader.payload(q,n)):
                    if ident!=0xAE:continue
                    f=fields(data)
                    if number(f.get(0x83,b"\0"))!=17:continue
                    diag["sub_tracks"]+=1
                    codec=f.get(0x86,b"")
                    if codec==b"S_TEXT/UTF8":diag["sub_utf8"]+=1
                    elif codec in (b"S_TEXT/ASS",b"S_TEXT/SSA",b"S_TEXT/WEBVTT"):diag["sub_other_text"]+=1
                    elif codec in (b"S_HDMV/PGS",b"S_VOBSUB",b"S_DVBSUB"):diag["sub_bitmap"]+=1
                    if 0x22B59D not in f and 0x22B59C not in f:diag["sub_default_lang"]+=1
                    lang=f.get(0x22B59D,f.get(0x22B59C,b"eng")).decode("utf-8","replace").strip().lower()
                    primary=lang.split("-",1)[0]
                    # Only language codes, never track titles or subtitle payloads, in receipts.
                    code=primary.upper() if re.fullmatch(r"[a-z]{2,3}",primary) else "OTHER"
                    langs=set(diag["sub_langs"].split("."))-{"NONE"}
                    langs.add(code)
                    diag["sub_langs"]=".".join(sorted(langs))[:96]
                    if not lang or primary in ("und","zxx","mul"):diag["sub_unknown_lang"]+=1
                    name=f.get(0x536E,b"").decode("utf-8","replace")
                    title_en=bool(re.search(r"(?i)(?<![A-Za-z])english(?![A-Za-z])",name))
                    if primary not in ("en","eng") and lang!="english":
                        if title_en:diag["en_name_only"]+=1
                        if not (title_en and (not lang or primary=="und")):continue
                    diag["en_tracks"]+=1
                    if codec!=b"S_TEXT/UTF8":
                        if codec in (b"S_TEXT/ASS",b"S_TEXT/SSA",b"S_TEXT/WEBVTT"):diag["en_text_other"]+=1
                        continue
                    diag["en_utf8_tracks"]+=1
                    if number(f.get(0x55AA,b"\0"))!=0:
                        diag["en_forced"]+=1;continue
                    if number(f.get(0xB9,b"\1"))!=1 or 0x6D80 in f or 0x23314F in f or number(f.get(0x56AA,b"\0"))!=0:continue
                    if 0xD7 not in f:continue
                    tracks.append((number(f[0xD7]),number(f.get(0x88,b"\1"))==1,number(f.get(0x55AB,b"\0"))==1,primary not in ("en","eng") and lang!="english"))
                diag["en_eligible"]=len(tracks)
                diag["en_default"]=sum(t[1] for t in tracks)
                if not tracks:
                    if not diag["en_tracks"]:stop("EN_TRACK_NOT_FOUND")
                    if not diag["en_utf8_tracks"]:stop("EN_UTF8_TRACK_NOT_FOUND")
                    stop("EN_UTF8_NO_ELIGIBLE_TRACK")
                normal=[t for t in tracks if not t[2]]
                pool=normal or tracks
                defaults=[t for t in pool if t[1]]
                if len(tracks)==1:choice=tracks[0];diag["track_choice"]="UNIQUE_ELIGIBLE"
                elif len(defaults)==1:choice=defaults[0];diag["track_choice"]="UNIQUE_DEFAULT"
                elif len(pool)==1:choice=pool[0];diag["track_choice"]="UNIQUE_NON_HI"
                else:
                    # Measurement only, never a translation-source decision.
                    choice=min(pool,key=lambda t:t[0]);diag["track_choice"]="SAMPLE_ONLY"
                if choice[3]:diag["track_choice"]="SAMPLE_NAME_ONLY"
                track=choice[0]
            elif eid==0x1F43B675:
                if track is None:stop("TRACKS_NOT_BEFORE_CLUSTER")
                clusters+=1;cp=q;stamp=None
                while cp<nxt:
                    cid,cq,cn=reader.header(cp);ce=boundary(cq,cn,nxt)
                    if cid==0xE7:stamp=number(reader.payload(cq,cn,8))
                    elif cid==0xA3:
                        if block(cq,cn) is not None:stop("SIMPLEBLOCK_DURATION_UNVERIFIED")
                    elif cid==0xA0:
                        bp=cq;payload=None;duration=None
                        while bp<ce:
                            bid,bq,bn=reader.header(bp);be=boundary(bq,bn,ce)
                            if bid==0xA1:payload=block(bq,bn)
                            elif bid==0x9B:duration=number(reader.payload(bq,bn,8))
                            bp=be
                        if payload is not None:
                            if stamp is None or duration is None or duration<=0:stop("CUE_DURATION_OR_TIME_UNVERIFIED")
                            rel,txt=payload
                            a=round((stamp+rel)*scale/1000000);b=round((stamp+rel+duration)*scale/1000000)
                            if a<0 or b<=a or not txt.strip():stop("CUE_INVALID")
                            if cues and a<cues[-1][0]:stop("CUE_ORDER_UNVERIFIED")
                            cues.append((a,b,txt))
                            if len(cues) in (1,50,120):marks[len(cues)]=reader.elapsed()
                            if len(cues)>=target:return cues,marks,clusters,"TARGET_REACHED"
                    cp=ce
            # SeekHead/Cues are not opened, all non-relevant elements are skipped.
            pos=nxt
        state="EOF_COMPLETE"
    except DiagnosticStop as e:state=e.code
    except (ValueError,KeyError,TypeError,UnicodeError):state="PARSER_UNSUPPORTED"
    return cues,marks,clusters,state

def snapshot(h):
    try: c=api("/cache",{"action":"get","hash":h})
    except DiagnosticStop:c={}
    try: t=api("/torrents",{"action":"get","hash":h})
    except DiagnosticStop:t={}
    if not isinstance(c,dict):c={}
    if not isinstance(t,dict):t={}
    def num(o,k):
        v=o.get(k);return v if type(v) is int and v>=0 else -1
    return {"piece":num(c,"PiecesLength"),"readers":len(c["Readers"]) if isinstance(c.get("Readers"),list) else -1,"data":num(t,"bytes_read_data"),"loaded":num(t,"loaded_size")}

def result():
    ff=shutil.which("ffmpeg");fp=shutil.which("ffprobe")
    row=dict(state="NOT_RUN",identity="UNVERIFIED",ffmpeg=version(ff),ffprobe=version(fp),fixture="NOT_RUN",fixture_cues=0,fixture_bytes=0,fixture_size=0,fixture_ms=0,
             live_cues=0,first_ms=-1,fifty_ms=-1,one20_ms=-1,live_ms=0,live_bytes=0,requests=0,clusters=0,piece_bytes=-1,piece_addresses=-1,
             readers_before=-1,readers_after=-1,torrent_data_delta=-1,loaded_before=-1,loaded_after=-1,
             en_tracks=0,en_utf8_tracks=0,en_text_other=0,en_forced=0,en_eligible=0,en_default=0,track_choice="NOT_RUN",sub_tracks=0,sub_utf8=0,sub_other_text=0,sub_bitmap=0,sub_unknown_lang=0,sub_default_lang=0,en_name_only=0,sub_langs="NONE",ffp_state="NOT_RUN",ffp_sub_tracks=-1,ffp_en_tracks=-1,ffp_en_text=-1,ffp_en_bitmap=-1)
    try:
        if row["ffmpeg"] in ("UNAVAILABLE","LAUNCH_FAILED"):raise DiagnosticStop("OWNER_FFMPEG_UNAVAILABLE")
        with tempfile.TemporaryDirectory(prefix="ttv-ef-r03-") as temp:
            root=Path(temp);srt=root/"control.srt";mkv=root/"control.mkv"
            expected=[(i*1000,(i+1)*1000,f"Synthetic cue {i+1:03}") for i in range(140)]
            def fmt(ms):
                sec=ms//1000;return f"{sec//3600:02}:{sec%3600//60:02}:{sec%60:02},000"
            srt.write_text("".join(f"{i+1}\n{fmt(a)} --> {fmt(b)}\n{t}\n\n" for i,(a,b,t) in enumerate(expected)),encoding="utf-8")
            x=subprocess.run([ff,"-nostdin","-hide_banner","-loglevel","error","-f","lavfi","-i","color=c=black:s=320x180:r=2:d=140","-i",str(srt),"-map","0:v","-map","1:s","-c:v","mpeg4","-c:s","srt","-metadata:s:s:0","language=eng","-y",str(mkv)],capture_output=True,timeout=30)
            if x.returncode!=0 or not mkv.is_file():raise DiagnosticStop("FIXTURE_GENERATION_FAILED")
            row["fixture_size"]=mkv.stat().st_size
            with mkv.open("rb") as f:
                rd=Reader(row["fixture_size"],file=f);c,_,_,st=scan(rd,10000)
                row.update(fixture_cues=len(c),fixture_bytes=rd.bytes,fixture_ms=rd.elapsed(),fixture="MATCH" if st=="EOF_COMPLETE" and c==expected else "MISMATCH_"+st)
            if row["fixture"]!="MATCH":raise DiagnosticStop("FIXTURE_NOT_VERIFIED")
        h,idx,size,single=selected();row["identity"]="HUMAN_WHALEFALL_METADATA_MATCH"
        try:
            ffp=api("/ffp/"+h+"/"+str(idx),cap=131072,timeout=4)
            if not isinstance(ffp,dict) or not isinstance(ffp.get("streams"),list):raise DiagnosticStop("FFP_SCHEMA")
            subs=[s for s in ffp["streams"] if isinstance(s,dict) and s.get("codec_type")=="subtitle"]
            ens=[s for s in subs if isinstance(s.get("tags"),dict) and str(s["tags"].get("language","")).lower().split("-",1)[0] in ("eng","en","english")]
            row.update(ffp_state="HTTP_200",ffp_sub_tracks=len(subs),ffp_en_tracks=len(ens),ffp_en_text=sum(s.get("codec_name") in ("subrip","ass","ssa","webvtt","mov_text","text") for s in ens),ffp_en_bitmap=sum(s.get("codec_name") in ("hdmv_pgs_subtitle","dvd_subtitle","dvb_subtitle") for s in ens))
        except DiagnosticStop as e:row["ffp_state"]=e.code
        before=snapshot(h);row.update(piece_bytes=before["piece"],readers_before=before["readers"],loaded_before=before["loaded"])
        rd=Reader(size,url=BASE+"/play/"+h+"/"+str(idx))
        c,m,clusters,state=scan(rd,120);parse_ms=rd.elapsed();row.update(rd.track_diag);after=snapshot(h)
        row.update(state=state,live_cues=len(c),first_ms=m.get(1,-1),fifty_ms=m.get(50,-1),one20_ms=m.get(120,-1),live_ms=parse_ms,live_bytes=rd.bytes,requests=rd.requests,clusters=clusters,readers_after=after["readers"],loaded_after=after["loaded"])
        if before["data"]>=0 and after["data"]>=before["data"]:row["torrent_data_delta"]=after["data"]-before["data"]
        if single and before["piece"]>0:
            piece=before["piece"];row["piece_addresses"]=len({i for a,b in rd.spans for i in range(a//piece,b//piece+1)}) if piece>=16384 else -1
    except DiagnosticStop as e:row["state"]=e.code
    except (OSError,ValueError,TypeError,KeyError,subprocess.TimeoutExpired) as e:row["state"]="LOCAL_"+type(e).__name__.upper()
    return row
print(json.dumps(result(),separators=(",",":"),ensure_ascii=True))

'@
$rows=@(& py -3 -I -B -c $code 2>$null)
if($LASTEXITCODE -ne 0 -or $rows.Count -ne 1){throw 'EF_R03_PYTHON_FAILED'}
$row=[string]$rows[0]|ConvertFrom-Json
$record=[ordered]@{schema='TTV-EF-R03-V1';nonce=[string]$request.nonce}
foreach($p in $row.PSObject.Properties){$record[$p.Name]=$p.Value}
$dest=Join-Path $spool ('Receipts\ef-r03-'+$request.nonce+'.json')
$payload=[Text.UTF8Encoding]::new($false).GetBytes(($record|ConvertTo-Json -Compress))
if($payload.Length -gt 4096 -or (Test-Path -LiteralPath $dest)){throw 'EF_R03_RECEIPT_INVALID'}
[IO.File]::WriteAllBytes($dest+'.tmp',$payload)
[IO.File]::Move($dest+'.tmp',$dest)
Write-Output 'EF_R03_PRIVATE_RECEIPT_WRITTEN'
