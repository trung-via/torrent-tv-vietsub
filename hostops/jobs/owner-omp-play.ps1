# E3: one explicit Auto Vietsub launch of the Human-selected Model Citizen (2026) already in Library.
# Existing paired Runner; existing G1 receives the native request. No ADD or Owner restart.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'E2_WRONG_RUNNER'}
$event=Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw|ConvertFrom-Json
$attempt=([UInt64]$event.comment.id).ToString('x32')
if($attempt -ceq ('0'*32)){throw 'E2_REQUEST_INVALID'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
function ReadPrivate([string]$p,[int]$max=8192){
 $i=Get-Item -LiteralPath $p -ErrorAction Stop
 if($i.PSIsContainer -or $i.Length -le 0 -or $i.Length -gt $max -or ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'E2_PRIVATE_RECEIPT_INVALID'}
 Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
}
# Explicit Human-selected title/year; use only the existing local Library.
function Ts([hashtable]$payload){
 $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8090/torrents' -Method POST -ContentType 'application/json' -Body ($payload|ConvertTo-Json -Compress) -TimeoutSec 5 -NoProxy -MaximumRedirection 0
 if($r.StatusCode -ne 200){throw 'E3_TS_HTTP'}
 return ,($r.Content|ConvertFrom-Json -AsHashtable -Depth 50 -NoEnumerate)
}
function IsTitle([object]$value){
 return ($value -is [string] -and $value -match '(?i)^model[\s._-]+citizen(?:[\s._()/-]|$)')
}
function IsYear([object]$value){
 return ($value -is [string] -and $value -match '(?<!\d)2026(?!\d)')
}
$rows=Ts @{action='list'}
$matches=@($rows|Where-Object{$_ -is [System.Collections.IDictionary] -and ((IsTitle $_['title']) -or (IsTitle $_['name']))})
if($matches.Count -eq 0){Write-Output 'E3_MODEL_CITIZEN_NOT_IN_LIBRARY';return}
$eligible=@()
foreach($row in $matches){
 $hash=[string]$row['hash']
 if($hash -notmatch '^[a-fA-F0-9]{40}$'){throw 'E3_LIBRARY_HASH_INVALID'}
 $meta=Ts @{action='get';hash=$hash}
 if($meta -isnot [System.Collections.IDictionary] -or [string]$meta['hash'] -ine $hash){throw 'E3_LIBRARY_HASH_MISMATCH'}
 $files=@($meta['file_stats'])
 if(-not $meta['file_stats'] -and $meta['data']){$files=@(($meta['data']|ConvertFrom-Json -AsHashtable -Depth 30)['TorrServer']['Files'])}
 $videos=@($files|Where-Object{$_ -is [System.Collections.IDictionary] -and $_['path'] -is [string] -and $_['path'] -match '(?i)\.(mp4|mkv|webm|avi|mov|m4v|ts|m2ts)$' -and $_['path'] -notmatch '(?i)(?:^|[\\/\s._-])(sample|trailer|extras?|bonus)(?:[\\/\s._-]|$)'})
 if($videos.Count -ne 1){continue}
 $v=$videos[0]
 $leaf=($v['path'] -split '[\\/]')[-1]
 if(-not (IsTitle $leaf)){continue}
 if(-not ((IsYear $leaf) -or ((IsTitle $row['title']) -and (IsYear $row['title'])) -or ((IsTitle $row['name']) -and (IsYear $row['name'])) -or ((IsTitle $meta['name']) -and (IsYear $meta['name'])))){continue}
 if([string]$v['id'] -notmatch '^\d+$' -or [long]$v['id'] -gt [int]::MaxValue){throw 'E3_LIBRARY_FILE_INVALID'}
 $eligible+=@{hash=$hash.ToLowerInvariant();file=[int]$v['id']}
}
if($eligible.Count -ne 1){Write-Output ('E3_MODEL_CITIZEN_EXACT_MATCH_COUNT='+$eligible.Count);return}
$selection=$eligible[0]
$rid=$attempt
$receiptPath=Join-Path $spool ('Receipts\g2-'+$rid+'.library.json')
if(Test-Path -LiteralPath $receiptPath){throw 'E3_PRIOR_LIBRARY_RECEIPT_RECONCILE'}
Write-Output 'E3_MODEL_CITIZEN_2026_EXISTING_LIBRARY_EXACT_FILE_PASS'
$marker=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\G23\g23-'+$attempt+'-launch-attempt.json')
if(Test-Path -LiteralPath $marker){throw 'E2_PRIOR_PLAY_EFFECT_RECONCILE'}
# Windows checkout may transform LF to CRLF. Read the exact GitHub blob bytes,
# never loosen the expected merged-source hash.
$dir=Join-Path $env:RUNNER_TEMP ('e2-omp-'+$attempt)
New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
$script=Join-Path $dir 'owner_movie_play.ps1'
Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/bae39642572d29c899993262b0e4fb1fe74794e3/poc/p2-source/owner_movie_play.ps1' -OutFile $script -TimeoutSec 25
$blob=(& git hash-object --no-filters -- $script|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $blob -cne '14a9639a3c1988d392bd53064f5a13dcc0a32e9c'){throw 'E2_PLAY_SOURCE_DRIFT'}
# Discriminate the already-open-player hypothesis without closing any activity.
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$pkg='com.spacesarmat.omp.test'
$devices=@(& $adb devices 2>$null|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $devices.Count -ne 1){throw 'E3_DEVICE_UNVERIFIED'}
$serial=($devices[0] -split '\s+')[0]
if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'E3_DEVICE_UNVERIFIED'}
$before=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
if($LASTEXITCODE -ne 0 -or -not $before.Trim()){throw 'E3_ACTIVITY_UNVERIFIED'}
if(@($before -split '\r?\n'|Where-Object{$_ -match 'ActivityRecord\{' -and $_ -match [regex]::Escape($pkg+'/') -and $_ -match 'PlayerActivity'}).Count){
 Write-Output 'E3_IDLE_PROBE_NOT_RUN_PLAYER_PRESENT'
 return
}
Write-Output 'E3_IDLE_PRECHECK_NO_PLAYER_ACTIVITY'
# Private receipt binds the actual existing Library selection to this Human play request.
$descriptor=@{origin='HUMAN_EXISTING_LIBRARY';request_id=$rid;title='Model Citizen';year=2026;torrent_hash=$selection.hash;file_id=$selection.file;play=$true;auto_vietsub=$true}|ConvertTo-Json -Compress
$digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($descriptor))).ToLowerInvariant()
$payload=@{schema='TTV-G2-LIBRARY-RECEIPT-V1';request_id=$rid;selection_digest=$digest;status='LIBRARY_READY';torrent_hash=$selection.hash;file_id=$selection.file;play=$true;auto_vietsub=$true}|ConvertTo-Json -Compress
$stream=[IO.File]::Open($receiptPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$bytes=[Text.Encoding]::UTF8.GetBytes($payload);$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
Write-Output 'E3_EXISTING_LIBRARY_RECEIPT_CREATED_NO_ADD'
Write-Output 'E2_OMP_EXACT_MERGED_SOURCE_AND_FIXTURE'
& pwsh.exe -NoLogo -NoProfile -NonInteractive -File $script -RequestId $rid -PlaybackRequestId $attempt -EnableVietsub
if($LASTEXITCODE -ne 0){throw 'E2_OMP_HOLD_NO_REPLAY'}

# Observe the new exact intent while the new player is live, not minutes later.
$state='UNKNOWN'
for($k=0;$k -lt 10;$k++){
 $activity=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
 $player=[bool]@($activity -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match [regex]::Escape($pkg+'/') -and $_ -match 'PlayerActivity'}).Count
 $pref=((& $adb -s $serial shell run-as $pkg cat shared_prefs/ttv-flow3-vietsub-v1.xml 2>$null)|Out-String)
 if($LASTEXITCODE -eq 0){
  try{
   [xml]$xml=$pref
   $match=@($xml.map.boolean|Where-Object{$_.name -ceq $attempt -and $_.value -ceq 'true'})
   if($match.Count -eq 1){$state=if($player){'MARKER_PRESENT_PLAYER_FOREGROUND'}else{'MARKER_PRESENT_PLAYER_OTHER'};break}
   $state=if($player){'MARKER_ABSENT_PLAYER_FOREGROUND'}else{'MARKER_ABSENT_PLAYER_OTHER'}
  }catch{$state='MARKER_READ_UNKNOWN'}
 }else{
  $files=((& $adb -s $serial shell run-as $pkg ls shared_prefs 2>$null)|Out-String)
  if($LASTEXITCODE -eq 0 -and $files -notmatch 'ttv-flow3-vietsub-v1\.xml'){$state=if($player){'MARKER_ABSENT_PLAYER_FOREGROUND'}else{'MARKER_ABSENT_PLAYER_OTHER'}}
 }
 Start-Sleep -Seconds 2
}
Write-Output ('E3_IDLE_PROBE='+$state)
