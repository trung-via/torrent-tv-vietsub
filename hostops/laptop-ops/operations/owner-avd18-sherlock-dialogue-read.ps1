# Owner-context AVD18: read only production cache; private report, no provider or TV.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$id=[Security.Principal.WindowsIdentity]::GetCurrent()
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive -or $id.User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20')){throw 'AVD18_OWNER_CONTEXT_REQUIRED'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD18_REQUEST_INVALID'}
$python=@'
import ast,collections,datetime,hashlib,json,pathlib,re,sys
root=pathlib.Path(sys.argv[1])
base=root.parent
cache=base/"subtitle-trials"
# Explicitly local, no output of media paths, private identifiers, or lines.
def read(p,cap=16*1024*1024):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap: raise ValueError("READ")
    return json.loads(p.read_bytes())
def main():
    if root.is_symlink() or not root.is_dir() or cache.is_symlink(): return {"status":"OWNER_PRIVATE_ROOT_UNVERIFIED"}
    sys.path[:0]=[str(root/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
    from owner_session_bridge import _authorized_selection
    from owner_embedded_smart_seek import load_capture,aggregate_segments
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from cue_pipeline import parse_cues
    from matcher import Media
    from dual_subtitle_catalog import DualSubtitleCatalog
    from cached_en_direct_handoff import CachedEnReceipt,prepare_local_translation_source
    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
    # Match the most recent exact Sherlock claim before the Human observation;
    # older Dec 9 timing fixture is deliberately outside this six-hour window.
    end=datetime.datetime(2026,12,10,13,53,tzinfo=datetime.timezone.utc).timestamp()
    start=end-6*3600
    with (root/"diagnostics/owner-full.log").open("rb") as f:
        n=f.seek(0,2); off=max(0,n-33554432); f.seek(off); raw=f.read(33554432)
    if off: raw=raw.partition(b"\n")[2]
    claims=set()
    for line in raw.decode("utf-8","replace").splitlines():
        if line.startswith("OWNER_FULL_TRACE "):
            try:
                k,v=line.split(" ",2)[1:]; v=ast.literal_eval(v)
                if k.strip("'")=="P2_EVENT_CLAIMED" and isinstance(v,dict):
                    claims.add((v.get("event_id"),v.get("source_fingerprint"),v.get("tv_session_id")))
            except (ValueError,SyntaxError,TypeError): pass
    hits={}
    for p in (root/"inbox").glob("event-*"):
        try:
            if p.suffix not in (".json",".blocked",".review",".done") or not start<=p.stat().st_ctime<=end: continue
            e=read(p,65536); eid=e["event_id"]; fp=e["source_fingerprint"]; sess=e["tv_session_id"]
            if p.stem!="event-"+eid or not re.fullmatch("[a-f0-9]{32}",eid) or "sherlock" not in re.findall("[a-z0-9]+",e["selected_video_filename"].lower()):continue
            if (eid,fp,sess) not in claims:continue
            a=_authorized_selection(e["authorized_selection"],fp,sess)
            hits[eid]=(p.stat().st_ctime,e,a)
        except (OSError,ValueError,TypeError,KeyError): continue
    if not hits:return {"status":"NO_EXACT_RECENT_SHERLOCK_EVENT"}
    ordered=sorted(hits.values(),key=lambda v:v[0],reverse=True)
    if len(ordered)>1 and ordered[0][0]==ordered[1][0]:return {"status":"AMBIGUOUS_LATEST_EVENT"}
    _,e,a=ordered[0];fp=e["source_fingerprint"]
    worker=AutomaticLean120Worker(state_root=base/"P2/auto-lean120-state",profile=load_profile(root/"app/poc/p2-aisub/translator_profile.json"),glossary={},first_window_cues=20,preserve_hydrogen_jobs=True)
    mode=a.get("source_mode","auto")
    if mode not in ("auto","embedded","f3"):return {"status":"UNVERIFIED_SOURCE_MODE"}
    media=Media(a["server_id"],a["torrent_hash"],a["file_index"],e["selected_video_filename"])
    catalog=DualSubtitleCatalog(cache,native=True)
    receipt=None if mode=="embedded" else catalog.read(media,fp,"f3_en" if mode=="f3" else "ai_en")
    if receipt is not None:
        handoff=prepare_local_translation_source(CachedEnReceipt(receipt.file,receipt.sha256,receipt.cues,language=receipt.language),private_root=cache)
        rev=R2OwnerProgressiveRegistry._committed_revision(worker,handoff)
        if rev is None:return {"status":"NO_VERIFIED_VI"}
        src=parse_cues(pathlib.Path(receipt.file).read_bytes(),"srt")
        vi=parse_cues(rev.payload,"srt")
        if len(vi)>len(src) or len(vi)!=rev.translated_count or any((x.start_ms,x.end_ms)!=(y.start_ms,y.end_ms) for x,y in zip(src,vi)):return {"status":"TIMELINE_MISMATCH"}
        pairs=[(i+1,x.start_ms,x.end_ms,x.text,y.text) for i,(x,y) in enumerate(zip(src,vi))]
        complete=rev.complete;language=receipt.language
    else:
        from owner_embedded_smart_seek import load_manual_capture
        from agy_v13_native_producer import retained_native_no_source
        if mode=="auto" and not retained_native_no_source(cache,media):return {"status":"AUTO_EMBEDDED_ADMISSION_UNVERIFIED"}
        if not media.filename.lower().endswith(".mkv"):return {"status":"NO_VERIFIED_COMPLETE_SOURCE"}
        options=[fp,hashlib.sha256(("TTV-MANUAL-EMBEDDED-MULTI-V1:"+fp).encode()).hexdigest()]
        if mode=="embedded":options.append(hashlib.sha256(("TTV-EMBEDDED-PGS-JPN-V1:"+fp).encode()).hexdigest())
        found=[(key,sorted((cache/".embedded-en"/key).glob("capture-*.json"))) for key in options]
        found=[(key,p) for key,p in found if p]
        if not found:return {"status":"NO_VERIFIED_CAPTURE_"+mode.upper()}
        sizes={read(paths[-1],32*1024*1024)["payload"]["index"]["file_size"] for key,paths in found}
        if len(sizes)!=1:return {"status":"CAPTURE_SIZE_CONFLICT"}
        saved=load_manual_capture(cache,fp,sizes.pop(),allow_pgs=mode=="embedded")
        if saved is None:return {"status":"NO_VERIFIED_CAPTURE_"+mode.upper()}
        agg=aggregate_segments(cache,saved,worker)
        if agg is None:return {"status":"NO_VERIFIED_VI"}
        source={n:(s,t,txt) for n,s,t,txt in saved.cues}
        vi=parse_cues(agg.payload,"srt")
        if len(vi)!=len(agg.ordinals):return {"status":"TIMELINE_MISMATCH"}
        pairs=[(n+1,source[n][0],source[n][1],source[n][2],c.text) for n,c in zip(agg.ordinals,vi)]
        complete=agg.index_complete; language=saved.index.source_language
    if not pairs:return {"status":"NO_VERIFIED_PAIRS"}
    # Heuristic cue labels, not inferred speaker/emotion facts. Retain local
    # neighboring cue context for listening review. No synthetic subtitle edits.
    groups=collections.defaultdict(list)
    for i,(n,s,t,original,vi) in enumerate(pairs):
        z=vi.strip();words=len(z.split()); dur=max(1,t-s)
        prev=pairs[i-1] if i and pairs[i-1][0]+1==n else None
        nxt=pairs[i+1] if i+1<len(pairs) and pairs[i+1][0]==n+1 else None
        labels=[]
        if "?" in z:labels.append("question")
        if "!" in z:labels.append("exclamation")
        if re.search(r"(?:\.\.\.|…)",z):labels.append("hesitation_or_trailing")
        if re.search(r"(?:^|\n)\s*[-–—]\s*",z):labels.append("explicit_turn_marker")
        if z.endswith(("-", "–","—")):labels.append("interruption_marker")
        if words>=18:labels.append("long_phrase")
        if words*1000/dur>=4.5:labels.append("dense_speech")
        if nxt and 0<=nxt[1]-t<=350:labels.append("rapid_adjacency")
        if nxt and z.endswith(",") and nxt[4].lstrip()[:1].islower():labels.append("possible_continuation")
        if not labels:labels.append("ordinary")
        for label in labels:groups[label].append(i)
    selected=set()
    # Round-robin over diverse observable categories, max 36 unique examples.
    keys=sorted(groups,key=lambda k:(len(groups[k]),k))
    for j in range(4):
        for key in keys:
            v=groups[key]
            if j<len(v) and len(selected)<36:
                selected.add(v[round(j*(len(v)-1)/max(1,min(4,len(v))-1))])
    for i in range(len(pairs)):
        if len(selected)>=min(24,len(pairs)):break
        selected.add(i)
    report={"schema":"TTV-AVD18-PRIVATE-DIALOGUE-V1","event_id":e["event_id"],"source_fingerprint":fp,"tv_session_id":e["tv_session_id"],"selected_video_filename":e["selected_video_filename"],"source_language":language,"index_complete":bool(complete),"paired_cues":len(pairs),"category_counts":{k:len(v) for k,v in groups.items()},"examples":[]}
    for i in sorted(selected):
        n,s,t,src,vi=pairs[i]
        context=[{"ordinal":x[0],"start_ms":x[1],"end_ms":x[2],"source":x[3],"vi":x[4]} for x in pairs[max(0,i-1):i+2] if abs(x[0]-n)<=1]
        report["examples"].append({"ordinal":n,"start_ms":s,"end_ms":t,"labels":[k for k,v in groups.items() if i in v],"source":src,"vi":vi,"context":context})
    # Only a new private report in the Owner's existing Downloads. No overwrite,
    # no changes to production storage, no raw media in public runner logs.
    target=root.parents[3]/"Downloads"/"TorrentTV-AVD18-Sherlock-dialogue-20261210.json"
    if not target.parent.is_dir() or target.parent.is_symlink():return {"status":"PRIVATE_OUTPUT_UNAVAILABLE"}
    if target.exists():
        old=read(target)
        if old.get("event_id")!=e["event_id"] or old.get("source_fingerprint")!=fp:return {"status":"PRIVATE_OUTPUT_CONFLICT"}
        return {"status":"EXISTING_REPORT","paired_cues":old["paired_cues"],"examples":len(old["examples"]),"index_complete":old["index_complete"],"categories":old["category_counts"]}
    with target.open("x",encoding="utf-8") as f:json.dump(report,f,ensure_ascii=False,indent=2)
    return {"status":"PRIVATE_REPORT_CREATED","paired_cues":len(pairs),"examples":len(selected),"index_complete":bool(complete),"categories":report["category_counts"]}
try: out=main()
except PermissionError:out={"status":"OWNER_PRIVATE_READ_DENIED"}
except Exception as exc:out={"status":"READ_INCOMPLETE","error_type":type(exc).__name__}
print(json.dumps(out,ensure_ascii=True,separators=(",",":")))
'@
$pyfile=Join-Path $PSScriptRoot 'avd18-dialogue-read.py'
[IO.File]::WriteAllText($pyfile,$python,[Text.UTF8Encoding]::new($false))
$rows=@(& py -3 -I -B $pyfile $root 2>$null)
if($LASTEXITCODE -ne 0 -or $rows.Count -ne 1){throw 'AVD18_PYTHON_READ_FAILED'}
$v=$rows[0]|ConvertFrom-Json
if($v.status -cnotmatch '^[A-Z_]{3,64}$'){throw 'AVD18_STATUS_INVALID'}
$summary=[ordered]@{schema='TTV-AVD18-DIALOGUE-RESULT-V1';nonce=$q.nonce;status=[string]$v.status}
if($v.status -cin @('PRIVATE_REPORT_CREATED','EXISTING_REPORT')){
 $summary.paired_cues=[int]$v.paired_cues
 $summary.examples=[int]$v.examples
 $summary.index_complete=[bool]$v.index_complete
}
$summaryPath=Join-Path $spool ('Receipts\avd18-dialogue-'+$q.nonce+'.json')
$bytes=[Text.UTF8Encoding]::new($false).GetBytes(($summary|ConvertTo-Json -Compress))
$f=[IO.File]::Open($summaryPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$f.Write($bytes,0,$bytes.Length);$f.Flush($true)}finally{$f.Dispose()}
Write-Output ('AVD18_DIALOGUE_STATUS='+$v.status)
