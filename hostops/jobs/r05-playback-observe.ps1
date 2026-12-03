# Observe exact R05 playback attempt after launch ACK. No replay, ADD, provider or TV mutation.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'R05_OBSERVE_WRONG_RUNNER'}
$rid=([UInt64]7361680657).ToString('x32')
$pkg='com.spacesarmat.omp.test'
$receipt=Join-Path $env:ProgramData ('TorrentTVVietsub\LaptopHostOps\Receipts\g2-'+$rid+'.library.json')
$playId=$rid
$marker=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\G23\g23-'+$playId+'-launch-attempt.json')
$r=Get-Content -LiteralPath $receipt -Raw|ConvertFrom-Json
$raw=Get-Content -LiteralPath $marker -Raw
$m=$raw|ConvertFrom-Json -DateKind String
if($r.schema -cne 'TTV-G2-LIBRARY-RECEIPT-V1' -or $r.status -cne 'LIBRARY_READY' -or $r.request_id -cne $rid -or $m.attempt -cne $playId -or $m.library_request_id -cne $rid -or $m.hash -cne $r.torrent_hash -or $m.file -ne $r.file_id){throw 'R05_OBSERVE_RECEIPT_MISMATCH'}
Write-Output 'R05_OBSERVE_ORIGINAL_ATTEMPT_BOUND=YES'
$parsed=[DateTimeOffset]::ParseExact([string]$m.utc,'o',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None)
$start=$parsed.ToUnixTimeSeconds()
$runStart=[DateTimeOffset]::Parse('2026-12-03T00:56:31Z',[Globalization.CultureInfo]::InvariantCulture).ToUnixTimeSeconds()
$runAck=[DateTimeOffset]::Parse('2026-12-03T00:56:43Z',[Globalization.CultureInfo]::InvariantCulture).ToUnixTimeSeconds()
Write-Output ('R05_OBSERVE_MARKER_WITHIN_ORIGINAL_RUN='+($start -ge $runStart -and $start -le $runAck))
if($start -lt $runStart -or $start -gt $runAck){throw 'R05_OBSERVE_ORIGINAL_TIME_UNRESOLVED'}
Write-Output ('R05_OBSERVE_ATTEMPT_UTC='+[DateTimeOffset]::FromUnixTimeSeconds($start).ToString('o'))
Write-Output 'R05_OBSERVE_SCOPE=EXACT_POST_U5_ATTEMPT_TIME'
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$d=@(& $adb devices 2>$null)
$a=@($d|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $a.Count -ne 1 -or @($d|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'R05_OBSERVE_ADB_UNAVAILABLE'}
$s=($a[0] -split '\s+')[0]
if(((& $adb -s $s shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'R05_OBSERVE_MODEL_MISMATCH'}
$act=((& $adb -s $s shell dumpsys activity activities 2>$null)|Out-String)
$fg=@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count -gt 0
Write-Output ('R05_OBSERVE_PLAYER_FOREGROUND='+$fg)
$window=((& $adb -s $s shell dumpsys window windows 2>$null)|Out-String)
$focus=($window -split '\r?\n' | Where-Object {$_ -match 'mCurrentFocus='}) -join ' '
$resumed=($act -split '\r?\n' | Where-Object {$_ -match 'mResumedActivity|topResumedActivity'}) -join ' '
$screen='UNKNOWN'
if($focus -match 'com\.spacesarmat\.omp\.test/.*(?:PlayerActivity|NativePlayer)' -or $fg){$screen='OMP_PLAYER'}
elseif($focus -match 'com\.spacesarmat\.omp\.test/.*MainActivity' -or $resumed -match 'com\.spacesarmat\.omp\.test/.*MainActivity'){$screen='OMP_MAIN'}
elseif($focus -match 'com\.spacesarmat\.omp\.test/' -or $resumed -match 'com\.spacesarmat\.omp\.test/'){$screen='OMP_OTHER'}
elseif($focus -match 'mCurrentFocus=.*\S+/\S+'){$screen='OTHER_APP'}
Write-Output ('R05_OBSERVE_SCREEN='+$screen)
& $adb -s $s shell run-as $pkg ls files/p4-owner-bootstrap-v1.txt 2>$null|Out-Null
Write-Output ('R05_OBSERVE_P4_BOOTSTRAP_PRESENT='+($LASTEXITCODE -eq 0))
& $adb -s $s shell run-as $pkg ls shared_prefs/p4-tv-paired-pc-v2-tls.xml 2>$null|Out-Null
Write-Output ('R05_OBSERVE_P4_PAIR_PREFS_PRESENT='+($LASTEXITCODE -eq 0))

# Only presence of exact request key, never print private preference values.
$xml=((& $adb -s $s shell run-as $pkg cat shared_prefs/ttv-flow3-vietsub-v1.xml 2>$null)|Out-String)
if($LASTEXITCODE -eq 0){
 $key=[regex]::Escape('name="'+$playId+'"')
 Write-Output ('R05_OBSERVE_TEST_INTENT_CONSUMED='+[bool]($xml -match $key))
}else{Write-Output 'R05_OBSERVE_INTENT_PREF_UNAVAILABLE'}
# Compare clocks now; a current match alone cannot establish historical clock stability.
$tvEpoch=((& $adb -s $s shell date +%s 2>$null)|Out-String).Trim()
$now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
if($LASTEXITCODE -eq 0 -and $tvEpoch -match '^\d{10}$'){
 Write-Output ('R05_OBSERVE_CURRENT_TV_CLOCK_DELTA_SECONDS='+([long]$tvEpoch-$now))
}else{Write-Output 'R05_OBSERVE_TV_CLOCK_UNVERIFIED'}
# Read retained logcat with explicit buffers and filter; never expose raw lines.
$logs=@()
$logcatStatus='UNAVAILABLE'
$logcatProcess=[System.Diagnostics.Process]::new()
try{
 $logcatProcess.StartInfo.FileName=$adb
 $logcatProcess.StartInfo.UseShellExecute=$false
 $logcatProcess.StartInfo.CreateNoWindow=$true
 $logcatProcess.StartInfo.RedirectStandardOutput=$true
 $logcatProcess.StartInfo.RedirectStandardError=$true
 foreach($arg in @('-s',$s,'logcat','-b','main','-d','-t','10000','-v','epoch','TorrentTV-Vietsub:I','*:S')){
  $logcatProcess.StartInfo.ArgumentList.Add($arg)
 }
 $clock=[System.Diagnostics.Stopwatch]::StartNew()
 if($logcatProcess.Start()){
  $stdoutTask=$logcatProcess.StandardOutput.ReadToEndAsync()
  $stderrTask=$logcatProcess.StandardError.ReadToEndAsync()
  if($logcatProcess.WaitForExit([int][Math]::Max(0,15000-$clock.ElapsedMilliseconds))){
   $remaining=[int][Math]::Max(0,15000-$clock.ElapsedMilliseconds)
   if([System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($stdoutTask,$stderrTask),$remaining)){
    if($logcatProcess.ExitCode -eq 0){
     $logs=@($stdoutTask.GetAwaiter().GetResult() -split '\r?\n')
     $logcatStatus='OK'
    }
   }else{$logcatStatus='TIMEOUT'}
  }else{
   $logcatStatus='TIMEOUT'
   # Kill only this specific adb client process; never adb server or other jobs.
   try{if(!$logcatProcess.HasExited){$logcatProcess.Kill();[void]$logcatProcess.WaitForExit(1000)}}catch{}
  }
 }
}catch{
 if($logcatStatus -ne 'TIMEOUT'){$logcatStatus='UNAVAILABLE'}
}finally{
 $logcatProcess.Dispose()
}
Write-Output ('R05_OBSERVE_LOGCAT_STATUS='+$logcatStatus)
if($logcatStatus -eq 'OK'){
 $known=@($logs|Where-Object{$_ -match '\bP4_TV_(ACTIVATE_NOT_READY|SESSION_ACCEPTED|OFFER_RECEIVED_UNVERIFIED|OVERLAY_INSTALLED|SAVED_OVERLAY_RESTORED)\b'})
 $parsed=@($known|Where-Object{$_ -match '^\s*(\d{10})(?:\.\d+)?\s'})
 $recent=@($parsed|Where-Object{$_ -match '^\s*(\d{10})(?:\.\d+)?\s' -and [long]$Matches[1] -ge ($start-3)})
 Write-Output ('R05_OBSERVE_RETAINED_KNOWN_MARKERS='+$known.Count)
 Write-Output ('R05_OBSERVE_EPOCH_PARSED_MARKERS='+$parsed.Count)
 foreach($tag in @('P4_TV_ACTIVATE_NOT_READY','P4_TV_SESSION_ACCEPTED','P4_TV_OFFER_RECEIVED_UNVERIFIED','P4_TV_OVERLAY_INSTALLED','P4_TV_SAVED_OVERLAY_RESTORED')){
  $all=@($known|Where-Object{$_ -match ('\b'+$tag+'\b')})
  $epochs=@($recent|Where-Object{$_ -match ('\b'+$tag+'\b')}|ForEach-Object{if($_ -match '^\s*(\d{10})(?:\.\d+)?\s'){[long]$Matches[1]}})
  Write-Output ('R05_OBSERVE_'+$tag+'_RETAINED_COUNT='+$all.Count)
  Write-Output ('R05_OBSERVE_'+$tag+'_POST_ATTEMPT_COUNT='+$epochs.Count)
  if($epochs.Count){Write-Output ('R05_OBSERVE_'+$tag+'_FIRST_AFTER_ATTEMPT_SECONDS='+($epochs[0]-$start))}
 }
}elseif($logcatStatus -eq 'TIMEOUT'){Write-Output 'R05_OBSERVE_LOGCAT_TIMEOUT'}else{Write-Output 'R05_OBSERVE_LOGCAT_UNAVAILABLE'}
try{
 $v=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/viewed' -Method POST -ContentType 'application/json' -Body '{"action":"list"}' -TimeoutSec 5 -NoProxy -MaximumRedirection 0
 $x=@($v|Where-Object{$_ -and $_.PSObject.Properties['hash'] -and [string]$_.hash -ieq [string]$r.torrent_hash -and $_.PSObject.Properties['file_index'] -and [int]$_.file_index -eq [int]$r.file_id -and $_.PSObject.Properties['timecode']})
 if($x.Count -eq 1 -and [string]$x[0].timecode -match '^\d+$'){Write-Output ('R05_OBSERVE_EXACT_FILE_HISTORY_POSITION='+[long]$x[0].timecode)}else{Write-Output 'R05_OBSERVE_HISTORY_UNVERIFIED'}
}catch{Write-Output 'R05_OBSERVE_HISTORY_UNAVAILABLE'}
Write-Output 'R05_OBSERVE_CUE_RENDER_NOT_PROVEN'
Write-Output 'R05_OBSERVE_CURRENT_MEDIA_BINDING_NOT_PROVEN_BY_HISTORY'
