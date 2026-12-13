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
function Hold([string]$code) { throw ('PR315_INSTALL_HOLD_' + $code) }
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

$source='16adc63971c84468292dcf0045c1c016813cdd75'
$app=Join-Path $owner 'app'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'NONCE_INVALID'}
$stage=Join-Path $owner ('staged-releases\pr315-'+$q.nonce)
$files=@(
 @{rel='poc/p2-aisub/cached_en_direct_handoff.py';old='15379fceb6697a242aa1bc071fb729120664a38d';new='6d35d6d45c9c75f0c33ff5c72cc41db80d9fafda'},
 @{rel='poc/p2-aisub/paired_activation.py';old='43dc6c8d448bc3ec74e54d83c7fa5e0cbde834c1';new='3beb53045357a9a1acb45599d458ad5558addb5b'},
 @{rel='poc/p2-aisub/voiceover_audio_lane.py';old='016847fc51c645e3c93ec35d1d8e644c07acd3da';new='0ce224dfb41e17c11240e2fca30db0ed7e01d466'},
 @{rel='poc/p2-sub-discovery/agy_v13_browser_evidence.py';old='febe7af25085b102f30a43f140e0d56a3c1b87fe';new='38e66b0401e4656d728ba64854b37eb3b6f692d6'},
 @{rel='poc/p2-sub-discovery/agy_v13_native_producer.py';old='b42a9dc7ed09ed9f3c2bbd1ee586b3dc3f7ff1e0';new='49c646dc4801ae80a354eb952da277e984029bce'},
 @{rel='poc/p2-sub-discovery/automatic_vietsub_flow.py';old='53f99634b295c16ae08e24c7d996ac7efa860231';new='e7bc2a186a0a6bc764a0b0d5c23fbbdd809da68d'},
 @{rel='poc/p2-sub-discovery/brain_english_inbox.py';old='f80bf0c0ce8ad32cb6daba3ecbf272f7fef99ef9';new='7c0318f06d7d58ad962e8eb3d1e7f87ce6c38472'},
 @{rel='poc/p2-sub-discovery/dual_subtitle_catalog.py';old='6db3ce4de3d56c5808540b77dfbc07ed300d30c0';new='d06725eee1d1e8737372c47bdca429dee3e71cbf'},
 @{rel='poc/p2-sub-discovery/opensubtitles.py';old='bc21e5dc8e9802e73cf6208e81871065ba9effc8';new='b5f574a947b135f2b368cea6b268e663baafc23c'},
 @{rel='poc/p2-sub-discovery/owner_embedded_smart_seek.py';old='3e229e24aad705d373a4fa0eb785c446024d7fe0';new='7566e6d622d6179c5268e3f2c7c1467889982183'},
 @{rel='poc/p2-sub-discovery/owner_r2_progressive_registry.py';old='62995bb731212375a82700515e31e4f2ac42d299';new='98d7a39e3877644ca058a30f4f55f5221d01d1de'},
 @{rel='poc/p2-sub-discovery/owner_selected_file_resolver.py';old='f48761f94ea95463b188cabca0e00961b4063bb0';new='2f49e18c729f01c82b49eff579c9da9df83ff714'},
 @{rel='poc/p2-sub-discovery/owner_session_bridge.py';old='fc779cbc22ba50ebe9dfd0a0a28853ccc65e3761';new='2e24868c4fa3b6a77817d0e162d3fa6ebf9381fd'},
 @{rel='poc/p2-sub-discovery/owner_vietsub_pipeline.py';old='79479a44da2168d21ce67bdcb5248a50aae0076a';new='33114fe313a10b03234538a1602b1ff651181b60'},
 @{rel='poc/p2-sub-discovery/p3_owner_current_redmi.py';old='ef13bbebbe2b54ca5e8adca2ca29430e0fcf0199';new='3b5508489a991349c57c2b4b9413c91a2d910095'},
 @{rel='poc/p2-sub-discovery/p3_owner_state_wiring_r2.py';old='dc11f762ade82300d24cc04b202a27b8d564d7c7';new='4cac500037830f7e6c3a13619e80a54a71a40609'},
 @{rel='poc/p2-sub-discovery/p3_p4_ready_registry.py';old='18b67c24c4aafae6570d8fd970d017d825a554ac';new='5781a0e9ece48ae4bd99276717a664be5a2c8386'},
 @{rel='poc/p2-sub-discovery/p3_redmi_current_state.py';old='751bc20dd5deb82f218f4a496f607ef42907356d';new='7fc4d2c0918e8a3c1391e12237259c47f91a83ca'},
 @{rel='poc/p2-sub-discovery/p3_signed_playback_signal.py';old='59b14e60b184f92985b41c07c5db4ca48bc39d29';new='54a8899bede9ea72016b54c02b019cf3688a7b81'},
 @{rel='poc/p2-sub-discovery/p3_signed_signal_to_owner.py';old='f0be8c0422d5e72c95dbf02b252d97ff67eedee9';new='b072a181e2a7548f8993c06d142ddb6f15903abe'}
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
     $tmp=$f.dst+'.pr315-'+$q.nonce
     [IO.File]::Copy($f.candidate,$tmp,$false)
     [IO.File]::Replace($tmp,$f.dst,($f.candidate+'.displaced'))
     $changed+=@($f)
   }
   if((Blob $f.dst) -cne $f.new){throw 'POST_HASH'}
   $installed++
 }
 $phase='IMPORT'
 $import='import sys,pathlib,importlib;root=pathlib.Path(sys.argv[1]);sys.path[:0]=[str(root/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")];[importlib.import_module(m) for m in ("cached_en_direct_handoff","paired_activation","voiceover_audio_lane","agy_v13_browser_evidence","agy_v13_native_producer","automatic_vietsub_flow","brain_english_inbox","dual_subtitle_catalog","opensubtitles","owner_embedded_smart_seek","owner_r2_progressive_registry","owner_selected_file_resolver","owner_session_bridge","owner_vietsub_pipeline","p3_owner_current_redmi","p3_owner_state_wiring_r2","p3_p4_ready_registry","p3_redmi_current_state","p3_signed_playback_signal","p3_signed_signal_to_owner")];from owner_session_bridge import reset_idle_history;from owner_selected_file_resolver import history_scope;from p3_signed_playback_signal import VALID_KINDS;assert "VIEWER_RESET_REQUESTED" in VALID_KINDS;print("IMPORTED")'
 $o=@(& py -3 -I -B -c $import $app 2>$null)
 if($LASTEXITCODE -ne 0 -or $o.Count -ne 1 -or $o[0] -cne 'IMPORTED'){throw 'IMPORT'}
 $phase='START'
 $startIssued=$true
 StartOwner $oldPid
 $disabled=$false
 foreach($f in $files){if((Blob $f.dst) -cne $f.new){throw 'POST_START_HASH'}}
 $status='PASS_TWENTY_MODULES_FRESH_OWNER'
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
$doc=[ordered]@{schema='TTV-PR315-INSTALL-V1';nonce=$q.nonce;source_commit=$q.source_commit;status=$status;installed=$installed}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\pr315-install-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
