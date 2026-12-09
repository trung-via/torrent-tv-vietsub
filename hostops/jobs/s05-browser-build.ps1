# One scoped build for PR #295; reuse the exact candidate's existing U5 build.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'S05_BUILD_CONTEXT'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$expected='33f7c01f0ed161f989142fe95cee99d5fd49c8fa'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/brain/s05-current-main-20261209
if($LASTEXITCODE -ne 0){throw 'S05_FETCH_FAILED'}
$actual=(& git -C $source rev-parse FETCH_HEAD|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $actual -cne $expected){throw 'S05_HEAD_DRIFT'}
& git -C $source checkout --detach $expected
if($LASTEXITCODE -ne 0){throw 'S05_CHECKOUT_FAILED'}
$actual=(& git -C $source rev-parse HEAD|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $actual -cne $expected){throw 'S05_SOURCE_DRIFT'}
Write-Output ('S05_EXACT_CANDIDATE='+$actual)
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
& $builder
if(!$? -or $LASTEXITCODE -ne 0){throw 'S05_BUILD_FAILED'}
Write-Output 'S05_BUILD_ONLY_PASS'
