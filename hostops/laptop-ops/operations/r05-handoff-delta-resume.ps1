# Deploy only the merged #245 P2-source handoff module, then resume the exact retained request.
# No AGY call, no Owner restart, no new selection, no APK or pairing changes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\r05-delta-resume-'+$rq.nonce)
[IO.Directory]::CreateDirectory($run)|Out-Null
$py=@'
import hashlib,json,os,pathlib,re,sys,urllib.request
root,spool,run=map(pathlib.Path,sys.argv[1:4])
rid=f"{7361680657:032x}"
old="ba09c0c791876a6543b0300ddafb7b37e413d2a1"
new="3946c6197e01076b4bc22aa9c042607cde68b75a"
source_commit="6f44076e3a5e4437a2456ab39cc926bd34cda6b8"
rel="poc/p2-source/owner_movie_handoff.py"
def regular(p):
    return p.exists() and not p.is_symlink() and not (getattr(p.stat(),"st_file_attributes",0)&1024)
def read(p,cap=262144):
    if not regular(p) or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("FILE")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def blob(raw):
    raw=raw.replace(b"\r\n",b"\n")
    return hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()
def install():
    dst=root/"OwnerBridge/app"/rel
    if not all(regular(p) for p in (dst,dst.parent,dst.parent.parent,root/"OwnerBridge/app",root/"OwnerBridge")) or not dst.is_file():
        return "R05_DELTA_TARGET_MISSING"
    current=dst.read_bytes()
    if blob(current)==new:return "ALREADY_CURRENT"
    if blob(current)!=old:return "R05_DELTA_TARGET_DRIFT"
    url="https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/"+source_commit+"/"+rel
    with urllib.request.urlopen(url,timeout=15) as response:
        raw=response.read(2097153)
    if not 0<len(raw)<=2097152 or blob(raw)!=new:return "R05_DELTA_SOURCE_MISMATCH"
    compile(raw,str(dst),"exec")
    backup=root/"OwnerBridge/backups"/("r05-handoff-"+run.name.removeprefix("r05-delta-resume-"))
    backup.mkdir(parents=True,exist_ok=False)
    with (backup/dst.name).open("xb") as f:
        f.write(current);f.flush();os.fsync(f.fileno())
    if blob((backup/dst.name).read_bytes())!=old:return "R05_DELTA_BACKUP_MISMATCH"
    tmp=dst.with_name("."+dst.name+"."+run.name+".tmp")
    try:
        with tmp.open("xb") as f:
            f.write(raw);f.flush();os.fsync(f.fileno())
        if blob(dst.read_bytes())!=old:return "R05_DELTA_TARGET_DRIFT"
        os.replace(tmp,dst)
        if blob(dst.read_bytes())!=new:
            raise RuntimeError("READBACK")
    finally:
        tmp.unlink(missing_ok=True)
    return "APPLIED"
def main():
    state=install()
    if state not in ("APPLIED","ALREADY_CURRENT"):return state
    prefix="R05_DELTA_"+state+"_"
    inbox=root/"OwnerBridge/inbox";outbox=spool/"Receipts"
    try:
        stage=read(outbox/("odyssey-stage-"+rid+".json"))
        if stage.get("schema")!="TTV-ODYSSEY-STAGE-V1" or stage.get("nonce")!=rid or stage.get("reason")!="TS_RESPONSE_UNVERIFIED":
            return prefix+"PRIOR_STAGE_MISMATCH"
        original=read(spool/"Requests"/("agy-movie-"+rid+".json"),2048)
        if original!={"schema":"TTV-AGY-MOVIE-PLAY-V1","request_id":rid,"source_commit":"8682e0996da6efc264b2f377f574eaa441197499","title":"A Story of Derry","year":2026}:
            return prefix+"PRIOR_REQUEST_MISMATCH"
        observation=root/"LaptopHostOps"/("agy-movie-"+rid)/"result.json"
        o=read(observation,2097152);f=o.get("model_final") or {};c=f.get("candidate") or {}
        selected=read(inbox/("g2-"+rid+".selected.json"),32768);v=selected.get("selection") or {}
        if not (o.get("request_id")==rid and o.get("cli_exit")==0 and o.get("site_evidence")=="SITE_READ" and f.get("request_id")==rid and f.get("title")==original["title"] and f.get("year")==original["year"] and f.get("status")=="CANDIDATE_SELECTED" and selected.get("schema")=="TTV-G2-SELECTED-RELEASE-V1" and selected.get("request_id")==rid and selected.get("play") is True and selected.get("auto_vietsub") is True and v.get("title")==f.get("title") and selected.get("observed_year")==f.get("year") and selected.get("observed_release")==c.get("release") and isinstance(c.get("magnet"),str) and c["magnet"]==v.get("link")):
            return prefix+"PRIOR_SELECTION_UNBOUND"
        sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-source"))
        from owner_movie_handoff import publish_observed_request,HandoffHold
        import owner_movie_handoff as mod
        if pathlib.Path(mod.__file__).resolve()!=(root/"OwnerBridge/app"/rel).resolve():
            return prefix+"CONSUMER_PATH_MISMATCH"
        try:
            result=publish_observed_request(inbox,rid,observation,outbox=outbox)
        except HandoffHold as exc:
            code=str(exc)
            return prefix+code if re.fullmatch("[A-Z0-9_]{3,55}",code) else prefix+"HANDOFF_HOLD"
        return prefix+"E2_PLAY_"+result if result in ("LIBRARY_READY","FILE_SELECTION_PENDING") else prefix+"RESULT_UNVERIFIED"
    except Exception:
        return prefix+"HANDOFF_EFFECT_RECONCILE"
try:print(main())
except Exception:print("R05_DELTA_INSTALL_UNVERIFIED")
'@
$f=Join-Path $run 'resume.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$code='R05_DELTA_EXECUTION_UNVERIFIED'
$out=@(& py -3 -I -B $f $root $spool $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
