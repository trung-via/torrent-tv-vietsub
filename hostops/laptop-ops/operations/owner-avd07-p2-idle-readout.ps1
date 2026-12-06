# Read-only distinction between live P2 work and preserved unknown effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$state=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\P2\auto-lean120-state'
$h=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
$age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$h.observed_utc_epoch
if($h.state -cne 'READY' -or $age -lt 0 -or $age -gt 30){throw 'AVD07_OWNER_HEALTH'}
$p=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$h.pid)
if($null -eq $p -or $p.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){throw 'AVD07_OWNER_PID'}
$created=$p.CreationDate.ToUniversalTime()
$locks=@(Get-ChildItem -LiteralPath $state -File -Recurse -Filter 'active.lock')
$marks=@(Get-ChildItem -LiteralPath $state -File -Recurse -Filter 'batch-*.inflight')
$oldLocks=@($locks|Where-Object{$_.LastWriteTimeUtc -lt $created}).Count
$oldMarks=@($marks|Where-Object{$_.LastWriteTimeUtc -lt $created}).Count
$ready=0;$committed=0;$uncertain=0
foreach($m in $marks){
    if($m.Name -notmatch '^batch-(\d{4})\.inflight$'){throw 'AVD07_MARKER_NAME'}
    $n=$Matches[1]
    if(Test-Path -LiteralPath (Join-Path $m.DirectoryName ('batch-'+$n+'.json')) -PathType Leaf){$committed++}
    elseif(Test-Path -LiteralPath (Join-Path $m.DirectoryName ('result-'+$n+'.json')) -PathType Leaf){$ready++}
    else{$uncertain++}
}
$inbox=@(Get-ChildItem -LiteralPath (Join-Path $owner 'inbox') -File -Filter 'event-*.json').Count
$claim=Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\subtitle-trials\.native-v13\browser.pending')
$rec=@{nonce=[string]$req.nonce;locks=$locks.Count;old_locks=$oldLocks;markers=$marks.Count;old_markers=$oldMarks;committed=$committed;ready=$ready;uncertain=$uncertain;inbox=$inbox;browser=[int]$claim}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\avd07-p2-idle-'+$req.nonce+'.json')),($rec|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
