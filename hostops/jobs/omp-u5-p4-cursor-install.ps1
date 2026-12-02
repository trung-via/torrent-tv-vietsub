# U5 P4 cursor client-first replacement of the exact current OMP 0.30.4 APK. Same versionCode; no uninstall, data clear, play or provider action.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:GITHUB_ACTOR -cne 'trung-via' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'U4_WRONG_CONTEXT'}
$candidate='08c9ab08b597bcee5df7d4c0c6c41a5845fc551f'
$expected='5d49df2e77f8144963bcadab744a3c5f61f1face0538110aacf5885adc44bf6a'
$oldExpected='3952b6b5f47ea13a3ed0d32fb75b92ed3644e28a1abbe5077c4bad45ef17d209'
$pkg='com.spacesarmat.omp.test'
$cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
$stage=Join-Path $cache ('omp-upgrade-staged\'+$candidate)
$apk=Join-Path $stage 'app-armeabi-v7a-sideload-debug.apk'
$meta=@(Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt'))
$required=@('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=92e3122880b9b7c0dd16224e001a03e837996393','submodule_commit=54ad1a13a398edfe324be1d4956424272df90d00','variant=app-armeabi-v7a-sideload-debug.apk',('sha256='+$expected),'run_id=46857198720','device_installed=no','real_lan_tested=no')
if($meta.Count -ne $required.Count -or @($required|Where-Object{$meta -cnotcontains $_}).Count -ne 0){throw 'U4_STAGE_RECEIPT_MISMATCH'}
function Hash([string]$p){(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant()}
if((Hash $apk) -cne $expected){throw 'U4_STAGED_APK_MISMATCH'}
Write-Output 'U4_STAGED_APK_VERIFIED'
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$tools=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
$jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
if($tools.Count -ne 1 -or $jdk.Count -ne 1){throw 'U4_BUILD_TOOLS_MISSING'}
$env:JAVA_HOME=$jdk[0].FullName
$signer=Join-Path $tools[0].FullName 'apksigner.bat'
$aapt=Join-Path $tools[0].FullName 'aapt2.exe'
function Cert([string]$file){
 $lines=@(& $signer verify --verbose --print-certs $file 2>$null)
 if($LASTEXITCODE -ne 0){throw 'U4_APK_SIGNATURE_INVALID'}
 $out=$lines -join "`n"
 $certs=[regex]::Matches($out,'(?im)^\s*(?:(?:V[1-4](?:\.\d+)?\s+Signer(?:\s+#?\d+)?\s*:\s*)|(?:Signer\s+#?\d+\s+))?certificate\s+SHA-256\s+digest\s*:\s*([0-9a-f:]{64,95})[ \t\r]*$')
 $digests=@($certs|ForEach-Object{$_.Groups[1].Value.Replace(':','').ToLowerInvariant()}|Sort-Object -Unique)
 $number=[regex]::Match($out,'(?im)^\s*Number of signers:\s*(\d+)\s*$')
 if($digests.Count -ne 1 -or $digests[0] -cnotmatch '^[a-f0-9]{64}$' -or !$number.Success -or $number.Groups[1].Value -ne '1'){throw 'U4_APK_CERT_FORMAT'}
 return $digests[0]
}
function Version([string]$file){
 $lines=@(& $aapt dump badging $file 2>$null)
 if($LASTEXITCODE -ne 0){throw 'U4_APK_BADGING_FAILED'}
 $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
 if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'U4_APK_PACKAGE_MISMATCH'}
 return [long]$Matches[1]
}
$devices=@(& $adb devices 2>$null)
$ready=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'U4_REDMi_ADB_UNAVAILABLE'}
$serial=($ready[0] -split '\s+')[0]
$model=((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim()
$abi=((& $adb -s $serial shell getprop ro.product.cpu.abilist 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $model -cne 'MiTV-ASTR0' -or ($abi -split ',') -cnotcontains 'armeabi-v7a'){throw 'U4_DEVICE_MISMATCH'}
function BasePath {
 $paths=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
 if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'U4_INSTALLED_BASE_UNVERIFIED'}
 return $Matches[1]
}
function RemoteHash([string]$p){
 $line=((& $adb -s $serial shell sha256sum $p 2>$null)|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $line -cnotmatch '^([a-f0-9]{64})\s+'){throw 'U4_INSTALLED_HASH_UNVERIFIED'}
 return $Matches[1]
}
$remote=BasePath
$oldHash=RemoteHash $remote
if($oldHash -ceq $expected){Write-Output 'U4_ALREADY_INSTALLED_EXACT_SHA';return}
if($oldHash -cne $oldExpected){throw 'U4_INSTALLED_APK_DRIFT'}
$recovery=Join-Path $cache 'tv-install-recovery'
New-Item -ItemType Directory -Force -Path $recovery|Out-Null
$backup=Join-Path $recovery ('before-'+$oldHash+'.apk')
$tmp=Join-Path $env:RUNNER_TEMP ('omp-upgrade-u4-'+$env:GITHUB_RUN_ID+'-'+$env:GITHUB_RUN_ATTEMPT)
New-Item -ItemType Directory -Path $tmp|Out-Null
try{
 if(!(Test-Path -LiteralPath $backup -PathType Leaf)){
   $pulled=Join-Path $tmp 'previous-base.apk'
   & $adb -s $serial pull $remote $pulled 2>$null|Out-Null
   if($LASTEXITCODE -ne 0 -or (Hash $pulled) -cne $oldHash){throw 'U4_ROLLBACK_PULL_FAILED'}
   Copy-Item -LiteralPath $pulled -Destination $backup
 }
 if((Hash $backup) -cne $oldHash){throw 'U4_ROLLBACK_HASH_MISMATCH'}
 Write-Output 'U4_PRIOR_APK_BACKUP_VERIFIED'
 $oldCert=Cert $backup
 $newCert=Cert $apk
 $oldVer=Version $backup
 $newVer=Version $apk
 if($oldCert -cne $newCert){throw 'U4_SIGNER_MISMATCH_NO_INSTALL'}
 if($oldVer -ne 300499 -or $newVer -ne $oldVer){throw 'U4_CURSOR_SAME_VERSION_REQUIRED'}
 Write-Output ('U4_VERSION_CODE='+$oldVer+'->'+$newVer)
 Write-Output 'U4_PACKAGE_SIGNER_VERSION_PASS'
 $act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
 if($LASTEXITCODE -ne 0){throw 'U4_ACTIVITY_UNAVAILABLE'}
 if(@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){Write-Output 'U4_HOLD_ACTIVE_PLAYBACK';return}
 if((RemoteHash (BasePath)) -cne $oldHash){throw 'U4_PREINSTALL_DRIFT'}
 Write-Output 'U4_INSTALL_ATTEMPT'
 $install=@(& $adb -s $serial install -r $apk 2>$null)
 $code=$LASTEXITCODE
 if($code -ne 0 -or @($install|Where-Object{([string]$_).Trim() -ceq 'Success'}).Count -ne 1){throw 'U4_INSTALL_RESULT_UNVERIFIED_NO_REPEAT'}
 Write-Output 'U4_ADB_REPLACE_SUCCESS'
 if((RemoteHash (BasePath)) -cne $expected){throw 'U4_POSTINSTALL_SHA_UNVERIFIED_NO_REPEAT'}
 Write-Output ('U4_INSTALLED_APK_SHA256='+$expected)
 Write-Output 'U4_REDMi_UPDATED_EXACT_SHA_NO_DATA_CLEAR'
}finally{
 Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
