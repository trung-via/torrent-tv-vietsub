# Observe original U5 Clayface attempt, no replay/ADD/provider/TV mutation.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'U5_OBSERVE_WRONG_RUNNER'}
$rid='000000000000000000000001b378e23e'
$expected='3952b6b5f47ea13a3ed0d32fb75b92ed3644e28a1abbe5077c4bad45ef17d209'
$pkg='com.spacesarmat.omp.test'
$receipt=Join-Path $env:ProgramData ('TorrentTVVietsub\LaptopHostOps\Receipts\g2-'+$rid+'.library.json')
$marker=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\G23\g23-'+$rid+'-launch-attempt.json')
$r=Get-Content -LiteralPath $receipt -Raw|ConvertFrom-Json
$m=Get-Content -LiteralPath $marker -Raw|ConvertFrom-Json
if($r.schema -cne 'TTV-G2-LIBRARY-RECEIPT-V1' -or $r.status -cne 'LIBRARY_READY' -or $r.request_id -cne $rid -or $m.attempt -cne $rid -or $m.library_request_id -cne $rid -or $m.hash -cne $r.torrent_hash -or $m.file -ne $r.file_id){throw 'U5_OBSERVE_RECEIPT_MISMATCH'}
Write-Output 'U5_OBSERVE_ORIGINAL_ATTEMPT_BOUND=YES'
$start=[DateTimeOffset]::Parse([string]$m.utc).ToUnixTimeSeconds()
Write-Output ('U5_OBSERVE_ATTEMPT_UTC='+[DateTimeOffset]::FromUnixTimeSeconds($start).ToString('o'))
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$d=@(& $adb devices 2>$null)
$a=@($d|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $a.Count -ne 1 -or @($d|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'U5_OBSERVE_ADB_UNAVAILABLE'}
$s=($a[0] -split '\s+')[0]
if(((& $adb -s $s shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'U5_OBSERVE_MODEL_MISMATCH'}
$p=@(& $adb -s $s shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
if($LASTEXITCODE -ne 0 -or $p.Count -ne 1 -or $p[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'U5_OBSERVE_APK_PATH'}
$remote=$Matches[1]
$hash=((& $adb -s $s shell sha256sum $remote 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $hash -cnotmatch '^([a-f0-9]{64})\s+' -or $Matches[1] -cne $expected){throw 'U5_OBSERVE_APK_DRIFT'}
Write-Output 'U5_OBSERVE_APK_VERIFIED'
$act=((& $adb -s $s shell dumpsys activity activities 2>$null)|Out-String)
$fg=@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count -gt 0
Write-Output ('U5_OBSERVE_PLAYER_FOREGROUND='+$fg)
# Only presence of exact request key, never print private preference values.
$xml=((& $adb -s $s shell run-as $pkg cat shared_prefs/ttv-flow3-vietsub-v1.xml 2>$null)|Out-String)
if($LASTEXITCODE -eq 0){
 $key=[regex]::Escape('name="'+$rid+'"')
 Write-Output ('U5_OBSERVE_EXACT_INTENT_CONSUMED='+[bool]($xml -match $key))
}else{Write-Output 'U5_OBSERVE_INTENT_PREF_UNAVAILABLE'}
# Filter exact known markers by epoch, not an arbitrary tail or raw log text.
$logs=@(& $adb -s $s logcat -d -v epoch -s 'TorrentTV-Vietsub:I' 2>$null)
if($LASTEXITCODE -eq 0){
 $recent=@($logs|Where-Object{$_ -match '^\s*(\d{10})(?:\.\d+)?\s' -and [long]$Matches[1] -ge $start})
 Write-Output ('U5_OBSERVE_RETAINED_MARKERS_SINCE_ATTEMPT='+$recent.Count)
 foreach($tag in @('P4_TV_ACTIVATE_NOT_READY','P4_TV_SESSION_ACCEPTED','P4_TV_OFFER_RECEIVED_UNVERIFIED','P4_TV_OVERLAY_INSTALLED','P4_TV_SAVED_OVERLAY_RESTORED')){
  Write-Output ('U5_OBSERVE_'+$tag+'_COUNT='+@($recent|Where-Object{$_ -match ('\b'+$tag+'\b')}).Count)
 }
}else{Write-Output 'U5_OBSERVE_LOGCAT_UNAVAILABLE'}
try{
 $v=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/viewed' -Method POST -ContentType 'application/json' -Body '{"action":"list"}' -TimeoutSec 5 -NoProxy -MaximumRedirection 0
 $x=@($v|Where-Object{$_ -and $_.PSObject.Properties['hash'] -and [string]$_.hash -ieq [string]$r.torrent_hash -and $_.PSObject.Properties['file_index'] -and [int]$_.file_index -eq [int]$r.file_id -and $_.PSObject.Properties['timecode']})
 if($x.Count -eq 1 -and [string]$x[0].timecode -match '^\d+$'){Write-Output ('U5_OBSERVE_EXACT_FILE_HISTORY_POSITION='+[long]$x[0].timecode)}else{Write-Output 'U5_OBSERVE_HISTORY_UNVERIFIED'}
}catch{Write-Output 'U5_OBSERVE_HISTORY_UNAVAILABLE'}
Write-Output 'U5_OBSERVE_CUE_RENDER_NOT_PROVEN'
