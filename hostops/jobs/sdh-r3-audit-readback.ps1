$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'RUNNER_MISMATCH'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$outbox=Join-Path $spool 'Receipts'
if((Get-Item -LiteralPath $outbox).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'READBACK_PATH'}
$matches=@(Get-ChildItem -LiteralPath $outbox -File -Filter 'sdh-clean-*.json' | Where-Object{$_.Length -lt 32768 -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}|ForEach-Object{
 $doc=Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json
 if($doc.schema -ceq 'TTV-SDH-CLEAN-READ-V1' -and $doc.source_commit -ceq '4fbb17455193741946ff0372ddc95b3779823bbc' -and $doc.nonce -cmatch '^[a-f0-9]{32}$' -and $_.Name -ceq ('sdh-clean-'+$doc.nonce+'.json')){$doc}
})
if($matches.Count -ne 1){throw 'EXACT_RECEIPT_NOT_UNIQUE'}
$v=$matches[0]
if(@($v.lines).Count -gt 120){throw 'RECEIPT_TOO_LARGE'}
foreach($line in $v.lines){if($line -cnotmatch '^SDH_[A-Z_0-9]+=[A-Za-z0-9_]+$'){throw 'RECEIPT_INVALID'}}
foreach($line in $v.lines){Write-Output $line}
if(@($v.lines|Where-Object{$_ -clike 'SDH_AUDIT_ERROR=*'}).Count -gt 0){throw 'AUDIT_ERROR'}
Write-Output 'EXACT_PRIOR_READONLY_RECEIPT_RECOVERED_NO_REEXECUTION'
