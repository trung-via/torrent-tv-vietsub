# Human-approved boot task. Reuse exact verified MatriX.152 binary and data.
# Source evidence: HostOps 46995864317 / 4d8b03155960118bddbe49dfb3494894fbeef33c.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root='C:\TOOL\TorrServer'
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
$data=Join-Path $root 'data'
$hash='aaedd084184a25356f2c2b8aaaff411a3106f63919c8ff3203dd4b52a12b3d74'
$name='TorrentTV-Vietsub-TorrServer'
$launcher=Join-Path $root 'start-torrserver-autostart.ps1'
$o=@{schema='TTV-TS-AUTOSTART-V1';nonce=$rq.nonce;result='HOLD';phase='PREFLIGHT';hash_match=0;data_present=0;task_created=0;boot=0;noninteractive=0;limited=0;restart=0;ignore_new=0;unlimited=0;hidden=0;loopback=0;lan=0;version=0;library=-1;processes=0;error_line=0;error_type='NONE';error_code=0}
function LanIPs {
 @(Get-NetIPConfiguration -ErrorAction Stop|Where-Object{$null -ne $_.IPv4DefaultGateway -and $null -ne $_.NetAdapter -and $_.NetAdapter.Status -eq 'Up'}|ForEach-Object{if($null -ne $_.IPv4Address){$_.IPv4Address.IPAddress}}|Where-Object{$_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'}|Select-Object -Unique)
}
try{
 $policy=Get-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge\p3-p4-policy.json') -Raw|ConvertFrom-Json
 if([int]$policy.torrserver_port -ne 8090){throw 'TS_PORT_DRIFT'}
 if(!(Test-Path -LiteralPath $exe -PathType Leaf) -or !(Test-Path -LiteralPath $data -PathType Container)){throw 'TS_FILES_MISSING'}
 $o.data_present=1
 if((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash){throw 'TS_BINARY_DRIFT'}
 $o.hash_match=1
 $tasks=@(Get-ScheduledTask -ErrorAction Stop|Where-Object{$_.TaskName -match '(?i)torrserver'})
 $services=@(Get-CimInstance Win32_Service|Where-Object{$_.PathName -match '(?i)TorrServer-windows-amd64\.exe'})
 if($tasks.Count -ne 0 -or $services.Count -ne 0){throw 'TS_EXISTING_AUTOSTART_RECONCILE'}
 if(@(Get-Process -Name 'TorrServer*' -ErrorAction SilentlyContinue).Count -ne 0 -or @(Get-NetTCPConnection -LocalPort 8090 -State Listen -ErrorAction SilentlyContinue).Count -ne 0){throw 'TS_ACTIVE_RECONCILE'}
 $ips=@(LanIPs)
 if($ips.Count -ne 1){throw 'TS_LAN_UNRESOLVED'}
 $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
 $pwsh=(Get-Command pwsh.exe -ErrorAction Stop).Source
 $content=@'
# Single foreground task action, not a resident supervisor.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root='C:\TOOL\TorrServer'
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
$data=Join-Path $root 'data'
if(!(Test-Path -LiteralPath $data -PathType Container)){exit 2}
if((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant() -cne 'aaedd084184a25356f2c2b8aaaff411a3106f63919c8ff3203dd4b52a12b3d74'){exit 2}
if(@(Get-Process -Name 'TorrServer*' -ErrorAction SilentlyContinue).Count -gt 0 -or @(Get-NetTCPConnection -LocalPort 8090 -State Listen -ErrorAction SilentlyContinue).Count -gt 0){exit 0}
$ips=@(Get-NetIPConfiguration -ErrorAction Stop|Where-Object{$null -ne $_.IPv4DefaultGateway -and $null -ne $_.NetAdapter -and $_.NetAdapter.Status -eq 'Up'}|ForEach-Object{if($null -ne $_.IPv4Address){$_.IPv4Address.IPAddress}}|Where-Object{$_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'}|Select-Object -Unique)
if($ips.Count -ne 1){exit 3}
Set-Location -LiteralPath $root
& $exe --ip 127.0.0.1 --ip $ips[0] --port 8090 --path $data
exit $LASTEXITCODE
'@
 $o.phase='LAUNCHER'
 if(Test-Path -LiteralPath $launcher){
  if([IO.File]::ReadAllText($launcher) -cne $content){throw 'TS_LAUNCHER_DRIFT'}
 }else{[IO.File]::WriteAllText($launcher,$content,[Text.UTF8Encoding]::new($false))}
 $o.phase='REGISTER'
 $action=New-ScheduledTaskAction -Execute $pwsh -Argument ('-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -File "'+$launcher+'"') -WorkingDirectory $root
 $trigger=New-ScheduledTaskTrigger -AtStartup
 $trigger.Delay='PT30S'
 # Preserve user identity; do not use SYSTEM or request/store a password.
 $principal=New-ScheduledTaskPrincipal -UserId $sid -LogonType S4U -RunLevel Limited
 $settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
 $null=Register-ScheduledTask -TaskName $name -TaskPath '\' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Torrent TV: existing TorrServer MatriX.152, local data, boot startup'
 $o.task_created=1
 $o.phase='READBACK'
 $t=Get-ScheduledTask -TaskName $name -TaskPath '\'
 $o.boot=@($t.Triggers|Where-Object{$_.Enabled -and $_.CimClass.CimClassName -eq 'MSFT_TaskBootTrigger'}).Count
 $o.noninteractive=[int]([string]$t.Principal.LogonType -eq 'S4U')
 $o.limited=[int]([string]$t.Principal.RunLevel -eq 'Limited')
 $o.restart=[int]$t.Settings.RestartCount
 $o.ignore_new=[int]([string]$t.Settings.MultipleInstances -eq 'IgnoreNew')
 $o.unlimited=[int]([string]$t.Settings.ExecutionTimeLimit -in @('PT0S','PT0H'))
 $o.hidden=[int]([string]$t.Actions[0].Arguments -match '(?i)-WindowStyle Hidden')
 if($o.boot -ne 1 -or $o.noninteractive -ne 1 -or $o.limited -ne 1 -or $o.restart -ne 3 -or $o.ignore_new -ne 1 -or $o.unlimited -ne 1 -or $o.hidden -ne 1 -or [string]$t.Actions[0].Arguments -cne [string]$action.Arguments -or [string]$t.Actions[0].WorkingDirectory -cne $root){throw 'TS_READBACK_MISMATCH'}
 $o.result='CONFIGURED'
 $o.phase='START'
 # One ordinary task start, no Owner or AGY start.
 if(@(Get-Process -Name 'TorrServer*' -ErrorAction SilentlyContinue).Count -ne 0 -or @(Get-NetTCPConnection -LocalPort 8090 -State Listen -ErrorAction SilentlyContinue).Count -ne 0){throw 'TS_ACTIVE_RECONCILE'}
 Start-ScheduledTask -TaskName $name -TaskPath '\'
 $o.phase='VERIFY'
 $until=[DateTime]::UtcNow.AddSeconds(25)
 do{
  try{
   $version=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/echo' -NoProxy -TimeoutSec 2
   if([string]$version -match 'MatriX\.152\b'){$o.version=1;$o.loopback=1;break}
  }catch{}
  Start-Sleep -Seconds 1
 }while([DateTime]::UtcNow -lt $until)
 if($o.loopback -eq 1){
  try{
   $v=Invoke-RestMethod -Uri ('http://'+$ips[0]+':8090/echo') -NoProxy -TimeoutSec 3
   $o.lan=[int]([string]$v -match 'MatriX\.152\b')
   $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8090/torrents' -Method Post -Body '{"action":"list"}' -ContentType 'application/json' -NoProxy -TimeoutSec 5 -MaximumRedirection 0
   $rows=ConvertFrom-Json -InputObject $r.Content -NoEnumerate
   if($null -eq $rows){$o.library=0}elseif($rows -is [array]){$o.library=$rows.Count}
  }catch{}
 }
 $processes=@(Get-CimInstance Win32_Process|Where-Object{$_.Name -ieq 'TorrServer-windows-amd64.exe' -and $_.ExecutablePath -ieq $exe -and [string]$_.CommandLine -like ('*'+$data+'*')})
 $o.processes=$processes.Count
 if($o.loopback -eq 1 -and $o.lan -eq 1 -and $o.processes -eq 1 -and $o.library -ge 0){$o.result='CONFIGURED_RUNNING_READY'}else{$o.result='CONFIGURED_RUNTIME_UNVERIFIED'}
}catch{
 $o.error_line=[int]$_.InvocationInfo.ScriptLineNumber;$o.error_type=$_.Exception.GetType().Name;$o.error_code=[long]$_.Exception.HResult
 if($o.task_created -eq 1 -and $o.result -eq 'HOLD'){$o.result='TASK_CREATED_READBACK_HOLD'}
}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\ts-autostart-'+$rq.nonce+'.json')),($o|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
