Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import ast,hashlib,json,os,pathlib,re,sys,time
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
base=root.parent; cache=base/"subtitle-trials"
sys.path[:0]=[str(root/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
out={"health":"UNVERIFIED","modules":0,"films":[]}
def read(p,cap=8192):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return json.loads(p.read_bytes())
def safe(s):
    s=str(s).upper().replace("-","_")
    return s if re.fullmatch("[A-Z0-9_]{1,100}",s) else "UNKNOWN"
def main():
    from owner_session_bridge import _authorized_selection
    from matcher import Media
    from owner_embedded_smart_seek import load_capture,read_segments,aggregate_segments
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
    from dual_subtitle_catalog import DualSubtitleCatalog
    from cached_en_direct_handoff import CachedEnReceipt,prepare_local_translation_source
    recipe=[["p2-aisub/automatic_lean120_worker.py","e05e1bdb11d597a72e9c3002feafccbf0481c582"],["p2-sub-discovery/automatic_vietsub_flow.py","68f7896d78a42909cd9ea49eb29b7c2c1da6b3a2"],["p2-sub-discovery/dual_subtitle_catalog.py","0a661a03f9e7668d1ed3978bcd15fbdd85576def"],["p2-sub-discovery/owner_embedded_smart_seek.py","037c6ecdcadef6692519ebe358b4a3031949405a"],["p2-sub-discovery/owner_torrserver_embedded_en.py","e7c5e189de575b7d4eb1b73f7bd7ba0334f8fab8"]]
    for path,expected in recipe:
        b=(root/"app/poc"/path).read_bytes().replace(b"\r\n",b"\n")
        out["modules"]+=int(hashlib.sha1(("blob %d\0"%len(b)).encode()+b).hexdigest()==expected)
    h=read(root/"agent-health.json")
    if h.get("schema")!="TTV-OWNER-AGENT-HEALTH-V1" or h.get("state")!="READY" or not 0<=time.time()-h["observed_utc_epoch"]<=30:return
    with (root/"diagnostics/owner-full.log").open("rb") as f:
        n=f.seek(0,2);off=max(0,n-33554432);f.seek(off);raw=f.read(33554432)
    if off:raw=raw.partition(b"\n")[2]
    ls=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(ls) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:return
    out["health"]="READY_CURRENT_PID"
    traces=[]
    for l in ls[starts[-1]+1:]:
        if l.startswith("OWNER_FULL_TRACE "):
            try:
                k,v=l.split(" ",2)[1:];v=ast.literal_eval(v)
                if isinstance(v,dict):traces.append((k.strip("'"),v))
            except Exception:pass
    worker=AutomaticLean120Worker(state_root=base/"P2/auto-lean120-state",profile=load_profile(root/"app/poc/p2-aisub/translator_profile.json"),glossary={},first_window_cues=20,preserve_hydrogen_jobs=True)
    for film in ("CUNK","SHERLOCK"):
        row={"film":film,"scope":"NO_EVENT","candidates":0,"event":"NONE","mode":"UNKNOWN","source":"UNKNOWN","language":"UNKNOWN","model":"UNKNOWN","age_ms":-1,"source_cues":-1,"vi":-1,"index_points":-1,"first_capture_ms":-1,"first_commit_ms":-1,"final_commit_ms":-1,"p4_exact":0,"voice_commits":0,"first_voice_ms":-1,"steps":[],"snapshots":[],"segments":[],"provider":[],"complete":False,"retained":False,"active":0,"reason":"NONE"}
        out["films"].append(row)
        hits=[]
        for p in (root/"inbox").glob("event-*"):
            if p.suffix not in (".json",".blocked",".review",".done") or p.stat().st_ctime<1796831694:continue
            try:
                e=read(p);eid=e["event_id"];fp=e["source_fingerprint"];session=e["tv_session_id"]
                if film.lower() not in re.findall(r"[a-z0-9]+",e["selected_video_filename"].lower()):continue
                if p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{32}",eid):continue
                auth=_authorized_selection(e["authorized_selection"],fp,session)
                if not any(k=="P2_EVENT_CLAIMED" and v.get("event_id")==eid and v.get("source_fingerprint")==fp and v.get("tv_session_id")==session for k,v in traces):continue
                hits.append((p,e,auth))
            except Exception:continue
        row["candidates"]=len(hits)
        if len(hits)!=1:
            row["scope"]="AMBIGUOUS_EVENT" if hits else "NO_EVENT"
            continue
        p,e,a=hits[0];eid=e["event_id"];fp=e["source_fingerprint"];session=e["tv_session_id"];t0=p.stat().st_ctime
        row.update(scope="EXACT_EVENT",event=safe(p.suffix[1:]),mode=safe(a.get("source_mode")),age_ms=round((time.time()-t0)*1000))
        media=Media(a["server_id"],a["torrent_hash"],a["file_index"],e["selected_video_filename"])
        def ms(p):return round((p.stat().st_mtime-t0)*1000)
        for k,v in traces:
            if k=="P4_DELIVERY_STATUS" and v.get("code")=="P4_REVISION_HTTP_200" and v.get("tv_session_id")==session:row["p4_exact"]+=1
            if v.get("event_id")!=eid or v.get("source_fingerprint",fp)!=fp or v.get("tv_session_id",session)!=session:continue
            if k=="P2_EMBEDDED_CAPTURE":
                row["reason"]=safe(v.get("reason"));row["source_cues"]=int(v.get("en",-1));row["vi"]=int(v.get("vi",-1))
            if k=="P2_EMBEDDED_STEP_TIMING":
                row["steps"].append([row["source_cues"],row["vi"],int(v.get("capture_ms") or 0),int(v.get("translate_ms") or 0),int(v.get("new_en") or 0),int(v.get("new_vi") or 0),row["reason"]])
        try:
            candidates=[("TEXT_EN",fp),("TEXT_MULTI",hashlib.sha256(("TTV-MANUAL-EMBEDDED-MULTI-V1:"+fp).encode()).hexdigest()),("PGS",hashlib.sha256(("TTV-EMBEDDED-PGS-JPN-V1:"+fp).encode()).hexdigest())]
            matching=[(kind,key,cache/".embedded-en"/key) for kind,key in candidates if any((cache/".embedded-en"/key).glob("capture-*.json"))]
            jobs={};voice_sha=None
            if len(matching)==1 and row["mode"] in ("EMBEDDED","F3","AUTO"):
                kind,key,folder=matching[0]
                row["source"]=kind
                snaps=sorted(folder.glob("capture-*.json"))
                for q in snaps[-256:]:
                    doc=read(q,16*1024*1024);payload=doc["payload"]
                    if payload["index"]["source_fingerprint"]!=key or hashlib.sha256(json.dumps(payload,sort_keys=True,ensure_ascii=False,separators=(",",":")).encode()).hexdigest()!=doc["sha256"]:continue
                    cues=payload["cues"];cleared=payload.get("cleared",[])
                    row["snapshots"].append([len(cues),len(cleared),ms(q),max((v[2] for v in cues),default=-1)])
                latest=read(snaps[-1],16*1024*1024)["payload"]
                saved=load_capture(cache,key,latest["index"]["file_size"])
                plans=read_segments(cache,saved,worker)
                agg=aggregate_segments(cache,saved,worker)
                row.update(language=safe(saved.index.source_language),source_cues=len(saved.cues),vi=len(agg.ordinals) if agg else 0,index_points=len(saved.index.points),complete=bool(agg and agg.index_complete))
                voice_sha=hashlib.sha256(json.dumps({"schema":"TTV-P4-EMBEDDED-INDEX-V1","fingerprint":saved.index.source_fingerprint,"size":saved.index.file_size,"track":saved.index.track,"index":saved.index.sha256},sort_keys=True,separators=(",",":")).encode("ascii")).hexdigest()
                if row["snapshots"]:row["first_capture_ms"]=row["snapshots"][0][2]
                for seg in plans[:80]:
                    jobs[seg.job]=seg.number;job=worker.state_root/seg.job
                    row["model"]=safe(worker.profile_for_source(seg.handoff).model)
                    rev=R2OwnerProgressiveRegistry._committed_revision(worker,seg.handoff)
                    times=[ms(b) for b in sorted(job.glob("batch-*.json"))]
                    pending=[ms(b) for b in sorted(job.glob("batch-*.inflight"))]
                    membership=ms(folder/("segment-%05d.json"%seg.number))
                    row["segments"].append([seg.number,len(seg.ordinals),membership,len(times),min(times,default=-1),max(times,default=-1),len(pending),min(pending,default=-1),rev.translated_count if rev else 0])
                    row["active"]+=int((job/"active.lock").is_file())
                row["retained"]=any(x[2]<0 for x in row["segments"]) or any(x[2]<0 for x in row["snapshots"])
            else:
                catalog=DualSubtitleCatalog(cache,native=True)
                receipt=catalog.read(media,fp,"f3_en" if row["mode"]=="F3" else "ai_en")
                if receipt is None:
                    row["source"]="NO_VERIFIED_CAPTURE" if not matching else "AMBIGUOUS_CAPTURE"
                    continue
                row["source"]="EXTERNAL_VERIFIED";row["language"]=safe(receipt.language);row["source_cues"]=receipt.cues
                handoff=prepare_local_translation_source(CachedEnReceipt(receipt.file,receipt.sha256,receipt.cues,language=receipt.language),private_root=cache)
                jobkey=worker.job_fingerprint(handoff);jobs[jobkey]=0;job=worker.state_root/jobkey
                row["model"]=safe(worker.profile_for_source(handoff).model);voice_sha=handoff.source_sha256
                rev=R2OwnerProgressiveRegistry._committed_revision(worker,handoff)
                row["vi"]=rev.translated_count if rev else 0;row["complete"]=bool(rev and rev.complete)
                for w in worker.progressive_session(handoff).windows[:80]:
                    b=job/f"batch-{w.number:04d}.json";f=job/f"batch-{w.number:04d}.inflight"
                    row["segments"].append([w.number,len(w.ids),-1,int(b.is_file()),ms(b) if b.is_file() else -1,ms(b) if b.is_file() else -1,int(f.is_file()),ms(f) if f.is_file() else -1,len(w.ids) if b.is_file() else 0])
                row["active"]=int((job/"active.lock").is_file())
                row["retained"]=any(x[3] and x[4]<0 for x in row["segments"])
            times=[x[4] for x in row["segments"] if x[3]]
            ends=[x[5] for x in row["segments"] if x[3]]
            if times:row["first_commit_ms"]=min(times);row["final_commit_ms"]=max(ends)
            for k,v in traces:
                if k=="P2_AGY_WINDOW_END" and v.get("job") in jobs and v.get("outcome")=="RESULT_RETURNED":
                    row["provider"].append([jobs[v["job"]],int(v["window"]),int(v["cues"]),int(v["elapsed_ms"])])
                if k=="VOICEOVER_STATUS" and v.get("code")=="VOICEOVER_WAV_COMMITTED" and v.get("source_sha256")==voice_sha:
                    row["voice_commits"]+=1
                    if row["first_voice_ms"]<0 and type(v.get("build_ms")) is int:row["first_voice_ms"]=v["build_ms"]
            row["scope"]="VERIFIED_CHECKPOINT"
        except Exception as exc:
            row["scope"]="READ_INCOMPLETE";row["reason"]=safe(str(exc))
try:main()
except Exception:out["health"]="READ_INCOMPLETE"
print(json.dumps(out,separators=(",",":")))
'@
$tempPy=Join-Path $env:TEMP ('ttv-avd15-timing-'+$rq.nonce+'.py')
try {
    [IO.File]::WriteAllText($tempPy,$py,[Text.UTF8Encoding]::new($false))
    $lines=@(& py -3 -I -B $tempPy 2>$null)
    $pythonExit=$LASTEXITCODE
} finally {Remove-Item -LiteralPath $tempPy -Force -ErrorAction SilentlyContinue}
if($pythonExit -ne 0 -or $lines.Count -ne 1){throw 'AVD15_TIMING_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-AVD15-NATIVE-TIMING-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\avd15-native-timing-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 12 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'AVD15_NATIVE_TIMING_READ_COMPLETE'
