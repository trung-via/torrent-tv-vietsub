# Read-only boot, exact task state and fixed-control receipt reconciliation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'WRONG_RUNNER'}
$os=Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
Write-Output ('BOOT_UTC='+$os.LastBootUpTime.ToUniversalTime().ToString('o'))
Write-Output ('OBSERVED_UTC='+[DateTime]::UtcNow.ToString('o'))
$cs=Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
Write-Output ('INTERACTIVE_USER_PRESENT='+[bool](-not [string]::IsNullOrWhiteSpace([string]$cs.UserName)))
foreach($pair in @(@('OWNER','TorrentTV-Vietsub-OwnerAgent'),@('HOSTOPS','TorrentTV-Vietsub-Laptop-HostOps'),@('START','TorrentTV-Vietsub-Owner-Start'),@('STATUS','TorrentTV-Vietsub-Owner-Status'))){
 $label=$pair[0];$name=$pair[1]
 try {
  $t=Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
  $i=Get-ScheduledTaskInfo -TaskName $name -TaskPath '\' -ErrorAction Stop
  Write-Output ($label+'_STATE='+[string]$t.State)
  Write-Output ($label+'_LAST_RESULT='+('0x{0:X8}' -f ([uint32]([long]$i.LastTaskResult -band 4294967295))))
  Write-Output ($label+'_LAST_RUN_UTC='+$i.LastRunTime.ToUniversalTime().ToString('o'))
  Write-Output ($label+'_LOGON_TYPE='+[string]$t.Principal.LogonType)
  Write-Output ($label+'_ENABLED='+[bool]$t.Settings.Enabled)
  Write-Output ($label+'_LOGON_TRIGGERS='+@($t.Triggers|Where-Object{$_.Enabled -and $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger'}).Count)
  Write-Output ($label+'_BOOT_TRIGGERS='+@($t.Triggers|Where-Object{$_.Enabled -and $_.CimClass.CimClassName -eq 'MSFT_TaskBootTrigger'}).Count)
 } catch { Write-Output ($label+'_READ_ERROR='+$_.Exception.GetType().Name) }
}
$root=Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerControl'
foreach($action in @('Start','Status')){
 $label=$action.ToUpperInvariant()
 try{
  $f=Join-Path $root ($action+'.json')
  if(-not (Test-Path -LiteralPath $f -PathType Leaf)){Write-Output ($label+'_RECEIPT=MISSING');continue}
  $item=Get-Item -LiteralPath $f -Force
  if($item.Length -lt 1 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'INVALID_RECEIPT'}
  $rec=Get-Content -LiteralPath $f -Raw -Encoding UTF8|ConvertFrom-Json
  if($rec.schema -cne 'TTV-OWNER-CONTROL-V2' -or $rec.action -cne $action -or [string]$rec.result -cnotmatch '^[A-Z0-9_]{3,100}$' -or [long]$rec.completed_ms -lt [long]$rec.started_ms){throw 'INVALID_RECEIPT'}
  Write-Output ($label+'_RECEIPT='+[string]$rec.result)
  Write-Output ($label+'_RECEIPT_STARTED_UTC='+[DateTimeOffset]::FromUnixTimeMilliseconds([long]$rec.started_ms).UtcDateTime.ToString('o'))
 }catch{Write-Output ($label+'_RECEIPT_READ_ERROR='+$_.Exception.GetType().Name)}
}
$tcp=[Net.Sockets.TcpClient]::new()
try{$p=$tcp.ConnectAsync('127.0.0.1',8090);Write-Output ('TORRSERVER_TCP_8090='+$(if($p.Wait(1500) -and $tcp.Connected){'REACHABLE'}else{'UNREACHABLE'}))}catch{Write-Output 'TORRSERVER_TCP_8090=UNREACHABLE'}finally{$tcp.Dispose()}
Write-Output 'REBOOT_AUDIT=READ_ONLY_NO_REPLAY'
