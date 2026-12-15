# Offline synthetic receipt contract test; no real Owner, torrent, TV, or network.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../lib/receipt-binding.ps1')
$root=Join-Path ([IO.Path]::GetTempPath()) ('ttv-receipt-fixture-'+[Guid]::NewGuid().ToString('N'))
$source='a'*40
$op='fixture-operation'
$reason='FIXTURE_READY'
$nonce=[Guid]::NewGuid().ToString('N')
$oldComment=([UInt64]12345).ToString('x32')
function Save([string]$p,$v){[IO.File]::WriteAllText($p,($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))}
function Make([string]$n,[bool]$archive,[string]$result='SUCCESS'){
    $r=@{schema='TTV-LAPTOP-HOSTOPS-RECEIPT-V1';nonce=$n;source_commit=$source;operation=$op;result=$result}
    $q=@{schema='TTV-LAPTOP-HOSTOPS-REQUEST-V1';nonce=$n;source_commit=$source}
    $s=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$n;reason=$reason}
    if($archive){
        Save (Join-Path $root ('History/request-'+$n+'.json')) $q
        Save (Join-Path $root ('History/receipt-'+$n+'.json')) $r
    }else{
        Save (Join-Path $root 'Requests/request.json') $q
        Save (Join-Path $root 'Receipts/receipt.json') $r
    }
    Save (Join-Path $root ('Receipts/odyssey-stage-'+$n+'.json')) $s
}
function Expect([string]$wanted){
    $caught=$null
    try{$null=Resolve-HostOpsStageReceipt $root $source $op $reason}catch{$caught=$_.Exception.Message}
    if($caught -cne $wanted){throw ('FIXTURE_EXPECTED_'+$wanted)}
}
try{
    foreach($d in @('History','Requests','Receipts')){[IO.Directory]::CreateDirectory((Join-Path $root $d))|Out-Null}
    Make $nonce $false
    if(Test-Path -LiteralPath (Join-Path $root ('Receipts/odyssey-stage-'+$oldComment+'.json'))){throw 'FIXTURE_BEFORE_NOT_REPRODUCED'}
    if((Resolve-HostOpsStageReceipt $root $source $op $reason) -cne $nonce){throw 'FIXTURE_GUID_FAILED'}
    Write-Host 'RECEIPT_FIXTURE_GUID=PASS'
    # Reproduce dispatcher interruption after moving request, before copying receipt.
    Move-Item -LiteralPath (Join-Path $root 'Requests/request.json') -Destination (Join-Path $root ('History/request-'+$nonce+'.json'))
    if((Resolve-HostOpsStageReceipt $root $source $op $reason) -cne $nonce){throw 'FIXTURE_INTERRUPTED_ARCHIVE_FAILED'}
    Write-Host 'RECEIPT_FIXTURE_INTERRUPTED_ARCHIVE=PASS'
    Make $nonce $false
    Make $nonce $true
    # Current and archive copies of the same receipt collapse to one identity.
    if((Resolve-HostOpsStageReceipt $root $source $op $reason) -cne $nonce){throw 'FIXTURE_DUPLICATE_COPY_FAILED'}
    Remove-Item -LiteralPath (Join-Path $root 'Receipts/receipt.json')
    Remove-Item -LiteralPath (Join-Path $root 'Requests/request.json')
    if((Resolve-HostOpsStageReceipt $root $source $op $reason) -cne $nonce){throw 'FIXTURE_ARCHIVE_FAILED'}
    Write-Host 'RECEIPT_FIXTURE_ARCHIVE=PASS'
    Make $oldComment $false 'FAILED_NO_RETRY'
    if((Resolve-HostOpsStageReceipt $root $source $op $reason) -cne $nonce){throw 'FIXTURE_FAILED_IGNORED_FAILED'}
    Write-Host 'RECEIPT_FIXTURE_FAILED_IGNORED=PASS'
    Make $oldComment $false
    Expect 'HOSTOPS_BIND_NOT_UNIQUE'
    Write-Host 'RECEIPT_FIXTURE_MULTIPLE=PASS'
    Remove-Item -LiteralPath (Join-Path $root ('History/receipt-'+$nonce+'.json'))
    if((Resolve-HostOpsStageReceipt $root $source $op $reason) -cne $oldComment){throw 'FIXTURE_COMMENT_ID_FAILED'}
    Write-Host 'RECEIPT_FIXTURE_COMMENT_ID=PASS'
    Save (Join-Path $root ('Receipts/odyssey-stage-'+$oldComment+'.json')) @{schema='TTV-ODYSSEY-STAGE-V1';nonce=$nonce;reason=$reason}
    Expect 'HOSTOPS_BIND_STAGE_MISMATCH'
    Write-Host 'RECEIPT_FIXTURE_STAGE_MISMATCH=PASS'
    Make $oldComment $false
    Save (Join-Path $root 'Requests/request.json') @{schema='TTV-LAPTOP-HOSTOPS-REQUEST-V1';nonce=$nonce;source_commit=$source}
    Expect 'HOSTOPS_BIND_REQUEST_MISMATCH'
    Write-Host 'RECEIPT_FIXTURE_REQUEST_MISMATCH=PASS'
    Write-Host 'RECEIPT_BINDING_REGRESSION_PASS'
}finally{
    if(Test-Path -LiteralPath $root -PathType Container){Remove-Item -LiteralPath $root -Recurse -Force}
}
