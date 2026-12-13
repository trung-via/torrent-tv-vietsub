# PR315 exact candidate, build only using existing U2/U3 builder. No install or provider.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'PR315_BUILD_CONTEXT'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$expected='4b0f02e60c666fd452ed9c6c17d98bba1e96e13c'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/candidate/g1-rst-history-isolation
if($LASTEXITCODE -ne 0){throw 'PR315_FETCH_FAILED'}
$actual=(& git -C $source rev-parse FETCH_HEAD|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $actual -cne $expected){throw 'PR315_HEAD_DRIFT'}
& git -C $source checkout --detach $expected
if($LASTEXITCODE -ne 0){throw 'PR315_CHECKOUT_FAILED'}
$actual=(& git -C $source rev-parse HEAD|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $actual -cne $expected){throw 'PR315_SOURCE_DRIFT'}
Write-Output ('PR315_EXACT_CANDIDATE='+$actual)
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
& $builder
if(!$? -or $LASTEXITCODE -ne 0){throw 'PR315_BUILD_FAILED'}
Write-Output 'PR315_BUILD_ONLY_PASS'
