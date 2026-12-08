# R2: reconcile R1 signer-count HOLD before first install; reuse retained verified backup.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'PR287_RUNNER_MISMATCH'}
$nonce=[Guid]::NewGuid().ToString('N')
function Flow3DualTvRead([string]$requiredHash) {
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'DUAL_TV_ADB'}
    $device=($auth[0] -split '\s+')[0]
    if(((& $adb -s $device shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'DUAL_TV_MODEL'}
    $activity=((& $adb -s $device shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0){throw 'DUAL_TV_ACTIVITY'}
    if(@($activity -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){throw 'DUAL_TV_ACTIVE_PLAYBACK'}
    $paths=@(& $adb -s $device shell pm path com.spacesarmat.omp.test 2>$null|ForEach-Object{([string]$_).Trim()})
    if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'DUAL_TV_PACKAGE'}
    $remote=$Matches[1]
    $hash=((& $adb -s $device shell sha256sum $remote 2>$null)|Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $hash -notmatch '^([a-fA-F0-9]{64})\s' -or $Matches[1].ToLowerInvariant() -cne $requiredHash){throw 'DUAL_TV_INSTALLED_HASH'}
    return $device
}
$candidate='bd9fc9963f87a40ba3b7e18a7ac6191ca2aabfa5'
$sha='9607d79cd9946d7c62bdfe399307d80f134bd52226d2b43e5d454758d407c063'
$cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
$stage=Join-Path $cache ('omp-upgrade-staged\'+$candidate)
$apk=Join-Path $stage 'app-armeabi-v7a-sideload-debug.apk'
$meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt')
foreach($line in @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=92e3122880b9b7c0dd16224e001a03e837996393','submodule_commit=54ad1a13a398edfe324be1d4956424272df90d00','variant=app-armeabi-v7a-sideload-debug.apk','run_id=48076984096','real_lan_tested=no',('sha256='+$sha),'device_installed=no')){
    if($meta -cnotcontains $line){throw 'FLOW3_DUAL_STAGE_RECEIPT_DRIFT'}
}
if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'FLOW3_DUAL_APK_DRIFT'}
Write-Output 'FLOW3_DUAL_STAGED_APK_SHA256_PASS'
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$devices=@(& $adb devices 2>$null)
$auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){Write-Output 'FLOW3_DUAL_TV_HOLD_ADB_UNAVAILABLE';return}
$serial=($auth[0] -split '\s+')[0]
if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'FLOW3_DUAL_TV_MODEL'}
$abi=((& $adb -s $serial shell getprop ro.product.cpu.abilist 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or ($abi -split ',') -cnotcontains 'armeabi-v7a'){throw 'FLOW3_DUAL_TV_ABI'}
$pkg='com.spacesarmat.omp.test'
$act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_TV_ACTIVITY'}
$playing=@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count -gt 0
$paths=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){Write-Output 'FLOW3_DUAL_TV_HOLD_OLD_APK_LAYOUT';return}
$remote=$Matches[1]
# Retain actual old base APK privately for rollback, no device writes.
$rollback=Join-Path $cache ('omp-upgrade-rollback\'+$candidate)
$installedRemoteHash=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $installedRemoteHash -notmatch '^([a-fA-F0-9]{64})\s'){throw 'PR287_OLD_APK_HASH_UNAVAILABLE'}
$currentSha=$Matches[1].ToLowerInvariant()
if($currentSha -ceq $sha){Write-Output 'PR287_TV_ALREADY_TARGET_NO_REINSTALL';return}
if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
# R1 failed before preflight proof/intent, after checking retained backup.
# Do not run a second installation or overwrite the original backup.
if(!(Test-Path -LiteralPath $rollback -PathType Container) -or
    ((Get-Item -LiteralPath $rollback -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'PR287_R1_BACKUP_UNAVAILABLE'}
foreach($name in @('install-intent.json','installed.json','preflight.json')){
    if(Test-Path -LiteralPath (Join-Path $rollback $name)){throw 'PR287_R1_EFFECT_RECONCILE_REQUIRED'}
}
$old=Join-Path $rollback 'previous-base.apk'
if(!(Test-Path -LiteralPath $old -PathType Leaf) -or
    ((Get-Item -LiteralPath $old -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'PR287_R1_BACKUP_INVALID'}
$oldsha=(Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant()
if($oldsha -cne $currentSha){throw 'PR287_OLD_APK_CHANGED_SINCE_R1'}
Write-Output 'PR287_R1_NO_INSTALL_INTENT_BACKUP_HASH_MATCH'
$tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
if($tool.Count -ne 1){throw 'FLOW3_DUAL_SDK_TOOLS'}
$signer=Join-Path $tool[0].FullName 'apksigner.bat'
$aapt=Join-Path $tool[0].FullName 'aapt2.exe'
$jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
if($jdk.Count -ne 1){throw 'FLOW3_DUAL_JAVA'}
$env:JAVA_HOME=$jdk[0].FullName
function Cert([string]$file,[string]$role){
    $lines=@(& $signer verify --verbose --print-certs $file 2>&1)
    $exit=$LASTEXITCODE
    Write-Output -InputObject ('PR287_CERT_VERIFY_EXIT_'+$role+'='+$exit) | Out-Host
    if($exit -ne 0){throw 'FLOW3_DUAL_APK_SIGNATURE'}
    $raw=($lines|ForEach-Object{[string]$_}) -join "`n"
    $counts=[regex]::Matches($raw,'(?im)^[ \t]*Number of signers\s*:\s*(\d+)[ \t]*\r?$')
    $digests=[regex]::Matches($raw,'(?im)^[ \t]*Signer\s+#([1-9]\d*)\s+certificate\s+SHA-?256\s+digest\s*:[ \t]*([a-f0-9]{64}|(?:[a-f0-9]{2}:){31}[a-f0-9]{2})[ \t]*\r?$')
    $allIds=@([regex]::Matches($raw,'(?im)^[ \t]*Signer\s+#([1-9]\d*)\b') | ForEach-Object{$_.Groups[1].Value} | Sort-Object -Unique)
    $values=@($digests|ForEach-Object{$_.Groups[2].Value.Replace(':','').ToLowerInvariant()}|Sort-Object -Unique)
    # Counts only; no subject name, certificate bytes, private paths or CLI text in log.
    Write-Output -InputObject ('PR287_CERT_REPORTED_COUNT_'+$role+'='+$(if($counts.Count -eq 1){$counts[0].Groups[1].Value}else{'UNOBSERVED'})) | Out-Host
    Write-Output -InputObject ('PR287_CERT_DIGEST_LINES_'+$role+'='+$digests.Count) | Out-Host
    Write-Output -InputObject ('PR287_CERT_DISTINCT_IDS_'+$role+'='+$allIds.Count) | Out-Host
    if($counts.Count -ne 1 -or $counts[0].Groups[1].Value -cne '1' -or
       $allIds.Count -ne 1 -or $allIds[0] -cne '1' -or $values.Count -ne 1 -or
       @($digests|Where-Object{$_.Groups[1].Value -cne '1'}).Count){throw 'FLOW3_DUAL_APK_SIGNER_COUNT'}
    return $values[0]
}
function Version([string]$file){
    $lines=@(& $aapt dump badging $file 2>$null)
    if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_BADGING'}
    $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
    if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'FLOW3_DUAL_APK_PACKAGE'}
    return [long]$Matches[1]
}
$oldcert=Cert $old 'OLD';$newcert=Cert $apk 'NEW'
$oldver=Version $old;$newver=Version $apk
$proof=@{schema='TTV-FLOW3-DUAL-TV-PREFLIGHT-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;old_sha256=$oldsha;old_version=$oldver;new_version=$newver;signer_match=($oldcert -ceq $newcert);player_foreground=$playing;observed_utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
[IO.File]::WriteAllText((Join-Path $rollback 'preflight.json'),($proof|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
if($oldcert -cne $newcert){Write-Output 'FLOW3_DUAL_TV_HOLD_SIGNER_MISMATCH';return}
if($newver -lt $oldver){Write-Output 'FLOW3_DUAL_TV_HOLD_VERSION_DOWNGRADE';return}
if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_PASS_ARM32_SIGNER_VERSION_ROLLBACK'

# Recheck same paired device/old bytes and idle player immediately before install.
$device=Flow3DualTvRead $oldsha
if($device -cne $serial){throw 'PR287_TV_DEVICE_DRIFT'}
if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'PR287_STAGE_DRIFT'}
$intent=Join-Path $rollback 'install-intent.json'
$bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-FLOW3-DUAL-INSTALL-INTENT-V1';nonce=$nonce;candidate=$candidate;old_sha256=$oldsha;new_sha256=$sha;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress))
$fs=[IO.File]::Open($intent,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
# One in-place update; no uninstall, clear data, launch or wake.
$result=@(& $adb -s $device install -r $apk 2>&1)
$exitCode=$LASTEXITCODE
if($exitCode -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){Write-Output 'PR287_TV_INSTALL_UNCERTAIN_NO_REPLAY';throw 'PR287_INSTALL_UNCERTAIN'}
$verified=Flow3DualTvRead $sha
if($verified -cne $serial){throw 'PR287_TV_READBACK_DEVICE'}
[IO.File]::WriteAllText((Join-Path $rollback 'installed.json'),(@{schema='TTV-FLOW3-DUAL-INSTALLED-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;data_clear=$false;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('PR287_TV_INSTALLED_SHA256='+$sha)
Write-Output ('PR287_TV_ROLLBACK_SHA256='+$oldsha)
Write-Output 'PR287_TV_INSTALL_PASS_HASH_DATA_PRESERVED'
