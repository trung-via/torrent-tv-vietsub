# Inspect existing autostart mechanisms; no configuration writes or process starts.
Set-StrictMode -Off
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
try {
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$policy=Get-Content -LiteralPath (Join-Path $root 'p3-p4-policy.json') -Raw|ConvertFrom-Json
$port=[int]$policy.torrserver_port
if($port -lt 1024 -or $port -gt 65535){throw 'TS_PORT_INVALID'}
$tasks=@(Get-ScheduledTask -ErrorAction Stop)
$o=@($tasks|Where-Object{$_.TaskName -ceq 'TorrentTV-Vietsub-OwnerAgent' -and $_.TaskPath -ceq '\'})
$ts=@($tasks|Where-Object{
    $_.TaskName -match '(?i)torrserver' -or
    @($_.Actions|Where-Object{([string]$_.Execute+' '+[string]$_.Arguments) -match '(?i)torrserver(?:[_.-]|\.exe|\b)'}).Count -gt 0
})
$listener=@(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
$ids=@($listener|Select-Object -ExpandProperty OwningProcess -Unique)
$proc=$null
if($ids.Count -eq 1){$proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$ids[0])}
$services=@(Get-CimInstance Win32_Service|Where-Object{$_.Name -match '(?i)torrserver' -or $_.PathName -match '(?i)torrserver(?:[_.-]|\.exe|\b)' -or ($ids.Count -eq 1 -and $_.ProcessId -eq $ids[0])})
function TaskFacts($t){
    $a=@($t.Actions)
    $active=@($t.Triggers|Where-Object{$_.Enabled})
    $logon=@($active|Where-Object{$_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger'})
    $boot=@($active|Where-Object{$_.CimClass.CimClassName -eq 'MSFT_TaskBootTrigger'})
    return @{
      state=[string]$t.State;logon_type=[string]$t.Principal.LogonType;logon=$logon.Count;boot=$boot.Count;triggers=$active.Count;actions=$a.Count
      hidden=[int]$t.Settings.Hidden;window_hidden=[int]($a.Count -eq 1 -and [string]$a[0].Arguments -match '(?i)(?:^|\s)-WindowStyle\s+Hidden(?:\s|$)')
      restart=[int]$t.Settings.RestartCount;unlimited=[int]([string]$t.Settings.ExecutionTimeLimit -in @('PT0S','PT0H'))
      ignore_new=[int]([string]$t.Settings.MultipleInstances -eq 'IgnoreNew');battery_start=[int](-not $t.Settings.DisallowStartIfOnBatteries);battery_run=[int](-not $t.Settings.StopIfGoingOnBatteries)
      enabled=[int]$t.Settings.Enabled;start_available=[int]$t.Settings.StartWhenAvailable
    }
}
$ownerFacts=@{}
if($o.Count -eq 1){$ownerFacts=TaskFacts $o[0]}
$tsFacts=@{}
if($ts.Count -eq 1){$tsFacts=TaskFacts $ts[0]}
$tsExeMatch=0;$tsArgs=0;$tsWorkdir=0;$tsConfigArg=0;$tsUserMatch=0;$tsServiceAuto=0
if($ts.Count -eq 1 -and $null -ne $proc -and @($ts[0].Actions).Count -eq 1){
    $act=$ts[0].Actions[0]
    $exe=[Environment]::ExpandEnvironmentVariables([string]$act.Execute).Trim('"')
    $tsExeMatch=[int]($exe -ieq [string]$proc.ExecutablePath)
    $tsArgs=[int](-not [string]::IsNullOrWhiteSpace([string]$act.Arguments))
    $tsConfigArg=[int]([string]$act.Arguments -match '(?i)(?:^|\s)(?:--?path|--?dir|--?config|--?db)(?:=|\s|$)')
    $tsWorkdir=[int](-not [string]::IsNullOrWhiteSpace([string]$act.WorkingDirectory))
    try {
       $uid=[string]$ts[0].Principal.UserId
       if($uid -notmatch '^S-\d-'){$uid=([Security.Principal.NTAccount]::new($uid).Translate([Security.Principal.SecurityIdentifier])).Value}
       $who=Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
       $tsUserMatch=[int]($who.ReturnValue -eq 0 -and $who.Sid -ceq $uid)
    }catch{}
}
if($services.Count -eq 1){$tsServiceAuto=[int]($services[0].StartMode -eq 'Auto')}
$runEntries=0;$startupEntries=0
foreach($key in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')){
    if(Test-Path $key){$r=Get-ItemProperty -LiteralPath $key
       $runEntries+=@($r.PSObject.Properties|Where-Object{$_.Name -notmatch '^PS' -and ($_.Name+' '+[string]$_.Value) -match '(?i)torrserver|start-owner-session-agent'}).Count}
}
$w=New-Object -ComObject WScript.Shell
foreach($folder in @([Environment]::GetFolderPath('Startup'),[Environment]::GetFolderPath('CommonStartup'))){
 if($folder -and (Test-Path -LiteralPath $folder)){foreach($file in Get-ChildItem -LiteralPath $folder -File){
   $match=$file.Name -match '(?i)torrserver|torrenttv.*owner'
   if($file.Extension -ieq '.lnk'){$lnk=$w.CreateShortcut($file.FullName);$match=$match -or (($lnk.TargetPath+' '+$lnk.Arguments) -match '(?i)torrserver|start-owner-session-agent')}
   if($match){$startupEntries++}
 }}
}
$health=0
try{$h=Get-Content -LiteralPath (Join-Path $root 'agent-health.json') -Raw|ConvertFrom-Json
 $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$h.observed_utc_epoch
 $hp=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$h.pid)
 $health=[int]($h.state -ceq 'READY' -and $age -ge 0 -and $age -le 30 -and $null -ne $hp -and $hp.CommandLine -match 'owner_p3_p4_entrypoint\.py')
}catch{}
$out=@{schema='TTV-AUTOSTART-AUDIT-V1';nonce=$rq.nonce;owner_count=$o.Count;ts_count=$ts.Count;owner=$ownerFacts;ts=$tsFacts;ts_listeners=$ids.Count;ts_exe=[int]($null -ne $proc -and [string]$proc.Name -match '(?i)^torrserver.*\.exe$');ts_exe_match=$tsExeMatch;ts_args=$tsArgs;ts_workdir=$tsWorkdir;ts_config_arg=$tsConfigArg;ts_user_match=$tsUserMatch;ts_services=$services.Count;ts_service_auto=$tsServiceAuto;run_entries=$runEntries;startup_entries=$startupEntries;owner_ready=$health;ts_port=$port}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$principal=[Security.Principal.WindowsPrincipal]::new($identity)
$out.owner_elevated=[int]$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$out.ts_launcher_present=[int](Test-Path -LiteralPath 'C:\TOOL\TorrServer\start-torrserver-autostart.ps1' -PathType Leaf)
# Observe only the exact registered tasks and current API.
$out.ts_last_result=-1;$out.owner_last_result=-1;$out.ts_last_run=0;$out.owner_last_run=0
$out.ts_scheduler_log=0;$out.ts_events=@();$out.ts_echo=0;$out.ts_lan_echo=0;$out.ts_library=-1;$out.ts_native_pid=0
foreach($kind in @('ts','owner')){
 $t=if($kind -eq 'ts'){$ts}else{$o}
 if(@($t).Count -ne 1){continue}
 try{
  $info=Get-ScheduledTaskInfo -TaskName $t[0].TaskName -TaskPath $t[0].TaskPath -ErrorAction Stop
  $out[$kind+'_last_result']=([long]$info.LastTaskResult -band 4294967295L)
  if($info.LastRunTime.Year -gt 2000){$out[$kind+'_last_run']=[DateTimeOffset]::new($info.LastRunTime).ToUnixTimeSeconds()}
 }catch{}
}
try{
 $log=Get-WinEvent -ListLog 'Microsoft-Windows-TaskScheduler/Operational' -ErrorAction Stop
 $out.ts_scheduler_log=[int]$log.IsEnabled
 if($log.IsEnabled){
  $since=[datetime]::Now.AddMinutes(-45)
  $ev=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-TaskScheduler/Operational';StartTime=$since;Id=100,101,102,103,107,110,129,200,201,202,203} -MaxEvents 300 -ErrorAction SilentlyContinue)
  $records=@(foreach($e in $ev){
   $xml=[xml]$e.ToXml()
   $fields=@($xml.Event.EventData.Data)
   if(@($fields|Where-Object{$_.'#text' -ceq '\TorrentTV-Vietsub-TorrServer'}).Count -eq 0){continue}
   $result=@($fields|Where-Object{$_.Name -in @('ResultCode','ErrorCode','Result')})
   $code=-1
   if($result.Count -eq 1){try{$code=[long]$result[0].'#text'}catch{}}
   @{id=[int]$e.Id;code=$code;time=[DateTimeOffset]::new($e.TimeCreated).ToUnixTimeSeconds()}
  })
  $out.ts_events=@($records|Select-Object -First 10)
 }
}catch{}
try{
 $v=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/echo' -NoProxy -TimeoutSec 3
 $out.ts_echo=[int]([string]$v -match 'MatriX\.152\b')
 if($out.ts_echo -eq 1){
  $resp=Invoke-WebRequest -Uri 'http://127.0.0.1:8090/torrents' -Method Post -Body '{"action":"list"}' -ContentType 'application/json' -NoProxy -TimeoutSec 5
  $rows=ConvertFrom-Json -InputObject $resp.Content -NoEnumerate
  if($null -eq $rows){$out.ts_library=0}elseif($rows -is [array]){$out.ts_library=$rows.Count}
  $ips=@(Get-NetIPConfiguration|Where-Object{$_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up'}|ForEach-Object{$_.IPv4Address.IPAddress}|Where-Object{$_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'}|Select-Object -Unique)
  if($ips.Count -eq 1){$v=Invoke-RestMethod -Uri ('http://'+$ips[0]+':8090/echo') -NoProxy -TimeoutSec 3;$out.ts_lan_echo=[int]([string]$v -match 'MatriX\.152\b')}
 }
}catch{}
$out.ts_native_pid=@(Get-CimInstance Win32_Process|Where-Object{$_.Name -ieq 'TorrServer-windows-amd64.exe' -and $_.ExecutablePath -ieq 'C:\TOOL\TorrServer\TorrServer-windows-amd64.exe' -and [string]$_.CommandLine -like '*C:\TOOL\TorrServer\data*'}).Count
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\autostart-audit-'+$rq.nonce+'.json')),($out|ConvertTo-Json -Depth 5 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'AUTOSTART_AUDIT_DONE'
}catch{
 $v=@{schema='TTV-AUTOSTART-AUDIT-V1';nonce=$rq.nonce;error_line=[int]$_.InvocationInfo.ScriptLineNumber;error_type=$_.Exception.GetType().Name}
 [IO.File]::WriteAllText((Join-Path $spool ('Receipts\autostart-audit-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
}
