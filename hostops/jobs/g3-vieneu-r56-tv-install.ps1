# G3 approved personal-device upgrade; reuse existing Flow3 APK preflight and in-place install.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'G3_RUNNER_MISMATCH'}
$cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
$candidate='e0b41f239752f1f70fb41b084b890c560cdf1cd8'
$sha='b6c0b2ef68d08c612365c6d92aff4c7764df87ec8f1f15c9d20ce87200a066dd'
$stage=Join-Path $cache ('omp-upgrade-staged\'+$candidate)
$apk=Join-Path $stage 'app-armeabi-v7a-sideload-debug.apk'
$meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt')
foreach($line in @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=92e3122880b9b7c0dd16224e001a03e837996393','submodule_commit=54ad1a13a398edfe324be1d4956424272df90d00','variant=app-armeabi-v7a-sideload-debug.apk',('sha256='+$sha),'run_id=47609792928','device_installed=no')){
    if($meta -cnotcontains $line){throw 'G3_STAGE_RECEIPT_DRIFT'}
}
if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'G3_STAGED_APK_DRIFT'}
Write-Output 'G3_STAGED_APK_SHA256_PASS'
# Check the exact completed Owner maintenance receipt before TV mutation.
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$rr=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($req.source_commit -cne '68dc4ddf5e65a3640cde0ee0e25a7d3a665a31ff' -or $rr.source_commit -cne '68dc4ddf5e65a3640cde0ee0e25a7d3a665a31ff' -or $rr.operation -cne 'owner-g1-rca-install' -or $rr.result -cne 'SUCCESS' -or $rr.nonce -cne $req.nonce){throw 'G3_OWNER_RECEIPT_DRIFT'}
$v=Get-Content -LiteralPath (Join-Path $spool ('Receipts\g1-rca-install-'+$req.nonce+'.json')) -Raw|ConvertFrom-Json
if($v.schema -cne 'TTV-G1-RCA-OWNER-INSTALL-V1' -or $v.nonce -cne $req.nonce -or $v.source -cne 'e0b41f239752f1f70fb41b084b890c560cdf1cd8' -or $v.result -cne 'INSTALLED_OWNER_READY' -or [int]$v.count -ne 2 -or $v.phase -cne 'START' -or [long]$v.new_pid -le 0 -or [long]$v.new_pid -eq [long]$v.old_pid){throw 'G3_OWNER_NOT_READY'}
if([string](Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\').State -cne 'Running'){throw 'G3_OWNER_TASK_NOT_RUNNING'}
Write-Output 'AVD06_OWNER_RECEIPT_PASS_MODULES_2_OF_2_PID_CHANGED_NO_REPLAY'
$nonce=$req.nonce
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
        $currentHash=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
        if($LASTEXITCODE -ne 0 -or $currentHash -notmatch '^([a-fA-F0-9]{64})\s'){throw 'G3_TV_READBACK_HASH'}
        $currentSha=$Matches[1].ToLowerInvariant()
        if($currentSha -ceq $sha){Write-Output 'G3_TV_ALREADY_INSTALLED_HASH_PASS';return}
        if($playing){Write-Output 'AVD06_HUMAN_AUTHORIZED_CLOSE_AFTER_PREFLIGHT'}
        # Retain actual old base APK privately for rollback, no device writes.
        $rollback=Join-Path $cache ('g3-vieneu-rollback\'+$nonce)
        if(Test-Path -LiteralPath (Join-Path $rollback 'install-intent.json')){throw 'G3_PRIOR_INSTALL_RECONCILE'}
        $old=Join-Path $rollback 'previous-base.apk'
        # One new rollback backup for this exact deployment; reuse only if hash matches.
        if($currentSha -cne '8f4c5ddf6a042b2b9b43ce9cf65e72a4f4130d481fc596eebdd35ae51bfca2a8'){throw 'AVD_INSTALLED_BASELINE_DRIFT'}
        if(!(Test-Path -LiteralPath $old -PathType Leaf)){
            New-Item -ItemType Directory -Path $rollback -Force|Out-Null
            & $adb -s $serial pull $remote $old 2>$null|Out-Null
            if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $old -PathType Leaf)){throw 'SF_R1_BACKUP_FAILED'}
        }
        $oldsha=(Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant()
        if($oldsha -cne $currentSha){throw 'G3_TV_BACKUP_HASH_MISMATCH'}
        $tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($tool.Count -ne 1){throw 'FLOW3_DUAL_SDK_TOOLS'}
        $signer=Join-Path $tool[0].FullName 'apksigner.bat'
        $aapt=Join-Path $tool[0].FullName 'aapt2.exe'
        $jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($jdk.Count -ne 1){throw 'FLOW3_DUAL_JAVA'}
        $env:JAVA_HOME=$jdk[0].FullName
        function VerifyApk([string]$file){
            & $signer verify $file 2>$null|Out-Null
            if($LASTEXITCODE -ne 0){throw 'G3_APK_SIGNATURE_INVALID'}
        }
        function Version([string]$file){
            $lines=@(& $aapt dump badging $file 2>$null)
            if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_BADGING'}
            $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
            if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'FLOW3_DUAL_APK_PACKAGE'}
            return [long]$Matches[1]
        }
        VerifyApk $old;VerifyApk $apk
        $oldver=Version $old;$newver=Version $apk

if($newver -lt $oldver){Write-Output 'G3_TV_HOLD_VERSION_DOWNGRADE';return}
Write-Output 'G3_TV_PREFLIGHT_PASS_ARM32_SIGNATURE_VALID_VERSION_ROLLBACK'
# Android PackageManager enforces signer compatibility on install -r; no uninstall or downgrade bypass.
# One-shot Human authorization to close this exact package for this APK only.
# All staged/Owner/device/rollback/signature checks have passed; no app data clear.
& $adb -s $serial shell am force-stop $pkg 2>$null | Out-Null
if($LASTEXITCODE -ne 0){throw 'AVD06_TV_CLOSE_FAILED'}
Start-Sleep -Milliseconds 700
$remaining=((& $adb -s $serial shell pidof $pkg 2>$null)|Out-String).Trim()
if($remaining){throw 'AVD06_TV_CLOSE_PROCESS_REMAINS'}
Write-Output 'AVD06_TV_APP_CLOSED_HUMAN_AUTHORIZED'
# Recheck playback and base hash immediately before a single in-place replacement.
$act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
if($LASTEXITCODE -ne 0){throw 'G3_TV_ACTIVITY_RECHECK'}
if(@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){Write-Output 'G3_TV_HOLD_ACTIVE_PLAYBACK';return}
$hash=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $hash -notmatch '^([a-fA-F0-9]{64})\s' -or $Matches[1].ToLowerInvariant() -cne $oldsha){throw 'G3_TV_OLD_APK_DRIFT'}
$intent=Join-Path $rollback 'install-intent.json'
$bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-G3-TV-INSTALL-INTENT-V1';owner_nonce=$nonce;candidate=$candidate;old_sha256=$oldsha;new_sha256=$sha;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress))
$fs=[IO.File]::Open($intent,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
$result=@(& $adb -s $serial install -r $apk 2>&1)
if($LASTEXITCODE -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){Write-Output 'G3_TV_INSTALL_UNCERTAIN_NO_REPLAY';return}
$paths=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'G3_TV_READBACK_PACKAGE'}
$remote=$Matches[1]
$hash=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $hash -notmatch '^([a-fA-F0-9]{64})\s' -or $Matches[1].ToLowerInvariant() -cne $sha){throw 'G3_TV_READBACK_HASH'}
[IO.File]::WriteAllText((Join-Path $rollback 'installed.json'),(@{schema='TTV-G3-TV-INSTALLED-V1';owner_nonce=$nonce;sha256=$sha;data_clear=$false;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G3_TV_INSTALLED_SHA256='+$sha)
Write-Output 'G3_TV_INSTALL_PASS_HASH_DATA_PRESERVED'
