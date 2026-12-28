# Exact accepted merged source: only build and stage the existing ARMv7 debug APK.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'OFFSET20_RUNNER_MISMATCH'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$pin='8340a0462c0cb3acf00a96b7952c68c1052beee8'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $pin){throw 'OFFSET20_MAIN_DRIFT'}
& git -C $source checkout --detach $pin
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'OFFSET20_CHECKOUT_DRIFT'}
$timeline=Join-Path $source 'poc/p4-auto-sub/P4VoiceoverTimeline.kt'
$text=[IO.File]::ReadAllText($timeline)
if(!$text.Contains('const val MAX_DELAY_MS = 20_000L') -or !$text.Contains('const val DELAY_STEP_MS = 250L')){throw 'OFFSET20_SOURCE_MISMATCH'}
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
$recipe=[IO.File]::ReadAllText($builder)
if(!$recipe.Contains('poc/p2-source/p4_voiceover_overlay.py') -or !$recipe.Contains('poc/omp-direct-browser/apply.py') -or !$recipe.Contains('U3_ARMV7_APK_STAGED_NOT_INSTALLED')){throw 'OFFSET20_CANONICAL_BUILD_MISMATCH'}
Write-Output ('OFFSET20_SOURCE_PIN='+$pin)
& $builder
if(!$?){throw 'OFFSET20_CANONICAL_BUILD_FAILED'}
