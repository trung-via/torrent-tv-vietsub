# Read-only WebView compatibility inventory; copy installed public APK temporarily to verify signing certificate.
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
foreach($key in @('ro.product.device','ro.build.version.release','ro.build.version.sdk','ro.build.version.incremental','ro.build.version.security_patch','ro.product.cpu.abilist','ro.build.type','ro.miui.ui.version.name','ro.mi.os.version.name')){
 $value=((& $adb -s $serial shell getprop $key 2>$null)|Out-String).Trim()
 if($LASTEXITCODE -eq 0 -and $value -match '^[a-zA-Z0-9._,+-]{1,100}$'){Write-Output ('S05_PROP '+$key+'='+$value)}
}
$paths=@(& $adb -s $serial shell pm path com.android.webview 2>$null|ForEach-Object{([string]$_).Trim()})
if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/[a-zA-Z0-9._/=-]+\.apk)$'){throw 'S05_WEBVIEW_APK_LAYOUT'}
$remote=$Matches[1]
if($remote -match '^/(system|product|system_ext|vendor)/'){Write-Output 'S05_WEBVIEW_SYSTEM_BASE'}else{Write-Output 'S05_WEBVIEW_USER_UPDATE_OR_OTHER'}
$tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')}|Sort-Object Name -Descending|Select-Object -First 1)
$jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe')}|Sort-Object Name -Descending|Select-Object -First 1)
if($tool.Count -ne 1 -or $jdk.Count -ne 1){throw 'S05_SIGNATURE_TOOLS_UNAVAILABLE'}
$env:JAVA_HOME=$jdk[0].FullName
$tmp=Join-Path $env:RUNNER_TEMP ('s05-webview-'+[Guid]::NewGuid().ToString('N')+'.apk')
try{
 & $adb -s $serial pull $remote $tmp 2>$null|Out-Null
 if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $tmp -PathType Leaf)){throw 'S05_WEBVIEW_READ_FAILED'}
 $lines=@(& (Join-Path $tool[0].FullName 'apksigner.bat') verify --min-sdk-version 30 --max-sdk-version 30 --print-certs $tmp 2>&1)
 if($LASTEXITCODE -ne 0){throw 'S05_WEBVIEW_SIGNATURE_VERIFY_FAILED'}
 $certs=@($lines|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -match '^Signer #\d+ certificate SHA-256 digest: [a-fA-F0-9]{64}$'})
 if($certs.Count -ne 1){throw 'S05_WEBVIEW_SIGNER_COUNT'}
 Write-Output ('S05_WEBVIEW_CERT '+$certs[0])
 Write-Output 'S05_WEBVIEW_SIGNATURE_VERIFIED'
}finally{if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp -Force}}
Write-Output 'S05_COMPAT_READ_ONLY_DONE'
