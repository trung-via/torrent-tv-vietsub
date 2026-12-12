# S05_R5: run the existing canonical merged builder, not a copied old recipe.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'S05_R5_RUNNER_MISMATCH'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$pin='bb6c4ede916a033dc01cc77bf5b64c9d4ac36167'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $pin){throw 'S05_R5_MAIN_DRIFT'}
& git -C $source checkout --detach $pin
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'S05_R5_CHECKOUT_DRIFT'}
Write-Output ('S05_R5_SOURCE_PIN='+$pin)
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
$recipe=[IO.File]::ReadAllText($builder)
if(!$recipe.Contains('poc/omp-direct-browser/apply.py') -or !$recipe.Contains('OmpDirectBrowserTest')){throw 'S05_R5_S05_MISSING_FROM_CANONICAL_BUILD'}
& $builder
if(!$?){throw 'S05_R5_CANONICAL_BUILD_FAILED'}
