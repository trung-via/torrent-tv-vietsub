# F3 read-only benchmark: exact recent F3 event after original PLAY E2; no playback or provider mutation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import ast, hashlib, json, os, pathlib, re, time, sys, subprocess, statistics, xml.etree.ElementTree as ET
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler
class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self,*args): return None
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"
owner=root/"OwnerBridge"
out=dict(scope="UNVERIFIED",event="NONE",retry="NONE",mode="NONE",p4="NONE",layout="UNVERIFIED",cache="UNVERIFIED",header="UNKNOWN",tail="UNKNOWN",en=-1,index=-1,segments=-1,vi_committed=-1,pieces=-1,complete=-1,claims=0,dispatches=0,search_markers=0,reason="NONE",event_steps=0,event_en=-1,event_vi=-1,pid_p4_activate=0,pid_p4_200=0,pid_p4_204=0,en_near=-1,vi_near=-1,index_near=-1,en_end_ms=-1,vi_end_ms=-1,voice_near=-1,voice_end_ms=-1,voice_a_ready=-1,voice_b_ready=-1,voice_a_near=-1,voice_b_near=-1,voice_a_bad=-1,voice_b_bad=-1,voice_a_end_ms=-1,voice_b_end_ms=-1,voice_a_missing_ms=-1,voice_b_missing_ms=-1,pid_voice_fail=0,pid_voice_partial=0,pid_voice_yield=0,pid_voice_register_fail=0,trace_read_ok=0,block_reason="NONE",pid_voice_manifest=0,pid_voice_wav=0,pid_voice_source_hold=0,pid_voice_verify_hold=0,key_read="UNVERIFIED",block_type="UNKNOWN",block_site="UNKNOWN",block_line=-1,voice_a_sample=0,voice_b_sample=0,voice_a_build_ms=0,voice_b_build_ms=0,voice_a_audio_ms=0,voice_b_audio_ms=0,voice_a_inflight=0,voice_b_inflight=0,voice_a_prefix_ms=-1,voice_b_prefix_ms=-1,history_claims=0,voice_b_total=-1,voice_b_verified=-1,voice_b_60_ready=-1,voice_b_60_total=-1,voice_b_120_ready=-1,voice_b_120_total=-1,new_wav_count=0,new_wav_build_ms=0,new_wav_audio_ms=0,cunk_new_wav_count=0,cunk_new_wav_build_ms=0,cunk_new_wav_audio_ms=0,bench_candidates=0,bench_age_ms=-1,bench_en_ms=-1,bench_first_segment_ms=-1,bench_vi_ms=-1,bench_wav_ms=-1,bench_wav_start_ms=-1,bench_prior_en=0,bench_prior_vi=0,bench_prior_wav=0,bench_first_wav_build_ms=-1,bench_first_wav_duration_ms=-1,bench_event_new=0,bench_voice_a=0,bench_voice_b=0,bench_exact_new_count=0,bench_exact_build_ms=0,bench_exact_audio_ms=0,bench_tv_overlay_ms=-1,bench_tv_audio_marks=0,bench_tv_log_read=0,ffv_step_count=0,ffv_first_capture_ms=-1,ffv_first_translate_ms=-1,ffv_first_new_en=-1,ffv_progress_retry=0,ffv_first_en_count=-1,ffv_first_segment_count=-1,ffv_capture_sum_ms=0,ffv_translate_sum_ms=0,f3_capture2_ms=-1,f3_capture2_count=-1,f3_en128_ms=-1,f3_segment2_ms=-1,f3_segment2_count=-1,f3_vi2_first_ms=-1,f3_vi2_last_ms=-1,f3_vi2_batches=-1,f3_step2_capture_ms=-1,f3_step2_translate_ms=-1,f3_step2_new_en=-1,f3_step3_capture_ms=-1,f3_step3_translate_ms=-1,f3_step3_new_en=-1)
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
    start,epoch=starts[-1];history=ls[:];ls=ls[start+1:]
    dispatch=[i for i,l in enumerate(ls) if "OWNER_FULL_TRACE 'P3_SELECTION_ACCEPTED'" in l and "'status': 'DISPATCH'" in l]
    out["dispatches"]=len(dispatch)
    # Existing blocked event predates this PID. Use a retained exact claim
    # from the bounded log, but keep all new activity counters PID-local.
    claimed=set()
    historical=set()
    for line in history:
        if not line.startswith("OWNER_FULL_TRACE 'P2_EVENT_CLAIMED' "):continue
        try:
            ctx=ast.literal_eval(line.split(" ",2)[2])
            eid=ctx.get("event_id","")
            if re.fullmatch("[a-f0-9]{32}",eid):historical.add(eid)
        except Exception:continue
    out["pid_p4_activate"]=sum("'code': 'P4_ACTIVATE_HTTP_200'" in l and "P4_DELIVERY_STATUS" in l for l in ls)
    out["pid_p4_200"]=sum("'code': 'P4_REVISION_HTTP_200'" in l and "P4_DELIVERY_STATUS" in l for l in ls)
    out["pid_p4_204"]=sum("'code': 'P4_REVISION_HTTP_204'" in l and "P4_DELIVERY_STATUS" in l for l in ls)
    out["pid_voice_fail"]=sum("VOICEOVER_CUE_FAILED_" in l or "VOICEOVER_TTS_HOLD_SUBTITLE_UNAFFECTED" in l for l in ls)
    out["pid_voice_partial"]=sum("VOICEOVER_COVERAGE_PARTIAL" in l for l in ls)
    out["pid_voice_yield"]=sum("VOICEOVER_YIELD_TO_CURRENT_FILM" in l for l in ls)
    out["pid_voice_register_fail"]=sum("VOICEOVER_AUDIO_REGISTRATION_FAILED" in l for l in ls)
    for key,code in (("pid_voice_manifest","P4_VOICE_MANIFEST_HTTP_200"),("pid_voice_wav","P4_VOICE_WAV_HTTP_200"),("pid_voice_source_hold","P4_VOICE_CURRENT_SOURCE_HOLD"),("pid_voice_verify_hold","P4_VOICE_VERIFICATION_HOLD")):
        out[key]=sum("P4_DELIVERY_STATUS" in l and "'code': '"+code+"'" in l for l in ls)
    for line in ls:
        if not line.startswith("OWNER_FULL_TRACE 'P2_EVENT_CLAIMED' "):continue
        try:
            eid=ast.literal_eval(line.split(" ",2)[2]).get("event_id","")
            if re.fullmatch("[a-f0-9]{32}",eid):claimed.add(eid)
        except Exception:continue
    # Count only newly committed WAVs reported by the current PID.
    new=[]
    seen=set()
    for line in ls:
        if not line.startswith("OWNER_FULL_TRACE 'VOICEOVER_STATUS' "):continue
        try:
            v=ast.literal_eval(line.split(" ",2)[2])
            if v.get("code")!="VOICEOVER_WAV_COMMITTED":continue
            if not re.fullmatch(r"media\.[a-f0-9]{64}",v.get("media_key","")) or not re.fullmatch("[a-f0-9]{64}",v.get("source_sha256","")):continue
            if not re.fullmatch("[A-Za-z0-9_-]{1,64}",v.get("voice_id","")):continue
            if any(type(v.get(k)) is not int for k in ("cue_number","build_ms","duration_ms","start_ms","end_ms")):continue
            if not 0<=v["build_ms"]<=180000 or not 0<v["duration_ms"]<=120000:continue
            key=(v["media_key"],v["source_sha256"],v["voice_id"],v["cue_number"],v["start_ms"],v["end_ms"])
            if key in seen:continue
            seen.add(key);new.append(v)
        except Exception:continue
    out["new_wav_count"]=len(new)
    out["new_wav_build_ms"]=sum(v["build_ms"] for v in new)
    out["new_wav_audio_ms"]=sum(v["duration_ms"] for v in new)
    if not claimed:return
    # Require a single new event in the last 30 minutes, never an old retry.
    hits=[]
    inbox=owner/"inbox"
    for p in inbox.glob("event-*"):
        if p.suffix not in (".json",".review",".blocked",".done"):continue
        try:
            e=read(p,8192);a=e.get("authorized_selection",{})
            if a.get("source_mode")!="embedded":continue
            # Match only the Human-supplied public title/year locally; never emit filename.
            title_tokens=re.findall(r"[a-z0-9]+",str(e.get("selected_video_filename","")).lower())
            if "odyssey" not in title_tokens or "2026" not in title_tokens:continue
            eid=e.get("event_id","");fp=e.get("source_fingerprint","")
            if not max(epoch,1796660761)<=p.stat().st_mtime<=time.time():continue
            if eid not in claimed or e.get("schema")!="TTV-OWNER-VIDEO-EVENT-V4" or not re.fullmatch("[a-f0-9]{32}",eid) or p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{64}",fp):continue
            if not re.fullmatch("[a-f0-9]{40}|[a-f0-9]{64}",a.get("torrent_hash","")) or type(a.get("file_index")) is not int or not isinstance(a.get("server_id"),str):continue
            if hashlib.sha256("\0".join((a["server_id"],a["torrent_hash"],str(a["file_index"]))).encode()).hexdigest()!=fp:continue
            hits.append((p,e,a))
        except Exception:continue
    out["bench_candidates"]=len(hits)
    if len(hits)!=1:
        out["scope"]="NO_UNIQUE_MANUAL_EVENT" if not hits else "MULTIPLE_MANUAL_EVENTS"
        return
    p,e,a=hits[0];eid=e["event_id"];fp=e["source_fingerprint"];th=a["torrent_hash"];idx=a["file_index"]
    out["scope"]="UNIQUE_RECENT_MANUAL";out["mode"]="EMBEDDED"
    t0=p.stat().st_mtime
    out["bench_age_ms"]=round((time.time()-t0)*1000)
    out["bench_event_new"]=1
    def delta(t):return round((t-t0)*1000) if t>=t0 else -1
    out["event"]={".json":"PENDING",".review":"REVIEW",".blocked":"BLOCKED",".done":"DONE"}[p.suffix]
    out["claims"]=sum("P2_EVENT_CLAIMED" in l and eid in l for l in ls)
    out["history_claims"]=sum("P2_EVENT_CLAIMED" in l and eid in l for l in history)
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
    # EF-R05E result trace binds exact event, source and original TV session.
    for line in ls:
        if not line.startswith("OWNER_FULL_TRACE 'P2_EMBEDDED_CAPTURE' "):continue
        try:
            ctx=ast.literal_eval(line.split(" ",2)[2])
            if (ctx.get("event_id")!=eid or ctx.get("source_fingerprint")!=fp
                    or ctx.get("tv_session_id")!=e.get("tv_session_id")):continue
            reason=ctx.get("reason","")
            if not re.fullmatch("SMART_SEEK_[A-Z0-9_]{1,80}",reason):continue
            if type(ctx.get("en")) is not int or type(ctx.get("vi")) is not int:continue
            out["reason"]=reason;out["event_steps"]+=1
            out["event_en"]=ctx["en"];out["event_vi"]=ctx["vi"]
        except Exception:continue
    # AVD-12 exact-event timing, never mix other films' step latency.
    for line in ls:
        if not line.startswith("OWNER_FULL_TRACE 'P2_EMBEDDED_STEP_TIMING' "):continue
        try:
            v=ast.literal_eval(line.split(" ",2)[2])
            if (v.get("event_id")!=eid or v.get("source_fingerprint")!=fp
                    or v.get("tv_session_id")!=e.get("tv_session_id")):continue
            c,t,n=v.get("capture_ms"),v.get("translate_ms"),v.get("new_en")
            if type(c) is not int or not 0<=c<=10000000 or type(n) is not int or not 0<=n<=20000:continue
            if t is not None and (type(t) is not int or not 0<=t<=10000000):continue
            if out["ffv_step_count"]==0:
                out["ffv_first_capture_ms"]=c
                out["ffv_first_translate_ms"]=t if t is not None else -1
                out["ffv_first_new_en"]=n
            if out["ffv_step_count"] in (1,2):
                tag="f3_step"+str(out["ffv_step_count"]+1)
                out[tag+"_capture_ms"]=c
                out[tag+"_translate_ms"]=t if t is not None else -1
                out[tag+"_new_en"]=n
            out["ffv_step_count"]+=1
            out["ffv_capture_sum_ms"]+=c
            out["ffv_translate_sum_ms"]+=t or 0
            out["ffv_progress_retry"]+=int(v.get("progress_retry") is True)
        except Exception:continue
    # Bind traceback to the exact P2 event header; emit only fixed code tokens.
    if p.suffix==".blocked":
        out["block_reason"]="UNCLASSIFIED"
        for i,line in enumerate(history):
            if not line.startswith("OWNER_FULL_TRACE 'P2_EVENT_BLOCKED' "):continue
            try:
                ctx=ast.literal_eval(line.split(" ",2)[2])
                if ctx.get("event_id")!=eid or ctx.get("source_fingerprint")!=fp or ctx.get("tv_session_id")!=e.get("tv_session_id"):continue
            except Exception:continue
            for item in history[i+1:i+121]:
                if item.startswith("OWNER_FULL_TRACE "):break
                m=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*): ((?:SMART_SEEK|AUTO_LEAN120|LEAN120|P4|VOICEOVER|V3|DUAL|AGY|OWNER_BRIDGE|BAD_SUBTITLE|TV_SUBTITLE)_[A-Z0-9_]{1,80})",item.strip())
                if m:out["block_reason"]=m.group(1)
                # Parser leaf errors can be bare enum tokens, not SMART_SEEK_*.
                leaf=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*\.)?SmartSeekUnavailable: ([A-Z0-9_]{1,80})",item.strip())
                if leaf and leaf.group(1) in ["INVALID_VINT","SMART_SEEK_AGGREGATE_CALLBACK_INVALID","SMART_SEEK_BLOCKGROUP_REQUIRED","SMART_SEEK_BLOCK_INVALID","SMART_SEEK_CACHE_IDENTITY","SMART_SEEK_CACHE_PIECE_INVALID","SMART_SEEK_CAPTURE_LIMIT","SMART_SEEK_CHECKPOINT_COMMIT_FAILED","SMART_SEEK_CHECKPOINT_CONFLICT","SMART_SEEK_CHECKPOINT_CUE_INVALID","SMART_SEEK_CHECKPOINT_IDENTITY","SMART_SEEK_CHECKPOINT_INDEX_INVALID","SMART_SEEK_CHECKPOINT_INVALID","SMART_SEEK_CHECKPOINT_ROOT_INVALID","SMART_SEEK_CHECKPOINT_SIZE","SMART_SEEK_CHECKPOINT_SOURCE_AMBIGUOUS","SMART_SEEK_CLUSTER_INVALID","SMART_SEEK_CLUSTER_TIME_MISSING","SMART_SEEK_CUE_DURATION_UNVERIFIED","SMART_SEEK_CUE_INVALID","SMART_SEEK_CUE_POSITION_INVALID","SMART_SEEK_CUE_POSITION_MISSING","SMART_SEEK_CUE_TIMESTAMP_MISMATCH","SMART_SEEK_CUE_TIME_MISSING","SMART_SEEK_DUPLICATE_BLOCK","SMART_SEEK_DUPLICATE_DURATION","SMART_SEEK_ELEMENT_SIZE_UNSUPPORTED","SMART_SEEK_EN_TEXT_TRACK_NOT_FOUND","SMART_SEEK_EN_TRACK_AMBIGUOUS","SMART_SEEK_INDEX_METADATA_MISSING","SMART_SEEK_INDEX_TOO_LARGE","SMART_SEEK_MEDIA_CHANGED","SMART_SEEK_MEDIA_INVALID","SMART_SEEK_METADATA_INVALID","SMART_SEEK_METADATA_SIZE","SMART_SEEK_METADATA_UNAVAILABLE","SMART_SEEK_NOT_MATROSKA","SMART_SEEK_NO_INDEX_POINTS","SMART_SEEK_PAYLOAD_UNSUPPORTED","SMART_SEEK_PIECE_MAPPING_CHANGED","SMART_SEEK_PIECE_MAPPING_UNVERIFIED","SMART_SEEK_RANGE_INVALID","SMART_SEEK_RANGE_IO","SMART_SEEK_RANGE_MISMATCH","SMART_SEEK_RANGE_SHORT","SMART_SEEK_RANGE_TIMEOUT","SMART_SEEK_READ_BUDGET","SMART_SEEK_RELATIVE_INVALID","SMART_SEEK_SEEKHEAD_INVALID","SMART_SEEK_SEEKHEAD_MISMATCH","SMART_SEEK_SEGMENT_CAPTURE_NOT_COMMITTED","SMART_SEEK_SEGMENT_CHECKPOINT_INVALID","SMART_SEEK_SEGMENT_INVALID","SMART_SEEK_SEGMENT_JOB_CHANGED","SMART_SEEK_SEGMENT_ORDINAL_INVALID","SMART_SEEK_SEGMENT_VI_INVALID","SMART_SEEK_SELECTED_MEDIA_INVALID","SMART_SEEK_SIZE_INVALID","SMART_SEEK_TIMESTAMP_SCALE_INVALID","SMART_SEEK_TIME_BUDGET","SMART_SEEK_TRACK_NUMBER_INVALID","SMART_SEEK_WAIT_CACHE","TRUNCATED_EBML","UNKNOWN_ELEMENT_SIZE"]:out["block_reason"]=leaf.group(1)
                smart_frame=re.search(r'owner_embedded_smart_seek\.py", line (\d+), in [A-Za-z_][A-Za-z0-9_]*r', in ([A-Za-z_][A-Za-z0-9_]*)$',item.strip())
                if frame and frame.group(1) in {"run_claimed","selected_media","_embedded_step","capture_embedded","selected_capture","capture","_cue","get","read_index","_range","_track","translate_segments","prepare_segments","aggregate_segments","_validate_capture","save_capture","read_segments","run_embedded_segment","_run","commit","_committed_revision","_current","refresh","deliver","publish","_resolve_embedded","verify_mode"}:
                    out["block_site"]=frame.group(1)
                exc=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*\.)?(SmartSeekUnavailable|ValueError|TypeError|KeyError|OSError|RuntimeError|TimeoutError|FileNotFoundError|PermissionError|P3ReadyRejected|Lean120PreflightUnavailable|JSONDecodeError|HTTPError|URLError|AttributeError|IndexError):.*",item.strip())
                if exc:out["block_type"]=exc.group(1)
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
            first=min(captures,key=lambda x:x.stat().st_mtime)
            firstdoc=read(first,16777216)
            if hashlib.sha256(json.dumps(firstdoc["payload"],sort_keys=True,ensure_ascii=False,separators=(",",":")).encode("utf-8")).hexdigest()==firstdoc["sha256"] and firstdoc["payload"]["index"]==pl["index"]:
                out["bench_en_ms"]=delta(first.stat().st_mtime)
                out["bench_prior_en"]=int(first.stat().st_mtime<t0)
                out["ffv_first_en_count"]=len(firstdoc["payload"]["cues"])
            valid=[]
            for f in sorted(captures,key=lambda x:x.name):
                v=read(f,16777216);payload=v["payload"]
                if payload["index"]!=pl["index"] or hashlib.sha256(json.dumps(payload,sort_keys=True,ensure_ascii=False,separators=(",",":")).encode("utf-8")).hexdigest()!=v["sha256"]:continue
                if f.stat().st_mtime>=t0:valid.append((f.stat().st_mtime,len(payload["cues"])))
            if len(valid)>1:
                out["f3_capture2_ms"]=delta(valid[1][0]);out["f3_capture2_count"]=valid[1][1]
            ready=[ts for ts,n in valid if n>=128]
            if ready:out["f3_en128_ms"]=delta(min(ready))
            segs=[x for x in folder.glob("segment-*.json") if re.fullmatch(r"segment-\d{5}\.json",x.name)]
            out["segments"]=len(segs)
            batches=[]
            if segs:out["bench_first_segment_ms"]=delta(min(f.stat().st_mtime for f in segs))
            for f in segs:
                q=read(f,8192)
                if q.get("schema")!="TTV-EMBEDDED-SEGMENT-V1" or not re.fullmatch("[a-f0-9]{64}",q.get("job","")):raise ValueError("SEGMENT")
                if f.name=="segment-00001.json" and isinstance(q.get("ordinals"),list):out["ffv_first_segment_count"]=len(q["ordinals"])
                job=root/"P2"/"auto-lean120-state"/q["job"]
                # Count only committed batch files, not tentative provider replies.
                bs=[b for b in job.glob("batch-*.json") if re.fullmatch(r"batch-\d{4}\.json",b.name) and not b.is_symlink()]
                out["vi_committed"]+=len(bs)
                if f.name=="segment-00002.json":
                    out["f3_segment2_ms"]=delta(f.stat().st_mtime)
                    out["f3_segment2_count"]=len(q["ordinals"])
                    out["f3_vi2_batches"]=len(bs)
                    if bs:
                        out["f3_vi2_first_ms"]=delta(min(b.stat().st_mtime for b in bs))
                        out["f3_vi2_last_ms"]=delta(max(b.stat().st_mtime for b in bs))
                batches.extend(bs)
            if batches:
                first=min(batches,key=lambda x:x.stat().st_mtime)
                out["bench_vi_ms"]=delta(first.stat().st_mtime)
                out["bench_prior_vi"]=int(first.stat().st_mtime<t0)
    # Same installed pure read/plan functions; no call to worker.run,
    # recover_local_attempt, synthesize, or voice consumer.
    if out["en"]>0:
        try:
            poc=owner/"app"/"poc"
            for foldername in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger"):
                sys.path.insert(0,str(poc/foldername))
            from owner_embedded_smart_seek import load_capture,aggregate_segments
            from automatic_lean120_worker import AutomaticLean120Worker
            from lean120_api import load_profile
            from progressive_handoff import SubtitleRevision
            from cue_pipeline import parse_cues
            from voiceover_revision import plan_voiceover,ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID
            from voiceover_audio_store import VoiceoverWavStore
            rootcache=root/"subtitle-trials"
            saved=load_capture(rootcache,fp,pl["index"]["file_size"])
            if saved is None:raise ValueError("CAPTURE")
            worker=AutomaticLean120Worker(state_root=root/"P2"/"auto-lean120-state",
                profile=load_profile(poc/"p2-aisub"/"translator_profile.json"),
                glossary={},first_window_cues=20,preserve_hydrogen_jobs=True)
            lo,hi=99000,129000
            out["en_near"]=sum(a<hi and b>lo for _,a,b,_ in saved.cues)
            out["index_near"]=sum(lo<=round(x[0]*saved.index.scale/1000000)<hi for x in saved.index.points)
            out["en_end_ms"]=max((b for _,a,b,_ in saved.cues),default=0)
            agg=aggregate_segments(rootcache,saved,worker)
            if agg is not None:
                cues=parse_cues(agg.payload,"srt")
                out["vi_near"]=sum(c.start_ms<hi and c.end_ms>lo for c in cues)
                out["vi_end_ms"]=max(c.end_ms for c in cues)
                doc={"schema":"TTV-P4-EMBEDDED-INDEX-V1","fingerprint":fp,
                     "size":saved.index.file_size,"track":saved.index.track,"index":saved.index.sha256}
                src=hashlib.sha256(json.dumps(doc,sort_keys=True,separators=(",",":")).encode("ascii")).hexdigest()
                # Native key comes from the exact Embedded source digest in
                # the existing app's private preferences. Do not export XML,
                # key, serial, source text or perform any TV mutation.
                def native_key():
                    adb=pathlib.Path(r"C:\TOOL\Android-SDK\platform-tools\adb.exe")
                    if not adb.is_file():return "ADB_MISSING",None
                    def call(*args):
                        return subprocess.run([str(adb),*args],capture_output=True,timeout=5,check=False)
                    # Caller is Owner. Avoid starting an absent ADB daemon.
                    proc=subprocess.run(["tasklist","/FI","IMAGENAME eq adb.exe","/NH"],capture_output=True,timeout=3)
                    if b"adb.exe" not in proc.stdout.lower():return "ADB_NOT_RUNNING",None
                    devices=call("devices")
                    rows=[l.split()[0] for l in devices.stdout.decode("ascii","replace").splitlines() if re.fullmatch(r"\S+\s+device\s*",l)]
                    if devices.returncode or len(rows)!=1:return "DEVICE_UNBOUND",None
                    serial=rows[0];pkg="com.spacesarmat.omp.test"
                    model=call("-s",serial,"shell","getprop","ro.product.model")
                    abi=call("-s",serial,"shell","getprop","ro.product.cpu.abi")
                    if model.stdout.strip()!=b"MiTV-ASTR0" or abi.stdout.strip()!=b"armeabi-v7a":return "DEVICE_MISMATCH",None
                    prefs=call("-s",serial,"exec-out","run-as",pkg,"cat","shared_prefs/p1-production-subtitles.xml")
                    if prefs.returncode or not 0<len(prefs.stdout)<=1048576:return "PREFS_UNAVAILABLE",None
                    doc=ET.fromstring(prefs.stdout)
                    keys={v.attrib["name"][9:] for v in doc.findall("string") if re.fullmatch(r"embedded\.media\.[a-f0-9]{64}",v.attrib.get("name","")) and v.text==src}
                    if len(keys)!=1:return "SOURCE_KEY_NOT_UNIQUE",None
                    return "NATIVE_SOURCE_MATCH",keys.pop()
                try:out["key_read"],mk=native_key()
                except Exception:out["key_read"]="PREFS_UNAVAILABLE";mk=None
                if mk is None:return
                exact=[v for v in new if v["media_key"]==mk and v["source_sha256"]==src and v["voice_id"] in (ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID)]
                out["bench_voice_a"]=sum(v["voice_id"]==ADAPTIVE_VOICE_ID for v in exact)
                out["bench_voice_b"]=sum(v["voice_id"]==HA_MY_VOICE_ID for v in exact)
                selected=ADAPTIVE_VOICE_ID if out["bench_voice_a"] and not out["bench_voice_b"] else HA_MY_VOICE_ID if out["bench_voice_b"] and not out["bench_voice_a"] else None
                exact=[v for v in exact if selected is None or v["voice_id"]==selected]
                out["bench_exact_new_count"]=len(exact)
                out["bench_exact_build_ms"]=sum(v["build_ms"] for v in exact)
                out["bench_exact_audio_ms"]=sum(v["duration_ms"] for v in exact)
                out["cunk_new_wav_count"]=len(exact)
                out["cunk_new_wav_build_ms"]=sum(v["build_ms"] for v in exact)
                out["cunk_new_wav_audio_ms"]=sum(v["duration_ms"] for v in exact)
                rev=SubtitleRevision(len(cues),src,mk,"srt",len(cues),agg.indexed_count,
                    cues[-1].end_ms,agg.sha256,agg.payload,coverage="embedded_index",
                    embedded_ordinals=agg.ordinals,embedded_voice_runs=agg.voice_runs)
                store=VoiceoverWavStore(rootcache/"vieneu-mai-anh-wav")
                first_wavs=[]
                for voice,label in ((ADAPTIVE_VOICE_ID,"a"),(HA_MY_VOICE_ID,"b")):
                    units=plan_voiceover(rev,voice_id=voice).new_cues
                    near=[u for u in units if u.start_ms<hi and u.end_ms>lo]
                    out["voice_near"]=len(near)
                    out["voice_end_ms"]=max((u.end_ms for u in units),default=0)
                    ready=[];bad=0;missing=[];build=[];dur=[];inflight=0;verified=0
                    # Verify WAV hashes only for bounded near-boundary sample
                    # and preceding units; count later receipt pairs as presence.
                    for u in units:
                        try:
                            wav,rec,marker=store._paths(u)
                            if marker.is_file() and not marker.is_symlink():inflight+=1
                            receipt=store.read(u)
                            if receipt is not None:
                                verified+=1
                                if selected is None or voice==selected:first_wavs.append((rec.stat().st_mtime,u,receipt,voice))
                                # WAV's inode is the synthesis temp file; creation
                                # to committed JSON mtime is only an approximation.
                                birth=getattr(wav.stat(),"st_birthtime",None)
                                dt=(rec.stat().st_mtime-birth) if birth is not None else -1
                                if u.start_ms<hi and 0<dt<=180:
                                    build.append(round(dt*1000));dur.append(receipt.duration_ms)
                            exists=receipt is not None
                            if exists:ready.append(u)
                            else:missing.append(u)
                        except Exception:bad+=1;missing.append(u)
                    out["voice_"+label+"_ready"]=len(ready)
                    out["voice_"+label+"_near"]=sum(u.start_ms<hi and u.end_ms>lo for u in ready)
                    out["voice_"+label+"_bad"]=bad
                    out["voice_"+label+"_end_ms"]=max((u.end_ms for u in ready),default=0)
                    out["voice_"+label+"_missing_ms"]=min((u.start_ms for u in missing if u.end_ms>lo),default=-1)
                    out["voice_"+label+"_inflight"]=inflight
                    out["voice_"+label+"_sample"]=len(build)
                    out["voice_"+label+"_build_ms"]=sum(build)
                    out["voice_"+label+"_audio_ms"]=sum(dur)
                    prefix=[]
                    ready_keys={u.tts_key for u in ready}
                    if voice==selected:
                        out["voice_b_total"]=len(units)
                        out["voice_b_verified"]=verified
                        for sec in (60,120):
                            window=[u for u in units if u.end_ms>99000 and u.start_ms<99000+sec*1000]
                            out["voice_b_"+str(sec)+"_total"]=len(window)
                            out["voice_b_"+str(sec)+"_ready"]=sum(u.tts_key in ready_keys for u in window)
                    for u in units:
                        if u.tts_key not in ready_keys:break
                        prefix.append(u.end_ms)
                    out["voice_"+label+"_prefix_ms"]=max(prefix,default=0)
                if first_wavs:
                    ts,u,receipt,first_voice=min(first_wavs,key=lambda x:x[0])
                    out["bench_wav_ms"]=delta(ts)
                    out["bench_prior_wav"]=int(ts<t0)
                    out["bench_wav_start_ms"]=u.start_ms
                    out["bench_first_wav_duration_ms"]=receipt.duration_ms
                    matches=[v for v in exact if v["voice_id"]==first_voice and v["start_ms"]==u.start_ms and v["end_ms"]==u.end_ms and v["cue_number"]==u.number]
                    if len(matches)==1:out["bench_first_wav_build_ms"]=matches[0]["build_ms"]
            out["trace_read_ok"]=1
        except Exception:
            out["trace_read_ok"]=0

