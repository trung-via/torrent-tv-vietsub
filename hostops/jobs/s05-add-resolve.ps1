# Query package-manager intent resolution only. No intent delivery, UI action, media or network call.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'S05_R6_RUNNER_MISMATCH'}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$rows=@(& $adb devices 2>$null)
$auth=@($rows|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1){throw 'S05_R6_ADB_UNAVAILABLE'}
$serial=($auth[0] -split '\s+')[0]
if(((& $adb -s $serial shell getprop ro.product.model)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'S05_R6_WRONG_DEVICE'}
$pkg='com.spacesarmat.omp.test'
$paths=@(& $adb -s $serial shell pm path $pkg|ForEach-Object{([string]$_).Trim()})
if($paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'S05_R6_PACKAGE_LAYOUT'}
$remote=$Matches[1]
$hash=((& $adb -s $serial shell sha256sum $remote)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $hash -notmatch '^b6beb6a114f833a161dee3ee605c9ed0739cec5c88e29ca6d509dfb3ea05958e\s'){throw 'S05_R6_INSTALLED_DRIFT'}
Write-Output 'S05_R6_INSTALLED_BASELINE_PASS'
# Only ask PackageManager about a synthetic URI; no activity is launched.
$fixture='magnet:?xt=urn:btih:0000000000000000000000000000000000000000'
$res=@(& $adb -s $serial shell cmd package query-activities --brief -a android.intent.action.VIEW -c android.intent.category.BROWSABLE -d $fixture -p $pkg 2>$null)
if($LASTEXITCODE -ne 0){throw 'S05_R6_RESOLUTION_UNAVAILABLE'}
$matched=@($res|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -match '^com\.spacesarmat\.omp\.test/[a-zA-Z0-9._$]+$'})
Write-Output ('S05_R6_OMP_VIEW_HANDLER_COUNT='+$matched.Count)
Write-Output 'S05_R6_READ_ONLY_NO_INTENT_DELIVERED'
