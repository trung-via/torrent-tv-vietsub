# Read only exact timed-out ADB01 request and its task, no replay or ACL changes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'WRONG_RUNNER'}
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.source_commit -cne '37cca35e82902f129087f10159d91e2dded2959f' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'PRIOR_REQUEST_DRIFT'}
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
$i=Get-ScheduledTaskInfo -TaskName $task.TaskName -TaskPath '\'
Write-Output ('RECONCILE_TASK_STATE='+$task.State)
Write-Output ('RECONCILE_TASK_RESULT='+$i.LastTaskResult)
Write-Output ('RECONCILE_LAST_RUN_AFTER_REQUEST='+($i.LastRunTime.ToUniversalTime() -ge [DateTimeOffset]::FromUnixTimeSeconds([long]$req.requested_utc_epoch).UtcDateTime.AddSeconds(-2)))
$active=@(Get-CimInstance Win32_Process|Where-Object{$_.CommandLine -and ([string]$_.CommandLine).IndexOf([string]$req.nonce,[StringComparison]::OrdinalIgnoreCase) -ge 0})
Write-Output ('RECONCILE_NONCE_PROCESS_COUNT='+$active.Count)
$rec=Join-Path $sp 'Receipts\receipt.json'
if(Test-Path -LiteralPath $rec -PathType Leaf){
 $v=Get-Content -LiteralPath $rec -Raw|ConvertFrom-Json
 $match=$v.nonce -ceq $req.nonce -and $v.source_commit -ceq $req.source_commit
 Write-Output ('RECONCILE_RECEIPT_MATCH='+$match)
 if($match -and $v.result -cin @('SUCCESS','FAILED_NO_RETRY')){Write-Output ('RECONCILE_TERMINAL='+$v.result)}
 if(!$match -and $v.nonce -cmatch '^[a-f0-9]{32}$'){
  $h=Join-Path $sp ('History\request-'+$v.nonce+'.json')
  if(Test-Path -LiteralPath $h -PathType Leaf){$prior=Get-Content -LiteralPath $h -Raw|ConvertFrom-Json;Write-Output ('RECONCILE_STALE_RECEIPT_BOUND='+($prior.nonce -ceq $v.nonce -and $prior.source_commit -ceq $v.source_commit))}
 }
}
$st=Join-Path $sp ('Receipts\odyssey-stage-'+$req.nonce+'.json')
if(Test-Path -LiteralPath $st -PathType Leaf){
 $v=Get-Content -LiteralPath $st -Raw|ConvertFrom-Json
 if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $req.nonce -and $v.reason -cmatch '^ADB_RESTORE_[A-Z0-9_]{3,90}$'){Write-Output ('RECONCILE_STAGE='+$v.reason)}
}else{Write-Output 'RECONCILE_STAGE_ABSENT'}
$adb=@(Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-ADB-AutoReconnect' -TaskPath '\' -ErrorAction SilentlyContinue)
Write-Output ('RECONCILE_ADB_TASK_COUNT='+$adb.Count)
if($adb.Count -eq 1){$a=Get-ScheduledTaskInfo -TaskName $adb[0].TaskName -TaskPath '\';Write-Output ('RECONCILE_ADB_TASK_STATE='+$adb[0].State);Write-Output ('RECONCILE_ADB_TASK_RESULT='+$a.LastTaskResult)}
Write-Output 'RECONCILE_READ_ONLY_COMPLETE'
