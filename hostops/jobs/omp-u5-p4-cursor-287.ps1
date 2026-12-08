# One scoped build for PR #287; reuse the exact candidate's existing U5 build.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'PR287_BUILD_CONTEXT'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$expected='bd9fc9963f87a40ba3b7e18a7ac6191ca2aabfa5'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/audit/unified-true-flat-20261208
if($LASTEXITCODE -ne 0){throw 'PR287_FETCH_FAILED'}
$actual=(& git -C $source rev-parse FETCH_HEAD|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $actual -cne $expected){throw 'PR287_HEAD_DRIFT'}
& git -C $source checkout --detach $expected
if($LASTEXITCODE -ne 0){throw 'PR287_CHECKOUT_FAILED'}
$actual=(& git -C $source rev-parse HEAD|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $actual -cne $expected){throw 'PR287_SOURCE_DRIFT'}
Write-Output ('PR287_EXACT_CANDIDATE='+$actual)
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
& $builder
if(!$? -or $LASTEXITCODE -ne 0){throw 'PR287_BUILD_FAILED'}
Write-Output 'PR287_BUILD_ONLY_PASS'
