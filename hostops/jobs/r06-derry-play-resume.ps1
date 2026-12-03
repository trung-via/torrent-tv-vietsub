# Resume the retained library only after the original launch and server repair are reconciled.
# Original library/launch receipts are preserved. Reuse the existing G23 play consumer.
$ErrorActionPreference='Stop'
Write-Output 'R06_HUMAN_PAUSE_NO_PLAYBACK'
return
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'R06_WRONG_RUNNER'}
$rid=([UInt64]7361680657).ToString('x32')
# Stable recovery attempt bound to the completed read-only reconciliation command.
$recovery=([UInt64]7364563169).ToString('x32')
$dir=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\G23'
$old=Get-Content -LiteralPath (Join-Path $dir ('g23-'+$rid+'-launch-attempt.json')) -Raw|ConvertFrom-Json -DateKind String
$r=Get-Content -LiteralPath (Join-Path $env:ProgramData ('TorrentTVVietsub\LaptopHostOps\Receipts\g2-'+$rid+'.library.json')) -Raw|ConvertFrom-Json
if($r.schema -cne 'TTV-G2-LIBRARY-RECEIPT-V1' -or $r.status -cne 'LIBRARY_READY' -or $r.request_id -cne $rid -or $r.play -ne $true -or $r.auto_vietsub -ne $true -or $old.attempt -cne $rid -or $old.library_request_id -cne $rid -or $old.hash -cne $r.torrent_hash -or $old.file -ne $r.file_id){throw 'R06_ORIGINAL_BINDING'}
$t=[DateTimeOffset]::Parse([string]$old.utc)
if($t -lt [DateTimeOffset]::Parse('2026-12-03T00:56:31Z') -or $t -gt [DateTimeOffset]::Parse('2026-12-03T00:56:43Z')){throw 'R06_ORIGINAL_TIME'}
if(Test-Path -LiteralPath (Join-Path $dir ('g23-'+$recovery+'-launch-attempt.json'))){Write-Output 'R06_RECOVERY_PRIOR_ATTEMPT_NO_REPLAY';return}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$pkg='com.spacesarmat.omp.test'
$a=@(& $adb devices 2>$null|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
if($LASTEXITCODE -ne 0 -or $a.Count -ne 1){throw 'R06_ADB'}
$serial=($a[0] -split '\s+')[0]
if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'R06_DEVICE'}
function ReadScreen {
 $activity=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
 $window=((& $adb -s $serial shell dumpsys window windows 2>$null)|Out-String)
 $fg=($activity -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity'}) -join ' '
 $focus=($window -split '\r?\n'|Where-Object{$_ -match 'mCurrentFocus='}) -join ' '
 if(($fg+' '+$focus) -match 'com\.spacesarmat\.omp\.test/[^\s}]*(?:PlayerActivity|NativePlayer)'){return 'PLAYER'}
 if(($fg+' '+$focus) -match 'com\.spacesarmat\.omp\.test/[^\s}]*MainActivity'){return 'MAIN'}
 return 'OTHER'
}
$screen=ReadScreen
Write-Output ('R06_RECOVERY_BEFORE_SCREEN='+$screen)
if($screen -eq 'PLAYER'){throw 'R06_CURRENT_PLAYER_PRESENT_NO_REPLAY'}
if($screen -ne 'MAIN'){
 & $adb -s $serial shell input keyevent KEYCODE_WAKEUP 2>$null|Out-Null
 if($LASTEXITCODE -ne 0){throw 'R06_WAKE_FAILED'}
 $opened=((& $adb -s $serial shell am start -W -n ($pkg+'/com.spacesarmat.omp.MainActivity') 2>$null)|Out-String)
 if($LASTEXITCODE -ne 0 -or $opened -match '(Error|Exception|Status:\s*timeout)'){throw 'R06_OMP_OPEN_FAILED'}
 Start-Sleep -Seconds 1
 $screen=ReadScreen
}
Write-Output ('R06_RECOVERY_READY_SCREEN='+$screen)
if($screen -ne 'MAIN'){throw 'R06_CURRENT_SCREEN_NOT_IDLE_MAIN'}
$pref=((& $adb -s $serial shell run-as $pkg cat shared_prefs/ttv-flow3-vietsub-v1.xml 2>$null)|Out-String)
if($LASTEXITCODE -ne 0){throw 'R06_PRIOR_INTENT_UNVERIFIED'}
if($pref -match [regex]::Escape('name="'+$rid+'"')){throw 'R06_PRIOR_INTENT_CONSUMED_NO_REPLAY'}
$play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
if(((& git hash-object -- $play)|Out-String).Trim() -cne '14a9639a3c1988d392bd53064f5a13dcc0a32e9c'){throw 'R06_PLAY_SOURCE_DRIFT'}
Write-Output 'R06_RECOVERY_ORIGINAL_LIBRARY_REUSED'
Write-Output 'R06_RECOVERY_PRIOR_INTENT_NOT_CONSUMED'
& pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $rid -PlaybackRequestId $recovery -EnableVietsub
if($LASTEXITCODE -ne 0){throw 'R06_RECOVERY_PLAY_HOLD_NO_REPLAY'}
