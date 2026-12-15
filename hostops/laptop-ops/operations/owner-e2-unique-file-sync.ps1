# Sync exact merged E2 module and reconcile retained receipt; only list/get, no ADD or launch.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rq.source_commit -cnotmatch '^[a-f0-9]{40}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e2-existing-receipt-'+$rq.nonce)
New-Item -ItemType Directory -Path $run|Out-Null
$reason='E2_RECONCILE_LOCAL_ERROR'
try {
 $py=@'
import hashlib,json,pathlib,sys,os,re,types,urllib.request
root,spool,run=map(pathlib.Path,sys.argv[1:])
rid="000000000000000000000001cd4b1f04"
source_pin="8ac5902c3182c4edf86bb515a8f4cb401c7fe035"
inbox=root/"OwnerBridge/inbox"
outbox=spool/"Receipts"
def read(p,cap):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("INPUT_MISSING")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def blob(raw):
    return hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()
def main():
    if os.name!="nt" or os.environ.get("GITHUB_ACTIONS","").lower()=="true":return "E2_RECONCILE_OWNER_REQUIRED"
    found=False
    for folder in (spool/"History",outbox):
        for p in folder.glob("receipt*.json"):
            try:q=read(p,8192)
            except Exception:continue
            if q.get("schema")=="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" and q.get("nonce")==rid and q.get("source_commit")==source_pin and q.get("operation")=="owner-agy-movie" and q.get("result")=="SUCCESS":found=True
    if not found:return "E2_RECONCILE_ORIGINAL_UNBOUND"
    stage=read(outbox/("odyssey-stage-"+rid+".json"),4096)
    if stage.get("nonce")!=rid or stage.get("reason")!="E2_PLAY_FILE_SELECTION_PENDING":return "E2_RECONCILE_STAGE_UNBOUND"
    selected=inbox/("g2-"+rid+".selected.json")
    receipt=inbox/("g2-"+rid+".library.json")
    s=read(selected,32768);r=read(receipt,8192)
    digest=hashlib.sha256(json.dumps(s,sort_keys=True,separators=(",",":")).encode()).hexdigest()
    h=s["selection"]["expected_hash"]
    title=s["selection"].get("title")
    if title!="Batman Knightfall Part 2: Knightquest" or not isinstance(h,str) or not re.fullmatch("[a-f0-9]{40}",h):return "E2_RECONCILE_IDENTITY_INVALID"
    if s.get("schema")!="TTV-G2-SELECTED-RELEASE-V1" or s.get("request_id")!=rid or s.get("play") is not True or s.get("auto_vietsub") is not True or r.get("schema")!="TTV-G2-LIBRARY-RECEIPT-V1" or r.get("request_id")!=rid or r.get("selection_digest")!=digest or r.get("torrent_hash")!=h or r.get("play") is not True or r.get("status") not in ("FILE_SELECTION_PENDING","LIBRARY_READY"):return "E2_RECONCILE_BINDING_MISMATCH"
    path=root/"OwnerBridge/app/poc/p2-source/owner_movie_handoff.py"
    if path.is_symlink() or not path.is_file() or not 0<path.stat().st_size<1048576:return "E2_RECONCILE_SOURCE_MISSING"
    old=path.read_bytes()
    target="1796885c91d3424db1eec4b2f058a095abf9e321"
    if blob(old) not in ("ba09c0c791876a6543b0300ddafb7b37e413d2a1","3946c6197e01076b4bc22aa9c042607cde68b75a",target):return "E2_RECONCILE_SOURCE_DRIFT"
    if blob(old)!=target:
        url="https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/22eefbc6fae55b0df6e411a1aa8092c8b3647c6d/poc/p2-source/owner_movie_handoff.py"
        with urllib.request.urlopen(url,timeout=30) as response:new=response.read(1048577)
        if len(new)>1048576 or blob(new)!=target:return "E2_RECONCILE_DOWNLOAD_HASH_MISMATCH"
    else:new=old
    code=compile(new,str(path),"exec")
    # Load exact compiled bytes in this fresh Owner process, not a stale pyc.
    m=types.ModuleType("owner_movie_handoff")
    m.__file__=str(path)
    sys.modules[m.__name__]=m
    exec(code,m.__dict__)
    def readonly(payload,timeout):
        if payload=={"action":"list"} or payload=={"action":"get","hash":h}:return m._post(payload,timeout)
        raise m.HandoffHold("E2_RECONCILE_NONREAD_BLOCKED")
    if not m._listed(readonly({"action":"list"},5),h):return "E2_RECONCILE_LIBRARY_NOT_FOUND"
    rows=m._file_rows(readonly({"action":"get","hash":h},5),h)
    if not rows:return "E2_RECONCILE_METADATA_EMPTY"
    expected=s["selection"].get("file_id")
    fid=m._select_file(rows,expected,title)
    if fid is None:return "E2_RECONCILE_STILL_AMBIGUOUS"
    if r["status"]=="LIBRARY_READY" and r.get("file_id")!=fid:return "E2_RECONCILE_PRIOR_FILE_CONFLICT"
    if path.read_bytes()!=old:return "E2_RECONCILE_SOURCE_CHANGED"
    if new!=old:
        (run/"owner_movie_handoff.previous.py").write_bytes(old)
        tmp=path.with_name(path.name+"."+run.name+".tmp")
        with tmp.open("xb") as f:f.write(new);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path)
    if blob(path.read_bytes())!=target:return "E2_RECONCILE_INSTALLED_HASH_MISMATCH"
    # Preserve original selection and backup old receipt; only existing read-only transport.
    (run/"previous-library-receipt.json").write_bytes(receipt.read_bytes())
    status=m.publish_library_receipt(inbox,rid,post=readonly,outbox=outbox)
    if status!="LIBRARY_READY":return "E2_RECONCILE_"+status
    updated=read(receipt,8192);published=read(outbox/receipt.name,8192)
    if updated!=published or updated.get("request_id")!=rid or updated.get("selection_digest")!=digest or updated.get("torrent_hash")!=h or updated.get("file_id")!=fid or updated.get("status")!="LIBRARY_READY" or updated.get("auto_vietsub") is not True:return "E2_RECONCILE_PUBLISH_MISMATCH"
    return "E2_RECONCILE_SYNC_AND_RECEIPT_PUBLISHED"
try:print(main())
except Exception as e:
    reason=str(e)
    if re.fullmatch(r"(?:E2_RECONCILE_|TS_|G2_)[A-Z0-9_]{1,55}",reason):print(reason if reason.startswith("E2_RECONCILE_") else "E2_RECONCILE_"+reason)
    else:print("E2_RECONCILE_ERROR_"+type(e).__name__.upper()[:40])
'@
 $file=Join-Path $run 'reconcile.py'
 [IO.File]::WriteAllText($file,$py,[Text.UTF8Encoding]::new($false))
 $out=@(& py -3 -I -B $file $root $spool $run 2> (Join-Path $run 'python-stderr.txt'))
 if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^E2_RECONCILE_[A-Z0-9_]{3,65}$'){$reason=[string]$out[0]}
}catch{
 [IO.File]::WriteAllText((Join-Path $run 'host-private-error.txt'),($_|Out-String),[Text.UTF8Encoding]::new($false))
}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$reason}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $reason
