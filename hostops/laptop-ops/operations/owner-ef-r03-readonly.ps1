# Research only: existing Owner Laptop HostOps; no install, playback command or provider.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '^[0-9a-f]{32}$'){throw 'EF_R03_REQUEST_INVALID'}
$code=@'
import os, sys, re, json, time, hashlib, shutil, subprocess, tempfile, secrets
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

# Reuse exact LEAN120 checkpoint primitives from main 2135b0b67c06f34c33c23cf2f97b683d24206f1f.
def _json_bytes(value: object) -> bytes:
    return json.dumps(value, sort_keys=True, ensure_ascii=False,
                      separators=(",", ":")).encode("utf-8")


def _write_new_synced(path: Path, payload: bytes) -> None:
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(payload)
        f.flush()
        os.fsync(f.fileno())


def _commit_new(path: Path, data: bytes) -> None:
    """Never replace another artifact or a previously committed batch."""
    temporary = path.with_name(path.name + "." + secrets.token_hex(8) + ".tmp")
    try:
        _write_new_synced(temporary, data)
        # With the per-job exclusive lock, destination cannot be created by
        # another cooperative worker. Use hard link to enforce no-clobber even
        # against a second process; the same directory is one filesystem.
        os.link(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)



def load_prefix(folder,descriptor,rows,scale,target):
    # Research namespace only, never write or interpret LEAN120 translation batches.
    if not folder.is_dir():return [],{},0
    candidates=[]
    for path in folder.glob("prefix-*.json"):
        m=re.fullmatch(r"prefix-(\d{3})\.json",path.name)
        if m:candidates.append((int(m[1]),path))
    if not candidates:return [],{},0
    count,path=max(candidates,key=lambda x:x[0])
    if not 1<=count<=target or path.stat().st_size>2097152:raise DiagnosticStop("RESUME_CHECKPOINT_INVALID")
    try:
        doc=json.loads(path.read_bytes())
        payload=doc["payload"]
        if hashlib.sha256(_json_bytes(payload)).hexdigest()!=doc["sha256"]:raise ValueError()
        if payload["schema"]!="TTV-EF-EN-PREFIX-V1" or payload["source"]!=descriptor:raise ValueError()
        cues=payload["cues"];elapsed=payload["active_ms"];marks=payload["marks"]
        if not isinstance(cues,list) or len(cues)!=count or type(elapsed) is not int or elapsed<0:raise ValueError()
        for n,cue in enumerate(cues):
            if not isinstance(cue,list) or len(cue)!=3:raise ValueError()
            a,b,text=cue
            if type(a) is not int or type(b) is not int or a!=round(rows[n][0]*scale/1000000) or b<=a or not isinstance(text,str) or not text.strip() or len(text.encode("utf-8"))>65536:raise ValueError()
            if n and a<cues[n-1][0]:raise ValueError()
        required={str(n) for n in (1,50,120) if n<=count}
        if not isinstance(marks,dict) or set(marks)!=required or any(type(v) is not int or not 0<=v<=elapsed for v in marks.values()):raise ValueError()
        times={int(k):v for k,v in marks.items()}
        ordered=[times[n] for n in sorted(times)]
        if ordered!=sorted(ordered):raise ValueError()
        return [tuple(c) for c in cues],times,elapsed
    except (OSError,ValueError,TypeError,KeyError,UnicodeError):raise DiagnosticStop("RESUME_CHECKPOINT_INVALID") from None

def commit_prefix(folder,descriptor,cues,marks,elapsed):
    payload=dict(schema="TTV-EF-EN-PREFIX-V1",source=descriptor,cues=cues,marks={str(k):v for k,v in marks.items()},active_ms=elapsed)
    encoded=_json_bytes(dict(payload=payload,sha256=hashlib.sha256(_json_bytes(payload)).hexdigest()))
    if len(encoded)>2097152:raise DiagnosticStop("RESUME_CHECKPOINT_TOO_LARGE")
    try:
        folder.mkdir(mode=0o700,parents=True,exist_ok=True)
        _commit_new(folder/("prefix-%03d.json"%len(cues)),encoded)
    except OSError:raise DiagnosticStop("RESUME_CHECKPOINT_COMMIT_FAILED") from None

def contiguous(cues):
    n=0
    while n in cues:n+=1
    return n

