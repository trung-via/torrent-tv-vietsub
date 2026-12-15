# Audit exact file identity in an existing multi-file selection. No ADD or playback.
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
import hashlib,json,pathlib,sys,os,re
root,spool,run=map(pathlib.Path,sys.argv[1:])
rid="000000000000000000000001cd4b1f04"
source_pin="8ac5902c3182c4edf86bb515a8f4cb401c7fe035"
inbox=root/"OwnerBridge/inbox"
outbox=spool/"Receipts"
sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-source"))
import owner_movie_handoff as m
def read(p,cap):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise m.HandoffHold("E2_RECONCILE_INPUT_MISSING")
    return json.loads(p.read_text(encoding="utf-8-sig"))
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
    if not isinstance(h,str) or not re.fullmatch("[a-f0-9]{40}",h):return "E2_RECONCILE_HASH_INVALID"
    if s.get("schema")!="TTV-G2-SELECTED-RELEASE-V1" or s.get("request_id")!=rid or s.get("play") is not True or r.get("schema")!="TTV-G2-LIBRARY-RECEIPT-V1" or r.get("request_id")!=rid or r.get("selection_digest")!=digest or r.get("torrent_hash")!=h or r.get("play") is not True or r.get("status") not in ("FILE_SELECTION_PENDING","LIBRARY_READY"):return "E2_RECONCILE_BINDING_MISMATCH"
    def readonly(payload,timeout):
        if payload=={"action":"list"} or payload=={"action":"get","hash":h}:return m._post(payload,timeout)
        raise m.HandoffHold("E2_RECONCILE_NONREAD_BLOCKED")
    if not m._listed(readonly({"action":"list"},5),h):return "E2_RECONCILE_LIBRARY_NOT_FOUND"
    meta=readonly({"action":"get","hash":h},5)
    rows=m._file_rows(meta,h)
    if not rows:return "E2_RECONCILE_METADATA_EMPTY"
    primary=[x for x in rows if isinstance(x,dict) and isinstance(x.get("path"),str) and m._VIDEO.search(x["path"]) and not m._EXTRA.search(x["path"])]
    expected=s["selection"].get("file_id")
    fid=m._select_file(rows,expected)
    if fid is not None:return "E2_RECONCILE_EXISTING_READY"
    # Compare only the basename, not a shared collection directory.
    def tokens(value):return re.findall(r"[a-z0-9]+",value.casefold())
    title=s["selection"].get("title")
    if title!="Batman Knightfall Part 2: Knightquest":return "E2_RECONCILE_TITLE_UNBOUND"
    wanted=tokens(title)
    release=tokens(s.get("observed_release",""))
    flags=[]
    for row in primary:
        filename=re.split(r"[/\\]",row["path"])[-1]
        name=tokens(filename.rsplit(".",1)[0])
        full=any(name[i:i+len(wanted)]==wanted for i in range(len(name)-len(wanted)+1))
        # Distinguish the requested named part from other parts, without exporting names.
        arc="knightquest" in name
        part2=any(name[i:i+2] in (["part","2"],["part","ii"],["part","02"]) for i in range(len(name)-1))
        otherpart=any(name[i]=="part" and name[i+1] in ("1","01","i","3","03","iii") for i in range(len(name)-1))
        release_match=bool(release and name==release)
        flags.append(str(int(full))+str(int(arc))+str(int(part2))+str(int(otherpart))+str(int(release_match)))
    return "E2_RECONCILE_FILE_FLAGS_"+"_".join(flags[:8])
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
