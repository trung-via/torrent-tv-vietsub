Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import ast,hashlib,json,os,pathlib,re,sys,time
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
base=root.parent;cache=base/"subtitle-trials"
sys.path[:0]=[str(root/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
out={"scope":"UNVERIFIED","event":"NONE","mode":"NONE","language":"UNKNOWN","source":"UNKNOWN","model":"UNKNOWN","candidates":0,"cues":-1,"vi":-1,"event_age_ms":-1,"provider_start_ms":-1,"provider_cli_ms":-1,"download_ms":-1,"verified_ms":-1,"cache_ms":-1,"first_commit_ms":-1,"final_commit_ms":-1,"p4_session_200":0,"p4_job_200":0,"voice_commits":0,"first_voice_build_ms":-1,"source_scope":"UNKNOWN","windows":[],"provider_windows":[]}
def read(p,cap=2*1024*1024):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return json.loads(p.read_bytes())
def main():
    from owner_session_bridge import _authorized_selection
    from matcher import Media
    from agy_v13_native_producer import _job
    from dual_subtitle_catalog import DualSubtitleCatalog
    from cached_en_direct_handoff import CachedEnReceipt,prepare_local_translation_source
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
    h=read(root/"agent-health.json",4096)
    if h.get("schema")!="TTV-OWNER-AGENT-HEALTH-V1" or h.get("state")!="READY" or not 0<=time.time()-h["observed_utc_epoch"]<=30:return
    log=root/"diagnostics/owner-full.log"
    with log.open("rb") as f:
        n=f.seek(0,2);off=max(0,n-16777216);f.seek(off);raw=f.read(16777216)
    if off:raw=raw.partition(b"\n")[2]
    ls=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(ls) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:return
    traces=[]
    for l in ls[starts[-1]+1:]:
        if not l.startswith("OWNER_FULL_TRACE "):continue
        try:
            k,v=l.split(" ",2)[1:];v=ast.literal_eval(v)
            if isinstance(v,dict):traces.append((k.strip("'"),v))
        except Exception:continue
    hits=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".json",".done",".blocked",".review",".deferred") or p.stat().st_ctime<1796825764:continue
        try:
            e=read(p,8192);fp=e["source_fingerprint"];eid=e["event_id"];session=e["tv_session_id"]
            if "conan" not in re.findall(r"[a-z0-9]+",e["selected_video_filename"].lower()):continue
            if p.stem!="event-"+eid or not re.fullmatch(r"[a-f0-9]{32}",eid):continue
            a=_authorized_selection(e["authorized_selection"],fp,session)
            if not any(k=="P2_EVENT_CLAIMED" and v.get("event_id")==eid and v.get("source_fingerprint")==fp and v.get("tv_session_id")==session for k,v in traces):continue
            hits.append((p,e,a))
        except Exception:continue
    out["candidates"]=len(hits)
    if len(hits)!=1:out["scope"]="NO_UNIQUE_CONAN_EVENT";return
    p,e,a=hits[0];fp=e["source_fingerprint"];session=e["tv_session_id"];t0=p.stat().st_ctime
    out.update(scope="EXACT_EVENT",event=p.suffix[1:].upper(),mode=str(a.get("source_mode","UNKNOWN")).upper(),event_age_ms=round((time.time()-t0)*1000))
    media=Media(a["server_id"],a["torrent_hash"],a["file_index"],e["selected_video_filename"])
    run=_job(cache,media)
    def delta(path):return round((path.stat().st_mtime-t0)*1000) if path.is_file() and not path.is_symlink() else -1
    if (run/"provider.started.json").is_file():
        stamp=read(run/"provider.started.json",4096).get("started")
        if type(stamp) in (int,float):out["provider_start_ms"]=round((stamp-t0)*1000)
    if (run/"cli-timing.json").is_file():
        v=read(run/"cli-timing.json",4096)
        if v.get("schema")=="TTV-CLI-PHASE-TIMING-V1" and type(v.get("cli_ms")) is int:out["provider_cli_ms"]=v["cli_ms"]
    out["download_ms"]=delta(run/"download.bin")
    out["verified_ms"]=delta(run/"verified.json")
    if (run/"search_scope.json").is_file() and read(run/"search_scope.json",4096).get("scope")=="all_languages":out["source_scope"]="ALL_LANGUAGES"
    catalog=DualSubtitleCatalog(cache,native=True)
    receipt=catalog.read(media,fp,"ai_en")
    if receipt is None:out["source"]="NO_EXTERNAL_CACHE";return
    out.update(source="NATIVE_VERIFIED",language=receipt.language.upper().replace("-","_"),cues=receipt.cues,cache_ms=delta(catalog._index(fp,"ai_en")))
    handoff=prepare_local_translation_source(CachedEnReceipt(receipt.file,receipt.sha256,receipt.cues,language=receipt.language),private_root=cache)
    worker=AutomaticLean120Worker(state_root=base/"P2/auto-lean120-state",profile=load_profile(root/"app/poc/p2-aisub/translator_profile.json"),glossary={},first_window_cues=50,preserve_hydrogen_jobs=True)
    job=worker.job_fingerprint(handoff);folder=worker.state_root/job
    out["model"]=worker.profile_for_source(handoff).model.upper().replace("-","_")
    rev=R2OwnerProgressiveRegistry._committed_revision(worker,handoff)
    if rev is not None:
        out["vi"]=rev.translated_count
        plan=worker.progressive_session(handoff)
        for w in plan.windows[:80]:
            b=folder/f"batch-{w.number:04d}.json";f=folder/f"batch-{w.number:04d}.inflight"
            if w.number<=rev.version and b.is_file():out["windows"].append([w.number,len(w.ids),delta(b)])
        if out["windows"]:
            out["first_commit_ms"]=out["windows"][0][2];out["final_commit_ms"]=out["windows"][-1][2]
    for k,v in traces:
        if k=="P2_AGY_WINDOW_END" and v.get("job")==job and type(v.get("window")) is int and type(v.get("elapsed_ms")) is int and type(v.get("cues")) is int and v.get("outcome")=="RESULT_RETURNED":out["provider_windows"].append([v["window"],v["cues"],v["elapsed_ms"]])
        if k=="P4_DELIVERY_STATUS" and v.get("code")=="P4_REVISION_HTTP_200" and v.get("tv_session_id")==session:out["p4_session_200"]+=1
        if k=="P4_DELIVERY_STATUS" and v.get("code")=="P4_REVISION_HTTP_200" and v.get("media_key")==handoff.media_key:out["p4_job_200"]+=1
        if k=="VOICEOVER_STATUS" and v.get("code")=="VOICEOVER_WAV_COMMITTED" and v.get("media_key")==handoff.media_key and v.get("source_sha256")==handoff.source_sha256:
            out["voice_commits"]+=1
            if out["first_voice_build_ms"]<0 and type(v.get("build_ms")) is int:out["first_voice_build_ms"]=v["build_ms"]
try:main()
except Exception as exc:
    out["scope"]="READ_INCOMPLETE"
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
$doc=@{schema='TTV-CONAN-TIMING-READ-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\multisub-live-rca-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 8 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'MULTISUB_LIVE_RCA_READ_COMPLETE'
