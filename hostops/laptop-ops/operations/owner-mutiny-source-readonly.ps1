Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$owner=Join-Path $base 'OwnerBridge'
$cache=Join-Path $base 'subtitle-trials'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,datetime,hashlib,os
root,cache=map(pathlib.Path,sys.argv[1:])
sys.path[:0]=[str(root/"app"/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
from owner_session_bridge import _authorized_selection
from owner_selected_file_resolver import history_scope,history_key
from owner_embedded_smart_seek import load_manual_capture
from owner_torrserver_readonly import OwnerLocalTorrServer,OwnerTorrServerReader
from owner_torrserver_ffp_tracks import _read_local_ffp
from owner_torrserver_embedded_en import _english_text_track
def emit(k,v): print("MUTINY_"+k+"="+str(v))
def main():
    health=json.loads((root/"agent-health.json").read_text())
    emit("OWNER_READY",health["state"]=="READY")
    log=(root/"diagnostics"/"owner-full.log")
    with log.open("rb") as f:
        f.seek(max(0,log.stat().st_size-1024*1024))
        lines=f.read().decode("utf-8","replace").splitlines()
    header="OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(health["pid"])+" "
    starts=[i for i,s in enumerate(lines) if s.startswith(header)]
    cur=lines[starts[-1]:] if starts else lines
    emit("PID_HEADER_BOUND",bool(starts))
    for s in [s for s in cur if "P3_RESET_REJECTED" in s or "P3_SELECTION_ACCEPTED" in s][-12:]:
        m=re.search(r"'reason': '([A-Z0-9_]+)'",s)
        if m: emit("P3_REASON",m[1])
    events=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".json",".done",".review",".blocked",".reset") or p.is_symlink(): continue
        try:
            e=json.loads(p.read_bytes())
            if "mutiny" not in e["selected_video_filename"].casefold(): continue
            a=_authorized_selection(e["authorized_selection"],e["source_fingerprint"],e["tv_session_id"])
            events.append((p.stat().st_mtime,p,e,a))
        except (KeyError,ValueError,OSError): continue
    emit("VERIFIED_EVENTS",len(events))
    if not events: return
    # Prefer the newest exact event claimed in this Owner PID, not an old title match.
    claimed=[]
    for i,s in enumerate(cur):
        if "P2_EVENT_CLAIMED" in s:
            m=re.search(r"'event_id': '([a-f0-9]{32})'",s)
            if m: claimed.append(m[1])
    matches=[x for x in events if x[2]["event_id"] in claimed and x[1].suffix!=".reset"]
    if not matches:
        emit("CURRENT_PID_MUTINY_EVENT",False)
        return
    t,p,e,a=max(matches,key=lambda x:claimed.index(x[2]["event_id"]))
    emit("CURRENT_PID_MUTINY_EVENT",True)
    emit("EVENT_MODE",a.get("source_mode","auto"))
    emit("EVENT_SUFFIX",p.suffix[1:])
    fp=e["source_fingerprint"]
    scope=history_key(cache,fp)
    marker=cache/(".history-generation-"+fp)
    emit("RESET_GENERATION",scope!=fp)
    emit("EVENT_AFTER_RESET",marker.is_file() and p.stat().st_ctime>=marker.stat().st_mtime-2)
    pol=json.loads((root/"p3-p4-policy.json").read_bytes())
    cfg=OwnerLocalTorrServer(pol["profile_id"],pol["torrserver_port"])
    h=a["torrent_hash"]; idx=a["file_index"]
    selected=OwnerTorrServerReader(cfg)(a["server_id"],h,idx)
    emit("TORRSERVER_EXACT_MATCH",selected.path.rsplit("/",1)[-1]==e["selected_video_filename"])
    emit("FILE_INDEX",idx)
    # Only disclose a short fingerprint, not a magnet or private filename.
    emit("MEDIA_FINGERPRINT",fp[:12])
    cap=load_manual_capture(cache,scope,selected.length)
    emit("CAPTURE_PRESENT",cap is not None)
    if cap is not None:
        emit("CAPTURE_IDENTITY_MATCH",cap.index.source_fingerprint==scope)
        emit("CAPTURE_TRACK_NUMBER",cap.index.track)
        emit("CAPTURE_LANGUAGE",cap.index.source_language)
        emit("CAPTURE_CUES",len(cap.cues))
        emit("CAPTURE_INDEXED",len(cap.index.points))
        cues=cap.cues
        sound=lambda s: bool(re.search(r"\[[^\]\n]+\]|\([^)\n]+\)",s))
        emit("BRACKET_OR_PAREN_CUES",sum(sound(x[3]) for x in cues))
        near=[x for x in cues if x[1]<=58000<=x[2]]
        emit("CUE_AT_58S",len(near))
        emit("CUE_AT_58S_SOUND",any(sound(x[3]) and re.search(r"engine|motor|rev",x[3],re.I) for x in near))
        emit("ENGINE_SOUND_NEAR_58S",any(sound(x[3]) and re.search(r"engine|motor|rev",x[3],re.I) for x in cues if 50000<=x[1]<=65000))
        folder=cache/".embedded-en"/cap.index.source_fingerprint
        segments=list(folder.glob("segment-*.json"))
        emit("SEGMENT_COUNT",len(segments))
        state=root.parent/"P2"/"auto-lean120-state"
        committed=0
        for f in segments:
            try:
                seg=json.loads(f.read_bytes()); job=seg["job"]
                if re.fullmatch(r"[a-f0-9]{64}",job) and any((state/job).glob("batch-*.json")): committed+=1
            except (ValueError,KeyError,OSError): pass
        emit("SEGMENTS_WITH_BATCH_RECEIPTS",committed)
    try:
        raw=_read_local_ffp("http://127.0.0.1:"+str(cfg.localhost_port)+"/ffp/"+h+"/"+str(idx),3.0)
        streams=json.loads(raw)["streams"]
        subs=[s for s in streams if s.get("codec_type")=="subtitle"]
        emit("FFP_SUBTITLE_COUNT",len(subs))
        en=[]
        for s in subs:
            tags=s.get("tags") or {}; disp=s.get("disposition") or {}
            lang=str(tags.get("language","und")).lower()
            title=str(tags.get("title",""))
            if lang not in ("eng","en","english"): continue
            en.append(s)
            emit("EN_STREAM",str(s.get("index"))+",HI="+str(disp.get("hearing_impaired","MISSING"))+",TITLE_SDH="+str(bool(re.search(r"\b(?:sdh|hi|cc)\b|hearing.impaired|closed.captions",title,re.I)))+",FORCED="+str(disp.get("forced","MISSING"))+",CODEC="+re.sub(r"[^a-z0-9_]","",str(s.get("codec_name","unknown"))))
        emit("FFP_EN_COUNT",len(en))
        try: emit("FFP_PREFERRED_EN_STREAM",_english_text_track(raw))
        except Exception: emit("FFP_PREFERRED_EN_STREAM","UNAVAILABLE")
    except Exception as exc:
        emit("FFP_STATUS","UNAVAILABLE_"+type(exc).__name__)
try: main()
except Exception as exc: emit("AUDIT_ERROR",type(exc).__name__)
'@
$lines=@(& py -3 -I -B -c $code $owner $cache 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'MUTINY_SOURCE_AUDIT_FAILED'}
$doc=@{schema='TTV-MUTINY-SOURCE-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\mutiny-source-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
