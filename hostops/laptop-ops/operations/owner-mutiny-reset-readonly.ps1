Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$owner=Join-Path $base 'OwnerBridge'
$cache=Join-Path $base 'subtitle-trials'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$health=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
$proc=Get-Process -Id ([int]$health.pid) -ErrorAction Stop
$born=$proc.StartTime.ToUniversalTime()
$lines=[Collections.Generic.List[string]]::new()
$lines.Add('MUTINY_OWNER_READY='+[string]($health.state -ceq 'READY'))
$events=@(Get-ChildItem -LiteralPath (Join-Path $owner 'inbox') -File -Filter 'event-*'|Where-Object{$_.Extension -cin @('.json','.done','.review','.blocked','.reset')})
$filmRows=@()
foreach($ev in $events){
 try{$e=Get-Content -LiteralPath $ev.FullName -Raw|ConvertFrom-Json}catch{continue}
 if($e.selected_video_filename -notmatch '(?i)mutiny'){continue}
 if($e.source_fingerprint -cnotmatch '^[a-f0-9]{64}$'){continue}
 $filmRows+=@(@{ev=$ev;e=$e})
}
$lines.Add('MUTINY_MATCHING_EVENTS='+$filmRows.Count)
foreach($row in @($filmRows|Sort-Object {$_.ev.LastWriteTimeUtc} -Descending|Select-Object -First 12)){
 $e=$row.e;$ev=$row.ev
 $claim=Join-Path $ev.DirectoryName ('claim-'+$e.event_id)
 $retry=Join-Path $ev.DirectoryName ('preprovider-retry-'+$e.event_id+'.json')
 $custody='NONE'
 if(Test-Path -LiteralPath $claim -PathType Leaf){
  $ci=Get-Item -LiteralPath $claim
  $custody=if($ci.LastWriteTimeUtc -lt $born.AddSeconds(-2)){'PRIOR_PID'}else{'CURRENT_PID_OR_RECENT'}
 }
 $fp=[string]$e.source_fingerprint
 $marker=Join-Path $cache ('.history-generation-'+$fp)
 $scope=$fp
 if(Test-Path -LiteralPath $marker -PathType Leaf){
   $g=(Get-Content -LiteralPath $marker -Raw).Trim()
   if($g -cmatch '^[a-f0-9]{64}$'){
     $scope=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes(('TTV-HISTORY-RESET-V1\0'+$fp+'\0'+$g)))).ToLowerInvariant()
   }
 }
 $native=Join-Path $cache '.native-v13'
 $pending=Join-Path $native 'browser.pending'
 $browser=if((Test-Path -LiteralPath $pending -PathType Leaf) -and (Get-Content -LiteralPath $pending -Raw).Trim() -ceq $scope){'MATCH'}else{'NO_MATCH'}
 $terminal=Join-Path (Join-Path $native $scope) 'terminal.json'
 $term='NONE'
 if(Test-Path -LiteralPath $terminal -PathType Leaf){
   try{$t=Get-Content -LiteralPath $terminal -Raw|ConvertFrom-Json;if($t.PSObject.Properties['status'] -and $t.status -cmatch '^[A-Z_]{1,60}$'){$term=$t.status}}catch{$term='INVALID'}
 }
 $lines.Add(('MUTINY_EVENT='+$ev.Extension.TrimStart('.').ToUpperInvariant()+',CLAIM='+$custody+',RETRY='+(Test-Path -LiteralPath $retry -PathType Leaf)+',GENERATION='+(Test-Path -LiteralPath $marker -PathType Leaf)+',BROWSER='+$browser+',TERMINAL='+$term))
}
$log=Join-Path $owner 'diagnostics\owner-full.log'
if(Test-Path -LiteralPath $log -PathType Leaf){
 foreach($line in @(Get-Content -LiteralPath $log -Tail 3500|Where-Object{$_ -match "P3_SELECTION_(ACCEPTED|REJECTED)"}|Select-Object -Last 16)){
   if($line -match "'reason': '([A-Z_0-9]{1,100})'"){$lines.Add('MUTINY_RECENT_P3_REASON='+$Matches[1])}
   elseif($line -match "'category': '([a-z_]{1,60})'"){$lines.Add('MUTINY_RECENT_P3_REJECT_CATEGORY='+$Matches[1].ToUpperInvariant())}
 }
}
$snap=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') -Raw|ConvertFrom-Json
$lines.Add('MUTINY_SNAPSHOT_FRESH='+([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch -le 30))
$lines.Add('MUTINY_INFLIGHT='+[int]$snap.p2.inflight_count)
$lines.Add('MUTINY_PENDING='+[int]$snap.p2.pending_events)
if($snap.p3_state -cmatch '^[A-Z_]{1,40}$'){$lines.Add('MUTINY_P3_STATE='+$snap.p3_state)}
foreach($n in @('selection_dispatched','selection_skipped','selection_rejected','state_accepted','state_rejected')){
 $lines.Add(('MUTINY_INGRESS_'+$n.ToUpperInvariant()+'='+[int]$snap.ingress.$n))
}
$doc=@{schema='TTV-MUTINY-RESET-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=@($lines.ToArray())}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\mutiny-reset-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
