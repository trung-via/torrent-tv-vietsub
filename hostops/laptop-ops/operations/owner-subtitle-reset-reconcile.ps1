# Reconcile exact completed reset; do not change any active files or task.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$b=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$h=@(Get-ChildItem -LiteralPath (Join-Path $sp 'History') -File -Filter 'request-*.json'|ForEach-Object {Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json}|Where-Object {$_.source_commit -ceq 'b938538ab1ca78583ebb182d6ded34ea2395fc0d'})
if($h.Count -ne 1 -or $h[0].nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'PRIOR_RESET_REQUEST_UNBOUND'}
$log=Join-Path $b ('LaptopHostOps\run-'+$h[0].nonce+'\full-owner-output.log')
$reason='PRIVATE_LOG_UNAVAILABLE';$phase='UNKNOWN'
if(Test-Path -LiteralPath $log -PathType Leaf){
 $lines=Get-Content -LiteralPath $log -Tail 150
 $s=$lines -join "\n"
 $codes=[regex]::Matches($s,'OWNER_CACHE_PURGE_HOLD_([A-Z0-9_]{3,80})')
 if($codes.Count){$reason=$codes[$codes.Count-1].Groups[1].Value}
 elseif($s -match 'Cannot find a process|NoProcessFound|ProcessCommandException'){$reason='PROCESS_EXIT_RACE'}
 elseif($s -match 'Access is denied|UnauthorizedAccess|AccessDenied|0x80070005'){$reason='ACCESS_DENIED'}
 elseif($s -match 'Cannot overwrite variable|VariableNotWritable'){$reason='VARIABLE_COLLISION'}
 elseif($s -match 'Move-Item|DirectoryNotFound|Cannot find path'){$reason='PATH_OR_MOVE_ERROR'}
 else{$reason='OTHER_LOCAL_ERROR'}
 if($s -match 'OWNER_CACHE_PURGE=COMPLETE_FRESH_OWNER_RUNNING'){$phase='COMPLETE'}
 elseif($s -match 'OWNER_CACHE_PURGE=ACTIVE_SUBTITLE_AND_TRANSLATION_CACHE_EMPTY'){$phase='CACHE_EMPTY'}
 elseif($s -match 'OWNER_CACHE_PURGE_ROLLBACK=REQUESTED'){$phase='ROLLBACK_REQUESTED'}
 elseif($s -match 'OWNER_CACHE_PURGE=PREFLIGHT_ARCHIVE_THREE_ROOTS'){$phase='PREFLIGHT_PASSED'}
 else{$phase='BEFORE_PREFLIGHT'}
}
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$roots=@('subtitle-trials','P2\auto-lean120-state','OwnerBridge\inbox')
$counts=@(foreach($path in $roots){$p=Join-Path $b $path;if(Test-Path -LiteralPath $p -PathType Container){@(Get-ChildItem -LiteralPath $p -Force).Count}else{-1}})
$doc=[ordered]@{schema='TTV-RESET-RECONCILE-V1';nonce=$q.nonce;source_commit=$q.source_commit;reason=$reason;phase=$phase;task=[string]$task.State;cache=$counts[0];p2=$counts[1];inbox=$counts[2]}
$dest=Join-Path $sp ('Receipts\reset-reconcile-'+$q.nonce+'.json')
[IO.File]::WriteAllText($dest,($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
