$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'WRONG_RUNNER'}
$root='C:\TOOL\TorrServer'
$launcher=Join-Path $root 'start-torrserver-autostart.ps1'
$tasks=@(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {$_.TaskName -eq 'TorrentTV-Vietsub-TorrServer'})
Write-Output ('TASK_VISIBLE_COUNT='+$tasks.Count)
foreach($t in $tasks){Write-Output ('TASK_STATE='+$t.State);foreach($a in $t.Actions){Write-Output ('TASK_USES_PWSH='+($a.Execute -match 'pwsh\.exeWrite-Output ('LAUNCHER_EXISTS='+(Test-Path -LiteralPath $launcher -PathType Leaf))
if(Test-Path -LiteralPath $launcher -PathType Leaf){
 Write-Output ('LAUNCHER_SHA256='+(Get-FileHash -LiteralPath $launcher).Hash)
 $lines=Get-Content -LiteralPath $launcher
 foreach($line in $lines){
 if($line -match '(?i)password|secret|token|credential|passkey|auth|username|apikey'){Write-Output 'LAUNCHER_LINE_REDACTED';continue}
 Write-Output ('LAUNCHER: '+($line -replace '(?<![\d.])(?:10|192|172)\.\d{1,3}\.\d{1,3}\.\d{1,3}(?![\d.])','<LAN_IP>'))
 }
}
$rows=@(Get-CimInstance Win32_Process -Filter "Name='TorrServer-windows-amd64.exe'")
Write-Output ('PROCESS_COUNT='+$rows.Count)
foreach($p in $rows){
 Write-Output ('PID='+$p.ProcessId)
 Write-Output ('PATH_EXPECTED='+($p.ExecutablePath -ieq (Join-Path $root 'TorrServer-windows-amd64.exe')))
 if($p.CommandLine -and $p.CommandLine -notmatch '(?i)password|secret|token|credential|passkey|auth|username|apikey'){Write-Output ('CMD='+($p.CommandLine -replace '(?<![\d.])(?:10|192|172)\.\d{1,3}\.\d{1,3}\.\d{1,3}(?![\d.])','<LAN_IP>'))}else{Write-Output 'CMD_REDACTED_OR_UNAVAILABLE'}
}
$ips=@(Get-NetIPConfiguration | Where-Object {$_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up'} | ForEach-Object {$_.IPv4Address.IPAddress} | Select-Object -Unique)
Write-Output ('LAN_IP_COUNT='+$ips.Count)
foreach($l in @(Get-NetTCPConnection -State Listen -LocalPort 8090 -ErrorAction SilentlyContinue)){
 $kind=if($l.LocalAddress -in @('127.0.0.1','::1')){'LOOPBACK'}elseif($l.LocalAddress -in @('0.0.0.0','::')){'WILDCARD'}elseif($l.LocalAddress -in $ips){'CURRENT_LAN'}else{'OTHER_ADDRESS'}
 Write-Output ('LISTEN_KIND='+$kind+' PID='+$l.OwningProcess)
}
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
Write-Output 'HELP_BEGIN'
& $exe --help 2>&1 | ForEach-Object { "$_" }
Write-Output 'HELP_END'
));Write-Output ('TASK_USES_EXPECTED_LAUNCHER='+($a.Arguments -match 'start-torrserver-autostart\.ps1'))}}
Write-Output ('LAUNCHER_EXISTS='+(Test-Path -LiteralPath $launcher -PathType Leaf))
if(Test-Path -LiteralPath $launcher -PathType Leaf){
 Write-Output ('LAUNCHER_SHA256='+(Get-FileHash -LiteralPath $launcher).Hash)
 $lines=Get-Content -LiteralPath $launcher
 foreach($line in $lines){
 if($line -match '(?i)password|secret|token|credential|passkey|auth|username|apikey'){Write-Output 'LAUNCHER_LINE_REDACTED';continue}
 Write-Output ('LAUNCHER: '+$line)
 }
}
$rows=@(Get-CimInstance Win32_Process -Filter "Name='TorrServer-windows-amd64.exe'")
Write-Output ('PROCESS_COUNT='+$rows.Count)
foreach($p in $rows){
 Write-Output ('PID='+$p.ProcessId)
 Write-Output ('PATH_EXPECTED='+($p.ExecutablePath -ieq (Join-Path $root 'TorrServer-windows-amd64.exe')))
 if($p.CommandLine -and $p.CommandLine -notmatch '(?i)password|secret|token|credential|passkey|auth|username|apikey'){Write-Output ('CMD='+$p.CommandLine)}else{Write-Output 'CMD_REDACTED_OR_UNAVAILABLE'}
}
$ips=@(Get-NetIPConfiguration | Where-Object {$_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up'} | ForEach-Object {$_.IPv4Address.IPAddress} | Select-Object -Unique)
Write-Output ('LAN_IP_COUNT='+$ips.Count)
foreach($l in @(Get-NetTCPConnection -State Listen -LocalPort 8090 -ErrorAction SilentlyContinue)){
 $kind=if($l.LocalAddress -in @('127.0.0.1','::1')){'LOOPBACK'}elseif($l.LocalAddress -in @('0.0.0.0','::')){'WILDCARD'}elseif($l.LocalAddress -in $ips){'CURRENT_LAN'}else{'OTHER_ADDRESS'}
 Write-Output ('LISTEN_KIND='+$kind+' PID='+$l.OwningProcess)
}
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
Write-Output 'HELP_BEGIN'
& $exe --help 2>&1 | ForEach-Object { "$_" }
Write-Output 'HELP_END'