def load_sparse(folder,descriptor,rows,scale,target):
    prefix,marks,elapsed=load_prefix(folder,descriptor,rows,scale,target)
    old=dict(enumerate(prefix))
    candidates=[]
    if folder.is_dir():
        for path in folder.glob("sparse-*.json"):
            m=re.fullmatch(r"sparse-(\d{3,4})\.json",path.name)
            if m:candidates.append((int(m[1]),path))
    if not candidates:return old,marks,elapsed
    count,path=max(candidates,key=lambda x:x[0])
    try:
        if not 1<=count<=target or path.stat().st_size>2097152:raise ValueError()
        doc=json.loads(path.read_bytes());payload=doc["payload"]
        if hashlib.sha256(_json_bytes(payload)).hexdigest()!=doc["sha256"] or payload["schema"]!="TTV-EF-EN-SPARSE-V1" or payload["source"]!=descriptor:raise ValueError()
        entries=payload["entries"];elapsed=payload["active_ms"];raw_marks=payload["marks"]
        if not isinstance(entries,list) or len(entries)!=count or type(elapsed) is not int or elapsed<0:raise ValueError()
        out={}
        for entry in entries:
            if not isinstance(entry,list) or len(entry)!=4:raise ValueError()
            n,a,b,txt=entry
            if type(n) is not int or not 0<=n<target or n in out or type(a) is not int or type(b) is not int or a!=round(rows[n][0]*scale/1000000) or a<0 or b<=a or not isinstance(txt,str) or not txt.strip() or len(txt.encode("utf-8"))>65536:raise ValueError()
            out[n]=(a,b,txt)
        if any(out.get(n)!=cue for n,cue in old.items()):raise ValueError()
        required={str(n) for n in (1,50,120) if n<=contiguous(out)}
        if not isinstance(raw_marks,dict) or set(raw_marks)!=required or any(type(v) is not int or not 0<=v<=elapsed for v in raw_marks.values()):raise ValueError()
        marks={int(k):v for k,v in raw_marks.items()}
        ordered=[marks[n] for n in sorted(marks)]
        if ordered!=sorted(ordered):raise ValueError()
        return out,marks,elapsed
    except (OSError,ValueError,TypeError,KeyError,UnicodeError):raise DiagnosticStop("RESUME_CHECKPOINT_INVALID") from None

def commit_sparse(folder,descriptor,cues,marks,elapsed):
    payload=dict(schema="TTV-EF-EN-SPARSE-V1",source=descriptor,entries=[[n,*cues[n]] for n in sorted(cues)],marks={str(k):v for k,v in marks.items()},active_ms=elapsed)
    encoded=_json_bytes(dict(payload=payload,sha256=hashlib.sha256(_json_bytes(payload)).hexdigest()))
    if len(encoded)>2097152:raise DiagnosticStop("RESUME_CHECKPOINT_TOO_LARGE")
    try:
        folder.mkdir(mode=0o700,parents=True,exist_ok=True)
        _commit_new(folder/("sparse-%03d.json"%len(cues)),encoded)
    except OSError:raise DiagnosticStop("RESUME_CHECKPOINT_COMMIT_FAILED") from None

