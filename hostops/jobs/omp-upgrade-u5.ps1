# U5: resume the already published E2 Library receipt using the existing paired OMP consumer.
# No discovery, ADD, new request ID, pairing changes, Windows deployment or APK installation.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'U5_WRONG_CONTEXT'}
$rid='000000000000000000000001b378e23e'
$expected='3952b6b5f47ea13a3ed0d32fb75b92ed3644e28a1abbe5077c4bad45ef17d209'
$pkg='com.spacesarmat.omp.test'
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$devices=@(& $adb devices 2>$null)
$ready=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'U5_REDMi_UNAVAILABLE'}
$serial=($ready[0] -split '\s+')[0]
$model=((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $model -cne 'MiTV-ASTR0'){throw 'U5_DEVICE_MISMATCH'}
$paths=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'U5_INSTALLED_APK_UNVERIFIED'}
$remote=$Matches[1]
$line=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $line -cnotmatch '^([a-f0-9]{64})\s+' -or $Matches[1] -cne $expected){throw 'U5_INSTALLED_APK_DRIFT'}
Write-Output 'U5_OMP_0304_INSTALLED_VERIFIED'
$marker=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\G23\g23-'+$rid+'-launch-attempt.json')
if(Test-Path -LiteralPath $marker){Write-Output 'U5_HOLD_PRIOR_LAUNCH_ATTEMPT_EXISTS_NO_REPLAY';return}
$act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
if($LASTEXITCODE -ne 0){throw 'U5_ACTIVITY_UNVERIFIED'}
if(@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){Write-Output 'U5_HOLD_EXISTING_PLAYBACK_NO_INTERRUPT';return}
$play=Join-Path $env:GITHUB_WORKSPACE 'poc/p2-source/owner_movie_play.ps1'
$blob=(& git -C $env:GITHUB_WORKSPACE hash-object -- poc/p2-source/owner_movie_play.ps1|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $blob -cne '14a9639a3c1988d392bd53064f5a13dcc0a32e9c'){throw 'U5_PLAY_CONSUMER_DRIFT'}
Write-Output 'U5_EXISTING_E2_RECEIPT_CONSUMER'
# Existing consumer validates the private exact hash/file, authenticated pairing, and durable attempt claim.
$result=@(& pwsh.exe -NoProfile -NonInteractive -File $play -RequestId $rid -EnableVietsub 2>&1)
$code=$LASTEXITCODE
# Never relay exception messages, locators or private receipt content.
foreach($row in $result){
 $msg=([string]$row).Trim()
 if($msg -match '^G23_[A-Z_]+=[A-Za-z0-9_]+$'){Write-Output $msg}
}
if($code -ne 0){throw 'U5_EXISTING_PLAY_CONSUMER_FAILED_NO_BLIND_RETRY'}
if(-not @($result|Where-Object{([string]$_).Trim() -ceq 'G23_LAUNCH=ACK'}).Count){Write-Output 'U5_LAUNCH_NOT_ACKNOWLEDGED_NO_REPLAY';return}
Write-Output 'U5_REMOTE_PLAY_ACK_NOT_RENDER_PROOF'
# Read only recent known native marker names; no raw log text or media IDs in output.
$logs=@(& $adb -s $serial logcat -d -t 1000 -s 'TorrentTV-Vietsub:I' 2>$null)
foreach($tag in @('P4_TV_SESSION_ACCEPTED','P4_TV_OVERLAY_INSTALLED','P4_TV_OFFER_RECEIVED_UNVERIFIED')){
 $count=@($logs|Where-Object{$_ -match ('\b'+$tag+'\b')}).Count
 Write-Output ('U5_RECENT_'+$tag+'_COUNT='+$count)
}
Write-Output 'U5_CUE_RENDER_UNVERIFIED'
