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
    owner=Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
    policy=json.loads((owner/"p3-p4-policy.json").read_text("utf-8-sig"))
    global BASE
    port=policy.get("torrserver_port"); profile=policy.get("profile_id")
    if type(port) is not int or not 1024<=port<=65535 or not isinstance(profile,str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,80}",profile):
        raise DiagnosticStop("OWNER_POLICY_INVALID")
    BASE="http://127.0.0.1:"+str(port)
    events=[]
    for ext in ("blocked","done","review","pending","json"):
        for p in (owner/"inbox").glob("event-*."+ext):
            try:
                if p.is_file() and not p.is_symlink() and 0<p.stat().st_size<=4096 and 0<=time.time()-p.stat().st_mtime<=172800: events.append(p)
            except OSError: pass
    events.sort(key=lambda p:p.stat().st_mtime,reverse=True)
    selections=[]
    for p in events[:128]:
        try: d=json.loads(p.read_text("utf-8-sig"))
        except (OSError,ValueError): continue
        if not isinstance(d,dict): continue
        n=d.get("selected_video_filename"); fp=d.get("source_fingerprint"); eid=d.get("event_id")
        if isinstance(n,str) and isinstance(fp,str) and re.fullmatch("[0-9a-f]{64}",fp) and isinstance(eid,str) and re.fullmatch("[0-9a-f]{32}",eid) and p.name=="event-"+eid+p.suffix: selections.append((n,fp))
    if not selections: raise DiagnosticStop("OWNER_EVENT_UNAVAILABLE")
    rows=api("/torrents",{"action":"list"})
    if not isinstance(rows,list): raise DiagnosticStop("LIST_INVALID")
    def files(t):
        f=t.get("file_stats")
        if not isinstance(f,list) or not f:
            try: f=json.loads(t.get("data","{}"))["TorrServer"]["Files"]
            except (ValueError,TypeError,KeyError): return []
        return f if isinstance(f,list) and len(f)<=4096 else []
    for name,fp in selections:
        matched=[]
        for t in rows:
            if not isinstance(t,dict) or t.get("stat")!=3: continue
            h=t.get("hash")
            if not isinstance(h,str) or not re.fullmatch("[0-9a-f]{40}|[0-9a-f]{64}",h): continue
            for f in files(t):
                if not isinstance(f,dict):continue
                idx=f.get("id"); path=f.get("path")
                if type(idx) is not int or not isinstance(path,str) or not path.lower().endswith(".mkv"):continue
                basename=path.replace("\\","/").rsplit("/",1)[-1]
                if basename==name and hashlib.sha256("\0".join((profile,h,str(idx))).encode()).hexdigest()==fp: matched.append((h,idx,name))
        if len(matched)>1:raise DiagnosticStop("OWNER_EVENT_AMBIGUOUS")
        if matched:
            h,idx,name=matched[0]
            doc=api("/torrents",{"action":"get","hash":h})
            if not isinstance(doc,dict) or doc.get("hash")!=h or doc.get("stat")!=3: raise DiagnosticStop("MEDIA_CHANGED")
            fs=files(doc)
            exact=[f for f in fs if isinstance(f,dict) and f.get("id")==idx and isinstance(f.get("path"),str) and f["path"].replace("\\","/").rsplit("/",1)[-1]==name]
            if len(exact)!=1 or type(exact[0].get("length")) is not int or exact[0]["length"]<=0: raise DiagnosticStop("FILE_SIZE_UNVERIFIED")
            return h,idx,exact[0]["length"],len(fs)==1
    raise DiagnosticStop("NO_WORKING_OWNER_EVENT_MATCH")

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
                for ident,data,_ in children(reader.payload(q,n)):
                    if ident!=0xAE:continue
                    f=fields(data)
                    lang=f.get(0x22B59D,f.get(0x22B59C,b"und")).decode("utf-8","replace").lower()
                    if number(f.get(0x83,b"\0"))==17 and f.get(0x86)==b"S_TEXT/UTF8" and lang in EN and number(f.get(0x55AA,b"\0"))==0 and number(f.get(0xB9,b"\1"))==1:
                        if 0x6D80 in f or 0x23314F in f or number(f.get(0x56AA,b"\0"))!=0:stop("TRACK_ENCODING_OR_TIMING_UNSUPPORTED")
                        tracks.append(number(f[0xD7]))
                if len(tracks)!=1:stop("EN_UTF8_TRACK_NOT_UNIQUE")
                track=tracks[0]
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
             readers_before=-1,readers_after=-1,torrent_data_delta=-1,loaded_before=-1,loaded_after=-1)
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
        h,idx,size,single=selected();row["identity"]="OWNER_EVENT_MATCH"
        before=snapshot(h);row.update(piece_bytes=before["piece"],readers_before=before["readers"],loaded_before=before["loaded"])
        rd=Reader(size,url=BASE+"/play/"+h+"/"+str(idx))
        c,m,clusters,state=scan(rd,120);after=snapshot(h)
        row.update(state=state,live_cues=len(c),first_ms=m.get(1,-1),fifty_ms=m.get(50,-1),one20_ms=m.get(120,-1),live_ms=rd.elapsed(),live_bytes=rd.bytes,requests=rd.requests,clusters=clusters,readers_after=after["readers"],loaded_after=after["loaded"])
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
