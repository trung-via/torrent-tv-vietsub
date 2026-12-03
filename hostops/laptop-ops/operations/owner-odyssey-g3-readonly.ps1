# Owner read-only current request diagnostic; only bounded, fixed enum evidence leaves Owner.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$py=@'
import pathlib,sys,json,re,time,ast
root=pathlib.Path(sys.argv[1])
out={"scope":"UNAVAILABLE","event":"NONE","p3":0,"claim":0,"provider":0,"download":0,"verified":0,"cache":0,"terminal":"NONE","reason":"NONE","block":"NONE","p4_200":0,"p4_204":0}
def read(p,limit=65536):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:raise ValueError()
    return json.loads(p.read_text(encoding="utf-8-sig"))
def run():
    h=read(root/"agent-health.json")
    if h.get("state")!="READY" or not 0<=time.time()-h["observed_utc_epoch"]<=30:
        out["scope"]="HEALTH_STALE";return
    log=root/"diagnostics/owner-full.log"
    with log.open("rb") as f:
        size=f.seek(0,2); off=max(0,size-8388608);f.seek(off);raw=f.read(8388608)
    if off:raw=raw.partition(b"\n")[2]
    lines=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(lines) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:out["scope"]="PID_LOG_UNBOUND";return
    lines=lines[starts[-1]+1:]
    out["p3"]=sum("OWNER_FULL_TRACE 'P3_SELECTION_ACCEPTED'" in l and "'status': 'DISPATCH'" in l for l in lines)
    # Only events matching the requested film and launched time. No raw title or identifiers leave Owner.
    launch=1796305705
    events=[]
    for f in (root/"inbox").glob("event-*"):
        if f.suffix not in (".json",".done",".blocked",".review") or f.stat().st_mtime<launch-10:continue
        try:
            e=read(f)
            name=re.sub(r"[^a-z0-9]+"," ",str(e.get("selected_video_filename","")).lower())
            if not re.search(r"\bodyssey\b",name):continue
            if not re.fullmatch(r"[0-9a-f]{32}",str(e.get("event_id",""))):continue
            events.append((f.stat().st_mtime,f,e))
        except (OSError,ValueError):pass
    out["scope"]="FILM_EVENT_NOT_FOUND"
    if not events:return
    _,f,e=max(events,key=lambda v:v[0])
    fp=e["source_fingerprint"];eid=e["event_id"]
    sys.path[:0]=[str(root/"app/poc"/x) for x in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
    from owner_session_bridge import _authorized_selection
    from matcher import Media
    from agy_v13_native_producer import _job
    from dual_subtitle_catalog import DualSubtitleCatalog
    coords=_authorized_selection(e["authorized_selection"],fp,e["tv_session_id"])
    media=Media(coords["server_id"],coords["torrent_hash"],coords["file_index"],e["selected_video_filename"])
    cache=root.parent/"subtitle-trials";job=_job(cache,media)
    out["scope"]="EXACT_FILM_EVENT"
    out["event"]={".json":"PENDING",".done":"DONE",".blocked":"BLOCKED",".review":"REVIEW"}[f.suffix]
    out["claim"]=int(any("P2_EVENT_CLAIMED" in l and eid in l for l in lines))
    out["provider"]=int((job/"provider.started.json").is_file())
    out["download"]=int((job/"download.bin").is_file())
    out["verified"]=int((job/"verified.json").is_file())
    # Validate cache with production reader, not a guessed filename.
    try:
        receipt=DualSubtitleCatalog(cache,native=True).read(media,fp,"ai_en")
        out["cache"]=int(receipt is not None)
    except Exception:out["cache"]=-1
    allowed=set()
    for n in ("agy_v13_native_producer.py","agy_v13_browser_evidence.py","agy_opensubtitles_acquisition.py","owner_session_bridge.py","owner_r2_verified_processor.py","auto_vietsub_flow.py"):
        p=root/"app/poc/p2-sub-discovery"/n
        if not p.is_file():continue
        for node in ast.walk(ast.parse(p.read_text(encoding="utf-8-sig"))):
            if isinstance(node,ast.Constant) and isinstance(node.value,str) and re.fullmatch(r"[A-Z][A-Z0-9_]{3,100}",node.value):
                allowed.add(node.value)
    if (job/"terminal.json").is_file():
        t=read(job/"terminal.json")
        status=t.get("status")
        out["terminal"]=status if status in ("SOURCE_REJECTED","RESULT_UNKNOWN_REVIEW_REQUIRED","PRE_PROVIDER_BLOCKED","NO_SOURCE") else "OTHER"
        reason=t.get("reason")
        out["reason"]=reason if reason in allowed else "OTHER" if reason else "NONE"
    for l in lines:
        if "P2_EVENT_BLOCKED" in l and eid in l:
            # Trace only known literal error codes, not provider output.
            tokens=re.findall(r"\b[A-Z][A-Z0-9_]{3,100}\b",l)
            codes=[x for x in tokens if x in allowed and x not in ("P2_EVENT_BLOCKED","OWNER_FULL_TRACE")]
            out["block"]=codes[-1] if codes else "OTHER"
    # contextual HTTP counts only, not a cue render proof
    start=next((i for i,l in enumerate(lines) if "P2_EVENT_CLAIMED" in l and eid in l),len(lines))
    out["p4_200"]=sum("P4_REVISION_HTTP_200" in l for l in lines[start:])
    out["p4_204"]=sum("P4_REVISION_HTTP_204" in l for l in lines[start:])
try:run()
except Exception:
    if out["scope"]=="UNAVAILABLE":out["scope"]="READ_ERROR"
    elif out["scope"]=="EXACT_FILM_EVENT":out["scope"]="PARTIAL_READ"
print(json.dumps(out,separators=(",",":")))
'@
$lines=@(& py -3 -I -B -c $py $owner 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'G3_FILM_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-G3-FILM-READ-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\g3-film-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'G3_FILM_READ_COMPLETE'
