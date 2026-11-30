# E3: one explicit Auto Vietsub launch of the already accepted open-film fixture.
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
$found=[Collections.Generic.HashSet[string]]::new()
foreach($folder in @('History','Receipts')){
 foreach($p in @(Get-ChildItem -LiteralPath (Join-Path $spool $folder) -File -Filter 'receipt*.json')){
  try{
   $r=ReadPrivate $p.FullName
   if($r['source_commit'] -cne '890dd00767a3f5efb496d16910aeb41c7415ec20' -or $r['result'] -cne 'SUCCESS' -or $r['nonce'] -cnotmatch '^[a-f0-9]{32}$'){continue}
   $n=$r['nonce']
   $stage=ReadPrivate (Join-Path $spool ('Receipts\odyssey-stage-'+$n+'.json'))
   if($stage['nonce'] -ceq $n -and $stage['reason'] -ceq 'G2_RESUME_COSMOS_LIBRARY_READY_MS5253'){[void]$found.Add($n)}
  }catch{continue}
 }
}
if($found.Count -ne 1){throw 'E2_PRIOR_RECEIPT_UNVERIFIED'}
$n=@($found)[0]
$pointer=ReadPrivate (Join-Path $spool ('Receipts\g2-resume-'+$n+'.json'))
$rid=$pointer['request_id']
if($pointer['schema'] -cne 'TTV-G2-RESUME-V1' -or $pointer['nonce'] -cne $n -or $pointer['fixture'] -cne 'COSMOS' -or $rid -cnotmatch '^[a-f0-9]{32}$'){throw 'E2_FIXTURE_UNVERIFIED'}
$lib=ReadPrivate (Join-Path $spool ('Receipts\g2-'+$rid+'.library.json'))
if($lib['schema'] -cne 'TTV-G2-LIBRARY-RECEIPT-V1' -or $lib['request_id'] -cne $rid -or $lib['status'] -cne 'LIBRARY_READY' -or $lib['play'] -ne $true -or ($lib.Contains('auto_vietsub') -and $lib['auto_vietsub'] -ne $false)){throw 'E2_FIXTURE_PLAY_SCOPE_INVALID'}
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
Write-Output 'E2_OMP_EXACT_MERGED_SOURCE_AND_FIXTURE'
& pwsh.exe -NoLogo -NoProfile -NonInteractive -File $script -RequestId $rid -PlaybackRequestId $attempt -EnableVietsub
if($LASTEXITCODE -ne 0){throw 'E2_OMP_HOLD_NO_REPLAY'}
