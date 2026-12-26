# One-shot G23 continuation of the public initiating comment; no discovery or ADD.
# Reuses the exact receipt and pinned player used by the original attempt.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'G23_WRONG_RUNNER'}
$rid=([UInt64]8095070683).ToString('x32')
$receipts=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps\Receipts'
function ReadBound([string]$path){
    $item=Get-Item -LiteralPath $path -ErrorAction Stop
    if($item.PSIsContainer -or $item.Length -le 0 -or $item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G23_RECEIPT_INVALID'}
    return Get-Content -LiteralPath $path -Raw|ConvertFrom-Json
}
$stage=ReadBound (Join-Path $receipts ('odyssey-stage-'+$rid+'.json'))
if($stage.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $stage.nonce -cne $rid -or $stage.reason -cne 'E2_PLAY_LIBRARY_READY'){throw 'G23_STAGE_NOT_READY'}
$ready=ReadBound (Join-Path $receipts ('g2-'+$rid+'.library.json'))
if($ready.schema -cne 'TTV-G2-LIBRARY-RECEIPT-V1' -or $ready.request_id -cne $rid -or $ready.status -cne 'LIBRARY_READY' -or $ready.play -isnot [bool] -or !$ready.play){throw 'G23_E2_RECEIPT_UNBOUND'}
$play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
$blob=(& git hash-object -- $play|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $blob -cne '14a9639a3c1988d392bd53064f5a13dcc0a32e9c'){throw 'G23_PLAY_SOURCE_DRIFT'}
$marker=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\G23\g23-'+$rid+'-launch-attempt.json')
if(Test-Path -LiteralPath $marker){throw 'G23_HOLD_PRIOR_ATTEMPT_EXISTS'}
Write-Host 'G23_RETAINED_RECEIPT_BOUND'
& pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $rid -EnableVietsub
if($LASTEXITCODE -ne 0){throw 'G2_PLAY_HOLD_NO_REPLAY'}
