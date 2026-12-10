# Reconcile only the timed-out ADB restore; read-only, no adb process start.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'ADB01_WRONG_RUNNER'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$t=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
$i=Get-ScheduledTaskInfo -TaskName $t.TaskName -TaskPath '\'
Write-Output ('ADB01_OWNER_TASK_STATE='+$t.State)
Write-Output ('ADB01_OWNER_TASK_RESULT='+$i.LastTaskResult)
Write-Output ('ADB01_OWNER_TASK_LAST_UTC='+$i.LastRunTime.ToUniversalTime().ToString('o'))
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.source_commit -cne '42e8a38fc8032021313c3a431c2236cbe05b247f' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'ADB01_REQUEST_DRIFT'}
Write-Output ('ADB01_REQUEST_NONCE='+$req.nonce)
Write-Output ('ADB01_REQUEST_TIME='+$req.requested_utc_epoch)
$receipt=Join-Path $spool 'Receipts\receipt.json'
if(Test-Path -LiteralPath $receipt -PathType Leaf){
  $r=Get-Content -LiteralPath $receipt -Raw|ConvertFrom-Json
  $same=$r.nonce -ceq $req.nonce -and $r.source_commit -ceq $req.source_commit
  Write-Output ('ADB01_RECEIPT_MATCH='+$same)
  if($same -and $r.result -cin @('SUCCESS','FAILED_NO_RETRY')){Write-Output ('ADB01_RECEIPT_RESULT='+$r.result)}
}else{Write-Output 'ADB01_RECEIPT_ABSENT'}
$stage=Join-Path $spool ('Receipts\odyssey-stage-'+$req.nonce+'.json')
if(Test-Path -LiteralPath $stage -PathType Leaf){
  $v=Get-Content -LiteralPath $stage -Raw|ConvertFrom-Json
  if($v.nonce -ceq $req.nonce -and $v.reason -cmatch '^ADB_RESTORE_[A-Z0-9_]{3,90}$'){Write-Output ('ADB01_STAGE='+$v.reason)}
}else{Write-Output 'ADB01_STAGE_ABSENT'}
$owner=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
Write-Output ('ADB01_OWNER_AGENT_STATE='+$owner.State)
$adb=@(Get-CimInstance Win32_Process -Filter "Name='adb.exe'")
Write-Output ('ADB01_ADB_PROCESS_COUNT='+$adb.Count)
$owners=@($adb|ForEach-Object{try{(Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid).Sid}catch{'UNVERIFIED'}})
Write-Output ('ADB01_ADB_NETWORK_SERVICE_COUNT='+@($owners|Where-Object{$_ -ceq 'S-1-5-20'}).Count)
Write-Output ('ADB01_ADB_OTHER_CONTEXT_COUNT='+@($owners|Where-Object{$_ -ne 'S-1-5-20'}).Count)
Write-Output ('ADB01_AUTORECONNECT_TASK_COUNT='+@(Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-ADB-AutoReconnect' -ErrorAction SilentlyContinue).Count)
Write-Output 'ADB01_READBACK_ONLY'
