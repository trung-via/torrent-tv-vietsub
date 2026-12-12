# Owner-approved standalone TV Bro installation. No site navigation or system provider change.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'S05_RUNNER_MISMATCH'}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$pkg='com.phlox.tvwebbrowser.gecko'
$sha='0d253799813b051dda4cb4196ff034c4fa7cdd1cbbdb56bc119706ed9e7a76c1'
$url='https://github.com/truefedex/tv-bro/releases/download/v3.2.0/tvbro-3.2.0-generic-geckoIncluded-armeabi-v7a.apk'
$rows=@(& $adb devices 2>$null)
$auth=@($rows|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($rows|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'S05_ADB_UNAVAILABLE'}
$serial=($auth[0] -split '\s+')[0]
if(((& $adb -s $serial shell getprop ro.product.model)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'S05_WRONG_DEVICE'}
$abi=((& $adb -s $serial shell getprop ro.product.cpu.abilist)|Out-String).Trim()
$api=((& $adb -s $serial shell getprop ro.build.version.sdk)|Out-String).Trim()
if($abi -notmatch '(^|,)armeabi-v7a(,|$)' -or $api -cne '30'){throw 'S05_DEVICE_COMPAT'}
function ReadInstalled([string]$name){
 $p=@(& $adb -s $serial shell pm path $name 2>$null|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -match '^package:'})
 if($p.Count -eq 0){return ''}
 if($p.Count -ne 1 -or $p[0] -notmatch '^package:(/[a-zA-Z0-9._/+=~-]+\.apk)$'){throw 'S05_PACKAGE_LAYOUT'}
 $remote=$Matches[1]
 $h=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $h -notmatch '^([a-fA-F0-9]{64})\s'){throw 'S05_PACKAGE_HASH_READ'}
 return $Matches[1].ToLowerInvariant()
}
$omp=ReadInstalled 'com.spacesarmat.omp.test'
if($omp -cne '5db157ca19051d1852b4f46553a5e732a3ac6602937803c5295286dff51a8f67'){throw 'S05_OMP_BASELINE_DRIFT'}
$web=ReadInstalled 'com.android.webview'
if(!$web){throw 'S05_WEBVIEW_MISSING'}
$old=ReadInstalled $pkg
if($old -ceq $sha){Write-Output 'S05_TVBRO_ALREADY_INSTALLED_EXACT';return}
if($old){throw 'S05_TVBRO_EXISTING_DIFFERENT_NO_REPLACE'}
$tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
$jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{Test-Path (Join-Path $_.FullName 'bin\java.exe')}|Sort-Object Name -Descending|Select-Object -First 1)
if($tool.Count -ne 1 -or $jdk.Count -ne 1){throw 'S05_SDK_TOOLS'}
$env:JAVA_HOME=$jdk[0].FullName
$apk=Join-Path $env:RUNNER_TEMP ('s05-tvbro-'+[Guid]::NewGuid().ToString('N')+'.apk')
try{
 Invoke-WebRequest -Uri $url -OutFile $apk -TimeoutSec 300
 if((Get-Item -LiteralPath $apk).Length -ne 156286255 -or (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'S05_RELEASE_DIGEST_MISMATCH'}
 Write-Output 'S05_OFFICIAL_RELEASE_SHA256_PASS'
 & (Join-Path $tool[0].FullName 'apksigner.bat') verify --min-sdk-version 30 --max-sdk-version 30 $apk
 if($LASTEXITCODE -ne 0){throw 'S05_APK_SIGNATURE_FAILED'}
 $badging=@(& (Join-Path $tool[0].FullName 'aapt2.exe') dump badging $apk)
 if($LASTEXITCODE -ne 0){throw 'S05_BADGING_FAILED'}
 $metadata=@($badging|ForEach-Object{([string]$_).Trim()})
 $packageLine=@($metadata|Where-Object{$_ -match '^package:'})
 $sdkLine=@($metadata|Where-Object{$_ -match '^sdkVersion:'})
 $nativeLine=@($metadata|Where-Object{$_ -match '^native-code:'})
 foreach($line in @($packageLine)+@($sdkLine)+@($nativeLine)){Write-Output ('S05_APK_METADATA '+$line)}
 if($packageLine.Count -ne 1 -or $packageLine[0] -notmatch "^package: name='com\.phlox\.tvwebbrowser\.gecko' versionCode='[0-9]+' versionName='3\.2\.0'"){throw 'S05_APK_PACKAGE_VERSION_MISMATCH'}
 if($sdkLine.Count -ne 1 -or $sdkLine[0] -notmatch "^sdkVersion:'([0-9]+)'$"){throw 'S05_APK_SDK_UNREADABLE'}
 if([int]$Matches[1] -gt [int]$api){throw 'S05_APK_SDK_INCOMPATIBLE'}
 Add-Type -AssemblyName System.IO.Compression
 $zip=[IO.Compression.ZipFile]::OpenRead($apk)
 try{
   if(!@($zip.Entries|Where-Object{$_.FullName -match '^lib/armeabi-v7a/libxul\.so$'}).Count){throw 'S05_GECKO_ARMV7_MISSING'}
 }finally{$zip.Dispose()}

 Write-Output 'S05_TVBRO_SIGNATURE_PACKAGE_ABI_PASS'
 if(ReadInstalled $pkg){throw 'S05_TVBRO_CHANGED_BEFORE_INSTALL'}
 $result=@(& $adb -s $serial install $apk 2>&1)
 if($LASTEXITCODE -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){throw 'S05_TVBRO_INSTALL_UNCERTAIN_NO_REPLAY'}
 if((ReadInstalled $pkg) -cne $sha){throw 'S05_TVBRO_INSTALL_READBACK_FAILED'}
 Write-Output ('S05_TVBRO_INSTALLED_SHA256='+$sha)
 if((ReadInstalled 'com.spacesarmat.omp.test') -cne $omp -or (ReadInstalled 'com.android.webview') -cne $web){throw 'S05_BASELINE_CHANGED'}
 Write-Output 'S05_OMP_WEBVIEW_UNCHANGED'
 Write-Output 'S05_TVBRO_INSTALL_PASS_NO_LAUNCH'
}finally{if(Test-Path -LiteralPath $apk){Remove-Item -LiteralPath $apk -Force}}