class Reader:
    # One aligned read window; skip payload by element length, not by Cues.
    def __init__(self,size,url=None,file=None):
        self.size=size;self.url=url;self.file=file;self.at=-1;self.buf=b""
        self.bytes=0;self.requests=0;self.start=time.monotonic();self.deadline=self.start+40
        self.spans=set();self.window=65536 if url else WINDOW;self.cache_view=None;self.cache_hash=None;self.targeted=bool(url);self.index_guard=False;self.index_start=0;self.index_bytes=0;self.index_requests=0;self.cold_pieces=set();self.cold_payload=0;self.warm_payload=0;self.windows={};self.cache_refreshes=0;self.cache_hits=0
    def get(self,at,n):
        if at<0 or n<0 or at+n>self.size:raise DiagnosticStop("OUT_OF_RANGE")
        out=bytearray()
        while n:
            if time.monotonic()>self.deadline:raise DiagnosticStop("TIME_BUDGET")
            if not self.at<=at<self.at+len(self.buf):
                lo=at//self.window*self.window;hi=min(lo+self.window,self.size);length=hi-lo
                key=(lo,hi)
                if key in self.windows:
                    self.at=lo;self.buf=self.windows[key];self.cache_hits+=1
                else:
                    if self.bytes+length>16777216 or self.requests>=300:raise DiagnosticStop("TARGET_READ_BUDGET")
                    cold=False
                    if self.index_guard and time.monotonic()-self.index_start>30:raise DiagnosticStop("INDEX_TIME_BUDGET")
                    if self.url:self.require_warm_range(lo,hi-1)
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
                    if self.index_guard:
                        if cold:self.cold_payload+=len(data)
                        else:self.warm_payload+=len(data)
                    if len(data)!=length:raise DiagnosticStop("RANGE_SHORT_READ")
                    self.spans.add((lo,hi-1));self.at=lo;self.buf=data
                    # All returned media payload remains under the same 16 MiB budget.
                    self.windows[key]=data
            k=min(n,self.at+len(self.buf)-at)
            out.extend(self.buf[at-self.at:at-self.at+k]);at+=k;n-=k
        return bytes(out)
    def cache_status(self,lo,hi):
        if lo<0 or hi<lo or hi>=self.size:return "OUT_OF_RANGE"
        if self.file:return "READY"
        c=self.cache_view
        if c is None:return "UNVERIFIED"
        p=c.get("PiecesLength");count=c.get("PiecesCount");pieces=c.get("Pieces")
        if type(p) is not int or not 0<p<=67108864 or type(count) is not int or not isinstance(pieces,dict):return "UNVERIFIED"
        partial=False
        for i in range(lo//p,hi//p+1):
            if i>=count:return "UNVERIFIED"
            v=pieces.get(str(i))
            if v is None:return "MISS"
            if not isinstance(v,dict) or v.get("Id")!=i:return "UNVERIFIED"
            if v.get("Completed") is not True:partial=True
        return "PARTIAL" if partial else "READY"
    def require_warm_range(self,lo,hi):
        # A cache snapshot is not an atomic pin. Never knowingly request a cold piece.
        c=self.cache_view
        if not self.cache_hash or not isinstance(c,dict):raise DiagnosticStop("PIECE_MAPPING_UNVERIFIED")
        p=c.get("PiecesLength");count=c.get("PiecesCount")
        if type(p) is not int or not 0<p<=67108864 or type(count) is not int or count<1:raise DiagnosticStop("PIECE_MAPPING_UNVERIFIED")
        self.cache_refreshes+=1
        try:
            v=api("/cache",{"action":"get","hash":self.cache_hash},cap=8388608,timeout=2)
        except DiagnosticStop:raise DiagnosticStop("WARM_CACHE_REFRESH_FAILED") from None
        if not isinstance(v,dict) or str(v.get("Hash","")).lower()!=self.cache_hash.lower() or v.get("PiecesLength")!=p or v.get("PiecesCount")!=count or not isinstance(v.get("Pieces"),dict):raise DiagnosticStop("WARM_CACHE_MAPPING_CHANGED")
        self.cache_view=v
        if self.cache_status(lo,hi)!="READY":raise DiagnosticStop("WARM_TARGET_NOT_CACHED")
        if time.monotonic()>self.deadline:raise DiagnosticStop("TIME_BUDGET")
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
    track_ids=[];data={};marks={};clusters=0;scale=1000000;state="NOT_RUN";segment=0;cue_at=None
    reader.track_diag=dict(en_tracks=0,en_utf8_tracks=0,en_text_other=0,en_forced=0,en_eligible=0,en_default=0,track_choice="NOT_RUN",sub_tracks=0,sub_utf8=0,sub_other_text=0,sub_bitmap=0,sub_unknown_lang=0,sub_default_lang=0,en_name_only=0,sub_langs="NONE",method="NOT_RUN",cue_cache="NOT_CHECKED",indexed_state="NOT_RUN",indexed_a=0,indexed_b=0,index_entries_a=0,index_entries_b=0,cluster_first_ms=-1,cluster_last_ms=-1,cluster_complete_ms=-1,track_a_cues=0,track_b_cues=0,track_a_first_ms=-1,track_a_50_ms=-1,track_a_120_ms=-1,track_b_first_ms=-1,track_b_50_ms=-1,track_b_120_ms=-1,track_a_first_pts_ms=-1,track_b_first_pts_ms=-1,index_payload_bytes=0,index_requests=0,cold_pieces=0,cold_piece_nominal=0,cold_payload_bytes=0,warm_payload_bytes=0,cache_refreshes=0,window_hits=0,target_last_pts_ms=-1,target_missing_relative=0,target_duplicate_points=0,target_unique_index_points=0,target_kind="NOT_RUN",index_first_ms=-1,resume_loaded=0,resume_new=0,resume_saved=0,resume_active_ms=0,resume_first_ms=-1,resume_50_ms=-1,resume_120_ms=-1,resume_next_index=1,checkpoint_state="NOT_RUN",sparse_total=0,sparse_prefix=0,sparse_holes=0,sparse_skipped=0,sparse_last_ordinal=0,sparse_first_missing=1,sparse_ready_50=0,sparse_ready_120=0,sparse_first_capture_ms=-1,map_points=0,map_warm=0,map_partial=0,map_missing=0,map_unknown=0,map_first_ms=-1,map_last_ms=-1,map_runs=0,map_longest=0,map_longest_start_ms=-1,map_longest_end_ms=-1,map_first120_warm=0,map_reader_piece=-1,map_reader_start=-1,map_reader_end=-1,map_reader_before_ms=-1,map_reader_after_ms=-1,map_reader_near_warm=0,map_snapshot_ms=-1,map_attempted=0,map_capture_first_ms=-1,map_capture_last_ms=-1,map_saved_longest=0,map_saved_start_ms=-1,map_saved_end_ms=-1,map_ready_region50=0,map_ready_region120=0)
    diag=reader.track_diag
    def stop(code):raise DiagnosticStop(code)
    def boundary(q,n,end):
        if n is None or q+n>end:stop("ELEMENT_SIZE_UNSUPPORTED")
        return q+n
    def block(q,n):
        raw=reader.get(q,min(n,12));tr,w=vint(raw,0,size=True)
        if tr not in track_ids:return None
        if n<w+3 or n>65536:stop("BLOCK_SIZE_INVALID")
        raw=reader.get(q,n)
        if raw[w+2]&6:stop("LACING_UNSUPPORTED")
        return tr,int.from_bytes(raw[w:w+2],"big",signed=True),raw[w+3:].decode("utf-8","strict").replace("\r\n","\n")
    def group(q,end):
        payload=None;duration=None
        while q<end:
            bid,bq,bn=reader.header(q);be=boundary(bq,bn,end)
            if bid==0xA1:payload=block(bq,bn)
            elif bid==0x9B:duration=number(reader.payload(bq,bn,8))
            q=be
        return payload,duration
    def add(payload,duration,stamp):
        if payload is None:return
        tr,rel,txt=payload
        if len(data[tr])>=target:return
        if stamp is None or duration is None or duration<=0:stop("CUE_DURATION_OR_TIME_UNVERIFIED")
        a=round((stamp+rel)*scale/1000000);b=round((stamp+rel+duration)*scale/1000000)
        if a<0 or b<=a or not txt.strip():stop("CUE_INVALID")
        if data[tr] and a<data[tr][-1][0]:stop("CUE_ORDER_UNVERIFIED")
        data[tr].append((a,b,txt))
        n=len(data[tr])
        if n in (1,50,120):marks[tr][n]=reader.elapsed()
    def done():return bool(track_ids) and all(len(data[t])>=target for t in track_ids)
    def finish(state):
        reader.track_results=[data[t] for t in track_ids]
        diag["cold_pieces"]=len(reader.cold_pieces)
        diag["cold_piece_nominal"]=len(reader.cold_pieces)*reader.cache_view["PiecesLength"] if reader.cache_view and type(reader.cache_view.get("PiecesLength")) is int else 0
        diag["cold_payload_bytes"]=reader.cold_payload;diag["warm_payload_bytes"]=reader.warm_payload
        diag["cache_refreshes"]=reader.cache_refreshes;diag["window_hits"]=reader.cache_hits
        for j,t in enumerate(track_ids):
            name="track_a" if j==0 else "track_b"
            diag[name+"_cues"]=len(data[t])
            for n,suffix in ((1,"first_ms"),(50,"50_ms"),(120,"120_ms")):diag[name+"_"+suffix]=marks[t].get(n,-1)
            diag[name+"_first_pts_ms"]=data[t][0][0] if data[t] else -1
        if not track_ids:return [],{},clusters,state
        best=max(track_ids,key=lambda t:len(data[t]))
        return data[best],marks[best],clusters,state
    def index_attempt():
        # A selected Track B index prefix, not a guarantee of full subtitle coverage.
        if cue_at is None:return "NO_SEEKHEAD_CUES"
        if len(track_ids)!=2:return "EXPECTED_TWO_EN_TRACKS"
        t=track_ids[1];diag["target_kind"]="TRACK_B_SAMPLE"
        diag["method"]="PLAYBACK_CACHE_MAP"
        diag["cue_cache"]=reader.cache_status(cue_at,min(cue_at+11,reader.size-1))
        if diag["cue_cache"]!="READY":return "WARM_CUES_NOT_CACHED"
        reader.index_guard=True;reader.index_start=time.monotonic();reader.index_bytes=reader.bytes;reader.index_requests=reader.requests
        reader.window=65536
        folder=None;descriptor=None;previous=0;prior_ms=0;prior_marks={};checkpoint_valid=False;captured={};merged={};skipped=0
        try:
            eid,q,n=reader.header(cue_at)
            if eid!=0x1C53BB6B or n is None or not 0<n<=2097152:stop("INDEX_INVALID_OR_LARGE")
            # Guard applies to every actual new range, including the index body.
            raw=reader.get(q,n);entries={tr:[] for tr in track_ids}
            for ident,point,_ in children(raw):
                if ident!=0xBB:continue
                f=fields(point)
                if 0xB3 not in f:continue
                ct=number(f[0xB3])
                for sub,body,_ in children(point):
                    if sub!=0xB7:continue
                    v=fields(body);tr=number(v.get(0xF7,b"\0"))
                    if tr in entries and 0xF1 in v:
                        entries[tr].append((ct,number(v[0xF1]),number(v[0xF0]) if 0xF0 in v else None))
            for j,tr in enumerate(track_ids):diag["index_entries_a" if j==0 else "index_entries_b"]=len(entries[tr])
            rows=sorted(entries[t],key=lambda e:(e[0],e[1],-1 if e[2] is None else e[2]))
            if not rows:stop("INDEX_NO_TARGET_POINTS")
            if reader.url and (len(entries[track_ids[0]])!=929 or len(rows)!=1400):stop("WHALEFALL_INDEX_CHANGED")
            diag["target_missing_relative"]=sum(rel is None for _,_,rel in rows)
            diag["target_duplicate_points"]=len(rows)-len(set(rows))
            diag["target_unique_index_points"]=len(set(rows))
            rows=list(dict.fromkeys(rows))
            if len(rows)<target:stop("INDEX_TARGET_TOO_SHORT")
            if reader.url:
                if not reader.cache_hash or type(reader.file_index) is not int:stop("RESUME_MEDIA_IDENTITY_UNVERIFIED")
                descriptor=dict(hash=reader.cache_hash.lower(),file_index=reader.file_index,size=reader.size,track=t,scale=scale,segment=segment,index_sha256=hashlib.sha256(raw).hexdigest())
                key=hashlib.sha256(_json_bytes(descriptor)).hexdigest()
                folder=Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"/"Diagnostics"/"EF-R03-EN"/key
                captured,prior_marks,prior_ms=load_sparse(folder,descriptor,rows,scale,target)
                merged=dict(prior_marks);previous=len(captured);checkpoint_valid=True
                diag["resume_loaded"]=previous;diag["resume_saved"]=previous
                diag["checkpoint_state"]="REUSED" if previous else "EMPTY"
                if previous>=target:return "TARGET_REACHED"
            # One fresh complete map, then retain R03F per-range warm checks.
            c=reader.cache_view
            p=c.get("PiecesLength");count=c.get("PiecesCount")
            fresh=api("/cache",{"action":"get","hash":reader.cache_hash},cap=8388608,timeout=2)
            if not isinstance(fresh,dict) or str(fresh.get("Hash","")).lower()!=reader.cache_hash.lower() or fresh.get("PiecesLength")!=p or fresh.get("PiecesCount")!=count or not isinstance(fresh.get("Pieces"),dict):stop("MAP_CACHE_UNVERIFIED")
            reader.cache_view=fresh
            diag["map_snapshot_ms"]=reader.elapsed()
            if type(p) is not int or p<=0 or type(count) is not int or count<=0:stop("MAP_PIECE_MAPPING_INVALID")
            def pts(n):return round(rows[n][0]*scale/1000000)
            def runs(ids):
                out=[]
                for n in sorted(ids):
                    if out and n==out[-1][-1]+1:out[-1].append(n)
                    else:out.append([n])
                return out
            def range_status(lo,hi):
                if lo<0 or hi<lo or hi>=reader.size:return "UNVERIFIED"
                lo=lo//65536*65536
                hi=min(reader.size-1,(hi//65536+1)*65536-1)
                return reader.cache_status(lo,hi)
            ready=[];partial=missing=unknown=0
            for ordinal,(ct,co,rel) in enumerate(rows[:target]):
                if rel is None or segment+co<segment or segment+co+12+rel>=reader.size:
                    unknown+=1;continue
                at=segment+co;lo=at+5+rel;hi=at+12+rel
                statuses=(range_status(at,min(reader.size-1,at+65535)),range_status(lo,min(reader.size-1,hi+65535)))
                if any(s not in ("READY","MISS","PARTIAL") for s in statuses):unknown+=1
                elif "MISS" in statuses:missing+=1
                elif "PARTIAL" in statuses:partial+=1
                else:ready.append(ordinal)
            diag.update(map_points=target,map_warm=len(ready),map_partial=partial,map_missing=missing,map_unknown=unknown,map_first120_warm=sum(n<120 for n in ready))
            intervals=runs(ready)
            diag["map_runs"]=len(intervals)
            if ready:
                longest=max(intervals,key=len)
                diag.update(map_first_ms=pts(ready[0]),map_last_ms=pts(ready[-1]),map_longest=len(longest),map_longest_start_ms=pts(longest[0]),map_longest_end_ms=pts(longest[-1]))
            # Reader is a piece index, not a native player time. Use only unique
            # reader and monotonic Cues cluster offsets for a timeline bracket.
            readers=fresh.get("Readers");rp=None
            if isinstance(readers,list) and len(readers)==1 and isinstance(readers[0],dict):
                v=readers[0];a0,b0,r0=v.get("Start"),v.get("End"),v.get("Reader")
                if all(type(x) is int for x in (a0,b0,r0)) and 0<=a0<=r0<count and r0<=b0<=count:
                    rp=r0;diag.update(map_reader_piece=rp,map_reader_start=a0,map_reader_end=b0)
                    offsets=[segment+co for _,co,_ in rows[:target]]
                    if offsets==sorted(offsets):
                        before=[n for n,x in enumerate(offsets) if x<rp*p]
                        after=[n for n,x in enumerate(offsets) if x>=(rp+1)*p]
                        if before:diag["map_reader_before_ms"]=pts(before[-1])
                        if after:diag["map_reader_after_ms"]=pts(after[0])
                    diag["map_reader_near_warm"]=sum(a0<=(segment+rows[n][1])//p<=b0 for n in ready)
            # Start with missing first 120 when ready; remaining ready cues
            # prioritized by reader distance, otherwise chronological.
            order=sorted(ready,key=lambda n:(n>=120,abs((segment+rows[n][1])//p-rp) if rp is not None and n>=120 else n,n))
            skipped=target-len(ready)
            cluster_headers={}
            for ordinal in order:
                if ordinal in captured:continue
                if len(captured)-previous>=120:break
                diag["map_attempted"]+=1
                ct,co,rel=rows[ordinal]
                # Only cache absence is skippable. Structural, mapping, time and
                # HTTP errors stop the operation; do not silently treat as holes.
                try:
                    if rel is None:stop("INDEX_RELATIVE_POSITION_MISSING")
                    if co in cluster_headers:cq,ce,stamp=cluster_headers[co]
                    else:
                        cid,cq,cn=reader.header(segment+co)
                        if cid!=0x1F43B675:stop("INDEX_CLUSTER_INVALID")
                        ce=boundary(cq,cn,reader.size);p=cq;stamp=None
                        for _ in range(16):
                            if p>=ce:break
                            bid,bq,bn=reader.header(p);be=boundary(bq,bn,ce)
                            if bid==0xE7:stamp=number(reader.payload(bq,bn,8));break
                            p=be
                        if stamp is None:stop("INDEX_TIMESTAMP_MISSING")
                        cluster_headers[co]=(cq,ce,stamp)
                    p=cq+rel
                    if p<cq or p>=ce:stop("INDEX_RELATIVE_INVALID")
                    bid,bq,bn=reader.header(p);be=boundary(bq,bn,ce)
                    if bid!=0xA0:stop("INDEX_BLOCKGROUP_REQUIRED")
                    payload,duration=group(bq,be)
                    if payload is None or payload[0]!=t or stamp+payload[1]!=ct:stop("INDEX_BLOCK_MISMATCH")
                    if duration is None or duration<=0:stop("CUE_DURATION_OR_TIME_UNVERIFIED")
                    tr,rel_time,txt=payload
                    a=round((stamp+rel_time)*scale/1000000);b=round((stamp+rel_time+duration)*scale/1000000)
                    if a<0 or b<=a or not txt.strip():stop("CUE_INVALID")
                    captured[ordinal]=(a,b,txt)
                    ms=reader.elapsed()
                    if diag["sparse_first_capture_ms"]<0:diag["sparse_first_capture_ms"]=ms
                    prefix_count=contiguous(captured)
                    for n in (1,50,120):
                        if n<=prefix_count and n not in merged:
                            marks[t][n]=ms;merged[n]=prior_ms+ms
                except DiagnosticStop as e:
                    if e.code!="WARM_TARGET_NOT_CACHED":raise
                    skipped+=1
            return "TARGET_REACHED" if len(captured)==target else "PLAYBACK_MAP_PARTIAL"
        except DiagnosticStop as e:return e.code
        except (ValueError,TypeError,KeyError,UnicodeError):return "INDEX_UNSUPPORTED"
        finally:
            prefix_count=contiguous(captured)
            # Existing downstream diagnostics see only the contiguous prefix,
            # not a concatenation of separated dialogue segments.
            data[t]=[captured[n] for n in range(prefix_count)]
            diag.update(sparse_total=len(captured),sparse_prefix=prefix_count,sparse_holes=target-len(captured),sparse_skipped=skipped,sparse_last_ordinal=max(captured,default=-1)+1,sparse_first_missing=prefix_count+1 if prefix_count<target else 0,sparse_ready_50=int(prefix_count>=50),sparse_ready_120=int(prefix_count>=120))
            if captured:
                diag["target_last_pts_ms"]=captured[max(captured)][0]
                diag["map_capture_first_ms"]=captured[min(captured)][0]
                diag["map_capture_last_ms"]=captured[max(captured)][0]
                segments=[]
                for ordinal in sorted(captured):
                    if segments and ordinal==segments[-1][-1]+1:segments[-1].append(ordinal)
                    else:segments.append([ordinal])
                best=max(segments,key=len)
                diag.update(map_saved_longest=len(best),map_saved_start_ms=captured[best[0]][0],map_saved_end_ms=captured[best[-1]][0],map_ready_region50=int(len(best)>=50),map_ready_region120=int(len(best)>=120))
            diag["resume_new"]=len(captured)-previous if checkpoint_valid else 0
            if checkpoint_valid:
                elapsed=prior_ms+reader.elapsed()
                diag.update(resume_active_ms=elapsed,resume_first_ms=merged.get(1,-1),resume_50_ms=merged.get(50,-1),resume_120_ms=merged.get(120,-1),resume_next_index=prefix_count+1)
                if len(captured)>previous:
                    commit_sparse(folder,descriptor,captured,merged,elapsed)
                    diag["resume_saved"]=len(captured);diag["checkpoint_state"]="COMMITTED"
            diag["indexed_a"]=len(data[track_ids[0]]) if track_ids else 0
            diag["indexed_b"]=len(data[t])
            diag["index_payload_bytes"]=reader.bytes-reader.index_bytes
            diag["index_requests"]=reader.requests-reader.index_requests
            reader.index_guard=False
    try:
        eid,q,n=reader.header(0)
        if eid!=0x1A45DFA3:stop("NOT_MATROSKA")
        pos=boundary(q,n,reader.size);eid,q,n=reader.header(pos)
        if eid!=0x18538067:stop("SEGMENT_INVALID")
        end=reader.size if n is None else boundary(q,n,reader.size);segment=q;pos=q
        diag["method"]="PLAYBACK_CACHE_MAP"
        tried=False
        while pos<end:
            eid,q,n=reader.header(pos);nxt=boundary(q,n,end)
            if eid==0x114D9B74:
                for ident,entry,_ in children(reader.payload(q,n)):
                    if ident!=0x4DBB:continue
                    f=fields(entry)
                    if number(f.get(0x53AB,b"\0"))==0x1C53BB6B and 0x53AC in f:cue_at=segment+number(f[0x53AC])
            elif eid==0x1549A966:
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
                pool=sorted(tracks,key=lambda t:(t[3],t[2],not t[1],t[0]))[:2]
                track_ids=[t[0] for t in pool]
                if len(set(track_ids))!=len(track_ids):stop("TRACK_NUMBER_DUPLICATE")
                data={t:[] for t in track_ids};marks={t:{} for t in track_ids}
                diag["track_choice"]="DUAL_SAMPLE" if len(track_ids)==2 else "UNIQUE_ELIGIBLE"
                if reader.targeted and cue_at is not None:
                    diag["indexed_state"]=index_attempt()
                    return finish(diag["indexed_state"])
            elif eid==0x1F43B675:
                if not track_ids:stop("TRACKS_NOT_BEFORE_CLUSTER")
                if reader.targeted:
                    diag["indexed_state"]=index_attempt()
                    return finish(diag["indexed_state"])
                clusters+=1;cp=q;stamp=None
                while cp<nxt:
                    cid,cq,cn=reader.header(cp);ce=boundary(cq,cn,nxt)
                    if cid==0xE7:
                        stamp=number(reader.payload(cq,cn,8));ms=round(stamp*scale/1000000)
                        if diag["cluster_first_ms"]<0:diag["cluster_first_ms"]=ms
                        diag["cluster_last_ms"]=ms
                    elif cid==0xA3:
                        payload=block(cq,cn)
                        if payload is not None and len(data[payload[0]])<target:stop("SIMPLEBLOCK_DURATION_UNVERIFIED")
                    elif cid==0xA0:
                        payload,duration=group(cq,ce);add(payload,duration,stamp)
                        if done():return finish("TARGET_REACHED")
                    cp=ce
                if stamp is not None:diag["cluster_complete_ms"]=round(stamp*scale/1000000)
            pos=nxt
        state="EOF_COMPLETE"
    except DiagnosticStop as e:
        state=e.code
        if state.startswith("RESUME_CHECKPOINT"):diag["checkpoint_state"]=state
    except (ValueError,KeyError,TypeError,UnicodeError):state="PARSER_UNSUPPORTED"
    return finish(state)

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
             en_tracks=0,en_utf8_tracks=0,en_text_other=0,en_forced=0,en_eligible=0,en_default=0,track_choice="NOT_RUN",sub_tracks=0,sub_utf8=0,sub_other_text=0,sub_bitmap=0,sub_unknown_lang=0,sub_default_lang=0,en_name_only=0,sub_langs="NONE",ffp_state="NOT_RUN",ffp_sub_tracks=-1,ffp_en_tracks=-1,ffp_en_text=-1,ffp_en_bitmap=-1,fixture_b_cues=0,method="NOT_RUN",cue_cache="NOT_CHECKED",indexed_state="NOT_RUN",indexed_a=0,indexed_b=0,index_entries_a=0,index_entries_b=0,cluster_first_ms=-1,cluster_last_ms=-1,cluster_complete_ms=-1,track_a_cues=0,track_b_cues=0,track_a_first_ms=-1,track_a_50_ms=-1,track_a_120_ms=-1,track_b_first_ms=-1,track_b_50_ms=-1,track_b_120_ms=-1,track_a_first_pts_ms=-1,track_b_first_pts_ms=-1,index_payload_bytes=0,index_requests=0,cold_pieces=0,cold_piece_nominal=0,cold_payload_bytes=0,warm_payload_bytes=0,cache_refreshes=0,window_hits=0,target_last_pts_ms=-1,target_missing_relative=0,target_duplicate_points=0,target_unique_index_points=0,target_kind="NOT_RUN",index_first_ms=-1,resume_loaded=0,resume_new=0,resume_saved=0,resume_active_ms=0,resume_first_ms=-1,resume_50_ms=-1,resume_120_ms=-1,resume_next_index=1,checkpoint_state="NOT_RUN",sparse_total=0,sparse_prefix=0,sparse_holes=0,sparse_skipped=0,sparse_last_ordinal=0,sparse_first_missing=1,sparse_ready_50=0,sparse_ready_120=0,sparse_first_capture_ms=-1,map_points=0,map_warm=0,map_partial=0,map_missing=0,map_unknown=0,map_first_ms=-1,map_last_ms=-1,map_runs=0,map_longest=0,map_longest_start_ms=-1,map_longest_end_ms=-1,map_first120_warm=0,map_reader_piece=-1,map_reader_start=-1,map_reader_end=-1,map_reader_before_ms=-1,map_reader_after_ms=-1,map_reader_near_warm=0,map_snapshot_ms=-1,map_attempted=0,map_capture_first_ms=-1,map_capture_last_ms=-1,map_saved_longest=0,map_saved_start_ms=-1,map_saved_end_ms=-1,map_ready_region50=0,map_ready_region120=0)
    try:
        row["fixture"]="REUSED_R03H_NOT_REPEATED"
        h,idx,size,single=selected();row["identity"]="HUMAN_WHALEFALL_METADATA_MATCH"
        before=snapshot(h);row.update(piece_bytes=before["piece"],readers_before=before["readers"],loaded_before=before["loaded"])
        rd=Reader(size,url=BASE+"/play/"+h+"/"+str(idx));rd.file_index=idx
        if single:
            rd.cache_hash=h
            try:
                v=api("/cache",{"action":"get","hash":h},cap=8388608)
                if isinstance(v,dict) and str(v.get("Hash","")).lower()==h.lower():rd.cache_view=v
            except DiagnosticStop:pass
        if rd.cache_view is None:raise DiagnosticStop("PIECE_MAPPING_UNVERIFIED")
        c,m,clusters,state=scan(rd,1400);parse_ms=rd.elapsed();row.update(rd.track_diag);after=snapshot(h)
        row.update(state=state,live_cues=len(c),first_ms=m.get(1,-1),fifty_ms=m.get(50,-1),one20_ms=m.get(120,-1),live_ms=parse_ms,live_bytes=rd.bytes,requests=rd.requests,clusters=clusters,readers_after=after["readers"],loaded_after=after["loaded"])
        if before["data"]>=0 and after["data"]>=before["data"]:row["torrent_data_delta"]=after["data"]-before["data"]
        if single and before["piece"]>0:
            piece=before["piece"];row["piece_addresses"]=len({i for a,b in rd.spans for i in range(a//piece,b//piece+1)}) if piece>=16384 else -1
    except DiagnosticStop as e:row["state"]=e.code
    except (OSError,ValueError,TypeError,KeyError,subprocess.TimeoutExpired) as e:row["state"]="LOCAL_"+type(e).__name__.upper()
    return row
print(json.dumps(result(),separators=(",",":"),ensure_ascii=True))

'@
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('ttv-ef-r03-'+$request.nonce+'.py')
try {
    [IO.File]::WriteAllText($tmp,$code,[Text.UTF8Encoding]::new($false))
    $rows=@(& py -3 -I -B $tmp 2>$null)
    if($LASTEXITCODE -ne 0 -or $rows.Count -ne 1){throw 'EF_R03_PYTHON_FAILED'}
} finally {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}
$row=[string]$rows[0]|ConvertFrom-Json
$record=[ordered]@{schema='TTV-EF-R03-V1';nonce=[string]$request.nonce}
foreach($p in $row.PSObject.Properties){$record[$p.Name]=$p.Value}
$dest=Join-Path $spool ('Receipts\ef-r03-'+$request.nonce+'.json')
$payload=[Text.UTF8Encoding]::new($false).GetBytes(($record|ConvertTo-Json -Compress))
if($payload.Length -gt 8192 -or (Test-Path -LiteralPath $dest)){throw 'EF_R03_RECEIPT_INVALID'}
[IO.File]::WriteAllBytes($dest+'.tmp',$payload)
[IO.File]::Move($dest+'.tmp',$dest)
Write-Output 'EF_R03_PRIVATE_RECEIPT_WRITTEN'
