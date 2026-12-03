# Read-only late result of ONE source-pinned R04 LAN rebind after dispatcher timeout.
# Do not trigger/stop a task, move receipts, edit ACLs, access Owner-private logs,
# mutate Python modules, or repeat the rebind.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($env:GITHUB_ACTIONS -cne 'true' -or
    $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or
    $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or
    $env:RUNNER_OS -cne 'Windows' -or $sid -cne 'S-1-5-20') {
    throw 'OWNER_LATE_RECEIPT_RUNNER_IDENTITY_REQUIRED'
}
$source = 'a2ec3a7aecea1c7525d18a71c8c4d2a490378013'
$spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$requestFile = Join-Path $spool 'Requests\request.json'
$receiptFile = Join-Path $spool 'Receipts\receipt.json'
function ReadRecord([string]$path,[long]$limit) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $item = Get-Item -LiteralPath $path -Force
    if ($item.Length -le 0 -or $item.Length -gt $limit -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'OWNER_LATE_RECEIPT_INVALID_FILE'
    }
    return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
}
$request = ReadRecord $requestFile 1024
$receipt = ReadRecord $receiptFile 512
$task = Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
$owner = Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$taskState = [string]$task.State
$ownerState = [string]$owner.State
if ($taskState -cnotin @('Ready','Running','Disabled') -or
    $ownerState -cnotin @('Ready','Running','Disabled')) {
    throw 'OWNER_LATE_RECEIPT_UNEXPECTED_TASK_STATE'
}
Write-Output ('OWNER_LATE_HOSTOPS_TASK=' + $taskState.ToUpperInvariant())
Write-Output ('OWNER_LATE_OWNER_TASK=' + $ownerState.ToUpperInvariant())
if ($null -eq $request -or
    $request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
    $request.source_commit -cne $source -or
    $request.nonce -cnotmatch '^[0-9a-f]{32}$') {
    Write-Output 'OWNER_LATE_RESULT=REQUEST_NOT_EXACT_NO_REPLAY'
    return
}
$age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$request.requested_utc_epoch
if ($age -lt 0) { throw 'OWNER_LATE_RECEIPT_CLOCK_UNCERTAIN' }
Write-Output ('OWNER_LATE_REQUEST_AGE_CLASS=' + $(if ($age -le 300) { 'LE_5MIN' }
    elseif ($age -le 900) { 'LE_15MIN' } else { 'GT_15MIN' }))
$expected=[DateTimeOffset]::Parse('2026-12-02T23:40:56Z').ToUnixTimeSeconds()
if ([Math]::Abs([long]$request.requested_utc_epoch-$expected) -gt 120) {
    Write-Output 'OWNER_LATE_RESULT=REQUEST_TIME_NOT_EXACT_NO_REPLAY'
    return
}
$last=Get-ScheduledTaskInfo -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
Write-Output ('R04_TASK_LAST_RUN_MATCH='+$(if($last.LastRunTime.ToUniversalTime() -ge [DateTimeOffset]::FromUnixTimeSeconds([long]$request.requested_utc_epoch).UtcDateTime.AddSeconds(-2)){'YES'}else{'NO'}))
Write-Output ('R04_TASK_LAST_RESULT='+[long]$last.LastTaskResult)
$stage=ReadRecord (Join-Path $spool ('Receipts\odyssey-stage-'+$request.nonce+'.json')) 1024
if ($null -ne $stage -and $stage.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $stage.nonce -ceq $request.nonce -and [string]$stage.reason -cmatch '^LAN_REBIND_[A-Z0-9_]{3,90}
    $receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
    $receipt.nonce -cne $request.nonce -or
    $receipt.source_commit -cne $source) {
    Write-Output 'OWNER_LATE_RESULT=NO_MATCHING_RECEIPT_UNKNOWN_EFFECT'
    return
}
if ($receipt.operation -cne 'clayface-handoff-audit') {
    Write-Output 'OWNER_LATE_RESULT=OPERATION_MISMATCH'
    if ([string]$receipt.operation -cmatch '^[a-zA-Z0-9_-]{1,90}$') {
        Write-Output ('OWNER_LATE_ACTUAL_OPERATION='+[string]$receipt.operation)
    }
    return
}
if ($receipt.result -ceq 'SUCCESS') {
    Write-Output 'OWNER_LATE_RESULT=DIAGNOSTIC_OWNER_TASK_SUCCESS'
} elseif ($receipt.result -ceq 'FAILED_NO_RETRY') {
    Write-Output 'OWNER_LATE_RESULT=DIAGNOSTIC_OWNER_TASK_FAILED_NO_RETRY'
} else {
    Write-Output 'OWNER_LATE_RESULT=NONTERMINAL_UNVERIFIED'
}
# Only emit a sanitized diagnostic enum, never raw private log contents.
$prop=$receipt.PSObject.Properties['diagnostic']
if($null -ne $prop -and $prop.Value -is [string] -and $prop.Value -cmatch '^[A-Z0-9_]{3,90}$'){
    Write-Output ('OWNER_LATE_DIAGNOSTIC='+$prop.Value)
}else{Write-Output 'OWNER_LATE_DIAGNOSTIC=UNAVAILABLE_OR_NOT_ENUM'}
Write-Output 'OWNER_LATE_EFFECT=READ_ONLY'
) {
    Write-Output ('R04_STAGE='+$stage.reason)
} else { Write-Output 'R04_STAGE=NOT_OBSERVED' }
if ($null -eq $receipt -or
    $receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
    $receipt.nonce -cne $request.nonce -or
    $receipt.source_commit -cne $source) {
    Write-Output 'OWNER_LATE_RESULT=NO_MATCHING_RECEIPT_UNKNOWN_EFFECT'
    return
}
if ($receipt.operation -cne 'owner-g2-deploy-readout') {
    Write-Output 'OWNER_LATE_RESULT=OPERATION_MISMATCH'
    if ([string]$receipt.operation -cmatch '^[a-zA-Z0-9_-]{1,90}$') {
        Write-Output ('OWNER_LATE_ACTUAL_OPERATION='+[string]$receipt.operation)
    }
    # Source and nonce match; inspect the failure metadata without treating it as successful execution.
}
if ($receipt.result -ceq 'SUCCESS') {
    Write-Output 'OWNER_LATE_RESULT=DIAGNOSTIC_OWNER_TASK_SUCCESS'
} elseif ($receipt.result -ceq 'FAILED_NO_RETRY') {
    Write-Output 'OWNER_LATE_RESULT=DIAGNOSTIC_OWNER_TASK_FAILED_NO_RETRY'
} else {
    Write-Output 'OWNER_LATE_RESULT=NONTERMINAL_UNVERIFIED'
}
# Only emit a sanitized diagnostic enum, never raw private log contents.
$prop=$receipt.PSObject.Properties['diagnostic']
if($null -ne $prop -and $prop.Value -is [string] -and $prop.Value -cmatch '^[A-Z0-9_]{3,90}$'){
    Write-Output ('OWNER_LATE_DIAGNOSTIC='+$prop.Value)
}else{Write-Output 'OWNER_LATE_DIAGNOSTIC=UNAVAILABLE_OR_NOT_ENUM'}
Write-Output 'OWNER_LATE_EFFECT=READ_ONLY'
