# Human requested screen off only. No shutdown, app stop, or Windows service change.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'WRONG_RUNNER'}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$d=@(& $adb devices 2>$null)
$a=@($d|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
if($LASTEXITCODE -ne 0 -or $a.Count -ne 1 -or @($d|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(?:\s|$)'}).Count){throw 'ADB_DEVICE_UNAVAILABLE'}
$s=($a[0] -split '\s+')[0]
if(((& $adb -s $s shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'DEVICE_MISMATCH'}
$before=((& $adb -s $s shell dumpsys power 2>$null)|Out-String)
if($before -match 'Display Power:\s*state=OFF'){Write-Output 'REDMI_SCREEN=ALREADY_OFF';return}
& $adb -s $s shell input keyevent KEYCODE_SLEEP 2>$null|Out-Null
if($LASTEXITCODE -ne 0){throw 'SLEEP_COMMAND_FAILED'}
Write-Output 'REDMI_SLEEP=COMMAND_ACCEPTED'
for($i=0;$i -lt 6;$i++){
 Start-Sleep -Seconds 1
 $power=((& $adb -s $s shell dumpsys power 2>$null)|Out-String)
 if($LASTEXITCODE -eq 0 -and $power -match 'Display Power:\s*state=OFF'){Write-Output 'REDMI_SCREEN=OFF_VERIFIED';return}
}
throw 'REDMI_SCREEN_OFF_UNVERIFIED_NO_REPLAY'