try:main()
except Exception:out["scope"]="PARTIAL_READ" if out["scope"] in ("UNIQUE_RECENT_MANUAL","UNIQUE_HISTORICAL_MANUAL") else "READ_ERROR"
emit()
'@
$lines=@(& py -3 -I -B -c $py 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'EMBEDDED_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$v|Add-Member -NotePropertyName nonce -NotePropertyValue $rq.nonce
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\embedded-live-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
,item.strip())
                if smart_frame and 1<=int(smart_frame.group(1))<=2000:out["block_line"]=int(smart_frame.group(1))
                frame=re.search(r', in ([A-Za-z_][A-Za-z0-9_]*)$',item.strip())
                if frame and frame.group(1) in {"run_claimed","selected_media","_embedded_step","capture_embedded","selected_capture","capture","_cue","get","read_index","_range","_track","translate_segments","prepare_segments","aggregate_segments","_validate_capture","save_capture","read_segments","run_embedded_segment","_run","commit","_committed_revision","_current","refresh","deliver","publish","_resolve_embedded","verify_mode"}:
                    out["block_site"]=frame.group(1)
                exc=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*\.)?(SmartSeekUnavailable|ValueError|TypeError|KeyError|OSError|RuntimeError|TimeoutError|FileNotFoundError|PermissionError|P3ReadyRejected|Lean120PreflightUnavailable|JSONDecodeError|HTTPError|URLError|AttributeError|IndexError):.*",item.strip())
                if exc:out["block_type"]=exc.group(1)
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
            first=min(captures,key=lambda x:x.stat().st_mtime)
            firstdoc=read(first,16777216)
            if hashlib.sha256(json.dumps(firstdoc["payload"],sort_keys=True,ensure_ascii=False,separators=(",",":")).encode("utf-8")).hexdigest()==firstdoc["sha256"] and firstdoc["payload"]["index"]==pl["index"]:
                out["bench_en_ms"]=delta(first.stat().st_mtime)
                out["bench_prior_en"]=int(first.stat().st_mtime<t0)
                out["ffv_first_en_count"]=len(firstdoc["payload"]["cues"])
            valid=[]
            for f in sorted(captures,key=lambda x:x.name):
                v=read(f,16777216);payload=v["payload"]
                if payload["index"]!=pl["index"] or hashlib.sha256(json.dumps(payload,sort_keys=True,ensure_ascii=False,separators=(",",":")).encode("utf-8")).hexdigest()!=v["sha256"]:continue
                if f.stat().st_mtime>=t0:valid.append((f.stat().st_mtime,len(payload["cues"])))
            if len(valid)>1:
                out["f3_capture2_ms"]=delta(valid[1][0]);out["f3_capture2_count"]=valid[1][1]
            ready=[ts for ts,n in valid if n>=128]
            if ready:out["f3_en128_ms"]=delta(min(ready))
            segs=[x for x in folder.glob("segment-*.json") if re.fullmatch(r"segment-\d{5}\.json",x.name)]
            out["segments"]=len(segs)
            batches=[]
            if segs:out["bench_first_segment_ms"]=delta(min(f.stat().st_mtime for f in segs))
            for f in segs:
                q=read(f,8192)
                if q.get("schema")!="TTV-EMBEDDED-SEGMENT-V1" or not re.fullmatch("[a-f0-9]{64}",q.get("job","")):raise ValueError("SEGMENT")
                if f.name=="segment-00001.json" and isinstance(q.get("ordinals"),list):out["ffv_first_segment_count"]=len(q["ordinals"])
                job=root/"P2"/"auto-lean120-state"/q["job"]
                # Count only committed batch files, not tentative provider replies.
                bs=[b for b in job.glob("batch-*.json") if re.fullmatch(r"batch-\d{4}\.json",b.name) and not b.is_symlink()]
                out["vi_committed"]+=len(bs)
                if f.name=="segment-00002.json":
                    out["f3_segment2_ms"]=delta(f.stat().st_mtime)
                    out["f3_segment2_count"]=len(q["ordinals"])
                    out["f3_vi2_batches"]=len(bs)
                    if bs:
                        out["f3_vi2_first_ms"]=delta(min(b.stat().st_mtime for b in bs))
                        out["f3_vi2_last_ms"]=delta(max(b.stat().st_mtime for b in bs))
                batches.extend(bs)
            if batches:
                first=min(batches,key=lambda x:x.stat().st_mtime)
                out["bench_vi_ms"]=delta(first.stat().st_mtime)
                out["bench_prior_vi"]=int(first.stat().st_mtime<t0)
    # Same installed pure read/plan functions; no call to worker.run,
    # recover_local_attempt, synthesize, or voice consumer.
    if out["en"]>0:
        try:
            poc=owner/"app"/"poc"
            for foldername in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger"):
                sys.path.insert(0,str(poc/foldername))
            from owner_embedded_smart_seek import load_capture,aggregate_segments
            from automatic_lean120_worker import AutomaticLean120Worker
            from lean120_api import load_profile
            from progressive_handoff import SubtitleRevision
            from cue_pipeline import parse_cues
            from voiceover_revision import plan_voiceover,ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID
            from voiceover_audio_store import VoiceoverWavStore
            rootcache=root/"subtitle-trials"
            saved=load_capture(rootcache,fp,pl["index"]["file_size"])
            if saved is None:raise ValueError("CAPTURE")
            worker=AutomaticLean120Worker(state_root=root/"P2"/"auto-lean120-state",
                profile=load_profile(poc/"p2-aisub"/"translator_profile.json"),
                glossary={},first_window_cues=20,preserve_hydrogen_jobs=True)
            lo,hi=99000,129000
            out["en_near"]=sum(a<hi and b>lo for _,a,b,_ in saved.cues)
            out["index_near"]=sum(lo<=round(x[0]*saved.index.scale/1000000)<hi for x in saved.index.points)
            out["en_end_ms"]=max((b for _,a,b,_ in saved.cues),default=0)
            agg=aggregate_segments(rootcache,saved,worker)
            if agg is not None:
                cues=parse_cues(agg.payload,"srt")
                out["vi_near"]=sum(c.start_ms<hi and c.end_ms>lo for c in cues)
                out["vi_end_ms"]=max(c.end_ms for c in cues)
                doc={"schema":"TTV-P4-EMBEDDED-INDEX-V1","fingerprint":fp,
                     "size":saved.index.file_size,"track":saved.index.track,"index":saved.index.sha256}
                src=hashlib.sha256(json.dumps(doc,sort_keys=True,separators=(",",":")).encode("ascii")).hexdigest()
                # Native key comes from the exact Embedded source digest in
                # the existing app's private preferences. Do not export XML,
                # key, serial, source text or perform any TV mutation.
                def native_key():
                    adb=pathlib.Path(r"C:\TOOL\Android-SDK\platform-tools\adb.exe")
                    if not adb.is_file():return "ADB_MISSING",None
                    def call(*args):
                        return subprocess.run([str(adb),*args],capture_output=True,timeout=5,check=False)
                    # Caller is Owner. Avoid starting an absent ADB daemon.
                    proc=subprocess.run(["tasklist","/FI","IMAGENAME eq adb.exe","/NH"],capture_output=True,timeout=3)
                    if b"adb.exe" not in proc.stdout.lower():return "ADB_NOT_RUNNING",None
                    devices=call("devices")
                    rows=[l.split()[0] for l in devices.stdout.decode("ascii","replace").splitlines() if re.fullmatch(r"\S+\s+device\s*",l)]
                    if devices.returncode or len(rows)!=1:return "DEVICE_UNBOUND",None
                    serial=rows[0];pkg="com.spacesarmat.omp.test"
                    model=call("-s",serial,"shell","getprop","ro.product.model")
                    abi=call("-s",serial,"shell","getprop","ro.product.cpu.abi")
                    if model.stdout.strip()!=b"MiTV-ASTR0" or abi.stdout.strip()!=b"armeabi-v7a":return "DEVICE_MISMATCH",None
                    prefs=call("-s",serial,"exec-out","run-as",pkg,"cat","shared_prefs/p1-production-subtitles.xml")
                    if prefs.returncode or not 0<len(prefs.stdout)<=1048576:return "PREFS_UNAVAILABLE",None
                    doc=ET.fromstring(prefs.stdout)
                    keys={v.attrib["name"][9:] for v in doc.findall("string") if re.fullmatch(r"embedded\.media\.[a-f0-9]{64}",v.attrib.get("name","")) and v.text==src}
                    if len(keys)!=1:return "SOURCE_KEY_NOT_UNIQUE",None
                    return "NATIVE_SOURCE_MATCH",keys.pop()
                try:out["key_read"],mk=native_key()
                except Exception:out["key_read"]="PREFS_UNAVAILABLE";mk=None
                if mk is None:return
                exact=[v for v in new if v["media_key"]==mk and v["source_sha256"]==src and v["voice_id"] in (ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID)]
                out["bench_voice_a"]=sum(v["voice_id"]==ADAPTIVE_VOICE_ID for v in exact)
                out["bench_voice_b"]=sum(v["voice_id"]==HA_MY_VOICE_ID for v in exact)
                selected=ADAPTIVE_VOICE_ID if out["bench_voice_a"] and not out["bench_voice_b"] else HA_MY_VOICE_ID if out["bench_voice_b"] and not out["bench_voice_a"] else None
                exact=[v for v in exact if selected is None or v["voice_id"]==selected]
                out["bench_exact_new_count"]=len(exact)
                out["bench_exact_build_ms"]=sum(v["build_ms"] for v in exact)
                out["bench_exact_audio_ms"]=sum(v["duration_ms"] for v in exact)
                out["cunk_new_wav_count"]=len(exact)
                out["cunk_new_wav_build_ms"]=sum(v["build_ms"] for v in exact)
                out["cunk_new_wav_audio_ms"]=sum(v["duration_ms"] for v in exact)
                rev=SubtitleRevision(len(cues),src,mk,"srt",len(cues),agg.indexed_count,
                    cues[-1].end_ms,agg.sha256,agg.payload,coverage="embedded_index",
                    embedded_ordinals=agg.ordinals,embedded_voice_runs=agg.voice_runs)
                store=VoiceoverWavStore(rootcache/"vieneu-mai-anh-wav")
                first_wavs=[]
                for voice,label in ((ADAPTIVE_VOICE_ID,"a"),(HA_MY_VOICE_ID,"b")):
                    units=plan_voiceover(rev,voice_id=voice).new_cues
                    near=[u for u in units if u.start_ms<hi and u.end_ms>lo]
                    out["voice_near"]=len(near)
                    out["voice_end_ms"]=max((u.end_ms for u in units),default=0)
                    ready=[];bad=0;missing=[];build=[];dur=[];inflight=0;verified=0
                    # Verify WAV hashes only for bounded near-boundary sample
                    # and preceding units; count later receipt pairs as presence.
                    for u in units:
                        try:
                            wav,rec,marker=store._paths(u)
                            if marker.is_file() and not marker.is_symlink():inflight+=1
                            receipt=store.read(u)
                            if receipt is not None:
                                verified+=1
                                if selected is None or voice==selected:first_wavs.append((rec.stat().st_mtime,u,receipt,voice))
                                # WAV's inode is the synthesis temp file; creation
                                # to committed JSON mtime is only an approximation.
                                birth=getattr(wav.stat(),"st_birthtime",None)
                                dt=(rec.stat().st_mtime-birth) if birth is not None else -1
                                if u.start_ms<hi and 0<dt<=180:
                                    build.append(round(dt*1000));dur.append(receipt.duration_ms)
                            exists=receipt is not None
                            if exists:ready.append(u)
                            else:missing.append(u)
                        except Exception:bad+=1;missing.append(u)
                    out["voice_"+label+"_ready"]=len(ready)
                    out["voice_"+label+"_near"]=sum(u.start_ms<hi and u.end_ms>lo for u in ready)
                    out["voice_"+label+"_bad"]=bad
                    out["voice_"+label+"_end_ms"]=max((u.end_ms for u in ready),default=0)
                    out["voice_"+label+"_missing_ms"]=min((u.start_ms for u in missing if u.end_ms>lo),default=-1)
                    out["voice_"+label+"_inflight"]=inflight
                    out["voice_"+label+"_sample"]=len(build)
                    out["voice_"+label+"_build_ms"]=sum(build)
                    out["voice_"+label+"_audio_ms"]=sum(dur)
                    prefix=[]
                    ready_keys={u.tts_key for u in ready}
                    if voice==selected:
                        out["voice_b_total"]=len(units)
                        out["voice_b_verified"]=verified
                        for sec in (60,120):
                            window=[u for u in units if u.end_ms>99000 and u.start_ms<99000+sec*1000]
                            out["voice_b_"+str(sec)+"_total"]=len(window)
                            out["voice_b_"+str(sec)+"_ready"]=sum(u.tts_key in ready_keys for u in window)
                    for u in units:
                        if u.tts_key not in ready_keys:break
                        prefix.append(u.end_ms)
                    out["voice_"+label+"_prefix_ms"]=max(prefix,default=0)
                if first_wavs:
                    ts,u,receipt,first_voice=min(first_wavs,key=lambda x:x[0])
                    out["bench_wav_ms"]=delta(ts)
                    out["bench_prior_wav"]=int(ts<t0)
                    out["bench_wav_start_ms"]=u.start_ms
                    out["bench_first_wav_duration_ms"]=receipt.duration_ms
                    matches=[v for v in exact if v["voice_id"]==first_voice and v["start_ms"]==u.start_ms and v["end_ms"]==u.end_ms and v["cue_number"]==u.number]
                    if len(matches)==1:out["bench_first_wav_build_ms"]=matches[0]["build_ms"]
            out["trace_read_ok"]=1
        except Exception:
            out["trace_read_ok"]=0

try:main()
except Exception:out["scope"]="PARTIAL_READ" if out["scope"] in ("UNIQUE_RECENT_MANUAL","UNIQUE_HISTORICAL_MANUAL") else "READ_ERROR"
emit()
'@
$lines=@(& py -3 -I -B -c $py 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'EMBEDDED_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$v|Add-Member -NotePropertyName nonce -NotePropertyValue $rq.nonce
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\embedded-live-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
