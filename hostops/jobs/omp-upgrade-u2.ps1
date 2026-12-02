# One disposable source composition for U2. No APK build, install, provider, or TV operation.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'U2_RUNNER_MISMATCH'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$pin='92e3122880b9b7c0dd16224e001a03e837996393'
$player='54ad1a13a398edfe324be1d4956424272df90d00'
$prior='a6bd7882054b2d942809502c34c25c5b9c682cd1'
$dir=Join-Path $env:RUNNER_TEMP ('omp-upgrade-u2-'+$env:GITHUB_RUN_ID+'-'+$env:GITHUB_RUN_ATTEMPT)
$omp=Join-Path $dir 'p1-g1-prod-0304'
$hist=Join-Path $dir 'baseline'
$env:GIT_TERMINAL_PROMPT='0'
New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
$stage='FETCH'
try{
 & git -c core.longpaths=true -c credential.helper= clone --quiet --depth 1 --branch v0.30.4 --no-checkout https://github.com/spacesarmat/omp.git $omp
 if($LASTEXITCODE -ne 0){throw 'U2_OMP_FETCH_FAILED'}
 & git -C $omp -c core.longpaths=true checkout --quiet --detach $pin
 if($LASTEXITCODE -ne 0 -or ((& git -C $omp rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'U2_OMP_PIN_FAILED'}
 & git -C $omp -c core.longpaths=true -c credential.helper= submodule update --init --recursive --depth 1
 if($LASTEXITCODE -ne 0 -or ((& git -C (Join-Path $omp 'android/vendor/2160player') rev-parse HEAD)|Out-String).Trim() -cne $player){throw 'U2_PLAYER_PIN_FAILED'}
 Write-Output 'U2_UPSTREAM_PINS_PASS'
 New-Item -ItemType Directory -Path $hist|Out-Null
 & git -C $hist init --quiet
 if($LASTEXITCODE -ne 0){throw 'U2_HISTORY_INIT_FAILED'}
 & git -C $hist -c credential.helper= fetch --quiet --depth 1 --no-tags https://github.com/trung-via/torrent-tv-vietsub.git $prior
 if($LASTEXITCODE -ne 0 -or ((& git -C $hist rev-parse FETCH_HEAD)|Out-String).Trim() -cne $prior){throw 'U2_HISTORY_FETCH_FAILED'}
 & git -C $hist checkout --quiet $prior -- poc/g2-refresh poc/p4-auto-sub
 if($LASTEXITCODE -ne 0){throw 'U2_HISTORY_OVERLAY_READ_FAILED'}
 Write-Output 'U2_HISTORICAL_OVERLAYS_PINNED'
 $stage='G1'
 & (Join-Path $source 'poc/g1-prod/apply.ps1') -OmpRoot $omp -AppRepoRoot $source
 if(!$?){throw 'U2_G1_APPLY_FAILED'}
 & (Join-Path $source 'poc/g1-prod/verify.ps1') -OmpRoot $omp
 if(!$?){throw 'U2_G1_VERIFY_FAILED'}
 Write-Output 'U2_G1_COMPOSE_PASS'
 $stage='G2'
 & py -3 -B (Join-Path $hist 'poc/g2-refresh/apply.py') --omp-root $omp --apply
 if($LASTEXITCODE -ne 0){throw 'U2_G2_COMPOSE_FAILED'}
 Write-Output 'U2_G2_COMPOSE_PASS'
 $stage='P4'
 & py -3 -B (Join-Path $hist 'poc/p4-auto-sub/apply.py') --omp-root $omp --apply
 if($LASTEXITCODE -ne 0){throw 'U2_P4_COMPOSE_FAILED'}
 Write-Output 'U2_P4_COMPOSE_PASS'
 $stage='P3'
 & py -3 -B (Join-Path $hist 'poc/p4-auto-sub/p3_activity_patch.py') --source-root $omp --apply
 if($LASTEXITCODE -ne 0){throw 'U2_P3_COMPOSE_FAILED'}
 Write-Output 'U2_P3_COMPOSE_PASS'
 $stage='FLOW3'
 & py -3 -B (Join-Path $source 'poc/p2-source/flow3_dual_overlay.py') --source-root $omp --mode tv --apply
 if($LASTEXITCODE -ne 0){throw 'U2_FLOW3_COMPOSE_FAILED'}
 Write-Output 'U2_FLOW3_COMPOSE_PASS'
 $stage='DIFF'
 & git -C $omp diff --check
 if($LASTEXITCODE -ne 0){throw 'U2_DIFF_CHECK_FAILED'}
 Write-Output 'U2_COMPOSED_SOURCE_PASS_NOT_ANDROID_BUILD'
} catch {
 Write-Output ('U2_FAILED_STAGE='+$stage)
 throw
} finally {
 if(Test-Path -LiteralPath $dir -PathType Container){Remove-Item -LiteralPath $dir -Recurse -Force}
}
