# Reuse existing enrolled dispatcher; read only this audit's sanitized stage.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot 'owner-laptop-ops-dispatch.ps1')
$commit=(& git rev-parse HEAD).Trim()
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$r=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$q=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($r.source_commit -cne $commit -or $q.source_commit -cne $commit -or $q.operation -cne 'clayface-handoff-audit' -or $r.nonce -cne $q.nonce -or $q.nonce -cnotmatch '^[a-f0-9]{32}$' -or $q.result -cne 'SUCCESS'){throw 'AUDIT_RECEIPT_UNBOUND'}
$f=Join-Path $spool ('Receipts\odyssey-stage-'+$q.nonce+'.json')
$v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $q.nonce -or $v.reason -cnotmatch '^CLAY_AUDIT_[A-Z0-9_]{3,77}$'){throw 'AUDIT_STAGE_UNBOUND'}
Write-Output ('CLAYFACE_HANDOFF_AUDIT='+$v.reason)
