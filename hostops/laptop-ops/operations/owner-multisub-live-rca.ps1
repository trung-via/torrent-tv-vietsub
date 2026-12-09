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
out=dict(health="UNVERIFIED",modules=0,event="NONE",mode="NONE",age=-1,claim=0,reason="NONE",capture="NONE",trace="NONE",source_cues=-1,vi_cues=-1,steps=[],snapshots=[],segments=[],p4_200=0,p4_session_200=0,voice_status=0,cache_state="NOT_READ",event_trace_count=0,elapsed_ms=-1,active_jobs=0,first_commit_ms=-1,first_capture_ms=-1,latest_end_ms=-1,first_end_ms=-1,clear_count=0,index_points=0,block_type="NONE",block_code="NONE",block_site="NONE",handoff="NOT_RUN",pending_count=0,ocr_blank_lines=0,ocr_cr_count=0,ocr_arrow_count=0)

def read(p,cap=8192):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return json.loads(p.read_bytes())
class NR(HTTPRedirectHandler):
    def redirect_request(self,*args):return None
def main():
    recipe=[["p2-sub-discovery/owner_bitmap_ocr.py","acef15a160e4038c38fede8e5601abe2f87f5291"],["p2-sub-discovery/owner_embedded_smart_seek.py","c99d3e155d33f6d13bfde8e1dd8b7266b277a6ae"],["p2-sub-discovery/owner_r2_progressive_registry.py","62995bb731212375a82700515e31e4f2ac42d299"],["p2-sub-discovery/dual_subtitle_catalog.py","f740302f8f1e33e5f710c2c4555d4b4d18ecffae"],["p2-sub-discovery/owner_torrserver_embedded_en.py","59dff8ba4e1d7b605aff9da3c7e04e4bedcc45b4"]]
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
            # Only the actual Cunk session after the successful G1-MULTI installation.
            tokens=re.findall(r"[a-z0-9]+",str(e.get("selected_video_filename","")).lower())
            if "cunk" not in tokens or p.stat().st_ctime<1796825764:continue
            if not re.fullmatch("[a-f0-9]{40}|[a-f0-9]{64}",a.get("torrent_hash","")) or type(a.get("file_index")) is not int or not 0<=a["file_index"]<4096:continue
            if hashlib.sha256("\0".join((a["server_id"],a["torrent_hash"].lower(),str(a["file_index"]))).encode()).hexdigest()!=fp:continue
            hits.append((p.stat().st_mtime,p,e,a))
        except Exception:continue
    if not hits:return
    t,p,e,a=max(hits,key=lambda x:x[1].stat().st_ctime);eid=e["event_id"];fp=e["source_fingerprint"];session=e.get("tv_session_id")
    out.update(event={".json":"PENDING",".blocked":"BLOCKED",".review":"REVIEW",".done":"DONE"}[p.suffix],mode=a["source_mode"].upper(),age=max(0,round(time.time()-t)),claim=int((p.parent/("claim-"+eid)).exists()))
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
    # Extract only controlled exception type/code and Python function, no raw messages.
    for i,line in enumerate(ls):
        if not line.startswith("OWNER_FULL_TRACE 'P2_EVENT_BLOCKED' "):continue
        try:
            ctx=ast.literal_eval(line.split(" ",2)[2])
            if ctx.get("event_id")!=eid:continue
            for z in ls[i+1:i+100]:
                if z.startswith("OWNER_FULL_TRACE "):break
                loc=re.search(r'File "[^"]+[/\\]([A-Za-z_][A-Za-z0-9_]*\.py)", line (\d+), in ([A-Za-z_][A-Za-z0-9_]*)$',z.strip())
                if loc:out["block_site"]=(loc.group(1).replace(".py","")+"_"+loc.group(2)+"_"+loc.group(3)).upper()[:100]
                m=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*\.)?([A-Za-z_][A-Za-z0-9_]*):(?: (.*))?",z.strip())
                if m:
                    typ=m.group(1)
                    if typ.endswith(("Error","Unavailable","Rejected","Exception")):
                        out["block_type"]=typ.upper()
                        msg=m.group(2) or ""
                        out["block_code"]=msg if re.fullmatch(r"[A-Z][A-Z0-9_]{2,100}",msg) else "MESSAGE_NOT_CODE"
        except Exception:continue
    # Aggregate trace from exact event; do not emit text, identities or paths.
    prev=None
    first_event_stat=p.stat()
    event_birth=first_event_stat.st_ctime
    out["elapsed_ms"]=max(0,round((time.time()-event_birth)*1000))
    for line in ls:
        if not line.startswith("OWNER_FULL_TRACE "):continue
        try:
            k,ctx=line.split(" ",2)[1:]
            v=ast.literal_eval(ctx)
            if k=="'P4_DELIVERY_STATUS'" and v.get("code")=="P4_REVISION_HTTP_200":
                out["p4_200"]+=1
                if v.get("tv_session_id")==session:out["p4_session_200"]+=1
            if v.get("event_id")!=eid or v.get("source_fingerprint",fp)!=fp or v.get("tv_session_id",session)!=session:continue
            if k=="'P2_EMBEDDED_CAPTURE'":
                prev=v
            if k=="'P2_EVENT_CLAIMED'":out["event_trace_count"]+=1
            if k=="'P2_EMBEDDED_STEP_TIMING'" and prev is not None:
                rr=prev.get("reason","UNKNOWN")
                if not re.fullmatch("[A-Z0-9_]{1,100}",rr):rr="UNKNOWN"
                out["steps"].append([int(prev.get("en",0)),int(prev.get("vi",0)),int(v["capture_ms"]),int(v.get("translate_ms") or 0),int(v.get("new_en",0)),int(bool(v.get("progress_retry"))),rr])
                prev=None
        except Exception:continue
    # Checkpoint commit times relative to original Windows event creation time.
    cache=root.parent/"subtitle-trials"
    # Resolve exact current film's text or bitmap cache, never unrelated cached films.
    candidates=[("TEXT_EN",fp),("TEXT_MULTI",hashlib.sha256(("TTV-MANUAL-EMBEDDED-MULTI-V1:"+fp).encode("ascii")).hexdigest()),("PGS",hashlib.sha256(("TTV-EMBEDDED-PGS-JPN-V1:"+fp).encode("ascii")).hexdigest())]
    matching=[(kind,key,cache/".embedded-en"/key) for kind,key in candidates if (cache/".embedded-en"/key).is_dir() and any((cache/".embedded-en"/key).glob("capture-*.json"))]
    state=root.parent/"P2"/"auto-lean120-state"
    if len(matching)!=1:out["cache_state"]="NO_CAPTURE" if not matching else "AMBIGUOUS_CAPTURE";return
    kind,pgfp,folder=matching[0]
    out["cache_state"]=kind+"_FOUND"
    def ms(path):
        return round((path.stat().st_mtime-event_birth)*1000)
    snaps=sorted(folder.glob("capture-*.json"))
    for q in snaps[-256:]:
        try:
            doc=read(q,16*1024*1024)
            payload=doc["payload"]
            if payload["schema"] not in ("TTV-EMBEDDED-PGS-CAPTURE-V1","TTV-EMBEDDED-EN-CAPTURE-V1") or payload["index"]["source_fingerprint"]!=pgfp:continue
            if hashlib.sha256(json.dumps(payload,sort_keys=True,ensure_ascii=False,separators=(",",":")).encode()).hexdigest()!=doc["sha256"]:continue
            cues=payload["cues"];cleared=payload.get("cleared",[])
            out["snapshots"].append([len(cues),len(cleared),ms(q),max((v[2] for v in cues),default=-1)])
            out["index_points"]=len(payload["index"]["points"])
            out["clear_count"]=len(cleared)
            out["latest_end_ms"]=max((v[2] for v in cues),default=-1)
        except Exception:continue
    if out["snapshots"]:
        out["first_capture_ms"]=out["snapshots"][0][2]
        out["first_end_ms"]=out["snapshots"][0][3]
    for q in sorted(folder.glob("segment-*.json"))[:64]:
        try:
            v=read(q)
            if v.get("schema")!="TTV-EMBEDDED-SEGMENT-V1" or not re.fullmatch("[a-f0-9]{64}",v["job"]):continue
            job=state/v["job"]
            batches=sorted(job.glob("batch-*.json"))
            inflight=sorted(job.glob("batch-*.inflight"))
            if (job/"active.lock").is_file():out["active_jobs"]+=1
            times=[ms(b) for b in batches]
            pending=[ms(b) for b in inflight]
            # Preserve checkpoint and inflight history; no worker call.
            out["segments"].append([int(v["number"]),len(v["ordinals"]),ms(q),len(times),min(times,default=-1),max(times,default=-1),len(pending),min(pending,default=-1)])
            if times and (out["first_commit_ms"]<0 or min(times)<out["first_commit_ms"]):out["first_commit_ms"]=min(times)
        except Exception:continue

    try:
        # Reconstruct the pending handoff in memory using exact installed source.
        for name in ("p2-aisub","p2-sub-discovery"):
            sys.path.insert(0,str(root/"app"/"poc"/name))
        import owner_embedded_smart_seek as smart
        if not snaps: return
        latest=read(snaps[-1],16*1024*1024)["payload"]
        saved=smart.load_capture(cache,pgfp,latest["index"]["file_size"])
        used=set()
        for q in sorted(folder.glob("segment-*.json"))[:64]:
            used.update(read(q)["ordinals"])
        found=smart._validate_capture(saved,saved.index.source_fingerprint,saved.index.file_size)
        pending=tuple(sorted(set(found)-used))[:120]
        out["pending_count"]=len(pending)
        for o in pending:
            txt=found[o][2]
            out["ocr_blank_lines"]+=int(bool(re.search(r"\n[ \t\r]*\n",txt)))
            out["ocr_cr_count"]+=int("\r" in txt)
            out["ocr_arrow_count"]+=int("-->" in txt)
        if pending:
            smart._segment_handoff(saved.index,found,pending)
            out["handoff"]="IN_MEMORY_PASS"
    except Exception as exc:
        code=str(exc)
        out["handoff"]=code if re.fullmatch(r"[A-Z][A-Z0-9_]{2,100}",code) else "OTHER_EXCEPTION"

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
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\multisub-live-rca-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 8 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'MULTISUB_LIVE_RCA_READ_COMPLETE'
