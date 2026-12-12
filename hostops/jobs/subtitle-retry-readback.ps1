Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$r=Get-Content -LiteralPath (Join-Path $sp 'Receipts\receipt.json') -Raw|ConvertFrom-Json
if($q.source_commit -cne 'd4360e0ce584ca09b0f12387a12425d204bbc365' -or $r.source_commit -cne $q.source_commit -or $q.nonce -cnotmatch '^[a-f0-9]{32}$' -or $r.nonce -cne $q.nonce){throw 'RESET_READBACK_DRIFT'}
Write-Output ('RESET_RECEIPT_RESULT='+$(if($r.result -cin @('SUCCESS','FAILED_NO_RETRY')){$r.result}else{'UNKNOWN'}))
Write-Output ('RESET_RECEIPT_OPERATION='+$(if($r.operation -ceq 'subtitle-retry-reset-20261212'){'MATCH'}elseif($r.operation -ceq 'NONE'){'NONE'}else{'OTHER'}))
$f=Join-Path $sp ('Receipts\subtitle-retry-'+$q.nonce+'.json')
if(Test-Path -LiteralPath $f -PathType Leaf){
$v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
if($v.schema -cne 'TTV-SUBTITLE-RETRY-RESET-V1' -or $v.nonce -cne $q.nonce -or $v.source_commit -cne $q.source_commit -or $v.status -cnotmatch '^[A-Z_]{3,80}$'){throw 'RESET_READBACK_STAGE_DRIFT'}
Write-Output ('RESET_STAGE='+$v.status)
}else{Write-Output 'RESET_STAGE=ABSENT'}
