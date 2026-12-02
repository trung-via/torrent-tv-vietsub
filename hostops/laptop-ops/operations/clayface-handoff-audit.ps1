# Runtime readiness after reboot: existing binary/data and enrolled Owner task only.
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
$ownerRoot=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$name='TorrentTV-Vietsub-OwnerAgent'
function Test-TS {
 try {
  $v=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/echo' -NoProxy -TimeoutSec 3
  if([string]$v -notmatch 'MatriX\.[0-9]+(?:\.[0-9]+)?'){return $false}
  $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8090/torrents' -Method Post -Body '{"action":"list"}' -ContentType 'application/json' -NoProxy -TimeoutSec 5 -MaximumRedirection 0
  if($r.StatusCode -ne 200){return $false}
  $rows=ConvertFrom-Json -InputObject $r.Content -NoEnumerate
  return ($null -eq $rows -or $rows -is [array])
 }catch{return $false}
}
function Test-OwnerReady {
 try{
  $h=Get-Content -LiteralPath (Join-Path $ownerRoot 'agent-health.json') -Raw|ConvertFrom-Json
  $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$h.observed_utc_epoch
  if($h.state -cne 'READY' -or $age -lt 0 -or $age -gt 10 -or [long]$h.pid -le 0){return $false}
  $p=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$h.pid)
  return ($null -ne $p -and [string]$p.CommandLine -match 'owner_p3_p4_entrypoint[.]py')
 }catch{return $false}
}
function Test-P4Listener {
 try{
  $bind=(Get-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\P4\gateway-bind.txt') -Raw).Trim()
  if($bind -notmatch '^(?<ip>(?:\d{1,3}\.){3}\d{1,3}):(?<port>\d{4,5})$'){return $false}
  $ip=$Matches['ip'];$port=[int]$Matches['port']
  $h=Get-Content -LiteralPath (Join-Path $ownerRoot 'agent-health.json') -Raw|ConvertFrom-Json
  return (@(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue|Where-Object {$_.LocalAddress -in @($ip,'0.0.0.0','::') -and $_.OwningProcess -eq [int]$h.pid}).Count -gt 0)
 }catch{return $false}
}
$ts='UNKNOWN';$own='UNKNOWN';$p4=0;$aut=0;$tsProc=-1;$phase='PROCESS'
# Inventory must never prevent a known manual binary launch.
try{
 $running=@(Get-Process -Name 'TorrServer-windows-amd64' -ErrorAction SilentlyContinue)
 $tsProc=$running.Count
 $phase='API'
 if(Test-TS){$ts='READY'}
 elseif($running.Count -gt 0){$ts='RUNNING_WAIT'}
 else{
  $phase='PORT'
  if(@(Get-NetTCPConnection -LocalPort 8090 -State Listen -ErrorAction SilentlyContinue).Count -gt 0){$ts='PORT_BUSY'}
  else{
   $phase='FILES'
   if(!(Test-Path -LiteralPath $exe -PathType Leaf) -or !(Test-Path -LiteralPath $data -PathType Container)){$ts='FILES_MISSING'}
   elseif((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash){$ts='BINARY_DRIFT'}
   else{
    $phase='LAN'
    $ips=@(Get-NetIPConfiguration -ErrorAction Stop | Where-Object {$null -ne $_.IPv4DefaultGateway -and $null -ne $_.NetAdapter -and $_.NetAdapter.Status -eq 'Up'} | ForEach-Object {if($null -ne $_.IPv4Address){$_.IPv4Address.IPAddress}} | Where-Object {$_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'} | Select-Object -Unique)
    if($ips.Count -ne 1){$ts='LAN_UNRESOLVED'}
    else{
     $phase='START'
     if(@(Get-Process -Name 'TorrServer-windows-amd64' -ErrorAction SilentlyContinue).Count -gt 0 -or @(Get-NetTCPConnection -LocalPort 8090 -State Listen -ErrorAction SilentlyContinue).Count -gt 0){$ts='RUNNING_WAIT'}
     else{
      $argsText='--ip 127.0.0.1 --ip '+$ips[0]+' --port 8090 --path "'+$data+'"'
      $proc=Start-Process -FilePath $exe -ArgumentList $argsText -WorkingDirectory $root -WindowStyle Minimized -PassThru
      $ts='STARTED_WAIT'
     }
    }
   }
  }
 }
 if($ts -in @('STARTED_WAIT','RUNNING_WAIT')){
  $phase='WAIT'
  $started=($ts -eq 'STARTED_WAIT')
  $until=[DateTime]::UtcNow.AddSeconds(35)
  do{
   if(Test-TS){$ts=if($started){'STARTED_READY'}else{'RUNNING_READY'};break}
   Start-Sleep -Seconds 1
  }while([DateTime]::UtcNow -lt $until)
  if($ts -in @('STARTED_WAIT','RUNNING_WAIT')){$ts=if($started){'STARTED_NOT_READY'}else{'RUNNING_NOT_READY'}}
 }
}catch{$ts='ERROR_'+$phase}
# Optional inventory, independent of the server operation.
try{
 $tasks=@(Get-ScheduledTask -ErrorAction SilentlyContinue|Where-Object {$_.TaskName -match '(?i)torrserver'})
 $services=@(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue|Where-Object {$_.PathName -match '(?i)TorrServer-windows-amd64\.exe'})
 $aut=[int]($tasks.Count -gt 0)+[int]($services.Count -gt 0)
}catch{$aut=9}
$ost='UNKNOWN';$hb='NONE';$bindAssigned=0;$last='NA'
try{
 $t=Get-ScheduledTask -TaskName $name -TaskPath '\'
 if(Test-OwnerReady){$own='READY'}
 elseif([string]$t.State -eq 'Ready'){
  Start-ScheduledTask -TaskName $name -TaskPath '\'
  $own='STARTED_WAIT'
 }elseif([string]$t.State -eq 'Running'){$own='RUNNING_WAIT'}
 else{$own=([string]$t.State).ToUpperInvariant()}
 if($own -in @('STARTED_WAIT','RUNNING_WAIT')){
  $started=($own -eq 'STARTED_WAIT')
  $until=[DateTime]::UtcNow.AddSeconds(25)
  do{
   if(Test-OwnerReady){$own=if($started){'STARTED_READY'}else{'RUNNING_READY'};break}
   Start-Sleep -Seconds 1
  }while([DateTime]::UtcNow -lt $until)
  if($own -in @('STARTED_WAIT','RUNNING_WAIT')){$own='NOT_READY'}
 }
 $ost=([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State).ToUpperInvariant()
 $last=[string](Get-ScheduledTaskInfo -TaskName $name -TaskPath '\').LastTaskResult
 $p4=[int](Test-P4Listener)
}catch{$own='ERROR'}
try{
 $h=Get-Content -LiteralPath (Join-Path $ownerRoot 'agent-health.json') -Raw|ConvertFrom-Json
 $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$h.observed_utc_epoch
 if($age -lt 0 -or $age -gt 10){$hb='STALE'}
 elseif([string]$h.state -in @('READY','STARTING','BLOCKED','STOPPED')){$hb=[string]$h.state}else{$hb='OTHER'}
}catch{}
try{
 $bind=(Get-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\P4\gateway-bind.txt') -Raw).Trim()
 if($bind -match '^(?<ip>(?:\d{1,3}\.){3}\d{1,3}):\d{4,5}$'){
  $ip=$Matches['ip'];$bindAssigned=[int](@(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue|Where-Object {$_.IPAddress -eq $ip}).Count -gt 0)
 }
}catch{}
$code='RR_TS_'+$ts+'_P'+$tsProc+'_A'+$aut+'_O_'+$own+'_T_'+$ost+'_H_'+$hb+'_P4_'+$p4+'_B'+$bindAssigned
$code=$code.Replace('-','N')
if($code -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'READINESS_RESULT_INVALID'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
