# Build-only current P4 signed presentation offset. No TV/Owner install or launch.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'PRESENTATION_RUNNER_MISMATCH'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$pin='920d3ef8823727e5d0c7e1f10526d9dae6da5468'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $pin){throw 'PRESENTATION_MAIN_DRIFT'}
& git -C $source checkout --detach $pin
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'PRESENTATION_CHECKOUT_DRIFT'}
$overlay=[IO.File]::ReadAllText((Join-Path $source 'poc/p2-source/p4_voiceover_overlay.py'))
$timeline=[IO.File]::ReadAllText((Join-Path $source 'poc/p4-auto-sub/P4VoiceoverTimeline.kt'))
if(!$overlay.Contains('TTV-P4-ACTIVATED-V3') -or !$overlay.Contains('X-P4-Presentation-Offset') -or !$timeline.Contains('class PresentationDelay') -or !$timeline.Contains('const val MAX_DELAY_MS = 30_000L')){throw 'PRESENTATION_SOURCE_MISMATCH'}
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
$recipe=[IO.File]::ReadAllText($builder)
if(!$recipe.Contains('poc/p2-source/p4_voiceover_overlay.py') -or !$recipe.Contains('U3_ARMV7_APK_STAGED_NOT_INSTALLED')){throw 'PRESENTATION_CANONICAL_BUILD_MISMATCH'}
Write-Output ('PRESENTATION_SOURCE_PIN='+$pin)
& $builder
if(!$?){throw 'PRESENTATION_CANONICAL_BUILD_FAILED'}
