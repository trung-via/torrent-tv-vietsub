Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot 'owner-laptop-ops-dispatch.ps1')
$commit=(& git rev-parse HEAD).Trim()
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$r=Get-Content -LiteralPath (Join-Path $sp 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($q.source_commit -cne $commit -or $r.source_commit -cne $commit -or $r.nonce -cne $q.nonce -or $r.result -cne 'SUCCESS' -or $r.operation -cne 'subtitle-retry-reset-20261212'){throw 'RESET_OWNER_RECEIPT_UNBOUND'}
$v=Get-Content -LiteralPath (Join-Path $sp ('Receipts\subtitle-retry-'+$q.nonce+'.json')) -Raw|ConvertFrom-Json
if($v.schema -cne 'TTV-SUBTITLE-RETRY-RESET-V1' -or $v.nonce -cne $q.nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_]{3,80}$'){throw 'RESET_RESULT_UNBOUND'}
Write-Output ('SUBTITLE_RETRY_RESET='+$v.status)
