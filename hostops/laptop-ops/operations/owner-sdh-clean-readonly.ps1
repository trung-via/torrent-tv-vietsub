Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$owner=Join-Path $base 'OwnerBridge'
$cache=Join-Path $base 'subtitle-trials'
$p2=Join-Path $base 'P2\auto-lean120-state'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,hashlib
from dataclasses import replace
root,cache,state=map(pathlib.Path,sys.argv[1:])
sys.path[:0]=[str(root/"app"/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
def emit(k,v): print("SDH_"+k+"="+str(v))
def fail_provider(*a,**k): raise AssertionError("NO_PROVIDER")
def main():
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
    clean=clean_embedded_display(saved,raw)
    if clean is None: raise ValueError("CLEAN_NOT_READY")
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
try: main()
except Exception as e: emit("AUDIT_ERROR",type(e).__name__+"_"+(str(e) if re.fullmatch("[A-Z_0-9]{1,90}",str(e)) else "UNCLASSIFIED"))
'@
$lines=@(& py -3 -I -B -c $code $owner $cache $p2 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'SDH_AUDIT_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
