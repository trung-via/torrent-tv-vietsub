# Read-only Android browser/provider inventory. No browser launch, network probe, app install, or setting changes.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'S05_RUNNER_MISMATCH'}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$rows=@(& $adb devices 2>$null)
$auth=@($rows|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1){throw 'S05_ADB_UNAVAILABLE'}
$serial=($auth[0] -split '\s+')[0]
if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'S05_WRONG_DEVICE'}
$web=@(& $adb -s $serial shell dumpsys webviewupdate 2>$null)
if($LASTEXITCODE -ne 0){throw 'S05_WEBVIEW_READ_FAILED'}
foreach($line in $web){
  if($line -match '^\s*(Current WebView package|Preferred WebView package|Valid package|Invalid package|Minimum WebView version code|Any WebView package installed|WebView packages):?' -and $line -notmatch 'https?://'){Write-Output ('S05_WEBVIEW '+$line.Trim())}
}
$handlers=@(& $adb -s $serial shell cmd package query-activities --brief -a android.intent.action.VIEW -c android.intent.category.BROWSABLE -d https://example.invalid/ 2>$null)
if($LASTEXITCODE -ne 0){Write-Output 'S05_BROWSER_HANDLER_QUERY_UNAVAILABLE'}
else{
  $components=@($handlers|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -match '^[a-zA-Z0-9._]+/[a-zA-Z0-9._$]+$'})
  Write-Output ('S05_BROWSER_HANDLER_COUNT='+$components.Count)
  foreach($component in $components){
    $pkg=($component -split '/')[0]
    Write-Output ('S05_BROWSER_PACKAGE='+$pkg)
    $version=@(& $adb -s $serial shell dumpsys package $pkg 2>$null|Where-Object{$_ -match '^\s*versionName=[a-zA-Z0-9._+-]+\s*$'}|Select-Object -First 1)
    if($version.Count -eq 1){Write-Output ('S05_BROWSER_VERSION='+$version[0].Trim())}
  }
}
Write-Output 'S05_READ_ONLY_INVENTORY_DONE'
