Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$owner=Join-Path $base 'OwnerBridge'
$cache=Join-Path $base 'subtitle-trials'
$p2=Join-Path $base 'P2\auto-lean120-state'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,hashlib,os,time,importlib.util,subprocess,xml.etree.ElementTree as ET
from dataclasses import replace
root,cache,state=map(pathlib.Path,sys.argv[1:])
sys.path[:0]=[str(root/"app"/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
def emit(k,v): print("SDH_"+k+"="+str(v))
def fail_provider(*a,**k): raise AssertionError("NO_PROVIDER")
def main():
    # Read-only observation of active Owner and staged exact candidate.
    snap_path=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub/OwnerBridge/Diagnostics/owner-snapshot.json"
    snap=json.loads(snap_path.read_bytes())
    emit("SNAPSHOT_AGE_SEC",max(0,int(time.time()-snap["snapshot_utc_epoch"])))
    emit("SNAPSHOT_READY",snap.get("status")=="READY_FRESH")
    emit("P2_INFLIGHT",snap["p2"]["inflight_count"])
    emit("P2_PENDING",snap["p2"]["pending_events"])
    emit("P3_STATE",snap["p3_state"])
    emit("ACTIVE_LOCKS",sum(1 for p in state.glob("*/active.lock")))
    def blob(p):
        b=p.read_bytes().replace(b"\r\n",b"\n")
        return hashlib.sha1(b"blob "+str(len(b)).encode()+b"\0"+b).hexdigest()
    installed=root/"app/poc/p2-sub-discovery/owner_embedded_smart_seek.py"
    candidate_hash="6bbe35f826b66b21d0d2eb28313035765a82ade4"
    registry=root/"app/poc/p2-sub-discovery/owner_r2_progressive_registry.py"
    installed_match=blob(installed)==candidate_hash and blob(registry)=="eb01d3dea3f4d28715ed871596c9c539ed81f592"
    emit("CLEAN_INSTALLED",installed_match)
    if not installed_match: raise ValueError("R2_INSTALLED_HASH_DRIFT")
    from owner_session_bridge import _authorized_selection
    from owner_selected_file_resolver import history_key
    from owner_embedded_smart_seek import load_manual_capture,aggregate_segments,clean_embedded_display,read_segments
    from owner_torrserver_readonly import OwnerLocalTorrServer,OwnerTorrServerReader
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from cue_pipeline import parse_cues
    from progressive_handoff import SubtitleRevision
    from revision_delivery import sign_revision
    from voiceover_revision import plan_voiceover
    health=json.loads((root/"agent-health.json").read_bytes())
    emit("OWNER_READY",health["state"]=="READY")
    events=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".json",".done",".review",".blocked",".reset") or p.is_symlink(): continue
        try:
            e=json.loads(p.read_bytes()); fp=e["source_fingerprint"]
            if not fp.startswith("15aba3192cb3") or "mutiny" not in e["selected_video_filename"].casefold(): continue
            a=_authorized_selection(e["authorized_selection"],fp,e["tv_session_id"])
            if a.get("source_mode")=="embedded": events.append((p.stat().st_ctime,e,a))
        except (KeyError,ValueError,OSError,TypeError): continue
    if not events or len({x[1]["source_fingerprint"] for x in events})!=1: raise ValueError("EVENT_IDENTITY")
    _,e,a=max(events,key=lambda x:x[0])
    fp=e["source_fingerprint"]; scope=history_key(cache,fp)
    emit("EXACT_MUTINY",True); emit("RESET_GENERATION",scope!=fp)
    pol=json.loads((root/"p3-p4-policy.json").read_bytes())
    selected=OwnerTorrServerReader(OwnerLocalTorrServer(pol["profile_id"],pol["torrserver_port"]))(a["server_id"],a["torrent_hash"],a["file_index"])
    if selected.path.rsplit("/",1)[-1]!=e["selected_video_filename"]: raise ValueError("FILE_MISMATCH")
    saved=load_manual_capture(cache,scope,selected.length)
    if saved is None: raise ValueError("CAPTURE_MISSING")
    emit("CAPTURE_CUES",len(saved.cues)); emit("TRACK",saved.index.track)
    worker=AutomaticLean120Worker(state_root=state,profile=load_profile(root/"app"/"poc"/"p2-aisub"/"translator_profile.json"),glossary={},runner=fail_provider,first_window_cues=20,preserve_hydrogen_jobs=True)
    segs=read_segments(cache,saved,worker)
    files=[p for s in segs for p in (state/s.job).glob("batch-*.json")]
    before={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in files}
    raw=aggregate_segments(cache,saved,worker)
    if raw is None: raise ValueError("RAW_NOT_READY")
    import owner_embedded_smart_seek as sdh_module
    clean=clean_embedded_display(saved,raw)
    if clean is None: raise ValueError("CLEAN_NOT_READY")
    emit("R2_INSTALLED_PROJECTION",True)
    original=dict(zip(raw.ordinals,parse_cues(raw.payload,"srt")))
    display=dict(zip(clean.ordinals,parse_cues(clean.payload,"srt")))
    removed=set(original)-set(display)
    emit("COMMITTED_CUES",len(original)); emit("VISIBLE_CUES",len(display))
    emit("REMOVED_CUES",len(removed))
    emit("MIXED_CUES_CLEANED",sum(original[o].text!=c.text for o,c in display.items()))
    emit("TIMESTAMPS_UNCHANGED",all((original[o].start_ms,original[o].end_ms)==(c.start_ms,c.end_ms) for o,c in display.items()))
    near={o for o,c in original.items() if c.start_ms<=58000<=c.end_ms}
    emit("RAW_CUES_AT_58S",len(near)); emit("REMOVED_CUES_AT_58S",len(near & removed))
    emit("CHECKPOINT_HASHES_UNCHANGED",before=={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in files})
    emit("CHECKPOINT_FILES",len(files))
    # Exercise actual signed offer validation and narration planner, offline.
    cues=list(display.values()); n=len(cues)
    rev=SubtitleRevision(n,"a"*64,"media."+"b"*64,"srt",n,clean.indexed_count,cues[-1].end_ms,clean.sha256,clean.payload,coverage="embedded_index",embedded_ordinals=clean.ordinals,embedded_voice_runs=clean.voice_runs)
    sign_revision(rev,"c"*32,b"d"*32)
    emit("P4_SIGNED_OFFER_VALID",True)
    # No synthesis: only structural check of cleaned ordinal runs.
    emit("VOICE_RUNS_EXCLUDE_REMOVED",not any(o in removed for run in clean.voice_runs for o in run))
    emit("NO_PROVIDER_CALL",True)
    source_doc={"fingerprint":saved.index.source_fingerprint,"size":saved.index.file_size,"track":saved.index.track,"index":saved.index.sha256}
    def source_id(schema):
        return hashlib.sha256(json.dumps(dict(source_doc,schema=schema),sort_keys=True,separators=(",",":")).encode("ascii")).hexdigest()
    old_id=source_id("TTV-P4-EMBEDDED-INDEX-V1")
    r1_id=source_id("TTV-P4-EMBEDDED-INDEX-SDH-CLEAN-V1")
    new_id=source_id("TTV-P4-EMBEDDED-INDEX-SDH-CLEAN-V2")
    for key in ("activate_ok","activate_rejected","revision_ready","revision_empty","revision_hold","last_delivery","status"):
        value=snap.get("p4",{}).get(key,"UNKNOWN")
        if re.fullmatch("[A-Z0-9_]+",str(value)): emit("P4_"+key.upper(),value)
    found={o:text for o,_,_,text in saved.cues}
    emit("REMAINING_BRACKET_CUES",sum(bool(re.search(r"\[[^\]\n]+\]|\([^)\n]+\)",c.text)) for c in display.values()))
    emit("REMAINING_BRACKET_ONLY_SOURCE",sum(bool(re.fullmatch(r"\s*(?:\[[^\]\n]+\]|\([^)\n]+\))\s*",found[o])) for o in display))
    remaining=[o for o in display if sdh_module._ANNOTATION.search(found[o])]
    emit("R2_SOURCE_ANNOTATED_VISIBLE",len(remaining))
    emit("R2_SOURCE_PROTECTED_SQUARE",sum(sdh_module._SDH_EN_PROTECTED.search(m.group(1)) is not None for o in remaining for m in sdh_module._ANNOTATION.finditer(found[o]) if m.group(1) is not None))
    emit("R2_TARGET_SQUARE_VISIBLE",sum(bool(re.search(r"\[[^\]\n]+\]",c.text)) for c in display.values()))
    emit("R2_ONLY_SOUND_NEVER_DISPLAYED",all(o not in display for o in original if sdh_module._sdh_projection_text(found[o],original[o].text) is None))
    emit("INDEX_TOTAL",len(saved.index.points))
    emit("CAPTURE_LAST_SEC",max(t[2] for t in saved.cues)//1000)
    emit("RAW_LAST_SEC",max(c.end_ms for c in original.values())//1000)
    emit("CLEAN_LAST_SEC",max(c.end_ms for c in display.values())//1000)
    emit("CLEAN_FIRST_SEC",min(c.start_ms for c in display.values())//1000)
    marker=cache/(".history-generation-"+fp)
    emit("GENERATION_CHANGED_AFTER_PREVIOUS_FULL",marker.is_file() and marker.stat().st_mtime>1797139803)
    emit("GENERATION_AGE_SEC",max(0,int(time.time()-marker.stat().st_mtime)) if marker.is_file() else 0)
    bare=[o for o,c in display.items() if sdh_module._SDH_EN.fullmatch(sdh_module._STYLE.sub("",found[o]).strip().rstrip(".!,")) and not sdh_module._ANNOTATION.search(found[o])]
    emit("UNBRACKETED_EN_SOUND_VISIBLE",len(bare))
    # Existing trace only, no private text or event identifiers leave the machine.
    trace=root/"diagnostics/owner-full.log"
    if trace.is_file() and not trace.is_symlink():
        with trace.open("rb") as h:
            h.seek(max(0,trace.stat().st_size-2_000_000))
            tail=h.read().decode("utf-8","replace")
        rows=[line for line in tail.splitlines() if "OWNER_FULL_TRACE" in line and fp in line and e["tv_session_id"] in line]
        reasons=re.findall(r"'reason': '(SMART_SEEK_[A-Z0-9_]+)'","\n".join(rows))
        emit("EXACT_SESSION_TRACE_EVENTS",len(rows))
        emit("LAST_CAPTURE_REASON",reasons[-1] if reasons else "NOT_OBSERVED")
        emit("SESSION_RETRY_PROGRESS",sum("'progress_retry': True" in line for line in rows))
    # Inspect the complete, previously committed generation without selecting it.
    from owner_embedded_smart_seek import load_capture
    from collections import Counter
    previous=[]
    for folder in (cache/".embedded-en").iterdir():
        if not folder.is_dir() or folder.is_symlink() or not re.fullmatch("[a-f0-9]{64}",folder.name): continue
        paths=[p for p in folder.glob("capture-*.json") if re.fullmatch(r"capture-\d{5}\.json",p.name) and not p.is_symlink()]
        if not paths: continue
        p=max(paths,key=lambda x:x.name)
        if p.stat().st_size>16_000_000: continue
        try:
            d=json.loads(p.read_bytes())["payload"]["index"]
            if d["file_size"]!=saved.index.file_size or d["sha256"]!=saved.index.sha256 or d["track"]!=saved.index.track: continue
            prior=load_capture(cache,folder.name,selected.length)
            if prior is not None:
                ag=aggregate_segments(cache,prior,worker)
                if ag is not None: previous.append((len(ag.ordinals),prior,ag))
        except (ValueError,KeyError,OSError,TypeError): continue
    if not previous: raise ValueError("NO_MATCHING_COMMITTED_GENERATION")
    n,prior,ag=max(previous,key=lambda x:x[0])
    emit("FULL_AUDIT_COMMITTED",n)
    emit("FULL_AUDIT_INDEX",len(prior.index.points))
    ps=read_segments(cache,prior,worker)
    hashes={p:hashlib.sha256(p.read_bytes()).hexdigest() for seg in ps for p in (state/seg.job).glob("batch-*.json")}
    projected=clean_embedded_display(prior,ag)
    if projected is None: raise ValueError("FULL_AUDIT_EMPTY")
    src={o:t for o,_,_,t in prior.cues}
    rawby=dict(zip(ag.ordinals,parse_cues(ag.payload,"srt")))
    shown=dict(zip(projected.ordinals,parse_cues(projected.payload,"srt")))
    counts=Counter()
    for o,c in shown.items():
        if not sdh_module._ANNOTATION.search(c.text): continue
        counts["CUE"]+=1
        en=sdh_module._STYLE.sub("",src[o])
        em=list(sdh_module._ANNOTATION.finditer(en))
        vm=list(sdh_module._ANNOTATION.finditer(c.text))
        counts["SOURCE_NO_ANNOTATION"]+=not em
        counts["SOURCE_ONLY_ANNOTATION"]+=not sdh_module._ANNOTATION.sub("",en).strip()
        counts["SOURCE_TARGET_COUNT_DIFF"]+=len(em)!=len(vm)
        for x in em:
            note=x.group(1) or x.group(2)
            if sdh_module._sound_note(x):
                counts["EN_KNOWN_SDH"]+=1
                continue
            counts["EN_PROTECTED_OR_UNMATCHED"]+=1
            counts["EN_SQUARE"]+=x.group(1) is not None
            counts["EN_PAREN"]+=x.group(2) is not None
            counts["EN_COLON"]+=":" in note
            counts["EN_QUESTION"]+="?" in note
            counts["EN_EXCLAMATION"]+="!" in note
            counts["EN_DIGIT"]+=bool(re.search(r"\d",note))
            counts["EN_SPEECH_SUBJECT"]+=bool(re.search(r"\b(?:i|you|we|he|she|they|it|my|your|our|their|him|her|them)\b",note,re.I))
            counts["EN_SOUND_ACTION"]+=bool(re.search(r"\b(?:breath\w*|grunt\w*|groan\w*|laugh\w*|sigh\w*|gasp\w*|pant\w*|cough\w*|cry\w*|sob\w*|chuckl\w*|sniff\w*|whisper\w*|scream\w*|shout\w*|yell\w*|mutter\w*|murmur\w*|speak\w*|talk\w*|chatter\w*|music|sing\w*|humm\w*|ring\w*|buzz\w*|rattl\w*|rumbl\w*|bang\w*|clang\w*|clank\w*|clatter\w*|knock\w*|crash\w*|explos\w*|shot\w*|slam\w*|creak\w*|squeak\w*|squeal\w*|roar\w*|revv\w*|beep\w*|bark\w*|howl\w*|growl\w*|whistl\w*|footsteps?|thud\w*|thunder|applause)\b",note,re.I))
            counts["EN_LANGUAGE_TAG"]+=bool(re.search(r"\b(?:in|speaks?|speaking|talking|subtitled)\s+(?:english|spanish|french|russian|arabic|german|hindi|urdu|mandarin|chinese|cantonese|japanese|korean|italian|portuguese|polish|foreign)\b",note,re.I))
            counts["EN_SOUND_CONTEXT"]+=bool(re.search(r"\b(?:radio|phone|speaker|intercom|background|distance|offscreen|off-screen|inaudible|indistinct|unintelligible|muffled|overlapping|music|sound|noise|voice|voices)\b",note,re.I))
        for x in vm:
            note=x.group(1) or x.group(2)
            counts["VI_KNOWN_SDH"]+=sdh_module._vi_sound_note(x)
            counts["VI_PROTECTED"]+=bool(sdh_module._SDH_VI_PROTECTED.search(note))
            counts["VI_COLON"]+=":" in note
            counts["VI_QUESTION"]+="?" in note
            counts["VI_EXCLAMATION"]+="!" in note
            counts["VI_DIGIT"]+=bool(re.search(r"\d",note))
    for k,v in counts.items(): emit("RESIDUAL_"+k,v)
    emit("FULL_R2_VISIBLE",len(shown))
    emit("FULL_R2_REMOVED",n-len(shown))
    emit("FULL_CHECKPOINT_HASHES_UNCHANGED",hashes=={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in hashes})
    adb=pathlib.Path(r"C:\TOOL\Android-SDK\platform-tools\adb.exe")
    def call(*args):
        p=subprocess.run([str(adb),*args],capture_output=True,timeout=8)
        if p.returncode: raise ValueError("ADB_READ_FAILED")
        return p.stdout
    try:
        rows=re.findall(rb"(?m)^(\S+)\s+device(?:\s|$)",call("devices"))
        if len(rows)!=1: raise ValueError("TV_DEVICE_UNBOUND")
        serial=rows[0].decode("ascii")
        def tv(*args): return call("-s",serial,*args)
        if tv("shell","getprop","ro.product.model").strip()!=b"MiTV-ASTR0": raise ValueError("TV_IDENTITY")
        pkg="com.spacesarmat.omp.test"
        paths=tv("shell","pm","path",pkg).decode("utf-8").strip()
        if not re.fullmatch(r"package:/data/app/[^\r\n]+/base\.apk",paths): raise ValueError("TV_APK_PATH")
        apk_hash=tv("shell","sha256sum",paths[8:]).decode("ascii").split()[0]
        emit("TV_R2_APK_HASH_MATCH",apk_hash=="bc2d825e7c06871653226c7bd26dff564163c21dcafdcb876d77ba8a8404c4c2")
        if apk_hash!="bc2d825e7c06871653226c7bd26dff564163c21dcafdcb876d77ba8a8404c4c2": raise ValueError("TV_APK_HASH_DRIFT")
        try: pid=tv("shell","pidof",pkg).strip().decode("ascii")
        except Exception: pid=""
        emit("TV_APP_RUNNING",bool(re.fullmatch(r"\d+",pid)))
        emit("TV_DEVICE_MATCH",True)
        try:
            data=tv("exec-out","run-as",pkg,"cat","shared_prefs/p1-production-subtitles.xml")
            if len(data)>262144: raise ValueError("PREFS_OVERSIZE")
            prefs={x.get("name"):x.text for x in ET.fromstring(data)}
            keys=[k[9:] for k,v in prefs.items() if k and k.startswith("embedded.") and v in (old_id,r1_id,new_id)]
            emit("TV_EXACT_MUTINY_SAVED_MATCHES",len(keys))
            for key in keys:
                src=prefs.get("embedded."+key)
                digest=prefs.get("sha."+key,"")
                emit("TV_SAVED_SOURCE","OLD_RAW" if src==old_id else "SDH_R1" if src==r1_id else "SDH_R2")
                emit("TV_SAVED_PAYLOAD","RAW_FULL" if digest==raw.sha256 else "CLEAN_FULL" if digest==clean.sha256 else "OTHER_REVISION")
                choice=str(prefs.get("selection."+key,"")).lower()
                emit("TV_SAVED_CHOICE",choice.upper() if choice in ("on","off","other") else "UNKNOWN")
                for pref in ("savedMode","sourceMode"):
                    mode=prefs.get(pref+"."+key,"")
                    emit("TV_"+pref.upper(),mode.upper() if mode in ("embedded","auto","f3") else "UNKNOWN")
        except Exception: emit("TV_SAVED_PREFS","READ_UNAVAILABLE")
        if not re.fullmatch(r"\d+",pid): return
        log=tv("logcat","-d","-v","epoch","-t","4000","--pid="+pid,"-s","TorrentTV-Vietsub:I").decode("utf-8","replace")
        events=[]
        for line in log.splitlines():
            m=re.search(r"\b(P4_TV_SESSION_ACCEPTED|P4_TV_OFFER_RECEIVED_UNVERIFIED|P4_TV_OVERLAY_INSTALLED|P4_TV_SAVED_OVERLAY_RESTORED|P4_TV_ACTIVATE_NOT_READY)\s*$",line)
            if m: events.append(m[1])
        for code in ("SESSION_ACCEPTED","OFFER_RECEIVED_UNVERIFIED","OVERLAY_INSTALLED","SAVED_OVERLAY_RESTORED","ACTIVATE_NOT_READY"):
            emit("TV_"+code,events.count("P4_TV_"+code))
        emit("TV_LAST_EVENT",events[-1] if events else "NONE")

    except Exception as exc:
        emit("TV_READ","UNAVAILABLE_"+type(exc).__name__)

try: main()
except Exception as e: emit("AUDIT_ERROR",type(e).__name__+"_"+(str(e) if re.fullmatch("[A-Z_0-9]{1,90}",str(e)) else "UNCLASSIFIED"))
'@
$lines=@(& py -3 -I -B -c $code $owner $cache $p2 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'SDH_AUDIT_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
