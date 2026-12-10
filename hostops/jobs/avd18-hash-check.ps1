# Verify exact candidate source + old archive binding, no Owner task invocation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'AVD18_WRONG_RUNNER'}
$pins=[ordered]@{
    'hostops/jobs/owner-laptop-ops-dispatch.ps1'='153f22bbe7affb4b882bec7cba1e2e14fbeb6a9f'
    'hostops/laptop-ops/manifests/current.json'='340fe1f724e25b4f8bb4d93124a1120c0f8979e4'
    'hostops/laptop-ops/operations/owner-avd18-sherlock-dialogue-read.ps1'='c66f659c0373c28e1cefb27fe30cb93edc68c229'
    'hostops/laptop-ops/test_avd18_hash_isolation.py'='e068f9df35cf397b26a6584b05273be8576a6e51'
}
foreach($p in $pins.Keys){
    $actual=(& git rev-parse ('HEAD:'+$p)).Trim()
    if($LASTEXITCODE -ne 0 -or $actual -cne $pins[$p]){throw 'AVD18_CANDIDATE_BLOB_DRIFT'}
}
Write-Output 'AVD18_EXACT_SOURCE_BLOBS_PASS'
foreach($f in @('hostops/jobs/owner-laptop-ops-dispatch.ps1','hostops/laptop-ops/operations/owner-avd18-sherlock-dialogue-read.ps1')){
 $t=$null;$e=$null
 [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $env:GITHUB_WORKSPACE $f),[ref]$t,[ref]$e)|Out-Null
 if(@($e).Count -ne 0){throw 'AVD18_PARSE_FAILED'}
}
Write-Output 'AVD18_POWERSHELL_PARSE_PASS'
& py -3 -B -m unittest discover -s hostops/laptop-ops -p test_avd18_hash_isolation.py
if($LASTEXITCODE -ne 0){throw 'AVD18_SOURCE_TEST_FAILED'}
$op=Get-Content -LiteralPath 'hostops/laptop-ops/operations/owner-avd18-sherlock-dialogue-read.ps1' -Raw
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
