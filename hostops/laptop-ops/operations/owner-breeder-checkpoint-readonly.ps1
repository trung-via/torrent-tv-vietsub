# Read only: exact Breeder EN receipt, existing P2 checkpoints, contextual P4 logs.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'BREEDER_READ_CONTEXT'}
$py=@'
import os,sys,pathlib,json,hashlib,re,datetime
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
spool=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub"/"LaptopHostOps"
out={"schema":"TTV-BREEDER-CHECKPOINT-READ-V1","nonce":sys.argv[1],"status":"UNVERIFIED","en_cues":0,"revision":0,"windows":0,"translated_cues":0,"final":"UNVERIFIED","first_origin":"UNVERIFIED","p4_cursor_source":"UNVERIFIED","post_resume_revision_200":0,"post_resume_revision_204":0,"original_claims":0,"original_done":0,"original_blocked":0,"new_session_events":0}
def read(p,limit=32768):
    if not p.is_file() or p.is_symlink() or not 0<p.stat().st_size<=limit:raise ValueError("RECORD_INVALID")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def blob(p):
    b=p.read_bytes().replace(b"\r\n",b"\n")
    return hashlib.sha1(("blob "+str(len(b))+"\0").encode()+b).hexdigest()
def birth(p):
    return getattr(p.stat(),"st_birthtime",p.stat().st_ctime)
