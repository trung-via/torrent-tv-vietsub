# Exact accepted merged source: only build and stage the existing ARMv7 debug APK.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'OFFSET30_RUNNER_MISMATCH'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$pin='ff39928ca138e42276f295c0e72d89577e10f81f'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $pin){throw 'OFFSET30_MAIN_DRIFT'}
& git -C $source checkout --detach $pin
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'OFFSET30_CHECKOUT_DRIFT'}
$timeline=Join-Path $source 'poc/p4-auto-sub/P4VoiceoverTimeline.kt'
$text=[IO.File]::ReadAllText($timeline)
if(!$text.Contains('const val MAX_DELAY_MS = 30_000L') -or !$text.Contains('const val DELAY_STEP_MS = 250L')){throw 'OFFSET30_SOURCE_MISMATCH'}
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
$recipe=[IO.File]::ReadAllText($builder)
if(!$recipe.Contains('poc/p2-source/p4_voiceover_overlay.py') -or !$recipe.Contains('poc/omp-direct-browser/apply.py') -or !$recipe.Contains('U3_ARMV7_APK_STAGED_NOT_INSTALLED')){throw 'OFFSET30_CANONICAL_BUILD_MISMATCH'}
Write-Output ('OFFSET30_SOURCE_PIN='+$pin)
& $builder
if(!$?){throw 'OFFSET30_CANONICAL_BUILD_FAILED'}

