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
    # Audit a complete archived source, never change the active generation.
    from owner_embedded_smart_seek import load_capture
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
    if n!=len(prior.index.points) or n!=1410: raise ValueError("FULL_1410_REQUIRED")
    emit("FULL_COMMITTED",n)
    ps=read_segments(cache,prior,worker)
    files=[p for seg in ps for p in (state/seg.job).glob("batch-*.json")]
    files+=list((cache/".embedded-en"/prior.index.source_fingerprint).glob("segment-*.json"))
    hashes={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in files}
    r2=clean_embedded_display(prior,ag)
    import types
    from urllib.request import urlopen
    url="https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/92de9b22d00125433a7cd70ecc191557c212a377/poc/p2-sub-discovery/owner_embedded_smart_seek.py"
    with urlopen(url,timeout=20) as response:
        data=response.read(200000)
    if hashlib.sha1(b"blob "+str(len(data)).encode()+b"\0"+data).hexdigest()!="d94c565c0f12cce0bc39994427161d956cabe0c8": raise ValueError("CANDIDATE_BLOB_DRIFT")
    candidate=types.ModuleType("sdh_r3_candidate")
    candidate.__file__=str(installed)
    sys.modules[candidate.__name__]=candidate
    exec(compile(data,str(installed),"exec"),candidate.__dict__)
    newcap=candidate.load_capture(cache,prior.index.source_fingerprint,selected.length)
    newraw=candidate.aggregate_segments(cache,newcap,worker)
    if newraw.payload!=ag.payload or newraw.ordinals!=ag.ordinals: raise ValueError("RAW_REPLAY_CHANGED")
    r3=candidate.clean_embedded_display(newcap,newraw)
    src={o:t for o,_,_,t in prior.cues}
    rawby=dict(zip(ag.ordinals,parse_cues(ag.payload,"srt")))
    r2by=dict(zip(r2.ordinals,parse_cues(r2.payload,"srt")))
    r3by=dict(zip(r3.ordinals,parse_cues(r3.payload,"srt")))
    extra=set(r2by)-set(r3by)
    emit("CANDIDATE_EXACT",True)
    emit("RAW_REPLAY_IDENTICAL",True)
    emit("R2_VISIBLE",len(r2by))
    emit("R3_VISIBLE",len(r3by))
    emit("R3_EXTRA_REMOVED",len(extra))
    emit("R3_EXTRA_MIXED",sum(r2by[o].text!=c.text for o,c in r3by.items() if o in r2by))
    emit("R3_REINTRODUCED",len(set(r3by)-set(r2by)))
    emit("R3_EXTRA_REMOVED_SOURCE_SOUND_ONLY",all(candidate._source_dialogue(src[o]) is None for o in extra))
    emit("R3_TIMESTAMPS_UNCHANGED",all((c.start_ms,c.end_ms)==(rawby[o].start_ms,rawby[o].end_ms) for o,c in r3by.items()))
    emit("R3_REMAINING_BRACKET_CUES",sum(bool(candidate._ANNOTATION.search(c.text)) for c in r3by.values()))
    emit("R3_REMAINING_NUMBERED_EN",sum(any(candidate._numbered_stage(m,candidate._NUMBERED_EN_STAGE) for m in candidate._ANNOTATION.finditer(src[o])) for o,c in r3by.items() if candidate._ANNOTATION.search(c.text)))
    # Emit anonymized syntactic categories, not words or subtitle text.
    from collections import Counter
    residual=Counter()
    for o,c in r3by.items():
        if not candidate._ANNOTATION.search(c.text): continue
        es=list(candidate._ANNOTATION.finditer(src[o]))
        vs=list(candidate._ANNOTATION.finditer(c.text))
        residual["NO_EN_NOTE"]+=not es
        residual["COUNT_DIFFERENT"]+=len(es)!=len(vs)
        for e in es:
            note=e.group(1) or e.group(2)
            if candidate._sound_note(e):
                residual["EN_KNOWN_SDH"]+=1
                continue
            if not re.search(r"\d",note): 
                residual["EN_NOT_NUMERIC"]+=1
                continue
            residual["EN_UNMATCHED_NUMERIC"]+=1
            role=bool(re.search(r"\b"+candidate._NUMBERED_EN_ROLE+r"\b",note,re.I))
            act=bool(re.search(r"\b"+candidate._NUMBERED_EN_ACTION+r"\b",note,re.I))
            residual["ROLE_PRESENT"]+=role
            residual["ACTION_PRESENT"]+=act
            residual["ROLE_PREFIX"]+=bool(re.match(candidate._NUMBERED_EN_ROLE+r"\b",note,re.I))
            residual["ROLE_LABEL_PREFIX"]+=bool(re.match(candidate._NUMBERED_EN_LABEL+r"\b",note,re.I))
            residual["DIGIT_FIRST"]+=bool(re.match(r"\s*#?\d",note))
            residual["DIGIT_LAST"]+=bool(re.search(r"\d\s*$",note))
            residual["HASH"]+="#" in note
            residual["HYPHEN"]+="-" in note
            residual["COMMA"]+="," in note
            residual["AMPERSAND"]+="&" in note
            residual["AND"]+=bool(re.search(r"\band\b",note,re.I))
            residual["MULTIPLE_NUMBERS"]+=len(re.findall(r"\d+",note))>1
            residual["NUMBER_THREE_DIGITS"]+=bool(re.search(r"\d{3,}",note))
            residual["SLASH"]+="/" in note
            residual["OTHER_SYMBOL"]+=bool(re.search(r"[^A-Za-z0-9\s#,&'/.-]",note))
            residual["ROLE_NUM_ANYWHERE"]+=bool(re.search(candidate._NUMBERED_EN_LABEL+r"\b",note,re.I))
            residual["NUM_ROLE_ANYWHERE"]+=bool(re.search(r"\d+\s+"+candidate._NUMBERED_EN_ROLE+r"\b",note,re.I))
            # Controlled vocabulary structure, no original lexical text.
            tokens=re.findall(r"[A-Za-z]+|\d+|[#&,/.-]",note)
            shape=[]
            for t in tokens:
                if re.fullmatch(candidate._NUMBERED_EN_ROLE,t,re.I): shape.append("ROLE")
                elif re.fullmatch(candidate._NUMBERED_EN_ACTION,t,re.I): shape.append("ACT")
                elif t.isdigit(): shape.append("N")
                elif t.lower() in ("and","in","the","a","of","at","on","to","with","from"): shape.append("LINK")
                elif t=="#": shape.append("HASH")
                elif t in "#&,/.-": shape.append("PUNCT")
                else: shape.append("WORD")
            if 0<len(shape)<=12: residual["SHAPE_"+"_".join(shape)]+=1
        for v in vs:
            residual["VI_KNOWN_SDH"]+=candidate._vi_sound_note(v)
            residual["VI_NUMERIC"]+=bool(re.search(r"\d",v.group()))
            residual["VI_NUMBERED_ROLE"]+=candidate._numbered_stage(v,candidate._NUMBERED_VI_STAGE)
    for k,v in residual.items(): emit("R3_RES_"+k,v)
    emit("R3_SOURCE_DIALOGUE_COUNT",sum(candidate._source_dialogue(t) is not None for t in src.values()))
    emit("R3_CHECKPOINT_HASHES_UNCHANGED",hashes=={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in hashes})
    emit("R3_CHECKPOINT_FILES",len(hashes))
    emit("R3_INDEX_COMPLETE",r3.index_complete)
    emit("R3_VOICE_EXCLUDES_REMOVED",all(o in r3by for run in r3.voice_runs for o in run))
    emit("NO_PROVIDER_CALL",True)

try: main()
except Exception as e: emit("AUDIT_ERROR",type(e).__name__+"_"+(str(e) if re.fullmatch("[A-Z_0-9]{1,90}",str(e)) else "UNCLASSIFIED"))
'@
$lines=@(& py -3 -I -B -c $code $owner $cache $p2 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'SDH_AUDIT_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
