# EF-R05D read-only observation of resumed existing event; no provider or media range call.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import ast, hashlib, json, os, pathlib, re, time, sys
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler
class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self,*args): return None
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"
owner=root/"OwnerBridge"
out=dict(scope="UNVERIFIED",event="NONE",retry="NONE",mode="NONE",p4="NONE",layout="UNVERIFIED",cache="UNVERIFIED",header="UNKNOWN",tail="UNKNOWN",en=-1,index=-1,segments=-1,vi_committed=-1,pieces=-1,complete=-1,claims=0,dispatches=0,search_markers=0,reason="NONE",probe_track=0,probe_ordinal=-1,probe_warm=-1,probe_requests=0,probe_attempts=0,probe_success=0,probe_ms=0)
def read(p,cap):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return json.loads(p.read_bytes())
def emit():
    print(json.dumps(out,separators=(",",":"),ensure_ascii=True))
def request(base,route,body,cap):
    req=Request(base+route,data=json.dumps(body).encode("ascii"),headers={"Content-Type":"application/json","Cache-Control":"no-store"})
    with build_opener(ProxyHandler({}),NoRedirect()).open(req,timeout=3) as f:
        b=f.read(cap+1)
        if f.status!=200 or len(b)>cap:raise ValueError("API")
        return json.loads(b)
