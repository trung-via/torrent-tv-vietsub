# Human-approved G1 encoding fix: two merged modules and one exact completed artifact recovery.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$app=Join-Path $owner 'app'
$taskName='TorrentTV-Vietsub-OwnerAgent'
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$source='c1404e96a8628ccc3ca0a27038d02eec457ffa9c'
$stage=Join-Path $owner ('staged-releases\g1-encoding-'+$rq.nonce)
function Hash([string]$p){$i=Get-Item -LiteralPath $p -Force;if($i.PSIsContainer -or ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'FILE_INVALID'};(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant()}
function Task{
 $t=Get-ScheduledTask -TaskName $taskName -TaskPath '\'
 $s=[string]$t.Principal.UserId
 if($s -notmatch '^S-\d'){$s=([Security.Principal.NTAccount]::new($s).Translate([Security.Principal.SecurityIdentifier])).Value}
 if($s -cne $sid -or [string]$t.Principal.LogonType -ine 'Interactive' -or @($t.Actions).Count -ne 1 -or [string]$t.Actions[0].Arguments -notmatch 'start-owner-session-agent\.ps1'){throw 'TASK_IDENTITY'}
 $t
}
function Workers{
 $paths=@((Join-Path $app 'poc\p2-sub-discovery\owner_p3_p4_entrypoint.py'),(Join-Path $app 'poc\p2-sub-discovery\owner_session_bridge.py'))
 foreach($p in @(Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe' OR Name='py.exe'")){
   if([string]$p.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'){continue}
   $matches=@($paths|Where-Object{([string]$p.CommandLine).IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0})
   $who=Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid
   if($matches.Count -ne 1 -or $who.ReturnValue -ne 0 -or $who.Sid -cne $sid -or -not $p.CreationDate){throw 'WORKER_IDENTITY'}
   $p
 }
}
function Ready([long]$old,[long]$since){
 try{
   $h=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
   $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$h.observed_utc_epoch
   if($h.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or $h.state -cne 'READY' -or $age -lt 0 -or $age -gt 30 -or [long]$h.pid -eq $old -or [long]$h.observed_utc_epoch -lt $since){return 0}
   if(@(Workers|Where-Object{[long]$_.ProcessId -eq [long]$h.pid}).Count -ne 1){return 0}
   return [long]$h.pid
 }catch{return 0}
}

$files=@(
 @{rel='poc/p2-sub-discovery/agy_v13_browser_evidence.py';old='d811c5f0542bd98aa4d9ea1cf7fb8c91ae259f28';new='9b6b66a57df70dd799f02d00163bb3215bc83b3a'},
 @{rel='poc/p2-sub-discovery/agy_v13_native_producer.py';old='617ecd51927bfed6594606e036c547b8cef92049';new='b42a9dc7ed09ed9f3c2bbd1ee586b3dc3f7ff1e0'}
)
$base=Split-Path $owner -Parent
$state=Join-Path $base 'P2\auto-lean120-state'
$inbox=Join-Path $owner 'inbox'
$browserPending=Join-Path $base 'subtitle-trials\.native-v13\browser.pending'
function Confirm-NoWork{
 if((Test-Path -LiteralPath $browserPending) -or @(Get-ChildItem -LiteralPath $state -Recurse -File -Filter 'active.lock').Count -ne 0 -or @(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json').Count -ne 0){throw 'WORK_OR_UNKNOWN_EFFECT'}
}
function Confirm-Audit{
 $snapPath=Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json'
 $item=Get-Item -LiteralPath $snapPath -Force
 if($item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SNAPSHOT_INVALID'}
 $snap=Get-Content -LiteralPath $snapPath -Raw|ConvertFrom-Json
 $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch
 if($snap.schema -cne 'TTV-HOSTOPS-OWNER-SNAPSHOT-V4' -or $snap.status -cne 'READY_FRESH' -or $age -lt 0 -or $age -gt 30 -or $snap.p2.pending_events -ne 0){throw 'OWNER_NOT_IDLE'}
# Per automatic_lean120_worker.py: unrelated retained inflight markers are
 # not active work. Preserve all markers and let exact-job locks/markers govern.
 # Do not interrupt active jobs (direct pending event / lock / browser checks).
 Confirm-NoWork
}
$verify='import sys,pathlib,hashlib; b=pathlib.Path(sys.argv[1]).read_bytes().replace(b"\r\n",b"\n"); assert hashlib.sha1(b"blob "+str(len(b)).encode()+b"\0"+b).hexdigest()==sys.argv[2]; compile(b,"candidate","exec"); print("VERIFIED")'
function Verify([string]$path,[string]$expected){
 $o=@(& py -3 -I -B -c $verify $path $expected 2>&1)
 if($LASTEXITCODE -ne 0 -or $o.Count -ne 1 -or [string]$o[0] -cne 'VERIFIED'){throw 'BLOB_VERIFY'}
}
$replaced=@();$disabled=$false;$startAttempted=$false;$phase='PREFLIGHT';$code='G1_ENCODING_HOLD_PREFLIGHT'
try {
 if([string](Task).State -cne 'Running'){throw 'TASK_NOT_RUNNING'}
 $oldPid=Ready 0 0
 if($oldPid -le 0){throw 'HEARTBEAT'}
 Confirm-Audit
 $phase='STAGE'
 New-Item -ItemType Directory -Path $stage -ErrorAction Stop|Out-Null
 foreach($f in $files){
   $name=[IO.Path]::GetFileName($f.rel)
   $f.dst=Join-Path $app $f.rel
   $f.candidate=Join-Path $stage $name
   $f.backup=Join-Path $stage ('prior-'+$name)
   Verify $f.dst $f.old
   $f.prior=Hash $f.dst
   Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/'+$source+'/'+$f.rel) -OutFile $f.candidate -TimeoutSec 30
   Verify $f.candidate $f.new
   $f.target=Hash $f.candidate
   [IO.File]::Copy($f.dst,$f.backup,$false)
   if((Hash $f.backup) -cne $f.prior){throw 'BACKUP'}
 }
 $phase='QUIESCENCE'
 Confirm-Audit
 if((Ready 0 0) -ne $oldPid -or [string](Task).State -cne 'Running'){throw 'OWNER_CHANGED'}
 Disable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
 $disabled=$true
 # Recheck after disabling future scheduled starts; do not stop new work.
 Confirm-Audit
 $phase='STOP'
 try{Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop}catch{}
 for($i=0;$i -lt 3 -and @(Workers).Count -gt 0;$i++){Start-Sleep -Milliseconds 300}
 foreach($w in @(Workers)){
   if([string](Task).State -cne 'Disabled'){throw 'STOP_IDENTITY'}
   $live=@(Workers|Where-Object{[int]$_.ProcessId -eq [int]$w.ProcessId})
   if($live.Count -eq 0){continue}
   if($live.Count -ne 1 -or $live[0].CreationDate -ne $w.CreationDate -or $live[0].CommandLine -cne $w.CommandLine){throw 'WORKER_CHANGED'}
   Stop-Process -Id ([int]$w.ProcessId) -Force -ErrorAction Stop
 }
 if(@(Workers).Count -gt 0 -or [string](Task).State -cne 'Disabled'){throw 'STOP_UNVERIFIED'}
 $state=Join-Path (Split-Path $owner -Parent) 'P2\auto-lean120-state'
 $inbox=Join-Path $owner 'inbox'
 Confirm-NoWork
 $phase='REPLACE'
 foreach($f in $files){
   if((Hash $f.dst) -cne $f.prior){throw 'BASE_DRIFT'}
   $tmp=$f.dst+'.hotfix-'+$rq.nonce
   [IO.File]::Copy($f.candidate,$tmp,$false)
   if((Hash $tmp) -cne $f.target){throw 'TEMP_HASH'}
   [IO.File]::Replace($tmp,$f.dst,(Join-Path $stage ('displaced-'+[IO.Path]::GetFileName($f.rel))))
   $replaced+=@($f)
   if((Hash $f.dst) -cne $f.target){throw 'POST_HASH'}
 }
 $phase='IMPORT'
 $import='import sys,pathlib;root=pathlib.Path(sys.argv[1]);sys.path[:0]=[str(root/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")];import agy_v13_browser_evidence as e,agy_v13_native_producer as n;assert e.RECIPE_VERSION=="V13.6-MULTI" and e.VERIFICATION_REVISION=="V13.6-MULTI-2" and e.MAX_DOWNLOAD_BYTES==6291456 and n.closing;print("IMPORTED")'
 $o=@(& py -3 -I -B -c $import $app 2>&1)
 if($LASTEXITCODE -ne 0 -or $o.Count -ne 1 -or [string]$o[0] -cne 'IMPORTED'){throw 'IMPORT'}

 $phase='RECOVER'
 $recover=@'
import datetime,hashlib,json,os,pathlib,re,sys
root=pathlib.Path(sys.argv[1]);stage=pathlib.Path(sys.argv[2])
sys.path[:0]=[str(root/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
from agy_v13_native_producer import recover_comparison_rejected,_job,_retained_proof
from matcher import Media
from owner_session_bridge import _authorized_selection
from cue_pipeline import parse_cues
def load(p,limit=16777216):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:raise ValueError("FILE_INVALID")
    return json.loads(p.read_bytes())
def main():
    inbox=root/"inbox";cache=root.parent/"subtitle-trials";native=cache/".native-v13"
    if (native/"browser.pending").exists() or (native/"browser.pending").is_symlink():return "HELD_BROWSER_PENDING"
    expected=datetime.datetime.fromisoformat("2026-12-11T16:06:39.151+00:00").timestamp()
    eligible=[]
    for blocked in inbox.glob("event-*.blocked"):
        if blocked.is_symlink() or abs(getattr(blocked.stat(),"st_birthtime",blocked.stat().st_ctime)-expected)>=0.01:continue
        e=load(blocked,65536);eid=e.get("event_id");fp=e.get("source_fingerprint")
        if not isinstance(eid,str) or not re.fullmatch(r"[a-f0-9]{32}",eid) or blocked.name!="event-"+eid+".blocked":continue
        name=e.get("selected_video_filename","")
        if not re.search(r"(?i)\bsherlock\b",name) or not re.search(r"(?i)(?:s0?2[ ._-]*e?0?2(?:\D|$)|2x0?2(?:\D|$))",name):continue
        coords=_authorized_selection(e.get("authorized_selection"),fp,e.get("tv_session_id"))
        run=native/fp
        terminal=load(run/"terminal.json",4096)
        if terminal.get("status")!="SOURCE_REJECTED" or terminal.get("reason")!="AGY_EN_ARTIFACT_TIMELINE_INVALID":continue
        ev=load(run/"evidence.json");media=Media(**ev["media"])
        if media.key!=(coords["server_id"],coords["torrent_hash"],coords["file_index"]) or media.filename!=name or _job(cache,media)!=run:continue
        if (run/"verified.json").exists() or (run/"verified.json").is_symlink():continue
        claim=inbox/("claim-"+eid);queued=inbox/("event-"+eid+".json")
        if claim.is_symlink() or not claim.is_file() or claim.read_bytes()!=b"CLAIMED_DO_NOT_AUTO_REPLAY\n":continue
        if queued.exists() or any(load(q,65536).get("source_fingerprint")==fp for q in inbox.glob("event-*.json")):continue
        eligible.append((run,media,blocked,claim,queued))
    if len(eligible)!=1:return "HELD_EVENT_UNBOUND"
    run,media,blocked,claim,queued=eligible[0]
    obs={};proof,asset=_retained_proof(run,media,observation=obs)
    if (asset.language!="en" or asset.cues!=1133 or obs.get("source_encoding")!="cp1252"
            or len(parse_cues(asset.contents,"srt"))!=1133):return "HELD_SOURCE_RECHECK"
    if len(proof.download_bytes)!=35186:return "HELD_ARTIFACT_CHANGED"
    terminal_before=(run/"terminal.json").read_bytes()
    asset=recover_comparison_rejected(run,media)
    if (run/"terminal.json").read_bytes()!=terminal_before or (run/"download.bin").read_bytes()!=proof.download_bytes:return "HELD_ARTIFACT_CHANGED"
    (stage/"blocked-event.backup").write_bytes(blocked.read_bytes())
    archive=stage/"blocked-claim.backup"
    os.replace(claim,archive)
    try:os.replace(blocked,queued)
    except OSError:
        os.replace(archive,claim)
        raise
    return "SOURCE_RECOVERED_1133_QUEUED_ONCE"
try:print(main())
except Exception:print("HELD_RECOVERY_EXCEPTION")
'@
 $o=@(& py -3 -I -B -c $recover $owner $stage 2>&1)
 $outcome='HELD_RECOVERY_EXCEPTION'
 if($LASTEXITCODE -eq 0 -and $o.Count -eq 1 -and [string]$o[0] -cmatch '^(SOURCE_RECOVERED_1133_QUEUED_ONCE|HELD_[A-Z_]+)$'){$outcome=[string]$o[0]}

 $phase='START';$since=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-1
 Enable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
 $disabled=$false;$startAttempted=$true
 Start-ScheduledTask -TaskName $taskName -TaskPath '\'
 $newPid=0
 for($i=0;$i -lt 30;$i++){Start-Sleep -Seconds 1;if([string](Task).State -ceq 'Running'){$newPid=Ready $oldPid $since;if($newPid -gt 0){break}}}
 if($newPid -le 0){throw 'FRESH_OWNER'}
 foreach($f in $files){if((Hash $f.dst) -cne $f.target){throw 'POST_HASH'}}

 $code='G1_ENCODING_PASS_TWO_MODULES_FRESH_OWNER_'+$outcome
}catch{
 $code='G1_ENCODING_HOLD_'+$phase
 if($_.Exception.Message -cin @('OWNER_NOT_IDLE','TV_ACTIVE','WORK_OR_UNKNOWN_EFFECT','SNAPSHOT_INVALID','BLOB_VERIFY')){$code+='_'+$_.Exception.Message}
 if(-not $startAttempted -and $disabled){
   try{
     if(@(Workers).Count -gt 0){
       if($replaced.Count -ne 0){throw 'ROLLBACK_UNSAFE'}
       Enable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
     }else{
       foreach($f in $replaced){
         if((Hash $f.backup) -cne $f.prior){throw 'ROLLBACK_HASH'}
         $tmp=$f.dst+'.rollback-'+$rq.nonce
         [IO.File]::Copy($f.backup,$tmp,$false)
         [IO.File]::Replace($tmp,$f.dst,(Join-Path $stage ('failed-'+[IO.Path]::GetFileName($f.rel))))
         if((Hash $f.dst) -cne $f.prior){throw 'ROLLBACK_HASH'}
       }
       Enable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
       Start-ScheduledTask -TaskName $taskName -TaskPath '\'
     }
     $code+='_OWNER_REENABLED'
   }catch{$code='G1_ENCODING_ROLLBACK_HOLD'}
 }
}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
