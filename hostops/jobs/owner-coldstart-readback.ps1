# Read-only exact cold-start evidence. No task starts, no Owner profile reads.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'WRONG_RUNNER'}
function SidOf([string]$s){if(-not $s){return ''};if($s -match '^S-1-'){return $s};try{return ([Security.Principal.NTAccount]::new($s).Translate([Security.Principal.SecurityIdentifier])).Value}catch{return ''}}
$boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$console=[string](Get-CimInstance Win32_ComputerSystem).UserName
$consoleSid=SidOf $console
$runnerSid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$owner=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$ownerSid=SidOf ([string]$owner.Principal.UserId)
Write-Output ('BOOT_UTC='+$boot.ToUniversalTime().ToString('o'))
Write-Output ('CONSOLE_MATCH_OWNER='+[bool]($ownerSid -and $consoleSid -ceq $ownerSid))
Write-Output ('RUNNER_NETWORKSERVICE='+[bool]($runnerSid -ceq 'S-1-5-20'))
$svc=New-Object -ComObject 'Schedule.Service';$svc.Connect()
foreach($pair in @(@('OWNER','TorrentTV-Vietsub-OwnerAgent'),@('HOSTOPS','TorrentTV-Vietsub-Laptop-HostOps'),@('START','TorrentTV-Vietsub-Owner-Start'),@('STATUS','TorrentTV-Vietsub-Owner-Status'))){
 $label=$pair[0];$name=$pair[1]
 try{
  $t=Get-ScheduledTask -TaskName $name -TaskPath '\'
  $i=Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
  $p=SidOf ([string]$t.Principal.UserId)
  Write-Output ($label+'_STATE='+[string]$t.State)
  Write-Output ($label+'_PRINCIPAL_MATCH_OWNER='+[bool]($p -and $p -ceq $ownerSid))
  Write-Output ($label+'_PRINCIPAL_MATCH_CONSOLE='+[bool]($p -and $p -ceq $consoleSid))
  Write-Output ($label+'_LAST_RESULT='+('0x{0:X8}' -f ([uint32]([long]$i.LastTaskResult -band 4294967295))))
  Write-Output ($label+'_LAST_RUN_UTC='+$i.LastRunTime.ToUniversalTime().ToString('o'))
  Write-Output ($label+'_MISSED_RUNS='+[int]$i.NumberOfMissedRuns)
  Write-Output ($label+'_LOGON_TYPE='+[string]$t.Principal.LogonType)
  Write-Output ($label+'_RUN_LEVEL='+[string]$t.Principal.RunLevel)
  Write-Output ($label+'_RESTART_COUNT='+[int]$t.Settings.RestartCount)
  $actions=@($t.Actions)
  if($actions.Count -eq 1){
   $act=$actions[0];$exe=[Environment]::ExpandEnvironmentVariables([string]$act.Execute).Trim('"')
   Write-Output ($label+'_PWSH_ACTION='+[bool]([IO.Path]::GetFileName($exe) -in @('pwsh.exe','powershell.exe','pwsh','powershell')))
   $expect=if($label -eq 'OWNER'){'start-owner-session-agent\.ps1'}elseif($label -eq 'HOSTOPS'){'owner-laptop-ops-helper\.ps1'}else{'owner-control\.ps1'}
   Write-Output ($label+'_SCRIPT_NAME_MATCH='+[bool]([string]$act.Arguments -match $expect))
   Write-Output ($label+'_NO_PROFILE='+[bool]([string]$act.Arguments -match '(?i)(?:^|\s)-NoProfile(?:\s|$)'))
   Write-Output ($label+'_EXECUTABLE_VISIBLE='+[bool]$(if([IO.Path]::IsPathRooted($exe)){Test-Path -LiteralPath $exe -PathType Leaf}else{$null -ne (Get-Command $exe -CommandType Application -ErrorAction SilentlyContinue)}))
  }
  try{
   $sd=[Security.AccessControl.RawSecurityDescriptor]::new([string]$svc.GetFolder('\').GetTask($name).GetSecurityDescriptor(4))
   $aces=@($sd.DiscretionaryAcl|Where-Object{$_.SecurityIdentifier.Value -ceq $runnerSid})
   Write-Output ($label+'_RUNNER_ACE_COUNT='+$aces.Count)
   foreach($ace in $aces){Write-Output ($label+'_RUNNER_ACE='+[string]$ace.AceType+'_'+('{0:X8}' -f ([uint32]([long]$ace.AccessMask -band 4294967295))))}
  }catch{Write-Output ($label+'_TASK_ACL=UNREADABLE')}
 }catch{Write-Output ($label+'_READ_ERROR='+$_.Exception.GetType().Name)}
}
$workers=@(Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe' OR Name='py.exe'"|Where-Object{[string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'})
Write-Output ('OWNER_WORKERS='+$workers.Count)
foreach($w in $workers){try{$who=Invoke-CimMethod -InputObject $w -MethodName GetOwnerSid;Write-Output ('OWNER_WORKER_MATCH='+[bool]($who.ReturnValue -eq 0 -and $who.Sid -ceq $ownerSid))}catch{Write-Output 'OWNER_WORKER_MATCH=UNKNOWN'}}
# System/application logs around the exact failed Owner start; never raw messages.
$oi=Get-ScheduledTaskInfo -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$from=$oi.LastRunTime.AddSeconds(-15);$to=$oi.LastRunTime.AddMinutes(3)
foreach($log in @('Microsoft-Windows-TaskScheduler/Operational','PowerShellCore/Operational','Microsoft-Windows-PowerShell/Operational','Application')){
 $label=switch($log){'Microsoft-Windows-TaskScheduler/Operational'{'TASK'}'PowerShellCore/Operational'{'PWSH'}'Microsoft-Windows-PowerShell/Operational'{'WINPS'}default{'APP'}}
 try{
  $m=Get-WinEvent -ListLog $log -ErrorAction Stop
  Write-Output ($label+'_LOG_ENABLED='+$m.IsEnabled)
  if(-not $m.IsEnabled){continue}
  $events=@(Get-WinEvent -FilterHashtable @{LogName=$log;StartTime=$from;EndTime=$to;Level=1,2,3} -ErrorAction SilentlyContinue)
  if($label -eq 'APP'){$events=@($events|Where-Object{$_.ProviderName -in @('Application Error','Windows Error Reporting','.NET Runtime','PowerShell')})}
  if($label -eq 'TASK'){$events=@($events|Where-Object{[string]$_.Message -like '*TorrentTV-Vietsub-OwnerAgent*'})}
  Write-Output ($label+'_EVENT_COUNT='+$events.Count)
  Write-Output ($label+'_EVENT_IDS='+(@($events|ForEach-Object{$_.Id}|Sort-Object -Unique)-join ','))
 }catch{Write-Output ($label+'_LOG_READ='+$_.Exception.GetType().Name)}
}
Write-Output 'COLDSTART_AUDIT=READ_ONLY_NO_REPLAY'
