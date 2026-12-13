# PR318 exact merged R2 build, staging only; no device install or provider.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment'){throw 'PR318_BUILD_CONTEXT'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$expected='0d507c0411e973ba69d769c47f4865da79d24185'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $expected){throw 'PR318_MAIN_DRIFT'}
& git -C $source checkout --detach $expected
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $expected){throw 'PR318_SOURCE_DRIFT'}
Write-Output ('PR318_EXACT_MERGED_MAIN='+$expected)
& (Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1')
if(!$? -or $LASTEXITCODE -ne 0){throw 'PR318_BUILD_FAILED'}
Write-Output 'PR318_BUILD_ONLY_PASS'
