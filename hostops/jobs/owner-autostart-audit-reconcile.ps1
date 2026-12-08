# One-shot existing History archival pattern, exact failed read-only audit only. No replay.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -cne 'S-1-5-20'){throw 'WRONG_RUNNER'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Join-Path $spool 'Requests\request.json'
$rec=Join-Path $spool 'Receipts\receipt.json'
$history=Join-Path $spool 'History'
function ReadDoc([string]$p,[int]$max){
 $f=Get-Item -LiteralPath $p -Force -ErrorAction Stop
 if($f.PSIsContainer -or $f.Length -lt 1 -or $f.Length -gt $max -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'UNTRUSTED_DOC'}
 Get-Content -LiteralPath $p -Raw -Encoding UTF8|ConvertFrom-Json -AsHashtable
}
foreach($d in @($spool,(Join-Path $spool 'Requests'),(Join-Path $spool 'Receipts'),$history)){
 $item=Get-Item -LiteralPath $d -Force
 if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'UNTRUSTED_DIRECTORY'}
}
$ops=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
$owner=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$i=Get-ScheduledTaskInfo -TaskName $ops.TaskName -TaskPath '\'
if($ops.State -ne 'Ready' -or $owner.State -ne 'Running' -or $ops.Description -cne 'TTV_LAPTOP_HOSTOPS_OWNER_INTERACTIVE_ROUTINE_V1' -or [uint32]([long]$i.LastTaskResult -band 4294967295) -ne [uint32]3221684229){throw 'TASK_STATE_DRIFT'}
$q=ReadDoc $req 1024;$r=ReadDoc $rec 512
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.source_commit -cne '8a61186634df30d12629f28f955410b5caa3ae01' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$' -or $q.manifest_path -cne 'hostops/laptop-ops/manifests/current.json' -or [long]$q.requested_utc_epoch -ne [DateTimeOffset]::Parse('2026-12-08T01:46:49Z').ToUnixTimeSeconds() -or [math]::Abs(($i.LastRunTime.ToUniversalTime()-[DateTimeOffset]::FromUnixTimeSeconds([long]$q.requested_utc_epoch).UtcDateTime).TotalSeconds) -gt 10){throw 'EXACT_AUDIT_REQUEST_DRIFT'}
if($r.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $r.nonce -cnotmatch '^[a-f0-9]{32}$' -or $r.result -cnotin @('SUCCESS','FAILED_NO_RETRY') -or $r.nonce -ceq $q.nonce){throw 'RECEIPT_DRIFT'}
$oldRequest=ReadDoc (Join-Path $history ('request-'+$r.nonce+'.json')) 1024
$oldReceiptPath=Join-Path $history ('receipt-'+$r.nonce+'.json')
$oldReceipt=ReadDoc $oldReceiptPath 512
if($oldRequest.nonce -cne $r.nonce -or $oldRequest.source_commit -cne $r.source_commit -or $oldReceipt.nonce -cne $r.nonce -or (Get-FileHash $oldReceiptPath -Algorithm SHA256).Hash -cne (Get-FileHash $rec -Algorithm SHA256).Hash){throw 'PRIOR_RECEIPT_ARCHIVE_UNVERIFIED'}
$archive=Join-Path $history ('request-'+$q.nonce+'.json')
$record=Join-Path $history ('unknown-effect-'+$q.nonce+'.json')
$late=Join-Path $history ('receipt-'+$q.nonce+'.json')
$detail=Join-Path $spool ('Receipts\autostart-audit-'+$q.nonce+'.json')
if((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath $record) -or (Test-Path -LiteralPath $late) -or (Test-Path -LiteralPath $detail)){throw 'EXACT_ATTEMPT_HAS_NEW_EVIDENCE'}
$hash=(Get-FileHash -LiteralPath $req -Algorithm SHA256).Hash
$receiptHash=(Get-FileHash -LiteralPath $rec -Algorithm SHA256).Hash
$s=ReadDoc (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') 4096
$age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$s.snapshot_utc_epoch
if($s.schema -cne 'TTV-HOSTOPS-OWNER-SNAPSHOT-V4' -or $s.heartbeat -cne 'READY_FRESH' -or $s.status -cne 'READY_FRESH' -or $age -lt 0 -or $age -gt 10){throw 'OWNER_HEALTH_DRIFT'}
if([string](Get-ScheduledTask -TaskName $ops.TaskName -TaskPath '\').State -cne 'Ready' -or (Get-FileHash $req -Algorithm SHA256).Hash -cne $hash -or (Get-FileHash $rec -Algorithm SHA256).Hash -cne $receiptHash){throw 'SPOOL_DRIFT'}
$payload=@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$q.nonce;source_commit=$q.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source='48058707141';request_sha256=$hash.ToLowerInvariant();operation='owner-autostart-audit';task_result='0xC0070005'}
$bytes=[Text.UTF8Encoding]::new($false).GetBytes(($payload|ConvertTo-Json -Compress))
$f=[IO.File]::Open($record,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$f.Write($bytes,0,$bytes.Length);$f.Flush($true)}finally{$f.Dispose()}
Move-Item -LiteralPath $req -Destination $archive -ErrorAction Stop
if((Get-FileHash $archive -Algorithm SHA256).Hash -cne $hash -or (Get-FileHash $rec -Algorithm SHA256).Hash -cne $receiptHash){throw 'ARCHIVE_HASH_DRIFT'}
Write-Output 'RECOVERY_OLD_READONLY_AUDIT=ARCHIVED_UNKNOWN_NO_REPLAY'
Write-Output 'RECOVERY_PRIOR_RECEIPT=UNCHANGED'
Write-Output 'RECOVERY_P2_OWNER_SOURCE=UNTOUCHED'
