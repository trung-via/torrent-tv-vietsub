# Refresh the existing TorrServer task only if LAN binding is stale.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$root='C:\TOOL\TorrServer'
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
$launcher=Join-Path $root 'start-torrserver-autostart.ps1'
$data=Join-Path $root 'data'
$name='TorrentTV-Vietsub-TorrServer'
if(!(Test-Path -LiteralPath $data -PathType Container) -or (Get-FileHash -LiteralPath $exe).Hash -ine 'aaedd084184a25356f2c2b8aaaff411a3106f63919c8ff3203dd4b52a12b3d74' -or (Get-FileHash -LiteralPath $launcher).Hash -ine 'cce6a45020ab264a5c56c32d1b30aa5ac979e0a746559ae8cf883f238821241e'){throw 'TS_CONFIG_DRIFT'}
$ips=@(Get-NetIPConfiguration | Where-Object {$_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up'} | ForEach-Object {$_.IPv4Address.IPAddress} | Where-Object {$_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'} | Select-Object -Unique)
if($ips.Count -ne 1){throw 'TS_LAN_AMBIGUOUS'}
function ReadLibrary([string]$ip){
 try{
  $r=Invoke-WebRequest -Uri ('http://'+$ip+':8090/torrents') -Method Post -ContentType 'application/json' -Body '{"action":"list"}' -NoProxy -TimeoutSec 3
  $a=ConvertFrom-Json -InputObject $r.Content -NoEnumerate
  if($r.StatusCode -eq 200 -and $a -is [array]){return [int]$a.Count}
 }catch{}
 return -1
}
$before=ReadLibrary '127.0.0.1'
if($before -lt 0){throw 'TS_LOOPBACK_UNVERIFIED'}
if((ReadLibrary $ips[0]) -ge 0){Write-Output 'TS_LAN_ALREADY_READY';return}
$t=Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
if($t.State -ne 'Running' -or @($t.Actions).Count -ne 1 -or [string]$t.Actions[0].Execute -notmatch 'pwsh\.exe$' -or [string]$t.Actions[0].Arguments -notmatch [regex]::Escape($launcher) -or [string]$t.Actions[0].WorkingDirectory -ine $root){throw 'TS_TASK_IDENTITY_UNVERIFIED'}
$p=@(Get-CimInstance Win32_Process -Filter "Name='TorrServer-windows-amd64.exe'")
if($p.Count -ne 1 -or $p[0].ExecutablePath -ine $exe -or [string]$p[0].CommandLine -notlike ('*'+$data+'*')){throw 'TS_PROCESS_IDENTITY_UNVERIFIED'}
$l=@(Get-NetTCPConnection -State Listen -LocalPort 8090 -ErrorAction Stop)
if($l.Count -eq 0 -or @($l|Where-Object {$_.OwningProcess -ne $p[0].ProcessId}).Count -ne 0 -or @($l|Where-Object {$_.LocalAddress -in @($ips[0],'0.0.0.0','::')}).Count -ne 0){throw 'TS_BIND_STATE_CHANGED'}
Write-Output 'TS_RESTART_ONCE_BEGIN'
Stop-ScheduledTask -TaskName $name -TaskPath '\'
$until=[DateTime]::UtcNow.AddSeconds(15)
do{
 if(@(Get-Process -Name 'TorrServer-windows-amd64' -ErrorAction SilentlyContinue).Count -eq 0 -and @(Get-NetTCPConnection -State Listen -LocalPort 8090 -ErrorAction SilentlyContinue).Count -eq 0){break}
 Start-Sleep -Milliseconds 500
}while([DateTime]::UtcNow -lt $until)
if(@(Get-Process -Name 'TorrServer-windows-amd64' -ErrorAction SilentlyContinue).Count -ne 0 -or @(Get-NetTCPConnection -State Listen -LocalPort 8090 -ErrorAction SilentlyContinue).Count -ne 0){throw 'TS_STOP_NOT_RECONCILED'}
Start-ScheduledTask -TaskName $name -TaskPath '\'
$until=[DateTime]::UtcNow.AddSeconds(25)
do{
 $lo=ReadLibrary '127.0.0.1'
 $lan=ReadLibrary $ips[0]
 if($lo -ge 0 -and $lan -eq $lo){break}
 Start-Sleep -Seconds 1
}while([DateTime]::UtcNow -lt $until)
if($lo -lt 0 -or $lan -ne $lo){throw 'TS_RESTART_HEALTH_UNVERIFIED_NO_RETRY'}
if($lo -ne $before){throw 'TS_LIBRARY_COUNT_CHANGED_NO_RETRY'}
Write-Output 'TS_RESTART_LAN_LIBRARY_PASS'
