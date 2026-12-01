# Complete only the prior bound E2 receipt. No ADD, provider, TV launch or new request.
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
import hashlib,json,pathlib,sys,os
root,spool,run=map(pathlib.Path,sys.argv[1:])
if os.name!="nt" or os.environ.get("GITHUB_ACTIONS","").lower()=="true":raise SystemExit(2)
sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-source"))
import owner_movie_handoff as m
rid="000000000000000000000001b378e23e"
source_pin="71f03c69ddc18e0ec002b6bc216b6bc92cfd2cb2"
inbox=root/"OwnerBridge/inbox"
outbox=spool/"Receipts"
def read(p,cap):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise m.HandoffHold("E2_RECONCILE_INPUT_MISSING")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    raw=pathlib.Path(m.__file__).read_bytes()
    if hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()!="ba09c0c791876a6543b0300ddafb7b37e413d2a1":return "E2_RECONCILE_SOURCE_DRIFT"
    hist=read(spool/"History"/("receipt-"+rid+".json"),8192)
    if hist.get("schema")!="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" or hist.get("nonce")!=rid or hist.get("source_commit")!=source_pin or hist.get("operation")!="owner-agy-movie" or hist.get("result")!="SUCCESS":return "E2_RECONCILE_ORIGINAL_UNBOUND"
    selected=inbox/("g2-"+rid+".selected.json")
    receipt=inbox/("g2-"+rid+".library.json")
    s=read(selected,32768);r=read(receipt,8192)
    digest=hashlib.sha256(json.dumps(s,sort_keys=True,separators=(",",":")).encode()).hexdigest()
    h=s["selection"]["expected_hash"]
    if s.get("schema")!="TTV-G2-SELECTED-RELEASE-V1" or s.get("request_id")!=rid or s.get("play") is not True or r.get("schema")!="TTV-G2-LIBRARY-RECEIPT-V1" or r.get("request_id")!=rid or r.get("selection_digest")!=digest or r.get("torrent_hash")!=h or r.get("play") is not True or r.get("status") not in ("FILE_SELECTION_PENDING","LIBRARY_READY"):return "E2_RECONCILE_BINDING_MISMATCH"
    def readonly(payload,timeout):
        if payload=={"action":"list"} or payload=={"action":"get","hash":h}:
            return m._post(payload,timeout)
        raise m.HandoffHold("E2_RECONCILE_NONREAD_BLOCKED")
    live=m.resolve_existing_file(h,s["selection"].get("file_id"),post=readonly)
    if live.status!="LIBRARY_READY":return "E2_RECONCILE_"+live.status
    if r["status"]=="LIBRARY_READY" and r.get("file_id")!=live.file_id:return "E2_RECONCILE_PRIOR_FILE_CONFLICT"
    backup=run/"previous-library-receipt.json"
    with backup.open("xb") as f:f.write(receipt.read_bytes())
    status=m.publish_library_receipt(inbox,rid,post=readonly,outbox=outbox)
    if status!="LIBRARY_READY":return "E2_RECONCILE_"+status
    updated=read(receipt,8192);published=read(outbox/receipt.name,8192)
    if updated!=published or updated.get("request_id")!=rid or updated.get("selection_digest")!=digest or updated.get("torrent_hash")!=h or updated.get("file_id")!=live.file_id or updated.get("status")!="LIBRARY_READY":return "E2_RECONCILE_PUBLISH_MISMATCH"
    return "E2_RECONCILE_RECEIPT_PUBLISHED"
try:print(main())
except m.HandoffHold as e:print(str(e) if str(e).startswith("E2_RECONCILE_") else "E2_RECONCILE_"+str(e))
except Exception as e:print("E2_RECONCILE_ERROR_"+type(e).__name__.upper()[:40])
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
