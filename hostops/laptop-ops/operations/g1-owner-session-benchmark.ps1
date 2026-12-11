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
import ast,datetime,hashlib,json,pathlib,re,sys,time
root=pathlib.Path(sys.argv[1]); cache=root.parent/"subtitle-trials"; state=root.parent/"P2/auto-lean120-state"
now=time.time()
def read(p,limit=16*1024*1024):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:return {}
    return json.loads(p.read_bytes())
def stamp(t):return datetime.datetime.fromtimestamp(t,datetime.timezone.utc).isoformat(timespec="milliseconds")
def ms(p,t):
    return round((p.stat().st_mtime-t)*1000) if p.is_file() and not p.is_symlink() else None
def safe(v):
    return v if isinstance(v,str) and re.fullmatch(r"[A-Z][A-Z0-9_]{2,110}",v) else None
def episode(s):
    if not re.search(r"(?i)\bsherlock\b",s):return None
    m=re.search(r"(?i)(?:s0?2[ ._-]*e?0?([12])(?:\D|$)|2x0?([12])(?:\D|$))",s)
    return ("A" if (m.group(1) or m.group(2))=="1" else "B") if m else None
def main():
    if root.is_symlink() or cache.is_symlink() or not root.is_dir():return {"status":"PRIVATE_ROOT_UNVERIFIED"}
    with (root/"diagnostics/owner-full.log").open("rb") as f:
        n=f.seek(0,2);off=max(0,n-64*1024*1024);f.seek(off);raw=f.read(64*1024*1024)
    if off:raw=raw.partition(b"\n")[2]
    lines=raw.decode("utf-8","replace").splitlines()
    traces={}
    for i,l in enumerate(lines):
        if not l.startswith("OWNER_FULL_TRACE "):continue
        try:
            _,k,v=l.split(" ",2);k=ast.literal_eval(k);v=ast.literal_eval(v)
            if not isinstance(v,dict):continue
            eid=v.get("event_id")
            if not isinstance(eid,str):continue
            if k not in ("P2_EVENT_CLAIMED","P2_EVENT_FINISHED","P2_EVENT_BLOCKED","P2_PREPROVIDER_TRANSIENT","P2_EMBEDDED_STEP_TIMING"):continue
            row={"stage":k,"index":i}
            if k=="P2_EVENT_CLAIMED":row["binding"]=(v.get("source_fingerprint"),v.get("tv_session_id"))
            if k=="P2_EVENT_FINISHED":row["result"]=safe(v.get("result"))
            if k in ("P2_EVENT_BLOCKED","P2_PREPROVIDER_TRANSIENT"):
                errors=[]
                for q in lines[i+1:i+45]:
                    if q.startswith("OWNER_FULL_TRACE "):break
                    m=re.search(r"(?:Error|Unavailable|Transient|Rejected|Exception):\s*([A-Z][A-Z0-9_]{2,110})\s*$",q)
                    if m:errors.append(m.group(1))
                row["errors"]=errors
            if k=="P2_EMBEDDED_STEP_TIMING":
                row.update({z:v[z] for z in ("capture_ms","translate_ms","new_en","new_vi") if type(v.get(z)) is int})
            traces.setdefault(eid,[]).append(row)
        except (ValueError,SyntaxError,TypeError):pass
    hits={}
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".json",".done",".review",".blocked"):continue
        try:
            t=getattr(p.stat(),"st_birthtime",p.stat().st_ctime)
            if not now-12*3600<=t<=now+2:continue
            e=read(p,65536);eid=e["event_id"];fp=e["source_fingerprint"];sess=e["tv_session_id"];label=episode(e["selected_video_filename"])
            if label is None or p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{64}",fp):continue
            if not any(q.get("binding")== (fp,sess) for q in traces.get(eid,[])) and p.suffix!=".json":continue
            hits.setdefault(label,[]).append((t,p,e))
        except (OSError,ValueError,KeyError,TypeError):continue
    out={"status":"READ_ONLY","observed_utc":stamp(now),"episodes":{}}
    idle={}
    import os
    try:
        shared=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub/OwnerBridge/Diagnostics/owner-snapshot.json"
        snap=read(shared,4096)
        idle["snapshot_status"]=safe(snap.get("status"))
        idle["snapshot_age_s"]=round(now-snap.get("snapshot_utc_epoch",0))
        idle["snapshot_p3"]=safe(snap.get("p3_state"))
        p2=snap.get("p2",{})
        idle["snapshot_p2_status"]=safe(p2.get("status"))
        idle["snapshot_p2_counts"]={k:v for k,v in p2.items() if type(v) is int and re.fullmatch("[a-z_]{1,60}",k)}
    except Exception as exc:idle["snapshot_error"]=type(exc).__name__
    inbox=root/"inbox"
    idle["queued_events"]=len(list(inbox.glob("event-*.json")))
    idle["blocked_events"]=len(list(inbox.glob("event-*.blocked")))
    idle["active_locks"]=len(list(state.rglob("active.lock")))
    idle["inflight_batches"]=len(list(state.rglob("batch-*.inflight")))
    idle["browser_pending"]=(cache/".native-v13/browser.pending").exists()
    idle["owner_health_age_s"]=round(now-read(root/"agent-health.json",4096).get("observed_utc_epoch",0))
    idle["installed_modules"]={}
    for name,prior,new in (("agy_v13_browser_evidence.py","d811c5f0542bd98aa4d9ea1cf7fb8c91ae259f28","9b6b66a57df70dd799f02d00163bb3215bc83b3a"),("agy_v13_native_producer.py","617ecd51927bfed6594606e036c547b8cef92049","b42a9dc7ed09ed9f3c2bbd1ee586b3dc3f7ff1e0")):
        data=(root/"app/poc/p2-sub-discovery"/name).read_bytes().replace(b"\r\n",b"\n")
        blob=hashlib.sha1(b"blob "+str(len(data)).encode()+b"\0"+data).hexdigest()
        idle["installed_modules"][name]="OLD" if blob==prior else "NEW" if blob==new else "OTHER"
    out["idle"]=idle
    for label,items in hits.items():
        expected=datetime.datetime.fromisoformat({"A":"2026-12-11T15:53:22.590+00:00","B":"2026-12-11T16:06:39.151+00:00"}[label]).timestamp()
        exact=[x for x in items if abs(x[0]-expected)<0.01]
        if len(exact)!=1:continue
        t,p,e=exact[0];fp=e["source_fingerprint"];eid=e["event_id"];a=e.get("authorized_selection",{})
        v={"event_created_utc":stamp(t),"event_file_status":p.suffix,"matching_events":len(items),"source_mode":safe(str(a.get("source_mode","")).upper()),"event_last_write_ms":ms(p,t),"claim_exists":(root/"inbox"/("claim-"+eid)).is_file()}
        v["trace"]=[{k:q[k] for k in q if k not in ("index","binding")} for q in traces.get(eid,[])][-25:]
        h=a.get("torrent_hash");server=a.get("server_id");idx=a.get("file_index")
        if isinstance(server,str) and isinstance(h,str) and type(idx) is int:
            key=hashlib.sha256("\0".join((server,h.lower(),str(idx))).encode()).hexdigest()
            run=cache/".native-v13"/key
            if run.is_dir() and not run.is_symlink():
                v["acquisition"]={}
                z=v["acquisition"]
                for f in ("provider.started.json","agy-stdout.jsonl","download.bin","evidence.json","verified.json","terminal.json","cli-timing.json"):
                    x=run/f
                    z[f]={"exists":x.is_file(),"mtime_delta_ms":ms(x,t)}
                terminal=read(run/"terminal.json",4096)
                z["terminal"]={k:safe(terminal.get(k)) for k in ("status","reason")}
                timing=read(run/"cli-timing.json",4096)
                z["timing_ms"]={k:n for k,n in timing.items() if k.endswith("_ms") and type(n) is int and 0<=n<=3600000}
                started=read(run/"provider.started.json",4096).get("started")
                if type(started) in (float,int):z["provider_start_delta_ms"]=round((started-t)*1000)
                verified=read(run/"verified.json",4096)
                if type(verified.get("cues")) is int:z["verified_cues"]=verified["cues"]
                evidence=read(run/"evidence.json")
                obs=evidence.get("timeline_observation",{})
                if isinstance(obs,dict):z["timeline_numeric"]={k:n for k,n in obs.items() if isinstance(k,str) and re.fullmatch("[a-zA-Z0-9_]{1,60}",k) and type(n) in (int,float,bool)}
            else:v["acquisition"]={"exact_job_exists":False}
        else:v["acquisition"]={"media_binding_unavailable":True}
        # Exact same retained attempt only; probe structure in memory.
        if False:
            try:
                sys.path[:0]=[str(root/"app/poc"/k) for k in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
                from agy_v13_browser_evidence import _subtitle_bytes
                from opensubtitles import validate_timed_text,_repair_provider_srt,_milliseconds,SubtitleApiError
                from cue_pipeline import parse_cues
                blob=(run/"download.bin").read_bytes()
                raw=_subtitle_bytes(blob)
                report={"download_bytes":len(blob),"srt_bytes":len(raw),"zip":blob.startswith(b"PK"),"utf8_bom":raw.startswith(b"\xef\xbb\xbf"),"utf16_bom":raw.startswith((b"\xff\xfe",b"\xfe\xff"))}
                ev=read(run/"evidence.json"); arts=ev.get("artifacts",[])
                report["original_artifact_matches_evidence"]=len(arts)==1 and arts[0].get("sha256")==hashlib.sha256(blob).hexdigest() and arts[0].get("bytes")==len(blob)
                try:report["validator_cues"]=validate_timed_text(raw,"srt")
                except SubtitleApiError as exc:report["validator_error"]=safe(str(exc)) or "OTHER"
                try:report["parser_cues"]=len(parse_cues(raw,"srt"))
                except ValueError as exc:report["parser_error"]=safe(str(exc)) or "OTHER"
                try:
                    decoded=raw.decode("utf-8-sig")
                    blocks=re.split(r"\n[ \t]*\n",decoded.replace("\r\n","\n").replace("\r","\n").strip())
                    counts={k:0 for k in ("no_timing","bad_arrow","bad_timestamp","nonpositive_duration","out_of_order","empty_text","valid")}
                    prev=-1; first={}
                    for i,block in enumerate(blocks,1):
                        ls=[line.strip() for line in block.split("\n")]
                        if not any(ls):continue
                        ti=next((j for j,l in enumerate(ls[:2]) if "-->" in l),-1)
                        issues=[]
                        if ti<0 or ti+1>=len(ls):issues=["no_timing"]
                        else:
                            pts=ls[ti].split("-->")
                            if len(pts)!=2:issues=["bad_arrow"]
                            else:
                                try:st=_milliseconds(pts[0].strip(),"srt");en=_milliseconds(pts[1].strip().split(" ",1)[0],"srt")
                                except SubtitleApiError:issues=["bad_timestamp"]
                                else:
                                    if en<=st:issues.append("nonpositive_duration")
                                    if st<prev:issues.append("out_of_order")
                                    if not any(ls[ti+1:]):issues.append("empty_text")
                                    prev=st
                        if not issues:counts["valid"]+=1
                        for issue in issues:
                            counts[issue]+=1
                            first.setdefault(issue,i)
                    report["structural_counts"]=counts;report["first_defect_block"]=first
                except UnicodeDecodeError:report["utf8_invalid"]=True
                # Existing REST normalization is evaluated offline, not persisted.
                candidate=_repair_provider_srt(raw)
                report["existing_repair_changed_bytes"]=candidate!=raw
                try:report["repaired_validator_cues"]=validate_timed_text(candidate,"srt")
                except SubtitleApiError as exc:report["repaired_validator_error"]=safe(str(exc)) or "OTHER"
                try:report["repaired_parser_cues"]=len(parse_cues(candidate,"srt"))
                except ValueError as exc:report["repaired_parser_error"]=safe(str(exc)) or "OTHER"
                # Execute only the reviewed pure verifier from the pinned candidate.
                # No provider access; raw artifact and all text remain local.
                import urllib.request,types
                from agy_v13_browser_evidence import filter_gate,BrowserRequest,BrowserEvidence,verify_evidence
                from matcher import Media
                gate=filter_gate(ev["outcomes"],ev["artifacts"])
                report["bound_language"]=gate["chosen_language"]
                report["candidate_binding_pass"]=gate["accepted"]
                media=Media(**ev["media"])
                original=BrowserEvidence(media,ev["duration"],ev["fps"],tuple(ev["outcomes"]),tuple(ev["artifacts"]),blob,True)
                try:verify_evidence(BrowserRequest(media),original)
                except Exception as exc:report["before_verifier"]=safe(str(exc)) or type(exc).__name__
                try:
                    import chardet
                    guess=chardet.detect(raw)
                    report["detector"]={"encoding":guess.get("encoding"),"confidence":guess.get("confidence")}
                except ImportError:report["detector"]="NOT_INSTALLED"
                uri="https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/aaecadf9c3bf0e6f3352244a16e4ed238b5757ce/poc/p2-sub-discovery/agy_v13_browser_evidence.py"
                with urllib.request.urlopen(uri,timeout=20) as f: code=f.read(262145)
                if len(code)>262144 or hashlib.sha1(b"blob "+str(len(code)).encode()+b"\0"+code).hexdigest()!="9b6b66a57df70dd799f02d00163bb3215bc83b3a":raise ValueError("CANDIDATE_PIN_MISMATCH")
                mod=types.ModuleType("ttv_encoding_candidate")
                sys.modules[mod.__name__]=mod
                exec(compile(code,"reviewed-candidate.py","exec"),mod.__dict__)
                obs={}
                candidate=mod.BrowserEvidence(media,ev["duration"],ev["fps"],tuple(ev["outcomes"]),tuple(ev["artifacts"]),blob,True)
                try:
                    asset=mod.verify_evidence(mod.BrowserRequest(media),candidate,observation=obs)
                    parsed=parse_cues(asset.contents,"srt")
                    report["after_verifier"]="PASS";report["after_parser_cues"]=len(parsed);report["source_encoding"]=obs["source_encoding"]
                    report["raw_hash_bound"]=obs["raw_srt_sha256"]==hashlib.sha256(raw).hexdigest()
                    report["normalized_hash_bound"]=obs["normalized_srt_sha256"]==asset.sha256==hashlib.sha256(asset.contents).hexdigest()
                    codec=obs["source_encoding"]
                    report["roundtrip_exact"]=asset.contents.decode("utf-8").encode(codec)==raw
                    report["first_cue_ms"]=parsed[0].start_ms;report["last_cue_ms"]=max(c.end_ms for c in parsed)
                except Exception as exc:report["candidate_error"]=safe(str(exc)) or type(exc).__name__
                v["artifact_structure"]=report
            except Exception as exc:v["artifact_structure"]={"read_error":type(exc).__name__}
        steps=[q for q in traces.get(eid,[]) if q["stage"]=="P2_EMBEDDED_STEP_TIMING"]
        if steps:
            v["embedded_totals"]={"steps":len(steps),**{k:sum(q.get(k,0) for q in steps) for k in ("capture_ms","translate_ms","new_en","new_vi")}}
            v["embedded_first_step"]={k:steps[0].get(k) for k in ("capture_ms","translate_ms","new_en","new_vi")}
            v["embedded_last_step"]={k:steps[-1].get(k) for k in ("capture_ms","translate_ms","new_en","new_vi")}
        v["catalog"]={}
        for prefix,kind in ((".dual-source-native-v13-","ai_en"),(".dual-source-","ai_en"),(".dual-source-","f3_en")):
            path=cache/(prefix+fp+"-"+kind+".json")
            row=read(path,4096)
            if not row:continue
            rec={"mtime_delta_ms":ms(path,t),"cues":row.get("cues"),"language":row.get("language") if re.fullmatch(r"[a-z]{2,3}(?:-[a-zA-Z0-9]{2,8})?",str(row.get("language"))) else None}
            source=cache/str(row.get("file",""))
            if source.parent==cache and source.is_file() and not source.is_symlink() and source.stat().st_size<=16*1024*1024:rec["source_bytes_match"]=hashlib.sha256(source.read_bytes()).hexdigest()==row.get("sha256")
            v["catalog"][prefix+kind]=rec
            if not rec.get("source_bytes_match"):continue
            # Reuse existing pure fingerprint calculation only; never run worker or provider.
            try:
                sys.path[:0]=[str(root/"app/poc"/k) for k in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
                from cached_en_direct_handoff import CachedEnReceipt,prepare_local_translation_source
                from automatic_lean120_worker import AutomaticLean120Worker
                from lean120_api import load_profile
                worker=AutomaticLean120Worker(state_root=state,profile=load_profile(root/"app/poc/p2-aisub/translator_profile.json"),glossary={},first_window_cues=20,preserve_hydrogen_jobs=True)
                handoff=prepare_local_translation_source(CachedEnReceipt(source,row["sha256"],row["cues"],language=row["language"]),private_root=cache)
                folder=state/worker.job_fingerprint(handoff)
                batches=sorted(folder.glob("batch-*.json")) if folder.is_dir() else []
                batches=[q for q in batches if re.fullmatch(r"batch-\d+\.json",q.name)]
                v["p2"]={"job_exists":folder.is_dir(),"batch_count":len(batches),"first_batch_delta_ms":ms(batches[0],t) if batches else None,"last_batch_delta_ms":ms(batches[-1],t) if batches else None,"first_inflight_delta_ms":min([ms(q,t) for q in folder.glob("batch-*.inflight")],default=None),"inflight_count":len(list(folder.glob("batch-*.inflight"))),"final_delta_ms":ms(folder/"vi-final.srt",t),"active_lock":(folder/"active.lock").is_file()}
            except Exception as exc:v["p2"]={"read_error":type(exc).__name__}
        out["episodes"][label]=v
    return out
try: result=main()
except PermissionError:result={"status":"OWNER_PRIVATE_READ_DENIED"}
except Exception as exc:result={"status":"READ_INCOMPLETE","error_type":type(exc).__name__}
print(json.dumps(result,ensure_ascii=True,separators=(",",":")))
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