def main():
    app=root/"app"/"poc"
    sys.path[:0]=[str(app/"p2-sub-discovery"),str(app/"p2-aisub"),str(app/"p2-source"),str(app/"p3-vietsub-trigger")]
    from matcher import Media
    from dual_subtitle_catalog import DualSubtitleCatalog
    from cached_en_direct_handoff import CachedEnReceipt,prepare_local_translation_source
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
    from agy_v13_native_producer import _retained_verified
    rid=f"{7348333373:032x}"
    lib=read(spool/"Receipts"/("g2-"+rid+".library.json"))
    if lib.get("request_id")!=rid or lib.get("status")!="LIBRARY_READY":raise ValueError("LIBRARY_BINDING")
    h,idx=lib["torrent_hash"],lib["file_id"]
    profile=read(root/"p3-p4-policy.json")["profile_id"]
    fp=hashlib.sha256("\0".join((profile,h,str(idx))).encode()).hexdigest()
    jobs=[]
    for n,(dirname,dirs,files) in enumerate(os.walk(root.parent)):
        if n>=2000:break
        base=pathlib.Path(dirname)
        dirs[:]=[name for name in dirs if name.lower() not in ("app","diagnostics","inbox","__pycache__",".git","nativebrowsertest","laptophostops","node_modules","chrome","user data") and not (base/name).is_symlink()]
        if ".native-v13" in dirs:
            j=base/".native-v13"/fp
            if j.is_dir() and not j.is_symlink():jobs.append((base,j))
            dirs.remove(".native-v13")
        if len(base.relative_to(root.parent).parts)>=5:dirs[:]=[]
    if len(jobs)!=1:raise ValueError("NATIVE_JOB_NOT_UNIQUE")
    base,job=jobs[0]
    media=Media(**read(job/"evidence.json",16777216)["media"])
    if media.key!=(profile,h,idx):raise ValueError("MEDIA_BINDING")
    proof,asset=_retained_verified(job,media)
    receipt=DualSubtitleCatalog(base,native=True).read(media,fp,"ai_en")
    if receipt is None or (receipt.sha256,receipt.cues)!=(asset.sha256,asset.cues):raise ValueError("EN_INDEX_NOT_BOUND")
    out["en_cues"]=receipt.cues
    source=prepare_local_translation_source(CachedEnReceipt(receipt.file,receipt.sha256,receipt.cues),private_root=base)
    state=root.parent/"P2"/"auto-lean120-state"
    worker=AutomaticLean120Worker(state_root=state,profile=load_profile(app/"p2-aisub"/"translator_profile.json"),glossary={},first_window_cues=50,preserve_hydrogen_jobs=True)
    digest=worker.job_fingerprint(source)
    folder=state/digest
    latest=R2OwnerProgressiveRegistry._committed_revision(worker,source)
    if latest is not None:
        out["revision"]=latest.version
        session=worker.progressive_session(source)
        out["windows"]=len(session.windows)
        out["translated_cues"]=sum(len(w.ids) for w in session.windows[:latest.version])
        first=folder/"batch-0001.json"
        resumed=datetime.datetime(2026,12,2,15,39,0,tzinfo=datetime.timezone.utc).timestamp()
        out["first_origin"]="AFTER_RESUME" if birth(first)>=resumed else "BEFORE_RESUME"
        final=folder/"vi-final.srt"
        if final.is_file() and not final.is_symlink():
            out["final"]="VERIFIED" if latest.version==out["windows"] and hashlib.sha256(final.read_bytes()).hexdigest()==latest.sha256 else "NOT_VERIFIED"
        else:out["final"]="PENDING"
    out["status"]="CHECKPOINT_VERIFIED" if latest is not None else "EN_VERIFIED_P2_PENDING"
    activation=app/"p2-aisub"/"paired_activation.py"
    feed=app/"p2-aisub"/"lan_revision_feed.py"
    out["p4_cursor_source"]="PRESENT" if "X-P4-Applied-Revision" in activation.read_text(encoding="utf-8") and "applied_revision" in feed.read_text(encoding="utf-8") else "NOT_PROVEN"
    begin=datetime.datetime(2026,12,2,14,39,37,tzinfo=datetime.timezone.utc).timestamp()
    events=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".done",".json",".blocked",".review"):continue
        try:
            e=read(p)
            if e.get("source_fingerprint")==fp:events.append((p,e,birth(p)))
        except Exception:continue
    orig=[e for p,e,t in events if begin-2<=t<=begin+280]
    out["new_session_events"]=sum(t>begin+280 for p,e,t in events)
    if len(orig)==1:
        eid=orig[0]["event_id"].encode()
        log=root/"diagnostics"/"owner-full.log"
        with log.open("rb") as f:
            f.seek(max(0,log.stat().st_size-16777216));lines=f.read(16777216).splitlines()
        claims=[i for i,l in enumerate(lines) if b"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'" in l and eid in l]
        out["original_claims"]=len(claims)
        out["original_done"]=sum(b"OWNER_FULL_TRACE 'P2_EVENT_FINISHED'" in l and eid in l for l in lines)
        out["original_blocked"]=sum(b"OWNER_FULL_TRACE 'P2_EVENT_BLOCKED'" in l and eid in l for l in lines)
        if len(claims)==2:
            tail=lines[claims[-1]:]
            out["post_resume_revision_200"]=sum(b"P4_REVISION_HTTP_200" in l for l in tail)
            out["post_resume_revision_204"]=sum(b"P4_REVISION_HTTP_204" in l for l in tail)
try:main()
except Exception as exc:
    code=str(exc)
    out["status"]=code if re.fullmatch(r"[A-Z0-9_]{1,90}",code) else "UNVERIFIED_PRIVATE_ERROR"
print(json.dumps(out,separators=(",",":")))
'@
$pyFile=Join-Path ([IO.Path]::GetTempPath()) ('ttv-breeder-read-'+[Guid]::NewGuid().ToString('N')+'.py')
try {
    [IO.File]::WriteAllText($pyFile,$py,[Text.UTF8Encoding]::new($false))
    $raw=& py -3 -I -B $pyFile $rq.nonce 2>$null
    if($LASTEXITCODE -ne 0){throw 'BREEDER_READ_FAILED'}
}finally{Remove-Item -LiteralPath $pyFile -Force -ErrorAction SilentlyContinue}
$v=($raw|Out-String).Trim()|ConvertFrom-Json
if($v.schema -cne 'TTV-BREEDER-CHECKPOINT-READ-V1' -or $v.nonce -cne $rq.nonce){throw 'BREEDER_READ_BINDING'}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\breeder-checkpoint-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