def main():
    health=read(owner/"agent-health.json",512)
    if health.get("schema")!="TTV-OWNER-AGENT-HEALTH-V1" or health.get("state")!="READY" or not 0<=time.time()-health["observed_utc_epoch"]<=30 or type(health["pid"]) is not int:return
    log=owner/"diagnostics"/"owner-full.log"
    if log.is_symlink() or not log.is_file():return
    with log.open("rb") as f:
        n=f.seek(0,2);offset=max(0,n-4194304);f.seek(offset);raw=f.read(4194304)
    if offset:raw=raw.partition(b"\n")[2]
    ls=raw.decode("utf-8","replace").splitlines()
    starts=[(i,int(m.group(1))) for i,l in enumerate(ls) if (m:=re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(health["pid"])+r" epoch=(\d{1,12})",l))]
    if not starts:return
    start,epoch=starts[-1];ls=ls[start+1:]
    dispatch=[i for i,l in enumerate(ls) if "OWNER_FULL_TRACE 'P3_SELECTION_ACCEPTED'" in l and "'status': 'DISPATCH'" in l]
    out["dispatches"]=len(dispatch)
    # Bind to an exact claim in the current Owner PID log, not event creation
    # time or a new TV tap. The installation preserved the existing event.
    claimed=set()
    for line in ls:
        if not line.startswith("OWNER_FULL_TRACE 'P2_EVENT_CLAIMED' "):continue
        try:
            ctx=ast.literal_eval(line.split(" ",2)[2])
            eid=ctx.get("event_id","")
            if re.fullmatch("[a-f0-9]{32}",eid):claimed.add(eid)
        except Exception:continue
    if not claimed:return
    # A PID-local claim is required for each candidate, including resumed events.
    hits=[]
    inbox=owner/"inbox"
    for p in inbox.glob("event-*"):
        if p.suffix not in (".json",".review",".blocked",".done"):continue
        try:
            e=read(p,8192);a=e.get("authorized_selection",{})
            if a.get("source_mode")!="embedded":continue
            eid=e.get("event_id","");fp=e.get("source_fingerprint","")
            # Exact opaque event selector supplied by the Owner; no raw media identifier in source.
            if not isinstance(eid,str) or hashlib.sha256(eid.encode("ascii")).hexdigest()!="de5385cdab6fb7b7b9bfbbac9b9c586479c74cf25c34be6137f7822daf6e257d":continue
            if eid not in claimed or e.get("schema")!="TTV-OWNER-VIDEO-EVENT-V4" or not re.fullmatch("[a-f0-9]{32}",eid) or p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{64}",fp):continue
            if not re.fullmatch("[a-f0-9]{40}|[a-f0-9]{64}",a.get("torrent_hash","")) or type(a.get("file_index")) is not int or not isinstance(a.get("server_id"),str):continue
            if hashlib.sha256("\0".join((a["server_id"],a["torrent_hash"],str(a["file_index"]))).encode()).hexdigest()!=fp:continue
            hits.append((p,e,a))
        except Exception:continue
    if len(hits)!=1:
        out["scope"]="NO_UNIQUE_MANUAL_EVENT" if not hits else "MULTIPLE_MANUAL_EVENTS"
        return
    p,e,a=hits[0];eid=e["event_id"];fp=e["source_fingerprint"];th=a["torrent_hash"];idx=a["file_index"]
    out["scope"]="UNIQUE_RECENT_MANUAL";out["mode"]="EMBEDDED"
    out["event"]={".json":"PENDING",".review":"REVIEW",".blocked":"BLOCKED",".done":"DONE"}[p.suffix]
    out["claims"]=sum("P2_EVENT_CLAIMED" in l and eid in l for l in ls)
    retry=inbox/("preprovider-retry-"+eid+".json")
    if (inbox/("claim-"+eid)).is_file() and p.suffix==".json":out["retry"]="CLAIMED"
    elif retry.is_file():
        rr=read(retry,256)
        schema=rr.get("schema","")
        out["retry"]="EMBEDDED" if "EMBEDDED" in schema else "PREPROVIDER"
    elif (inbox/("claim-"+eid)).is_file():out["retry"]="CLAIMED"
    allowed={"P4_ASSUMED_SOURCE_MISSING","P3_READY_NO_CURRENT_ACCEPTED_SOURCE","P4_PROGRESSIVE_FEED_BIND_FAILED","P4_ROLLING_CURRENT_TV_UNAVAILABLE","P4_ROLLING_TV_SESSION_CHANGED","P3_READY_CURRENT_MEDIA_OR_CONSENT_CHANGED","UNCLASSIFIED"}
    # P4/diagnostic log markers are attributable only if this is the sole claimed event in this PID log.
    relevant=ls if claimed=={eid} else []
    for l in relevant:
        for m in re.finditer(r"P4_ACTIVATE_REJECTED_([A-Z0-9_]{1,100})",l):
            out["p4"]=m.group(1) if m.group(1) in allowed else "OTHER"
        if "P4_ACTIVATE_HTTP_200" in l:out["p4"]="ACTIVATE_OK"
        if re.fullmatch(r"AUTO_EMBEDDED_CAPTURE_REASON=SMART_SEEK_[A-Z0-9_]{1,80}",l):out["reason"]=l.split("=",1)[1]
    # Session-tail count only, not proof of absence of every provider call.
    out["search_markers"]=sum("AUTO_EN_SOURCE=AGY_" in l or "AUTO_PROVIDER_DOWNLOAD=ATTEMPTED_ONCE" in l for l in relevant)
    folder=root/"subtitle-trials"/".embedded-en"/fp
    out["en"]=out["index"]=out["segments"]=out["vi_committed"]=0
    if folder.is_dir() and not folder.is_symlink():
        captures=[x for x in folder.glob("capture-*.json") if re.fullmatch(r"capture-\d{5}\.json",x.name)]
        if captures:
            c=read(max(captures,key=lambda x:x.name),16777216);pl=c["payload"]
            digest=hashlib.sha256(json.dumps(pl,sort_keys=True,ensure_ascii=False,separators=(",",":")).encode("utf-8")).hexdigest()
            if digest!=c["sha256"] or pl["schema"]!="TTV-EMBEDDED-EN-CAPTURE-V1" or pl["index"]["source_fingerprint"]!=fp:raise ValueError("CAPTURE")
            out["en"]=len(pl["cues"]);out["index"]=len(pl["index"]["points"])
            segs=[x for x in folder.glob("segment-*.json") if re.fullmatch(r"segment-\d{5}\.json",x.name)]
            out["segments"]=len(segs)
            for f in segs:
                q=read(f,8192)
                if q.get("schema")!="TTV-EMBEDDED-SEGMENT-V1" or not re.fullmatch("[a-f0-9]{64}",q.get("job","")):raise ValueError("SEGMENT")
                job=root/"P2"/"auto-lean120-state"/q["job"]
                # Count only committed batch files, not tentative provider replies.
                out["vi_committed"]+=len([b for b in job.glob("batch-*.json") if re.fullmatch(r"batch-\d{4}\.json",b.name)])
    policy=read(owner/"p3-p4-policy.json",32768)
    port=policy.get("torrserver_port")
    if type(port) is not int or not 1024<=port<=65535 or policy.get("profile_id")!=a["server_id"]:return
    base="http://127.0.0.1:"+str(port)
    doc=request(base,"/torrents",{"action":"get","hash":th},8388608)
    fs=doc.get("file_stats");total=doc.get("torrent_size")
    if doc.get("hash")!=th or not isinstance(fs,list) or not 0<len(fs)<=4096 or type(total) is not int:return
    rows=[f for f in fs if f.get("id")==idx]
    if len(rows)!=1:return
    f=rows[0];size=f.get("length");path=f.get("path")
    if not isinstance(path,str) or path.rsplit("/",1)[-1]!=e["selected_video_filename"] or type(size) is not int or not 0<size<=total:return
    if any(type(x.get("length")) is not int or x["length"]<0 for x in fs) or sum(x["length"] for x in fs)!=total or set(x["id"] for x in fs)!=set(range(1,len(fs)+1)):return
    out["layout"]="SINGLE" if len(fs)==1 else "MULTI"
    cache=request(base,"/cache",{"action":"get","hash":th},8388608)
    piece=cache.get("PiecesLength");count=cache.get("PiecesCount");pieces=cache.get("Pieces")
    if str(cache.get("Hash","")).lower()!=th or type(piece) is not int or not 0<piece<=67108864 or type(count) is not int or count!=(total+piece-1)//piece or not isinstance(pieces,dict):return
    if cache.get("Torrent",{}).get("hash")!=th or cache["Torrent"].get("torrent_size")!=total:return
    out["cache"]="METADATA_OK";out["pieces"]=count
    out["complete"]=sum(isinstance(x,dict) and x.get("Completed") is True for x in pieces.values())
    def warm(lo,hi):
        first=lo//piece;last=min(total-1,total-size+hi+1048575)//piece
        if last-first+1>len(pieces):return "COLD"
        return "WARM" if all(isinstance(pieces.get(str(i)),dict) and pieces[str(i)].get("Id")==i and pieces[str(i)].get("Completed") is True for i in range(first,last+1)) else "COLD"
    out["header"]=warm(0,min(size-1,262143))
    out["tail"]=warm(max(0,(size-1)//262144*262144),size-1)
    # One bounded diagnostic on the selected file only. Reuse installed parser;
    # do not save any capture, call translation, or invoke the event.
    if p.suffix!=".json" or not captures or out["en"]>=out["index"]:return
    module=owner/"app"/"poc"/"p2-sub-discovery"/"owner_embedded_smart_seek.py"
    raw=module.read_bytes().replace(b"\r\n",b"\n")
    if hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()!="4bcd1ba3a7719c716737fec9af39481349f7b6b4":return
    sys.path.insert(0,str(module.parent))
    import owner_embedded_smart_seek as smart
    from urllib.error import HTTPError, URLError
    from http.client import HTTPException
    import socket
    ix=dict(pl["index"]);ix["points"]=tuple(tuple(x) for x in ix["points"])
    index=smart.EmbeddedIndex(**ix)
    prior=smart.EmbeddedCapture(index,tuple(tuple(x) for x in pl["cues"]),"SMART_SEEK_RESTORED",0)
    found=smart._validate_capture(prior,fp,size)
    remaining=[i for i in range(len(index.points)) if i not in found]
    if not remaining:return
    readers=cache.get("Readers")
    if total==size and isinstance(readers,list) and len(readers)==1 and isinstance(readers[0],dict):
        pos=readers[0].get("Reader")
        if type(pos) is int and 0<=pos<count:
            remaining.sort(key=lambda i:(abs((index.segment+index.points[i][1])//piece-pos),i))
    out["probe_track"]=index.track
    out["probe_ordinal"]=remaining[0]
    out["probe_warm"]=int(warm((index.segment+index.points[remaining[0]][1])//65536*65536,min(size-1,(index.segment+index.points[remaining[0]][1])//65536*65536+65535))=="WARM")
    start=time.monotonic()
    def current_cache():
        c=request(base,"/cache",{"action":"get","hash":th},8388608)
        if smart.selected_file_layout(c["Torrent"],th,idx,path,size)!=total:raise smart.SmartSeekUnavailable("SMART_SEEK_MEDIA_CHANGED")
        return c
    def fetch(lo,hi):
        if out["probe_requests"]>=6 or time.monotonic()-start>20:raise smart.SmartSeekUnavailable("SMART_SEEK_PROBE_BUDGET")
        out["probe_requests"]+=1
        req=Request(base+"/play/"+th+"/"+str(idx),headers={"Range":f"bytes={lo}-{hi}","Connection":"close","Accept-Encoding":"identity","Cache-Control":"no-store"})
        try:
            with build_opener(ProxyHandler({}),NoRedirect()).open(req,timeout=4) as response:
                if response.status!=206 or response.headers.get("Content-Range")!=f"bytes {lo}-{hi}/{size}":raise smart.SmartSeekUnavailable("SMART_SEEK_PROBE_RANGE_MISMATCH")
                return response.read(hi-lo+1)
        except HTTPError as exc:raise smart.SmartSeekUnavailable("SMART_SEEK_PROBE_HTTP_"+str(exc.code)) from None
        except URLError as exc:
            raise smart.SmartSeekUnavailable("SMART_SEEK_PROBE_TIMEOUT" if isinstance(exc.reason,(TimeoutError,socket.timeout)) else "SMART_SEEK_PROBE_CONNECT") from None
        except TimeoutError:raise smart.SmartSeekUnavailable("SMART_SEEK_PROBE_TIMEOUT") from None
        except (OSError,HTTPException):raise smart.SmartSeekUnavailable("SMART_SEEK_PROBE_IO") from None
    rd=smart.WarmRangeReader(size=size,torrent_hash=th,source_fingerprint=fp,cache_fetch=current_cache,range_fetch=fetch,torrent_size=total,stream_buffer=smart.STREAM_BUFFER,direct_ranges=True)
    rd.deadline=start+20
    # First missing ordinal under the current production ordering, then one
    # different cluster with a warm header if available; no retries here.
    first=remaining[0];co=index.points[first][1]
    other=next((i for i in remaining[1:] if index.points[i][1]!=co and warm(index.segment+index.points[i][1],min(size-1,index.segment+index.points[i][1]+65535))=="WARM"),None)
    for i in [first]+([other] if other is not None else []):
        if out["probe_requests"]>=6 or time.monotonic()-start>20:break
        out["probe_attempts"]+=1
        try:
            smart._cue(rd,index,index.points[i],{})
        except smart.SmartSeekUnavailable as exc:
            if i==first:out["reason"]=exc.code if re.fullmatch("SMART_SEEK_[A-Z0-9_]{1,80}",exc.code) else "SMART_SEEK_PROBE_PARSER"
        else:
            out["probe_success"]+=1
            if i==first:out["reason"]="SMART_SEEK_PROBE_OK"
    out["probe_ms"]=round((time.monotonic()-start)*1000)
try:main()
except Exception:out["scope"]="PARTIAL_READ" if out["scope"]=="UNIQUE_RECENT_MANUAL" else "READ_ERROR"
emit()
'@
$lines=@(& py -3 -I -B -c $py 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'EMBEDDED_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$v|Add-Member -NotePropertyName nonce -NotePropertyValue $rq.nonce
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\embedded-live-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
