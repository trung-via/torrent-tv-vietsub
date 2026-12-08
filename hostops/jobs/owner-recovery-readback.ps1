# Read-only reconciliation after owner-local recovery; one fresh fixed Status observation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -cne 'S-1-5-20'){throw 'WRONG_RUNNER'}
$owner=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$ops=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
Write-Output ('RECOVERY_OWNER_TASK='+$owner.State)
Write-Output ('RECOVERY_OPS_TASK='+$ops.State)
$oi=Get-ScheduledTaskInfo -TaskName $ops.TaskName -TaskPath '\'
Write-Output ('RECOVERY_OPS_LAST_RESULT='+('0x{0:X8}' -f ([uint32]([long]$oi.LastTaskResult -band 4294967295))))
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
function ReadDoc([string]$p,[int]$max){
 if(-not(Test-Path -LiteralPath $p -PathType Leaf)){return $null}
 $f=Get-Item -LiteralPath $p -Force
 if($f.Length -lt 1 -or $f.Length -gt $max -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'UNTRUSTED_DOC'}
 Get-Content -LiteralPath $p -Raw -Encoding UTF8|ConvertFrom-Json -AsHashtable
}
$q=ReadDoc (Join-Path $spool 'Requests\request.json') 1024
$r=ReadDoc (Join-Path $spool 'Receipts\receipt.json') 512
if($null -ne $q -and $q.schema -ceq 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -and $q.nonce -cmatch '^[a-f0-9]{32}$' -and $q.source_commit -cmatch '^[a-f0-9]{40}$'){
 Write-Output ('RECOVERY_REQUEST_IS_AUTOSTART_AUDIT='+($q.source_commit -ceq '8a61186634df30d12629f28f955410b5caa3ae01'))
 Write-Output ('RECOVERY_REQUEST_SOURCE='+$q.source_commit)
 Write-Output ('RECOVERY_REQUEST_UTC='+[DateTimeOffset]::FromUnixTimeSeconds([long]$q.requested_utc_epoch).UtcDateTime.ToString('o'))
 Write-Output ('RECOVERY_REQUEST_TASK_RUN_MATCH='+([math]::Abs(($oi.LastRunTime.ToUniversalTime()-[DateTimeOffset]::FromUnixTimeSeconds([long]$q.requested_utc_epoch).UtcDateTime).TotalSeconds) -le 10))
 $hist=ReadDoc (Join-Path $spool ('History\receipt-'+$q.nonce+'.json')) 512
 $matched=@(@($r,$hist)|Where-Object{$null -ne $_ -and $_.schema -ceq 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -and $_.nonce -ceq $q.nonce -and $_.source_commit -ceq $q.source_commit -and $_.result -cin @('SUCCESS','FAILED_NO_RETRY')})
 Write-Output ('RECOVERY_EXACT_TERMINAL_RECEIPT_COUNT='+$matched.Count)
 Write-Output ('RECOVERY_PRIOR_UNKNOWN_ARCHIVE_PRESENT='+[bool](Test-Path -LiteralPath (Join-Path $spool ('History\unknown-effect-'+$q.nonce+'.json'))))
}else{Write-Output 'RECOVERY_REQUEST=MISSING_OR_INVALID'}
$s=ReadDoc (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') 4096
if($null -ne $s -and $s.schema -ceq 'TTV-HOSTOPS-OWNER-SNAPSHOT-V4'){
 $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$s.snapshot_utc_epoch
 Write-Output ('RECOVERY_SNAPSHOT_AGE='+$age)
 Write-Output ('RECOVERY_HEALTH='+$(if($age -ge 0 -and $age -le 10 -and $s.heartbeat -ceq 'READY_FRESH' -and $s.status -ceq 'READY_FRESH'){'READY_FRESH'}else{'NOT_FRESH'}))
 Write-Output ('RECOVERY_P2='+$(if($s.p2.status -cin @('CLEAR','MULTIPLE_HOLD','UNKNOWN_EFFECT_HOLD','INVALID_MARKER','READ_UNAVAILABLE','STATE_MISSING')){$s.p2.status}else{'OTHER'}))
 Write-Output ('RECOVERY_P2_INFLIGHT='+[long]$s.p2.inflight_count)
 Write-Output ('RECOVERY_P2_PENDING='+[long]$s.p2.pending_events)
}
$ip=@(Get-NetIPAddress -InterfaceAlias 'Wi-Fi' -AddressFamily IPv4 -ErrorAction SilentlyContinue|Where-Object{$_.IPAddress -ceq '192.168.1.89' -and $_.AddressState -eq 'Preferred'})
Write-Output ('RECOVERY_EXPECTED_IP_PRESENT='+[bool]($ip.Count -eq 1))
$listen=@(Get-NetTCPConnection -State Listen -LocalPort 19009 -ErrorAction SilentlyContinue|Where-Object{$_.LocalAddress -ceq '192.168.1.89'})
Write-Output ('RECOVERY_P4_LISTENER_COUNT='+$listen.Count)
if($listen.Count -eq 1){
 $p=Get-Process -Id $listen[0].OwningProcess -ErrorAction SilentlyContinue
 Write-Output ('RECOVERY_LISTENER_PYTHON='+[bool]($null -ne $p -and $p.ProcessName -in @('python','pythonw')))
 $tcp=[Net.Sockets.TcpClient]::new();$tls=$null
 try{
  $a=$tcp.ConnectAsync('192.168.1.89',19009)
  if(-not $a.Wait(2500) -or -not $tcp.Connected){throw 'TCP_FAIL'}
  $cb=[Net.Security.RemoteCertificateValidationCallback]{param($sender,$cert,$chain,$errors) return $true}
  $tls=[Net.Security.SslStream]::new($tcp.GetStream(),$false,$cb)
  $tls.ReadTimeout=3000;$tls.WriteTimeout=3000
  $tls.AuthenticateAsClient('torrent-tv-local',$null,[Security.Authentication.SslProtocols]::Tls12,$false)
  Write-Output 'RECOVERY_TLS=TRANSPORT_PASS_CERT_UNPINNED'
 }catch{Write-Output 'RECOVERY_TLS=FAILED'}finally{if($null -ne $tls){$tls.Dispose()};$tcp.Dispose()}
}
# Reuse existing fixed Status task, no maintenance spool request and no Start/Stop Owner.
$name='TorrentTV-Vietsub-Owner-Status'
$t=Get-ScheduledTask -TaskName $name -TaskPath '\'
if($t.Description -cne 'TTV_FIXED_OWNER_CONTROL_V2' -or [string]$t.Principal.LogonType -ine 'Interactive' -or [string]$t.State -cne 'Ready'){Write-Output 'RECOVERY_STATUS=TASK_UNAVAILABLE';return}
$since=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
Start-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
$f=Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerControl\Status.json'
for($i=0;$i -lt 25;$i++){
 Start-Sleep -Seconds 1
 $v=ReadDoc $f 2048
 if($null -ne $v -and $v.schema -ceq 'TTV-OWNER-CONTROL-V2' -and $v.action -ceq 'Status' -and [long]$v.started_ms -ge $since -and [long]$v.completed_ms -ge [long]$v.started_ms -and $v.result -cmatch '^[A-Z0-9_]{3,100}$'){Write-Output ('RECOVERY_STATUS='+$v.result);break}
 $ti=Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
 $ts=Get-ScheduledTask -TaskName $name -TaskPath '\'
 if([string]$ts.State -ceq 'Ready' -and [DateTimeOffset]::new($ti.LastRunTime.ToUniversalTime()).ToUnixTimeMilliseconds() -ge ($since-1500) -and $ti.LastTaskResult -ne 0){Write-Output ('RECOVERY_STATUS_TASK_RESULT='+('0x{0:X8}' -f ([uint32]([long]$ti.LastTaskResult -band 4294967295))));break}
 if($i -eq 24){Write-Output 'RECOVERY_STATUS=NO_FRESH_RECEIPT'}
}
Write-Output 'RECOVERY_AUDIT=READ_ONLY_NO_REPLAY'
