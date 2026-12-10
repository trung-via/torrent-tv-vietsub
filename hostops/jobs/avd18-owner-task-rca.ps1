# AVD18: read-only discrimination of the timed-out Owner maintenance request.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'AVD18_WRONG_RUNNER'}
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.source_commit -cne '37cca35e82902f129087f10159d91e2dded2959f' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD18_PRIOR_REQUEST_DRIFT_NO_REPLAY'}
$start=[DateTimeOffset]::FromUnixTimeSeconds([long]$req.requested_utc_epoch).LocalDateTime
$name='TorrentTV-Vietsub-Laptop-HostOps'
$t=Get-ScheduledTask -TaskName $name -TaskPath '\'
$owner=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$i=Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
function SidOf([string]$id){if($id -match '^S-\d-'){return $id};return ([Security.Principal.NTAccount]::new($id)).Translate([Security.Principal.SecurityIdentifier]).Value}
Write-Output ('AVD18_TASK_STATE='+$t.State)
Write-Output ('AVD18_TASK_RESULT='+$i.LastTaskResult)
Write-Output ('AVD18_OWNER_TASK_STATE='+$owner.State)
Write-Output ('AVD18_PRINCIPAL_MATCH='+((SidOf $t.Principal.UserId) -ceq (SidOf $owner.Principal.UserId)))
Write-Output ('AVD18_INTERACTIVE_LOGON='+([string]$t.Principal.LogonType -ieq 'Interactive'))
$logged=[string](Get-CimInstance Win32_ComputerSystem).UserName
Write-Output ('AVD18_LOGGED_OWNER_MATCH='+(![string]::IsNullOrWhiteSpace($logged) -and (SidOf $logged) -ceq (SidOf $owner.Principal.UserId)))
$actions=@($t.Actions)
Write-Output ('AVD18_ACTION_COUNT='+$actions.Count)
if($actions.Count -eq 1){
 $a=$actions[0]
 $exe=[Environment]::ExpandEnvironmentVariables([string]$a.Execute).Trim('"')
 Write-Output ('AVD18_ACTION_PWSH='+([IO.Path]::GetFileName($exe) -ieq 'pwsh.exe'))
 if([IO.Path]::IsPathRooted($exe)){Write-Output ('AVD18_ACTION_EXE_EXISTS='+(Test-Path -LiteralPath $exe -PathType Leaf))}else{Write-Output 'AVD18_ACTION_EXE_EXISTS=BARE_NAME_OWNER_PATH_UNVERIFIED'}
 $argsText=[string]$a.Arguments
 $valid=$argsText -cmatch '\A-NoLogo -NoProfile -NonInteractive -File "([^"\r\n]+\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1)"\z'
 Write-Output ('AVD18_ACTION_HELPER_SHAPE='+$valid)
 if($valid){try{$h=Get-Item -LiteralPath $Matches[1] -ErrorAction Stop;Write-Output 'AVD18_HELPER_STAT=VISIBLE'}catch [System.UnauthorizedAccessException]{Write-Output 'AVD18_HELPER_STAT=DENIED'}catch{Write-Output ('AVD18_HELPER_STAT='+$_.Exception.GetType().Name)}}
}
$recPath=Join-Path $sp 'Receipts\receipt.json'
if(Test-Path -LiteralPath $recPath -PathType Leaf){
 $r=Get-Content -LiteralPath $recPath -Raw|ConvertFrom-Json
 $match=$r.nonce -ceq $req.nonce -and $r.source_commit -ceq $req.source_commit
 Write-Output ('AVD18_RECEIPT_MATCH='+$match)
 if($match -and $r.result -cin @('SUCCESS','FAILED_NO_RETRY')){Write-Output ('AVD18_RECEIPT_RESULT='+$r.result)}
}
# Only event IDs and numeric result codes from the exact task, not raw messages, paths, or user names.
$log='Microsoft-Windows-TaskScheduler/Operational'
try{
 $cfg=Get-WinEvent -ListLog $log -ErrorAction Stop
 Write-Output ('AVD18_TASK_EVENT_LOG_ENABLED='+$cfg.IsEnabled)
 if($cfg.IsEnabled){
  $count=0
  try{
   $events=@(Get-WinEvent -FilterHashtable @{LogName=$log;StartTime=$start.AddSeconds(-5);EndTime=$start.AddMinutes(16);Id=100,101,102,103,129,200,201,202,203} -ErrorAction Stop)
   foreach($e in ($events|Sort-Object TimeCreated)){
    $x=[xml]$e.ToXml();$data=@($x.Event.EventData.Data)
    $taskMatch=@($data|Where-Object {$_.Name -eq 'TaskName' -and $_.'#text' -ceq ('\'+$name)}).Count -gt 0
    if(!$taskMatch){continue}
    $count++
    $codes=@($data|Where-Object {$_.Name -match '^(ResultCode|ErrorCode|ReturnCode)$' -and [string]$_.'#text' -match '^(?:-?\d+|0x[0-9a-fA-F]+)$'}|ForEach-Object {[string]$_.'#text'})
    Write-Output ('AVD18_TASK_EVENT='+$e.Id+';UTC='+$e.TimeCreated.ToUniversalTime().ToString('o')+';CODES='+($codes -join ','))
   }
  }catch{Write-Output ('AVD18_EVENT_QUERY='+$_.Exception.GetType().Name)}
  Write-Output ('AVD18_TASK_EVENT_COUNT='+$count)
 }
}catch{Write-Output ('AVD18_TASK_EVENT_LOG='+$_.Exception.GetType().Name)}
Write-Output 'AVD18_RCA_READ_ONLY_COMPLETE'
