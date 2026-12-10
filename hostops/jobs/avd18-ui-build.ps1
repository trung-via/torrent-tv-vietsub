# AVD18 UI: stage exact merged source, no TV or Owner mutation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'AVD14_RUNNER_MISMATCH'}
$candidate='ae8131d67ad31bc7a6649baa486e65a36fb186a0'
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
if(Test-Path -LiteralPath $stage){throw 'AVD14_PRIOR_STAGE_RECONCILE_NO_REBUILD'}
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
& $builder
if(!$? -or $LASTEXITCODE -ne 0){throw 'AVD14_BUILD_FAILED'}
Write-Output 'AVD14_BUILD_PASS'
$apk=Join-Path $stage 'app-armeabi-v7a-sideload-debug.apk'
$meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt')
$shas=@($meta|Where-Object{$_ -cmatch '^sha256=[a-f0-9]{64}$'})
if($shas.Count -ne 1){throw 'AVD14_STAGE_SHA_INVALID'}
$sha=$shas[0].Substring(7)
foreach($line in @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=92e3122880b9b7c0dd16224e001a03e837996393','submodule_commit=54ad1a13a398edfe324be1d4956424272df90d00','variant=app-armeabi-v7a-sideload-debug.apk',('run_id='+$env:GITHUB_RUN_ID),'real_lan_tested=no',('sha256='+$sha),'device_installed=no')){
    if($meta -cnotcontains $line){throw 'AVD14_STAGE_RECEIPT_DRIFT'}
}
if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'AVD14_APK_DRIFT'}
Write-Output 'FLOW3_DUAL_STAGED_APK_SHA256_PASS'
Write-Output ('AVD18_STAGED_APK_SHA256='+$sha)
Write-Output 'AVD18_BUILD_ONLY_COMPLETE'
