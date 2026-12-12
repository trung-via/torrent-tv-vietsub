# S05_R6: run the existing canonical merged builder, not a copied old recipe.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'S05_R6_RUNNER_MISMATCH'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$pin='1fd7025ae3501a7201358f320dbfc887c8d58b66'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $pin){throw 'S05_R6_MAIN_DRIFT'}
& git -C $source checkout --detach $pin
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'S05_R6_CHECKOUT_DRIFT'}
Write-Output ('S05_R6_SOURCE_PIN='+$pin)
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
$recipe=[IO.File]::ReadAllText($builder)
if(!$recipe.Contains('poc/omp-direct-browser/apply.py') -or !$recipe.Contains('OmpDirectBrowserTest')){throw 'S05_R6_S05_MISSING_FROM_CANONICAL_BUILD'}
& $builder
if(!$?){throw 'S05_R6_CANONICAL_BUILD_FAILED'}
