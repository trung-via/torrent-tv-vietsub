$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$r=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$v=Get-Content -LiteralPath (Join-Path $sp 'Receipts\receipt.json') -Raw|ConvertFrom-Json
$expected='5ce57aa7a84cf0790296d22c5db02bb8695b3079'
if($r.source_commit -cne $expected -or $v.source_commit -cne $expected -or $r.nonce -cne $v.nonce){throw 'PR319_RECEIPT_MOVED'}
if($v.operation -cin @('NONE','owner-pr319-install')){Write-Output ('PR319_PRIOR_OPERATION='+$v.operation)}
if($v.result -cin @('SUCCESS','FAILED_NO_RETRY')){Write-Output ('PR319_PRIOR_RESULT='+$v.result)}
$detail=Join-Path $sp ('Receipts\pr319-install-'+$r.nonce+'.json')
if(Test-Path -LiteralPath $detail -PathType Leaf){
 $d=Get-Content -LiteralPath $detail -Raw|ConvertFrom-Json
 if($d.source_commit -ceq $expected -and $d.nonce -ceq $r.nonce -and $d.status -cmatch '^[A-Z_0-9]{3,140}$'){Write-Output ('PR319_PRIOR_DETAIL='+$d.status);Write-Output ('PR319_PRIOR_INSTALLED='+[int]$d.installed)}
}else{Write-Output 'PR319_PRIOR_DETAIL=ABSENT'}
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
Write-Output ('PR319_OWNER_TASK='+$task.State)
$snap=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') -Raw|ConvertFrom-Json
$age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch
Write-Output ('PR319_SNAPSHOT_FRESH='+($age -ge 0 -and $age -le 30))
Write-Output ('PR319_INFLIGHT='+[int]$snap.p2.inflight_count)
Write-Output ('PR319_PENDING='+[int]$snap.p2.pending_events)
if($snap.p3_state -cmatch '^[A-Z_]{1,40}$'){Write-Output ('PR319_P3_STATE='+$snap.p3_state)}
