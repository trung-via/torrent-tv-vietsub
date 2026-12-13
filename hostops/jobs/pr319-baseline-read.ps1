$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$sid=[string]$task.Principal.UserId
if($sid -notmatch '^S-\d+(?:-\d+){2,}$'){$sid=([Security.Principal.NTAccount]::new($sid)).Translate([Security.Principal.SecurityIdentifier]).Value}
$profiles=@(Get-CimInstance Win32_UserProfile | Where-Object {$_.SID -eq $sid -and -not $_.Special})
if($profiles.Count -ne 1){throw 'PR319_OWNER_PROFILE_UNVERIFIED'}
$root=Join-Path $profiles[0].LocalPath 'AppData\Local\TorrentTVVietsub\OwnerBridge'
$names=@('owner_embedded_smart_seek.py','owner_r2_progressive_registry.py','automatic_vietsub_flow.py')
$old=@('6bbe35f826b66b21d0d2eb28313035765a82ade4','eb01d3dea3f4d28715ed871596c9c539ed81f592','e7bc2a186a0a6bc764a0b5c23fbbdd809da68d')
$new=@('3063339515569f7b0fa52ff9700ddb18a2208683','a6bd3f09344d9a1d200064ae8b6d26e0c1a11020','f5b719044274ba272253b5a59bbdec2d50b4ca19')
for($i=0;$i -lt $names.Count;$i++){
 try{
  $p=Join-Path $root ('app\poc\p2-sub-discovery\'+$names[$i])
  $item=Get-Item -LiteralPath $p -Force
  if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'INVALID_FILE'}
  $b=[IO.File]::ReadAllBytes($p)
  $ms=[IO.MemoryStream]::new()
  for($j=0;$j -lt $b.Length;$j++){if($b[$j] -eq 13 -and $j+1 -lt $b.Length -and $b[$j+1] -eq 10){continue};$ms.WriteByte($b[$j])}
  $normalized=$ms.ToArray();$ms.Dispose()
  $head=[Text.Encoding]::ASCII.GetBytes('blob '+$normalized.Length+[char]0)
  $hash=[Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($head+$normalized))).ToLowerInvariant()
  $class=if($hash -ceq $new[$i]){'R3'}elseif($hash -ceq $old[$i]){'EXPECTED_PRIOR'}else{'DRIFT'}
  Write-Output ('PR319_BASELINE_MODULE='+$names[$i]+',BLOB='+$hash+',CLASS='+$class)
 }catch{Write-Output ('PR319_BASELINE_MODULE='+$names[$i]+',CLASS=READ_UNAVAILABLE')}
}
Write-Output ('PR319_OWNER_TASK_STATE='+[string]$task.State)
try{
 $snap=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') -Raw|ConvertFrom-Json
 $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch
 Write-Output ('PR319_SNAPSHOT_FRESH='+($age -ge 0 -and $age -le 30))
 if($snap.p3_state -cmatch '^[A-Z_]{1,40}$'){Write-Output ('PR319_P3_STATE='+$snap.p3_state)}
 Write-Output ('PR319_INFLIGHT='+[int]$snap.p2.inflight_count)
 Write-Output ('PR319_PENDING='+[int]$snap.p2.pending_events)
}catch{Write-Output 'PR319_SNAPSHOT_UNAVAILABLE'}
Write-Output 'PR319_READ_ONLY_COMPLETE'
