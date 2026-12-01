# PR 239: sync only the merged E2 module; verify using existing local metadata, no ADD/play.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rq.source_commit -cnotmatch '^[a-f0-9]{40}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e2-metadata-sync-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$dest=Join-Path $root 'OwnerBridge\app\poc\p2-source\owner_movie_handoff.py'
$stage=Join-Path $run 'owner_movie_handoff.py'
$old='c250e854d386626aaa1f8e17b5c9afb769e2ae0f'
$new='ba09c0c791876a6543b0300ddafb7b37e413d2a1'
$reason='E2_SYNC_LOCAL_ERROR'
function Blob([string]$p) {
 $h=(& git hash-object --no-filters $p 2>$null|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $h -cnotmatch '^[a-f0-9]{40}$'){throw 'E2_SYNC_HASH_ERROR'}
 return $h
}
try {
 $item=Get-Item -LiteralPath $dest
 if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'E2_SYNC_DEST_INVALID'}
 $prior=Blob $dest
 if($prior -cne $old -and $prior -cne $new){$reason='E2_SYNC_INSTALLED_SOURCE_DRIFT';throw $reason}
 if($prior -ceq $old){
  $reason='E2_SYNC_DOWNLOAD_FAILED'
  Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/3e7ee9c2fe7f276085970ef162f103b350189647/poc/p2-source/owner_movie_handoff.py' -OutFile $stage -TimeoutSec 30
  if((Blob $stage) -cne $new){$reason='E2_SYNC_SOURCE_HASH_MISMATCH';throw $reason}
  $reason='E2_SYNC_COMPILE_FAILED'
  & py -3 -I -B -c "import pathlib,sys; compile(pathlib.Path(sys.argv[1]).read_bytes(), sys.argv[1], 'exec')" $stage *> $null
  if($LASTEXITCODE -ne 0){throw $reason}
  $reason='E2_SYNC_REPLACE_FAILED'
  $backup=Join-Path $run 'owner_movie_handoff.previous.py'
  Copy-Item -LiteralPath $dest -Destination $backup
  if((Blob $backup) -cne $old -or (Blob $dest) -cne $old){throw $reason}
  $tmp=$dest+'.pr239-'+$rq.nonce+'.tmp'
  [IO.File]::Copy($stage,$tmp,$false)
  [IO.File]::Replace($tmp,$dest,$null)
 }
 if((Blob $dest) -cne $new){$reason='E2_SYNC_READBACK_MISMATCH';throw $reason}
 $reason='E2_SYNC_INSTALLED_PROBE_FAILED'
 $py=@'
import pathlib,sys,json,hashlib
root=pathlib.Path(sys.argv[1])
sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-source"))
import owner_movie_handoff as m
rid="000000000000000000000001b378e23e"
inbox=root/"OwnerBridge/inbox"
def main():
    # Confirm the live import uses exact deployed source, not a cached module.
    raw=pathlib.Path(m.__file__).read_bytes()
    if hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()!="ba09c0c791876a6543b0300ddafb7b37e413d2a1":return "E2_SYNC_IMPORT_DRIFT"
    # Original request and receipt are read only; no publication or replay.
    s=json.loads((inbox/("g2-"+rid+".selected.json")).read_text(encoding="utf-8-sig"))
    r=json.loads((inbox/("g2-"+rid+".library.json")).read_text(encoding="utf-8-sig"))
    if s.get("request_id")!=rid or r.get("request_id")!=rid or r.get("selection_digest")!=hashlib.sha256(json.dumps(s,sort_keys=True,separators=(",",":")).encode()).hexdigest():return "E2_SYNC_PRIOR_BINDING_MISMATCH"
    h=s["selection"]["expected_hash"]
    if r.get("torrent_hash")!=h:return "E2_SYNC_PRIOR_HASH_MISMATCH"
    result=m.resolve_existing_file(h,s["selection"].get("file_id"))
    return "E2_SYNC_INSTALLED_"+result.status
try:print(main())
except m.HandoffHold as e:print("E2_SYNC_"+str(e))
except Exception as e:print("E2_SYNC_PROBE_"+type(e).__name__.upper()[:40])
'@
 $f=Join-Path $run 'probe.py'
 [IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
 $out=@(& py -3 -I -B $f $root 2> (Join-Path $run 'python-stderr.txt'))
 if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^E2_SYNC_[A-Z0-9_]{3,70}$'){$reason=[string]$out[0]}
}catch{
 [IO.File]::WriteAllText((Join-Path $run 'host-private-error.txt'),($_|Out-String),[Text.UTF8Encoding]::new($false))
}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$reason}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $reason
