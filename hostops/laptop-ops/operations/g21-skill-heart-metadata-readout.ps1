Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$pin='981c9ca702055253b9c8dde907e3cf622e48dedd'
$hist=Join-Path $spool 'History'
$code='G21_HEART_READOUT_UNAVAILABLE'
try {
    $old=@(Get-ChildItem -LiteralPath $hist -File -Filter 'request-*.json'|ForEach-Object{Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json}|Where-Object{$_.source_commit -ceq $pin})
    if($old.Count -ne 1 -or $old[0].nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_BIND'}
    $nonce=$old[0].nonce
    $rr=Get-Content -LiteralPath (Join-Path $hist ('receipt-'+$nonce+'.json')) -Raw|ConvertFrom-Json
    if($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.source_commit -cne $pin -or $rr.nonce -cne $nonce -or $rr.result -cne 'SUCCESS'){throw 'RECEIPT_BIND'}
    $stage=Get-Content -LiteralPath (Join-Path $spool ('Receipts\odyssey-stage-'+$nonce+'.json')) -Raw|ConvertFrom-Json
    if($stage.nonce -cne $nonce -or $stage.reason -cne 'G21_HEART_METADATA_UNVERIFIED_M4_E0_F1_T68101'){throw 'STAGE_BIND'}
    $run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\NativeBrowserTest\g21-skill-heart-public-metadata-'+$nonce)
    $meta=Get-Content -LiteralPath (Join-Path $run 'metadata.json') -Raw|ConvertFrom-Json
    $b=Get-Content -LiteralPath (Join-Path $run 'BRAIN_HANDOFF.json') -Raw|ConvertFrom-Json
    if($meta.title -cne 'Heart of the Beast' -or $meta.year -ne 2026 -or $meta.source -cne 'ext.to' -or $meta.match -cnotin @('FOUND','NOT_FOUND','UNKNOWN')){throw 'META_BIND'}
    if($b.scope -cne 'PUBLIC_TITLE_YEAR_ONLY' -or $b.skill_sha256 -cne '08491c8683527188fc703a591d6ab34a77e8afe7e33b3965fdeb06ffe4a67135' -or $b.match_reported -cne $meta.match -or $b.elapsed_ms -ne 68101 -or $b.mcp_outcomes -ne 4 -or $b.mcp_errors -ne 0 -or $b.file_valid -ne $true -or $b.status -cne 'METADATA_UNVERIFIED'){throw 'HANDOFF_BIND'}
    if($b.final_count -lt 0 -or $b.final_count -gt 99 -or $b.cli_exit -lt -999 -or $b.cli_exit -gt 999){throw 'COUNTS'}
    $code='G21_HEART_READ_'+$meta.match+'_OBS'+[int][bool]$b.title_year_in_tool_output+'_RC'+([string]$b.cli_exit).Replace('-','N')+'_CFG'+[int][bool]$b.global_config_unchanged+'_FINAL'+$b.final_count+'_TO'+[int][bool]$b.timed_out
} catch {
    $code='G21_HEART_READOUT_UNAVAILABLE'
}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
