# Existing enrolled dispatcher, followed by nonce/commit-bound aggregate readback.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot 'owner-laptop-ops-dispatch.ps1')
$commit=(& git rev-parse HEAD).Trim()
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$r=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$q=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($r.source_commit -cne $commit -or $q.source_commit -cne $commit -or $q.operation -cne 'g1-owner-session-benchmark' -or $r.nonce -cne $q.nonce -or $q.nonce -cnotmatch '^[a-f0-9]{32}$' -or $q.result -cne 'SUCCESS'){throw 'G1_BENCHMARK_RECEIPT_UNBOUND'}
$f=Join-Path $spool ('Receipts\g1-benchmark-'+$q.nonce+'.json')
$item=Get-Item -LiteralPath $f -Force
if($item.Length -le 0 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G1_BENCHMARK_SUMMARY_INVALID'}
$v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
if($v.schema -cne 'TTV-G1-READONLY-BENCHMARK-V1' -or $v.nonce -cne $q.nonce -or $v.source_commit -cne $commit){throw 'G1_BENCHMARK_SUMMARY_UNBOUND'}
Write-Output ('G1_BENCHMARK_OWNER_READONLY='+($v.summary|ConvertTo-Json -Depth 15 -Compress))
