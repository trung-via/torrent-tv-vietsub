# Reuse enrolled Owner dispatcher, export numeric audit only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot 'owner-laptop-ops-dispatch.ps1')
$commit=(& git rev-parse HEAD).Trim()
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$r=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$q=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($r.source_commit -cne $commit -or $q.source_commit -cne $commit -or $q.operation -cne 'flow3-perf-read' -or $r.nonce -cne $q.nonce -or $q.nonce -cnotmatch '^[a-f0-9]{32}$' -or $q.result -cne 'SUCCESS'){throw 'PERF_RECEIPT_UNBOUND'}
$f=Join-Path $spool ('Receipts\perf-read-'+$q.nonce+'.json')
$item=Get-Item -LiteralPath $f -Force
if($item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'PERF_RECEIPT_SIZE'}
$v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
if($v.schema -cne 'TTV-FLOW3-PERF-READ-V1' -or $v.nonce -cne $q.nonce -or $v.reason -cnotmatch '^PERF_[A-Z_]{3,50}$'){throw 'PERF_RECEIPT_SCHEMA'}
Write-Output ('FLOW3_PERF_STATUS='+$v.reason)
if($v.reason -cin @('PERF_READ_OK','PERF_PHASE_ONLY')){
    foreach($key in @('phase','markers')){
        $s=$v[$key] -join ','
        if($s -cnotmatch '^-?\d{1,8}(,-?\d{1,8}){4,5}$'){throw 'PERF_NUMERIC_SCHEMA'}
        Write-Output ('FLOW3_PERF_'+$key.ToUpperInvariant()+'='+$s)
    }
    foreach($row in $v.rows){
        $s=$row -join ','
        if($s -cnotmatch '^\d{1,8}(,\d{1,8}){3}$'){throw 'PERF_ROW_SCHEMA'}
        Write-Output ('FLOW3_PERF_EVENT='+$s)
    }
}
