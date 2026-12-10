# Verify exact candidate source + old archive binding, no Owner task invocation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'AVD18_WRONG_RUNNER'}
$parent=(& git rev-parse HEAD^).Trim()
if($LASTEXITCODE -ne 0 -or $parent -cne '28bc6bc5cfaf26e3ef2ae124ef3197b86cc83806'){throw 'AVD18_CANDIDATE_DRIFT'}
foreach($f in @('hostops/jobs/owner-laptop-ops-dispatch.ps1','hostops/laptop-ops/operations/owner-avd18-sherlock-dialogue-read.ps1')){
 $t=$null;$e=$null
 [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $env:GITHUB_WORKSPACE $f),[ref]$t,[ref]$e)|Out-Null
 if(@($e).Count -ne 0){throw 'AVD18_PARSE_FAILED'}
}
Write-Output 'AVD18_POWERSHELL_PARSE_PASS'
& py -3 -B -m unittest discover -s hostops/laptop-ops -p test_avd18_hash_isolation.py
if($LASTEXITCODE -ne 0){throw 'AVD18_SOURCE_TEST_FAILED'}
$op=Get-Content -LiteralPath 'hostops/laptop-ops/operations/owner-avd18-sherlock-dialogue-read.ps1' -Raw
$pattern="(?ms)^\$python=@'\r?\n(.*?)\r?\n'@"
# Compile only the embedded Python, no import or execution of its body.
$start=$op.IndexOf("`$python=@'")
if($start -lt 0){throw 'AVD18_PYTHON_NOT_FOUND'}
$start=$op.IndexOf([char]10,$start)+1
$end=$op.IndexOf(([string][char]10+"'@"),$start)
if($end -lt $start){throw 'AVD18_PYTHON_NOT_FOUND'}
$py=$op.Substring($start,$end-$start)
$py | & py -3 -I -B -c "import sys; compile(sys.stdin.read(), '<avd18>', 'exec')"
if($LASTEXITCODE -ne 0){throw 'AVD18_PYTHON_PARSE_FAILED'}
Write-Output 'AVD18_EMBEDDED_PYTHON_PARSE_PASS'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$r=Get-Content -LiteralPath (Join-Path $sp 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($q.source_commit -cne '37cca35e82902f129087f10159d91e2dded2959f' -or $r.nonce -cne 'NONE' -or $r.result -cne 'FAILED_NO_RETRY'){throw 'AVD18_PRIOR_STATE_DRIFT'}
$old=Join-Path $sp 'History\request-19dcaaab9957412ab8f0e2a910a1ddf0.json'
if((Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash -cne $q.manifest_sha256){throw 'AVD18_ARCHIVE_HASH_NOT_EQUAL'}
Write-Output 'AVD18_ARCHIVE_HASH_COLLISION_CONFIRMED'
Write-Output 'AVD18_SOURCE_AND_READ_ONLY_CHECK_PASS'
