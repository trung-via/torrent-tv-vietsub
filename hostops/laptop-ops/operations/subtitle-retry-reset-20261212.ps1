# Owner-authorized recovery of the latest recent terminal subtitle attempt only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.nonce -cnotmatch '^[a-f0-9]{32}$' -or $q.source_commit -cnotmatch '^[a-f0-9]{40}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$py=@'
import hashlib,json,os,pathlib,re,sys,time,uuid
root=pathlib.Path(sys.argv[1]); inbox=root/"inbox"; parent=root.parent/"subtitle-trials/.native-v13"
def read(p):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=65536:raise ValueError()
    return json.loads(p.read_text(encoding="utf-8-sig"))
def events():
    out=[]
    for p in inbox.glob("event-*"):
        if p.suffix not in (".json",".blocked",".review",".done"):continue
        e=read(p)
        if not re.fullmatch("[a-f0-9]{32}",e.get("event_id","")) or p.stem!="event-"+e["event_id"]:continue
        a=e.get("authorized_selection") or {}
        h=a.get("torrent_hash"); s=a.get("server_id"); i=a.get("file_index")
        if not isinstance(s,str) or not isinstance(h,str) or not re.fullmatch("[a-f0-9]{40}|[a-f0-9]{64}",h) or type(i) is not int:continue
        k=hashlib.sha256("\0".join((s,h,str(i))).encode()).hexdigest()
        if k!=e.get("source_fingerprint"):continue
        out.append((getattr(p.stat(),"st_birthtime",p.stat().st_ctime),p,k,e))
    return sorted(out,key=lambda x:x[0],reverse=True)
def main():
    if any(p.is_symlink() or not p.is_dir() for p in (root,inbox,parent)):return "PRIVATE_ROOT_UNVERIFIED"
    ev=events()
    if not ev:return "NO_RECENT_EVENT"
    t,p,key,e=ev[0]
    if not 0<=time.time()-t<=1800:return "NO_RECENT_EVENT"
    if p.suffix not in (".blocked",".review"):return "LATEST_EVENT_NOT_TERMINAL_FAILURE"
    if any(x[1].suffix==".json" and x[2]==key for x in ev):return "SAME_MEDIA_ACTIVE"
    run=parent/key; pending=parent/"browser.pending"
    if run.is_symlink() or not run.is_dir():return "NO_ACQUISITION_RECORD"
    if (run/"verified.json").exists() or (run/"verified.json").is_symlink():return "VERIFIED_SOURCE_PRESERVED"
    terminal=read(run/"terminal.json"); status=terminal.get("status")
    if status=="ACCESS_BLOCKED":return "SOURCE_ACCESS_BLOCKED"
    own=False
    if pending.is_symlink():return "UNKNOWN_BROWSER_CLAIM"
    if pending.exists():
        if not pending.is_file() or not 0<pending.stat().st_size<=256 or pending.read_text("utf-8").strip()!=key:return "OTHER_BROWSER_CLAIM"
        if status!="RESULT_UNKNOWN_REVIEW_REQUIRED":return "UNKNOWN_BROWSER_CLAIM"
        sys.path[:0]=[str(root/"app/poc"/x) for x in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
        from agy_v13_native_producer import _completed_download_failure_idle
        if not _completed_download_failure_idle(root.parent/"NativeBrowserTest/CDP9555Profile",run):return "UNKNOWN_EFFECT_PRESERVED"
        own=True
    else:
        if status not in ("NO_SOURCE","SOURCE_REJECTED","PRE_PROVIDER_BLOCKED"):return "UNKNOWN_EFFECT_PRESERVED"
        if status=="PRE_PROVIDER_BLOCKED" and (run/"provider.started.json").exists():return "UNKNOWN_EFFECT_PRESERVED"
        try:
            with pending.open("x",encoding="utf-8") as f:
                f.write(key);f.flush();os.fsync(f.fileno())
        except FileExistsError:return "BROWSER_BECAME_BUSY"
    try:
        latest=events()
        if not latest or latest[0][1]!=p or any(x[1].suffix==".json" and x[2]==key for x in latest):return "EVENT_CHANGED_NO_RESET"
        if read(run/"terminal.json")!=terminal or (run/"verified.json").exists():return "ATTEMPT_CHANGED_NO_RESET"
        run.rename(parent/(key+".manual-retry-"+uuid.uuid4().hex))
        if pending.read_text("utf-8").strip()==key:pending.unlink()
        return "RESET_ARCHIVED"
    finally:
        if not own and pending.is_file() and not pending.is_symlink() and pending.read_text("utf-8").strip()==key:pending.unlink()
try:print(main())
except Exception:print("RESET_UNVERIFIED_PRIVATE_ERROR")
'@
$f=Join-Path $PSScriptRoot 'subtitle-retry-reset.py'
try{
 [IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
 $rows=@(& py -3 -I -B $f $root 2>$null)
 if($LASTEXITCODE -ne 0 -or $rows.Count -ne 1 -or $rows[0] -cnotmatch '^[A-Z_]{3,80}$'){throw 'RESET_RESULT_INVALID'}
 $doc=[ordered]@{schema='TTV-SUBTITLE-RETRY-RESET-V1';nonce=$q.nonce;source_commit=$q.source_commit;status=$rows[0]}
 $dest=Join-Path $sp ('Receipts\subtitle-retry-'+$q.nonce+'.json')
 $bytes=[Text.UTF8Encoding]::new($false).GetBytes(($doc|ConvertTo-Json -Compress))
 $s=[IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
 try{$s.Write($bytes,0,$bytes.Length);$s.Flush($true)}finally{$s.Dispose()}
}finally{Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue}
