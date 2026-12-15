# Read-only HostOps receipt identity. No media, network, or device operations.
function Read-HostOpsBoundJson {
    param([string]$Path,[long]$Limit)
    $item=Get-Item -LiteralPath $Path -ErrorAction Stop
    if($item.PSIsContainer -or $item.Length -le 0 -or $item.Length -gt $Limit -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'HOSTOPS_BIND_FILE_INVALID'}
    Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}
function Resolve-HostOpsStageReceipt {
    param([string]$Spool,[string]$SourceCommit,[string]$Operation,[string]$Reason)
    if($SourceCommit -cnotmatch '^[a-f0-9]{40}$' -or $Operation -cnotmatch '^[a-z][a-z0-9-]{2,60}$' -or $Reason -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'HOSTOPS_BIND_INPUT_INVALID'}
    $history=Join-Path $Spool 'History'
    $outbox=Join-Path $Spool 'Receipts'
    $current=Join-Path $outbox 'receipt.json'
    $candidates=@()
    if(Test-Path -LiteralPath $current -PathType Leaf){$candidates+=Get-Item -LiteralPath $current}
    if(Test-Path -LiteralPath $history -PathType Container){$candidates+=@(Get-ChildItem -LiteralPath $history -Filter 'receipt-*.json' -File)}
    $matched=@{}
    foreach($item in $candidates){
        $r=Read-HostOpsBoundJson $item.FullName 512
        if($r.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $r.source_commit -cne $SourceCommit -or $r.operation -cne $Operation -or $r.result -cne 'SUCCESS'){continue}
        $nonce=[string]$r.nonce
        if($nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'HOSTOPS_BIND_NONCE_INVALID'}
        if($item.Name -ceq 'receipt.json'){
            $request=Join-Path $Spool 'Requests/request.json'
            # The dispatcher archives the request before copying its receipt.
            # An interrupted archive can leave the current receipt beside an
            # already archived request. Do not infer a nonce from a comment.
            if(-not (Test-Path -LiteralPath $request -PathType Leaf)){
                $request=Join-Path $history ('request-'+$nonce+'.json')
            }
        }else{
            if($item.Name -cne ('receipt-'+$nonce+'.json')){throw 'HOSTOPS_BIND_ARCHIVE_NAME_MISMATCH'}
            $request=Join-Path $history ('request-'+$nonce+'.json')
        }
        $q=Read-HostOpsBoundJson $request 1024
        if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.source_commit -cne $SourceCommit -or $q.nonce -cne $nonce){throw 'HOSTOPS_BIND_REQUEST_MISMATCH'}
        $stage=Read-HostOpsBoundJson (Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')) 1024
        if($stage.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $stage.nonce -cne $nonce -or $stage.reason -cne $Reason){throw 'HOSTOPS_BIND_STAGE_MISMATCH'}
        if($matched.ContainsKey($nonce) -and $matched[$nonce] -cne (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash){throw 'HOSTOPS_BIND_DUPLICATE_CONFLICT'}
        $matched[$nonce]=(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
    }
    if($matched.Count -ne 1){throw 'HOSTOPS_BIND_NOT_UNIQUE'}
    return [string]@($matched.Keys)[0]
}
