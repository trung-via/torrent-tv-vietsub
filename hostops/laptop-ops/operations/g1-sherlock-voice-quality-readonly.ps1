# Owner-context scoped diagnostics. Reads existing event, receipt and checkpoint only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$id=[Security.Principal.WindowsIdentity]::GetCurrent()
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive -or $id.User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20')){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$python=@'
import ast,hashlib,json,os,pathlib,re,sys,time,datetime,statistics,math,wave,io,array,unicodedata,html,tempfile,subprocess,zipfile,shutil
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
base=root.parent; cache=base/"subtitle-trials"
sys.path[:0]=[str(root/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
out={"status":"READ_ONLY","observed_utc":datetime.datetime.now(datetime.timezone.utc).isoformat(),"health":"UNVERIFIED","modules":0,"films":[]}
def read(p,cap=8192):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return json.loads(p.read_bytes())
def safe(s):
    s=str(s).upper().replace("-","_")
    return s if re.fullmatch("[A-Z0-9_]{1,100}",s) else "UNKNOWN"
def db(v):
    return round(20*math.log10(max(v,1e-6)/32768),2)
def words(text):
    return re.findall(r"\w+",unicodedata.normalize("NFC",html.unescape(re.sub(r"<[^>]*>|\{\\[^}]*\}","",text))).casefold())
def edit(a,b):
    p=list(range(len(b)+1))
    for i,x in enumerate(a,1):
        q=[i]
        for k,y in enumerate(b,1):q.append(min(q[-1]+1,p[k]+1,p[k-1]+(x!=y)))
        p=q
    return p[-1]
def percentile(vals,p):
    return round(sorted(vals)[max(0,math.ceil(len(vals)*p)-1)],2) if vals else None
def analyze(c,rec,payload):
    with wave.open(io.BytesIO(payload),"rb") as f:
        samples=array.array("h",f.readframes(f.getnframes()))
    if sys.byteorder!="little":samples.byteswap()
    n=len(samples); peak=max(abs(x) for x in samples); rms=math.sqrt(sum(x*x for x in samples[::8])/max(1,len(samples[::8])))
    frames=[]
    for i in range(0,n,960):
        a=samples[i:i+960:8]
        if a:frames.append(math.sqrt(sum(x*x for x in a)/len(a)))
    # Relative activity detector, not phoneme-level speech segmentation.
    threshold=max(104,max(frames,default=0)*.032)
    active=[i for i,v in enumerate(frames) if v>=threshold]
    lead=active[0]*20 if active else rec.duration_ms
    tail=max(0,rec.duration_ms-(active[-1]+1)*20) if active else rec.duration_ms
    pause=longest=0
    if active:
        for q in frames[active[0]:active[-1]+1]:
            if q<threshold:pause+=20;longest=max(longest,pause)
            else:pause=0
    gap=c.end_ms-c.start_ms; toks=words(c.text)
    return {"duration":rec.duration_ms,"slot":gap,"ratio":rec.duration_ms/max(1,gap),"peak":db(peak),"rms":db(rms),"clip":int(any(abs(v)>=32767 for v in samples)),"lead":lead,"tail":tail,"internal_pause":longest,"silent":not active,"syllables":len(toks),"pace":len(toks)*1000/max(1,len(active)*20),"key":(c.start_ms,c.end_ms,c.number,c.last_number or c.number),"start":c.start_ms,"end":c.end_ms}
def stats(rows):
    if not rows:return {"n":0}
    out={"n":len(rows)}
    for k in ("ratio","peak","rms","lead","tail","internal_pause","pace"):
        vals=[r[k] for r in rows]
        out[k+"_median"]=round(statistics.median(vals),2);out[k+"_p95"]=percentile(vals,.95)
    out.update(clipped=sum(r["clip"] for r in rows),silent=sum(r["silent"] for r in rows),
      rms_below_minus35=sum(r["rms"]<-35 for r in rows),peak_above_minus3=sum(r["peak"]>-2.9 for r in rows),
      lead_over_300=sum(r["lead"]>300 for r in rows),tail_over_300=sum(r["tail"]>300 for r in rows),
      internal_pause_over_500=sum(r["internal_pause"]>500 for r in rows),
      fit_1x=sum(r["ratio"]<=1 for r in rows),fit_1_15x=sum(r["ratio"]<=1.15 for r in rows),fit_1_5x=sum(r["ratio"]<=1.5 for r in rows),
      over_1_5x=sum(r["ratio"]>1.5 for r in rows),over_2x=sum(r["ratio"]>2 for r in rows),
      residual_1_5x_ms=round(sum(max(0,r["duration"]/1.5-r["slot"]) for r in rows)))
    return out
def asr_compare(base,groups):
    # Local cached Whisper artifact only, no network, no model installation.
    # Compare selected exact paired cues in one montage per voice.
    out={"status":"NOT_RUN"}
    root=base/"NativeBrowserTest";tools=root/"BT09ASRPortable";model=tools/"ggml-large-v3-turbo-q5_0.bin";archive=tools/"whisper-bin-x64-b5454.zip"
    if not model.is_file() or model.is_symlink() or not archive.is_file() or archive.is_symlink():return {"status":"LOCAL_ASR_UNAVAILABLE"}
    if not 0<model.stat().st_size<650000000 or archive.stat().st_size!=8928640:return {"status":"LOCAL_ASR_ARTIFACT_UNVERIFIED"}
    def digest(p,kind):
        h=hashlib.new(kind)
        with p.open("rb") as f:
            for v in iter(lambda:f.read(1048576),b""):h.update(v)
        return h.hexdigest()
    if digest(model,"sha1")!="e050f7970618a659205450ad97eb95a18d69c9ee" or digest(archive,"sha256")!="6ba69e3482d7826214f90a6a9c84ca07782aec1e1d0c6a7c30c994fd5d816ccb":return {"status":"LOCAL_ASR_ARTIFACT_UNVERIFIED"}
    with tempfile.TemporaryDirectory(prefix="ttv-voice-qa-") as tmp:
        tmp=pathlib.Path(tmp);bindir=tmp/"bin";bindir.mkdir()
        with zipfile.ZipFile(archive) as z:
            infos=z.infolist()
            if len(infos)>2000 or sum(x.file_size for x in infos)>150000000:return {"status":"LOCAL_ASR_ARCHIVE_INVALID"}
            for v in infos:
                p=pathlib.PurePosixPath(v.filename.replace("\\","/"))
                if p.is_absolute() or ".." in p.parts or ":" in v.filename:return {"status":"LOCAL_ASR_ARCHIVE_INVALID"}
                if v.is_dir():continue
                dest=bindir.joinpath(*p.parts);dest.parent.mkdir(parents=True,exist_ok=True)
                with z.open(v) as f,dest.open("xb") as g:shutil.copyfileobj(f,g)
        clis=list(bindir.rglob("whisper-cli.exe"))
        if len(clis)!=1:return {"status":"LOCAL_ASR_CLI_UNAVAILABLE"}
        out={"status":"LOCAL_ASR_PROXY","groups":{}}
        for i,(label,items) in enumerate(groups.items()):
            if not items:continue
            wav=tmp/("sample-%d.wav"%i);dst=tmp/("sample-%d"%i);expected=[]
            with wave.open(str(wav),"wb") as w:
                w.setnchannels(1);w.setsampwidth(2);w.setframerate(16000)
                for c,payload in items:
                    expected.extend(words(c.text))
                    with wave.open(io.BytesIO(payload),"rb") as f:
                        pcm=array.array("h",f.readframes(f.getnframes()))
                    if sys.byteorder!="little":pcm.byteswap()
                    # Average triples for 48k -> 16k, no text change.
                    down=array.array("h",(round((pcm[j]+pcm[j+1]+pcm[j+2])/3) for j in range(0,len(pcm)-2,3)))
                    if sys.byteorder!="little":down.byteswap()
                    w.writeframes(down.tobytes());w.writeframes(b"\0"*32000)
            try:
                r=subprocess.run([str(clis[0]),"-m",str(model),"-f",str(wav),"-l","vi","-t","2","-oj","-of",str(dst),"-np"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=32,check=False)
                resultfile=dst.with_suffix(".json")
                if r.returncode or not resultfile.is_file():out["groups"][label]={"status":"ASR_FAILED","clips":len(items)};continue
                actual=words(" ".join(str(z.get("text","")) for z in read(resultfile,2*1024*1024).get("transcription",[])))
                distance=edit(expected,actual)
                out["groups"][label]={"status":"SCORED","clips":len(items),"reference_tokens":len(expected),"recognized_tokens":len(actual),"edit_distance":distance,"token_error_rate":round(distance/max(1,len(expected)),3)}
            except subprocess.TimeoutExpired:out["groups"][label]={"status":"ASR_TIMEOUT","clips":len(items)}
            except Exception as exc:out["groups"][label]={"status":"ASR_READ_FAILED","error":type(exc).__name__}
    return out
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
        n=f.seek(0,2);off=max(0,n-67108864);f.seek(off);raw=f.read(67108864)
    if off:raw=raw.partition(b"\n")[2]
    ls=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(ls) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:return
    out["health"]="READY_CURRENT_PID"
    traces=[]
    for l in ls:
        if l.startswith("OWNER_FULL_TRACE "):
            try:
                k,v=l.split(" ",2)[1:];v=ast.literal_eval(v)
                if isinstance(v,dict):traces.append((k.strip("'"),v))
            except Exception:pass
    worker=AutomaticLean120Worker(state_root=base/"P2/auto-lean120-state",profile=load_profile(root/"app/poc/p2-aisub/translator_profile.json"),glossary={},first_window_cues=20,preserve_hydrogen_jobs=True)
    # Enumerate recent event labels only; never disclose filename, hash or text.
    recent=[]
    for p in (root/"inbox").glob("event-*"):
        try:
            if p.suffix not in (".json",".done",".blocked",".review",".deferred"):continue
            born=getattr(p.stat(),"st_birthtime",p.stat().st_ctime)
            if born<time.time()-24*3600:continue
            e=read(p,65536);n=str(e.get("selected_video_filename","")).lower()
            ep=re.search(r"(?:s0?([1-9])[ ._-]*e0?([0-9]{1,2})|([1-9])x0?([0-9]{1,2}))(?:\D|$)",n)
            if not ("sherlock" in n or (ep and ((ep.group(1) or ep.group(3)),int(ep.group(2) or ep.group(4))) in (("2",2),("3",2)))):continue
            label=("S%02dE%02d"%(int(ep.group(1) or ep.group(3)),int(ep.group(2) or ep.group(4)))) if ep else "EPISODE_UNPARSED"
            recent.append({"episode":label,"sherlock":("sherlock" in n),"created":datetime.datetime.fromtimestamp(born,datetime.timezone.utc).isoformat(),"status":safe(p.suffix[1:]),"mode":safe((e.get("authorized_selection") or {}).get("source_mode","auto")),"claim_seen":any(k=="P2_EVENT_CLAIMED" and v.get("event_id")==e.get("event_id") for k,v in traces)})
        except Exception:continue
    out["recent_events"]=sorted(recent,key=lambda v:v["created"],reverse=True)[:30]
    asr_groups={}
    for film in ("S03E02","S02E03","S02E02"):
        row={"film":film,"scope":"NO_EVENT","candidates":0,"event":"NONE","mode":"UNKNOWN","source":"UNKNOWN","language":"UNKNOWN","model":"UNKNOWN","age_ms":-1,"source_cues":-1,"vi":-1,"index_points":-1,"first_capture_ms":-1,"first_commit_ms":-1,"final_commit_ms":-1,"p4_exact":0,"voice_commits":0,"first_voice_ms":-1,"steps":[],"snapshots":[],"segments":[],"provider":[],"complete":False,"retained":False,"active":0,"reason":"NONE"}
        out["films"].append(row)
        hits=[]
        for p in (root/"inbox").glob("event-*"):
            if p.suffix not in (".json",".blocked",".review",".done",".deferred") or getattr(p.stat(),"st_birthtime",p.stat().st_ctime)<time.time()-12*3600:continue
            try:
                e=read(p);eid=e["event_id"];fp=e["source_fingerprint"];session=e["tv_session_id"]
                name=e["selected_video_filename"].lower()
                season=film[2]; ep=film[-1]
                if "sherlock" not in name or not re.search(r"(?:s0?"+season+r"[ ._-]*e0?"+ep+r"|"+season+r"x0?"+ep+r")(?:\D|$)",name):continue
                if p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{32}",eid):continue
                auth=_authorized_selection(e["authorized_selection"],fp,session)
                if p.suffix!=".json" and not any(k=="P2_EVENT_CLAIMED" and v.get("event_id")==eid and v.get("source_fingerprint")==fp and v.get("tv_session_id")==session for k,v in traces):continue
                hits.append((p,e,auth))
            except Exception:continue
        row["candidates"]=len(hits)
        if not hits:continue
        hits.sort(key=lambda q:getattr(q[0].stat(),"st_birthtime",q[0].stat().st_ctime),reverse=True)
        p,e,a=hits[0];eid=e["event_id"];fp=e["source_fingerprint"];session=e["tv_session_id"];t0=getattr(p.stat(),"st_birthtime",p.stat().st_ctime)
        if len(hits)>1 and t0==getattr(hits[1][0].stat(),"st_birthtime",hits[1][0].stat().st_ctime):
            row["scope"]="AMBIGUOUS_EVENT";continue
        row["event_created_utc"]=datetime.datetime.fromtimestamp(t0,datetime.timezone.utc).isoformat()
        row["event_last_write_ms"]=round((p.stat().st_mtime-t0)*1000)
        row.update(scope="EXACT_EVENT",event=safe(p.suffix[1:]),mode=safe(a.get("source_mode","auto")),age_ms=round((time.time()-t0)*1000))
        media=Media(a["server_id"],a["torrent_hash"],a["file_index"],e["selected_video_filename"])
        def ms(p):return round((p.stat().st_mtime-t0)*1000)
        for k,v in traces:
            if k=="P4_DELIVERY_STATUS" and v.get("code")=="P4_REVISION_HTTP_200" and v.get("tv_session_id")==session:row["p4_exact"]+=1
            if v.get("event_id")!=eid or v.get("source_fingerprint",fp)!=fp or v.get("tv_session_id",session)!=session:continue
            if k=="P2_EMBEDDED_CAPTURE":
                row["reason"]=safe(v.get("reason"));row["source_cues"]=int(v.get("en",-1));row["vi"]=int(v.get("vi",-1))
            if k=="P2_EMBEDDED_STEP_TIMING":
                row["steps"].append([row["source_cues"],row["vi"],int(v.get("capture_ms") or 0),int(v.get("translate_ms") or 0),int(v.get("new_en") or 0),int(v.get("new_vi") or 0),row["reason"]])
        row["voice_profiles"]={k:{"fresh_commits":0,"retained_trace_commits":0} for k in ("MAI_ANH","HA_MY")}
        row["acquisition"]={}
        try:
            key=hashlib.sha256("\0".join((a["server_id"],a["torrent_hash"].lower(),str(a["file_index"]))).encode()).hexdigest()
            run=cache/".native-v13"/key
            if run.is_dir() and not run.is_symlink():
                z=row["acquisition"]
                for name in ("provider.started.json","download.bin","evidence.json","verified.json","terminal.json","cli-timing.json"):
                    f=run/name
                    if f.is_file() and not f.is_symlink():z[name+"_delta_ms"]=ms(f)
                for name in ("terminal.json","cli-timing.json","provider.started.json","verified.json"):
                    f=run/name
                    if f.is_file():
                        d=read(f,65536)
                        if name=="terminal.json":z["terminal"]={k:safe(d.get(k)) for k in ("status","reason")}
                        if name=="cli-timing.json":z["timing_ms"]={k:v for k,v in d.items() if re.fullmatch(r"[a-z_]{1,60}_ms",k) and type(v) is int and 0<=v<=3600000}
                        if name=="provider.started.json" and type(d.get("started")) in (int,float):z["provider_start_delta_ms"]=round((d["started"]-t0)*1000)
                        if name=="verified.json" and type(d.get("cues")) is int:z["verified_cues"]=d["cues"]
        except Exception as exc:row["acquisition"]["read_error"]=type(exc).__name__
        try:
            candidates=[("TEXT_EN",fp),("TEXT_MULTI",hashlib.sha256(("TTV-MANUAL-EMBEDDED-MULTI-V1:"+fp).encode()).hexdigest()),("PGS",hashlib.sha256(("TTV-EMBEDDED-PGS-JPN-V1:"+fp).encode()).hexdigest())]
            matching=[(kind,key,cache/".embedded-en"/key) for kind,key in candidates if any((cache/".embedded-en"/key).glob("capture-*.json"))]
            jobs={};voice_sha=None
            catalog=DualSubtitleCatalog(cache,native=True)
            receipt=None if row["mode"]=="EMBEDDED" else catalog.read(media,fp,"f3_en" if row["mode"]=="F3" else "ai_en")
            if row["mode"]=="AUTO" and receipt is None:
                from agy_v13_native_producer import retained_native_no_source
                if not retained_native_no_source(cache,media):matching=[]
            if len(matching)==1 and row["mode"] in ("EMBEDDED","F3","AUTO") and receipt is None:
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
                if receipt is None:
                    row["source"]="NO_VERIFIED_CAPTURE" if not matching else "AMBIGUOUS_CAPTURE"
                    continue
                row["source"]="EXTERNAL_VERIFIED";row["language"]=safe(receipt.language);row["source_cues"]=receipt.cues
                row["source_file_delta_ms"]=ms(pathlib.Path(receipt.file))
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
            ids={"MAI_ANH":"mai_anh_v3turbo_385_int8_cpu8_avd1","HA_MY":"duyen_ha_my_v3turbo_385_int8_cpu8_avd1_ba9a7cb7"}
            for label,vid in ids.items():
                allv=[v for k,v in traces if k=="VOICEOVER_STATUS" and v.get("code")=="VOICEOVER_WAV_COMMITTED" and v.get("source_sha256")==voice_sha and v.get("voice_id")==vid and all(type(v.get(q)) is int for q in ("epoch_ms","duration_ms","build_ms","start_ms","end_ms","cue_number"))]
                fresh=[v for v in allv if t0*1000<=v["epoch_ms"]<=time.time()*1000+1000]
                retained=[v for v in allv if v["epoch_ms"]<t0*1000]
                # Deduplicate exact observed time-window per voice, not raw cue IDs.
                unique={(v["start_ms"],v["end_ms"],v["cue_number"]):v for v in fresh}
                vals=list(unique.values())
                x=row["voice_profiles"][label];x.update(fresh_commits=len(vals),retained_trace_commits=len(retained))
                req=[v["epoch_ms"] for k,v in traces if k=="VOICEOVER_STATUS" and v.get("code")=="VOICEOVER_REQUESTED" and v.get("source_sha256")==voice_sha and v.get("voice_id")==vid and type(v.get("epoch_ms")) is int and v["epoch_ms"]>=t0*1000]
                started=[v["epoch_ms"] for k,v in traces if k=="VOICEOVER_STATUS" and v.get("code")=="VOICEOVER_REVISION_STARTED" and v.get("source_sha256")==voice_sha and v.get("voice_id")==vid and type(v.get("epoch_ms")) is int and v["epoch_ms"]>=t0*1000]
                if req:x["first_request_delta_ms"]=round(min(req)-t0*1000)
                if started:x["first_worker_start_delta_ms"]=round(min(started)-t0*1000)
                if vals:
                    if req and min(req)<=min(v["epoch_ms"] for v in vals):x["request_to_first_wav_ms"]=min(v["epoch_ms"] for v in vals)-min(req)
                    duration=sum(v["duration_ms"] for v in vals);build=sum(v["build_ms"] for v in vals)
                    x.update(first_commit_delta_ms=round(min(v["epoch_ms"] for v in vals)-t0*1000),last_commit_delta_ms=round(max(v["epoch_ms"] for v in vals)-t0*1000),build_ms=build,audio_ms=duration,rtf=round(build/duration,4) if duration else None,median_build_ms=round(statistics.median(v["build_ms"] for v in vals)),p95_build_ms=sorted(v["build_ms"] for v in vals)[(95*len(vals)+99)//100-1],first_cue_start_ms=min(v["start_ms"] for v in vals),last_cue_end_ms=max(v["end_ms"] for v in vals),audio_longer_than_cue=sum(v["duration_ms"]>v["end_ms"]-v["start_ms"] for v in vals))
            # Verify current plan against the existing committed WAV files.
            # The source hash is from the verified checkpoint, never filename inference.
            try:
                from voiceover_revision import plan_voiceover
                from voiceover_audio_store import VoiceoverWavStore
                from progressive_handoff import SubtitleRevision
                from cue_pipeline import parse_cues
                if row["source"]=="EXTERNAL_VERIFIED":
                    mapped=rev
                else:
                    keys={v.get("media_key") for k,v in traces if k=="VOICEOVER_STATUS" and v.get("code")=="VOICEOVER_WAV_COMMITTED" and v.get("source_sha256")==voice_sha and isinstance(v.get("media_key"),str)}
                    if len(keys)!=1:raise ValueError("VOICE_MEDIA_BINDING_UNVERIFIED")
                    cues=parse_cues(agg.payload,"srt")
                    mapped=SubtitleRevision(len(agg.ordinals),voice_sha,keys.pop(),"srt",len(agg.ordinals),agg.indexed_count,cues[-1].end_ms,agg.sha256,agg.payload,coverage="embedded_index",embedded_ordinals=agg.ordinals,embedded_voice_runs=agg.voice_runs)
                if mapped is None:raise ValueError("NO_VERIFIED_VI")
                plans={label:plan_voiceover(mapped,voice_id=vid).new_cues for label,vid in ids.items()}
                # Existing WAV store is local; discover candidate directories by
                # exact plan-key files, with a bounded traversal of project data only.
                plan_keys={c.tts_key for units in plans.values() for c in units}
                import collections
                locations=set();visited=0
                queue=collections.deque([(base,0)])
                pruned={"app",".git","node_modules","site-packages","models","auto-lean120-state",".native-v13",".embedded-en","__pycache__","venv",".venv","profiles","logs","diagnostics","checkpoints","training","downloads"}
                while queue and visited<3500:
                    here,depth=queue.popleft();visited+=1
                    try:
                        with os.scandir(here) as stream:
                            entries=list(stream)
                        if any(x.name.endswith(".json") and x.name[:-5] in plan_keys and x.is_file(follow_symlinks=False) for x in entries):locations.add(here)
                        if depth<5:
                            next_dirs=[(pathlib.Path(x.path),depth+1) for x in entries if x.name.lower() not in pruned and "venv" not in x.name.lower() and not re.fullmatch("[a-f0-9]{32,64}",x.name) and x.is_dir(follow_symlinks=False)]
                            for item in next_dirs:
                                if re.search("voice|wav|narrat|audio",item[0].name,re.I):queue.appendleft(item)
                                else:queue.append(item)
                    except OSError:continue
                row["wav_store_scan"]={"dirs":visited,"stores":len(locations),"bounded":bool(queue)}
                if not locations:raise ValueError("EXACT_WAV_STORE_UNLOCATED")
                verified={}
                for label,units in plans.items():
                    quality=[];samples={};verified[label]=(quality,samples)
                    x=row["voice_profiles"][label];x["planned_units"]=len(units);x["planned_cues"]=sum(c.covered_count for c in units)
                    x.update(verified_wavs=0,verified_cues=0,invalid_wavs=0,missing_wavs=0,verified_audio_ms=0)
                    deltas=[];fit=[]
                    for c in units:
                        hits=[d for d in locations if (d/(c.tts_key+".json")).is_file() or (d/(c.tts_key+".wav")).is_file()]
                        if len(hits)!=1:
                            if hits:x["invalid_wavs"]+=1
                            else:x["missing_wavs"]+=1
                            continue
                        try:
                            store=VoiceoverWavStore(hits[0]);result=store.read_verified(c)
                            if result is None:raise ValueError("CACHE_MISSING")
                            rec,payload=result
                            q=analyze(c,rec,payload);quality.append(q)
                            if 3<=len(words(c.text))<=25 and 900<=rec.duration_ms<=6500:
                                samples[q["key"]]=(c,hits[0])
                            x["verified_wavs"]+=1;x["verified_cues"]+=c.covered_count;x["verified_audio_ms"]+=rec.duration_ms
                            deltas.append(ms(hits[0]/(c.tts_key+".json")));fit.append(rec.duration_ms/max(1,c.end_ms-c.start_ms))
                        except Exception:x["invalid_wavs"]+=1
                    if deltas:
                        x["earliest_verified_wav_delta_ms"]=min(deltas);x["latest_verified_wav_delta_ms"]=max(deltas)
                        x["verified_duration_exceeds_cue"]=sum(v>1 for v in fit)
                        x["verified_duration_ratio_median"]=round(statistics.median(fit),3)
                row["acoustic_quality"]={k:stats(v[0]) for k,v in verified.items()}
                ma,hm=verified["MAI_ANH"],verified["HA_MY"]
                left={r["key"]:r for r in ma[0]};right={r["key"]:r for r in hm[0]}
                same=sorted(set(left)&set(right))
                row["paired_quality"]={"same_units":len(same),"MAI_ANH":stats([left[k] for k in same]),"HA_MY":stats([right[k] for k in same])}
                # Examine source wording/timing locally. No raw text or PCM crosses GitHub.
                if same:
                    row["paired_quality"]["ha_my_longer"]=sum(right[k]["duration"]>left[k]["duration"] for k in same)
                    row["paired_quality"]["median_hm_minus_ma_ms"]=round(statistics.median(right[k]["duration"]-left[k]["duration"] for k in same))
                eligible=sorted(set(ma[1])&set(hm[1]))
                if eligible:
                    chosen=[eligible[i] for i in sorted(set(round(k*(len(eligible)-1)/max(1,min(3,len(eligible))-1)) for k in range(min(3,len(eligible)))))]
                    for label,pair in (("MAI_ANH",ma),("HA_MY",hm)):
                        asr_groups[film+"_"+label]=[(pair[1][key][0],VoiceoverWavStore(pair[1][key][1]).read_verified(pair[1][key][0])[1]) for key in chosen]
                elif hm[1]:
                    eligible=sorted(hm[1])
                    chosen=[eligible[i] for i in sorted(set(round(k*(len(eligible)-1)/max(1,min(3,len(eligible))-1)) for k in range(min(3,len(eligible)))))]
                    asr_groups[film+"_HA_MY"]=[(hm[1][key][0],VoiceoverWavStore(hm[1][key][1]).read_verified(hm[1][key][0])[1]) for key in chosen]
            except Exception as exc:row["wav_verification"]=safe(str(exc)) if isinstance(exc,ValueError) else type(exc).__name__
            row["scope"]="VERIFIED_CHECKPOINT"
            row["provider_elapsed_ms"]=sum(v[-1] for v in row["provider"])
            row["provider_windows"]=len(row["provider"])
            row["capture_elapsed_ms"]=sum(v[2] for v in row["steps"])
            row["embedded_translate_elapsed_ms"]=sum(v[3] for v in row["steps"])
            row["segments"]=row["segments"][:5]+row["segments"][-2:] if len(row["segments"])>7 else row["segments"]
            row["snapshots"]=row["snapshots"][:3]+row["snapshots"][-2:] if len(row["snapshots"])>5 else row["snapshots"]
            row["steps"]=row["steps"][:3]+row["steps"][-2:] if len(row["steps"])>5 else row["steps"]
            row["provider"]=row["provider"][:3]+row["provider"][-2:] if len(row["provider"])>5 else row["provider"]
        except Exception as exc:
            row["scope"]="READ_INCOMPLETE";row["reason"]=safe(str(exc))
    try:out["local_asr"]=asr_compare(base,asr_groups)
    except Exception as exc:out["local_asr"]={"status":"LOCAL_ASR_UNAVAILABLE","error":type(exc).__name__}
try:main()
except Exception:out["health"]="READ_INCOMPLETE"
print(json.dumps(out,separators=(",",":")))
'@
$f=Join-Path $PSScriptRoot 'g1-readonly.py'
try{
 [IO.File]::WriteAllText($f,$python,[Text.UTF8Encoding]::new($false))
 $rows=@(& py -3 -I -B $f $root 2>$null)
 if($LASTEXITCODE -ne 0 -or $rows.Count -ne 1){throw 'DIAGNOSTIC_PYTHON_FAILED'}
 $v=$rows[0]|ConvertFrom-Json
 if($v.status -cnotmatch '^[A-Z_]{3,64}$'){throw 'DIAGNOSTIC_STATUS_INVALID'}
 $doc=[ordered]@{schema='TTV-G1-READONLY-BENCHMARK-V1';nonce=$q.nonce;source_commit=$q.source_commit;summary=$v}
 $bytes=[Text.UTF8Encoding]::new($false).GetBytes(($doc|ConvertTo-Json -Depth 15 -Compress))
 if($bytes.Length -gt 32768){throw 'DIAGNOSTIC_SUMMARY_TOO_LARGE'}
 $dest=Join-Path $spool ('Receipts\g1-benchmark-'+$q.nonce+'.json')
 $stream=[IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
 try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
}finally{Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue}
