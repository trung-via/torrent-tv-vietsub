# AVD19 four named voices: install exact staged APK from 48904601421; no rebuild.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'AVD14_RUNNER_MISMATCH'}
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
$candidate='6008c7c1952bf59f454132068fd8441f09acafea'
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
# Owner pairing recovery receipt #48377365029: R04_TV_PAIR_LOCAL_IMPORT_P3_FRESH. Preserve playback and data.
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $candidate){throw 'AVD14_MAIN_DRIFT'}
& git -C $source checkout --detach $candidate
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $candidate){throw 'AVD14_CHECKOUT_DRIFT'}
Write-Output ('AVD14_EXACT_MAIN='+$candidate)
# Reuse the existing builder on exact main (includes the new P3 V3 overlay).
$cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
$stage=Join-Path $cache ('omp-upgrade-staged\'+$candidate)
if(!(Test-Path -LiteralPath $stage -PathType Container)){throw 'AVD18_PRIOR_STAGE_MISSING_NO_REBUILD'}
Write-Output 'AVD19_REUSE_STAGED_APK_NO_REBUILD'
$apk=Join-Path $stage 'app-armeabi-v7a-sideload-debug.apk'
$meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt')
$shas=@($meta|Where-Object{$_ -cmatch '^sha256=[a-f0-9]{64}$'})
if($shas.Count -ne 1){throw 'AVD14_STAGE_SHA_INVALID'}
$sha=$shas[0].Substring(7)
if($sha -cne 'b98c0362c349ee40ba98c049e78dfbe4a27700d05d52e1d79b56e8a5a469e056'){throw 'AVD18_PRIOR_STAGE_HASH_DRIFT'}
foreach($line in @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=92e3122880b9b7c0dd16224e001a03e837996393','submodule_commit=54ad1a13a398edfe324be1d4956424272df90d00','variant=app-armeabi-v7a-sideload-debug.apk','run_id=48904601421','real_lan_tested=no',('sha256='+$sha),'device_installed=no')){
    if($meta -cnotcontains $line){throw 'AVD14_STAGE_RECEIPT_DRIFT'}
}
if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'AVD14_APK_DRIFT'}
Write-Output 'FLOW3_DUAL_STAGED_APK_SHA256_PASS'
# Bind the existing completed Owner maintenance receipt, not a new restart.
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$rr=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($req.source_commit -cne 'b4aa94678ddec3ba8fcaf52097dc4088ce4bc651' -or $rr.source_commit -cne $req.source_commit -or $req.nonce -cnotmatch '^[a-f0-9]{32}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$devices=@(& $adb devices 2>$null)
$auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
$adbExit=$LASTEXITCODE
$offline=@($devices|Where-Object{$_ -match '^\S+\s+offline(\s|$)'}).Count
$unauthorized=@($devices|Where-Object{$_ -match '^\S+\s+unauthorized(\s|$)'}).Count
Write-Output ('AVD19_ADB_STATUS exit='+$adbExit+' ready='+$auth.Count+' offline='+$offline+' unauthorized='+$unauthorized)
if($adbExit -ne 0 -or $auth.Count -ne 1 -or $offline -or $unauthorized){Write-Output 'FLOW3_DUAL_TV_HOLD_ADB_UNAVAILABLE';return}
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
if($LASTEXITCODE -ne 0 -or $installedRemoteHash -notmatch '^([a-fA-F0-9]{64})\s'){throw 'AVD14_OLD_APK_HASH_UNAVAILABLE'}
$currentSha=$Matches[1].ToLowerInvariant()
if($currentSha -ceq $sha){Write-Output 'AVD14_TV_ALREADY_TARGET_NO_REINSTALL';return}
if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
if($currentSha -cne '3c6f8e2dce066f93593e92a7bf3da1fa422a8a19524120a36a1406fc36d0e5fe'){throw 'AVD19_INSTALLED_BASELINE_DRIFT'}
if(Test-Path -LiteralPath $rollback){throw 'AVD14_PRIOR_ROLLBACK_OR_INTENT_RECONCILE'}
New-Item -ItemType Directory -Path $rollback -ErrorAction Stop|Out-Null
$old=Join-Path $rollback 'previous-base.apk'
& $adb -s $serial pull $remote $old 2>$null|Out-Null
if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $old -PathType Leaf)){throw 'FLOW3_DUAL_TV_OLD_APK_READ'}
$oldsha=(Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant()
if($oldsha -cne $currentSha){throw 'AVD14_OLD_APK_CHANGED_DURING_BACKUP'}
$tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
if($tool.Count -ne 1){throw 'FLOW3_DUAL_SDK_TOOLS'}
$signer=Join-Path $tool[0].FullName 'apksigner.bat'
$aapt=Join-Path $tool[0].FullName 'aapt2.exe'
$jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
if($jdk.Count -ne 1){throw 'FLOW3_DUAL_JAVA'}
$env:JAVA_HOME=$jdk[0].FullName
function VerifySignerPair {
    # The selected SDK ships the verifier used by apksigner itself. Do not parse
    # its human-facing signer labels; verify all supported schemes and the TV API.
    $jar=Join-Path $tool[0].FullName 'lib\apksigner.jar'
    $java=Join-Path $env:JAVA_HOME 'bin\java.exe'
    if(!(Test-Path -LiteralPath $jar -PathType Leaf) -or !(Test-Path -LiteralPath $java -PathType Leaf)){throw 'AVD14_APKSIG_SDK_UNAVAILABLE'}
    $apiText=((& $adb -s $serial shell getprop ro.build.version.sdk 2>$null)|Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $apiText -cnotmatch '^[1-9][0-9]{0,2}$'){throw 'AVD14_TV_API_UNAVAILABLE'}
    $api=[int]$apiText
    Write-Output ('AVD14_TV_API='+$api) | Out-Host
    $javaSource=@'
import com.android.apksig.ApkVerifier;
import java.io.File;
import java.security.cert.X509Certificate;
import java.util.List;
import java.util.Arrays;
class TtvVerify {
    private static byte[] verify(File apk, int api) throws Exception {
        ApkVerifier.Result full = new ApkVerifier.Builder(apk).build().verify();
        if (!full.isVerified() || full.getSignerCertificates().size() != 1) {
            throw new IllegalStateException("FULL_SIGNATURE_OR_SIGNER_COUNT");
        }
        ApkVerifier.Result target = new ApkVerifier.Builder(apk)
            .setMinCheckedPlatformVersion(api)
            .setMaxCheckedPlatformVersion(api)
            .build().verify();
        List<X509Certificate> certs = target.getSignerCertificates();
        if (!target.isVerified() || certs.size() != 1) {
            throw new IllegalStateException("TARGET_SIGNATURE_OR_SIGNER_COUNT");
        }
        return certs.get(0).getEncoded();
    }
    public static void main(String[] args) throws Exception {
        int api = Integer.parseInt(args[2]);
        byte[] oldCert = verify(new File(args[0]), api);
        System.out.println("AVD14_APKSIG_OLD_VERIFIED");
        byte[] newCert = verify(new File(args[1]), api);
        System.out.println("AVD14_APKSIG_NEW_VERIFIED");
        System.out.println(Arrays.equals(oldCert,newCert)
            ? "AVD14_APKSIG_CERT_MATCH" : "AVD14_APKSIG_CERT_MISMATCH");
    }
}
'@
    $temp=Join-Path $env:RUNNER_TEMP ('TtvVerify-'+$nonce+'.java')
    try {
        [IO.File]::WriteAllText($temp,$javaSource,[Text.UTF8Encoding]::new($false))
        $result=@(& $java --class-path $jar $temp $old $apk $api 2>&1)
        $exit=$LASTEXITCODE
        Write-Output ('AVD14_APKSIG_EXIT='+$exit) | Out-Host
        $codes=@($result|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -cmatch '^AVD14_APKSIG_(OLD_VERIFIED|NEW_VERIFIED|CERT_MATCH|CERT_MISMATCH)$'})
        foreach($code in $codes){Write-Output $code | Out-Host}
        if($exit -ne 0 -or $codes.Count -ne 3 -or $codes[0] -cne 'AVD14_APKSIG_OLD_VERIFIED' -or $codes[1] -cne 'AVD14_APKSIG_NEW_VERIFIED' -or $codes[2] -cnotin @('AVD14_APKSIG_CERT_MATCH','AVD14_APKSIG_CERT_MISMATCH')){
            $known=@($result|ForEach-Object{[string]$_}|Where-Object{$_ -match 'FULL_SIGNATURE_OR_SIGNER_COUNT|TARGET_SIGNATURE_OR_SIGNER_COUNT|error:|Exception'})
            Write-Output ('AVD14_APKSIG_DIAGNOSTIC_LINES='+$known.Count) | Out-Host
            throw 'AVD14_APKSIG_VERIFY_UNAVAILABLE'
        }
        return ($codes[2] -ceq 'AVD14_APKSIG_CERT_MATCH')
    }finally{
        if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force}
    }
}
function Version([string]$file){
    $lines=@(& $aapt dump badging $file 2>$null)
    if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_BADGING'}
    $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
    if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'FLOW3_DUAL_APK_PACKAGE'}
    return [long]$Matches[1]
}
$signerMatch=VerifySignerPair
$oldver=Version $old;$newver=Version $apk
$proof=@{schema='TTV-FLOW3-DUAL-TV-PREFLIGHT-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;old_sha256=$oldsha;old_version=$oldver;new_version=$newver;signer_match=$signerMatch;player_foreground=$playing;observed_utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
[IO.File]::WriteAllText((Join-Path $rollback 'preflight.json'),($proof|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
if(!$signerMatch){Write-Output 'FLOW3_DUAL_TV_HOLD_SIGNER_MISMATCH';return}
if($newver -lt $oldver){Write-Output 'FLOW3_DUAL_TV_HOLD_VERSION_DOWNGRADE';return}
if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_PASS_ARM32_SIGNER_VERSION_ROLLBACK'

# Recheck same paired device/old bytes and idle player immediately before install.
$device=Flow3DualTvRead $oldsha
if($device -cne $serial){throw 'AVD14_TV_DEVICE_DRIFT'}
if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'AVD14_STAGE_DRIFT'}
$intent=Join-Path $rollback 'install-intent.json'
$bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-FLOW3-DUAL-INSTALL-INTENT-V1';nonce=$nonce;candidate=$candidate;old_sha256=$oldsha;new_sha256=$sha;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress))
$fs=[IO.File]::Open($intent,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
# One in-place update; no uninstall, clear data, launch or wake.
$result=@(& $adb -s $device install -r $apk 2>&1)
$exitCode=$LASTEXITCODE
if($exitCode -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){Write-Output 'AVD14_TV_INSTALL_UNCERTAIN_NO_REPLAY';throw 'AVD14_INSTALL_UNCERTAIN'}
$verified=Flow3DualTvRead $sha
if($verified -cne $serial){throw 'AVD14_TV_READBACK_DEVICE'}
[IO.File]::WriteAllText((Join-Path $rollback 'installed.json'),(@{schema='TTV-FLOW3-DUAL-INSTALLED-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;data_clear=$false;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('AVD14_TV_INSTALLED_SHA256='+$sha)
Write-Output ('AVD14_TV_ROLLBACK_SHA256='+$oldsha)
Write-Output 'AVD14_TV_INSTALL_PASS_HASH_DATA_PRESERVED'
 -or $rr.nonce -cne $req.nonce -or $rr.operation -cne 'owner-g1-rca-install' -or $rr.result -cne 'SUCCESS'){throw 'AVD19_OWNER_RECEIPT_DRIFT'}
$v=Get-Content -LiteralPath (Join-Path $spool ('Receipts\g1-rca-install-'+$req.nonce+'.json')) -Raw|ConvertFrom-Json
if($v.schema -cne 'TTV-G1-RCA-OWNER-INSTALL-V1' -or $v.nonce -cne $req.nonce -or $v.source -cne 'd8d457d70a81100b76e89ef9df28a7c75fddc0d0' -or $v.result -cne 'INSTALLED_OWNER_READY' -or [int]$v.count -ne 3 -or [int]$v.avd19_profile_count -ne 3 -or $v.phase -cne 'START' -or [long]$v.new_pid -le 0 -or [long]$v.new_pid -eq [long]$v.old_pid -or $v.inflight_preserved -ne $true){throw 'AVD19_OWNER_NOT_READY'}
if([string](Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\').State -cne 'Running'){throw 'AVD19_OWNER_TASK_NOT_RUNNING'}
Write-Output 'AVD19_OWNER_RECEIPT_PASS_3_MODULES_3_PROFILES'

$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$devices=@(& $adb devices 2>$null)
$auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
$adbExit=$LASTEXITCODE
$offline=@($devices|Where-Object{$_ -match '^\S+\s+offline(\s|$)'}).Count
$unauthorized=@($devices|Where-Object{$_ -match '^\S+\s+unauthorized(\s|$)'}).Count
Write-Output ('AVD19_ADB_STATUS exit='+$adbExit+' ready='+$auth.Count+' offline='+$offline+' unauthorized='+$unauthorized)
if($adbExit -ne 0 -or $auth.Count -ne 1 -or $offline -or $unauthorized){Write-Output 'FLOW3_DUAL_TV_HOLD_ADB_UNAVAILABLE';return}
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
if($LASTEXITCODE -ne 0 -or $installedRemoteHash -notmatch '^([a-fA-F0-9]{64})\s'){throw 'AVD14_OLD_APK_HASH_UNAVAILABLE'}
$currentSha=$Matches[1].ToLowerInvariant()
if($currentSha -ceq $sha){Write-Output 'AVD14_TV_ALREADY_TARGET_NO_REINSTALL';return}
if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
if(Test-Path -LiteralPath $rollback){throw 'AVD14_PRIOR_ROLLBACK_OR_INTENT_RECONCILE'}
New-Item -ItemType Directory -Path $rollback -ErrorAction Stop|Out-Null
$old=Join-Path $rollback 'previous-base.apk'
& $adb -s $serial pull $remote $old 2>$null|Out-Null
if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $old -PathType Leaf)){throw 'FLOW3_DUAL_TV_OLD_APK_READ'}
$oldsha=(Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant()
if($oldsha -cne $currentSha){throw 'AVD14_OLD_APK_CHANGED_DURING_BACKUP'}
$tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
if($tool.Count -ne 1){throw 'FLOW3_DUAL_SDK_TOOLS'}
$signer=Join-Path $tool[0].FullName 'apksigner.bat'
$aapt=Join-Path $tool[0].FullName 'aapt2.exe'
$jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
if($jdk.Count -ne 1){throw 'FLOW3_DUAL_JAVA'}
$env:JAVA_HOME=$jdk[0].FullName
function VerifySignerPair {
    # The selected SDK ships the verifier used by apksigner itself. Do not parse
    # its human-facing signer labels; verify all supported schemes and the TV API.
    $jar=Join-Path $tool[0].FullName 'lib\apksigner.jar'
    $java=Join-Path $env:JAVA_HOME 'bin\java.exe'
    if(!(Test-Path -LiteralPath $jar -PathType Leaf) -or !(Test-Path -LiteralPath $java -PathType Leaf)){throw 'AVD14_APKSIG_SDK_UNAVAILABLE'}
    $apiText=((& $adb -s $serial shell getprop ro.build.version.sdk 2>$null)|Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $apiText -cnotmatch '^[1-9][0-9]{0,2}$'){throw 'AVD14_TV_API_UNAVAILABLE'}
    $api=[int]$apiText
    Write-Output ('AVD14_TV_API='+$api) | Out-Host
    $javaSource=@'
import com.android.apksig.ApkVerifier;
import java.io.File;
import java.security.cert.X509Certificate;
import java.util.List;
import java.util.Arrays;
class TtvVerify {
    private static byte[] verify(File apk, int api) throws Exception {
        ApkVerifier.Result full = new ApkVerifier.Builder(apk).build().verify();
        if (!full.isVerified() || full.getSignerCertificates().size() != 1) {
            throw new IllegalStateException("FULL_SIGNATURE_OR_SIGNER_COUNT");
        }
        ApkVerifier.Result target = new ApkVerifier.Builder(apk)
            .setMinCheckedPlatformVersion(api)
            .setMaxCheckedPlatformVersion(api)
            .build().verify();
        List<X509Certificate> certs = target.getSignerCertificates();
        if (!target.isVerified() || certs.size() != 1) {
            throw new IllegalStateException("TARGET_SIGNATURE_OR_SIGNER_COUNT");
        }
        return certs.get(0).getEncoded();
    }
    public static void main(String[] args) throws Exception {
        int api = Integer.parseInt(args[2]);
        byte[] oldCert = verify(new File(args[0]), api);
        System.out.println("AVD14_APKSIG_OLD_VERIFIED");
        byte[] newCert = verify(new File(args[1]), api);
        System.out.println("AVD14_APKSIG_NEW_VERIFIED");
        System.out.println(Arrays.equals(oldCert,newCert)
            ? "AVD14_APKSIG_CERT_MATCH" : "AVD14_APKSIG_CERT_MISMATCH");
    }
}
'@
    $temp=Join-Path $env:RUNNER_TEMP ('TtvVerify-'+$nonce+'.java')
    try {
        [IO.File]::WriteAllText($temp,$javaSource,[Text.UTF8Encoding]::new($false))
        $result=@(& $java --class-path $jar $temp $old $apk $api 2>&1)
        $exit=$LASTEXITCODE
        Write-Output ('AVD14_APKSIG_EXIT='+$exit) | Out-Host
        $codes=@($result|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -cmatch '^AVD14_APKSIG_(OLD_VERIFIED|NEW_VERIFIED|CERT_MATCH|CERT_MISMATCH)$'})
        foreach($code in $codes){Write-Output $code | Out-Host}
        if($exit -ne 0 -or $codes.Count -ne 3 -or $codes[0] -cne 'AVD14_APKSIG_OLD_VERIFIED' -or $codes[1] -cne 'AVD14_APKSIG_NEW_VERIFIED' -or $codes[2] -cnotin @('AVD14_APKSIG_CERT_MATCH','AVD14_APKSIG_CERT_MISMATCH')){
            $known=@($result|ForEach-Object{[string]$_}|Where-Object{$_ -match 'FULL_SIGNATURE_OR_SIGNER_COUNT|TARGET_SIGNATURE_OR_SIGNER_COUNT|error:|Exception'})
            Write-Output ('AVD14_APKSIG_DIAGNOSTIC_LINES='+$known.Count) | Out-Host
            throw 'AVD14_APKSIG_VERIFY_UNAVAILABLE'
        }
        return ($codes[2] -ceq 'AVD14_APKSIG_CERT_MATCH')
    }finally{
        if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force}
    }
}
function Version([string]$file){
    $lines=@(& $aapt dump badging $file 2>$null)
    if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_BADGING'}
    $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
    if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'FLOW3_DUAL_APK_PACKAGE'}
    return [long]$Matches[1]
}
$signerMatch=VerifySignerPair
$oldver=Version $old;$newver=Version $apk
$proof=@{schema='TTV-FLOW3-DUAL-TV-PREFLIGHT-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;old_sha256=$oldsha;old_version=$oldver;new_version=$newver;signer_match=$signerMatch;player_foreground=$playing;observed_utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
[IO.File]::WriteAllText((Join-Path $rollback 'preflight.json'),($proof|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
if(!$signerMatch){Write-Output 'FLOW3_DUAL_TV_HOLD_SIGNER_MISMATCH';return}
if($newver -lt $oldver){Write-Output 'FLOW3_DUAL_TV_HOLD_VERSION_DOWNGRADE';return}
if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_PASS_ARM32_SIGNER_VERSION_ROLLBACK'

# Recheck same paired device/old bytes and idle player immediately before install.
$device=Flow3DualTvRead $oldsha
if($device -cne $serial){throw 'AVD14_TV_DEVICE_DRIFT'}
if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'AVD14_STAGE_DRIFT'}
$intent=Join-Path $rollback 'install-intent.json'
$bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-FLOW3-DUAL-INSTALL-INTENT-V1';nonce=$nonce;candidate=$candidate;old_sha256=$oldsha;new_sha256=$sha;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress))
$fs=[IO.File]::Open($intent,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
# One in-place update; no uninstall, clear data, launch or wake.
$result=@(& $adb -s $device install -r $apk 2>&1)
$exitCode=$LASTEXITCODE
if($exitCode -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){Write-Output 'AVD14_TV_INSTALL_UNCERTAIN_NO_REPLAY';throw 'AVD14_INSTALL_UNCERTAIN'}
$verified=Flow3DualTvRead $sha
if($verified -cne $serial){throw 'AVD14_TV_READBACK_DEVICE'}
[IO.File]::WriteAllText((Join-Path $rollback 'installed.json'),(@{schema='TTV-FLOW3-DUAL-INSTALLED-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;data_clear=$false;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('AVD14_TV_INSTALLED_SHA256='+$sha)
Write-Output ('AVD14_TV_ROLLBACK_SHA256='+$oldsha)
Write-Output 'AVD14_TV_INSTALL_PASS_HASH_DATA_PRESERVED'
