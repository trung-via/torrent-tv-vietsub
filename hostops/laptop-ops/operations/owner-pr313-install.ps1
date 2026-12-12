Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$taskName = 'TorrentTV-Vietsub-OwnerAgent'
$base = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$owner = Join-Path $base 'OwnerBridge'
$cache = Join-Path $base 'subtitle-trials'
$p2 = Join-Path $base 'P2\auto-lean120-state'
$inbox = Join-Path $owner 'inbox'
$healthFile = Join-Path $owner 'agent-health.json'
$archives = Join-Path $base 'CacheArchives'
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
function Hold([string]$code) { throw ('OWNER_CACHE_PURGE_HOLD_' + $code) }
function AssertDir([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { Hold 'ROOT_MISSING' }
    if ((Get-Item -LiteralPath $path -Force).Attributes -band
        [IO.FileAttributes]::ReparsePoint) { Hold 'ROOT_REPARSE' }
}
function OwnerTask {
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    $taskSid = [string]$task.Principal.UserId
    if ($taskSid -cnotmatch '^S-\d+(?:-\d+){2,}$') {
        $taskSid = ([Security.Principal.NTAccount]::new($taskSid).Translate(
            [Security.Principal.SecurityIdentifier])).Value
    }
    if ($taskSid -cne $sid -or [string]$task.Principal.LogonType -ine 'Interactive' -or
        @($task.Actions).Count -ne 1 -or
        [string]$task.Actions[0].Arguments -notmatch '(?i)start-owner-session-agent\.ps1') {
        Hold 'OWNER_TASK_IDENTITY_DRIFT'
    }
    return $task
}
function OwnerWorkers {
    @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('py.exe','python.exe','pythonw.exe') -and
        [string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'
    })
}
function AssertIdle {
    # Preserve any in-flight markers in the archive rather than replay old events.
    # Do not stop or clear a still-running dedicated provider invocation.
    $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $line = [string]$_.CommandLine
        $line -and (
          ($line -match '(?i)TTV_AGY_PROMPT|TTV_AGY_CLI|TTV_SESSION_SETTINGS') -or
          ($line -match '(?i)--output-format\s+stream-json' -and
           $line -match '(?i)TorrentTVVietsub|\.native-v13|auto-lean120-state')
        )
    })
    if ($active.Count -ne 0) { Hold 'DEDICATED_PROVIDER_STILL_ACTIVE' }
}
function StopVerifiedWorkers {
    for ($i=0; $i -lt 5; $i++) {
        if (@(OwnerWorkers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    $workers = @(OwnerWorkers)
    if ($workers.Count -gt 4) { Hold 'UNEXPECTED_WORKERS' }
    $app = Join-Path $owner 'app\poc\p2-sub-discovery'
    $allowed = @((Join-Path $app 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $app 'owner_session_bridge.py'))
    foreach ($worker in $workers) {
        AssertIdle
        if ([string](OwnerTask).State -cne 'Disabled') { Hold 'OWNER_TASK_REENABLED' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $pathHits = @($allowed | Where-Object {
            [string]$live.CommandLine -and
            $live.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        if ($pathHits.Count -ne 1 -or $live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate) { Hold 'WORKER_IDENTITY_CHANGED' }
        try {
            $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid -ErrorAction Stop
        } catch {
            if ($null -eq (Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$live.ProcessId))) { continue }
            throw
        }
        if ($who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            if ($null -eq (Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$live.ProcessId))) { continue }
            Hold 'WORKER_IDENTITY_UNVERIFIED'
        }
        try { Stop-Process -Id ([int]$live.ProcessId) -Force -ErrorAction Stop }
        catch {
            if ($null -ne (Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$live.ProcessId))) { throw }
        }
    }
    for($i=0;$i -lt 10;$i++){
        if(@(OwnerWorkers).Count -eq 0){return}
        Start-Sleep -Seconds 1
    }
    Hold 'WORKERS_STILL_RUNNING'
}
function StartOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i=0; $i -lt 45; $i++) {
        Start-Sleep -Seconds 1
        if ([string](OwnerTask).State -cne 'Running') { continue }
        try {
            $h = Get-Content -LiteralPath $healthFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($h.state -cne 'READY' -or [long]$h.pid -le 0 -or
                [long]$h.pid -eq $oldPid -or [long]$h.observed_utc_epoch -lt $since - 2) {
                continue
            }
            $worker = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [long]$h.pid)
            if ($null -eq $worker -or [string]$worker.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
            if ($who.ReturnValue -eq 0 -and $who.Sid -ceq $sid) { return }
        } catch { continue }
    }
    Hold 'FRESH_OWNER_NOT_VERIFIED'
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if ($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive -or
    [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0 -or
    $sid -in @('S-1-5-18','S-1-5-19','S-1-5-20')) { Hold 'INTERACTIVE_OWNER_REQUIRED' }
foreach ($dir in @($base,$owner,$cache,$p2,$inbox)) { AssertDir $dir }
$state = [string](OwnerTask).State
if ($state -cnotin @('Running','Ready')) { Hold 'OWNER_TASK_NOT_RUNNABLE' }
AssertIdle
if (Test-Path -LiteralPath $archives) { AssertDir $archives }
else { [IO.Directory]::CreateDirectory($archives) | Out-Null }
$oldPid = 0L
if (Test-Path -LiteralPath $healthFile -PathType Leaf) {
    try { $oldPid = [long](Get-Content -LiteralPath $healthFile -Raw -Encoding UTF8 | ConvertFrom-Json).pid }
    catch { Hold 'PREVIOUS_HEALTH_INVALID' }
}

$source='5c8b21dd78dca3951dcf789936c9e9365e1a58e1'
$app=Join-Path $owner 'app'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'NONCE_INVALID'}
$stage=Join-Path $owner ('staged-releases\pr313-'+$q.nonce)
$files=@(
 @{rel='poc/p2-sub-discovery/agy_v13_browser_evidence.py';old='9b6b66a57df70dd799f02d00163bb3215bc83b3a';new='febe7af25085b102f30a43f140e0d56a3c1b87fe'},
 @{rel='poc/p2-sub-discovery/owner_embedded_smart_seek.py';old='bee51dfccfb87bd060c86e340ac45dce8100be29';new='3e229e24aad705d373a4fa0eb785c446024d7fe0'},
 @{rel='poc/p2-sub-discovery/owner_torrserver_embedded_en.py';old='77ae7f2b5242371469ce6e08b6745da8fe65b1db';new='a1bc54eef96952a66d409cc5fe208990513eea3d'},
 @{rel='poc/p2-sub-discovery/owner_torrserver_subs.py';old='87ea25faa29854e2298d4e126aabe788a83a5441';new='0a976349fc94fbb1be52b21a44af667376031ac7'}
)
$verify='import sys,pathlib,hashlib; b=pathlib.Path(sys.argv[1]).read_bytes().replace(b"\r\n",b"\n"); h=hashlib.sha1(b"blob "+str(len(b)).encode()+b"\0"+b).hexdigest(); compile(b,"candidate","exec"); print(h)'
function Blob([string]$path){
 if((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'FILE_REPARSE'}
 $o=@(& py -3 -I -B -c $verify $path 2>$null)
 if($LASTEXITCODE -ne 0 -or $o.Count -ne 1 -or $o[0] -cnotmatch '^[a-f0-9]{40}$'){throw 'BLOB_INVALID'}
 return [string]$o[0]
}

# Claims from a previous verified Owner process are retained unknown-effect
# records, not live tasks of the new process. Never remove or replay them.
$oldClaims=@{}
function ClaimFingerprint($item){
 if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'CLAIM_INVALID'}
 return ([string]$item.CreationTimeUtc.Ticks+':'+[string]$item.LastWriteTimeUtc.Ticks+':'+(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash)
}
function PendingClaims {
 foreach($ev in @(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json')){
   $path=Join-Path $inbox ('claim-'+$ev.BaseName.Substring(6))
   if(Test-Path -LiteralPath $path){Get-Item -LiteralPath $path -Force}
 }
}
function AssertClaimSet {
 foreach($item in @(PendingClaims)){
   if(-not $oldClaims.ContainsKey($item.Name) -or (ClaimFingerprint $item) -cne $oldClaims[$item.Name]){throw 'CURRENT_OR_CHANGED_EVENT_CLAIM'}
 }
}
function NoActiveWork {
 AssertIdle
 $snap=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') -Raw|ConvertFrom-Json
 $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch
 if($snap.schema -cne 'TTV-HOSTOPS-OWNER-SNAPSHOT-V4' -or $snap.status -cne 'READY_FRESH' -or $age -lt 0 -or $age -gt 30 -or $snap.p2.inflight_count -ne 0 -or $snap.p2.pending_events -ne $snap.p2.deferred_events){throw 'ACTIVE_WORK'}
 AssertClaimSet
 if(@(Get-ChildItem -LiteralPath $p2 -File -Recurse -Filter 'active.lock').Count -ne 0){throw 'ACTIVE_TRANSLATION_LOCK'}
}
$phase='STAGE';$status='NOT_RUN';$disabled=$false;$startIssued=$false;$changed=@();$installed=0
try{
 [IO.Directory]::CreateDirectory($stage)|Out-Null
 foreach($f in $files){
   $f.dst=Join-Path $app $f.rel
   $f.actual=Blob $f.dst
   if($f.actual -cne $f.old -and $f.actual -cne $f.new){throw 'BASE_DRIFT'}
   $f.candidate=Join-Path $stage ([IO.Path]::GetFileName($f.rel))
   $f.backup=$f.candidate+'.prior'
   Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/'+$source+'/'+$f.rel) -OutFile $f.candidate -TimeoutSec 30
   if((Blob $f.candidate) -cne $f.new){throw 'CANDIDATE_HASH'}
   [IO.File]::Copy($f.dst,$f.backup,$false)
   if((Blob $f.backup) -cne $f.actual){throw 'BACKUP_HASH'}
 }
 $phase='QUIESCENCE'
 $live=Get-CimInstance Win32_Process -Filter ('ProcessId='+$oldPid)
 if($null -eq $live -or [string]$live.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){throw 'OWNER_PID_UNVERIFIED'}
 $who=Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
 if($who.ReturnValue -ne 0 -or $who.Sid -cne $sid){throw 'OWNER_PID_UNVERIFIED'}
 $born=([DateTime]$live.CreationDate).ToUniversalTime()
 foreach($item in @(PendingClaims)){
   if($item.LastWriteTimeUtc -ge $born.AddSeconds(-2) -or $item.CreationTimeUtc -ge $born.AddSeconds(-2)){throw 'CURRENT_EVENT_CLAIM'}
   $oldClaims[$item.Name]=ClaimFingerprint $item
 }
 NoActiveWork
 Disable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
 $disabled=$true
 NoActiveWork
 Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue
 StopVerifiedWorkers
 AssertIdle
 AssertClaimSet
 if(@(Get-ChildItem -LiteralPath $p2 -File -Recurse -Filter 'active.lock').Count -ne 0){throw 'ACTIVE_TRANSLATION_LOCK'}
 $phase='REPLACE'
 foreach($f in $files){
   if((Blob $f.dst) -cne $f.actual){throw 'BASE_DRIFT'}
   if($f.actual -cne $f.new){
     $tmp=$f.dst+'.pr313-'+$q.nonce
     [IO.File]::Copy($f.candidate,$tmp,$false)
     [IO.File]::Replace($tmp,$f.dst,($f.candidate+'.displaced'))
     $changed+=@($f)
   }
   if((Blob $f.dst) -cne $f.new){throw 'POST_HASH'}
   $installed++
 }
 $phase='IMPORT'
 $import='import sys,pathlib,json;root=pathlib.Path(sys.argv[1]);sys.path[:0]=[str(root/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")];import agy_v13_browser_evidence as e,owner_embedded_smart_seek,owner_torrserver_subs;from owner_torrserver_embedded_en import _english_text_track;assert "Never build a search URL" in e.RECIPE;assert _english_text_track(json.dumps({"streams":[{"index":7,"codec_type":"subtitle","codec_name":"subrip","tags":{"language":"eng","title":"English_SDH"},"disposition":{"default":1}},{"index":8,"codec_type":"subtitle","codec_name":"subrip","tags":{"language":"eng","title":"English"}}]}).encode())==8;print("IMPORTED")'
 $o=@(& py -3 -I -B -c $import $app 2>$null)
 if($LASTEXITCODE -ne 0 -or $o.Count -ne 1 -or $o[0] -cne 'IMPORTED'){throw 'IMPORT'}
 $phase='START'
 $startIssued=$true
 StartOwner $oldPid
 $disabled=$false
 foreach($f in $files){if((Blob $f.dst) -cne $f.new){throw 'POST_START_HASH'}}
 $status='PASS_FOUR_MODULES_FRESH_OWNER'
 if($oldClaims.Count -gt 0){$status+='_PRIOR_CLAIMS_PRESERVED'}
}catch{
 $status='HOLD_'+$phase
 if($_.Exception.Message -cmatch '^[A-Z_]{3,64}$'){$status+='_'+$_.Exception.Message}
 if($disabled -and -not $startIssued){
   try{
     if(@(OwnerWorkers).Count -eq 0){
       foreach($f in $changed){
         $tmp=$f.dst+'.rollback-'+$q.nonce
         [IO.File]::Copy($f.backup,$tmp,$false)
         [IO.File]::Replace($tmp,$f.dst,($f.candidate+'.failed'))
         if((Blob $f.dst) -cne $f.actual){throw 'ROLLBACK_HASH'}
       }
       StartOwner $oldPid
     }else{
       if($changed.Count -ne 0){throw 'ROLLBACK_UNSAFE'}
       Enable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
     }
     $status+='_OWNER_REENABLED'
   }catch{$status='HOLD_ROLLBACK_UNVERIFIED'}
 }
}
$doc=[ordered]@{schema='TTV-PR313-INSTALL-V1';nonce=$q.nonce;source_commit=$q.source_commit;status=$status;installed=$installed}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\pr313-install-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
