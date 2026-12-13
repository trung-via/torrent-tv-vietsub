# Trusted /tv-hostops run <exact SHA> owner-laptop-ops-dispatch, Issue #82.
# NETWORK_SERVICE writes a bounded request and starts a separately enrolled
# Owner-interactive task. It never runs source code as the Windows Owner.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($env:GITHUB_ACTIONS -cne 'true' -or
    $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or
    $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or
    $env:RUNNER_OS -cne 'Windows' -or $sid -cne 'S-1-5-20') {
    throw 'HOSTOPS_OWNER_OPS_TRUSTED_RUNNER_REQUIRED'
}
$commit = (& git rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0 -or $commit -cnotmatch '\A[0-9a-f]{40}\z') {
    throw 'HOSTOPS_OWNER_OPS_COMMIT_INVALID'
}
$manifestRel = 'hostops/laptop-ops/manifests/current.json'
$command = $env:HOSTOPS_REQUEST.Trim()
$movieIngress = $command.StartsWith('/tv-hostops agy-movie ', [StringComparison]::Ordinal)
if ($movieIngress) {
    if ($command -cnotmatch '\A/tv-hostops agy-movie ([0-9a-f]{40}) (check|play) (-|[0-9]{4}) ([\p{L}\p{N}][\p{L}\p{N} .,:!?&()''_-]{0,159})\z') {
        throw 'E1_DYNAMIC_COMMAND_INVALID'
    }
    if ($Matches[1] -cne $commit) { throw 'E1_DYNAMIC_SOURCE_DRIFT' }
    $movieMode = [string]$Matches[2]
    $movieYear = if ($Matches[3] -eq '-') { $null } else { [int]$Matches[3] }
    $movieTitle = [string]$Matches[4]
    if ($null -ne $movieYear -and $movieYear -lt 1) { throw 'E1_DYNAMIC_YEAR_INVALID' }
    $event = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json
    $movieNonce = ([UInt64]$event.comment.id).ToString('x32')
    if ($movieNonce -ceq ('0' * 32)) { throw 'E1_DYNAMIC_COMMENT_INVALID' }
    $manifestRel = 'hostops/laptop-ops/manifests/agy-movie.json'
}
$psi = [Diagnostics.ProcessStartInfo]::new()
$psi.FileName = 'git.exe'
$psi.Arguments = 'show HEAD:' + $manifestRel
$psi.WorkingDirectory = $env:GITHUB_WORKSPACE
$psi.UseShellExecute = $false
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$process = [Diagnostics.Process]::Start($psi)
$stream = [IO.MemoryStream]::new()
try {
    $process.StandardOutput.BaseStream.CopyTo($stream)
    $process.WaitForExit()
    if ($process.ExitCode -ne 0 -or $stream.Length -le 0 -or
        $stream.Length -gt 8192) {
        throw 'HOSTOPS_OWNER_OPS_MANIFEST_GIT_BLOB_INVALID'
    }
    $manifestBytes = $stream.ToArray()
} finally { $stream.Dispose(); $process.Dispose() }
$sha256 = [Security.Cryptography.SHA256]::Create()
try {
    $manifestSha256 = [BitConverter]::ToString($sha256.ComputeHash($manifestBytes)).Replace('-','').ToLowerInvariant()
} finally { $sha256.Dispose() }
# Issue #82 invokes this dispatcher with Windows PowerShell 5.1, whereas the
# Owner task helper uses pwsh 7. Keep the dispatcher 5.1-compatible.
$manifest = [Text.Encoding]::UTF8.GetString($manifestBytes) | ConvertFrom-Json
if (@($manifest.PSObject.Properties.Name | Sort-Object) -join ',' -cne
        'arguments,category,operation,risk,schema,script_path,script_sha256' -or
    $manifest.schema -cne 'TTV-LAPTOP-HOSTOPS-OPERATION-V1' -or
    $manifest.risk -cne 'ROUTINE' -or
    $manifest.operation -cnotmatch '\A[a-z][a-z0-9-]{2,60}\z' -or
    $manifest.category -cnotin @('diagnostics','owner-maintenance',
                                 'development','app-maintenance','device-lan') -or
    $manifest.script_path -cnotmatch
        '\Ahostops/laptop-ops/operations/[a-z][a-z0-9-]*\.ps1\z' -or
    $manifest.script_sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
    $manifest.arguments -isnot [array] -or $manifest.arguments.Count -gt 8) {
    throw 'HOSTOPS_OWNER_OPS_MANIFEST_NOT_ROUTINE'
}
foreach ($arg in $manifest.arguments) {
    if ($arg -isnot [string] -or $arg -cnotmatch '\A-[A-Za-z][A-Za-z0-9]{0,39}\z') {
        throw 'HOSTOPS_OWNER_OPS_ARGUMENT_INVALID'
    }
}

if ($movieIngress) {
    if ($manifest.operation -cne 'owner-agy-movie' -or
        $manifest.category -cne 'owner-maintenance' -or
        $manifest.script_path -cne 'hostops/laptop-ops/operations/owner-agy-movie.ps1' -or
        $manifest.arguments.Count -ne 1 -or $manifest.arguments[0] -cne '-RequestMovie') {
        throw 'E1_DYNAMIC_MANIFEST_DRIFT'
    }
}

# Observe only the exact previous failed diagnostic before normal archive.
if ($manifest.operation -ceq 'g1-owner-session-benchmark') {
    $priorPath=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps\Receipts\receipt.json'
    if(Test-Path -LiteralPath $priorPath -PathType Leaf){
        $prior=Get-Content -LiteralPath $priorPath -Raw|ConvertFrom-Json
        if($prior.source_commit -ceq 'd8c2afac7aa6032386a96e581950037fbd87a469' -and $prior.result -ceq 'FAILED_NO_RETRY'){
            Write-Output ('G1_PRIOR_OWNER_OPERATION='+$(if($prior.operation -ceq 'NONE'){'NONE'}elseif($prior.operation -ceq 'g1-owner-session-benchmark'){'DIAGNOSTIC'}else{'OTHER'}))
        }
    }
}

# Parse the exact checked-out operation before sending it to Owner.
$operationFile = Join-Path $env:GITHUB_WORKSPACE ($manifest.script_path.Replace('/', '\'))
$tokens = $null
$parseErrors = $null
[System.Management.Automation.Language.Parser]::ParseFile($operationFile, [ref]$tokens, [ref]$parseErrors) | Out-Null
if (@($parseErrors).Count -ne 0) { throw 'HOSTOPS_OWNER_OPS_OPERATION_PARSE_FAILED' }
Write-Output 'HOSTOPS_OWNER_OPS_OPERATION_PARSE=PASS'
if($manifest.operation -ceq 'owner-pr318-install'){
    # Do not modify the Owner when the matching APK is not staged or the TV is active.
    $candidate='0d507c0411e973ba69d769c47f4865da79d24185'
    $stage=Join-Path $env:RUNNER_WORKSPACE ('_omp-fast-cache\omp-upgrade-staged\'+$candidate)
    $apk=Join-Path $stage 'app-armeabi-v7a-sideload-debug.apk'
    $meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt') -ErrorAction Stop
    $shas=@($meta|Where-Object{$_ -cmatch '^sha256=[a-f0-9]{64}if($manifest.operation -ceq 'owner-avd18-dialogue-audition'){
    & py -3 -B -m unittest discover -s hostops/laptop-ops -p test_avd18_hash_isolation.py
    if($LASTEXITCODE -ne 0){throw 'AVD18_AUDITION_SOURCE_TEST_FAILED'}
    Write-Output 'AVD18_AUDITION_SOURCE_TEST_PASS'
}
$name = 'TorrentTV-Vietsub-Laptop-HostOps'
$task = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
if ($manifest.operation -ceq 'owner-ts-ebml-range-readonly') {
    # This probe only reads selected-file metadata and bounded byte ranges.
    # This read-only probe never triggers an Owner task or modifies the spool.
    $relative = 'hostops/laptop-ops/operations/owner-ts-ebml-range-readonly.ps1'
    if ($manifest.script_path -cne $relative -or
        $manifest.category -cne 'diagnostics' -or
        $manifest.arguments.Count -ne 0) {
        throw 'EBML_PROBE_MANIFEST_DRIFT'
    }
    $reader = Join-Path $env:GITHUB_WORKSPACE ($relative.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $reader -PathType Leaf)) {
        throw 'EBML_PROBE_READER_MISSING'
    }
    $expectedBlob = (& git rev-parse ('HEAD:' + $relative)).Trim()
    $actualBlob = (& git hash-object --path=$relative $reader).Trim()
    if ($expectedBlob -cnotmatch '^[0-9a-f]{40}$' -or
        $expectedBlob -cne $actualBlob) {
        throw 'EBML_PROBE_SOURCE_DRIFT'
    }
    & $reader
    Write-Output 'HOSTOPS_EBML_DISPATCH_READONLY_PASS'
    return
}
if ($null -eq $task) {
    Write-Output 'HOSTOPS_OWNER_OPS=HOSTOPS_SETUP_REQUIRED'
    throw 'HOSTOPS_OWNER_OPS_NOT_ENROLLED'
}
$owner = Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
function SidOf([string]$id) {
    if ($id -match '^S-\d+(?:-\d+){2,}$') { return $id }
    return ([Security.Principal.NTAccount]::new($id).Translate(
        [Security.Principal.SecurityIdentifier])).Value
}
# Teacher receipt-only observation. This path never triggers, archives or edits a request.
# Scope is the exact approved no-deadline Teacher operation, not all HostOps jobs.
if ($manifest.operation -ceq 'tr-ttv-teacher-receipt-readonly') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        $manifest.script_path -cne 'hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1') {
        throw 'HOSTOPS_TEACHER_RECEIPT_MANIFEST_DRIFT'
    }
    $spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $inbox = Join-Path $spool 'Requests'
    $outbox = Join-Path $spool 'Receipts'
    foreach ($dir in @($inbox,$outbox)) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
            ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_OPS_SPOOL_NOT_ENROLLED'
        }
    }
    $requestFile = Join-Path $inbox 'request.json'
    $receiptFile = Join-Path $outbox 'receipt.json'
    if (-not (Test-Path -LiteralPath $requestFile -PathType Leaf)) { throw 'HOSTOPS_TEACHER_REQUEST_MISSING' }
    $item=Get-Item -LiteralPath $requestFile -Force
    if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'HOSTOPS_TEACHER_REQUEST_INVALID' }
    $request=Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '\A[a-f0-9]{32}\z' -or $request.source_commit -cnotmatch '\A[a-f0-9]{40}\z') { throw 'HOSTOPS_TEACHER_REQUEST_INVALID' }
    # Resolve the original pinned manifest; never act on a different operation.
    $orig = (& git show ($request.source_commit + ':hostops/laptop-ops/manifests/current.json') | Out-String)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($orig)) { throw 'HOSTOPS_TEACHER_SOURCE_NOT_AVAILABLE' }
    $origManifest = $orig | ConvertFrom-Json
    if ($origManifest.operation -cne 'agy-native-browser-readout-1124' -or $origManifest.script_path -cnotin @('hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1','hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1')) { throw 'HOSTOPS_TEACHER_REQUEST_WRONG_OPERATION' }
    Write-Output ('HOSTOPS_TEACHER_SOURCE=' + $request.source_commit)
    Write-Output ('HOSTOPS_TEACHER_NONCE=' + $request.nonce)
    $receipt=$null
    if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
        $item=Get-Item -LiteralPath $receiptFile -Force
        if ($item.Length -gt 0 -and $item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $v=Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($v.schema -ceq 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -and $v.nonce -ceq $request.nonce -and $v.source_commit -ceq $request.source_commit -and $v.operation -ceq $origManifest.operation -and $v.result -cin @('SUCCESS','FAILED_NO_RETRY')) { $receipt=$v }
        }
    }
    if ($null -eq $receipt) {
        if ([string]$task.State -ceq 'Running') { Write-Output 'HOSTOPS_TEACHER_STATE=RUNNING' }
        else { Write-Output 'HOSTOPS_TEACHER_STATE=PENDING_RECEIPT_UNKNOWN_EFFECT_NO_RETRY' }
        return
    }
    Write-Output ('HOSTOPS_TEACHER_STATE=' + $receipt.result)
    $stage=Join-Path $outbox ('odyssey-stage-' + $request.nonce + '.json')
    if (Test-Path -LiteralPath $stage -PathType Leaf) {
        $item=Get-Item -LiteralPath $stage -Force
        if ($item.Length -gt 0 -and $item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $v=Get-Content -LiteralPath $stage -Raw | ConvertFrom-Json
            if ($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $request.nonce -and $v.reason -cmatch '^[A-Z0-9_]{3,90}$') { Write-Output ('HOSTOPS_ODYSSEY_STAGE=' + $v.reason) }
        }
    }
    return
}

# G1 training exact completed receipt only; do not start Owner or Neon again.
if ($manifest.operation -ceq 'owner-g1-neon-training') {
    $spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
    $receipt=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
    if($request.source_commit -cne '849fe1cf88ec8acc2ee5ecce8e6ef32ce1838a71' -or $request.nonce -cnotmatch '^[a-f0-9]{32}$' -or $receipt.nonce -cne $request.nonce -or $receipt.source_commit -cne $request.source_commit -or $receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'G1_TRAINING_READBACK_BINDING'}
    $stage=Join-Path $spool ('Receipts\odyssey-stage-'+$request.nonce+'.json')
    if(Test-Path -LiteralPath $stage -PathType Leaf){
        $v=Get-Content -LiteralPath $stage -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $request.nonce -or $v.reason -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'G1_TRAINING_STAGE_INVALID'}
        Write-Output ('G1_TRAINING_RESULT='+$v.reason)
    }else{Write-Output 'G1_TRAINING_STAGE_MISSING'}
    $file=Join-Path $spool ('Receipts\g21-full-report-'+$request.nonce+'.json')
    if(Test-Path -LiteralPath $file -PathType Leaf){
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'G21_TRAINING_FULL_REPORT_V1' -or $v.nonce -cne $request.nonce -or @($v.lines).Count -gt 100){throw 'G1_TRAINING_REPORT_INVALID'}
        foreach($line in @($v.lines)){
            if($line -isnot [string] -or $line -cnotmatch '^G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}$'){throw 'G1_TRAINING_LINE_INVALID'}
            Write-Output $line
        }
    }else{Write-Output 'G1_TRAINING_REPORT_MISSING'}
    Write-Output 'G1_TRAINING_READBACK_NO_REPLAY'
    return
}

# Receipt-only readback for the exact completed diagnostic. No task start, no spool mutation.
if ($manifest.operation -ceq 'owner-flow3-agy-trace-comparison') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        $manifest.script_path -cne 'hostops/laptop-ops/operations/flow3-agy-trace-comparison.ps1') {
        throw 'TRACE_READBACK_MANIFEST_DRIFT'
    }
    $spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $inbox = Join-Path $spool 'Requests'
    $outbox = Join-Path $spool 'Receipts'
    foreach ($dir in @($inbox,$outbox)) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
            ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_SPOOL_INVALID' }
    }
    $requestFile = Join-Path $inbox 'request.json'
    $receiptFile = Join-Path $outbox 'receipt.json'
    foreach ($file in @($requestFile,$receiptFile)) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw 'TRACE_READBACK_MISSING' }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_INVALID' }
    }
    $request = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    $receipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
        $request.source_commit -cne 'e700afaa121b5a75587037efcf84735c7e858846' -or
        $request.nonce -cnotmatch '^[a-f0-9]{32}$' -or
        $receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $receipt.nonce -cne $request.nonce -or
        $receipt.source_commit -cne $request.source_commit -or $receipt.operation -cne $manifest.operation -or
        $receipt.result -cne 'SUCCESS') { throw 'TRACE_READBACK_RECEIPT_MISMATCH' }
    $stage = Join-Path $outbox ('odyssey-stage-' + $request.nonce + '.json')
    if (-not (Test-Path -LiteralPath $stage -PathType Leaf)) { throw 'TRACE_READBACK_STAGE_MISSING' }
    $item = Get-Item -LiteralPath $stage -Force
    if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_STAGE_INVALID' }
    $v = Get-Content -LiteralPath $stage -Raw | ConvertFrom-Json
    if ($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $request.nonce -or
        $v.reason -cnotmatch '^FLOW3_TRACE_(?:BEFORE_[LSEO]B[01]S[01]E[01]_AFTER_[LSEO]B[01]S[01]E[01]_SRC[01]|HOLD_[A-Z0-9_]{1,65}|LOCAL_ERROR)$') { throw 'TRACE_READBACK_REASON_INVALID' }
    Write-Output ('HOSTOPS_TRACE_RESULT=' + $v.reason)
    Write-Output 'HOSTOPS_TRACE_RECEIPT_ONLY_NO_REPLAY'
    return
}
# Scoped ADB01 recovery: the previous operation's own terminal stage proved
# it connected the Redmi, but the long-lived daemon left its task running.
# Preserve verified local target + exact request + evidence before retiring only
# that maintenance instance. Never kill the daemon directly or touch OwnerAgent.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-adb-autoreconnect.ps1') {
    $sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $rq=Join-Path $sp 'Requests\request.json'
    $hist=Join-Path $sp 'History'
    $old=Get-Content -LiteralPath $rq -Raw|ConvertFrom-Json
    if($old.source_commit -cne '42e8a38fc8032021313c3a431c2236cbe05b247f' -or $old.nonce -cne '19dcaaab9957412ab8f0e2a910a1ddf0'){throw 'ADB01_PRIOR_REQUEST_DRIFT'}
    $st=Get-Content -LiteralPath (Join-Path $sp ('Receipts\odyssey-stage-'+$old.nonce+'.json')) -Raw|ConvertFrom-Json
    if($st.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $st.nonce -cne $old.nonce -or $st.reason -cne 'ADB_RESTORE_CONNECTED_REDMI_VERIFIED'){throw 'ADB01_PRIOR_STAGE_UNVERIFIED'}
    if($task.Description -cne 'TTV_LAPTOP_HOSTOPS_OWNER_INTERACTIVE_ROUTINE_V1' -or (SidOf ([string]$task.Principal.UserId)) -cne (SidOf ([string]$owner.Principal.UserId)) -or [string]$task.Principal.LogonType -ine 'Interactive' -or [string]$task.Principal.RunLevel -ine 'Limited' -or @($task.Actions).Count -ne 1 -or [string]$task.Actions[0].Arguments -cnotmatch '\A-NoLogo -NoProfile -NonInteractive -File "[A-Z]:\\[^"\r\n]*\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1"\z'){throw 'ADB01_TASK_IDENTITY_DRIFT'}
    $seed=Join-Path $hist ('adb01-target-'+$old.nonce+'.json')
    $arch=Join-Path $hist ('request-'+$old.nonce+'.json')
    $unknown=Join-Path $hist ('unknown-effect-'+$old.nonce+'.json')
    if((Test-Path -LiteralPath $arch) -or (Test-Path -LiteralPath $unknown)){throw 'ADB01_PRIOR_ARCHIVE_RECONCILE'}
    if(!(Test-Path -LiteralPath $seed)){
        $listen=@(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue|Select-Object -ExpandProperty OwningProcess -Unique)
        if($listen.Count -ne 1 -or (Get-Process -Id $listen[0]).ProcessName -ine 'adb'){throw 'ADB01_SERVER_NOT_VERIFIED'}
        $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
        $dev=@(& $adb -H 127.0.0.1 -P 5037 devices 2>$null)
        $ready=@($dev|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
        if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1){throw 'ADB01_TARGET_NOT_READY'}
        $endpoint=($ready[0] -split '\s+')[0]
        if($endpoint -cnotmatch '^(?<ip>(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}):5555$'){throw 'ADB01_TARGET_ENDPOINT_UNVERIFIED'}
        foreach($p in @(@('ro.product.model','MiTV-ASTR0'),@('ro.product.device','blueplanet'),@('ro.build.version.sdk','30'))){
            $v=((& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell getprop $p[0] 2>$null)|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $v -cne $p[1]){throw 'ADB01_TARGET_IDENTITY_MISMATCH'}
        }
        $id=((& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell getprop ro.serialno 2>$null)|Out-String).Trim()
        if($LASTEXITCODE -ne 0 -or $id -cnotmatch '^[A-Za-z0-9._-]{4,128}$' -or $id -in @('unknown','00000000')){throw 'ADB01_TARGET_SERIAL_UNVERIFIED'}
        $pkg=@(& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell pm path com.spacesarmat.omp.test 2>$null)
        if($LASTEXITCODE -ne 0 -or @($pkg|Where-Object{$_ -match '^package:'}).Count -ne 1){throw 'ADB01_TARGET_PACKAGE_UNVERIFIED'}
        $bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-ADB01-TARGET-V1';endpoint=$endpoint;identity=$id}|ConvertTo-Json -Compress))
        $fs=[IO.File]::Open($seed,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
    }
    Write-Output 'ADB01_VERIFIED_TARGET_SAVED_PRIVATE'
    if([string]$task.State -ceq 'Running'){
        Stop-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
        for($i=0;$i -lt 15;$i++){Start-Sleep -Seconds 1;$task=Get-ScheduledTask -TaskName $name -TaskPath '\';if([string]$task.State -ceq 'Ready'){break}}
    }
    if([string]$task.State -cne 'Ready'){throw 'ADB01_PRIOR_TASK_NOT_READY'}
    $archiveRequestSha256=(Get-FileHash -LiteralPath $rq -Algorithm SHA256).Hash
    Move-Item -LiteralPath $rq -Destination $arch -ErrorAction Stop
    if((Get-FileHash -LiteralPath $arch -Algorithm SHA256).Hash -cne $archiveRequestSha256){throw 'ADB01_ARCHIVE_HASH_MISMATCH'}
    [IO.File]::WriteAllText($unknown,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit;observed_stage=$st.reason}|ConvertTo-Json -Compress))
    Write-Output 'ADB01_PRIOR_REQUEST_ARCHIVED_NO_REPLAY'
}
if ([string]$task.State -cne 'Ready' -or
    [string]$task.Description -cne 'TTV_LAPTOP_HOSTOPS_OWNER_INTERACTIVE_ROUTINE_V1' -or
    [string]$task.Principal.LogonType -ine 'Interactive' -or
    [string]$task.Principal.RunLevel -ine 'Limited' -or
    [string]$task.Settings.MultipleInstances -ine 'IgnoreNew' -or
    (SidOf ([string]$task.Principal.UserId)) -cne
        (SidOf ([string]$owner.Principal.UserId)) -or
    @($task.Actions).Count -ne 1 -or
    ($null -ne $task.Triggers -and @($task.Triggers).Count -ne 0)) {
    throw 'HOSTOPS_OWNER_OPS_TASK_IDENTITY_DRIFT'
}
$action = @($task.Actions)[0]
if (-not [IO.Path]::GetFileName([string]$action.Execute).Equals(
        'pwsh.exe', [StringComparison]::OrdinalIgnoreCase) -or
    [string]$action.Arguments -cnotmatch
        '\A-NoLogo -NoProfile -NonInteractive -File "[A-Z]:\\[^"\r\n]*\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1"\z') {
    throw 'HOSTOPS_OWNER_OPS_TASK_ACTION_DRIFT'
}

$spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$inbox = Join-Path $spool 'Requests'
$outbox = Join-Path $spool 'Receipts'
foreach ($dir in @($inbox,$outbox)) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
        ((Get-Item -LiteralPath $dir -Force).Attributes -band
            [IO.FileAttributes]::ReparsePoint)) {
        throw 'HOSTOPS_OWNER_OPS_SPOOL_NOT_ENROLLED'
    }
}
$requestFile = Join-Path $inbox 'request.json'
$receiptFile = Join-Path $outbox 'receipt.json'
$history = Join-Path $spool 'History'
if ($movieIngress) {
    $movieInput = Join-Path $inbox ('agy-movie-' + $movieNonce + '.json')
    if (Test-Path -LiteralPath $movieInput) { throw 'E1_DYNAMIC_PRIOR_DISPATCH_RECONCILE' }
}
# Human-approved recovery of ONE timed-out operation: preserve the original request,
# never fabricate its receipt, and submit only an Owner read-only reconciliation.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-control-recovery-readonly.ps1') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        [string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {
        throw 'OWNER_CONTROL_RECOVERY_NOT_IDLE'
    }
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
        $old.source_commit -cne '40b23c6556bc4258b69392e6990ba4bca9e16cf3' -or
        $old.nonce -cnotmatch '^[a-f0-9]{32}$') { throw 'OWNER_CONTROL_RECOVERY_WRONG_REQUEST' }
    $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
    if ($last.LastTaskResult -ne 0 -or
        $last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2)) {
        throw 'OWNER_CONTROL_RECOVERY_TASK_RESULT_UNKNOWN'
    }
    if (-not (Test-Path -LiteralPath $history -PathType Container)) {
        New-Item -ItemType Directory -Path $history | Out-Null
    }
    $archive = Join-Path $history ('request-' + $old.nonce + '.json')
    if (Test-Path -LiteralPath $archive) { throw 'OWNER_CONTROL_RECOVERY_ARCHIVE_EXISTS' }
    $archiveHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
    Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $archiveHash) {
        throw 'OWNER_CONTROL_RECOVERY_ARCHIVE_HASH'
    }
    $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
    [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
    Write-Output 'HOSTOPS_OWNER_CONTROL_TIMEOUT_ARCHIVED_NO_REPLAY'
}
# One approved cancellation recovery, scoped to the isolated G2.1 test.
# The old effect is UNKNOWN, not success. Never replay it or modify its receipt.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/g21-skill-workspace-source-update.ps1' -and
    (Test-Path -LiteralPath $requestFile -PathType Leaf)) {
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.source_commit -ceq '2d4de5a37d01b98976114bf15b0f6288495e2edc') {
        if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $old.nonce -cnotmatch '^[a-f0-9]{32}$') {throw 'G21_CANCEL_REQUEST_INVALID'}
        if ([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {throw 'G21_CANCEL_OWNER_NOT_IDLE'}
        $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
        if ($last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2) -or $last.LastTaskResult -eq 267009) {throw 'G21_CANCEL_LAST_RUN_UNVERIFIED'}
        $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.CommandLine -and ([string]$_.CommandLine).IndexOf([string]$old.nonce,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($active.Count) {throw 'G21_CANCEL_OLD_PROCESS_STILL_ACTIVE'}
        Write-Output 'G21_CANCEL_TASK_READY_NO_NONCE_PROCESS_OBSERVED'
        $matching = $false
        if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
            $rr = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rr.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {throw 'G21_CANCEL_RECEIPT_INVALID'}
            $matching = $rr.nonce -ceq $old.nonce -and $rr.source_commit -ceq $old.source_commit
            if (-not $matching) {
                if ($rr.nonce -ceq $old.nonce) {throw 'G21_CANCEL_RECEIPT_CONFLICT'}
                $prior = Join-Path $history ('request-' + $rr.nonce + '.json')
                if (-not (Test-Path -LiteralPath $prior -PathType Leaf)) {throw 'G21_CANCEL_STALE_RECEIPT_UNBOUND'}
                $p = Get-Content -LiteralPath $prior -Raw | ConvertFrom-Json
                if ($p.nonce -cne $rr.nonce -or $p.source_commit -cne $rr.source_commit) {throw 'G21_CANCEL_STALE_RECEIPT_CONFLICT'}
            }
        }
        if (-not $matching) {
            if (-not (Test-Path -LiteralPath $history -PathType Container)) {New-Item -ItemType Directory -Path $history | Out-Null}
            $archive = Join-Path $history ('request-' + $old.nonce + '.json')
            $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
            if ((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath $record)) {throw 'G21_CANCEL_ARCHIVE_CONFLICT'}
            $priorHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
            [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
            Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $priorHash) {throw 'G21_CANCEL_ARCHIVE_HASH'}
            Write-Output 'G21_CANCEL_ARCHIVED_UNKNOWN_NO_REPLAY'
        }
    }
}

# One R04 recovery: preserve exact request and completed LAN stage; do not replay.
# The old effect is UNKNOWN, not success. Never replay it or modify its receipt.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/r04-tv-pair-resume.ps1' -and
    (Test-Path -LiteralPath $requestFile -PathType Leaf)) {
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.source_commit -ceq 'a2ec3a7aecea1c7525d18a71c8c4d2a490378013') {
        if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $old.nonce -cnotmatch '^[a-f0-9]{32}$') {throw 'R04_RECONCILE_REQUEST_INVALID'}
        if ([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {throw 'R04_RECONCILE_OWNER_NOT_IDLE'}
        $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
        if ($last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2) -or $last.LastTaskResult -eq 267009) {throw 'R04_RECONCILE_LAST_RUN_UNVERIFIED'}
        $expected=[DateTimeOffset]::Parse('2026-12-02T23:40:56Z').ToUnixTimeSeconds()
        if ([Math]::Abs([long]$old.requested_utc_epoch-$expected) -gt 120) {throw 'R04_RECONCILE_WRONG_TIME'}
        $stageFile=Join-Path $outbox ('odyssey-stage-'+$old.nonce+'.json')
        if (!(Test-Path -LiteralPath $stageFile -PathType Leaf)) {throw 'R04_RECONCILE_STAGE_MISSING'}
        $v=Get-Content -LiteralPath $stageFile -Raw|ConvertFrom-Json
        if ($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $old.nonce -or $v.reason -cne 'LAN_REBIND_OWNER_READY_TV_ADB_NOT_READY') {throw 'R04_RECONCILE_STAGE_MISMATCH'}
        $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.CommandLine -and ([string]$_.CommandLine).IndexOf([string]$old.nonce,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($active.Count) {throw 'R04_RECONCILE_OLD_PROCESS_STILL_ACTIVE'}
        Write-Output 'R04_RECONCILE_TASK_READY_NO_NONCE_PROCESS_OBSERVED'
        $matching = $false
        if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
            $rr = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rr.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {throw 'R04_RECONCILE_RECEIPT_INVALID'}
            $matching = $rr.nonce -ceq $old.nonce -and $rr.source_commit -ceq $old.source_commit
            if (-not $matching) {
                if ($rr.nonce -ceq $old.nonce) {throw 'R04_RECONCILE_RECEIPT_CONFLICT'}
                $prior = Join-Path $history ('request-' + $rr.nonce + '.json')
                if (-not (Test-Path -LiteralPath $prior -PathType Leaf)) {throw 'R04_RECONCILE_STALE_RECEIPT_UNBOUND'}
                $p = Get-Content -LiteralPath $prior -Raw | ConvertFrom-Json
                if ($p.nonce -cne $rr.nonce -or $p.source_commit -cne $rr.source_commit) {throw 'R04_RECONCILE_STALE_RECEIPT_CONFLICT'}
            }
        }
        if (-not $matching) {
            if (-not (Test-Path -LiteralPath $history -PathType Container)) {New-Item -ItemType Directory -Path $history | Out-Null}
            $archive = Join-Path $history ('request-' + $old.nonce + '.json')
            $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
            if ((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath $record)) {throw 'R04_RECONCILE_ARCHIVE_CONFLICT'}
            $priorHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
            [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
            Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $priorHash) {throw 'R04_RECONCILE_ARCHIVE_HASH'}
            Write-Output 'R04_RECONCILE_ARCHIVED_UNKNOWN_NO_REPLAY'
        }
    }
}

# Verify both exact prior receipts before sending the Owner request.
function Flow3DualTvRead([string]$requiredHash) {
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'DUAL_TV_ADB'}
    $device=($auth[0] -split '\s+')[0]
    if(((& $adb -s $device shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'DUAL_TV_MODEL'}
    $activity=((& $adb -s $device shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0){throw 'DUAL_TV_ACTIVITY'}
    if(@($activity -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){throw 'DUAL_TV_ACTIVE_PLAYBACK'}
    $paths=@(& $adb -s $device shell pm path com.spacesarmat.omp.test 2>$null|ForEach-Object{([string]$_).Trim()})
    if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'DUAL_TV_PACKAGE'}
    $remote=$Matches[1]
    $hash=((& $adb -s $device shell sha256sum $remote 2>$null)|Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $hash -notmatch '^([a-fA-F0-9]{64})\s' -or $Matches[1].ToLowerInvariant() -cne $requiredHash){throw 'DUAL_TV_INSTALLED_HASH'}
    return $device
}
if($manifest.operation -ceq 'owner-flow3-dual-apply'){
    $oldReceipt=Get-Content -LiteralPath $receiptFile -Raw|ConvertFrom-Json
    $oldRequest=Get-Content -LiteralPath $requestFile -Raw|ConvertFrom-Json
    if($oldReceipt.source_commit -cne '5b7a6f98025474a679e0947c9400f8745efe8216' -or $oldReceipt.operation -cne 'owner-flow3-dual-preflight' -or $oldReceipt.result -cne 'SUCCESS' -or $oldReceipt.nonce -cnotmatch '^[a-f0-9]{32}$' -or $oldReceipt.nonce -cne $oldRequest.nonce){throw 'DUAL_PREFLIGHT_RECEIPT'}
    $preNonce=$oldReceipt.nonce
    $cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
    $rollback=Join-Path $cache ('flow3-dual-rollback\'+$preNonce)
    $proof=Get-Content -LiteralPath (Join-Path $rollback 'preflight.json') -Raw|ConvertFrom-Json
    $candidate='d93ca6bfaa25279402ee13a2bc8960d61992c6a4'
    $newsha='9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa'
    $oldsha='5e89c35f730fa9ab4bd18fdfa898b02fbca0240fdaf828ed441d605ab2f082d8'
    if($proof.schema -cne 'TTV-FLOW3-DUAL-TV-PREFLIGHT-V1' -or $proof.nonce -cne $preNonce -or $proof.candidate -cne $candidate -or $proof.new_sha256 -cne $newsha -or $proof.old_sha256 -cne $oldsha -or $proof.signer_match -ne $true -or $proof.player_foreground -ne $false -or $proof.new_version -lt $proof.old_version){throw 'DUAL_TV_PREFLIGHT_PROOF'}
    $apk=Join-Path $cache ('flow3-dual-staged\'+$candidate+'\app-armeabi-v7a-debug.apk')
    $old=Join-Path $rollback 'previous-base.apk'
    if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newsha -or (Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant() -cne $oldsha){throw 'DUAL_APK_STAGE_DRIFT'}
    if(Test-Path -LiteralPath (Join-Path $rollback 'install-intent.json')){throw 'DUAL_PRIOR_INSTALL_RECONCILE'}
    $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
    $dualDevice=Flow3DualTvRead $oldsha
    Write-Output 'FLOW3_DUAL_TV_RECHECK_PASS'
}

# AVD18 original pre-admission failure archived by run 48582583759; use ordinary terminal receipt custody.

if (Test-Path -LiteralPath $requestFile) {
    if (-not (Test-Path -LiteralPath $receiptFile -PathType Leaf)) {
        throw 'HOSTOPS_OWNER_OPS_UNRESOLVED_PREVIOUS_REQUEST'
    }
    $oldRequest = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    $oldReceipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($oldRequest.nonce -cne $oldReceipt.nonce -or
        $oldReceipt.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {
        throw 'HOSTOPS_OWNER_OPS_UNRESOLVED_PREVIOUS_REQUEST'
    }
    if($oldRequest.source_commit -ceq 'f5be3a8dee7ece82f19269b3f1a26c309f5c1ea6' -and $oldReceipt.source_commit -ceq $oldRequest.source_commit -and $oldReceipt.result -ceq 'FAILED_NO_RETRY'){
        if($oldReceipt.operation -cin @('NONE','flow3-perf-read')){Write-Output ('PERF_PRIOR_FAILED_OPERATION='+$oldReceipt.operation)}
    }
    # Reconcile only the retired E1.2 distribution attempt before moving on.
    if ($movieIngress -and $oldRequest.source_commit -ceq 'cefe23682648f7a8c3ea67bb24c51266a77bec85') {
        $oldStage = Join-Path $outbox ('odyssey-stage-' + $oldRequest.nonce + '.json')
        if ($oldRequest.nonce -cne ([UInt64]7284152317).ToString('x32') -or
            $oldReceipt.source_commit -cne $oldRequest.source_commit -or
            $oldReceipt.result -cne 'FAILED_NO_RETRY' -or $oldReceipt.operation -cne 'NONE' -or
            (Test-Path -LiteralPath $oldStage)) {
            throw 'E1_PREVIOUS_EFFECT_RECONCILE_REQUIRED'
        }
        Write-Output ('E1_PREVIOUS_PREOP_REJECTION_SOURCE=' + $oldRequest.source_commit)
    }
    # Archive the service-owned request. The Owner-owned receipt has a
    # different ACL and must be COPIED, not moved by NETWORK_SERVICE.
    if (-not (Test-Path -LiteralPath $history -PathType Container)) {
        New-Item -ItemType Directory -Path $history -ErrorAction Stop | Out-Null
    }
    $oldRequestArchive = Join-Path $history ('request-' + $oldRequest.nonce + '.json')
    if (Test-Path -LiteralPath $oldRequestArchive) {
        throw 'HOSTOPS_OWNER_OPS_REQUEST_ARCHIVE_ALREADY_EXISTS'
    }
    Move-Item -LiteralPath $requestFile -Destination $oldRequestArchive -ErrorAction Stop
}
if (Test-Path -LiteralPath $receiptFile) {
    # Also recover the interrupted state where the prior request was moved
    # but moving its Owner-owned receipt was denied. Never erase that proof.
    $item = Get-Item -LiteralPath $receiptFile -Force -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 512 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_RECEIPT_INVALID'
    }
    $oldReceipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($oldReceipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
        $oldReceipt.nonce -cnotmatch '\A[0-9a-f]{32}\z' -or
        $oldReceipt.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_RECEIPT_NOT_TERMINAL'
    }
    $oldRequestArchive = Join-Path $history ('request-' + $oldReceipt.nonce + '.json')
    if (-not (Test-Path -LiteralPath $oldRequestArchive -PathType Leaf)) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_REQUEST_ARCHIVE_MISSING'
    }
    $archivedRequest = Get-Content -LiteralPath $oldRequestArchive -Raw | ConvertFrom-Json
    if ($archivedRequest.nonce -cne $oldReceipt.nonce -or
        $archivedRequest.source_commit -cne $oldReceipt.source_commit) {
        throw 'HOSTOPS_OWNER_OPS_ARCHIVED_REQUEST_RECEIPT_MISMATCH'
    }
    $oldReceiptArchive = Join-Path $history ('receipt-' + $oldReceipt.nonce + '.json')
    if (-not (Test-Path -LiteralPath $oldReceiptArchive)) {
        Copy-Item -LiteralPath $receiptFile -Destination $oldReceiptArchive -ErrorAction Stop
    }
    if ((Get-FileHash -LiteralPath $receiptFile -Algorithm SHA256).Hash -cne
        (Get-FileHash -LiteralPath $oldReceiptArchive -Algorithm SHA256).Hash) {
        throw 'HOSTOPS_OWNER_OPS_RECEIPT_ARCHIVE_HASH_MISMATCH'
    }
    Write-Output 'HOSTOPS_OWNER_OPS=TERMINAL_RECEIPT_COPIED_NO_DELETE'
}

# Single continuous production request: avoid unnecessary provider work if a different player is active.
if ($manifest.operation -ceq 'owner-g2-production-once') {
    $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'G2_PROD_DEVICE_UNAVAILABLE'}
    $serial=($auth[0] -split '\s+')[0]
    if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'G2_PROD_MODEL'}
    $act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0){throw 'G2_PROD_ACTIVITY_UNVERIFIED'}
    if(@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){
        Write-Output 'G2_PROD_HOLD_EXISTING_PLAYER_BEFORE_SUBMIT'
        return
    }
}

$nonce = [Guid]::NewGuid().ToString('N')
if ($movieIngress) {
    $nonce = $movieNonce
    $movieSchema = if ($movieMode -ceq 'play') {'TTV-AGY-MOVIE-PLAY-V1'} else {'TTV-AGY-MOVIE-CHECK-V1'}
    $movieBytes = [Text.UTF8Encoding]::new($false).GetBytes((@{
        schema=$movieSchema; request_id=$nonce; source_commit=$commit
        title=$movieTitle; year=$movieYear
    } | ConvertTo-Json -Compress))
    if ($movieBytes.Length -gt 2048) { throw 'E1_DYNAMIC_INPUT_TOO_LARGE' }
    $movieStream = [IO.File]::Open($movieInput,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $movieStream.Write($movieBytes,0,$movieBytes.Length); $movieStream.Flush($true) }
    finally { $movieStream.Dispose() }
    Write-Output 'E1_DYNAMIC_INPUT_ACCEPTED'
}
if ($manifestSha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw 'HOSTOPS_OWNER_OPS_MANIFEST_SHA_INVALID_BEFORE_SUBMIT' }
$request = [ordered]@{
    schema = 'TTV-LAPTOP-HOSTOPS-REQUEST-V1'
    nonce = $nonce
    source_commit = $commit
    manifest_path = $manifestRel
    manifest_sha256 = $manifestSha256
    requested_utc_epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}
$bytes = [Text.UTF8Encoding]::new($false).GetBytes(($request | ConvertTo-Json -Compress))
if ($bytes.Length -gt 1024) { throw 'HOSTOPS_OWNER_OPS_REQUEST_TOO_LARGE' }
$temp = Join-Path $inbox ('request-' + $nonce + '.tmp')
[IO.File]::WriteAllBytes($temp, $bytes)
[IO.File]::Move($temp, $requestFile)
Start-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
Write-Output 'HOSTOPS_OWNER_OPS=OWNER_TASK_TRIGGERED'
# A maintenance transaction may include two independently bounded health
# observations and rollback. The former 200 s bound expired during recovery
# and mislabeled the completed Owner-side operation as an unknown effect.
# Diagnostic jobs retain the short bound; no retry is issued on expiry.
$waitSeconds = if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-g1-rca-install.ps1' -and $manifest.script_sha256 -ceq 'cb2d55d1e7d0933030e547de68c1ea090ccfe109410c7fd0c79f921099a7f281') { 380 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd19-prosody-transfer.ps1' -and $manifest.script_sha256 -ceq '40350d80371f608270d8f04ff670556982589ab760f3017d7d8fef7864ca94ed') { 520 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd19-dual-reference-demo.ps1' -and $manifest.script_sha256 -ceq '3934cf6b5dea8494bd487a12163e15749d4648046b1536767c9d52a703bdaf5b') { 280 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd18-dialogue-audition.ps1' -and $manifest.script_sha256 -ceq 'bd7843b943e17dcd079bf87dadd20672881e8be559c1c85a7a623fb798d1ea02') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-multisub-benchmark.ps1' -and $manifest.script_sha256 -ceq 'cfb498e97226905b82d8e5e880ff2fb2f0e84f341a29f5e039260e72f10e1eac') { 850 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/agy-r1b-fixture.ps1' -and $manifest.script_sha256 -ceq 'e2ba006575c47b20f4eaad79f827b32eb995c5613cb5098c0b64186c17e6e819') { 1050 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-ef-r04c-live.ps1' -and $manifest.script_sha256 -ceq '54c1d35d0517e0fb9fa75eb62b44d42ffabea1472133fc745995e92a5927a875') { 750 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/bt09d-asr-crosscheck.ps1') { 1500 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/bt09-movie-audio-qa.ps1') { 1500 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1') { 1200 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-breeder-checkpoint-readonly.ps1' -and $manifest.script_sha256 -ceq '9700f4cf5b2f61492b0f81f90ddfa45ffc05dfa3650e3d4575f570ca49588d17') { 450 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-cinematic-demo.ps1' -and $manifest.script_sha256 -ceq '3c2745938cbd6f2c1b766bb0db53014f0df901301bdd45cbfc8f08a9d453060a') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r3b-demo.ps1' -and $manifest.script_sha256 -ceq 'bb9611db0070852ca4fe998c30caf546c1147f3a0b72aaf02e6e600f3f80a0b8') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r4b-demo.ps1' -and $manifest.script_sha256 -ceq '72bfefe1d332ce98e536f0bf030b66d17c8eeec2757d14f0c4fb9f0880ea0089') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r4c-demo.ps1' -and $manifest.script_sha256 -ceq 'a44392c84ee4b8c244134d138241114d2049b12b3262e27e4f21dcae317852d4') { 560 } elseif ($manifest.category -ceq 'owner-maintenance') { 600 } else { 200 }
for ($i=0; $i -lt $waitSeconds; $i++) {
    Start-Sleep -Seconds 1
    if (-not (Test-Path -LiteralPath $receiptFile -PathType Leaf)) { continue }
    $item = Get-Item -LiteralPath $receiptFile -Force
    if ($item.Length -gt 512 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
    $receipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
        $receipt.nonce -cne $nonce -or
        $receipt.source_commit -cne $commit) { continue }


    if ($manifest.operation -ceq 'g1-encoding-recover') {
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'G1_ENCODING_OWNER_FAILED'}
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 512 -or $item.Length -le 0 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G1_ENCODING_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G1_ENCODING_[A-Z0-9_]{3,120}$'){throw 'G1_ENCODING_RECEIPT_UNBOUND'}
        Write-Output ('G1_ENCODING_OWNER_RESULT='+$v.reason)
        return
    }

    if ($receipt.operation -ceq 'owner-avd19-prosody-transfer') {
        if($receipt.result -cne 'SUCCESS'){throw 'AVD19_OWNER_FAILED'}
        $f=Join-Path $outbox ('avd19-prosody-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD19_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD19-PROSODY-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'AVD19_SUMMARY_UNBOUND'}
        Write-Output ('AVD19_PROSODY_TRANSFER='+($v.summary|ConvertTo-Json -Depth 12 -Compress))
        Write-Output ('AVD19_PROSODY_FOLDER=TorrentTV-AVD19-Prosody-'+$nonce)
        if($v.summary.status -cne 'PASS'){throw 'AVD19_DEMO_NOT_PASS'}
        return
    }

    if ($receipt.operation -ceq 'owner-avd19-dual-reference-demo') {
        if($receipt.result -cne 'SUCCESS'){throw 'AVD19_OWNER_FAILED'}
        $f=Join-Path $outbox ('avd19-dual-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD19_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD19-DUAL-REFERENCE-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'AVD19_SUMMARY_UNBOUND'}
        Write-Output ('AVD19_DUAL_REFERENCE='+($v.summary|ConvertTo-Json -Depth 12 -Compress))
        Write-Output ('AVD19_DEMO_FOLDER=TorrentTV-AVD19-Voices-'+$nonce)
        if($v.summary.status -cne 'PASS'){throw 'AVD19_DEMO_NOT_PASS'}
        return
    }

    if ($receipt.operation -ceq 'owner-native-retry-unlock' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('native-retry-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-NATIVE-RETRY-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_]{3,80}$'){throw 'NATIVE_RETRY_RECEIPT_UNBOUND'}
        Write-Output ('NATIVE_RETRY_STATUS='+$v.status)
    }
    if ($receipt.operation -ceq 'owner-mutiny-source-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'MUTINY_SOURCE_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('mutiny-source-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MUTINY-SOURCE-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 80){throw 'MUTINY_SOURCE_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^MUTINY_[A-Z_0-9]+=[A-Za-z0-9_,=.-]+$'){throw 'MUTINY_SOURCE_READ_INVALID'};Write-Output $line}
        return
    }
    if ($receipt.operation -ceq 'owner-sdh-clean-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'SDH_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('sdh-clean-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-SDH-CLEAN-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 80){throw 'SDH_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^SDH_[A-Z_0-9]+=[A-Za-z0-9_]+$'){throw 'SDH_READ_INVALID'};Write-Output $line}
        if(@($v.lines|Where-Object{$_ -clike 'SDH_AUDIT_ERROR=*'}).Count -gt 0){throw 'SDH_READ_INCOMPLETE'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr318-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR318_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr318-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR318-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 2 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR318_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR318_INSTALL_STATUS='+$v.status)
        Write-Output ('PR318_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR318_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 2 -or $v.status -cnotin @('PASS_TWO_MODULES_FRESH_OWNER','PASS_TWO_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR318_OWNER_HOLD'}
        Write-Output 'PR318_OWNER_TWO_MODULES_VERIFIED_BEFORE_APK'
        & (Join-Path $env:GITHUB_WORKSPACE 'hostops/jobs/g1-sdh-r2-318-tv-install.ps1')
        if(!$?){throw 'PR318_TV_INSTALL_FAILED'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr317-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR317_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr317-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR317-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 2 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR317_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR317_INSTALL_STATUS='+$v.status)
        Write-Output ('PR317_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR317_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 2 -or $v.status -cnotin @('PASS_TWO_MODULES_FRESH_OWNER','PASS_TWO_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR317_OWNER_HOLD'}
        Write-Output 'PR317_OWNER_ONLY_EXISTING_APK_UNCHANGED'
        return
    }
    if ($receipt.operation -ceq 'owner-pr316-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR316_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr316-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR316-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 3 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR316_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR316_INSTALL_STATUS='+$v.status)
        Write-Output ('PR316_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR316_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 3 -or $v.status -cnotin @('PASS_THREE_MODULES_FRESH_OWNER','PASS_THREE_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR316_OWNER_HOLD'}
        Write-Output 'PR316_OWNER_ONLY_EXISTING_APK_UNCHANGED'
        return
    }
    if ($receipt.operation -ceq 'owner-mutiny-reset-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'MUTINY_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('mutiny-reset-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MUTINY-RESET-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 60){throw 'MUTINY_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^MUTINY_[A-Z_0-9]+=[A-Za-z0-9_,=]+$'){throw 'MUTINY_READ_INVALID'};Write-Output $line}
        return
    }
    if ($receipt.operation -ceq 'owner-pr315-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR315_OWNER_OPERATION_FAILED_NO_TV_INSTALL'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr315-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR315-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 20){throw 'PR315_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR315_INSTALL_STATUS='+$v.status)
        Write-Output ('PR315_INSTALL_MODULES='+$v.installed)
        if($v.installed -ne 20 -or $v.status -cnotin @('PASS_TWENTY_MODULES_FRESH_OWNER','PASS_TWENTY_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR315_OWNER_HOLD_NO_TV_INSTALL'}
        & (Join-Path $env:GITHUB_WORKSPACE 'hostops/jobs/g1-rst-315-tv-install.ps1')
        if(!$?){throw 'PR315_TV_INSTALL_FAILED'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr313-install' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr313-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR313-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 4){throw 'PR313_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR313_INSTALL_STATUS='+$v.status)
        Write-Output ('PR313_INSTALL_MODULES='+$v.installed)
    }
    if ($receipt.operation -ceq 'g1-owner-session-benchmark') {
        if($receipt.result -cne 'SUCCESS'){throw 'G1_BENCHMARK_OWNER_FAILED'}
        $f=Join-Path $outbox ('g1-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G1_BENCHMARK_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G1-READONLY-BENCHMARK-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'G1_BENCHMARK_SUMMARY_UNBOUND'}
        Write-Output ('G1_BENCHMARK_OWNER_READONLY='+($v.summary|ConvertTo-Json -Depth 15 -Compress))
        return
    }

    if($manifest.operation -ceq 'owner-avd18-dialogue-audition'){
        $f=Join-Path $outbox ('avd18-audition-'+$nonce+'.json')
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){
            if(Test-Path -LiteralPath $f -PathType Leaf){
                $item=Get-Item -LiteralPath $f -Force
                if($item.Length -gt 0 -and $item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                    $failure=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
                    if($failure.schema -ceq 'TTV-AVD18-AUDITION-V1' -and $failure.nonce -ceq $nonce -and $failure.status -ceq 'FAILED' -and $failure.stage -cin @('PYTHON_START','BASELINE_MODULES','SDK_PROFILE','DIALOGUE_REPORT','SAMPLE_SELECTION','MODEL_PREPARE','SYNTHESIS','OUTPUT_VERIFY')){
                        Write-Output ('AVD18_AUDITION_FAILURE_STAGE='+$failure.stage)
                    }
                }
            }
            throw 'AVD18_AUDITION_FAILED_NO_RETRY'
        }
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD18_AUDITION_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD18-AUDITION-V1' -or $v.nonce -cne $nonce -or $v.status -cne 'PASS' -or $v.strategy -cne 'SAMPLING' -or $v.pool_count -ne 85 -or $v.phrase_eligible -ne 25 -or $v.baseline_reused -ne 12 -or $v.sampling_temperature -notin @(0.65,0.8) -or $v.sampling_default -lt 0 -or $v.sampling_default -gt 2 -or $v.median_delta_ms -lt -30000 -or $v.median_delta_ms -gt 30000 -or $v.samples -ne 33 -or $v.selected -lt 1 -or $v.selected -gt 6 -or $v.wav_count -ne 4*$v.selected+4 -or $v.fit_better -lt 0 -or $v.fit_worse -lt 0 -or $v.fit_equal -lt 0 -or $v.fit_better+$v.fit_worse+$v.fit_equal -ne 2*$v.selected){throw 'AVD18_AUDITION_SUMMARY_DRIFT'}
        Write-Output ('AVD18_AUDITION_STRATEGY='+$v.strategy)
        Write-Output ('AVD18_AUDITION_BASELINE_REUSED='+$v.baseline_reused)
        Write-Output ('AVD18_AUDITION_DEFAULT_TEMP='+$v.sampling_default)
        Write-Output ('AVD18_AUDITION_CANDIDATE_TEMP='+$v.sampling_temperature)
        Write-Output ('AVD18_AUDITION_MEDIAN_DELTA_MS='+$v.median_delta_ms)
        Write-Output ('AVD18_AUDITION_POOL_COUNT='+$v.pool_count)
        Write-Output ('AVD18_AUDITION_PHRASE_ELIGIBLE='+$v.phrase_eligible)
        Write-Output ('AVD18_AUDITION_SAMPLES='+$v.samples)
        Write-Output ('AVD18_AUDITION_SELECTED='+$v.selected)
        Write-Output ('AVD18_AUDITION_WAV_COUNT='+$v.wav_count)
        Write-Output ('AVD18_AUDITION_FIT_BETTER='+$v.fit_better)
        Write-Output ('AVD18_AUDITION_FIT_WORSE='+$v.fit_worse)
        Write-Output ('AVD18_AUDITION_FIT_EQUAL='+$v.fit_equal)
        Write-Output ('AVD18_AUDITION_OUTPUT_FOLDER=TorrentTV-AVD18-Audition-'+$nonce)
        Write-Output 'AVD18_AUDITION_PRIVATE_WAVS_VERIFIED'
        return
    }
    if($manifest.operation -ceq 'owner-avd18-sherlock-dialogue-read'){
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'AVD18_OWNER_OPERATION_FAILED_NO_RETRY'}
        $f=Join-Path $outbox ('avd18-dialogue-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD18_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD18-DIALOGUE-RESULT-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^[A-Z_]{3,64}$'){throw 'AVD18_SUMMARY_DRIFT'}
        Write-Output ('AVD18_DIALOGUE_STATUS='+$v.status)
        if($v.status -cin @('PRIVATE_REPORT_CREATED','EXISTING_REPORT')){
            if($v.paired_cues -isnot [ValueType] -or $v.paired_cues -lt 1 -or $v.examples -isnot [ValueType] -or $v.examples -lt 1 -or $v.examples -gt 36 -or $v.examples -gt $v.paired_cues -or $v.index_complete -isnot [bool]){throw 'AVD18_SUMMARY_COUNTS_INVALID'}
            Write-Output ('AVD18_PAIRED_CUES='+$v.paired_cues)
            Write-Output ('AVD18_EXAMPLES='+$v.examples)
            Write-Output ('AVD18_INDEX_COMPLETE='+$v.index_complete)
        }
        Write-Output 'AVD18_OWNER_READBACK_COMPLETE'
        return
    }
    if ($receipt.operation -ceq 'owner-movie-ingress-helper-repair') {
        $file=Join-Path $outbox ('movie-helper-'+$nonce+'.json')
        if(Test-Path -LiteralPath $file -PathType Leaf){
            $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-MOVIE-HELPER-REPAIR-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^MOVIE_[A-Z0-9_]{3,70}$'){Write-Output ('MOVIE_HELPER_RESULT='+$v.reason)}
        }
    }
    if ($receipt.operation -ceq 'owner-current-film-retest-reset') {
        $f=Join-Path $outbox ('retest-result-'+$nonce+'.json')
        if(Test-Path -LiteralPath $f -PathType Leaf){
            $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
            if($v.schema -ceq 'TTV-RETEST-RESULT-V2' -and $v.nonce -ceq $nonce){
                foreach($key in @('status','phase','prior','registry','reason')){
                    if([string]$v.$key -cmatch '^[A-Z0-9_]{2,100}$'){Write-Output ('HOSTOPS_RETEST_'+$key.ToUpperInvariant()+'='+$v.$key)}
                }
                if([int]$v.jobs -ge -1 -and [int]$v.jobs -le 3){Write-Output ('HOSTOPS_RETEST_JOBS='+$v.jobs)}
            }
        }
    }
    if ($receipt.operation -ceq 'owner-g1-delta-1124') {
        $file = Join-Path $outbox ('g1-delta-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'TTV-G1-DELTA-V1' -and $v.nonce -ceq $nonce -and
                    $v.source -ceq '5e3ce11f76828daa2d5aa72cacc7514e74dc152e' -and
                    $v.status -cin @('SUCCESS','HOLD') -and
                    $v.phase -cin @('PREFLIGHT','STAGE','OFFLINE_CHECK','BACKUP','APPLY','START','DONE') -and
                    $v.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                    Write-Output ('HOSTOPS_G1_DELTA_STATUS=' + $v.status)
                    Write-Output ('HOSTOPS_G1_DELTA_PHASE=' + $v.phase)
                    Write-Output ('HOSTOPS_G1_DELTA_REASON=' + $v.reason)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-cinematic-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-demo-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-DEMO-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 6){
                    $names=@('MA-01-Original.wav','MA-02-Cinematic.wav','MA-03-Expressive.wav','HM-01-Original.wav','HM-02-Cinematic.wav','HM-03-Expressive.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_SIX_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r3b-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r3b-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-R3B-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 4){
                    $names=@('MA-R3B-01-Rhythm.wav','MA-R3B-02-Phrasing.wav','HM-R3B-01-Rhythm.wav','HM-R3B-02-Phrasing.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R3B-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_R3B_FOUR_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r4b-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r4b-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-R4B-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 6){
                    $names=@('MA-R4B-T065.wav','MA-R4B-T080.wav','MA-R4B-T095.wav','HM-R4B-T065.wav','HM-R4B-T080.wav','HM-R4B-T095.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R4B-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_R4B_SIX_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r4c-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r4c-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD17_R4C_RECEIPT_INVALID'}
            $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
            if($v.schema -cne 'TTV-AVD17-R4C-V1' -or $v.nonce -cne $nonce -or $v.status -cne 'PASS' -or $v.profile_unchanged -ne $true -or @($v.rows).Count -ne 6 -or @($v.outputs).Count -ne 2){throw 'AVD17_R4C_RECEIPT_INVALID'}
            foreach($name in @('MA-R4B-T065.wav','MA-R4B-T080.wav','MA-R4B-T095.wav','HM-R4B-T065.wav','HM-R4B-T080.wav','HM-R4B-T095.wav','MA-R4C-Cinematic.wav','HM-R4C-Cinematic.wav')){
                $row=@(@($v.rows)+@($v.outputs)|Where-Object {$_.file -ceq $name})
                if($row.Count -ne 1 -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].f0_hz -lt 60 -or $row[0].f0_hz -gt 450 -or $row[0].f0_span_st -lt 0 -or $row[0].f0_span_st -gt 40 -or $row[0].clipping -ne 0){throw 'AVD17_R4C_ROW_INVALID'}
                if($name -like '*-R4C-*' -and ($row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].source_sha256 -cnotmatch '^[a-f0-9]{64}$')){throw 'AVD17_R4C_HASH_INVALID'}
                Write-Output ('AVD17_ACOUSTIC='+($row[0]|ConvertTo-Json -Depth 5 -Compress))
            }
            Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R4C-'+$nonce)
            Write-Output 'AVD17_R4C_TWO_WAV_RECEIPT_PASS'
        }
    }
    if ($receipt.operation -cin @('owner-g1-neon-training-r2','owner-flow3-attempt-readonly','owner-r05-handoff-delta-resume','owner-r04-tv-pair-resume','owner-breeder-handoff-resume','owner-breeder-handoff-audit','owner-e2-existing-receipt','owner-e2-metadata-sync','report-bridge-clayface','clayface-handoff-audit','owner-agy-movie','owner-odyssey-en-stage-1124','owner-p3-gate-readonly-1124','agy-odyssey-trained-search-1124','agy-trained-search-readout-1124','agy-odyssey-direct-test-c-1124','agy-neon-indexed-search-1124','agy-neon-indexed-readout-1124','agy-spiderman-model-compare-1124','agy-spiderman-browser-readout-1124','agy-hydrogen-tooltrace-1124','opensubtitles-spiderman-http-control-1124','agy-browser-native-preflight-1124','agy-native-browser-interactive-1124','agy-native-browser-readout-1124','owner-g21-r4-reconcile','owner-g21-r4-acceptance','owner-g21-r5-acceptance','owner-g2-sintel-library-once','owner-g2-speed-first-bunny','owner-g2-deploy-readout','owner-g2-deploy-delta','owner-g2-start-applied','owner-g2-production-once','owner-g2-production-readout','owner-g2-production-resume','owner-g2-finalize','owner-g2-finalize-reconcile','owner-g2-finalize-chain','owner-flow3-overlay-readout','owner-flow3-overlay-apply','owner-flow3-overlay-resume','owner-flow3-dual-preflight','owner-flow3-dual-apply','owner-flow3-agy-metadata-once','owner-flow3-agy-denial-readout','owner-flow3-agy-r2-replay','owner-flow3-agy-context','owner-flow3-denial-marker-reconcile','owner-flow3-post-human-verification','owner-flow3-g2-marker-repair','owner-flow3-training-audit','owner-g21-r4-readout','agy-native-browser-srt-qa-1124','agy-browser-headless-control-1124','agy-browser-headless-restore-1124')) {
        $file = Join-Path $outbox ('odyssey-stage-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^[A-Z0-9_]{3,90}$') {
                    Write-Output ('HOSTOPS_ODYSSEY_STAGE=' + $v.reason)
                    if($receipt.operation -ceq 'owner-flow3-attempt-readonly' -and $v.reason -ceq 'W_AF8_COMPLETE'){
                        foreach($lane in @('metrics','binding')){
                            if(!$v.PSObject.Properties[$lane] -or [string]$v.$lane -cnotmatch '^[0-9X]{1,10}(_[0-9X]{1,10}){23}$'){throw 'AF8_METRIC_INVALID'}
                            Write-Output ('AF8_'+$lane.ToUpperInvariant()+'='+[string]$v.$lane)
                        }
                    }
                }
            }
        }
    }

    if ($receipt.operation -ceq 'owner-flow3-dual-apply') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($receipt.result -cne 'SUCCESS' -or $v.nonce -cne $nonce -or $v.reason -cne 'FLOW3_DUAL_OWNER_APPLY_PASS_U5_HASH10_FRESH_OWNER'){Write-Output 'FLOW3_DUAL_TV_INSTALL_NOT_RUN_OWNER_HOLD';return}
        # Existing manual playback remains compatible during the short rollout.
        # If a new Human play arrives, do not interrupt it.
        $currentDevice=Flow3DualTvRead $oldsha
        if($currentDevice -cne $dualDevice){throw 'DUAL_TV_DEVICE_DRIFT'}
        if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newsha){throw 'DUAL_APK_DRIFT'}
        $intent=Join-Path $rollback 'install-intent.json'
        $bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-FLOW3-DUAL-INSTALL-INTENT-V1';owner_nonce=$nonce;preflight_nonce=$preNonce;old_sha256=$oldsha;new_sha256=$newsha;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress))
        $fs=[IO.File]::Open($intent,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
        # One in-place package replacement. No uninstall, clear data, launch or wake.
        $result=@(& $adb -s $dualDevice install -r $apk 2>&1)
        $exitCode=$LASTEXITCODE
        if($exitCode -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){Write-Output 'FLOW3_DUAL_INSTALL_UNCERTAIN_NO_REPLAY';return}
        $verifyDevice=Flow3DualTvRead $newsha
        if($verifyDevice -cne $dualDevice){throw 'DUAL_TV_READBACK_DEVICE'}
        [IO.File]::WriteAllText((Join-Path $rollback 'installed.json'),(@{schema='TTV-FLOW3-DUAL-INSTALLED-V1';owner_nonce=$nonce;preflight_nonce=$preNonce;new_sha256=$newsha;data_clear=$false;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        Write-Output 'FLOW3_DUAL_TV_INSTALL_PASS_HASH_DATA_PRESERVED'
        Write-Output 'FLOW3_DUAL_SYNC_PASS'
        return
    }

    if ($receipt.operation -ceq 'owner-flow3-dual-preflight') {
        # Runner can see the private APK cache and existing paired ADB; Owner
        # can see its installed source. Neither side mutates the active app.
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($receipt.result -cne 'SUCCESS' -or $v.nonce -cne $nonce -or $v.reason -cne 'FLOW3_DUAL_PREFLIGHT_READY_HASH10_U5_R1_HB1'){
            Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_NOT_RUN_OWNER_HOLD'
            return
        }
        $candidate='d93ca6bfaa25279402ee13a2bc8960d61992c6a4'
        $sha='9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa'
        $cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
        $stage=Join-Path $cache ('flow3-dual-staged\'+$candidate)
        $apk=Join-Path $stage 'app-armeabi-v7a-debug.apk'
        $meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt')
        foreach($line in @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=52ab2df11bc54749ad7ad3d8771e2f0ce1f9550f','variant=app-armeabi-v7a-debug.apk',('sha256='+$sha),'device_installed=no')){
            if($meta -cnotcontains $line){throw 'FLOW3_DUAL_STAGE_RECEIPT_DRIFT'}
        }
        if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'FLOW3_DUAL_APK_DRIFT'}
        Write-Output 'FLOW3_DUAL_STAGED_APK_SHA256_PASS'
        $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
        $devices=@(& $adb devices 2>$null)
        $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
        if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){Write-Output 'FLOW3_DUAL_TV_HOLD_ADB_UNAVAILABLE';return}
        $serial=($auth[0] -split '\s+')[0]
        if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'FLOW3_DUAL_TV_MODEL'}
        $abi=((& $adb -s $serial shell getprop ro.product.cpu.abilist 2>$null)|Out-String).Trim()
        if($LASTEXITCODE -ne 0 -or ($abi -split ',') -cnotcontains 'armeabi-v7a'){throw 'FLOW3_DUAL_TV_ABI'}
        $pkg='com.spacesarmat.omp.test'
        $act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
        if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_TV_ACTIVITY'}
        $playing=@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count -gt 0
        $paths=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
        if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){Write-Output 'FLOW3_DUAL_TV_HOLD_OLD_APK_LAYOUT';return}
        $remote=$Matches[1]
        # Retain actual old base APK privately for rollback, no device writes.
        $rollback=Join-Path $cache ('flow3-dual-rollback\'+$nonce)
        New-Item -ItemType Directory -Path $rollback -ErrorAction Stop|Out-Null
        $old=Join-Path $rollback 'previous-base.apk'
        & $adb -s $serial pull $remote $old 2>$null|Out-Null
        if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $old -PathType Leaf)){throw 'FLOW3_DUAL_TV_OLD_APK_READ'}
        $oldsha=(Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant()
        $tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($tool.Count -ne 1){throw 'FLOW3_DUAL_SDK_TOOLS'}
        $signer=Join-Path $tool[0].FullName 'apksigner.bat'
        $aapt=Join-Path $tool[0].FullName 'aapt2.exe'
        $jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($jdk.Count -ne 1){throw 'FLOW3_DUAL_JAVA'}
        $env:JAVA_HOME=$jdk[0].FullName
        function Cert([string]$file){
            $lines=@(& $signer verify --print-certs $file 2>$null)
            if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_SIGNATURE'}
            $digests=@($lines|ForEach-Object{if($_ -match '^Signer #\d+ certificate SHA-256 digest: ([0-9a-fA-F]{64})$'){$Matches[1].ToLowerInvariant()}})
            if($digests.Count -ne 1){throw 'FLOW3_DUAL_APK_SIGNER_COUNT'}
            return $digests[0]
        }
        function Version([string]$file){
            $lines=@(& $aapt dump badging $file 2>$null)
            if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_BADGING'}
            $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
            if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'FLOW3_DUAL_APK_PACKAGE'}
            return [long]$Matches[1]
        }
        $oldcert=Cert $old;$newcert=Cert $apk
        $oldver=Version $old;$newver=Version $apk
        $proof=@{schema='TTV-FLOW3-DUAL-TV-PREFLIGHT-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;old_sha256=$oldsha;old_version=$oldver;new_version=$newver;signer_match=($oldcert -ceq $newcert);player_foreground=$playing;observed_utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
        [IO.File]::WriteAllText((Join-Path $rollback 'preflight.json'),($proof|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        if($oldcert -cne $newcert){Write-Output 'FLOW3_DUAL_TV_HOLD_SIGNER_MISMATCH';return}
        if($newver -lt $oldver){Write-Output 'FLOW3_DUAL_TV_HOLD_VERSION_DOWNGRADE';return}
        if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
        Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_PASS_ARM32_SIGNER_VERSION_ROLLBACK'
        Write-Output ('FLOW3_DUAL_OLD_APK_SHA256='+$oldsha)
        return
    }

    if ($receipt.operation -ceq 'owner-g2-production-once') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if($receipt.result -cne 'SUCCESS' -or -not (Test-Path -LiteralPath $f -PathType Leaf)){throw 'G2_PROD_OWNER_RECEIPT_MISSING'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_PROD_LIBRARY_READY_AGY[0-9]+_TOTAL[0-9]+$'){
            Write-Output 'G2_PROD_NO_LAUNCH_RECONCILE_OWNER_RECEIPT'
            return
        }
        $dir=Join-Path $env:RUNNER_TEMP ('g2-production-'+$nonce)
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
        $files=[ordered]@{'owner_movie_flow.ps1'='cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09';'owner_movie_play.ps1'='3863ed82c0d81aa9c08feeca6318eac3b36c577e'}
        foreach($n in $files.Keys){
            $dest=Join-Path $dir $n
            Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/47c265fc908171ab18bb0707b2e26b014fb39d40/poc/p2-source/'+$n) -OutFile $dest -TimeoutSec 25
            $hash=(& git hash-object --no-filters -- $dest|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $hash -cne $files[$n]){throw 'G2_PROD_PLAY_SOURCE_DRIFT'}
        }
        $lr=Get-Content -LiteralPath (Join-Path $outbox ('g2-'+$nonce+'.library.json')) -Raw|ConvertFrom-Json
        if($lr.request_id -cne $nonce -or $lr.status -cne 'LIBRARY_READY' -or $lr.play -ne $true){throw 'G2_PROD_RECEIPT_BINDING'}
        if($lr.torrent_hash -ceq 'c9e15763f722f23e98a29decdfae341b98d53056'){Write-Output 'G2_PROD_FIXTURE=COSMOS_LAUNDROMAT'}
        elseif($lr.torrent_hash -ceq 'dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c'){Write-Output 'G2_PROD_FIXTURE=BIG_BUCK_BUNNY'}
        else{throw 'G2_PROD_FIXTURE_UNVERIFIED'}
        Write-Output 'G2_PROD_PLAY_SOURCE_PINNED'
        & pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $dir 'owner_movie_flow.ps1') -RequestId $nonce
        if($LASTEXITCODE -ne 0){throw 'G2_PROD_PLAY_HOLD_NO_REPLAY'}
        return
    }


    if ($receipt.operation -ceq 'owner-g2-production-resume') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if($receipt.result -cne 'SUCCESS' -or -not (Test-Path -LiteralPath $f -PathType Leaf)){throw 'G2_RESUME_RECEIPT_MISSING'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_RESUME_COSMOS_LIBRARY_READY_MS[0-9]+$'){Write-Output 'G2_RESUME_NO_LAUNCH';return}
        $pointer=Join-Path $outbox ('g2-resume-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $pointer
        if($item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G2_RESUME_POINTER'}
        $p=Get-Content -LiteralPath $pointer -Raw|ConvertFrom-Json
        if($p.schema -cne 'TTV-G2-RESUME-V1' -or $p.nonce -cne $nonce -or $p.request_id -cnotmatch '^[a-f0-9]{32}$' -or $p.fixture -cne 'COSMOS'){throw 'G2_RESUME_POINTER'}
        $lr=Get-Content -LiteralPath (Join-Path $outbox ('g2-'+$p.request_id+'.library.json')) -Raw|ConvertFrom-Json
        if($lr.request_id -cne $p.request_id -or $lr.status -cne 'LIBRARY_READY' -or $lr.play -ne $true -or $lr.torrent_hash -cne 'c9e15763f722f23e98a29decdfae341b98d53056'){throw 'G2_RESUME_LIBRARY_BINDING'}
        $dir=Join-Path $env:RUNNER_TEMP ('g2-resume-'+$nonce)
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
        $files=[ordered]@{'owner_movie_flow.ps1'='cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09';'owner_movie_play.ps1'='3863ed82c0d81aa9c08feeca6318eac3b36c577e'}
        foreach($n in $files.Keys){
            $dest=Join-Path $dir $n
            Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/47c265fc908171ab18bb0707b2e26b014fb39d40/poc/p2-source/'+$n) -OutFile $dest -TimeoutSec 25
            $hash=(& git hash-object --no-filters -- $dest|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $hash -cne $files[$n]){throw 'G2_RESUME_PLAY_SOURCE_DRIFT'}
        }
        Write-Output 'G2_RESUME_ORIGINAL_REQUEST_PLAY_PINNED'
        & pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $dir 'owner_movie_flow.ps1') -RequestId $p.request_id
        if($LASTEXITCODE -ne 0){throw 'G2_RESUME_PLAY_HOLD_NO_REPLAY'}
        return
    }

    if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/g21-resume-help-readout.ps1' -and $receipt.result -ceq 'SUCCESS') {
        $file = Join-Path $outbox ('g21-agy-help-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -gt 0 -and $item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'G21_AGY_HELP_V1' -and $v.nonce -ceq $nonce -and @($v.lines).Count -le 24) {
                    foreach ($line in @($v.lines)) {
                        if ($line -isnot [string] -or $line.Length -gt 240 -or $line -match '[\x00-\x1F\x7F]') { throw 'G21_HELP_LINE_INVALID' }
                    }
                    foreach ($line in @($v.lines)) { Write-Output ('G21_AGY_HELP=' + $line) }
                }
            }
        }
    }
    if ($manifest.script_path -cin @('hostops/laptop-ops/operations/g21-training-full-report.ps1','hostops/laptop-ops/operations/g21-student-v2-readout.ps1') -and $receipt.result -ceq 'SUCCESS') {
        $file = Join-Path $outbox ('g21-full-report-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -gt 0 -and $item.Length -le 32768 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'G21_TRAINING_FULL_REPORT_V1' -and $v.nonce -ceq $nonce -and @($v.lines).Count -le 100) {
                    foreach ($line in @($v.lines)) {
                        if ($line -isnot [string] -or $line -cnotmatch '^G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}$') { throw 'G21_FULL_REPORT_LINE_INVALID' }
                    }
                    foreach ($line in @($v.lines)) { Write-Output $line }
                }
            }
        }
    }
    if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('brain-handoff-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 262144 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BRAIN_HANDOFF_BOUND'}
        $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        $nums=@('events','invalid','timed','elapsed','download','first_mcp_ms','last_mcp_ms','mcp_outcomes','final_chars','actions','recipe_steps','artifacts','cues','title_language','exact','sync','denied')
        $fields=@('schema','nonce','source','original_source','mode','state','model_status','model_release','recipe_codes','error_kind','result_code','trace')+$nums
        if((@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($fields|Sort-Object)-join ',') -or $v.schema -cne 'TTV-BRAIN-HANDOFF-V1' -or $v.nonce -cne $nonce -or $v.source -cne $commit -or $v.original_source -cnotmatch '^[a-f0-9]{40}$'){throw 'BRAIN_HANDOFF_SCHEMA'}
        if($v.mode -cnotmatch '^(LIVE|REPLAY)$' -or $v.state -cnotmatch '^(MODEL_REPORT_PRESENT|MODEL_REPORT_MISSING)$' -or $v.error_kind -cnotmatch '^(NONE|KEYERROR|VALUEERROR|TYPEERROR|NAMEERROR|ATTRIBUTEERROR|OSERROR|PERMISSIONERROR|FILENOTFOUNDERROR|RUNTIMEERROR|TIMEOUTERROR|UNICODEERROR|JSONDECODEERROR|OTHER_ERROR)$' -or $v.result_code -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'BRAIN_HANDOFF_ENUM'}
        if($v.model_status -cnotmatch '^(CANDIDATE_DOWNLOADED|NO_PLAUSIBLE_CANDIDATE|ACCESS_BLOCKED|AUTH_REQUIRED|DOWNLOAD_FAILED|TOOL_UNAVAILABLE|UNKNOWN|NOT_REPORTED)$' -or $v.model_release -cnotmatch '^(EXACT_METADATA|EVIDENCED_COMPATIBLE|UNKNOWN|CONFLICT|NOT_REPORTED)$'){throw 'BRAIN_HANDOFF_MODEL_ENUM'}
        if($v.recipe_codes -isnot [array] -or @($v.recipe_codes).Count -gt 64){throw 'BRAIN_HANDOFF_RECIPE_COUNT'}
        foreach($x in $v.recipe_codes){if($x -isnot [string] -or $x -cnotmatch '^(LIST_TASK_TAB|NAVIGATE_PROVIDER|QUERY_TITLE_YEAR|FILTER_ENGLISH|MATCH_RELEASE|CHECK_DETAIL|BIND_CANDIDATE|DOWNLOAD_ONCE|COMPACT_DOM|AVOID_REPEAT_SNAPSHOT|STOP_ON_DENIAL|MARK_UNKNOWN_METADATA|CHECK_TIMELINE|HOST_VERIFY_FILE|FINAL_REPORT)$'){throw 'BRAIN_HANDOFF_RECIPE_CODE'}}
        if($v.mode -ceq 'REPLAY' -and ($manifest.arguments -notcontains '-ReplayBT04' -or $v.original_source -cne '4cd3124ac8c7102028ff0b1f079a5b3b522b15c9')){throw 'BRAIN_HANDOFF_REPLAY_DRIFT'}
        if($v.mode -ceq 'LIVE' -and ($manifest.arguments -contains '-ReplayBT04' -or $v.original_source -cne $commit)){throw 'BRAIN_HANDOFF_LIVE_DRIFT'}
        foreach($key in $nums){if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 2147483647){throw 'BRAIN_HANDOFF_NUM'}}
        if($v.trace -isnot [array] -or @($v.trace).Count -gt 2048 -or @($v.trace).Count -gt $v.events){throw 'BRAIN_HANDOFF_COUNT'}
        foreach($line in $v.trace){if($line -isnot [string] -or $line -cnotmatch '^[0-9]{1,8}:(-1|[0-9]{1,9}):(LIST_PAGES|SELECT_PAGE|NAVIGATE_PAGE|TAKE_SNAPSHOT|CLICK|FILL|PRESS_KEY|WAIT_FOR|EVALUATE_SCRIPT|READ_FILE|WRITE_FILE|RUN_SHELL_COMMAND|EXECUTE_COMMAND|LIST_NETWORK_REQUESTS|CALL_MCP_TOOL):(ERROR|OUTPUT|CALL)$'){throw 'BRAIN_HANDOFF_ROW'}}
        Write-Output ('HOSTOPS_BRAIN_HANDOFF_JSON='+($v|ConvertTo-Json -Depth 5 -Compress))
        Write-Output 'HOSTOPS_BRAIN_REPORT_FILE_VERIFIED'
    }
    if ($receipt.result -cne 'SUCCESS') {
        Write-Output 'HOSTOPS_OWNER_OPS=FAILED_NO_RETRY_PRIVATE_LOG'
        if ($receipt.operation -ceq 'owner-srt-parser-install') {
            $diagFile=Join-Path $outbox ('srt-parser-hold-'+$nonce+'.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-SRT-INSTALL-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                        Write-Output ('HOSTOPS_SRT_INSTALL_HOLD='+$diag.reason)
                    }
                }
            }
        }
        if ($receipt.diagnostic -cmatch '^OWNER_FULL_DIAG_FAILURE_PHASE=(REPLACE_FILES|OFFLINE_IMPORT|FRESH_OWNER_START|FULL_LOG_VERIFY)$') {
            Write-Output $receipt.diagnostic
        }
        if ($receipt.operation -ceq 'owner-g1-186-install') {
            $diagFile=Join-Path $outbox ('g1-186-hold-' + $nonce + '.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-G1-INSTALL-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                        Write-Output ('HOSTOPS_G1_INSTALL_HOLD=' + $diag.reason)
                    }
                }
            }
        }
        if ($receipt.operation -ceq 'owner-current-film-retest-reset') {
            $diagFile=Join-Path $outbox ('retest-hold-'+$nonce+'.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-RETEST-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,100}$') {
                        Write-Output ('HOSTOPS_RETEST_HOLD='+$diag.reason)
                    }
                }
            }
        }
        throw 'HOSTOPS_OWNER_OPS_OWNER_TASK_FAILED'
    }
    if ($receipt.operation -ceq 'owner-subtitle-reset-reconcile' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('reset-reconcile-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-RESET-RECONCILE-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $v.phase -cnotmatch '^[A-Z_]{3,80}$' -or $v.task -cnotin @('Running','Ready','Disabled','Unknown')){throw 'RESET_RECONCILE_UNBOUND'}
        foreach($key in @('reason','phase','task','cache','p2','inbox')){Write-Output ('RESET_RECONCILE_'+$key.ToUpperInvariant()+'='+$v.$key)}
    }
    if ($receipt.operation -ceq 'report-bridge-api-bt18') {
        $file=Join-Path $outbox ('report-bridge-api-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'RB_API_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-RB02-API-OWNER-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.original_source -cne 'ad010d992cd69cec1dc28185d538392efe8e04fe' -or $v.original_nonce -cne '25e73e80cfce49728e4f6c1402e6cefb' -or $v.state -cnotin @('HOLD','API_UPLOAD_VERIFIED') -or $v.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $v.tests -cnotin @('NOT_RUN','PASS','FAIL') -or $v.desktop_before -lt 0 -or $v.desktop_after -lt 0){throw 'RB_API_RECEIPT_BINDING'}
        if($v.state -ceq 'API_UPLOAD_VERIFIED'){
            if($v.tests -cne 'PASS' -or $v.reason -cne 'NONE' -or $v.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.file_count -lt 6 -or $v.file_count -gt 100 -or $v.bytes -le 0 -or $v.bytes -gt 5242880){throw 'RB_API_RECEIPT_RESULT'}
            if($v.probe_sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.desktop_before -ne 0 -or $v.desktop_after -ne 0){throw 'RB_API_DESKTOP_OFF_PROOF_INVALID'}
            Write-Output ('RB_API_PROBE_NONCE='+$nonce)
            Write-Output ('RB_API_PROBE_SHA256='+$v.probe_sha256)
            Write-Output ('RB_API_ZIP_SHA256='+$v.sha256)
            Write-Output ('RB_API_FILE_COUNT='+[int]$v.file_count)
            Write-Output ('RB_API_ZIP_BYTES='+[long]$v.bytes)
        } elseif($v.reason -ceq 'NONE'){throw 'RB_API_RECEIPT_HOLD_REASON'}
        Write-Output ('RB_API_TESTS='+$v.tests)
        Write-Output ('RB_API_DESKTOP_BEFORE='+[int]$v.desktop_before)
        Write-Output ('RB_API_DESKTOP_AFTER='+[int]$v.desktop_after)
        Write-Output ('RB_API_STATE='+$v.state)
        Write-Output ('RB_API_REASON='+$v.reason)
    }
    if ($receipt.operation -ceq 'report-bridge-bt18') {
        $file=Join-Path $outbox ('report-bridge-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'RB_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-REPORT-BRIDGE-OWNER-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.original_source -cne 'ad010d992cd69cec1dc28185d538392efe8e04fe' -or $v.original_nonce -cne '25e73e80cfce49728e4f6c1402e6cefb' -or $v.state -cnotin @('HOLD','LOCAL_EXPORT_PASS') -or $v.reason -cnotin @('INBOX_NOT_VISIBLE','INBOX_AMBIGUOUS','EXPORT_FAILED','NONE')){throw 'RB_RECEIPT_BINDING'}
        if($v.state -ceq 'LOCAL_EXPORT_PASS'){
            if($v.reason -cne 'NONE' -or $v.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.file_count -lt 6 -or $v.file_count -gt 100 -or $v.bytes -le 0 -or $v.bytes -gt 201326592){throw 'RB_RECEIPT_RESULT'}
            Write-Output ('RB_OWNER_ZIP_SHA256='+$v.sha256)
            Write-Output ('RB_OWNER_FILE_COUNT='+[int]$v.file_count)
            Write-Output ('RB_OWNER_ZIP_BYTES='+[long]$v.bytes)
        } elseif($v.reason -ceq 'NONE'){throw 'RB_RECEIPT_HOLD_REASON'}
        Write-Output ('RB_OWNER_STATE='+$v.state)
        Write-Output ('RB_OWNER_REASON='+$v.reason)
    }
    if ($receipt.operation -ceq 'owner-source-inventory-readonly') {
        $file=Join-Path $outbox ('source-inventory-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SOURCE_INVENTORY_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-OWNER-SOURCE-INVENTORY-V1' -or $v.nonce -cne $nonce){throw 'SOURCE_INVENTORY_RECEIPT_BINDING'}
        $expected=@('poc/p2-aisub/assumed_source_handoff.py','poc/p2-aisub/automatic_lean120_worker.py','poc/p2-aisub/cached_en_direct_handoff.py','poc/p2-aisub/cue_pipeline.py','poc/p2-aisub/lan_revision_feed.py','poc/p2-aisub/lean120_api.py','poc/p2-aisub/p4_tls.py','poc/p2-aisub/paired_activation.py','poc/p2-aisub/progressive_handoff.py','poc/p2-aisub/revision_delivery.py','poc/p2-aisub/translator_gateway.py','poc/p2-aisub/verified_source_manifest.py','poc/p2-aisub/verified_vietsub_ready.py','poc/p2-sub-discovery/agy_opensubtitles_acquisition.py','poc/p2-sub-discovery/agy_owner_warm_session.py','poc/p2-sub-discovery/agy_v13_browser_evidence.py','poc/p2-sub-discovery/agy_v13_native_producer.py','poc/p2-sub-discovery/automatic_vietsub_flow.py','poc/p2-sub-discovery/brain_english_inbox.py','poc/p2-sub-discovery/dual_subtitle_catalog.py','poc/p2-sub-discovery/local_en_direct.py','poc/p2-sub-discovery/matcher.py','poc/p2-sub-discovery/opensubtitles.py','poc/p2-sub-discovery/owner_full_flow_snapshot_v4.py','poc/p2-sub-discovery/owner_g2_discovery.py','poc/p2-sub-discovery/owner_g2_inbox.py','poc/p2-sub-discovery/owner_g2_support.py','poc/p2-sub-discovery/owner_g2_submit.py','poc/p2-sub-discovery/owner_movie_handoff.py','poc/p2-sub-discovery/owner_p3_p4_diagnostics.py','poc/p2-sub-discovery/owner_p3_p4_entrypoint.py','poc/p2-sub-discovery/owner_p3_p4_policy_r0.py','poc/p2-sub-discovery/owner_p3_p4_private_policy.py','poc/p2-sub-discovery/owner_p3_p4_runtime.py','poc/p2-sub-discovery/owner_r2_progressive_registry.py','poc/p2-sub-discovery/owner_r2_progressive_worker.py','poc/p2-sub-discovery/owner_r2_verified_processor.py','poc/p2-sub-discovery/owner_selected_file_resolver.py','poc/p2-sub-discovery/owner_session_bridge.py','poc/p2-sub-discovery/owner_torrserver_readonly.py','poc/p2-sub-discovery/owner_torrserver_embedded_en.py','poc/p2-sub-discovery/owner_torrserver_ffp_tracks.py','poc/p2-sub-discovery/owner_torrserver_subs.py','poc/p2-sub-discovery/owner_vietsub_pipeline.py','poc/p2-sub-discovery/p3_ingress_telemetry.py','poc/p2-sub-discovery/p3_owner_current_redmi.py','poc/p2-sub-discovery/p3_owner_replay_journal.py','poc/p2-sub-discovery/p3_owner_state_wiring.py','poc/p2-sub-discovery/p3_owner_state_wiring_r0.py','poc/p2-sub-discovery/p3_owner_state_wiring_r2.py','poc/p2-sub-discovery/p3_p4_media_key.py','poc/p2-sub-discovery/p3_p4_ready_registry.py','poc/p2-sub-discovery/p3_p4_shared_https_route.py','poc/p2-sub-discovery/p3_p4_shared_https_route_r0.py','poc/p2-sub-discovery/p3_redmi_current_state.py','poc/p2-sub-discovery/p3_signed_playback_signal.py','poc/p2-sub-discovery/p3_signed_signal_to_owner.py','poc/p2-sub-discovery/timed_translation.py','poc/p2-sub-discovery/translation_api_contract.py','poc/p2-sub-discovery/trusted_playback_to_owner.py','poc/p2-sub-discovery/verified_v3_processor.py','poc/p2-sub-discovery/vi_en_fallback.py','poc/p2-source/owner_movie_handoff.py','poc/p3-vietsub-trigger/activation_gate.py','poc/p2-aisub/translator_profile.json','poc/p2-sub-discovery/owner_embedded_smart_seek.py','poc/p2-aisub/voiceover_audio_lane.py','poc/p2-aisub/voiceover_audio_store.py','poc/p2-aisub/voiceover_fanout.py','poc/p2-aisub/voiceover_revision.py','poc/p2-aisub/voiceover_signed_offer.py','poc/p2-aisub/voiceover_vieneu.py')
        $keys=@($v.modules.PSObject.Properties.Name)
        if((($keys|Sort-Object) -join ',') -cne (($expected|Sort-Object) -join ',')){throw 'SOURCE_INVENTORY_SCOPE'}
        foreach($key in $expected){
            $digest=$v.modules.$key
            if($digest -cnotmatch '\A(?:MISSING|[a-f0-9]{40})\z'){throw 'SOURCE_INVENTORY_HASH_INVALID'}
            Write-Output ('OWNER_SOURCE_BLOB='+$key+'='+$digest)
        }
        $labels=@('g2-delta-before','g2-delta-after','g2-finalize-before','g2-finalize-after','flow3-overlay-before','flow3-overlay-after','flow3-dual-before','flow3-dual-after')
        if(((@($v.bridge_history.PSObject.Properties.Name)|Sort-Object) -join ',') -cne (($labels|Sort-Object) -join ',')){throw 'SOURCE_HISTORY_SCOPE'}
        foreach($key in $labels){
            $values=@($v.bridge_history.$key)
            if($values.Count -gt 8){throw 'SOURCE_HISTORY_COUNT'}
            foreach($digest in $values){
                if($digest -cnotmatch '\A[a-f0-9]{40}\z'){throw 'SOURCE_HISTORY_HASH'}
                Write-Output ('OWNER_BRIDGE_HISTORY='+$key+'='+$digest)
            }
        }
        foreach($field in @('inflight_count','active_lock_count')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt -1 -or [long]$v.$field -gt 1000000){throw 'SOURCE_INVENTORY_STATE_COUNT_INVALID'}
            Write-Output ('OWNER_SOURCE_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
        Write-Output 'OWNER_SOURCE_INVENTORY_READONLY_VERIFIED'
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly') {
        $file=Join-Path $outbox ('breeder-checkpoint-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BREEDER_CHECKPOINT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-BREEDER-CHECKPOINT-READ-V1' -or $v.nonce -cne $nonce){throw 'BREEDER_CHECKPOINT_RECEIPT_INVALID'}
        foreach($field in @('status','final','first_origin','p4_cursor_source')){
            if($v.$field -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BREEDER_CHECKPOINT_CODE_INVALID'}
            Write-Output ('BREEDER_CHECKPOINT_'+$field.ToUpperInvariant()+'='+$v.$field)
        }
        foreach($field in @('en_cues','revision','windows','translated_cues','post_resume_revision_200','post_resume_revision_204','original_claims','original_done','original_blocked','new_session_events')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1000000){throw 'BREEDER_CHECKPOINT_COUNT_INVALID'}
            Write-Output ('BREEDER_CHECKPOINT_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly' -and $v.status -cin @('QA_STRUCTURE_VERIFIED','QA_EXPORT_READY')) {
        foreach($field in @('question','negation','numeric','compression','expansion','cpl42','cps17','cps30','lines2','unchanged','risk_cues')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1240){throw 'BREEDER_QA_COUNT_INVALID'}
            Write-Output ('BREEDER_QA_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly' -and $v.status -clike 'BENCH_*' -and $v.PSObject.Properties['medium_ms']) {
        foreach($tag in @('baseline','medium','neon')){
            foreach($key in @('ms','cues','cps17','cps30','cpl42','literal','lines2','route')){
                $field=$tag+'_'+$key
                if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1000000){throw 'BENCH_COUNT_INVALID'}
                Write-Output ('BREEDER_BENCH_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-en-resume') {
        $file=Join-Path $outbox ('breeder-en-resume-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BREEDER_RESUME_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if($v.schema -cne 'TTV-BREEDER-EN-RESUME-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.requeued -isnot [bool] -or $v.owner_ready -isnot [bool]){throw 'BREEDER_RESUME_RECEIPT_INVALID'}
        Write-Output ('BREEDER_EN_RESUME='+$v.status)
        Write-Output ('BREEDER_EN_EVENT_REQUEUED='+$v.requeued)
        Write-Output ('BREEDER_EN_OWNER_READY='+$v.owner_ready)
    }
    if ($receipt.operation -ceq 'owner-u5-p4-source-audit') {
        $f=Join-Path $outbox ('u5-p4-source-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'U5_AUDIT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-U5-P4-SOURCE-AUDIT-V1' -or $v.nonce -cne $nonce -or $v.event -cnotin @('UNVERIFIED','UNIQUE','MISSING','AMBIGUOUS') -or $v.p2 -cnotin @('UNVERIFIED','DONE','PENDING','BLOCKED','REVIEW') -or $v.en -cnotin @('UNVERIFIED','CACHE','ACQUIRED_OR_STAGED','LOCAL','SIDECAR') -or $v.log -cnotin @('UNVERIFIED','BOUND_NONOVERLAP','BOUND_CONCURRENT','MISSING_OR_AMBIGUOUS')){throw 'U5_AUDIT_RECEIPT_SCOPE'}
        foreach($field in @('activation','feed','registry','bridge')){
            if($v.$field -cnotmatch '^(MISSING|[a-f0-9]{40})$'){throw 'U5_AUDIT_SOURCE_HASH_INVALID'}
        }
        foreach($field in @('activation','feed','registry','bridge','event','p2','en','log')){Write-Output ('U5_OWNER_AUDIT_'+$field.ToUpperInvariant()+'='+$v.$field)}
        if($v.PSObject.Properties['p4_scope']){
            if($v.p4_scope -cnotin @('UNVERIFIED','EVENT_PLUS_UNBOUND_TAIL') -or $v.reason -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_P4_READBACK_INVALID'}
            Write-Output ('U5_P4_SCOPE='+$v.p4_scope)
            foreach($field in @('activate_200','revision_200','revision_204','source_hold','activate_rejected')){
                if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 10000000){throw 'U5_P4_COUNT_INVALID'}
                Write-Output ('U5_P4_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
            }
            Write-Output ('U5_P4_REASON='+$v.reason)
        }
        if($v.PSObject.Properties['cold_frames']){
            foreach($frame in @($v.cold_frames)){
                if($frame -cnotmatch '^[A-Za-z0-9_]{1,64}\.py:[0-9]{1,6}:[A-Za-z0-9_]{1,64}$'){throw 'U5_COLD_FRAME_INVALID'}
                Write-Output ('U5_COLD_FRAME='+$frame)
            }
            foreach($field in @('cold_type','cold_code')){
                if($v.$field -cnotmatch '^[A-Za-z0-9_]{1,100}$'){throw 'U5_COLD_CODE_INVALID'}
                Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
            }
            Write-Output ('U5_NATIVE_COUNT='+[int]$v.native_count)
            if($v.native_count -eq 1){
                foreach($field in @('native_artifact','native_evidence','native_verified','native_index')){
                    if($v.$field -notin @(0,1)){throw 'U5_NATIVE_FLAG_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
                foreach($field in @('native_status','native_reason')){
                    if($v.$field -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_NATIVE_CODE_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
                }
            }
        }
        if($v.PSObject.Properties['release_probe']){
            if($v.release_probe -cnotin @('COMPLETE','UNVERIFIED')){throw 'U5_RELEASE_PROBE_INVALID'}
            Write-Output ('U5_RELEASE_PROBE='+$v.release_probe)
            if($v.release_probe -ceq 'COMPLETE'){
                foreach($field in @('release_gate','release_title_equal','release_target_breeder','release_selected_breeder','release_detail_breeder_2026','release_detail_title_match','release_row_title_match','release_row_year_conflict','release_artifact_digest_ok','release_timeline_ok')){
                    if($v.$field -notin @(0,1)){throw 'U5_RELEASE_FLAG_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
                foreach($field in @('release_target_year','release_selected_year')){
                    if($v.$field -isnot [ValueType] -or [int]$v.$field -lt 0 -or [int]$v.$field -gt 2100){throw 'U5_RELEASE_YEAR_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
            }
        }
        if($v.PSObject.Properties['year_fix_reason']){
            if($v.year_fix_reason -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.year_fix_shape -cnotmatch '^[A-Za-z0-9 :()\[\],.\-_|]{1,100}$'){throw 'U5_YEAR_FIX_DETAIL_INVALID'}
            Write-Output ('U5_YEAR_FIX_REASON='+$v.year_fix_reason)
            Write-Output ('U5_YEAR_FIX_SHAPE='+$v.year_fix_shape)
        }
        if($v.PSObject.Properties['year_fix_baseline']){
            if($v.year_fix_module -cnotmatch '^(MISSING|[a-f0-9]{40})$'){throw 'U5_YEAR_FIX_MODULE_INVALID'}
            Write-Output ('U5_YEAR_FIX_MODULE='+$v.year_fix_module)
            foreach($field in @('year_fix_baseline','year_fix_candidate','year_fix_regression')){
                if($v.$field -cnotin @('UNVERIFIED','UNEXPECTED_PASS','EXPECTED_REJECTION','PASS','REJECTED','FAIL')){throw 'U5_YEAR_FIX_INVALID'}
                Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
            }
        }
        if($v.PSObject.Properties['cold_counts']){
            if($v.cold_reason -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_COLD_REASON_INVALID'}
            Write-Output ('U5_COLD_REASON='+$v.cold_reason)
            Write-Output ('U5_COLD_LIVE='+[int][bool]$v.PSObject.Properties['cold_live'])
            foreach($field in @('p2_start','p2_complete','blocked','transient','en_cache','final_reuse')){
                if(!$v.cold_counts.PSObject.Properties[$field] -or $v.cold_counts.$field -isnot [ValueType] -or [long]$v.cold_counts.$field -lt 0 -or [long]$v.cold_counts.$field -gt 10000000){throw 'U5_COLD_COUNT_INVALID'}
                Write-Output ('U5_COLD_'+$field.ToUpperInvariant()+'='+[long]$v.cold_counts.$field)
            }
        }
        if($v.PSObject.Properties['event_markers'] -and $v.PSObject.Properties['tail_markers']){
            foreach($scopeName in @('event','tail')){
                $counts=$v.($scopeName+'_markers')
                foreach($field in @('checkpoint_ready','checkpoint_pending','en_index_missing','ready_deferred','progressive_hold','final_reused','registry_missing','media_mismatch','flow_unbound')){
                    if(!$counts.PSObject.Properties[$field] -or $counts.$field -isnot [ValueType] -or [long]$counts.$field -lt 0 -or [long]$counts.$field -gt 10000000){throw 'U5_MARKER_COUNT_INVALID'}
                    Write-Output ('U5_'+$scopeName.ToUpperInvariant()+'_'+$field.ToUpperInvariant()+'='+[long]$counts.$field)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-reference-readout' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-readout-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.prior -cnotmatch '^[a-f0-9]{32}$' -or $v.type -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or $v.reason -cnotmatch '^[A-Z_]{2,64}$' -or [int]$v.line -lt 0 -or [int]$v.line -gt 200){throw 'AVD07_READOUT_INVALID'}
        Write-Output ('AVD07_EXCEPTION='+$v.type)
        Write-Output ('AVD07_SOURCE_LINE='+$v.line)
        Write-Output ('AVD07_REASON='+$v.reason)
        Write-Output ('AVD07_ARTIFACTS_REF_PROFILE_DEMO='+[int][bool]$v.reference+[int][bool]$v.profile+[int][bool]$v.demo)
    }
    if ($receipt.operation -ceq 'owner-embedded-live-readonly' -and $receipt.result -ceq 'SUCCESS') {
        $file=Join-Path $outbox ('embedded-live-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EMBEDDED_READ_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce){throw 'EMBEDDED_READ_NONCE'}
        $enums=@{
          scope=@('UNVERIFIED','NO_UNIQUE_MANUAL_EVENT','MULTIPLE_MANUAL_EVENTS','UNIQUE_RECENT_MANUAL','NO_UNIQUE_F3_EVENT','MULTIPLE_F3_EVENTS','UNIQUE_RECENT_F3','UNIQUE_HISTORICAL_MANUAL','PARTIAL_READ','READ_ERROR')
          event=@('NONE','PENDING','REVIEW','BLOCKED','DONE');retry=@('NONE','EMBEDDED','PREPROVIDER','CLAIMED')
          mode=@('NONE','EMBEDDED','AUTO_OR_OTHER','F3')
          p4=@('NONE','OTHER','ACTIVATE_OK','P4_ASSUMED_SOURCE_MISSING','P3_READY_NO_CURRENT_ACCEPTED_SOURCE','P4_PROGRESSIVE_FEED_BIND_FAILED','P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ROLLING_TV_SESSION_CHANGED','P3_READY_CURRENT_MEDIA_OR_CONSENT_CHANGED','UNCLASSIFIED')
          layout=@('UNVERIFIED','SINGLE','MULTI');cache=@('UNVERIFIED','METADATA_OK')
          header=@('UNKNOWN','COLD','WARM');tail=@('UNKNOWN','COLD','WARM')
        }
        foreach($k in $enums.Keys){if($v.$k -cnotin $enums[$k]){throw 'EMBEDDED_READ_ENUM'};Write-Output ('EMBEDDED_'+$k.ToUpperInvariant()+'='+$v.$k)}
        if($v.reason -cnotmatch '^(NONE|SMART_SEEK_[A-Z0-9_]{1,80})$'){throw 'EMBEDDED_READ_REASON_INVALID'}
        Write-Output ('EMBEDDED_CAPTURE_REASON='+$v.reason)
        if($v.block_reason -cnotmatch '^(NONE|UNCLASSIFIED|INVALID_VINT|TRUNCATED_EBML|UNKNOWN_ELEMENT_SIZE|(?:SMART_SEEK|AUTO_LEAN120|LEAN120|P4|VOICEOVER|V3|DUAL|AGY|OWNER_BRIDGE|BAD_SUBTITLE|TV_SUBTITLE)_[A-Z0-9_]{1,80})$'){throw 'EMBEDDED_BLOCK_REASON_INVALID'}
        Write-Output ('EMBEDDED_BLOCK_REASON='+$v.block_reason)
        if($v.key_read -cnotin @('UNVERIFIED','ADB_MISSING','ADB_NOT_RUNNING','DEVICE_UNBOUND','DEVICE_MISMATCH','PREFS_UNAVAILABLE','SOURCE_KEY_NOT_UNIQUE','NATIVE_SOURCE_MATCH')){throw 'EMBEDDED_KEY_READ_INVALID'}
        if($v.block_type -cnotin @('UNKNOWN','SmartSeekUnavailable','ValueError','TypeError','KeyError','OSError','RuntimeError','TimeoutError','FileNotFoundError','PermissionError','P3ReadyRejected','Lean120PreflightUnavailable','JSONDecodeError','HTTPError','URLError','AttributeError','IndexError')){throw 'EMBEDDED_BLOCK_TYPE_INVALID'}
        if($v.block_site -cnotin @('UNKNOWN','run_claimed','selected_media','_embedded_step','capture_embedded','selected_capture','capture','_cue','get','read_index','_range','_track','translate_segments','prepare_segments','aggregate_segments','_validate_capture','save_capture','read_segments','run_embedded_segment','_run','commit','_committed_revision','_current','refresh','deliver','publish','_resolve_embedded','verify_mode')){throw 'EMBEDDED_BLOCK_SITE_INVALID'}
        Write-Output ('EMBEDDED_KEY_READ='+$v.key_read)
        Write-Output ('EMBEDDED_BLOCK_TYPE='+$v.block_type)
        Write-Output ('EMBEDDED_BLOCK_SITE='+$v.block_site)
        if($v.PSObject.Properties.Name -contains 'block_line'){
          if($v.block_line -isnot [ValueType] -or [long]$v.block_line -lt -1 -or [long]$v.block_line -gt 2000){throw 'EMBEDDED_BLOCK_LINE_INVALID'}
          Write-Output ('EMBEDDED_BLOCK_LINE='+[long]$v.block_line)
        }
        foreach($field in @('layout_fields','layout_total','layout_fallback','layout_match')){
          if($v.PSObject.Properties.Name -contains $field){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt -1 -or [long]$v.$field -gt 5){throw 'EMBEDDED_LAYOUT_FIELD_INVALID'}
            Write-Output ('EMBEDDED_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
          }
        }
        foreach($k in @('en','index','segments','vi_committed','pieces','complete','claims','dispatches','search_markers','event_steps','event_en','event_vi','pid_p4_activate','pid_p4_200','pid_p4_204','en_near','vi_near','index_near','en_end_ms','vi_end_ms','voice_near','voice_end_ms','voice_a_ready','voice_b_ready','voice_a_near','voice_b_near','voice_a_bad','voice_b_bad','voice_a_end_ms','voice_b_end_ms','voice_a_missing_ms','voice_b_missing_ms','pid_voice_fail','pid_voice_partial','pid_voice_yield','pid_voice_register_fail','trace_read_ok','pid_voice_manifest','pid_voice_wav','pid_voice_source_hold','pid_voice_verify_hold','voice_a_sample','voice_b_sample','voice_a_build_ms','voice_b_build_ms','voice_a_audio_ms','voice_b_audio_ms','voice_a_inflight','voice_b_inflight','voice_a_prefix_ms','voice_b_prefix_ms','history_claims','voice_b_total','voice_b_verified','voice_b_60_ready','voice_b_60_total','voice_b_120_ready','voice_b_120_total','new_wav_count','new_wav_build_ms','new_wav_audio_ms','cunk_new_wav_count','cunk_new_wav_build_ms','cunk_new_wav_audio_ms','bench_candidates','bench_age_ms','bench_en_ms','bench_first_segment_ms','bench_vi_ms','bench_wav_ms','bench_wav_start_ms','bench_prior_en','bench_prior_vi','bench_prior_wav','bench_first_wav_build_ms','bench_first_wav_duration_ms','bench_event_new','bench_voice_a','bench_voice_b','bench_exact_new_count','bench_exact_build_ms','bench_exact_audio_ms','bench_tv_overlay_ms','bench_tv_audio_marks','bench_tv_log_read','ffv_step_count','ffv_first_capture_ms','ffv_first_translate_ms','ffv_first_new_en','ffv_progress_retry','ffv_first_en_count','ffv_first_segment_count','ffv_capture_sum_ms','ffv_translate_sum_ms','f3_capture2_ms','f3_capture2_count','f3_en128_ms','f3_segment2_ms','f3_segment2_count','f3_vi2_first_ms','f3_vi2_last_ms','f3_vi2_batches','f3_step2_capture_ms','f3_step2_translate_ms','f3_step2_new_en','f3_step3_capture_ms','f3_step3_translate_ms','f3_step3_new_en') ){
          if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 10000000){throw 'EMBEDDED_READ_COUNT'}
          Write-Output ('EMBEDDED_'+$k.ToUpperInvariant()+'='+[long]$v.$k)
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-p2-idle-readout' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-p2-idle-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce){throw 'AVD07_IDLE_RECEIPT_INVALID'}
        foreach($key in @('locks','old_locks','markers','old_markers','committed','ready','uncertain','inbox','browser')){
            $n=[int]$v.$key
            if($n -lt 0 -or $n -gt 100000){throw 'AVD07_IDLE_COUNT_INVALID'}
            Write-Output ('AVD07_P2_'+$key.ToUpperInvariant()+'='+$n)
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-reference-demo' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-reference-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('PASS','FAILED','MISSING') -or $v.error -cnotmatch '^(NONE|AVD07_[A-Z_]+)$'){throw 'AVD07_RECEIPT_INVALID'}
        Write-Output ('AVD07_REFERENCE_STATUS='+$v.status)
        Write-Output ('AVD07_REFERENCE_ERROR='+$v.error)
        if($v.PSObject.Properties.Name -contains 'stage'){
            if($v.stage -cnotin @('RECONCILE','REFERENCE','ENCODER','SYNTHESIS','RESULT','DONE') -or $v.exception -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or $v.python_type -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or [int]$v.line -lt 0 -or [int]$v.line -gt 300 -or [int]$v.python_line -lt 0 -or [int]$v.python_line -gt 200){throw 'AVD07_DIAGNOSTIC_INVALID'}
            Write-Output ('AVD07_STAGE='+$v.stage)
            Write-Output ('AVD07_PS_EXCEPTION='+$v.exception+' LINE='+$v.line)
            Write-Output ('AVD07_PY_EXCEPTION='+$v.python_type+' LINE='+$v.python_line)
        }
        if($v.PSObject.Properties.Name -contains 'encoder_sha256' -and $v.encoder_sha256 -cmatch '^[a-f0-9]{64}$'){Write-Output ('AVD07_ENCODER_SHA256='+$v.encoder_sha256)}
        if($v.status -ceq 'PASS'){
            if($v.reference_sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.profile_sha256 -cnotmatch '^[a-f0-9]{64}$' -or [long]$v.samples -le 4800){throw 'AVD07_PROFILE_RECEIPT_INVALID'}
            Write-Output ('AVD07_PROFILE_SHA256='+$v.profile_sha256)
            Write-Output ('AVD07_DEMO_SAMPLES='+$v.samples)
            Write-Output ('AVD07_DEMO_FOLDER=TorrentTV-AVD07-'+$nonce)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-preset-audit' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('avd07-preset-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.result -cnotmatch '^AVD07_PRESET_(PRESENT|ABSENT)_SDK385_ASSET_[a-f0-9]{64}$'){throw 'AVD07_PRESET_RECEIPT_INVALID'}
        Write-Output $v.result
    }
    if ($receipt.operation -ceq 'owner-vieneu-clone-preflight' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('clone-preflight-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.result -cnotmatch '^CLONE_PREFLIGHT_SPEAKER[01]_DENOISER[01]_CODEC_ENCODE[01]_DEPS[01]$'){throw 'CLONE_PREFLIGHT_RECEIPT_INVALID'}
        Write-Output $v.result
    }
    if ($receipt.operation -ceq 'owner-av-lab-v1' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('av-lab-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('COMPLETE','FAILED') -or $v.stage -cnotin @('PROVISION','SYNTHESIS','DONE') -or $v.error -cnotmatch '^(NONE|AV_LAB_[A-Z_]+)$'){throw 'AV_LAB_RECEIPT_INVALID'}
        Write-Output ('AV_LAB_STATUS='+$v.status)
        Write-Output ('AV_LAB_STAGE='+$v.stage)
        Write-Output ('AV_LAB_ERROR='+$v.error)
        foreach($k in @('profiles','cues','natural','adaptive','fit','rewrite','ffmpeg_missing','overrun')){
            if($v.$k -isnot [ValueType] -or [int]$v.$k -lt 0 -or [int]$v.$k -gt 16){throw 'AV_LAB_COUNT_INVALID'}
            Write-Output ('AV_LAB_'+$k.ToUpperInvariant()+'='+[int]$v.$k)
        }
        if($v.status -cne 'COMPLETE'){throw 'AV_LAB_RUN_FAILED'}
    }
    if ($receipt.operation -ceq 'owner-av04-adaptive-demo' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('av04-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('COMPLETE','PARTIAL','FAILED') -or $v.error -cnotmatch '^(NONE|AV04_[A-Z_]+)$'){throw 'AV04_RECEIPT_INVALID'}
        Write-Output ('AV04_STATUS='+$v.status)
        Write-Output ('AV04_ERROR='+$v.error)
        foreach($key in @('video','fit','rewritten','unresolved','reused')){
            if($v.$key -isnot [ValueType] -or [int]$v.$key -lt 0 -or [int]$v.$key -gt 16){throw 'AV04_COUNT_INVALID'}
            Write-Output ('AV04_'+$key.ToUpperInvariant()+'='+[int]$v.$key)
        }
        foreach($r in @($v.rows)){
            if($r.ref -cnotmatch '^(TVHay|Thu-Hien)-[12]$' -or $r.cue -notin @(1,2,3,4) -or $r.action -cnotin @('REWRITE_FIT','UNRESOLVED')){throw 'AV04_ROW_INVALID'}
            foreach($key in @('before','budget','after','attempts','rate')){if($r.$key -isnot [ValueType] -or $r.$key -lt 0 -or $r.$key -gt 60000){throw 'AV04_VALUE_INVALID'}}
            Write-Output ('AV04_CUE='+($r|ConvertTo-Json -Compress))
        }
        if($v.status -ceq 'FAILED'){throw 'AV04_RUN_FAILED'}
    }
    if ($receipt.operation -ceq 'flow3-perf-read') {
        $f=Join-Path $outbox ('perf-read-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'PERF_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-FLOW3-PERF-READ-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^PERF_[A-Z_]{3,50}$'){throw 'PERF_RECEIPT_SCHEMA'}
        Write-Output ('FLOW3_PERF_STATUS='+$v.reason)
        if($v.reason -cin @('PERF_READ_OK','PERF_PHASE_ONLY')){
            foreach($key in @('phase','markers')){
                $value=$v[$key] -join ','
                if($value -cnotmatch '^-?\d{1,8}(,-?\d{1,8}){4,5}$'){throw 'PERF_NUMERIC_SCHEMA'}
                Write-Output ('FLOW3_PERF_'+$key.ToUpperInvariant()+'='+$value)
            }
            foreach($row in $v.rows){
                $value=$row -join ','
                if($value -cnotmatch '^\d{1,8}(,\d{1,8}){3}$'){throw 'PERF_ROW_SCHEMA'}
                Write-Output ('FLOW3_PERF_EVENT='+$value)
            }
        }
    }
    if ($receipt.operation -ceq 'agy-r1b-review') {
        $f=Join-Path $outbox ('r1b-review-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R1B_REVIEW_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-R1B-AGY-REVIEW-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^AGY_[A-Z_]{3,50}$'){throw 'R1B_REVIEW_SCHEMA'}
        Write-Output ('R1B_AGY_STATUS='+$v.reason)
        if($v.Contains('elapsed_ms') -and $v.elapsed_ms -is [ValueType] -and $v.elapsed_ms -ge 0 -and $v.elapsed_ms -le 300000){Write-Output ('R1B_AGY_MS='+$v.elapsed_ms)}
        if($v.reason -ceq 'AGY_REVIEW_OK'){
            foreach($key in @('diagnosis','unknowns','experiment','proposal1','proposal2','recommendation')){
                $value=[string]$v.report[$key]
                if($value -cnotmatch '^[ -~]{40,650}$' -or $value -match 'https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|magnet:\?|[@]|(?:token|password|secret)\s*[:=]'){throw 'R1B_REPORT_INVALID'}
                Write-Output ('R1B_AGY_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
    }
    if ($receipt.operation -ceq 'agy-r1b-fixture') {
        $f=Join-Path $outbox ('r1b-fixture-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R1B_FIXTURE_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-R1B-FIXTURE-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^BENCH_[A-Z_]{3,40}$' -or $v.rows.Count -gt 4 -or $v.review_status -cnotmatch '^[A-Z_]{2,40}$' -or $v.error -cnotmatch '^[A-Z_]{2,80}$'){throw 'R1B_FIXTURE_SCHEMA'}
        Write-Output ('R1B_FIXTURE_STATUS='+$v.status)
        Write-Output ('R1B_FIXTURE_ERROR='+$v.error)
        foreach($row in $v.rows){
            if($row.case -cnotmatch '^[ABCD]$' -or $row.status -cnotmatch '^[A-Z_]{2,40}$'){throw 'R1B_ROW_INVALID'}
            foreach($key in @('wall_ms','wait_ms','tool_ms','first_ms','tail_ms','calls','eval_calls','output_bytes')){
                if($row[$key] -isnot [ValueType] -or $row[$key] -lt -1 -or $row[$key] -gt 16777216){throw 'R1B_VALUE_INVALID'}
            }
            Write-Output ('R1B_FIXTURE_ROW='+($row|ConvertTo-Json -Compress))
        }
        Write-Output ('R1B_FIXTURE_REVIEW_STATUS='+$v.review_status)
        if($v.review_status -ceq 'PASS'){
            foreach($key in @('finding','recommendation','limitation')){
                $value=[string]$v.review[$key]
                if($value -cnotmatch '^[ -~]{30,550}$' -or $value -match 'https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[@]'){throw 'R1B_FIXTURE_REVIEW_INVALID'}
                Write-Output ('R1B_FIXTURE_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
    }
    Write-Output 'HOSTOPS_OWNER_OPS=SUCCESS_OWNER_PRIVATE_LOG'
    Write-Output ('HOSTOPS_OWNER_OPS_OPERATION=' + $receipt.operation)
    if (($movieIngress -and $movieMode -ceq 'play' -and $receipt.operation -ceq 'owner-agy-movie') -or $receipt.operation -cin @('owner-breeder-handoff-resume','owner-r05-handoff-delta-resume')) {
        $playRequestId=if($receipt.operation -ceq 'owner-r05-handoff-delta-resume'){([UInt64]7361680657).ToString('x32')}elseif($receipt.operation -ceq 'owner-breeder-handoff-resume'){([UInt64]7348333373).ToString('x32')}else{$nonce}
        $stagePath=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $stagePath -Raw|ConvertFrom-Json
        $libraryReady=if($receipt.operation -ceq 'owner-r05-handoff-delta-resume'){$v.reason -cmatch '^R05_DELTA_(APPLIED|ALREADY_CURRENT)_E2_PLAY_LIBRARY_READY$'}else{$v.reason -ceq 'E2_PLAY_LIBRARY_READY'}
        if($receipt.result -cne 'SUCCESS' -or $v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or !$libraryReady){
            Write-Output 'E3_PLAY_NOT_RUN_LIBRARY_NOT_READY'
            return
        }
        $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
        if ((& git rev-parse 'HEAD:poc/p2-source/owner_movie_play.ps1').Trim() -cne '14a9639a3c1988d392bd53064f5a13dcc0a32e9c'){throw 'G2_PLAY_SOURCE_DRIFT'}
        & git diff --quiet HEAD -- 'poc/p2-source/owner_movie_play.ps1'
        if($LASTEXITCODE -ne 0){throw 'G2_PLAY_SOURCE_DRIFT'}
        & pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $playRequestId -EnableVietsub
        if($LASTEXITCODE -ne 0){throw 'G2_PLAY_HOLD_NO_REPLAY'}
        return
    }
    if ($receipt.operation -ceq 'owner-g2-flow-submit') {
        $path=Join-Path $outbox ('g2-flow-submit-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $path -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G2_SUBMIT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $path -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-HOSTOPS-SUBMIT-V1' -or $v.nonce -cne $nonce -or $v.request_id -cnotmatch '^[a-f0-9]{32}$'){throw 'G2_SUBMIT_RECEIPT_INVALID'}
        $flow=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_flow.ps1'
        $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
        if ((& git hash-object -- $flow).Trim() -cne 'cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09' -or (& git hash-object -- $play).Trim() -cne '3863ed82c0d81aa9c08feeca6318eac3b36c577e'){throw 'G2_FLOW_SOURCE_DRIFT'}
        & pwsh -NoLogo -NoProfile -NonInteractive -File $flow -RequestId $v.request_id
        if($LASTEXITCODE -ne 0){throw 'G2_FLOW_HOLD_NO_REPLAY'}
        return
    }
    if ($receipt.operation -ceq 'owner-g2-199-tos-single') {
        $stagePath=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $stagePath -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_FIXTURE_[A-Z0-9_]{1,75}$'){throw 'G2_FIXTURE_RECEIPT_INVALID'}
        Write-Output ('G2_OWNER_STAGE='+$v.reason)
        if($v.reason -ceq 'G2_FIXTURE_LIBRARY_READY'){
            $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
            if ((& git hash-object -- $play).Trim() -cne 'dccec4013ce7a9b126d47f938b141d7dac2d8943'){throw 'G2_PLAY_SOURCE_DRIFT'}
            & pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $nonce
            if($LASTEXITCODE -ne 0){throw 'G2_PLAY_HOLD_NO_RETRY'}
        }
        return
    }
    if ($receipt.operation -cin @('owner-vieneu-benchmark','owner-vieneu-int8-benchmark')) {
        $expectedPrecision = if ($receipt.operation -ceq 'owner-vieneu-int8-benchmark') {'INT8'} else {'FP32'}
        $file = Join-Path $outbox ('vieneu-benchmark-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1536 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_BENCHMARK_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($v.schema -cne 'TTV-VIENEU-BENCHMARK-V1' -or $v.nonce -cne $nonce -or
            $v.status -cnotin @('BENCHMARK_COMPLETE','BENCHMARK_FAILED','BENCHMARK_TIMEOUT','ENV_MISSING','RAM_LOW','PROBE_EXCEPTION') -or
            $v.stage -cnotin @('PREFLIGHT','IMPORT','MODEL_RESOLVE','MODEL_INIT','SYNTHESIS','DONE') -or
            $v.sdk -cnotin @('NONE','3.8.5') -or $v.precision -cne $expectedPrecision -or $v.threads -ne 8 -or
            $v.model_sha -cnotmatch '^(NONE|[a-f0-9]{40})$' -or $v.codec_sha -cnotmatch '^(NONE|[a-f0-9]{40})$') { throw 'VIENEU_BENCHMARK_SCOPE_INVALID' }
        foreach($field in @('prior_error','error_kind')) {
            if ($v.$field -cnotin @('UNKNOWN','NONE','MEMORY_TELEMETRY','MEMORY_EXHAUSTED','ASSERTION','CACHE_MISSING','OTHER')) { throw 'VIENEU_BENCHMARK_ERROR_INVALID' }
        }
        foreach($name in @('init_ms','first_ms','audio_ms','synth_ms','rtf_milli','cue_count','peak_mib','sample_rate','elapsed_s')){
            if ($v.$name -lt 0 -or $v.$name -gt 6000000) { throw 'VIENEU_BENCHMARK_METRIC_INVALID' }
        }
        foreach($name in @('status','stage','sdk','precision','threads','model_sha','codec_sha','init_ms','first_ms','audio_ms','synth_ms','rtf_milli','cue_count','peak_mib','sample_rate','elapsed_s','prior_error','error_kind')){
            Write-Output ('HOSTOPS_VIENEU_BENCHMARK_' + $name.ToUpperInvariant() + '=' + $v.$name)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-int8-benchmark') {
        $file = Join-Path $outbox ('r43-mixed-' + $nonce + '.json')
        if(Test-Path -LiteralPath $file -PathType Leaf){
            $item=Get-Item -LiteralPath $file -Force
            if($item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R43_RECEIPT_INVALID'}
            $q=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if($q.nonce -cne $nonce){throw 'R43_NONCE_INVALID'}
            foreach($key in @('prior_wavs','prior_bad','prior_clip_ppm_max','prior_rms_min_milli','baseline_ok','baseline_fail','baseline_max_ms','mixed_ok','mixed_fail','mixed_max_ms','mixed_min_free_mib','mixed_peak_cpu_pct','torr_pid','established_before','established_after')){
                if($q.$key -lt 0 -or $q.$key -gt 1000000){throw 'R43_METRIC_INVALID'}
                Write-Output ('HOSTOPS_R43_'+$key.ToUpperInvariant()+'='+[int]$q.$key)
            }
        } else {Write-Output 'HOSTOPS_R43_RECEIPT=MISSING'}
    }
    if ($receipt.operation -ceq 'owner-vieneu-provision') {
        $file = Join-Path $outbox ('vieneu-provision-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_PROVISION_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($v.schema -cne 'TTV-VIENEU-PROVISION-V1' -or $v.nonce -cne $nonce -or
            $v.status -cnotin @('ENV_READY','NO_COMPATIBLE_PYTHON','TIME_BUDGET','VENV_FAILED','RESOLVE_TIMEOUT','WHEEL_RESOLUTION_FAILED','INSTALL_TIMEOUT','INSTALL_FAILED','IMPORT_FAILED','PROVISION_EXCEPTION') -or
            $v.elapsed_s -lt 0 -or $v.elapsed_s -gt 600 -or $v.model_load -cne 'NOT_ATTEMPTED') { throw 'VIENEU_PROVISION_SCOPE_INVALID' }
        foreach ($name in @('python','sdk','onnx')) {
            if ([string]$v.$name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,47}$') { throw 'VIENEU_PROVISION_VERSION_INVALID' }
        }
        foreach ($name in @('status','python','sdk','onnx','elapsed_s','model_load')) { Write-Output ('HOSTOPS_VIENEU_PROVISION_' + $name.ToUpperInvariant() + '=' + $v.$name) }
    }
    if ($receipt.operation -ceq 'owner-g3-vieneu-install') {
        $f=Join-Path $outbox ('g3-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G3-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne '2f88208ba40ec061fc69a5e28b3bb6c0a97aa6aa' -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or [int]$v.count -notin @(0,12)){throw 'G3_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_G3_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_G3_MODULES='+$v.count+'/12')
        Write-Output ('HOSTOPS_G3_PHASE='+$v.phase)
        Write-Output ('HOSTOPS_G3_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
    }
    if ($receipt.operation -ceq 'owner-g1-postinstall-readonly') {
        $f=Join-Path $outbox ('g1-postinstall-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G1-POSTINSTALL-READ-V1' -or $v.nonce -cne $nonce){throw 'G1_POSTINSTALL_RECEIPT_INVALID'}
        foreach($key in @('health','tab','pending','archive','log_scope','browser_state','exit_marker')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G1_POSTINSTALL_VALUE_INVALID'}
            Write-Output ('G1_POSTINSTALL_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('modules','claimed','finished','blocked','preprovider','access_blocked','unknown_access','p4_200','p4_204','new_events','profile_processes','listeners','listener_profile','profile_dir','chrome_exe','pwsh_present','crash_events')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'G1_POSTINSTALL_COUNT_INVALID'}
            Write-Output ('G1_POSTINSTALL_'+$key.ToUpperInvariant()+'='+$value)
        }
    }
    if ($receipt.operation -ceq 'owner-avd15-native-timing') {
        $f=Join-Path $outbox ('avd15-native-timing-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD15-NATIVE-TIMING-V1' -or $v.nonce -cne $nonce){throw 'AVD15_TIMING_RECEIPT_INVALID'}
        if([string]$v.data.health -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_HEALTH'}
        Write-Output ('AVD15_TIMING_HEALTH='+$v.data.health)
        Write-Output ('AVD15_TIMING_MODULES='+[int]$v.data.modules)
        foreach($film in $v.data.films){
            if($film.film -cnotin @('CUNK','SHERLOCK')){throw 'AVD15_TIMING_FILM'}
            foreach($key in @('scope','event','mode','source','language','model','reason')){
                if([string]$film.$key -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_VALUE'}
            }
            foreach($key in @('candidates','age_ms','source_cues','vi','index_points','first_capture_ms','first_commit_ms','final_commit_ms','p4_exact','voice_commits','first_voice_ms','active')){
                if($film.$key -isnot [ValueType]){throw 'AVD15_TIMING_NUMBER'}
            }
            foreach($lane in @('steps','snapshots','segments','provider')){
                foreach($row in $film.$lane){
                    foreach($cell in $row){if($cell -isnot [ValueType] -and [string]$cell -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_ROW'}}
                }
            }
            Write-Output ('AVD15_TIMING_FILM='+($film|ConvertTo-Json -Depth 10 -Compress))
        }
    }
    if ($receipt.operation -ceq 'owner-avd15-preflight') {
        $f=Join-Path $outbox ('avd15-preflight-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD15-PREFLIGHT-V1' -or $v.nonce -cne $nonce){throw 'AVD15_READ_RECEIPT_INVALID'}
        foreach($key in @('health','native','parallel','pid_log')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_READ_VALUE_INVALID'}
            Write-Output ('AVD15_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('baseline','target','drift','pending','active','inflight')){
            Write-Output ('AVD15_'+$key.ToUpperInvariant()+'='+[long]$v.data.$key)
        }
    }
    if ($receipt.operation -ceq 'owner-conan-timing-readonly') {
        $f=Join-Path $outbox ('multisub-live-rca-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-CONAN-TIMING-READ-V1' -or $v.nonce -cne $nonce){throw 'CONAN_READ_RECEIPT_INVALID'}
        foreach($key in @('scope','event','mode','language','source','model','source_scope')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'CONAN_READ_VALUE_INVALID'}
            Write-Output ('CONAN_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('candidates','cues','vi','event_age_ms','provider_start_ms','provider_cli_ms','download_ms','verified_ms','cache_ms','first_commit_ms','final_commit_ms','p4_session_200','p4_job_200','voice_commits','first_voice_build_ms')){
            Write-Output ('CONAN_'+$key.ToUpperInvariant()+'='+[long]$v.data.$key)
        }
        foreach($lane in @('windows','provider_windows')){
            foreach($row in $v.data.$lane){
                if($row.Count -ne 3 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'CONAN_READ_ROW_INVALID'}
                Write-Output ('CONAN_'+$lane.ToUpperInvariant()+'='+($row -join ','))
            }
        }
    }
    if ($receipt.operation -ceq 'owner-multisub-live-rca') {
        $f=Join-Path $outbox ('multisub-live-rca-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MULTISUB-LIVE-RCA-V1' -or $v.nonce -cne $nonce){throw 'BENCH_RECEIPT_INVALID'}
        foreach($key in @('health','event','mode','reason','capture','trace','cache_state','block_type','block_code','block_site','handoff')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BENCH_VALUE_INVALID'}
            Write-Output ('PGS_BENCH_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('modules','age','claim','source_cues','vi_cues','p4_200','p4_session_200','event_trace_count','elapsed_ms','active_jobs','first_commit_ms','first_capture_ms','latest_end_ms','first_end_ms','clear_count','index_points','pending_count','ocr_blank_lines','ocr_cr_count','ocr_arrow_count')){
            $value=[long]$v.data.$key
            Write-Output ('PGS_BENCH_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($row in $v.data.steps){if($row.Count -ne 7 -or [string]$row[6] -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BENCH_STEP_INVALID'};Write-Output ('PGS_BENCH_STEP='+($row -join ','))}
        foreach($row in $v.data.snapshots){if($row.Count -ne 4 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'BENCH_SNAP_INVALID'};Write-Output ('PGS_BENCH_SNAPSHOT='+($row -join ','))}
        foreach($row in $v.data.segments){if($row.Count -ne 8 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'BENCH_SEG_INVALID'};Write-Output ('PGS_BENCH_SEGMENT='+($row -join ','))}
    }
    if ($receipt.operation -ceq 'owner-adb-reconnect') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^ADB_RESTORE_[A-Z0-9_]{3,90}$'){throw 'ADB_RESTORE_RECEIPT_INVALID'}
        Write-Output ('ADB_OWNER_RESTORE='+$v.reason)
    }
    if ($receipt.operation -ceq 'owner-g1-rca-install') {
        $f=Join-Path $outbox ('g1-rca-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        # The same pinned installer defines both source and module count.
        # Read its existing data literals; never execute it again for a receipt.
        $installer = Get-Content -LiteralPath $operationFile -Raw
        $sourceMatch = [regex]::Match($installer, '(?m)^\$sourceCommit=''([a-f0-9]{40})''\r?$')
        $recipeMatch = [regex]::Match($installer, '(?ms)^\$recipe=@''\r?\n(.*?)\r?\n''@ \| ConvertFrom-Json\r?$')
        if(!$sourceMatch.Success -or !$recipeMatch.Success){throw 'G1_RCA_INSTALL_RECIPE_INVALID'}
        $expectedSource = $sourceMatch.Groups[1].Value
        $expectedCount = @($recipeMatch.Groups[1].Value | ConvertFrom-Json).Count
        $installed = $v.result -cin @('INSTALLED_OWNER_READY','ALREADY_INSTALLED')
        if($v.schema -cne 'TTV-G1-RCA-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne $expectedSource -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or $expectedCount -lt 1 -or [int]$v.count -ne $(if($installed){$expectedCount}else{0})){throw 'G1_RCA_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_G1_RCA_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_G1_RCA_MODULES='+$v.count+'/'+$expectedCount)
        Write-Output ('HOSTOPS_G1_RCA_PHASE='+$v.phase)
        if($v.PSObject.Properties.Name -contains 'native_claim_class'){
            if($v.native_claim_class -cnotin @('UNVERIFIED','ABSENT','CLAIM_UNVERIFIED','TERMINAL_ACTIVITY_UNVERIFIED','TERMINAL_LIVE_OR_LISTENER','HISTORICAL_UNKNOWN_IDLE') -or
               $v.native_claim_preserved -isnot [bool]){throw 'G1_RCA_NATIVE_CLAIM_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_G1_RCA_NATIVE_CLAIM_CLASS='+$v.native_claim_class)
            Write-Output ('HOSTOPS_G1_RCA_NATIVE_CLAIM_PRESERVED='+$v.native_claim_preserved)
        }
        if($v.PSObject.Properties.Name -contains 'inflight_before'){
            if($v.inflight_preserved -isnot [bool] -or $v.inflight_before -isnot [ValueType] -or $v.inflight_after -isnot [ValueType] -or [long]$v.inflight_before -lt -1 -or [long]$v.inflight_after -lt -1){throw 'G1_RCA_INFLIGHT_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_BEFORE='+[long]$v.inflight_before)
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_AFTER='+[long]$v.inflight_after)
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_PRESERVED='+$v.inflight_preserved)
        }
        Write-Output ('HOSTOPS_G1_RCA_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
        if($expectedSource -ceq 'd8d457d70a81100b76e89ef9df28a7c75fddc0d0' -and $installed){
            if([int]$v.avd19_profile_count -ne 3){throw 'AVD19_PROFILE_INSTALL_RECEIPT_INVALID'}
            Write-Output 'AVD19_OWNER_FOUR_VOICE_CATALOG=PASS'
        }
        if($expectedSource -ceq 'edbd4fbcfa7895711619c3fb4dc22a6a3e1b94a3' -and $installed){
            if($v.profile_sha256 -cne 'ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73'){throw 'AVD07_PROFILE_INSTALL_RECEIPT_INVALID'}
            Write-Output ('AVD07_INSTALLED_PROFILE_SHA256='+$v.profile_sha256)
        }
    }
    if ($receipt.operation -ceq 'owner-g2-st03-readonly') {
        $f=Join-Path $outbox ('g2-st03-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST03-READ-V1' -or $v.nonce -cne $nonce){throw 'ST03_RECEIPT_INVALID'}
        foreach($key in @('state','stage','selection','site','memory_input','memory_update','memory_binding','prompt_binding','model','challenge','last_tool','last_event','last_step','stderr_class','tool_sequence','last_tool_state','tool_phases','original_binding','learning_shape','learning_reuse','learning_omit_or_merge','learning_matrix','learning_uncertainties','fault_tool','fault_class')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,240}$'){throw 'ST03_RECEIPT_INVALID'}
            Write-Output ('G2_ST03_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('trace_records','tool_records','tool_calls','eval_calls','elapsed_ms','input_revision','current_revision','output_revision','resolution','size_mb','seeds','matrix_entries','matrix_changed','terminal_records','errors','non_tool_records','last_tool_record','last_output_record','stdout_bytes','stderr_bytes','output_records','eval_output_records','request_only_records','last_output_chars','title_outputs','metadata_outputs','empty_outputs','prompt_chars','prior_prompt_chars','time_fields','original_keys','learning_sections','recognized_faults','fault_record','bluray_marker_outputs','hc_marker_outputs','spanish_marker_outputs','large_size_marker_outputs')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'ST03_COUNT_INVALID'}
            Write-Output ('G2_ST03_'+$key.ToUpperInvariant()+'='+$value)
        }
        $metadata=[string]$v.data.metadata_json
        if($metadata.Length -gt 24000 -or $metadata -match 'https?://|magnet:|[a-fA-F0-9]{32,}|[\x00-\x1f]'){throw 'ST03_METADATA_INVALID'}
        $null=$metadata|ConvertFrom-Json
        Write-Output ('G2_ST03_METADATA_JSON='+$metadata)

    }
    if ($receipt.operation -ceq 'owner-g2-st01-retrospective') {
        $f=Join-Path $outbox ('g2-st01-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST01-V1' -or $v.nonce -cne $nonce -or $v.data.model -cne 'gemini-4-neon-low' -or $v.data.status -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G2_ST01_RECEIPT_INVALID'}
        Write-Output ('G2_ST01_STATUS='+$v.data.status)
        Write-Output ('G2_ST01_MODEL='+$v.data.model)
        Write-Output ('G2_ST01_TRACE_RECORDS='+[int]$v.data.trace_records)
        Write-Output ('G2_ST01_TOOL_RECORDS='+[int]$v.data.tool_records)
        Write-Output ('G2_ST01_ELAPSED_MS='+[int]$v.data.elapsed_ms)
        if($v.data.trace_hash -cmatch '^[a-f0-9]{64}$'){Write-Output ('G2_ST01_TRACE_SHA256='+$v.data.trace_hash)}
        if($v.data.status -ceq 'ST01_LEARNING_CANDIDATE'){
            $report=$v.data.report|ConvertTo-Json -Depth 5 -Compress
            if($report.Length -gt 18000 -or $report -match 'https?://|magnet:\?|[a-fA-F0-9]{40,}'){throw 'G2_ST01_REPORT_INVALID'}
            $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($report))
            Write-Output ('G2_ST01_REPORT_BASE64='+$encoded)
        }
    }
    if ($receipt.operation -ceq 'owner-g2-st04-retrospective') {
        $f=Join-Path $outbox ('g2-st04-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST04-V1' -or $v.nonce -cne $nonce -or $v.data.model -cne 'gemini-4-neon-low' -or $v.data.status -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G2_ST04_RECEIPT_INVALID'}
        Write-Output ('G2_ST04_STATUS='+$v.data.status)
        Write-Output ('G2_ST04_MODEL='+$v.data.model)
        Write-Output ('G2_ST04_TRACE_RECORDS='+[int]$v.data.trace_records)
        Write-Output ('G2_ST04_TOOL_RECORDS='+[int]$v.data.tool_records)
        Write-Output ('G2_ST04_ELAPSED_MS='+[int]$v.data.elapsed_ms)
        if($v.data.trace_hash -cmatch '^[a-f0-9]{64}$'){Write-Output ('G2_ST04_TRACE_SHA256='+$v.data.trace_hash)}
        if($v.data.status -ceq 'ST04_LEARNING_CANDIDATE'){
            $report=$v.data.report|ConvertTo-Json -Depth 5 -Compress
            if($report.Length -gt 18000 -or $report -match 'https?://|magnet:\?|[a-fA-F0-9]{40,}'){throw 'G2_ST04_REPORT_INVALID'}
            $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($report))
            Write-Output ('G2_ST04_REPORT_BASE64='+$encoded)
        }
    }
    if ($receipt.operation -ceq 'owner-neon-low-install') {
        $f=Join-Path $outbox ('neon-low-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-NEON-LOW-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne '3522310469ed4acc9286c1f05affe98849b706d7' -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or [int]$v.count -notin @(0,1,2)){throw 'NEON_LOW_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_NEON_LOW_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_NEON_LOW_MODULES='+$v.count)
        Write-Output ('HOSTOPS_NEON_LOW_PHASE='+$v.phase)
        foreach($key in @('profile_before','profile_after','module_after')){
            $value=[string]$v.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'NEON_LOW_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_NEON_LOW_'+$key.ToUpperInvariant()+'='+$value)
        }
        Write-Output ('HOSTOPS_NEON_LOW_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
    }
    if ($receipt.operation -cin @('owner-odyssey-g3-readonly','owner-g1-claim-archive')) {
        $f=Join-Path $outbox ('g3-film-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G3-FILM-READ-V1' -or $v.nonce -cne $nonce){throw 'G3_FILM_READ_RECEIPT_INVALID'}
        if ($receipt.operation -ceq 'owner-g1-claim-archive') {
            foreach($key in @('archive_state','provider_state')) {
                $value=[string]$v.data.$key
                if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G1_ARCHIVE_RECEIPT_INVALID'}
                Write-Output ('G1_RCA_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
        foreach($key in @('scope','event','terminal','reason','block','error_type','browser_hint','result_status','first_challenge_tool','last_challenge_tool','pending_state','tab_state')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G3_FILM_READ_VALUE_INVALID'}
            Write-Output ('G3_FILM_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('p3','claim','provider','download','verified','cache','p4_200','p4_204','stdout_bytes','stderr_bytes','tool_calls','tool_errors','download_actions','browser_downloads','challenge_first','challenge_last','challenge_count','strong_challenge','ordinary_after','error_before_challenge','error_after_challenge','agy_processes','job_processes','partial_downloads','chrome_profile_processes','active_downloads')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'G3_FILM_READ_COUNT_INVALID'}
            Write-Output ('G3_FILM_'+$key.ToUpperInvariant()+'='+$value)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-readiness') {
        $file = Join-Path $outbox ('vieneu-readiness-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$v.observed_utc_epoch
        if ($v.schema -cne 'TTV-VIENEU-OWNER-READINESS-V1' -or $v.nonce -cne $nonce -or $age -lt 0 -or $age -gt 180 -or
            $v.python_scope -cnotin @('NONE','RUNNING_OWNER_EXECUTABLE','OWNER_PY_LAUNCHER_FALLBACK') -or
            $v.owner_task -cnotin @('Ready','Running','Disabled','Queued','Unknown','UNKNOWN') -or
            $v.installed_voice_adapter -cnotin @('PRESENT','MISSING') -or
            $v.free_ram_mib -lt 0 -or $v.free_ram_mib -gt 1048576) { throw 'VIENEU_RECEIPT_SCOPE_INVALID' }
        foreach ($name in @('python','vieneu','onnxruntime','numpy','soundfile')) {
            if ([string]$v.$name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,47}$') { throw 'VIENEU_RECEIPT_VERSION_INVALID' }
        }
        foreach ($name in @('owner_task','python_scope','python','vieneu','onnxruntime','numpy','soundfile','installed_voice_adapter','free_ram_mib')) {
            Write-Output ('HOSTOPS_VIENEU_' + $name.ToUpperInvariant() + '=' + $v.$name)
        }
        if ($v.PSObject.Properties.Name -contains 'benchmark_sdk') {
            if ([string]$v.benchmark_sdk -cnotmatch '^(MISSING|[0-9]+\.[0-9]+\.[0-9]+)$' -or
                $v.model_pin -cnotin @('PRESENT','MISSING') -or $v.codec_pin -cnotin @('PRESENT','MISSING') -or
                $v.codec_main -cnotin @('MATCH','DIFFERENT','MISSING')) { throw 'VIENEU_CACHE_RECEIPT_INVALID' }
            foreach ($name in @('benchmark_sdk','model_pin','codec_pin','codec_main')) {
                Write-Output ('HOSTOPS_VIENEU_'+$name.ToUpperInvariant()+'='+$v.$name)
            }
        }
        if ($v.PSObject.Properties.Name -contains 'preflight') {
            if ([string]$v.preflight -cnotmatch '^[A-Z0-9_]{1,120}$') { throw 'VIENEU_PREFLIGHT_RECEIPT_INVALID' }
            Write-Output ('HOSTOPS_VIENEU_PREFLIGHT='+$v.preflight)
        } else {
            Write-Output 'HOSTOPS_VIENEU_MODEL_LOAD=NOT_ATTEMPTED'
        }
    }
    if ($receipt.operation -ceq 'owner-srt-install-diagnostic') {
        $file=Join-Path $outbox ('srt-install-diag-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if ($item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'SRT_INSTALL_DIAG_INVALID'}
        $r=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-SRT-INSTALL-DIAG-V1' -or $r.nonce -cne $nonce -or $r.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $r.phase -cnotin @('UNKNOWN','BEFORE_BACKUP','PREFLIGHT_PASSED','BACKUP_CREATED','RECOVERY_ATTEMPTED','ROLLED_BACK') -or $r.parser -cnotin @('OLD','NEW','OTHER','MISSING') -or $r.brain -cnotin @('OLD','NEW','OTHER','MISSING') -or $r.task -cnotin @('Running','Ready','Disabled','Unknown','Queued') -or $r.health -cnotin @('READY_FRESH','NOT_VERIFIED')) {throw 'SRT_INSTALL_DIAG_INVALID'}
        foreach ($field in @('reason','phase','parser','brain','task','health','pending','inflight','locks')) {Write-Output ('HOSTOPS_SRT_DIAG_'+$field.ToUpperInvariant()+'='+$r.$field)}
    }
    if ($receipt.operation -ceq 'owner-multisub-benchmark') {
        $file=Join-Path $outbox ('multisub-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -lt 1 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'MULTISUB_BENCHMARK_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw -Encoding UTF8|ConvertFrom-Json
        if($v.schema -cne 'TTV-MULTISUB-BENCH-V1' -or $v.nonce -cne $nonce -or $v.gateway -cne 'e5b07581421cf3d1d9146e7167ae907fde6e82fe' -or $v.model -cnotmatch '^gemini-[a-z0-9-]{3,80}$' -or $v.thinking -cnotin @('low','medium','high') -or @($v.rows).Count -notin @(1,2,3,4)){throw 'MULTISUB_BENCHMARK_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_MULTISUB_MODEL='+$v.model)
        $langs=@('ja','ko','th','zh-Hans')
        for($j=0;$j -lt @($v.rows).Count;$j++){
            $row=$v.rows[$j]
            if($row.lang -cne $langs[$j] -or $row.status -cnotmatch '^[A-Z0-9_]{3,90}$' -or $row.ms -lt 0 -or $row.ms -gt 220000 -or $row.cues -notin @(0,10) -or @($row.examples).Count -ne $row.cues){throw 'MULTISUB_BENCHMARK_ROW_INVALID'}
            foreach($example in $row.examples){if($example.id -notin (1..10) -or $example.vi -isnot [string] -or $example.vi.Length -gt 400){throw 'MULTISUB_BENCHMARK_TEXT_INVALID'}}
            Write-Output ('HOSTOPS_MULTISUB_RESULT='+($row|ConvertTo-Json -Compress -Depth 5))
        }
    }
    if ($receipt.operation -ceq 'owner-hydrogen-benchmark') {
        $f=Join-Path $outbox ('hydrogen-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if ($item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'HYDROGEN_BENCHMARK_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        if ($v.schema -cne 'TTV-HYDROGEN-BENCH-V1' -or $v.nonce -cne $nonce -or $v.configured -cnotin @('gemini-4-hydrogen-high','gemini-4-hydrogen-medium','OTHER') -or $v.rows.Count -notin @(1,2)) {throw 'HYDROGEN_BENCHMARK_INVALID'}
        Write-Output ('HOSTOPS_HYDROGEN_CONFIGURED='+$v.configured)
        foreach ($row in $v.rows) {
            if ($row.level -cnotin @('high','medium','hydrogen','neon') -or $row.status -cnotmatch '^[A-Z0-9_]{3,75}$' -or $row.ms -lt 0 -or $row.ms -gt 220000 -or $row.cues -notin @(0,50) -or $row.examples.Count -gt 8) {throw 'HYDROGEN_BENCHMARK_ROW_INVALID'}
            Write-Output ('HOSTOPS_HYDROGEN_RESULT='+($row | ConvertTo-Json -Compress -Depth 5))
        }
    }
    if ($receipt.operation -ceq 'owner-srt-parser-install') {
        $file = Join-Path $outbox ('srt-parser-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'SRT_PARSER_INSTALL_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-SRT-PARSER-INSTALL-V1' -or $r.nonce -cne $nonce -or $r.status -cne 'INSTALLED' -or $r.modules -ne 2 -or $r.owner -cne 'READY_FRESH' -or $r.source -cne 'UNCHANGED') { throw 'SRT_PARSER_INSTALL_RECEIPT_INVALID' }
        foreach ($field in @('status','modules','owner','source')) { Write-Output ('HOSTOPS_SRT_PARSER_' + $field.ToUpperInvariant() + '=' + $r.$field) }
    }
    if ($receipt.operation -ceq 'owner-spiderman-en-stage') {
        $file = Join-Path $outbox ('en-stage-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'EN_STAGE_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-OWNER-EN-STAGE-V1' -or $r.nonce -cne $nonce -or $r.status -cnotin @('READY_EXISTING','READY_EXACT_MEDIA','HOLD') -or $r.media -cnotin @('EXACT_METADATA','UNVERIFIED') -or $r.reason -cnotmatch '^[A-Z][A-Z0-9_]{2,100}$' -or [int]$r.cues -lt 0 -or [int]$r.cues -gt 50000 -or [int]$r.bytes -lt 0 -or [int]$r.bytes -gt 10000000) { throw 'EN_STAGE_RECEIPT_INVALID' }
        foreach ($field in @('status','media','cues','bytes','reason')) { Write-Output ('HOSTOPS_EN_STAGE_' + $field.ToUpperInvariant() + '=' + $r.$field) }
    }
    if ($receipt.operation -ceq 'owner-lan-rebind-and-neutral-install') {
        $file = Join-Path $outbox ('lan-rebind-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'LAN_REBIND_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-LAN-REBIND-RECEIPT-V1' -or $r.nonce -cne $nonce -or $r.pc -cnotin @('REBIND_APPLIED','EXISTING_ENDPOINT') -or $r.owner -cne 'READY_FRESH' -or $r.modules -cne 'TWO_NEW_VERIFIED' -or $r.tv -cnotin @('NOT_NEEDED','ADB_NOT_READY','STAGED_PENDING_PLAYER_IMPORT','STAGE_FAILED_ROLLED_BACK','STAGE_FAILED_RECONCILE')) { throw 'LAN_REBIND_RECEIPT_INVALID' }
        foreach ($field in @('pc','owner','modules','tv')) {
            Write-Output ('HOSTOPS_LAN_REBIND_' + $field.ToUpperInvariant() + '=' + $r.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-brain-r2-startup-trace') {
        $file = Join-Path $outbox ('owner-brain-startup-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw 'HOSTOPS_BRAIN_STARTUP_RECEIPT_MISSING'
        }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_BRAIN_STARTUP_RECEIPT_INVALID'
        }
        $diag = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','observed_utc_epoch','status',
                    'stage','kind','code','boots','failures','worker','progressive','bind_state','listener')
        if ($diag.schema -cne 'TTV-OWNER-BRAIN-R2-STARTUP-DIAG-V1' -or
            $diag.nonce -cne $nonce -or
            (@($diag.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $diag.status -cnotin @('NO_MATCHING_STARTUP','LOG_MISSING',
                'LOG_NOT_READABLE','BOOT_OBSERVED',
                'FAILURE_TRACE_OBSERVED','BOUNDS_INVALID') -or
            $diag.bind_state -cnotin @('UNKNOWN','LOCAL_ADDRESS_PRESENT','LOCAL_ADDRESS_MISSING') -or
            $diag.listener -cnotin @('UNKNOWN','NONE','OTHER','TORRENT_TV_OWNED') -or
            $diag.stage -cnotmatch '^[A-Z][A-Z0-9_]{2,75}$' -or
            $diag.kind -cnotmatch '^[A-Za-z][A-Za-z0-9_]{2,50}$' -or
            $diag.code -cnotmatch '^[A-Z][A-Z0-9_]{2,90}$' -or
            $diag.worker -cnotin @('MISSING','INVALID','SUPPORTS_FIRST50','NO_FIRST50_CONSTRUCTOR') -or
            $diag.progressive -cnotin @('MISSING','INVALID','SUPPORTS_FIRST50','NO_FIRST50_CONSTRUCTOR') -or
            ($diag.boots -isnot [int] -and $diag.boots -isnot [long]) -or
            ($diag.failures -isnot [int] -and $diag.failures -isnot [long])) {
            throw 'HOSTOPS_BRAIN_STARTUP_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$diag.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $diag.boots -lt 0 -or $diag.boots -gt 20 -or
            $diag.failures -lt 0 -or $diag.failures -gt 20) {
            throw 'HOSTOPS_BRAIN_STARTUP_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_BRAIN_STARTUP_STATUS=' + $diag.status)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_STAGE=' + $diag.stage)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_KIND=' + $diag.kind)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_CODE=' + $diag.code)
        Write-Output ('HOSTOPS_BRAIN_BIND_STATE=' + $diag.bind_state)
        Write-Output ('HOSTOPS_BRAIN_LISTENER=' + $diag.listener)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_BOOT_COUNT=' + $diag.boots)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_FAILURE_COUNT=' + $diag.failures)
        Write-Output ('HOSTOPS_BRAIN_P2_WORKER_FIRST50=' + $diag.worker)
        Write-Output ('HOSTOPS_BRAIN_P2_PROGRESSIVE_FIRST50=' + $diag.progressive)
    }
    if ($receipt.operation -ceq 'owner-brain-r2-diagnostic') {
        $path = Join-Path $outbox ('owner-brain-r2-diagnostic-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw 'HOSTOPS_BRAIN_DIAG_MISSING'
        }
        $item = Get-Item -LiteralPath $path -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_BRAIN_DIAG_RECEIPT_INVALID'
        }
        $result = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','observed_utc_epoch','prior_log',
                    'reason','phase','error_kind','source_line','overlay_status','overlay_at','overlay_error','overlay_missing','task','heartbeat','matched','missing','invalid')
        $reasonCode = [string]$result.reason
        if ($result.schema -cne 'TTV-OWNER-BRAIN-R2-DIAG-V1' -or
            $result.nonce -cne $nonce -or
            (@($result.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $result.prior_log -isnot [bool] -or
            ($reasonCode -cnotmatch '^HOLD_[A-Z0-9_]{3,75}$' -and
                $reasonCode -cnotin @('NO_PRIOR_BRAIN_INSTALL_LOG',
                                     'FAILED_ROLLED_BACK','INSTALL_SUCCEEDED_IN_LOG',
                                     'UNCLASSIFIED_PRIVATE_FAILURE')) -or
            $result.phase -cnotin @('NOT_OBSERVED','BEFORE_PREFLIGHT',
                                      'PREFLIGHT_COMPLETE','BACKUP_CREATED') -or
            $result.error_kind -cnotin @('NONE','PS_MISSING_PROPERTY',
                'PS_COMMAND_NOT_FOUND','PS_PARSE','PS_ARGUMENT',
                'FILE_NOT_FOUND','PS_RUNTIME','OTHER_PRIVATE_EXCEPTION') -or
            ($result.source_line -isnot [int] -and $result.source_line -isnot [long]) -or
            $result.source_line -lt 0 -or $result.source_line -gt 999 -or
            $result.overlay_status -cnotin @('PASS','FAIL','NO_PYTHON_RESULT',
                'PYTHON_LAUNCH_FAILED') -or
            $result.overlay_at -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.overlay_error -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.overlay_missing -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.task -cnotin @('Running','Ready','Disabled') -or
            $result.heartbeat -cnotin @('FRESH_PID_BOUND','NOT_VERIFIED') -or
            ($result.matched -isnot [int] -and $result.matched -isnot [long]) -or
            ($result.missing -isnot [int] -and $result.missing -isnot [long]) -or
            ($result.invalid -isnot [int] -and $result.invalid -isnot [long])) {
            throw 'HOSTOPS_BRAIN_DIAG_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$result.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $result.matched -lt 0 -or $result.matched -gt 14 -or
            $result.missing -lt 0 -or $result.missing -gt 14 -or
            $result.invalid -lt 0 -or $result.invalid -gt 14 -or
            $result.matched + $result.missing + $result.invalid -gt 14) {
            throw 'HOSTOPS_BRAIN_DIAG_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_BRAIN_R2_PRIOR_LOG=' + [string]$result.prior_log)
        Write-Output ('HOSTOPS_BRAIN_R2_REASON=' + $reasonCode)
        Write-Output ('HOSTOPS_BRAIN_R2_PHASE=' + $result.phase)
        Write-Output ('HOSTOPS_BRAIN_R2_ERROR_KIND=' + $result.error_kind)
        Write-Output ('HOSTOPS_BRAIN_R2_SOURCE_LINE=' + $result.source_line)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_STATUS=' + $result.overlay_status)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_AT=' + $result.overlay_at)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_ERROR=' + $result.overlay_error)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_MISSING=' + $result.overlay_missing)
        Write-Output ('HOSTOPS_BRAIN_R2_TASK=' + $result.task)
        Write-Output ('HOSTOPS_BRAIN_R2_HEARTBEAT=' + $result.heartbeat)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_MATCH=' + $result.matched)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_MISSING=' + $result.missing)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_INVALID=' + $result.invalid)
    }
    if ($receipt.operation -ceq 'owner-brain-neutral-diagnostic') {
        $p = Join-Path $outbox ('owner-neutral-diag-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $p -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'NEUTRAL_DIAG_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-OWNER-NEUTRAL-DIAG-V1' -or $r.nonce -cne $nonce -or
            $r.reason -cnotin @('NO_LOG',
    'UNCLASSIFIED',
    'NOT_FOUND',
    'PINNED_SOURCE_HASH_MISMATCH',
    'PINNED_SOURCE_PATH_INVALID',
    'TRUSTED_SOURCE_BRANCH_DRIFT',
    'NETWORK_FETCH_FAILED',
    'PS_RUNTIME_ERROR',
    'ROLLED_BACK',
    'HOLD_DIRECTORY_INVALID',
    'HOLD_FILE_INVALID',
    'HOLD_OWNER_TASK_IDENTITY_DRIFT',
    'HOLD_PENDING_OWNER_EVENTS',
    'HOLD_OWNER_TASK_STATE_UNKNOWN',
    'HOLD_RESIDUAL_WORKER_SET_UNEXPECTED',
    'HOLD_RESIDUAL_IDENTITY_UNVERIFIED',
    'HOLD_RESIDUAL_TASK_REENABLED',
    'HOLD_RESIDUAL_CHANGED',
    'HOLD_RESIDUAL_NOT_STOPPED',
    'HOLD_INTERACTIVE_OWNER_REQUIRED',
    'HOLD_OWNER_TASK_NOT_RUNNING_OR_READY',
    'HOLD_OWNER_HEARTBEAT_NOT_VERIFIED',
    'HOLD_STOPPED_TASK_RESIDUAL_WORKERS',
    'HOLD_PINNED_DOWNLOAD_HASH_DRIFT',
    'HOLD_INSTALLED_ENTRYPOINT_SHA_DRIFT',
    'HOLD_STAGED_SOURCE_SHA_DRIFT',
    'HOLD_STAGED_OVERLAY_IMPORT_FAILED_OWNER_UNCHANGED',
    'HOLD_BACKUP_HASH_INVALID',
    'HOLD_OWNER_NOT_STOPPED_DURING_APPLY',
    'HOLD_SOURCE_CHANGED_DURING_APPLY',
    'HOLD_NEW_MODULE_PATH_CONFLICT',
    'HOLD_INSTALLED_BASELINE_CHANGED',
    'HOLD_TEMP_COPY_DRIFT',
    'HOLD_POST_REPLACE_HASH_CHANGED',
    'HOLD_OFFLINE_IMPORT_FAILED',
    'HOLD_FRESH_OWNER_NOT_VERIFIED',
    'HOLD_ROLLBACK_NEW_FILE_DRIFT',
    'HOLD_ROLLBACK_BACKUP_DRIFT',
    'HOLD_ROLLBACK_INSTALLED_DRIFT',
    'HOLD_ROLLBACK_ORIGINAL_HASH_CHANGED',
    'HOLD_ROLLBACK_OWNER_HEARTBEAT_FAILED_TASK_HOLD') -or
            $r.prior -cnotin @('NOT_FOUND','OTHER','FAILED_NO_RETRY','SUCCESS') -or
            $r.task -cnotin @('Ready','Disabled','Running','Queued','Unknown') -or
            $r.agy -cnotin @('OLD','NEW','DRIFT','MISSING') -or
            $r.inbox -cnotin @('OLD','NEW','DRIFT','MISSING')) { throw 'NEUTRAL_DIAG_RECEIPT_INVALID' }
        foreach ($f in @('reason','prior','task','agy','inbox')) {
            Write-Output ('HOSTOPS_NEUTRAL_DIAG_' + $f.ToUpperInvariant() + '=' + $r.$f)
        }
    }
    if ($receipt.operation -ceq 'torrserver-autostart-apply') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('ts-autostart-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-TS-AUTOSTART-V1' -or $v.nonce -cne $nonce -or $v.result -cnotin @('HOLD','CONFIGURED','TASK_CREATED_READBACK_HOLD','CONFIGURED_RUNNING_READY','CONFIGURED_RUNTIME_UNVERIFIED')){throw 'TS_AUTOSTART_RECEIPT_INVALID'}
        foreach($key in @('result','phase','error_type')){
            if([string]$v.$key -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'TS_AUTOSTART_ENUM_INVALID'}
            Write-Output ('TS_AUTOSTART_'+$key.ToUpperInvariant()+'='+$v.$key)
        }
        foreach($key in @('hash_match','data_present','task_created','boot','noninteractive','limited','restart','ignore_new','unlimited','hidden','loopback','lan','version','library','processes','error_line')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 100000){throw 'TS_AUTOSTART_COUNT_INVALID'}
            Write-Output ('TS_AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        Write-Output ('TS_AUTOSTART_ERROR_CODE='+[long]$v.error_code)
    }
    if ($receipt.operation -ceq 'owner-autostart-apply') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('autostart-apply-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AUTOSTART-APPLY-V1' -or $v.nonce -cne $nonce -or $v.owner -cnotin @('NOT_APPLIED','APPLIED','HOLD','READBACK_MISMATCH')){throw 'AUTOSTART_APPLY_RECEIPT_INVALID'}
        foreach($key in @('owner','owner_state','error_type')){
            if([string]$v.$key -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'AUTOSTART_APPLY_ENUM_INVALID'}
            Write-Output ('AUTOSTART_APPLY_'+$key.ToUpperInvariant()+'='+$v.$key)
        }
        foreach($key in @('backup','window_hidden','restart','battery_start','battery_run','ignore_new','unlimited','logon','ts_executables','ts_links','ts_config_dirs','ts_unique_link','ts_candidate_dirs','error_line')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt 0 -or [long]$v.$key -gt 65535){throw 'AUTOSTART_APPLY_COUNT_INVALID'}
            Write-Output ('AUTOSTART_APPLY_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
    }
    if ($receipt.operation -ceq 'owner-autostart-audit') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('autostart-audit-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AUTOSTART-AUDIT-V1' -or $v.nonce -cne $nonce){throw 'AUTOSTART_RECEIPT_INVALID'}
        if($v.PSObject.Properties.Name -contains 'error_line'){
            if([long]$v.error_line -lt 0 -or [long]$v.error_line -gt 1000 -or [string]$v.error_type -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'AUTOSTART_ERROR_INVALID'}
            Write-Output ('AUTOSTART_ERROR_LINE='+[long]$v.error_line)
            Write-Output ('AUTOSTART_ERROR_TYPE='+$v.error_type)
            return
        }
        foreach($key in @('owner_count','ts_count','ts_listeners','ts_exe','ts_exe_match','ts_args','ts_workdir','ts_config_arg','ts_user_match','ts_services','ts_service_auto','run_entries','startup_entries','owner_ready','ts_port','owner_elevated','ts_launcher_present')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt 0 -or [long]$v.$key -gt 65535){throw 'AUTOSTART_COUNT_INVALID'}
            Write-Output ('AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        foreach($key in @('ts_last_result','owner_last_result','ts_last_run','owner_last_run','ts_scheduler_log','ts_echo','ts_lan_echo','ts_library','ts_native_pid')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 4294967295L){throw 'AUTOSTART_RESULT_INVALID'}
            Write-Output ('AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        foreach($e in @($v.ts_events)){
            if($null -eq $e){continue}
            if([int]$e.id -notin @(100,101,102,103,107,110,129,200,201,202,203) -or [long]$e.code -lt -2147483648L -or [long]$e.code -gt 4294967295L -or [long]$e.time -lt 0){throw 'AUTOSTART_EVENT_INVALID'}
            Write-Output ('AUTOSTART_TS_EVENT='+[int]$e.id+' CODE='+[long]$e.code+' TIME='+[long]$e.time)
        }
        foreach($kind in @('owner','ts')){
            if($v.($kind+'_count') -ne 1){continue}
            $f=$v.$kind
            foreach($key in @('state','logon_type')){
               if([string]$f.$key -cnotmatch '^[A-Za-z0-9_]{1,40}$'){throw 'AUTOSTART_ENUM_INVALID'}
               Write-Output ('AUTOSTART_'+$kind.ToUpperInvariant()+'_'+$key.ToUpperInvariant()+'='+$f.$key)
            }
            foreach($key in @('logon','boot','triggers','actions','hidden','window_hidden','restart','unlimited','ignore_new','battery_start','battery_run','enabled','start_available')){
               if($f.$key -isnot [ValueType] -or [long]$f.$key -lt 0 -or [long]$f.$key -gt 10000){throw 'AUTOSTART_SETTING_INVALID'}
               Write-Output ('AUTOSTART_'+$kind.ToUpperInvariant()+'_'+$key.ToUpperInvariant()+'='+[long]$f.$key)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-runtime-audit') {
        $auditPath = Join-Path $outbox ('owner-runtime-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $auditPath -PathType Leaf)) {
            throw 'HOSTOPS_OWNER_AUDIT_RECEIPT_MISSING'
        }
        $auditItem = Get-Item -LiteralPath $auditPath -Force
        if ($auditItem.Length -le 0 -or $auditItem.Length -gt 4096 -or
            ($auditItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_AUDIT_RECEIPT_INVALID'
        }
        $audit = Get-Content -LiteralPath $auditPath -Raw -Encoding UTF8 |
            ConvertFrom-Json
        $names = @(
            'owner_p3_p4_entrypoint.py',
            'owner_p3_p4_runtime.py',
            'p3_signed_signal_to_owner.py',
            'owner_session_bridge.py',
            'automatic_vietsub_flow.py',
            'brain_english_inbox.py',
            'owner_r2_progressive_registry.py',
            'owner_full_flow_snapshot_v4.py',
            'dual_subtitle_catalog.py',
            'p3_p4_shared_https_route_r0.py'
        )
        if (@($audit.PSObject.Properties.Name | Sort-Object) -join ',' -cne
                'heartbeat,inflight_count,modules,nonce,observed_utc_epoch,schema,task_state' -or
            $audit.schema -cne 'TTV-OWNER-RUNTIME-AUDIT-V1' -or
            $audit.nonce -cne $nonce -or
            $audit.task_state -cnotin @('Running','Ready','Disabled','UNKNOWN') -or
            $audit.heartbeat -cnotin @('FRESH_PID_BOUND','NOT_VERIFIED') -or
            ($audit.inflight_count -isnot [int] -and $audit.inflight_count -isnot [long])) {
            throw 'HOSTOPS_OWNER_AUDIT_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$audit.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $audit.inflight_count -lt -1 -or $audit.inflight_count -gt 10000 -or
            (@($audit.modules.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($names | Sort-Object) -join ',')) {
            throw 'HOSTOPS_OWNER_AUDIT_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_OWNER_AUDIT_TASK=' + $audit.task_state)
        Write-Output ('HOSTOPS_OWNER_AUDIT_HEARTBEAT=' + $audit.heartbeat)
        Write-Output ('HOSTOPS_OWNER_AUDIT_INFLIGHT=' + $audit.inflight_count)
        foreach ($name in $names) {
            $value = [string]$audit.modules.$name
            if ($value -cnotmatch '^[0-9a-f]{64}$' -and
                $value -cnotin @('MISSING','INVALID','UNREADABLE')) {
                throw 'HOSTOPS_OWNER_AUDIT_MODULE_RESULT_INVALID'
            }
            $key = ($name.Replace('.','_')).ToUpperInvariant()
            Write-Output ("HOSTOPS_OWNER_AUDIT_$key=$value")
        }
    }
    if ($receipt.operation -ceq 'agy-website-srt-diagnostic') {
        $summaryFile = Join-Path $outbox ('agy-website-diag-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $summaryFile -PathType Leaf)) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_SUMMARY_MISSING'
        }
        $summaryItem = Get-Item -LiteralPath $summaryFile -Force
        if ($summaryItem.Length -le 0 -or $summaryItem.Length -gt 1024 -or
            ($summaryItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_SUMMARY_INVALID'
        }
        $summary = Get-Content -LiteralPath $summaryFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','prior','owner_log','error','agy_output',
                    'srt','bytes','cues','sha_match')
        $allowedErrors = @('UNDETERMINED','OWNER_OPS_OPERATION_EXIT',
            'OWNER_OPS_PINNED_SOURCE_FAILURE',
            'AGY_WEBSITE_SMOKE_CLI_NOT_AVAILABLE',
            'AGY_WEBSITE_SMOKE_NOT_STARTED','AGY_WEBSITE_SMOKE_TIMEOUT',
            'AGY_WEBSITE_SMOKE_COMMAND_FAILED',
            'AGY_WEBSITE_SMOKE_SRT_NOT_SAVED',
            'AGY_WEBSITE_SMOKE_SRT_SIZE_INVALID',
            'AGY_WEBSITE_SMOKE_NOT_SRT','AGY_WEBSITE_SMOKE_DIFFERENT_BYTES')
        if ($summary.schema -cne 'TTV-AGY-WEBSITE-DIAG-V1' -or
            $summary.nonce -cne $nonce -or
            (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $summary.prior -cnotin @('NOT_FOUND','FAILED_NO_RETRY','OTHER') -or
            $summary.owner_log -cnotin @('FOUND','NOT_FOUND') -or
            $summary.error -cnotin $allowedErrors -or
            $summary.agy_output -cnotin @('PRESENT','EMPTY','NOT_FOUND') -or
            $summary.srt -cnotin @('NOT_FOUND','EXACT_VALID_SRT',
                'VALID_DIFFERENT_HASH','INVALID_SRT','INVALID_SIZE_OR_LINK') -or
            $summary.sha_match -cnotin @('UNKNOWN','YES','NO') -or
            $summary.bytes -isnot [ValueType] -or
            [int]$summary.bytes -lt 0 -or [int]$summary.bytes -gt 2000000 -or
            $summary.cues -isnot [ValueType] -or
            [int]$summary.cues -lt 0 -or [int]$summary.cues -gt 50000) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_CONTRACT_INVALID'
        }
        foreach ($field in @('prior','owner_log','error','agy_output',
                             'srt','bytes','cues','sha_match')) {
            $value = [string]$summary.PSObject.Properties[$field].Value
            Write-Output ('AGY_WEBSITE_DIAG_' + $field.ToUpperInvariant() + '=' + $value)
        }
    }
    if ($receipt.operation -ceq 'owner-ef-r04a-offline') {
        $f=Join-Path $outbox ('ef-r04a-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','initial_count','initial_batches','extension_count','total_translated','mock_calls','unique_ordinals','first_batch','last_batch','timeline_match','reopen_no_calls','segment_complete','film_complete','p4_applied','p4_duplicate_noop','changed_source_rejected','elapsed_ms','real_provider_calls','media_http_requests')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04A-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.real_provider_calls -ne 0 -or $v.media_http_requests -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04A_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04b-offline') {
        $f=Join-Path $outbox ('ef-r04b-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','initial_count','initial_batches','extension_count','total_translated','mock_calls','unique_ordinals','first_batch','last_batch','timeline_match','reopen_no_calls','segment_complete','film_complete','p4_applied','p4_duplicate_noop','changed_source_rejected','elapsed_ms','real_provider_calls','media_http_requests','stable_identity','overlap_reused','overlap_conflict_rejected','receiver_source_rejected','off_preserved','p4_reopen','legacy_full_srt_pass','legacy_mock_calls')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04B-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.real_provider_calls -ne 0 -or $v.media_http_requests -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04B_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04c-live') {
        $f=Join-Path $outbox ('ef-r04c-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','total_translated','committed_batches','existing_batches','new_committed_batches','new_provider_success_batches','ms_50','ms_120','ms_200','elapsed_ms','last_end_ms','segment_complete','film_complete','timeline_match','nonempty','over_17cps','over_42chars','over_2lines','unchanged_text','nonascii_letter_cues','max_cps_x100','mean_cps_x100','output_saved','media_http_requests','tv_publish')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04C-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.media_http_requests -ne 0 -or $v.tv_publish -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200 -or $v.new_provider_success_batches -gt 3 -or $v.committed_batches -gt 3){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04C_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04d-offline') {
        $f=Join-Path $outbox ('ef-r04d-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','qa_status')
        $nums=@('checkpoint_count','forbidden_calls','replayed_batches','replayed_segments','replay_50_ms','replay_120_ms','replay_200_ms','replay_ms','recovered_cues','merged_bytes_match','live_50_ms','live_120_ms','live_200_ms','qa_flagged','qa_speed','qa_line_long','qa_many_lines','qa_non_nfc','qa_mojibake','qa_whitespace','mean_cps_x100','max_cps_x100','unchanged_text','qa_first50','qa_next70','qa_last80','originals_unchanged','original_files','elapsed_ms','plan_10_chars','plan_10_span_ms','plan_10_batches','plan_20_chars','plan_20_span_ms','plan_20_batches','plan_30_chars','plan_30_span_ms','plan_30_batches','plan_50_chars','plan_50_span_ms','plan_50_batches')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04D-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.forbidden_calls -ne 0 -or $v.recovered_cues -gt 200 -or $v.replayed_batches -gt 3 -or $v.qa_flagged -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04D_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r03-readonly') {
        $f=Join-Path $outbox ('ef-r03-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R03_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','identity','ffmpeg','ffprobe','fixture','track_choice','sub_langs','ffp_state','method','cue_cache','indexed_state','target_kind','checkpoint_state')
        $nums=@('fixture_cues','fixture_bytes','fixture_size','fixture_ms','live_cues','first_ms','fifty_ms','one20_ms','live_ms','live_bytes','requests','clusters','piece_bytes','piece_addresses','readers_before','readers_after','torrent_data_delta','loaded_before','loaded_after','en_tracks','en_utf8_tracks','en_text_other','en_forced','en_eligible','en_default','sub_tracks','sub_utf8','sub_other_text','sub_bitmap','sub_unknown_lang','sub_default_lang','en_name_only','ffp_sub_tracks','ffp_en_tracks','ffp_en_text','ffp_en_bitmap','indexed_a','indexed_b','index_entries_a','index_entries_b','cluster_first_ms','cluster_last_ms','cluster_complete_ms','track_a_cues','track_b_cues','track_a_first_ms','track_a_50_ms','track_a_120_ms','track_b_first_ms','track_b_50_ms','track_b_120_ms','track_a_first_pts_ms','track_b_first_pts_ms','index_payload_bytes','index_requests','fixture_b_cues','cold_pieces','cold_piece_nominal','cold_payload_bytes','warm_payload_bytes','cache_refreshes','window_hits','target_last_pts_ms','target_missing_relative','target_duplicate_points','target_unique_index_points','index_first_ms','resume_loaded','resume_new','resume_saved','resume_active_ms','resume_first_ms','resume_50_ms','resume_120_ms','resume_next_index','sparse_total','sparse_prefix','sparse_holes','sparse_skipped','sparse_last_ordinal','sparse_first_missing','sparse_ready_50','sparse_ready_120','sparse_first_capture_ms','map_points','map_warm','map_partial','map_missing','map_unknown','map_first_ms','map_last_ms','map_runs','map_longest','map_longest_start_ms','map_longest_end_ms','map_first120_warm','map_reader_piece','map_reader_start','map_reader_end','map_reader_before_ms','map_reader_after_ms','map_reader_near_warm','map_snapshot_ms','map_attempted','map_capture_first_ms','map_capture_last_ms','map_saved_longest','map_saved_start_ms','map_saved_end_ms','map_ready_region50','map_ready_region120')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R03-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R03_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R03_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000000){throw 'EF_R03_METRIC_INVALID'}}
        if($v.live_cues -gt 1400 -or $v.requests -gt 300 -or $v.live_bytes -gt 16777216 -or $v.cold_pieces -ne 0 -or $v.cold_payload_bytes -ne 0 -or $v.resume_saved -gt 1400 -or $v.resume_loaded -gt $v.resume_saved -or $v.sparse_total -gt 1400 -or $v.resume_new -gt 120 -or $v.map_points -gt 1400 -or $v.sparse_prefix -gt $v.sparse_total -or $v.sparse_ready_50 -ne [int]($v.sparse_prefix -ge 50) -or $v.sparse_ready_120 -ne [int]($v.sparse_prefix -ge 120)){throw 'EF_R03_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R03_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ts-ebml-owner-readonly') {
        $summaryFile = Join-Path $outbox ('owner-ebml-cues-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $summaryFile -PathType Leaf)) {
            throw 'HOSTOPS_OWNER_EBML_SUMMARY_MISSING'
        }
        $summaryItem = Get-Item -LiteralPath $summaryFile -Force
        if ($summaryItem.Length -le 0 -or $summaryItem.Length -gt 512 -or
            ($summaryItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_EBML_SUMMARY_INVALID'
        }
        $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
        $metrics = @('state','identity','en_ffp','en_mkv','cues_indexed',
                     'cues_relative','cues_verified','bytes','requests','ms','first_ten_ms')
        $expected = @('schema','nonce') + $metrics
        if ($row.schema -cne 'TTV-OWNER-EBML-CUES-V1' -or
            $row.nonce -cne $nonce -or
            (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($expected | Sort-Object) -join ',') -or
            [string]$row.state -cnotmatch '^[A-Z0-9_]{3,50}$' -or
            $row.identity -cnotin @('UNVERIFIED','OWNER_EVENT_MATCH')) {
            throw 'HOSTOPS_OWNER_EBML_FIELDS_INVALID'
        }
        $maxima = @{en_ffp=128;en_mkv=128;cues_indexed=30000;
                    cues_relative=30000;cues_verified=120;bytes=8388608;
                    requests=300;ms=160000;first_ten_ms=160000}
        foreach ($field in @($metrics | Where-Object { $_ -notin @('state','identity') })) {
            if ($row.$field -isnot [ValueType] -or
                [long]$row.$field -lt 0 -or [long]$row.$field -gt $maxima[$field]) {
                throw 'HOSTOPS_OWNER_EBML_COUNTER_INVALID'
            }
        }
        foreach ($field in $metrics) {
            Write-Output ('HOSTOPS_OWNER_EBML_' + $field.ToUpperInvariant() + '=' + $row.$field)
        }
        Write-Output 'HOSTOPS_OWNER_EBML_READONLY_PASS'
    }
    if ($receipt.operation -ceq 'owner-ts-en-sidecar-readonly') {
        $summaryFile = Join-Path $outbox 'owner-ts-en-sidecar.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $required = @('schema','nonce','state','metadata','endpoint',
                              'en_tracks','installed_reader','download','cues','byte_count')
                if ($row.schema -ceq 'TTV-OWNER-TS-EN-SIDECAR-V1' -and
                    $row.nonce -ceq $nonce -and
                    (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($required | Sort-Object) -join ',') -and
                    [string]$row.state -cmatch '^[A-Z0-9_]{3,70}$' -and
                    $row.metadata -cin @('NOT_RUN','MATCH','MISMATCH','UNAVAILABLE') -and
                    [string]$row.endpoint -cmatch '^[A-Z0-9_]{3,35}$' -and
                    $row.installed_reader -cin @('NOT_RUN','MISSING','FAILED','PRESENT') -and
                    $row.download -cin @('NOT_RUN','FAILED','VALID_SRT') -and
                    $row.en_tracks -is [ValueType] -and [int]$row.en_tracks -ge 0 -and
                    [int]$row.en_tracks -le 64 -and
                    $row.cues -is [ValueType] -and [int]$row.cues -ge 0 -and
                    [int]$row.cues -le 30000 -and
                    $row.byte_count -is [ValueType] -and [int]$row.byte_count -ge 0 -and
                    [int]$row.byte_count -le 262144) {
                    foreach ($field in @('state','metadata','endpoint','en_tracks',
                               'installed_reader','download','cues','byte_count')) {
                        Write-Output ('HOSTOPS_TS_EN_' + $field.ToUpperInvariant() +
                                      '=' + $row.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-ts-embedded-en-readonly') {
        $summaryFile = Join-Path $outbox 'owner-ts-embedded-en.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $required = @('schema','nonce','state','metadata','ffp','en_text',
                              'en_bitmap','unlabeled_text','other_subs','elapsed_ms','ffmpeg',
                              'en_default','track_choice','prefix_result','prefix_cues',
                              'prefix_elapsed_ms','prefix_bytes','en_forced',
                              'play_status','play_elapsed_ms','play_bytes',
                              'prefix_error','prefix_exit','prefix_progress_s')
                if ($row.schema -ceq 'TTV-OWNER-EMBEDDED-EN-V1' -and
                    $row.nonce -ceq $nonce -and
                    (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($required | Sort-Object) -join ',') -and
                    [string]$row.state -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $row.metadata -cin @('NOT_RUN','MATCH') -and
                    [string]$row.ffp -cmatch '^[A-Z0-9_]{3,30}$' -and
                    $row.ffmpeg -cin @('NOT_CHECKED','AVAILABLE','MISSING') -and
                    $row.track_choice -cin @('NOT_RUN','UNIQUE_DEFAULT','UNIQUE_NONFORCED','SAMPLE_ONLY') -and
                    [string]$row.play_status -cmatch '^(NOT_RUN|HTTP_[0-9]{3}|HTTP_OTHER|READ_TIMEOUT|UNAVAILABLE)$' -and
                    $row.prefix_error -cin @('NONE','HTTP_AUTH','HTTP_NOT_FOUND','TIMEOUT',
                                            'STREAM_MAP_INVALID','INVALID_MEDIA','CONNECTION_REFUSED',
                                            'INPUT_OPEN_FAILED','OTHER_FFMPEG_ERROR') -and
                    $row.prefix_exit -cin @('NOT_RUN','KILLED_AT_LIMIT','ZERO','NONZERO') -and
                    $row.prefix_result -cin @('NOT_RUN','FFMPEG_LAUNCH_FAILED',
                                               'CUES_120_REACHED','PARTIAL_CUES',
                                               'NO_CUES_BEFORE_DEADLINE','OUTPUT_CAP_REACHED') -and
                    $row.en_text -is [ValueType] -and [int]$row.en_text -ge 0 -and
                    [int]$row.en_text -le 128 -and
                    $row.en_bitmap -is [ValueType] -and [int]$row.en_bitmap -ge 0 -and
                    [int]$row.en_bitmap -le 128 -and
                    $row.unlabeled_text -is [ValueType] -and [int]$row.unlabeled_text -ge 0 -and
                    [int]$row.unlabeled_text -le 128 -and
                    $row.other_subs -is [ValueType] -and [int]$row.other_subs -ge 0 -and
                    [int]$row.other_subs -le 128 -and
                    $row.elapsed_ms -is [ValueType] -and [int]$row.elapsed_ms -ge 0 -and
                    [int]$row.elapsed_ms -le 120000 -and
                    $row.en_default -is [ValueType] -and [int]$row.en_default -ge 0 -and
                    [int]$row.en_default -le 128 -and
                    $row.prefix_cues -is [ValueType] -and [int]$row.prefix_cues -ge 0 -and
                    [int]$row.prefix_cues -le 120 -and
                    $row.prefix_elapsed_ms -is [ValueType] -and [int]$row.prefix_elapsed_ms -ge 0 -and
                    [int]$row.prefix_elapsed_ms -le 120000 -and
                    $row.prefix_bytes -is [ValueType] -and [int]$row.prefix_bytes -ge 0 -and
                    [int]$row.prefix_bytes -le 262144 -and
                    $row.en_forced -is [ValueType] -and [int]$row.en_forced -ge 0 -and
                    [int]$row.en_forced -le 128 -and
                    $row.play_elapsed_ms -is [ValueType] -and [int]$row.play_elapsed_ms -ge 0 -and
                    [int]$row.play_elapsed_ms -le 120000 -and
                    $row.play_bytes -is [ValueType] -and [int]$row.play_bytes -ge 0 -and
                    [int]$row.play_bytes -le 1048576 -and
                    $row.prefix_progress_s -is [ValueType] -and [int]$row.prefix_progress_s -ge 0 -and
                    [int]$row.prefix_progress_s -le 86400) {
                    foreach ($field in @('state','metadata','ffp','en_text',
                                         'en_bitmap','unlabeled_text','other_subs',
                                         'elapsed_ms','ffmpeg','en_default',
                                         'track_choice','prefix_result','prefix_cues',
                                         'prefix_elapsed_ms','prefix_bytes','en_forced',
                                         'play_status','play_elapsed_ms',
                                         'play_bytes','prefix_error','prefix_exit','prefix_progress_s')) {
                        Write-Output ('HOSTOPS_EMBEDDED_' + $field.ToUpperInvariant() +
                                      '=' + $row.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-en406-recovery-diagnostic') {
        $summaryFile = Join-Path $outbox 'en406-recovery-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','quarantine','restore','task','marker','p2')
                $causes = @('RECEIPT_NOT_UNIQUE','PRIVATE_LOG_MISSING','PRIVATE_LOG_INVALID',
                    'UNCLASSIFIED_PRIVATE_ERROR','MARKER_ARCHIVED_THEN_FAILED',
                    'TASK_DISABLED_MARKER_ORIGINAL','INTERACTIVE_OWNER_REQUIRED',
                    'ROOT_MISSING','ROOT_REPARSE_POINT','OWNER_TASK_IDENTITY_DRIFT',
                    'OWNER_TASK_NOT_RUNNING','PENDING_OWNER_EVENT',
                    'P2_UNKNOWN_OR_ACTIVE_EFFECT','MARKER_NOT_UNIQUE','FILE_MISSING',
                    'FILE_UNTRUSTED','MARKER_CONTENT_CHANGED','BLOCKED_EVENT_NOT_FOUND',
                    'BLOCKED_EVENT_NOT_RECENT','MULTIPLE_RECENT_BLOCKED_EVENTS',
                    'LATEST_BLOCKED_EVENT_NOT_BOUND','OWNER_EVENT_CLAIM_INVALID',
                    'MARKER_NEWER_THAN_EVENT','CURRENT_AI_EN_ALREADY_CACHED',
                    'CURRENT_LEGACY_EN_ALREADY_CACHED','CURRENT_FAILURE_TRACE_NOT_PROVEN',
                    'HEALTH_NOT_READABLE','UNEXPECTED_WORKER_COUNT',
                    'OWNER_WORKER_IDENTITY_UNVERIFIED','WORKERS_STILL_RUNNING',
                    'PREMOVE_CLAIM_DRIFT','ARCHIVED_BYTES_MISMATCH',
                    'RESTART_NEW_OWNER_NOT_VERIFIED','OWNER_INTERACTIVE_REQUIRED',
                    'OWNER_INSTALL_ROOT_INVALID','POST_QUARANTINE_TASK_NOT_DISABLED',
                    'OWNER_WORKERS_PRESENT','P2_STATE_MISSING',
                    'EXACT_B11_ARCHIVE_NOT_VERIFIED','REPARSE_PATH',
                    'B11_NO_RETRY_LEDGER_INVALID','P2_INFLIGHT_OR_ACTIVE_LOCK',
                    'PREVIOUS_HEALTH_UNREADABLE','INSTALLED_SOURCE_DRIFT',
                    'SOURCE_HASH_MISMATCH','POST_QUARANTINE_CONCURRENCY_DRIFT',
                    'BACKUP_HASH_MISMATCH','INSTALLED_HASH_MISMATCH',
                    'OFFLINE_IMPORT_FAILED','FRESH_OWNER_HEALTH_NOT_VERIFIED',
                    'POST_RESTART_SOURCE_HASH_DRIFT')
                if ($summary.schema -ceq 'TTV-OWNER-EN406-RECOVERY-DIAG-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($fields | Sort-Object) -join ',') -and
                    $summary.quarantine -cin $causes -and
                    $summary.restore -cin $causes -and
                    $summary.task -cin @('Running','Ready','Disabled','OTHER') -and
                    $summary.marker -cin @('UNKNOWN','ONE_ARCHIVED_NONE_ACTIVE',
                        'ONE_ACTIVE_NONE_ARCHIVED','MULTIPLE_ACTIVE','NO_MARKER_SEEN',
                        'MIXED_MARKER_STATE') -and
                    $summary.p2 -cin @('UNKNOWN','CLEAR','BUSY_OR_UNCERTAIN')) {
                    Write-Output ('HOSTOPS_EN406_DIAG_QUARANTINE=' + $summary.quarantine)
                    Write-Output ('HOSTOPS_EN406_DIAG_RESTORE=' + $summary.restore)
                    Write-Output ('HOSTOPS_EN406_DIAG_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_EN406_DIAG_MARKER=' + $summary.marker)
                    Write-Output ('HOSTOPS_EN406_DIAG_P2=' + $summary.p2)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-title178-diagnostic') {
        # Strictly bounded Owner-produced enum. Never print private log text.
        $summaryFile = Join-Path $outbox 'title178-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                if ($summary.schema -ceq 'TTV-OWNER-TITLE178-DIAG-V4' -and
                    $summary.nonce -ceq $nonce -and
                    $summary.code -cmatch '^[A-Z0-9_]{3,80}$' -and
                    $summary.primary -cmatch '^[A-Z0-9_]{3,80}$' -and
                    [int]$summary.new_count -ge 0 -and [int]$summary.new_count -le 6 -and
                    $summary.backup -cin @('NOT_PROVEN','ORIGINAL_SIX_MATCH','BACKUP_DIFFERS') -and
                    $summary.task -cin @('UNKNOWN','RUNNING','READY','NOT_RUNNING') -and
                    $summary.health -cin @('NOT_VERIFIED','READY_FRESH','READY_STALE') -and
                    $summary.import_issue -cmatch '^[A-Z0-9_]{3,90}$' -and
                    $summary.health_identity -cin @('NOT_VERIFIED','PID_NOT_FOUND',
                        'CMDLINE_MISMATCH','PID_SID_MATCH','PID_SID_MISMATCH')) {
                    Write-Output ('HOSTOPS_OWNER_TITLE178_DIAG=' + $summary.code)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_PRIMARY=' + $summary.primary)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_NEW_MODULES=' + [int]$summary.new_count + '/6')
                    Write-Output ('HOSTOPS_OWNER_TITLE178_BACKUP=' + $summary.backup)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_HEALTH=' + $summary.health)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_IMPORT_ISSUE=' + $summary.import_issue)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_HEALTH_IDENTITY=' + $summary.health_identity)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-source-trace-readonly') {
        $summaryFile = Join-Path $outbox 'source-trace.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','scope','title_source','search',
                    'route','download','cached','en_source','p2_outcome','p4_reject')
                $safeP4Rejects = @('NOT_OBSERVED','OTHER','UNCLASSIFIED',
                    'P4_ACTIVATE_SCHEMA_INVALID','P4_ACTIVATE_AUTH_INVALID',
                    'P4_ACTIVATE_REPLAY','P4_TOO_MANY_SESSIONS',
                    'P4_ASSUMED_SOURCE_MISSING','P4_PROGRESSIVE_FEED_BIND_FAILED',
                    'P4_READY_FEED_PUBLISH_FAILED','P4_TRANSLATION_START_FAILED',
                    'P3_READY_NO_CURRENT_ACCEPTED_SOURCE',
                    'P3_READY_CURRENT_MEDIA_OR_CONSENT_CHANGED',
                    'P3_READY_PRIVATE_SOURCE_NOT_READY',
                    'P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ROLLING_TV_SESSION_CHANGED',
                    'P4_ROLLING_CHECKPOINT_INVALID','P4_ROLLING_CHECKPOINT_NOT_VERIFIED',
                    'P4_ROLLING_CHECKPOINT_HASH_CHANGED','P4_ROLLING_CHECKPOINT_GAP',
                    'P4_ROLLING_SOURCE_NOT_VERIFIED','P4_ROLLING_SOURCE_RECEIPT_INVALID',
                    'P4_ROLLING_SOURCE_INDEX_INVALID','P4_ROLLING_ABANDONED_JOB_HOLD',
                    'P4_ROLLING_SOURCE_CHANGED','P4_ROLLING_REVISION_IDENTITY_INVALID')
                if ($summary.schema -ceq 'TTV-OWNER-SOURCE-TRACE-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','CURRENT_OWNER_REQUEST',
                        'SESSION_NOT_IN_TAIL','OWNER_HEALTH_UNVERIFIED') -and
                    $summary.title_source -cin @('NOT_OBSERVED','TORRENT_ALIAS','VIDEO_FILENAME') -and
                    $summary.search -cin @('NOT_OBSERVED','NO_TITLE','ROUTE_EVALUATED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.download -cin @('YES','NO') -and
                    $summary.cached -cin @('YES','NO') -and
                    $summary.en_source -cin @('NOT_OBSERVED','LOCAL_DIRECT',
                        'TORRENT_SIDECAR','CACHED') -and
                    $summary.p2_outcome -cin @('NOT_OBSERVED','VI_READY',
                        'VIETSUB_READY','REVIEW_REQUIRED') -and
                    $summary.p4_reject -cin $safeP4Rejects) {
                    Write-Output ('HOSTOPS_OWNER_SOURCE_SCOPE=' + $summary.scope)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_TITLE=' + $summary.title_source)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_SEARCH=' + $summary.search)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_ROUTE=' + $summary.route)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_DOWNLOAD=' + $summary.download)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_CACHED=' + $summary.cached)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_EN_SOURCE=' + $summary.en_source)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_P2_OUTCOME=' + $summary.p2_outcome)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_P4_REJECT=' + $summary.p4_reject)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-live-candidates-readonly') {
        $summaryFile = Join-Path $outbox 'live-candidates.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','scope','p3','route','reason',
                    'vi_rows','vi_ranked','vi_confident','en_rows','en_total',
                    'en_ranked','en_confident','en_top_score','en_top_confident',
                    'en_top_source','en_top_year','en_top_group',
                    'en_top_resolution','en_top_codec','download','cached','p2','p4')
                $countFields = @('vi_rows','vi_ranked','vi_confident',
                    'en_rows','en_total','en_ranked','en_confident','en_top_score')
                $matchFields = @('en_top_source','en_top_year','en_top_group',
                    'en_top_resolution','en_top_codec')
                $valid = $summary.schema -ceq 'TTV-OWNER-P2-LIVE-CANDIDATES-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','PRIVATE_LOG_UNAVAILABLE',
                        'OWNER_HEALTH_NOT_FRESH','SESSION_NOT_IN_TAIL',
                        'NO_DISPATCH_SINCE_RESTART','CURRENT_OWNER_SESSION','LOCAL_READ_ERROR') -and
                    $summary.p3 -cin @('NOT_OBSERVED','DISPATCHED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.reason -cin @('NOT_OBSERVED','CONFIDENT_VI_RELEASE',
                        'CONFIDENT_EN_RELEASE','EN_COVERAGE_INCOMPLETE',
                        'NO_CONFIDENT_UNAMBIGUOUS_RELEASE','NO_RANKABLE_SUBTITLES',
                        'VI_COVERAGE_INCOMPLETE') -and
                    $summary.en_top_confident -cin @('NOT_OBSERVED','YES','NO') -and
                    $summary.download -cin @('YES','NO') -and
                    $summary.cached -cin @('YES','NO') -and
                    $summary.p2 -cin @('NOT_OBSERVED','CLAIMED','BLOCKED',
                        'VI_READY','VIETSUB_READY','REVIEW_REQUIRED') -and
                    $summary.p4 -cin @('NOT_OBSERVED','REVISION_READY')
                foreach ($field in $matchFields) {
                    if ($summary.$field -cnotin @('NOT_OBSERVED','MATCH',
                            'MISSING','CONFLICT')) { $valid = $false }
                }
                foreach ($field in $countFields) {
                    if ($summary.$field -isnot [ValueType] -or
                        [int]$summary.$field -lt -1 -or
                        [int]$summary.$field -gt 10000000) { $valid = $false }
                }
                if ($valid) {
                    foreach ($field in @('scope','p3','route','reason')) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                    foreach ($field in $countFields) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + [int]$summary.$field)
                    }
                    foreach ($field in (@('en_top_confident') + $matchFields +
                        @('download','cached','p2','p4'))) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                } else { throw 'HOSTOPS_LIVE_CANDIDATE_RECEIPT_INVALID' }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-installed-hashes-readonly') {
        $summaryFile = Join-Path $outbox 'p2-baseline.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','opensubtitles','owner_bridge','p4_registry','owner')
                if ($summary.schema -cne 'TTV-P2-BASELINE-HASH-V1' -or
                    $summary.nonce -cne $nonce -or
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                        (@($fields | Sort-Object) -join ',') -or
                    $summary.opensubtitles -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.owner_bridge -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.p4_registry -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.owner -cnotin @('NOT_OBSERVED','RUNNING','READY','OTHER')) {
                    throw 'HOSTOPS_P2_BASELINE_INVALID'
                }
                Write-Output ('HOSTOPS_P2_BASELINE_OPENSUBTITLES=' + $summary.opensubtitles)
                Write-Output ('HOSTOPS_P2_BASELINE_OWNER_BRIDGE=' + $summary.owner_bridge)
                Write-Output ('HOSTOPS_P2_BASELINE_P4_REGISTRY=' + $summary.p4_registry)
                Write-Output ('HOSTOPS_P2_BASELINE_OWNER=' + $summary.owner)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-block-trace-readonly') {
        $summaryFile = Join-Path $outbox 'block-trace.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','scope','p3','route','claimed',
                    'blocked','reason','exception_type','exception_code',
                    'fault_site','provider_claim','cache','p4')
                $valid = $summary.schema -ceq 'TTV-OWNER-P2-BLOCK-TRACE-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($fields | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','LOG_UNAVAILABLE','HEALTH_STALE',
                        'SESSION_NOT_IN_TAIL','NO_DISPATCH','CURRENT_OWNER_SESSION','LOCAL_READ_ERROR') -and
                    $summary.p3 -cin @('NOT_OBSERVED','DISPATCHED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.claimed -cin @('YES','NO') -and
                    $summary.blocked -cin @('YES','NO') -and
                    $summary.provider_claim -cin @('YES','NO') -and
                    $summary.cache -cin @('YES','NO') -and
                    $summary.p4 -cin @('NOT_OBSERVED','REVISION_READY','P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_AUTH_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REJECTED_','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REPLAY','P4_ACTIVATE_REJECTED_P4_ACTIVATE_SCHEMA_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATION_REQUEST_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MAP_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MISSING','P4_ACTIVATE_REJECTED_P4_DERIVATION_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_DEVICE_SECRET_INVALID','P4_ACTIVATE_REJECTED_P4_EVENT_CALLBACK_INVALID','P4_ACTIVATE_REJECTED_P4_HTTPS_TLS_CONTEXT_REQUIRED','P4_ACTIVATE_REJECTED_P4_MOCK_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_MOCK_ONE_MEDIA_ONLY','P4_ACTIVATE_REJECTED_P4_MOCK_SOURCE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PAIRED_PORT_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FEED_BIND_FAILED','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FEED_PUBLISH_FAILED','P4_ACTIVATE_REJECTED_P4_REVISION_CURRENT_SOURCE_HOLD','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_200','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_204','P4_ACTIVATE_REJECTED_P4_ROLLING_ABANDONED_JOB_HOLD','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_GAP','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_HASH_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ACTIVATE_REJECTED_P4_ROLLING_REVISION_IDENTITY_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SELECTED_MEDIA_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_INDEX_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_RECEIPT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_TORRSERVER_FILE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_TV_SESSION_CHANGED','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_INVALID','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SESSIONS','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SOURCES','P4_ACTIVATE_REJECTED_P4_TRANSLATION_START_FAILED','P4_ACTIVATE_REJECTED_P4_VARIANT_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_VARIANT_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_VARIANT_UNSUPPORTED','P4_ACTIVATE_REJECTED_P4_VERIFIED_VI_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_UNCLASSIFIED','P4_ACTIVATE_REJECTED_OTHER','P4_REVISION_CURRENT_SOURCE_HOLD') -and
                    $summary.exception_type -cmatch '^(NOT_OBSERVED|OTHER|SubtitleApiError|ValueError|OSError|RuntimeError|FileNotFoundError|TimeoutError)$' -and
                    $summary.exception_code -cmatch '^[A-Z0-9_]{3,100}$' -and
                    $summary.reason -cmatch '^[A-Z0-9_]{3,100}$' -and
                    $summary.fault_site -cmatch '^[a-zA-Z0-9_]{3,80}$'
                if (-not $valid) { throw 'HOSTOPS_BLOCK_TRACE_INVALID' }
                foreach ($field in @('scope','p3','route','claimed','blocked',
                    'reason','exception_type','exception_code','fault_site',
                    'provider_claim','cache','p4')) {
                    Write-Output ('HOSTOPS_BLOCK_TRACE_' +
                        $field.ToUpperInvariant() + '=' + $summary.$field)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-candidate-audit-readonly') {
        $summaryFile = Join-Path $outbox 'candidate-audit.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','state','route','reason','title',
                    'vi_rows','vi_ranked','vi_confident','en_rows','en_ranked',
                    'en_confident','en_total','top_score','top_source','top_year',
                    'top_group','top_resolution','gap')
                if ($summary.schema -ceq 'TTV-OWNER-CANDIDATE-AUDIT-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.state -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $summary.route -cin @('UNKNOWN','VI_READY','EN_TRANSLATE','REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.reason -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $summary.title -cin @('UNKNOWN','TORRENT_ALIAS','FILENAME') -and
                    $summary.top_source -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_year -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_group -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_resolution -cin @('UNKNOWN','MATCH','MISSING','CONFLICT')) {
                    Write-Output ('HOSTOPS_CANDIDATE_STATE=' + $summary.state)
                    Write-Output ('HOSTOPS_CANDIDATE_ROUTE=' + $summary.route)
                    Write-Output ('HOSTOPS_CANDIDATE_REASON=' + $summary.reason)
                    Write-Output ('HOSTOPS_CANDIDATE_TITLE=' + $summary.title)
                    foreach ($field in @('vi_rows','vi_ranked','vi_confident',
                          'en_rows','en_ranked','en_confident','en_total',
                          'top_score','gap')) {
                        if ($summary.$field -is [ValueType] -and
                            [int]$summary.$field -ge -1 -and
                            [int]$summary.$field -le 10000000) {
                            Write-Output ('HOSTOPS_CANDIDATE_' +
                                $field.ToUpperInvariant() + '=' + [int]$summary.$field)
                        }
                    }
                    foreach ($field in @('top_source','top_year','top_group','top_resolution')) {
                        Write-Output ('HOSTOPS_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -cin @('owner-g1-year-fix-install', 'owner-u5-p4-cursor-install', 'owner-p2-selector-178-install',
                                 'owner-p2-coverage-178-install')) {
        $summaryFile = Join-Path $outbox 'selector-install.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','result','installed_modules','owner')
                $moduleCount = if ($receipt.operation -ceq 'owner-u5-p4-cursor-install' -and $manifest.script_sha256 -ceq '39e6a9cb4386d3e60a0b2d4fca8cafb1d0bb78aff2b1ab8a7e21c3a6026fca74') { 3 } elseif ($receipt.operation -cin @('owner-g1-year-fix-install','owner-p2-coverage-178-install')) { 1 } else { 2 }
                $codes = @('PREFLIGHT_PASS_NO_STOP','ALREADY_INSTALLED',
                    'INSTALLED_OWNER_READY','ROLLED_BACK_OWNER_READY',
                    'SELECTOR_PENDING_OWNER_EVENT','SELECTOR_P2_ACTIVE_OR_UNCERTAIN',
                    'SELECTOR_INSTALLED_BASELINE_DRIFT',
                    'SELECTOR_PARTIAL_INSTALL_NEEDS_RECONCILIATION',
                    'SELECTOR_OWNER_TASK_NOT_RUNNABLE',
                    'SELECTOR_READY_TASK_WITHOUT_OWNER',
                    'SELECTOR_READY_OWNER_IDENTITY_DRIFT',
                    'SELECTOR_STAGED_IMPORT_FAILED','SELECTOR_SOURCE_HASH_DRIFT',
                    'SELECTOR_PRESTOP_PREFLIGHT','SELECTOR_PRESTOP_TASK','SELECTOR_PRESTOP_BASELINE',
                    'SELECTOR_PRESTOP_STAGE','SELECTOR_PRESTOP_IMPORT','SELECTOR_PRESTOP_BACKUP')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-INSTALL-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.result -cin $codes -and
                    [int]$summary.installed_modules -in @(0,$moduleCount) -and
                    $summary.owner -cin @('RUNNING_READY','NOT_PROVEN')) {
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_INSTALL=' + $summary.result)
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_MODULES=' + [int]$summary.installed_modules + '/' + $moduleCount)
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_OWNER=' + $summary.owner)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-selector-install-diagnostic') {
        $summaryFile = Join-Path $outbox 'selector-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','flow','matcher','backup','task',
                    'health','p2_busy','failure')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-DIAG-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.flow -cin @('OLD','NEW','MISSING_OR_OTHER') -and
                    $summary.matcher -cin @('OLD','NEW','MISSING_OR_OTHER') -and
                    $summary.backup -cin @('NOT_OBSERVED','INCOMPLETE','ORIGINAL_TWO_MATCH') -and
                    $summary.task -cin @('Running','Ready','Disabled','OTHER') -and
                    $summary.health -cin @('NOT_PROVEN','STALE','READY_PID_SID_MATCH') -and
                    $summary.p2_busy -cin @('YES','NO','UNKNOWN') -and
                    $summary.failure -cin @('NOT_OBSERVED','ROLLBACK_UNCERTAIN',
                        'FAILED_BEFORE_STOP','ROLLED_BACK','FILE_REPLACE_ERROR',
                        'OWNER_FAILURE_UNCLASSIFIED','PRIVATE_LOG_MISSING')) {
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_FLOW=' + $summary.flow)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_MATCHER=' + $summary.matcher)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_BACKUP=' + $summary.backup)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_HEALTH=' + $summary.health)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_P2_BUSY=' + $summary.p2_busy)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_FAILURE=' + $summary.failure)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-selector-task-enable-recovery') {
        $summaryFile = Join-Path $outbox 'selector-recovery.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','task','owner','version')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-RECOVERY-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.task -ceq 'ENABLED' -and
                    $summary.owner -ceq 'PRESERVED_RUNNING_VERIFIED' -and
                    $summary.version -ceq 'OLD_TWO') {
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_TASK=ENABLED'
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_OWNER=PRESERVED_RUNNING_VERIFIED'
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_VERSION=OLD_TWO'
                }
            }
        }
    }
    return
}
# A Teacher wait is only an observation window. Keep the original request/nonce.
if ($manifest.operation -ceq 'agy-native-browser-readout-1124' -and
    $manifest.script_path -cin @('hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1','hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1')) {
    Write-Output ('HOSTOPS_TEACHER_SOURCE=' + $commit)
    Write-Output ('HOSTOPS_TEACHER_NONCE=' + $nonce)
    Write-Output 'HOSTOPS_TEACHER_STATE=PENDING_RECEIPT_NO_RETRY'
    return
}
throw 'HOSTOPS_OWNER_OPS_TIMEOUT_UNKNOWN_EFFECT_NO_RETRY'
})
    if($shas.Count -ne 1 -or $meta -cnotcontains ('app_commit='+$candidate) -or
        $meta -cnotcontains 'run_id=49066741241' -or
        $meta -cnotcontains 'schema=TTV-FLOW3-DUAL-APK-STAGE-V1' -or
        $meta -cnotcontains 'device_installed=no' -or
        (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $shas[0].Substring(7)){
        throw 'PR318_BUILD_STAGE_UNVERIFIED_NO_OWNER_CHANGE'
    }
    & git -C $env:GITHUB_WORKSPACE -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
    if($LASTEXITCODE -ne 0 -or ((& git -C $env:GITHUB_WORKSPACE rev-parse FETCH_HEAD)|Out-String).Trim() -cne $candidate){throw 'PR318_MAIN_DRIFT_NO_OWNER_CHANGE'}
    $tvInstaller=Join-Path $env:GITHUB_WORKSPACE 'hostops/jobs/g1-sdh-r2-318-tv-install.ps1'
    $tvTokens=$null; $tvErrors=$null
    [System.Management.Automation.Language.Parser]::ParseFile($tvInstaller,[ref]$tvTokens,[ref]$tvErrors)|Out-Null
    if(@($tvErrors).Count -ne 0){throw 'PR318_TV_INSTALL_PARSE_FAILED'}
    $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'PR318_TV_ADB_UNAVAILABLE_NO_OWNER_CHANGE'}
    $serial=($auth[0] -split '\s+')[0]
    if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'PR318_TV_MODEL_NO_OWNER_CHANGE'}
    $activities=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($activities)){throw 'PR318_TV_ACTIVITY_UNVERIFIED'}
    if(@($activities -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){throw 'PR318_ACTIVE_PLAYBACK_NO_OWNER_CHANGE'}
    $paths=@(& $adb -s $serial shell pm path com.spacesarmat.omp.test 2>$null|ForEach-Object{([string]$_).Trim()})
    if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)if($manifest.operation -ceq 'owner-avd18-dialogue-audition'){
    & py -3 -B -m unittest discover -s hostops/laptop-ops -p test_avd18_hash_isolation.py
    if($LASTEXITCODE -ne 0){throw 'AVD18_AUDITION_SOURCE_TEST_FAILED'}
    Write-Output 'AVD18_AUDITION_SOURCE_TEST_PASS'
}
$name = 'TorrentTV-Vietsub-Laptop-HostOps'
$task = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
if ($manifest.operation -ceq 'owner-ts-ebml-range-readonly') {
    # This probe only reads selected-file metadata and bounded byte ranges.
    # This read-only probe never triggers an Owner task or modifies the spool.
    $relative = 'hostops/laptop-ops/operations/owner-ts-ebml-range-readonly.ps1'
    if ($manifest.script_path -cne $relative -or
        $manifest.category -cne 'diagnostics' -or
        $manifest.arguments.Count -ne 0) {
        throw 'EBML_PROBE_MANIFEST_DRIFT'
    }
    $reader = Join-Path $env:GITHUB_WORKSPACE ($relative.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $reader -PathType Leaf)) {
        throw 'EBML_PROBE_READER_MISSING'
    }
    $expectedBlob = (& git rev-parse ('HEAD:' + $relative)).Trim()
    $actualBlob = (& git hash-object --path=$relative $reader).Trim()
    if ($expectedBlob -cnotmatch '^[0-9a-f]{40}$' -or
        $expectedBlob -cne $actualBlob) {
        throw 'EBML_PROBE_SOURCE_DRIFT'
    }
    & $reader
    Write-Output 'HOSTOPS_EBML_DISPATCH_READONLY_PASS'
    return
}
if ($null -eq $task) {
    Write-Output 'HOSTOPS_OWNER_OPS=HOSTOPS_SETUP_REQUIRED'
    throw 'HOSTOPS_OWNER_OPS_NOT_ENROLLED'
}
$owner = Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
function SidOf([string]$id) {
    if ($id -match '^S-\d+(?:-\d+){2,}$') { return $id }
    return ([Security.Principal.NTAccount]::new($id).Translate(
        [Security.Principal.SecurityIdentifier])).Value
}
# Teacher receipt-only observation. This path never triggers, archives or edits a request.
# Scope is the exact approved no-deadline Teacher operation, not all HostOps jobs.
if ($manifest.operation -ceq 'tr-ttv-teacher-receipt-readonly') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        $manifest.script_path -cne 'hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1') {
        throw 'HOSTOPS_TEACHER_RECEIPT_MANIFEST_DRIFT'
    }
    $spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $inbox = Join-Path $spool 'Requests'
    $outbox = Join-Path $spool 'Receipts'
    foreach ($dir in @($inbox,$outbox)) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
            ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_OPS_SPOOL_NOT_ENROLLED'
        }
    }
    $requestFile = Join-Path $inbox 'request.json'
    $receiptFile = Join-Path $outbox 'receipt.json'
    if (-not (Test-Path -LiteralPath $requestFile -PathType Leaf)) { throw 'HOSTOPS_TEACHER_REQUEST_MISSING' }
    $item=Get-Item -LiteralPath $requestFile -Force
    if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'HOSTOPS_TEACHER_REQUEST_INVALID' }
    $request=Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '\A[a-f0-9]{32}\z' -or $request.source_commit -cnotmatch '\A[a-f0-9]{40}\z') { throw 'HOSTOPS_TEACHER_REQUEST_INVALID' }
    # Resolve the original pinned manifest; never act on a different operation.
    $orig = (& git show ($request.source_commit + ':hostops/laptop-ops/manifests/current.json') | Out-String)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($orig)) { throw 'HOSTOPS_TEACHER_SOURCE_NOT_AVAILABLE' }
    $origManifest = $orig | ConvertFrom-Json
    if ($origManifest.operation -cne 'agy-native-browser-readout-1124' -or $origManifest.script_path -cnotin @('hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1','hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1')) { throw 'HOSTOPS_TEACHER_REQUEST_WRONG_OPERATION' }
    Write-Output ('HOSTOPS_TEACHER_SOURCE=' + $request.source_commit)
    Write-Output ('HOSTOPS_TEACHER_NONCE=' + $request.nonce)
    $receipt=$null
    if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
        $item=Get-Item -LiteralPath $receiptFile -Force
        if ($item.Length -gt 0 -and $item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $v=Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($v.schema -ceq 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -and $v.nonce -ceq $request.nonce -and $v.source_commit -ceq $request.source_commit -and $v.operation -ceq $origManifest.operation -and $v.result -cin @('SUCCESS','FAILED_NO_RETRY')) { $receipt=$v }
        }
    }
    if ($null -eq $receipt) {
        if ([string]$task.State -ceq 'Running') { Write-Output 'HOSTOPS_TEACHER_STATE=RUNNING' }
        else { Write-Output 'HOSTOPS_TEACHER_STATE=PENDING_RECEIPT_UNKNOWN_EFFECT_NO_RETRY' }
        return
    }
    Write-Output ('HOSTOPS_TEACHER_STATE=' + $receipt.result)
    $stage=Join-Path $outbox ('odyssey-stage-' + $request.nonce + '.json')
    if (Test-Path -LiteralPath $stage -PathType Leaf) {
        $item=Get-Item -LiteralPath $stage -Force
        if ($item.Length -gt 0 -and $item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $v=Get-Content -LiteralPath $stage -Raw | ConvertFrom-Json
            if ($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $request.nonce -and $v.reason -cmatch '^[A-Z0-9_]{3,90}$') { Write-Output ('HOSTOPS_ODYSSEY_STAGE=' + $v.reason) }
        }
    }
    return
}

# G1 training exact completed receipt only; do not start Owner or Neon again.
if ($manifest.operation -ceq 'owner-g1-neon-training') {
    $spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
    $receipt=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
    if($request.source_commit -cne '849fe1cf88ec8acc2ee5ecce8e6ef32ce1838a71' -or $request.nonce -cnotmatch '^[a-f0-9]{32}$' -or $receipt.nonce -cne $request.nonce -or $receipt.source_commit -cne $request.source_commit -or $receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'G1_TRAINING_READBACK_BINDING'}
    $stage=Join-Path $spool ('Receipts\odyssey-stage-'+$request.nonce+'.json')
    if(Test-Path -LiteralPath $stage -PathType Leaf){
        $v=Get-Content -LiteralPath $stage -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $request.nonce -or $v.reason -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'G1_TRAINING_STAGE_INVALID'}
        Write-Output ('G1_TRAINING_RESULT='+$v.reason)
    }else{Write-Output 'G1_TRAINING_STAGE_MISSING'}
    $file=Join-Path $spool ('Receipts\g21-full-report-'+$request.nonce+'.json')
    if(Test-Path -LiteralPath $file -PathType Leaf){
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'G21_TRAINING_FULL_REPORT_V1' -or $v.nonce -cne $request.nonce -or @($v.lines).Count -gt 100){throw 'G1_TRAINING_REPORT_INVALID'}
        foreach($line in @($v.lines)){
            if($line -isnot [string] -or $line -cnotmatch '^G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}$'){throw 'G1_TRAINING_LINE_INVALID'}
            Write-Output $line
        }
    }else{Write-Output 'G1_TRAINING_REPORT_MISSING'}
    Write-Output 'G1_TRAINING_READBACK_NO_REPLAY'
    return
}

# Receipt-only readback for the exact completed diagnostic. No task start, no spool mutation.
if ($manifest.operation -ceq 'owner-flow3-agy-trace-comparison') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        $manifest.script_path -cne 'hostops/laptop-ops/operations/flow3-agy-trace-comparison.ps1') {
        throw 'TRACE_READBACK_MANIFEST_DRIFT'
    }
    $spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $inbox = Join-Path $spool 'Requests'
    $outbox = Join-Path $spool 'Receipts'
    foreach ($dir in @($inbox,$outbox)) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
            ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_SPOOL_INVALID' }
    }
    $requestFile = Join-Path $inbox 'request.json'
    $receiptFile = Join-Path $outbox 'receipt.json'
    foreach ($file in @($requestFile,$receiptFile)) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw 'TRACE_READBACK_MISSING' }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_INVALID' }
    }
    $request = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    $receipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
        $request.source_commit -cne 'e700afaa121b5a75587037efcf84735c7e858846' -or
        $request.nonce -cnotmatch '^[a-f0-9]{32}$' -or
        $receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $receipt.nonce -cne $request.nonce -or
        $receipt.source_commit -cne $request.source_commit -or $receipt.operation -cne $manifest.operation -or
        $receipt.result -cne 'SUCCESS') { throw 'TRACE_READBACK_RECEIPT_MISMATCH' }
    $stage = Join-Path $outbox ('odyssey-stage-' + $request.nonce + '.json')
    if (-not (Test-Path -LiteralPath $stage -PathType Leaf)) { throw 'TRACE_READBACK_STAGE_MISSING' }
    $item = Get-Item -LiteralPath $stage -Force
    if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_STAGE_INVALID' }
    $v = Get-Content -LiteralPath $stage -Raw | ConvertFrom-Json
    if ($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $request.nonce -or
        $v.reason -cnotmatch '^FLOW3_TRACE_(?:BEFORE_[LSEO]B[01]S[01]E[01]_AFTER_[LSEO]B[01]S[01]E[01]_SRC[01]|HOLD_[A-Z0-9_]{1,65}|LOCAL_ERROR)$') { throw 'TRACE_READBACK_REASON_INVALID' }
    Write-Output ('HOSTOPS_TRACE_RESULT=' + $v.reason)
    Write-Output 'HOSTOPS_TRACE_RECEIPT_ONLY_NO_REPLAY'
    return
}
# Scoped ADB01 recovery: the previous operation's own terminal stage proved
# it connected the Redmi, but the long-lived daemon left its task running.
# Preserve verified local target + exact request + evidence before retiring only
# that maintenance instance. Never kill the daemon directly or touch OwnerAgent.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-adb-autoreconnect.ps1') {
    $sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $rq=Join-Path $sp 'Requests\request.json'
    $hist=Join-Path $sp 'History'
    $old=Get-Content -LiteralPath $rq -Raw|ConvertFrom-Json
    if($old.source_commit -cne '42e8a38fc8032021313c3a431c2236cbe05b247f' -or $old.nonce -cne '19dcaaab9957412ab8f0e2a910a1ddf0'){throw 'ADB01_PRIOR_REQUEST_DRIFT'}
    $st=Get-Content -LiteralPath (Join-Path $sp ('Receipts\odyssey-stage-'+$old.nonce+'.json')) -Raw|ConvertFrom-Json
    if($st.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $st.nonce -cne $old.nonce -or $st.reason -cne 'ADB_RESTORE_CONNECTED_REDMI_VERIFIED'){throw 'ADB01_PRIOR_STAGE_UNVERIFIED'}
    if($task.Description -cne 'TTV_LAPTOP_HOSTOPS_OWNER_INTERACTIVE_ROUTINE_V1' -or (SidOf ([string]$task.Principal.UserId)) -cne (SidOf ([string]$owner.Principal.UserId)) -or [string]$task.Principal.LogonType -ine 'Interactive' -or [string]$task.Principal.RunLevel -ine 'Limited' -or @($task.Actions).Count -ne 1 -or [string]$task.Actions[0].Arguments -cnotmatch '\A-NoLogo -NoProfile -NonInteractive -File "[A-Z]:\\[^"\r\n]*\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1"\z'){throw 'ADB01_TASK_IDENTITY_DRIFT'}
    $seed=Join-Path $hist ('adb01-target-'+$old.nonce+'.json')
    $arch=Join-Path $hist ('request-'+$old.nonce+'.json')
    $unknown=Join-Path $hist ('unknown-effect-'+$old.nonce+'.json')
    if((Test-Path -LiteralPath $arch) -or (Test-Path -LiteralPath $unknown)){throw 'ADB01_PRIOR_ARCHIVE_RECONCILE'}
    if(!(Test-Path -LiteralPath $seed)){
        $listen=@(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue|Select-Object -ExpandProperty OwningProcess -Unique)
        if($listen.Count -ne 1 -or (Get-Process -Id $listen[0]).ProcessName -ine 'adb'){throw 'ADB01_SERVER_NOT_VERIFIED'}
        $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
        $dev=@(& $adb -H 127.0.0.1 -P 5037 devices 2>$null)
        $ready=@($dev|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
        if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1){throw 'ADB01_TARGET_NOT_READY'}
        $endpoint=($ready[0] -split '\s+')[0]
        if($endpoint -cnotmatch '^(?<ip>(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}):5555$'){throw 'ADB01_TARGET_ENDPOINT_UNVERIFIED'}
        foreach($p in @(@('ro.product.model','MiTV-ASTR0'),@('ro.product.device','blueplanet'),@('ro.build.version.sdk','30'))){
            $v=((& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell getprop $p[0] 2>$null)|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $v -cne $p[1]){throw 'ADB01_TARGET_IDENTITY_MISMATCH'}
        }
        $id=((& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell getprop ro.serialno 2>$null)|Out-String).Trim()
        if($LASTEXITCODE -ne 0 -or $id -cnotmatch '^[A-Za-z0-9._-]{4,128}$' -or $id -in @('unknown','00000000')){throw 'ADB01_TARGET_SERIAL_UNVERIFIED'}
        $pkg=@(& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell pm path com.spacesarmat.omp.test 2>$null)
        if($LASTEXITCODE -ne 0 -or @($pkg|Where-Object{$_ -match '^package:'}).Count -ne 1){throw 'ADB01_TARGET_PACKAGE_UNVERIFIED'}
        $bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-ADB01-TARGET-V1';endpoint=$endpoint;identity=$id}|ConvertTo-Json -Compress))
        $fs=[IO.File]::Open($seed,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
    }
    Write-Output 'ADB01_VERIFIED_TARGET_SAVED_PRIVATE'
    if([string]$task.State -ceq 'Running'){
        Stop-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
        for($i=0;$i -lt 15;$i++){Start-Sleep -Seconds 1;$task=Get-ScheduledTask -TaskName $name -TaskPath '\';if([string]$task.State -ceq 'Ready'){break}}
    }
    if([string]$task.State -cne 'Ready'){throw 'ADB01_PRIOR_TASK_NOT_READY'}
    $archiveRequestSha256=(Get-FileHash -LiteralPath $rq -Algorithm SHA256).Hash
    Move-Item -LiteralPath $rq -Destination $arch -ErrorAction Stop
    if((Get-FileHash -LiteralPath $arch -Algorithm SHA256).Hash -cne $archiveRequestSha256){throw 'ADB01_ARCHIVE_HASH_MISMATCH'}
    [IO.File]::WriteAllText($unknown,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit;observed_stage=$st.reason}|ConvertTo-Json -Compress))
    Write-Output 'ADB01_PRIOR_REQUEST_ARCHIVED_NO_REPLAY'
}
if ([string]$task.State -cne 'Ready' -or
    [string]$task.Description -cne 'TTV_LAPTOP_HOSTOPS_OWNER_INTERACTIVE_ROUTINE_V1' -or
    [string]$task.Principal.LogonType -ine 'Interactive' -or
    [string]$task.Principal.RunLevel -ine 'Limited' -or
    [string]$task.Settings.MultipleInstances -ine 'IgnoreNew' -or
    (SidOf ([string]$task.Principal.UserId)) -cne
        (SidOf ([string]$owner.Principal.UserId)) -or
    @($task.Actions).Count -ne 1 -or
    ($null -ne $task.Triggers -and @($task.Triggers).Count -ne 0)) {
    throw 'HOSTOPS_OWNER_OPS_TASK_IDENTITY_DRIFT'
}
$action = @($task.Actions)[0]
if (-not [IO.Path]::GetFileName([string]$action.Execute).Equals(
        'pwsh.exe', [StringComparison]::OrdinalIgnoreCase) -or
    [string]$action.Arguments -cnotmatch
        '\A-NoLogo -NoProfile -NonInteractive -File "[A-Z]:\\[^"\r\n]*\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1"\z') {
    throw 'HOSTOPS_OWNER_OPS_TASK_ACTION_DRIFT'
}

$spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$inbox = Join-Path $spool 'Requests'
$outbox = Join-Path $spool 'Receipts'
foreach ($dir in @($inbox,$outbox)) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
        ((Get-Item -LiteralPath $dir -Force).Attributes -band
            [IO.FileAttributes]::ReparsePoint)) {
        throw 'HOSTOPS_OWNER_OPS_SPOOL_NOT_ENROLLED'
    }
}
$requestFile = Join-Path $inbox 'request.json'
$receiptFile = Join-Path $outbox 'receipt.json'
$history = Join-Path $spool 'History'
if ($movieIngress) {
    $movieInput = Join-Path $inbox ('agy-movie-' + $movieNonce + '.json')
    if (Test-Path -LiteralPath $movieInput) { throw 'E1_DYNAMIC_PRIOR_DISPATCH_RECONCILE' }
}
# Human-approved recovery of ONE timed-out operation: preserve the original request,
# never fabricate its receipt, and submit only an Owner read-only reconciliation.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-control-recovery-readonly.ps1') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        [string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {
        throw 'OWNER_CONTROL_RECOVERY_NOT_IDLE'
    }
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
        $old.source_commit -cne '40b23c6556bc4258b69392e6990ba4bca9e16cf3' -or
        $old.nonce -cnotmatch '^[a-f0-9]{32}$') { throw 'OWNER_CONTROL_RECOVERY_WRONG_REQUEST' }
    $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
    if ($last.LastTaskResult -ne 0 -or
        $last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2)) {
        throw 'OWNER_CONTROL_RECOVERY_TASK_RESULT_UNKNOWN'
    }
    if (-not (Test-Path -LiteralPath $history -PathType Container)) {
        New-Item -ItemType Directory -Path $history | Out-Null
    }
    $archive = Join-Path $history ('request-' + $old.nonce + '.json')
    if (Test-Path -LiteralPath $archive) { throw 'OWNER_CONTROL_RECOVERY_ARCHIVE_EXISTS' }
    $archiveHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
    Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $archiveHash) {
        throw 'OWNER_CONTROL_RECOVERY_ARCHIVE_HASH'
    }
    $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
    [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
    Write-Output 'HOSTOPS_OWNER_CONTROL_TIMEOUT_ARCHIVED_NO_REPLAY'
}
# One approved cancellation recovery, scoped to the isolated G2.1 test.
# The old effect is UNKNOWN, not success. Never replay it or modify its receipt.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/g21-skill-workspace-source-update.ps1' -and
    (Test-Path -LiteralPath $requestFile -PathType Leaf)) {
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.source_commit -ceq '2d4de5a37d01b98976114bf15b0f6288495e2edc') {
        if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $old.nonce -cnotmatch '^[a-f0-9]{32}$') {throw 'G21_CANCEL_REQUEST_INVALID'}
        if ([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {throw 'G21_CANCEL_OWNER_NOT_IDLE'}
        $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
        if ($last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2) -or $last.LastTaskResult -eq 267009) {throw 'G21_CANCEL_LAST_RUN_UNVERIFIED'}
        $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.CommandLine -and ([string]$_.CommandLine).IndexOf([string]$old.nonce,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($active.Count) {throw 'G21_CANCEL_OLD_PROCESS_STILL_ACTIVE'}
        Write-Output 'G21_CANCEL_TASK_READY_NO_NONCE_PROCESS_OBSERVED'
        $matching = $false
        if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
            $rr = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rr.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {throw 'G21_CANCEL_RECEIPT_INVALID'}
            $matching = $rr.nonce -ceq $old.nonce -and $rr.source_commit -ceq $old.source_commit
            if (-not $matching) {
                if ($rr.nonce -ceq $old.nonce) {throw 'G21_CANCEL_RECEIPT_CONFLICT'}
                $prior = Join-Path $history ('request-' + $rr.nonce + '.json')
                if (-not (Test-Path -LiteralPath $prior -PathType Leaf)) {throw 'G21_CANCEL_STALE_RECEIPT_UNBOUND'}
                $p = Get-Content -LiteralPath $prior -Raw | ConvertFrom-Json
                if ($p.nonce -cne $rr.nonce -or $p.source_commit -cne $rr.source_commit) {throw 'G21_CANCEL_STALE_RECEIPT_CONFLICT'}
            }
        }
        if (-not $matching) {
            if (-not (Test-Path -LiteralPath $history -PathType Container)) {New-Item -ItemType Directory -Path $history | Out-Null}
            $archive = Join-Path $history ('request-' + $old.nonce + '.json')
            $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
            if ((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath $record)) {throw 'G21_CANCEL_ARCHIVE_CONFLICT'}
            $priorHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
            [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
            Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $priorHash) {throw 'G21_CANCEL_ARCHIVE_HASH'}
            Write-Output 'G21_CANCEL_ARCHIVED_UNKNOWN_NO_REPLAY'
        }
    }
}

# One R04 recovery: preserve exact request and completed LAN stage; do not replay.
# The old effect is UNKNOWN, not success. Never replay it or modify its receipt.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/r04-tv-pair-resume.ps1' -and
    (Test-Path -LiteralPath $requestFile -PathType Leaf)) {
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.source_commit -ceq 'a2ec3a7aecea1c7525d18a71c8c4d2a490378013') {
        if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $old.nonce -cnotmatch '^[a-f0-9]{32}$') {throw 'R04_RECONCILE_REQUEST_INVALID'}
        if ([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {throw 'R04_RECONCILE_OWNER_NOT_IDLE'}
        $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
        if ($last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2) -or $last.LastTaskResult -eq 267009) {throw 'R04_RECONCILE_LAST_RUN_UNVERIFIED'}
        $expected=[DateTimeOffset]::Parse('2026-12-02T23:40:56Z').ToUnixTimeSeconds()
        if ([Math]::Abs([long]$old.requested_utc_epoch-$expected) -gt 120) {throw 'R04_RECONCILE_WRONG_TIME'}
        $stageFile=Join-Path $outbox ('odyssey-stage-'+$old.nonce+'.json')
        if (!(Test-Path -LiteralPath $stageFile -PathType Leaf)) {throw 'R04_RECONCILE_STAGE_MISSING'}
        $v=Get-Content -LiteralPath $stageFile -Raw|ConvertFrom-Json
        if ($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $old.nonce -or $v.reason -cne 'LAN_REBIND_OWNER_READY_TV_ADB_NOT_READY') {throw 'R04_RECONCILE_STAGE_MISMATCH'}
        $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.CommandLine -and ([string]$_.CommandLine).IndexOf([string]$old.nonce,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($active.Count) {throw 'R04_RECONCILE_OLD_PROCESS_STILL_ACTIVE'}
        Write-Output 'R04_RECONCILE_TASK_READY_NO_NONCE_PROCESS_OBSERVED'
        $matching = $false
        if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
            $rr = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rr.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {throw 'R04_RECONCILE_RECEIPT_INVALID'}
            $matching = $rr.nonce -ceq $old.nonce -and $rr.source_commit -ceq $old.source_commit
            if (-not $matching) {
                if ($rr.nonce -ceq $old.nonce) {throw 'R04_RECONCILE_RECEIPT_CONFLICT'}
                $prior = Join-Path $history ('request-' + $rr.nonce + '.json')
                if (-not (Test-Path -LiteralPath $prior -PathType Leaf)) {throw 'R04_RECONCILE_STALE_RECEIPT_UNBOUND'}
                $p = Get-Content -LiteralPath $prior -Raw | ConvertFrom-Json
                if ($p.nonce -cne $rr.nonce -or $p.source_commit -cne $rr.source_commit) {throw 'R04_RECONCILE_STALE_RECEIPT_CONFLICT'}
            }
        }
        if (-not $matching) {
            if (-not (Test-Path -LiteralPath $history -PathType Container)) {New-Item -ItemType Directory -Path $history | Out-Null}
            $archive = Join-Path $history ('request-' + $old.nonce + '.json')
            $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
            if ((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath $record)) {throw 'R04_RECONCILE_ARCHIVE_CONFLICT'}
            $priorHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
            [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
            Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $priorHash) {throw 'R04_RECONCILE_ARCHIVE_HASH'}
            Write-Output 'R04_RECONCILE_ARCHIVED_UNKNOWN_NO_REPLAY'
        }
    }
}

# Verify both exact prior receipts before sending the Owner request.
function Flow3DualTvRead([string]$requiredHash) {
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'DUAL_TV_ADB'}
    $device=($auth[0] -split '\s+')[0]
    if(((& $adb -s $device shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'DUAL_TV_MODEL'}
    $activity=((& $adb -s $device shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0){throw 'DUAL_TV_ACTIVITY'}
    if(@($activity -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){throw 'DUAL_TV_ACTIVE_PLAYBACK'}
    $paths=@(& $adb -s $device shell pm path com.spacesarmat.omp.test 2>$null|ForEach-Object{([string]$_).Trim()})
    if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'DUAL_TV_PACKAGE'}
    $remote=$Matches[1]
    $hash=((& $adb -s $device shell sha256sum $remote 2>$null)|Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $hash -notmatch '^([a-fA-F0-9]{64})\s' -or $Matches[1].ToLowerInvariant() -cne $requiredHash){throw 'DUAL_TV_INSTALLED_HASH'}
    return $device
}
if($manifest.operation -ceq 'owner-flow3-dual-apply'){
    $oldReceipt=Get-Content -LiteralPath $receiptFile -Raw|ConvertFrom-Json
    $oldRequest=Get-Content -LiteralPath $requestFile -Raw|ConvertFrom-Json
    if($oldReceipt.source_commit -cne '5b7a6f98025474a679e0947c9400f8745efe8216' -or $oldReceipt.operation -cne 'owner-flow3-dual-preflight' -or $oldReceipt.result -cne 'SUCCESS' -or $oldReceipt.nonce -cnotmatch '^[a-f0-9]{32}$' -or $oldReceipt.nonce -cne $oldRequest.nonce){throw 'DUAL_PREFLIGHT_RECEIPT'}
    $preNonce=$oldReceipt.nonce
    $cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
    $rollback=Join-Path $cache ('flow3-dual-rollback\'+$preNonce)
    $proof=Get-Content -LiteralPath (Join-Path $rollback 'preflight.json') -Raw|ConvertFrom-Json
    $candidate='d93ca6bfaa25279402ee13a2bc8960d61992c6a4'
    $newsha='9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa'
    $oldsha='5e89c35f730fa9ab4bd18fdfa898b02fbca0240fdaf828ed441d605ab2f082d8'
    if($proof.schema -cne 'TTV-FLOW3-DUAL-TV-PREFLIGHT-V1' -or $proof.nonce -cne $preNonce -or $proof.candidate -cne $candidate -or $proof.new_sha256 -cne $newsha -or $proof.old_sha256 -cne $oldsha -or $proof.signer_match -ne $true -or $proof.player_foreground -ne $false -or $proof.new_version -lt $proof.old_version){throw 'DUAL_TV_PREFLIGHT_PROOF'}
    $apk=Join-Path $cache ('flow3-dual-staged\'+$candidate+'\app-armeabi-v7a-debug.apk')
    $old=Join-Path $rollback 'previous-base.apk'
    if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newsha -or (Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant() -cne $oldsha){throw 'DUAL_APK_STAGE_DRIFT'}
    if(Test-Path -LiteralPath (Join-Path $rollback 'install-intent.json')){throw 'DUAL_PRIOR_INSTALL_RECONCILE'}
    $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
    $dualDevice=Flow3DualTvRead $oldsha
    Write-Output 'FLOW3_DUAL_TV_RECHECK_PASS'
}

# AVD18 original pre-admission failure archived by run 48582583759; use ordinary terminal receipt custody.

if (Test-Path -LiteralPath $requestFile) {
    if (-not (Test-Path -LiteralPath $receiptFile -PathType Leaf)) {
        throw 'HOSTOPS_OWNER_OPS_UNRESOLVED_PREVIOUS_REQUEST'
    }
    $oldRequest = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    $oldReceipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($oldRequest.nonce -cne $oldReceipt.nonce -or
        $oldReceipt.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {
        throw 'HOSTOPS_OWNER_OPS_UNRESOLVED_PREVIOUS_REQUEST'
    }
    if($oldRequest.source_commit -ceq 'f5be3a8dee7ece82f19269b3f1a26c309f5c1ea6' -and $oldReceipt.source_commit -ceq $oldRequest.source_commit -and $oldReceipt.result -ceq 'FAILED_NO_RETRY'){
        if($oldReceipt.operation -cin @('NONE','flow3-perf-read')){Write-Output ('PERF_PRIOR_FAILED_OPERATION='+$oldReceipt.operation)}
    }
    # Reconcile only the retired E1.2 distribution attempt before moving on.
    if ($movieIngress -and $oldRequest.source_commit -ceq 'cefe23682648f7a8c3ea67bb24c51266a77bec85') {
        $oldStage = Join-Path $outbox ('odyssey-stage-' + $oldRequest.nonce + '.json')
        if ($oldRequest.nonce -cne ([UInt64]7284152317).ToString('x32') -or
            $oldReceipt.source_commit -cne $oldRequest.source_commit -or
            $oldReceipt.result -cne 'FAILED_NO_RETRY' -or $oldReceipt.operation -cne 'NONE' -or
            (Test-Path -LiteralPath $oldStage)) {
            throw 'E1_PREVIOUS_EFFECT_RECONCILE_REQUIRED'
        }
        Write-Output ('E1_PREVIOUS_PREOP_REJECTION_SOURCE=' + $oldRequest.source_commit)
    }
    # Archive the service-owned request. The Owner-owned receipt has a
    # different ACL and must be COPIED, not moved by NETWORK_SERVICE.
    if (-not (Test-Path -LiteralPath $history -PathType Container)) {
        New-Item -ItemType Directory -Path $history -ErrorAction Stop | Out-Null
    }
    $oldRequestArchive = Join-Path $history ('request-' + $oldRequest.nonce + '.json')
    if (Test-Path -LiteralPath $oldRequestArchive) {
        throw 'HOSTOPS_OWNER_OPS_REQUEST_ARCHIVE_ALREADY_EXISTS'
    }
    Move-Item -LiteralPath $requestFile -Destination $oldRequestArchive -ErrorAction Stop
}
if (Test-Path -LiteralPath $receiptFile) {
    # Also recover the interrupted state where the prior request was moved
    # but moving its Owner-owned receipt was denied. Never erase that proof.
    $item = Get-Item -LiteralPath $receiptFile -Force -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 512 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_RECEIPT_INVALID'
    }
    $oldReceipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($oldReceipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
        $oldReceipt.nonce -cnotmatch '\A[0-9a-f]{32}\z' -or
        $oldReceipt.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_RECEIPT_NOT_TERMINAL'
    }
    $oldRequestArchive = Join-Path $history ('request-' + $oldReceipt.nonce + '.json')
    if (-not (Test-Path -LiteralPath $oldRequestArchive -PathType Leaf)) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_REQUEST_ARCHIVE_MISSING'
    }
    $archivedRequest = Get-Content -LiteralPath $oldRequestArchive -Raw | ConvertFrom-Json
    if ($archivedRequest.nonce -cne $oldReceipt.nonce -or
        $archivedRequest.source_commit -cne $oldReceipt.source_commit) {
        throw 'HOSTOPS_OWNER_OPS_ARCHIVED_REQUEST_RECEIPT_MISMATCH'
    }
    $oldReceiptArchive = Join-Path $history ('receipt-' + $oldReceipt.nonce + '.json')
    if (-not (Test-Path -LiteralPath $oldReceiptArchive)) {
        Copy-Item -LiteralPath $receiptFile -Destination $oldReceiptArchive -ErrorAction Stop
    }
    if ((Get-FileHash -LiteralPath $receiptFile -Algorithm SHA256).Hash -cne
        (Get-FileHash -LiteralPath $oldReceiptArchive -Algorithm SHA256).Hash) {
        throw 'HOSTOPS_OWNER_OPS_RECEIPT_ARCHIVE_HASH_MISMATCH'
    }
    Write-Output 'HOSTOPS_OWNER_OPS=TERMINAL_RECEIPT_COPIED_NO_DELETE'
}

# Single continuous production request: avoid unnecessary provider work if a different player is active.
if ($manifest.operation -ceq 'owner-g2-production-once') {
    $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'G2_PROD_DEVICE_UNAVAILABLE'}
    $serial=($auth[0] -split '\s+')[0]
    if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'G2_PROD_MODEL'}
    $act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0){throw 'G2_PROD_ACTIVITY_UNVERIFIED'}
    if(@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){
        Write-Output 'G2_PROD_HOLD_EXISTING_PLAYER_BEFORE_SUBMIT'
        return
    }
}

$nonce = [Guid]::NewGuid().ToString('N')
if ($movieIngress) {
    $nonce = $movieNonce
    $movieSchema = if ($movieMode -ceq 'play') {'TTV-AGY-MOVIE-PLAY-V1'} else {'TTV-AGY-MOVIE-CHECK-V1'}
    $movieBytes = [Text.UTF8Encoding]::new($false).GetBytes((@{
        schema=$movieSchema; request_id=$nonce; source_commit=$commit
        title=$movieTitle; year=$movieYear
    } | ConvertTo-Json -Compress))
    if ($movieBytes.Length -gt 2048) { throw 'E1_DYNAMIC_INPUT_TOO_LARGE' }
    $movieStream = [IO.File]::Open($movieInput,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $movieStream.Write($movieBytes,0,$movieBytes.Length); $movieStream.Flush($true) }
    finally { $movieStream.Dispose() }
    Write-Output 'E1_DYNAMIC_INPUT_ACCEPTED'
}
if ($manifestSha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw 'HOSTOPS_OWNER_OPS_MANIFEST_SHA_INVALID_BEFORE_SUBMIT' }
$request = [ordered]@{
    schema = 'TTV-LAPTOP-HOSTOPS-REQUEST-V1'
    nonce = $nonce
    source_commit = $commit
    manifest_path = $manifestRel
    manifest_sha256 = $manifestSha256
    requested_utc_epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}
$bytes = [Text.UTF8Encoding]::new($false).GetBytes(($request | ConvertTo-Json -Compress))
if ($bytes.Length -gt 1024) { throw 'HOSTOPS_OWNER_OPS_REQUEST_TOO_LARGE' }
$temp = Join-Path $inbox ('request-' + $nonce + '.tmp')
[IO.File]::WriteAllBytes($temp, $bytes)
[IO.File]::Move($temp, $requestFile)
Start-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
Write-Output 'HOSTOPS_OWNER_OPS=OWNER_TASK_TRIGGERED'
# A maintenance transaction may include two independently bounded health
# observations and rollback. The former 200 s bound expired during recovery
# and mislabeled the completed Owner-side operation as an unknown effect.
# Diagnostic jobs retain the short bound; no retry is issued on expiry.
$waitSeconds = if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-g1-rca-install.ps1' -and $manifest.script_sha256 -ceq 'cb2d55d1e7d0933030e547de68c1ea090ccfe109410c7fd0c79f921099a7f281') { 380 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd19-prosody-transfer.ps1' -and $manifest.script_sha256 -ceq '40350d80371f608270d8f04ff670556982589ab760f3017d7d8fef7864ca94ed') { 520 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd19-dual-reference-demo.ps1' -and $manifest.script_sha256 -ceq '3934cf6b5dea8494bd487a12163e15749d4648046b1536767c9d52a703bdaf5b') { 280 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd18-dialogue-audition.ps1' -and $manifest.script_sha256 -ceq 'bd7843b943e17dcd079bf87dadd20672881e8be559c1c85a7a623fb798d1ea02') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-multisub-benchmark.ps1' -and $manifest.script_sha256 -ceq 'cfb498e97226905b82d8e5e880ff2fb2f0e84f341a29f5e039260e72f10e1eac') { 850 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/agy-r1b-fixture.ps1' -and $manifest.script_sha256 -ceq 'e2ba006575c47b20f4eaad79f827b32eb995c5613cb5098c0b64186c17e6e819') { 1050 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-ef-r04c-live.ps1' -and $manifest.script_sha256 -ceq '54c1d35d0517e0fb9fa75eb62b44d42ffabea1472133fc745995e92a5927a875') { 750 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/bt09d-asr-crosscheck.ps1') { 1500 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/bt09-movie-audio-qa.ps1') { 1500 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1') { 1200 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-breeder-checkpoint-readonly.ps1' -and $manifest.script_sha256 -ceq '9700f4cf5b2f61492b0f81f90ddfa45ffc05dfa3650e3d4575f570ca49588d17') { 450 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-cinematic-demo.ps1' -and $manifest.script_sha256 -ceq '3c2745938cbd6f2c1b766bb0db53014f0df901301bdd45cbfc8f08a9d453060a') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r3b-demo.ps1' -and $manifest.script_sha256 -ceq 'bb9611db0070852ca4fe998c30caf546c1147f3a0b72aaf02e6e600f3f80a0b8') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r4b-demo.ps1' -and $manifest.script_sha256 -ceq '72bfefe1d332ce98e536f0bf030b66d17c8eeec2757d14f0c4fb9f0880ea0089') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r4c-demo.ps1' -and $manifest.script_sha256 -ceq 'a44392c84ee4b8c244134d138241114d2049b12b3262e27e4f21dcae317852d4') { 560 } elseif ($manifest.category -ceq 'owner-maintenance') { 600 } else { 200 }
for ($i=0; $i -lt $waitSeconds; $i++) {
    Start-Sleep -Seconds 1
    if (-not (Test-Path -LiteralPath $receiptFile -PathType Leaf)) { continue }
    $item = Get-Item -LiteralPath $receiptFile -Force
    if ($item.Length -gt 512 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
    $receipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
        $receipt.nonce -cne $nonce -or
        $receipt.source_commit -cne $commit) { continue }


    if ($manifest.operation -ceq 'g1-encoding-recover') {
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'G1_ENCODING_OWNER_FAILED'}
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 512 -or $item.Length -le 0 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G1_ENCODING_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G1_ENCODING_[A-Z0-9_]{3,120}$'){throw 'G1_ENCODING_RECEIPT_UNBOUND'}
        Write-Output ('G1_ENCODING_OWNER_RESULT='+$v.reason)
        return
    }

    if ($receipt.operation -ceq 'owner-avd19-prosody-transfer') {
        if($receipt.result -cne 'SUCCESS'){throw 'AVD19_OWNER_FAILED'}
        $f=Join-Path $outbox ('avd19-prosody-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD19_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD19-PROSODY-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'AVD19_SUMMARY_UNBOUND'}
        Write-Output ('AVD19_PROSODY_TRANSFER='+($v.summary|ConvertTo-Json -Depth 12 -Compress))
        Write-Output ('AVD19_PROSODY_FOLDER=TorrentTV-AVD19-Prosody-'+$nonce)
        if($v.summary.status -cne 'PASS'){throw 'AVD19_DEMO_NOT_PASS'}
        return
    }

    if ($receipt.operation -ceq 'owner-avd19-dual-reference-demo') {
        if($receipt.result -cne 'SUCCESS'){throw 'AVD19_OWNER_FAILED'}
        $f=Join-Path $outbox ('avd19-dual-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD19_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD19-DUAL-REFERENCE-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'AVD19_SUMMARY_UNBOUND'}
        Write-Output ('AVD19_DUAL_REFERENCE='+($v.summary|ConvertTo-Json -Depth 12 -Compress))
        Write-Output ('AVD19_DEMO_FOLDER=TorrentTV-AVD19-Voices-'+$nonce)
        if($v.summary.status -cne 'PASS'){throw 'AVD19_DEMO_NOT_PASS'}
        return
    }

    if ($receipt.operation -ceq 'owner-native-retry-unlock' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('native-retry-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-NATIVE-RETRY-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_]{3,80}$'){throw 'NATIVE_RETRY_RECEIPT_UNBOUND'}
        Write-Output ('NATIVE_RETRY_STATUS='+$v.status)
    }
    if ($receipt.operation -ceq 'owner-mutiny-source-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'MUTINY_SOURCE_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('mutiny-source-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MUTINY-SOURCE-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 80){throw 'MUTINY_SOURCE_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^MUTINY_[A-Z_0-9]+=[A-Za-z0-9_,=.-]+$'){throw 'MUTINY_SOURCE_READ_INVALID'};Write-Output $line}
        return
    }
    if ($receipt.operation -ceq 'owner-sdh-clean-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'SDH_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('sdh-clean-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-SDH-CLEAN-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 80){throw 'SDH_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^SDH_[A-Z_0-9]+=[A-Za-z0-9_]+$'){throw 'SDH_READ_INVALID'};Write-Output $line}
        if(@($v.lines|Where-Object{$_ -clike 'SDH_AUDIT_ERROR=*'}).Count -gt 0){throw 'SDH_READ_INCOMPLETE'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr318-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR318_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr318-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR318-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 2 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR318_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR318_INSTALL_STATUS='+$v.status)
        Write-Output ('PR318_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR318_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 2 -or $v.status -cnotin @('PASS_TWO_MODULES_FRESH_OWNER','PASS_TWO_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR318_OWNER_HOLD'}
        Write-Output 'PR318_OWNER_TWO_MODULES_VERIFIED_BEFORE_APK'
        & (Join-Path $env:GITHUB_WORKSPACE 'hostops/jobs/g1-sdh-r2-318-tv-install.ps1')
        if(!$?){throw 'PR318_TV_INSTALL_FAILED'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr317-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR317_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr317-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR317-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 2 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR317_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR317_INSTALL_STATUS='+$v.status)
        Write-Output ('PR317_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR317_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 2 -or $v.status -cnotin @('PASS_TWO_MODULES_FRESH_OWNER','PASS_TWO_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR317_OWNER_HOLD'}
        Write-Output 'PR317_OWNER_ONLY_EXISTING_APK_UNCHANGED'
        return
    }
    if ($receipt.operation -ceq 'owner-pr316-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR316_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr316-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR316-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 3 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR316_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR316_INSTALL_STATUS='+$v.status)
        Write-Output ('PR316_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR316_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 3 -or $v.status -cnotin @('PASS_THREE_MODULES_FRESH_OWNER','PASS_THREE_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR316_OWNER_HOLD'}
        Write-Output 'PR316_OWNER_ONLY_EXISTING_APK_UNCHANGED'
        return
    }
    if ($receipt.operation -ceq 'owner-mutiny-reset-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'MUTINY_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('mutiny-reset-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MUTINY-RESET-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 60){throw 'MUTINY_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^MUTINY_[A-Z_0-9]+=[A-Za-z0-9_,=]+$'){throw 'MUTINY_READ_INVALID'};Write-Output $line}
        return
    }
    if ($receipt.operation -ceq 'owner-pr315-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR315_OWNER_OPERATION_FAILED_NO_TV_INSTALL'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr315-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR315-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 20){throw 'PR315_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR315_INSTALL_STATUS='+$v.status)
        Write-Output ('PR315_INSTALL_MODULES='+$v.installed)
        if($v.installed -ne 20 -or $v.status -cnotin @('PASS_TWENTY_MODULES_FRESH_OWNER','PASS_TWENTY_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR315_OWNER_HOLD_NO_TV_INSTALL'}
        & (Join-Path $env:GITHUB_WORKSPACE 'hostops/jobs/g1-rst-315-tv-install.ps1')
        if(!$?){throw 'PR315_TV_INSTALL_FAILED'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr313-install' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr313-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR313-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 4){throw 'PR313_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR313_INSTALL_STATUS='+$v.status)
        Write-Output ('PR313_INSTALL_MODULES='+$v.installed)
    }
    if ($receipt.operation -ceq 'g1-owner-session-benchmark') {
        if($receipt.result -cne 'SUCCESS'){throw 'G1_BENCHMARK_OWNER_FAILED'}
        $f=Join-Path $outbox ('g1-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G1_BENCHMARK_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G1-READONLY-BENCHMARK-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'G1_BENCHMARK_SUMMARY_UNBOUND'}
        Write-Output ('G1_BENCHMARK_OWNER_READONLY='+($v.summary|ConvertTo-Json -Depth 15 -Compress))
        return
    }

    if($manifest.operation -ceq 'owner-avd18-dialogue-audition'){
        $f=Join-Path $outbox ('avd18-audition-'+$nonce+'.json')
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){
            if(Test-Path -LiteralPath $f -PathType Leaf){
                $item=Get-Item -LiteralPath $f -Force
                if($item.Length -gt 0 -and $item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                    $failure=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
                    if($failure.schema -ceq 'TTV-AVD18-AUDITION-V1' -and $failure.nonce -ceq $nonce -and $failure.status -ceq 'FAILED' -and $failure.stage -cin @('PYTHON_START','BASELINE_MODULES','SDK_PROFILE','DIALOGUE_REPORT','SAMPLE_SELECTION','MODEL_PREPARE','SYNTHESIS','OUTPUT_VERIFY')){
                        Write-Output ('AVD18_AUDITION_FAILURE_STAGE='+$failure.stage)
                    }
                }
            }
            throw 'AVD18_AUDITION_FAILED_NO_RETRY'
        }
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD18_AUDITION_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD18-AUDITION-V1' -or $v.nonce -cne $nonce -or $v.status -cne 'PASS' -or $v.strategy -cne 'SAMPLING' -or $v.pool_count -ne 85 -or $v.phrase_eligible -ne 25 -or $v.baseline_reused -ne 12 -or $v.sampling_temperature -notin @(0.65,0.8) -or $v.sampling_default -lt 0 -or $v.sampling_default -gt 2 -or $v.median_delta_ms -lt -30000 -or $v.median_delta_ms -gt 30000 -or $v.samples -ne 33 -or $v.selected -lt 1 -or $v.selected -gt 6 -or $v.wav_count -ne 4*$v.selected+4 -or $v.fit_better -lt 0 -or $v.fit_worse -lt 0 -or $v.fit_equal -lt 0 -or $v.fit_better+$v.fit_worse+$v.fit_equal -ne 2*$v.selected){throw 'AVD18_AUDITION_SUMMARY_DRIFT'}
        Write-Output ('AVD18_AUDITION_STRATEGY='+$v.strategy)
        Write-Output ('AVD18_AUDITION_BASELINE_REUSED='+$v.baseline_reused)
        Write-Output ('AVD18_AUDITION_DEFAULT_TEMP='+$v.sampling_default)
        Write-Output ('AVD18_AUDITION_CANDIDATE_TEMP='+$v.sampling_temperature)
        Write-Output ('AVD18_AUDITION_MEDIAN_DELTA_MS='+$v.median_delta_ms)
        Write-Output ('AVD18_AUDITION_POOL_COUNT='+$v.pool_count)
        Write-Output ('AVD18_AUDITION_PHRASE_ELIGIBLE='+$v.phrase_eligible)
        Write-Output ('AVD18_AUDITION_SAMPLES='+$v.samples)
        Write-Output ('AVD18_AUDITION_SELECTED='+$v.selected)
        Write-Output ('AVD18_AUDITION_WAV_COUNT='+$v.wav_count)
        Write-Output ('AVD18_AUDITION_FIT_BETTER='+$v.fit_better)
        Write-Output ('AVD18_AUDITION_FIT_WORSE='+$v.fit_worse)
        Write-Output ('AVD18_AUDITION_FIT_EQUAL='+$v.fit_equal)
        Write-Output ('AVD18_AUDITION_OUTPUT_FOLDER=TorrentTV-AVD18-Audition-'+$nonce)
        Write-Output 'AVD18_AUDITION_PRIVATE_WAVS_VERIFIED'
        return
    }
    if($manifest.operation -ceq 'owner-avd18-sherlock-dialogue-read'){
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'AVD18_OWNER_OPERATION_FAILED_NO_RETRY'}
        $f=Join-Path $outbox ('avd18-dialogue-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD18_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD18-DIALOGUE-RESULT-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^[A-Z_]{3,64}$'){throw 'AVD18_SUMMARY_DRIFT'}
        Write-Output ('AVD18_DIALOGUE_STATUS='+$v.status)
        if($v.status -cin @('PRIVATE_REPORT_CREATED','EXISTING_REPORT')){
            if($v.paired_cues -isnot [ValueType] -or $v.paired_cues -lt 1 -or $v.examples -isnot [ValueType] -or $v.examples -lt 1 -or $v.examples -gt 36 -or $v.examples -gt $v.paired_cues -or $v.index_complete -isnot [bool]){throw 'AVD18_SUMMARY_COUNTS_INVALID'}
            Write-Output ('AVD18_PAIRED_CUES='+$v.paired_cues)
            Write-Output ('AVD18_EXAMPLES='+$v.examples)
            Write-Output ('AVD18_INDEX_COMPLETE='+$v.index_complete)
        }
        Write-Output 'AVD18_OWNER_READBACK_COMPLETE'
        return
    }
    if ($receipt.operation -ceq 'owner-movie-ingress-helper-repair') {
        $file=Join-Path $outbox ('movie-helper-'+$nonce+'.json')
        if(Test-Path -LiteralPath $file -PathType Leaf){
            $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-MOVIE-HELPER-REPAIR-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^MOVIE_[A-Z0-9_]{3,70}$'){Write-Output ('MOVIE_HELPER_RESULT='+$v.reason)}
        }
    }
    if ($receipt.operation -ceq 'owner-current-film-retest-reset') {
        $f=Join-Path $outbox ('retest-result-'+$nonce+'.json')
        if(Test-Path -LiteralPath $f -PathType Leaf){
            $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
            if($v.schema -ceq 'TTV-RETEST-RESULT-V2' -and $v.nonce -ceq $nonce){
                foreach($key in @('status','phase','prior','registry','reason')){
                    if([string]$v.$key -cmatch '^[A-Z0-9_]{2,100}$'){Write-Output ('HOSTOPS_RETEST_'+$key.ToUpperInvariant()+'='+$v.$key)}
                }
                if([int]$v.jobs -ge -1 -and [int]$v.jobs -le 3){Write-Output ('HOSTOPS_RETEST_JOBS='+$v.jobs)}
            }
        }
    }
    if ($receipt.operation -ceq 'owner-g1-delta-1124') {
        $file = Join-Path $outbox ('g1-delta-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'TTV-G1-DELTA-V1' -and $v.nonce -ceq $nonce -and
                    $v.source -ceq '5e3ce11f76828daa2d5aa72cacc7514e74dc152e' -and
                    $v.status -cin @('SUCCESS','HOLD') -and
                    $v.phase -cin @('PREFLIGHT','STAGE','OFFLINE_CHECK','BACKUP','APPLY','START','DONE') -and
                    $v.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                    Write-Output ('HOSTOPS_G1_DELTA_STATUS=' + $v.status)
                    Write-Output ('HOSTOPS_G1_DELTA_PHASE=' + $v.phase)
                    Write-Output ('HOSTOPS_G1_DELTA_REASON=' + $v.reason)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-cinematic-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-demo-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-DEMO-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 6){
                    $names=@('MA-01-Original.wav','MA-02-Cinematic.wav','MA-03-Expressive.wav','HM-01-Original.wav','HM-02-Cinematic.wav','HM-03-Expressive.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_SIX_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r3b-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r3b-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-R3B-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 4){
                    $names=@('MA-R3B-01-Rhythm.wav','MA-R3B-02-Phrasing.wav','HM-R3B-01-Rhythm.wav','HM-R3B-02-Phrasing.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R3B-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_R3B_FOUR_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r4b-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r4b-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-R4B-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 6){
                    $names=@('MA-R4B-T065.wav','MA-R4B-T080.wav','MA-R4B-T095.wav','HM-R4B-T065.wav','HM-R4B-T080.wav','HM-R4B-T095.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R4B-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_R4B_SIX_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r4c-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r4c-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD17_R4C_RECEIPT_INVALID'}
            $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
            if($v.schema -cne 'TTV-AVD17-R4C-V1' -or $v.nonce -cne $nonce -or $v.status -cne 'PASS' -or $v.profile_unchanged -ne $true -or @($v.rows).Count -ne 6 -or @($v.outputs).Count -ne 2){throw 'AVD17_R4C_RECEIPT_INVALID'}
            foreach($name in @('MA-R4B-T065.wav','MA-R4B-T080.wav','MA-R4B-T095.wav','HM-R4B-T065.wav','HM-R4B-T080.wav','HM-R4B-T095.wav','MA-R4C-Cinematic.wav','HM-R4C-Cinematic.wav')){
                $row=@(@($v.rows)+@($v.outputs)|Where-Object {$_.file -ceq $name})
                if($row.Count -ne 1 -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].f0_hz -lt 60 -or $row[0].f0_hz -gt 450 -or $row[0].f0_span_st -lt 0 -or $row[0].f0_span_st -gt 40 -or $row[0].clipping -ne 0){throw 'AVD17_R4C_ROW_INVALID'}
                if($name -like '*-R4C-*' -and ($row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].source_sha256 -cnotmatch '^[a-f0-9]{64}$')){throw 'AVD17_R4C_HASH_INVALID'}
                Write-Output ('AVD17_ACOUSTIC='+($row[0]|ConvertTo-Json -Depth 5 -Compress))
            }
            Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R4C-'+$nonce)
            Write-Output 'AVD17_R4C_TWO_WAV_RECEIPT_PASS'
        }
    }
    if ($receipt.operation -cin @('owner-g1-neon-training-r2','owner-flow3-attempt-readonly','owner-r05-handoff-delta-resume','owner-r04-tv-pair-resume','owner-breeder-handoff-resume','owner-breeder-handoff-audit','owner-e2-existing-receipt','owner-e2-metadata-sync','report-bridge-clayface','clayface-handoff-audit','owner-agy-movie','owner-odyssey-en-stage-1124','owner-p3-gate-readonly-1124','agy-odyssey-trained-search-1124','agy-trained-search-readout-1124','agy-odyssey-direct-test-c-1124','agy-neon-indexed-search-1124','agy-neon-indexed-readout-1124','agy-spiderman-model-compare-1124','agy-spiderman-browser-readout-1124','agy-hydrogen-tooltrace-1124','opensubtitles-spiderman-http-control-1124','agy-browser-native-preflight-1124','agy-native-browser-interactive-1124','agy-native-browser-readout-1124','owner-g21-r4-reconcile','owner-g21-r4-acceptance','owner-g21-r5-acceptance','owner-g2-sintel-library-once','owner-g2-speed-first-bunny','owner-g2-deploy-readout','owner-g2-deploy-delta','owner-g2-start-applied','owner-g2-production-once','owner-g2-production-readout','owner-g2-production-resume','owner-g2-finalize','owner-g2-finalize-reconcile','owner-g2-finalize-chain','owner-flow3-overlay-readout','owner-flow3-overlay-apply','owner-flow3-overlay-resume','owner-flow3-dual-preflight','owner-flow3-dual-apply','owner-flow3-agy-metadata-once','owner-flow3-agy-denial-readout','owner-flow3-agy-r2-replay','owner-flow3-agy-context','owner-flow3-denial-marker-reconcile','owner-flow3-post-human-verification','owner-flow3-g2-marker-repair','owner-flow3-training-audit','owner-g21-r4-readout','agy-native-browser-srt-qa-1124','agy-browser-headless-control-1124','agy-browser-headless-restore-1124')) {
        $file = Join-Path $outbox ('odyssey-stage-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^[A-Z0-9_]{3,90}$') {
                    Write-Output ('HOSTOPS_ODYSSEY_STAGE=' + $v.reason)
                    if($receipt.operation -ceq 'owner-flow3-attempt-readonly' -and $v.reason -ceq 'W_AF8_COMPLETE'){
                        foreach($lane in @('metrics','binding')){
                            if(!$v.PSObject.Properties[$lane] -or [string]$v.$lane -cnotmatch '^[0-9X]{1,10}(_[0-9X]{1,10}){23}$'){throw 'AF8_METRIC_INVALID'}
                            Write-Output ('AF8_'+$lane.ToUpperInvariant()+'='+[string]$v.$lane)
                        }
                    }
                }
            }
        }
    }

    if ($receipt.operation -ceq 'owner-flow3-dual-apply') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($receipt.result -cne 'SUCCESS' -or $v.nonce -cne $nonce -or $v.reason -cne 'FLOW3_DUAL_OWNER_APPLY_PASS_U5_HASH10_FRESH_OWNER'){Write-Output 'FLOW3_DUAL_TV_INSTALL_NOT_RUN_OWNER_HOLD';return}
        # Existing manual playback remains compatible during the short rollout.
        # If a new Human play arrives, do not interrupt it.
        $currentDevice=Flow3DualTvRead $oldsha
        if($currentDevice -cne $dualDevice){throw 'DUAL_TV_DEVICE_DRIFT'}
        if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newsha){throw 'DUAL_APK_DRIFT'}
        $intent=Join-Path $rollback 'install-intent.json'
        $bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-FLOW3-DUAL-INSTALL-INTENT-V1';owner_nonce=$nonce;preflight_nonce=$preNonce;old_sha256=$oldsha;new_sha256=$newsha;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress))
        $fs=[IO.File]::Open($intent,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
        # One in-place package replacement. No uninstall, clear data, launch or wake.
        $result=@(& $adb -s $dualDevice install -r $apk 2>&1)
        $exitCode=$LASTEXITCODE
        if($exitCode -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){Write-Output 'FLOW3_DUAL_INSTALL_UNCERTAIN_NO_REPLAY';return}
        $verifyDevice=Flow3DualTvRead $newsha
        if($verifyDevice -cne $dualDevice){throw 'DUAL_TV_READBACK_DEVICE'}
        [IO.File]::WriteAllText((Join-Path $rollback 'installed.json'),(@{schema='TTV-FLOW3-DUAL-INSTALLED-V1';owner_nonce=$nonce;preflight_nonce=$preNonce;new_sha256=$newsha;data_clear=$false;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        Write-Output 'FLOW3_DUAL_TV_INSTALL_PASS_HASH_DATA_PRESERVED'
        Write-Output 'FLOW3_DUAL_SYNC_PASS'
        return
    }

    if ($receipt.operation -ceq 'owner-flow3-dual-preflight') {
        # Runner can see the private APK cache and existing paired ADB; Owner
        # can see its installed source. Neither side mutates the active app.
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($receipt.result -cne 'SUCCESS' -or $v.nonce -cne $nonce -or $v.reason -cne 'FLOW3_DUAL_PREFLIGHT_READY_HASH10_U5_R1_HB1'){
            Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_NOT_RUN_OWNER_HOLD'
            return
        }
        $candidate='d93ca6bfaa25279402ee13a2bc8960d61992c6a4'
        $sha='9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa'
        $cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
        $stage=Join-Path $cache ('flow3-dual-staged\'+$candidate)
        $apk=Join-Path $stage 'app-armeabi-v7a-debug.apk'
        $meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt')
        foreach($line in @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=52ab2df11bc54749ad7ad3d8771e2f0ce1f9550f','variant=app-armeabi-v7a-debug.apk',('sha256='+$sha),'device_installed=no')){
            if($meta -cnotcontains $line){throw 'FLOW3_DUAL_STAGE_RECEIPT_DRIFT'}
        }
        if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'FLOW3_DUAL_APK_DRIFT'}
        Write-Output 'FLOW3_DUAL_STAGED_APK_SHA256_PASS'
        $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
        $devices=@(& $adb devices 2>$null)
        $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
        if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){Write-Output 'FLOW3_DUAL_TV_HOLD_ADB_UNAVAILABLE';return}
        $serial=($auth[0] -split '\s+')[0]
        if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'FLOW3_DUAL_TV_MODEL'}
        $abi=((& $adb -s $serial shell getprop ro.product.cpu.abilist 2>$null)|Out-String).Trim()
        if($LASTEXITCODE -ne 0 -or ($abi -split ',') -cnotcontains 'armeabi-v7a'){throw 'FLOW3_DUAL_TV_ABI'}
        $pkg='com.spacesarmat.omp.test'
        $act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
        if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_TV_ACTIVITY'}
        $playing=@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count -gt 0
        $paths=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
        if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){Write-Output 'FLOW3_DUAL_TV_HOLD_OLD_APK_LAYOUT';return}
        $remote=$Matches[1]
        # Retain actual old base APK privately for rollback, no device writes.
        $rollback=Join-Path $cache ('flow3-dual-rollback\'+$nonce)
        New-Item -ItemType Directory -Path $rollback -ErrorAction Stop|Out-Null
        $old=Join-Path $rollback 'previous-base.apk'
        & $adb -s $serial pull $remote $old 2>$null|Out-Null
        if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $old -PathType Leaf)){throw 'FLOW3_DUAL_TV_OLD_APK_READ'}
        $oldsha=(Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant()
        $tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($tool.Count -ne 1){throw 'FLOW3_DUAL_SDK_TOOLS'}
        $signer=Join-Path $tool[0].FullName 'apksigner.bat'
        $aapt=Join-Path $tool[0].FullName 'aapt2.exe'
        $jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($jdk.Count -ne 1){throw 'FLOW3_DUAL_JAVA'}
        $env:JAVA_HOME=$jdk[0].FullName
        function Cert([string]$file){
            $lines=@(& $signer verify --print-certs $file 2>$null)
            if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_SIGNATURE'}
            $digests=@($lines|ForEach-Object{if($_ -match '^Signer #\d+ certificate SHA-256 digest: ([0-9a-fA-F]{64})$'){$Matches[1].ToLowerInvariant()}})
            if($digests.Count -ne 1){throw 'FLOW3_DUAL_APK_SIGNER_COUNT'}
            return $digests[0]
        }
        function Version([string]$file){
            $lines=@(& $aapt dump badging $file 2>$null)
            if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_BADGING'}
            $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
            if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'FLOW3_DUAL_APK_PACKAGE'}
            return [long]$Matches[1]
        }
        $oldcert=Cert $old;$newcert=Cert $apk
        $oldver=Version $old;$newver=Version $apk
        $proof=@{schema='TTV-FLOW3-DUAL-TV-PREFLIGHT-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;old_sha256=$oldsha;old_version=$oldver;new_version=$newver;signer_match=($oldcert -ceq $newcert);player_foreground=$playing;observed_utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
        [IO.File]::WriteAllText((Join-Path $rollback 'preflight.json'),($proof|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        if($oldcert -cne $newcert){Write-Output 'FLOW3_DUAL_TV_HOLD_SIGNER_MISMATCH';return}
        if($newver -lt $oldver){Write-Output 'FLOW3_DUAL_TV_HOLD_VERSION_DOWNGRADE';return}
        if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
        Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_PASS_ARM32_SIGNER_VERSION_ROLLBACK'
        Write-Output ('FLOW3_DUAL_OLD_APK_SHA256='+$oldsha)
        return
    }

    if ($receipt.operation -ceq 'owner-g2-production-once') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if($receipt.result -cne 'SUCCESS' -or -not (Test-Path -LiteralPath $f -PathType Leaf)){throw 'G2_PROD_OWNER_RECEIPT_MISSING'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_PROD_LIBRARY_READY_AGY[0-9]+_TOTAL[0-9]+$'){
            Write-Output 'G2_PROD_NO_LAUNCH_RECONCILE_OWNER_RECEIPT'
            return
        }
        $dir=Join-Path $env:RUNNER_TEMP ('g2-production-'+$nonce)
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
        $files=[ordered]@{'owner_movie_flow.ps1'='cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09';'owner_movie_play.ps1'='3863ed82c0d81aa9c08feeca6318eac3b36c577e'}
        foreach($n in $files.Keys){
            $dest=Join-Path $dir $n
            Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/47c265fc908171ab18bb0707b2e26b014fb39d40/poc/p2-source/'+$n) -OutFile $dest -TimeoutSec 25
            $hash=(& git hash-object --no-filters -- $dest|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $hash -cne $files[$n]){throw 'G2_PROD_PLAY_SOURCE_DRIFT'}
        }
        $lr=Get-Content -LiteralPath (Join-Path $outbox ('g2-'+$nonce+'.library.json')) -Raw|ConvertFrom-Json
        if($lr.request_id -cne $nonce -or $lr.status -cne 'LIBRARY_READY' -or $lr.play -ne $true){throw 'G2_PROD_RECEIPT_BINDING'}
        if($lr.torrent_hash -ceq 'c9e15763f722f23e98a29decdfae341b98d53056'){Write-Output 'G2_PROD_FIXTURE=COSMOS_LAUNDROMAT'}
        elseif($lr.torrent_hash -ceq 'dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c'){Write-Output 'G2_PROD_FIXTURE=BIG_BUCK_BUNNY'}
        else{throw 'G2_PROD_FIXTURE_UNVERIFIED'}
        Write-Output 'G2_PROD_PLAY_SOURCE_PINNED'
        & pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $dir 'owner_movie_flow.ps1') -RequestId $nonce
        if($LASTEXITCODE -ne 0){throw 'G2_PROD_PLAY_HOLD_NO_REPLAY'}
        return
    }


    if ($receipt.operation -ceq 'owner-g2-production-resume') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if($receipt.result -cne 'SUCCESS' -or -not (Test-Path -LiteralPath $f -PathType Leaf)){throw 'G2_RESUME_RECEIPT_MISSING'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_RESUME_COSMOS_LIBRARY_READY_MS[0-9]+$'){Write-Output 'G2_RESUME_NO_LAUNCH';return}
        $pointer=Join-Path $outbox ('g2-resume-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $pointer
        if($item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G2_RESUME_POINTER'}
        $p=Get-Content -LiteralPath $pointer -Raw|ConvertFrom-Json
        if($p.schema -cne 'TTV-G2-RESUME-V1' -or $p.nonce -cne $nonce -or $p.request_id -cnotmatch '^[a-f0-9]{32}$' -or $p.fixture -cne 'COSMOS'){throw 'G2_RESUME_POINTER'}
        $lr=Get-Content -LiteralPath (Join-Path $outbox ('g2-'+$p.request_id+'.library.json')) -Raw|ConvertFrom-Json
        if($lr.request_id -cne $p.request_id -or $lr.status -cne 'LIBRARY_READY' -or $lr.play -ne $true -or $lr.torrent_hash -cne 'c9e15763f722f23e98a29decdfae341b98d53056'){throw 'G2_RESUME_LIBRARY_BINDING'}
        $dir=Join-Path $env:RUNNER_TEMP ('g2-resume-'+$nonce)
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
        $files=[ordered]@{'owner_movie_flow.ps1'='cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09';'owner_movie_play.ps1'='3863ed82c0d81aa9c08feeca6318eac3b36c577e'}
        foreach($n in $files.Keys){
            $dest=Join-Path $dir $n
            Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/47c265fc908171ab18bb0707b2e26b014fb39d40/poc/p2-source/'+$n) -OutFile $dest -TimeoutSec 25
            $hash=(& git hash-object --no-filters -- $dest|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $hash -cne $files[$n]){throw 'G2_RESUME_PLAY_SOURCE_DRIFT'}
        }
        Write-Output 'G2_RESUME_ORIGINAL_REQUEST_PLAY_PINNED'
        & pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $dir 'owner_movie_flow.ps1') -RequestId $p.request_id
        if($LASTEXITCODE -ne 0){throw 'G2_RESUME_PLAY_HOLD_NO_REPLAY'}
        return
    }

    if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/g21-resume-help-readout.ps1' -and $receipt.result -ceq 'SUCCESS') {
        $file = Join-Path $outbox ('g21-agy-help-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -gt 0 -and $item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'G21_AGY_HELP_V1' -and $v.nonce -ceq $nonce -and @($v.lines).Count -le 24) {
                    foreach ($line in @($v.lines)) {
                        if ($line -isnot [string] -or $line.Length -gt 240 -or $line -match '[\x00-\x1F\x7F]') { throw 'G21_HELP_LINE_INVALID' }
                    }
                    foreach ($line in @($v.lines)) { Write-Output ('G21_AGY_HELP=' + $line) }
                }
            }
        }
    }
    if ($manifest.script_path -cin @('hostops/laptop-ops/operations/g21-training-full-report.ps1','hostops/laptop-ops/operations/g21-student-v2-readout.ps1') -and $receipt.result -ceq 'SUCCESS') {
        $file = Join-Path $outbox ('g21-full-report-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -gt 0 -and $item.Length -le 32768 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'G21_TRAINING_FULL_REPORT_V1' -and $v.nonce -ceq $nonce -and @($v.lines).Count -le 100) {
                    foreach ($line in @($v.lines)) {
                        if ($line -isnot [string] -or $line -cnotmatch '^G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}$') { throw 'G21_FULL_REPORT_LINE_INVALID' }
                    }
                    foreach ($line in @($v.lines)) { Write-Output $line }
                }
            }
        }
    }
    if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('brain-handoff-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 262144 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BRAIN_HANDOFF_BOUND'}
        $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        $nums=@('events','invalid','timed','elapsed','download','first_mcp_ms','last_mcp_ms','mcp_outcomes','final_chars','actions','recipe_steps','artifacts','cues','title_language','exact','sync','denied')
        $fields=@('schema','nonce','source','original_source','mode','state','model_status','model_release','recipe_codes','error_kind','result_code','trace')+$nums
        if((@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($fields|Sort-Object)-join ',') -or $v.schema -cne 'TTV-BRAIN-HANDOFF-V1' -or $v.nonce -cne $nonce -or $v.source -cne $commit -or $v.original_source -cnotmatch '^[a-f0-9]{40}$'){throw 'BRAIN_HANDOFF_SCHEMA'}
        if($v.mode -cnotmatch '^(LIVE|REPLAY)$' -or $v.state -cnotmatch '^(MODEL_REPORT_PRESENT|MODEL_REPORT_MISSING)$' -or $v.error_kind -cnotmatch '^(NONE|KEYERROR|VALUEERROR|TYPEERROR|NAMEERROR|ATTRIBUTEERROR|OSERROR|PERMISSIONERROR|FILENOTFOUNDERROR|RUNTIMEERROR|TIMEOUTERROR|UNICODEERROR|JSONDECODEERROR|OTHER_ERROR)$' -or $v.result_code -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'BRAIN_HANDOFF_ENUM'}
        if($v.model_status -cnotmatch '^(CANDIDATE_DOWNLOADED|NO_PLAUSIBLE_CANDIDATE|ACCESS_BLOCKED|AUTH_REQUIRED|DOWNLOAD_FAILED|TOOL_UNAVAILABLE|UNKNOWN|NOT_REPORTED)$' -or $v.model_release -cnotmatch '^(EXACT_METADATA|EVIDENCED_COMPATIBLE|UNKNOWN|CONFLICT|NOT_REPORTED)$'){throw 'BRAIN_HANDOFF_MODEL_ENUM'}
        if($v.recipe_codes -isnot [array] -or @($v.recipe_codes).Count -gt 64){throw 'BRAIN_HANDOFF_RECIPE_COUNT'}
        foreach($x in $v.recipe_codes){if($x -isnot [string] -or $x -cnotmatch '^(LIST_TASK_TAB|NAVIGATE_PROVIDER|QUERY_TITLE_YEAR|FILTER_ENGLISH|MATCH_RELEASE|CHECK_DETAIL|BIND_CANDIDATE|DOWNLOAD_ONCE|COMPACT_DOM|AVOID_REPEAT_SNAPSHOT|STOP_ON_DENIAL|MARK_UNKNOWN_METADATA|CHECK_TIMELINE|HOST_VERIFY_FILE|FINAL_REPORT)$'){throw 'BRAIN_HANDOFF_RECIPE_CODE'}}
        if($v.mode -ceq 'REPLAY' -and ($manifest.arguments -notcontains '-ReplayBT04' -or $v.original_source -cne '4cd3124ac8c7102028ff0b1f079a5b3b522b15c9')){throw 'BRAIN_HANDOFF_REPLAY_DRIFT'}
        if($v.mode -ceq 'LIVE' -and ($manifest.arguments -contains '-ReplayBT04' -or $v.original_source -cne $commit)){throw 'BRAIN_HANDOFF_LIVE_DRIFT'}
        foreach($key in $nums){if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 2147483647){throw 'BRAIN_HANDOFF_NUM'}}
        if($v.trace -isnot [array] -or @($v.trace).Count -gt 2048 -or @($v.trace).Count -gt $v.events){throw 'BRAIN_HANDOFF_COUNT'}
        foreach($line in $v.trace){if($line -isnot [string] -or $line -cnotmatch '^[0-9]{1,8}:(-1|[0-9]{1,9}):(LIST_PAGES|SELECT_PAGE|NAVIGATE_PAGE|TAKE_SNAPSHOT|CLICK|FILL|PRESS_KEY|WAIT_FOR|EVALUATE_SCRIPT|READ_FILE|WRITE_FILE|RUN_SHELL_COMMAND|EXECUTE_COMMAND|LIST_NETWORK_REQUESTS|CALL_MCP_TOOL):(ERROR|OUTPUT|CALL)$'){throw 'BRAIN_HANDOFF_ROW'}}
        Write-Output ('HOSTOPS_BRAIN_HANDOFF_JSON='+($v|ConvertTo-Json -Depth 5 -Compress))
        Write-Output 'HOSTOPS_BRAIN_REPORT_FILE_VERIFIED'
    }
    if ($receipt.result -cne 'SUCCESS') {
        Write-Output 'HOSTOPS_OWNER_OPS=FAILED_NO_RETRY_PRIVATE_LOG'
        if ($receipt.operation -ceq 'owner-srt-parser-install') {
            $diagFile=Join-Path $outbox ('srt-parser-hold-'+$nonce+'.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-SRT-INSTALL-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                        Write-Output ('HOSTOPS_SRT_INSTALL_HOLD='+$diag.reason)
                    }
                }
            }
        }
        if ($receipt.diagnostic -cmatch '^OWNER_FULL_DIAG_FAILURE_PHASE=(REPLACE_FILES|OFFLINE_IMPORT|FRESH_OWNER_START|FULL_LOG_VERIFY)$') {
            Write-Output $receipt.diagnostic
        }
        if ($receipt.operation -ceq 'owner-g1-186-install') {
            $diagFile=Join-Path $outbox ('g1-186-hold-' + $nonce + '.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-G1-INSTALL-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                        Write-Output ('HOSTOPS_G1_INSTALL_HOLD=' + $diag.reason)
                    }
                }
            }
        }
        if ($receipt.operation -ceq 'owner-current-film-retest-reset') {
            $diagFile=Join-Path $outbox ('retest-hold-'+$nonce+'.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-RETEST-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,100}$') {
                        Write-Output ('HOSTOPS_RETEST_HOLD='+$diag.reason)
                    }
                }
            }
        }
        throw 'HOSTOPS_OWNER_OPS_OWNER_TASK_FAILED'
    }
    if ($receipt.operation -ceq 'owner-subtitle-reset-reconcile' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('reset-reconcile-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-RESET-RECONCILE-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $v.phase -cnotmatch '^[A-Z_]{3,80}$' -or $v.task -cnotin @('Running','Ready','Disabled','Unknown')){throw 'RESET_RECONCILE_UNBOUND'}
        foreach($key in @('reason','phase','task','cache','p2','inbox')){Write-Output ('RESET_RECONCILE_'+$key.ToUpperInvariant()+'='+$v.$key)}
    }
    if ($receipt.operation -ceq 'report-bridge-api-bt18') {
        $file=Join-Path $outbox ('report-bridge-api-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'RB_API_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-RB02-API-OWNER-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.original_source -cne 'ad010d992cd69cec1dc28185d538392efe8e04fe' -or $v.original_nonce -cne '25e73e80cfce49728e4f6c1402e6cefb' -or $v.state -cnotin @('HOLD','API_UPLOAD_VERIFIED') -or $v.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $v.tests -cnotin @('NOT_RUN','PASS','FAIL') -or $v.desktop_before -lt 0 -or $v.desktop_after -lt 0){throw 'RB_API_RECEIPT_BINDING'}
        if($v.state -ceq 'API_UPLOAD_VERIFIED'){
            if($v.tests -cne 'PASS' -or $v.reason -cne 'NONE' -or $v.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.file_count -lt 6 -or $v.file_count -gt 100 -or $v.bytes -le 0 -or $v.bytes -gt 5242880){throw 'RB_API_RECEIPT_RESULT'}
            if($v.probe_sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.desktop_before -ne 0 -or $v.desktop_after -ne 0){throw 'RB_API_DESKTOP_OFF_PROOF_INVALID'}
            Write-Output ('RB_API_PROBE_NONCE='+$nonce)
            Write-Output ('RB_API_PROBE_SHA256='+$v.probe_sha256)
            Write-Output ('RB_API_ZIP_SHA256='+$v.sha256)
            Write-Output ('RB_API_FILE_COUNT='+[int]$v.file_count)
            Write-Output ('RB_API_ZIP_BYTES='+[long]$v.bytes)
        } elseif($v.reason -ceq 'NONE'){throw 'RB_API_RECEIPT_HOLD_REASON'}
        Write-Output ('RB_API_TESTS='+$v.tests)
        Write-Output ('RB_API_DESKTOP_BEFORE='+[int]$v.desktop_before)
        Write-Output ('RB_API_DESKTOP_AFTER='+[int]$v.desktop_after)
        Write-Output ('RB_API_STATE='+$v.state)
        Write-Output ('RB_API_REASON='+$v.reason)
    }
    if ($receipt.operation -ceq 'report-bridge-bt18') {
        $file=Join-Path $outbox ('report-bridge-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'RB_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-REPORT-BRIDGE-OWNER-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.original_source -cne 'ad010d992cd69cec1dc28185d538392efe8e04fe' -or $v.original_nonce -cne '25e73e80cfce49728e4f6c1402e6cefb' -or $v.state -cnotin @('HOLD','LOCAL_EXPORT_PASS') -or $v.reason -cnotin @('INBOX_NOT_VISIBLE','INBOX_AMBIGUOUS','EXPORT_FAILED','NONE')){throw 'RB_RECEIPT_BINDING'}
        if($v.state -ceq 'LOCAL_EXPORT_PASS'){
            if($v.reason -cne 'NONE' -or $v.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.file_count -lt 6 -or $v.file_count -gt 100 -or $v.bytes -le 0 -or $v.bytes -gt 201326592){throw 'RB_RECEIPT_RESULT'}
            Write-Output ('RB_OWNER_ZIP_SHA256='+$v.sha256)
            Write-Output ('RB_OWNER_FILE_COUNT='+[int]$v.file_count)
            Write-Output ('RB_OWNER_ZIP_BYTES='+[long]$v.bytes)
        } elseif($v.reason -ceq 'NONE'){throw 'RB_RECEIPT_HOLD_REASON'}
        Write-Output ('RB_OWNER_STATE='+$v.state)
        Write-Output ('RB_OWNER_REASON='+$v.reason)
    }
    if ($receipt.operation -ceq 'owner-source-inventory-readonly') {
        $file=Join-Path $outbox ('source-inventory-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SOURCE_INVENTORY_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-OWNER-SOURCE-INVENTORY-V1' -or $v.nonce -cne $nonce){throw 'SOURCE_INVENTORY_RECEIPT_BINDING'}
        $expected=@('poc/p2-aisub/assumed_source_handoff.py','poc/p2-aisub/automatic_lean120_worker.py','poc/p2-aisub/cached_en_direct_handoff.py','poc/p2-aisub/cue_pipeline.py','poc/p2-aisub/lan_revision_feed.py','poc/p2-aisub/lean120_api.py','poc/p2-aisub/p4_tls.py','poc/p2-aisub/paired_activation.py','poc/p2-aisub/progressive_handoff.py','poc/p2-aisub/revision_delivery.py','poc/p2-aisub/translator_gateway.py','poc/p2-aisub/verified_source_manifest.py','poc/p2-aisub/verified_vietsub_ready.py','poc/p2-sub-discovery/agy_opensubtitles_acquisition.py','poc/p2-sub-discovery/agy_owner_warm_session.py','poc/p2-sub-discovery/agy_v13_browser_evidence.py','poc/p2-sub-discovery/agy_v13_native_producer.py','poc/p2-sub-discovery/automatic_vietsub_flow.py','poc/p2-sub-discovery/brain_english_inbox.py','poc/p2-sub-discovery/dual_subtitle_catalog.py','poc/p2-sub-discovery/local_en_direct.py','poc/p2-sub-discovery/matcher.py','poc/p2-sub-discovery/opensubtitles.py','poc/p2-sub-discovery/owner_full_flow_snapshot_v4.py','poc/p2-sub-discovery/owner_g2_discovery.py','poc/p2-sub-discovery/owner_g2_inbox.py','poc/p2-sub-discovery/owner_g2_support.py','poc/p2-sub-discovery/owner_g2_submit.py','poc/p2-sub-discovery/owner_movie_handoff.py','poc/p2-sub-discovery/owner_p3_p4_diagnostics.py','poc/p2-sub-discovery/owner_p3_p4_entrypoint.py','poc/p2-sub-discovery/owner_p3_p4_policy_r0.py','poc/p2-sub-discovery/owner_p3_p4_private_policy.py','poc/p2-sub-discovery/owner_p3_p4_runtime.py','poc/p2-sub-discovery/owner_r2_progressive_registry.py','poc/p2-sub-discovery/owner_r2_progressive_worker.py','poc/p2-sub-discovery/owner_r2_verified_processor.py','poc/p2-sub-discovery/owner_selected_file_resolver.py','poc/p2-sub-discovery/owner_session_bridge.py','poc/p2-sub-discovery/owner_torrserver_readonly.py','poc/p2-sub-discovery/owner_torrserver_embedded_en.py','poc/p2-sub-discovery/owner_torrserver_ffp_tracks.py','poc/p2-sub-discovery/owner_torrserver_subs.py','poc/p2-sub-discovery/owner_vietsub_pipeline.py','poc/p2-sub-discovery/p3_ingress_telemetry.py','poc/p2-sub-discovery/p3_owner_current_redmi.py','poc/p2-sub-discovery/p3_owner_replay_journal.py','poc/p2-sub-discovery/p3_owner_state_wiring.py','poc/p2-sub-discovery/p3_owner_state_wiring_r0.py','poc/p2-sub-discovery/p3_owner_state_wiring_r2.py','poc/p2-sub-discovery/p3_p4_media_key.py','poc/p2-sub-discovery/p3_p4_ready_registry.py','poc/p2-sub-discovery/p3_p4_shared_https_route.py','poc/p2-sub-discovery/p3_p4_shared_https_route_r0.py','poc/p2-sub-discovery/p3_redmi_current_state.py','poc/p2-sub-discovery/p3_signed_playback_signal.py','poc/p2-sub-discovery/p3_signed_signal_to_owner.py','poc/p2-sub-discovery/timed_translation.py','poc/p2-sub-discovery/translation_api_contract.py','poc/p2-sub-discovery/trusted_playback_to_owner.py','poc/p2-sub-discovery/verified_v3_processor.py','poc/p2-sub-discovery/vi_en_fallback.py','poc/p2-source/owner_movie_handoff.py','poc/p3-vietsub-trigger/activation_gate.py','poc/p2-aisub/translator_profile.json','poc/p2-sub-discovery/owner_embedded_smart_seek.py','poc/p2-aisub/voiceover_audio_lane.py','poc/p2-aisub/voiceover_audio_store.py','poc/p2-aisub/voiceover_fanout.py','poc/p2-aisub/voiceover_revision.py','poc/p2-aisub/voiceover_signed_offer.py','poc/p2-aisub/voiceover_vieneu.py')
        $keys=@($v.modules.PSObject.Properties.Name)
        if((($keys|Sort-Object) -join ',') -cne (($expected|Sort-Object) -join ',')){throw 'SOURCE_INVENTORY_SCOPE'}
        foreach($key in $expected){
            $digest=$v.modules.$key
            if($digest -cnotmatch '\A(?:MISSING|[a-f0-9]{40})\z'){throw 'SOURCE_INVENTORY_HASH_INVALID'}
            Write-Output ('OWNER_SOURCE_BLOB='+$key+'='+$digest)
        }
        $labels=@('g2-delta-before','g2-delta-after','g2-finalize-before','g2-finalize-after','flow3-overlay-before','flow3-overlay-after','flow3-dual-before','flow3-dual-after')
        if(((@($v.bridge_history.PSObject.Properties.Name)|Sort-Object) -join ',') -cne (($labels|Sort-Object) -join ',')){throw 'SOURCE_HISTORY_SCOPE'}
        foreach($key in $labels){
            $values=@($v.bridge_history.$key)
            if($values.Count -gt 8){throw 'SOURCE_HISTORY_COUNT'}
            foreach($digest in $values){
                if($digest -cnotmatch '\A[a-f0-9]{40}\z'){throw 'SOURCE_HISTORY_HASH'}
                Write-Output ('OWNER_BRIDGE_HISTORY='+$key+'='+$digest)
            }
        }
        foreach($field in @('inflight_count','active_lock_count')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt -1 -or [long]$v.$field -gt 1000000){throw 'SOURCE_INVENTORY_STATE_COUNT_INVALID'}
            Write-Output ('OWNER_SOURCE_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
        Write-Output 'OWNER_SOURCE_INVENTORY_READONLY_VERIFIED'
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly') {
        $file=Join-Path $outbox ('breeder-checkpoint-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BREEDER_CHECKPOINT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-BREEDER-CHECKPOINT-READ-V1' -or $v.nonce -cne $nonce){throw 'BREEDER_CHECKPOINT_RECEIPT_INVALID'}
        foreach($field in @('status','final','first_origin','p4_cursor_source')){
            if($v.$field -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BREEDER_CHECKPOINT_CODE_INVALID'}
            Write-Output ('BREEDER_CHECKPOINT_'+$field.ToUpperInvariant()+'='+$v.$field)
        }
        foreach($field in @('en_cues','revision','windows','translated_cues','post_resume_revision_200','post_resume_revision_204','original_claims','original_done','original_blocked','new_session_events')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1000000){throw 'BREEDER_CHECKPOINT_COUNT_INVALID'}
            Write-Output ('BREEDER_CHECKPOINT_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly' -and $v.status -cin @('QA_STRUCTURE_VERIFIED','QA_EXPORT_READY')) {
        foreach($field in @('question','negation','numeric','compression','expansion','cpl42','cps17','cps30','lines2','unchanged','risk_cues')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1240){throw 'BREEDER_QA_COUNT_INVALID'}
            Write-Output ('BREEDER_QA_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly' -and $v.status -clike 'BENCH_*' -and $v.PSObject.Properties['medium_ms']) {
        foreach($tag in @('baseline','medium','neon')){
            foreach($key in @('ms','cues','cps17','cps30','cpl42','literal','lines2','route')){
                $field=$tag+'_'+$key
                if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1000000){throw 'BENCH_COUNT_INVALID'}
                Write-Output ('BREEDER_BENCH_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-en-resume') {
        $file=Join-Path $outbox ('breeder-en-resume-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BREEDER_RESUME_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if($v.schema -cne 'TTV-BREEDER-EN-RESUME-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.requeued -isnot [bool] -or $v.owner_ready -isnot [bool]){throw 'BREEDER_RESUME_RECEIPT_INVALID'}
        Write-Output ('BREEDER_EN_RESUME='+$v.status)
        Write-Output ('BREEDER_EN_EVENT_REQUEUED='+$v.requeued)
        Write-Output ('BREEDER_EN_OWNER_READY='+$v.owner_ready)
    }
    if ($receipt.operation -ceq 'owner-u5-p4-source-audit') {
        $f=Join-Path $outbox ('u5-p4-source-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'U5_AUDIT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-U5-P4-SOURCE-AUDIT-V1' -or $v.nonce -cne $nonce -or $v.event -cnotin @('UNVERIFIED','UNIQUE','MISSING','AMBIGUOUS') -or $v.p2 -cnotin @('UNVERIFIED','DONE','PENDING','BLOCKED','REVIEW') -or $v.en -cnotin @('UNVERIFIED','CACHE','ACQUIRED_OR_STAGED','LOCAL','SIDECAR') -or $v.log -cnotin @('UNVERIFIED','BOUND_NONOVERLAP','BOUND_CONCURRENT','MISSING_OR_AMBIGUOUS')){throw 'U5_AUDIT_RECEIPT_SCOPE'}
        foreach($field in @('activation','feed','registry','bridge')){
            if($v.$field -cnotmatch '^(MISSING|[a-f0-9]{40})$'){throw 'U5_AUDIT_SOURCE_HASH_INVALID'}
        }
        foreach($field in @('activation','feed','registry','bridge','event','p2','en','log')){Write-Output ('U5_OWNER_AUDIT_'+$field.ToUpperInvariant()+'='+$v.$field)}
        if($v.PSObject.Properties['p4_scope']){
            if($v.p4_scope -cnotin @('UNVERIFIED','EVENT_PLUS_UNBOUND_TAIL') -or $v.reason -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_P4_READBACK_INVALID'}
            Write-Output ('U5_P4_SCOPE='+$v.p4_scope)
            foreach($field in @('activate_200','revision_200','revision_204','source_hold','activate_rejected')){
                if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 10000000){throw 'U5_P4_COUNT_INVALID'}
                Write-Output ('U5_P4_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
            }
            Write-Output ('U5_P4_REASON='+$v.reason)
        }
        if($v.PSObject.Properties['cold_frames']){
            foreach($frame in @($v.cold_frames)){
                if($frame -cnotmatch '^[A-Za-z0-9_]{1,64}\.py:[0-9]{1,6}:[A-Za-z0-9_]{1,64}$'){throw 'U5_COLD_FRAME_INVALID'}
                Write-Output ('U5_COLD_FRAME='+$frame)
            }
            foreach($field in @('cold_type','cold_code')){
                if($v.$field -cnotmatch '^[A-Za-z0-9_]{1,100}$'){throw 'U5_COLD_CODE_INVALID'}
                Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
            }
            Write-Output ('U5_NATIVE_COUNT='+[int]$v.native_count)
            if($v.native_count -eq 1){
                foreach($field in @('native_artifact','native_evidence','native_verified','native_index')){
                    if($v.$field -notin @(0,1)){throw 'U5_NATIVE_FLAG_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
                foreach($field in @('native_status','native_reason')){
                    if($v.$field -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_NATIVE_CODE_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
                }
            }
        }
        if($v.PSObject.Properties['release_probe']){
            if($v.release_probe -cnotin @('COMPLETE','UNVERIFIED')){throw 'U5_RELEASE_PROBE_INVALID'}
            Write-Output ('U5_RELEASE_PROBE='+$v.release_probe)
            if($v.release_probe -ceq 'COMPLETE'){
                foreach($field in @('release_gate','release_title_equal','release_target_breeder','release_selected_breeder','release_detail_breeder_2026','release_detail_title_match','release_row_title_match','release_row_year_conflict','release_artifact_digest_ok','release_timeline_ok')){
                    if($v.$field -notin @(0,1)){throw 'U5_RELEASE_FLAG_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
                foreach($field in @('release_target_year','release_selected_year')){
                    if($v.$field -isnot [ValueType] -or [int]$v.$field -lt 0 -or [int]$v.$field -gt 2100){throw 'U5_RELEASE_YEAR_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
            }
        }
        if($v.PSObject.Properties['year_fix_reason']){
            if($v.year_fix_reason -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.year_fix_shape -cnotmatch '^[A-Za-z0-9 :()\[\],.\-_|]{1,100}$'){throw 'U5_YEAR_FIX_DETAIL_INVALID'}
            Write-Output ('U5_YEAR_FIX_REASON='+$v.year_fix_reason)
            Write-Output ('U5_YEAR_FIX_SHAPE='+$v.year_fix_shape)
        }
        if($v.PSObject.Properties['year_fix_baseline']){
            if($v.year_fix_module -cnotmatch '^(MISSING|[a-f0-9]{40})$'){throw 'U5_YEAR_FIX_MODULE_INVALID'}
            Write-Output ('U5_YEAR_FIX_MODULE='+$v.year_fix_module)
            foreach($field in @('year_fix_baseline','year_fix_candidate','year_fix_regression')){
                if($v.$field -cnotin @('UNVERIFIED','UNEXPECTED_PASS','EXPECTED_REJECTION','PASS','REJECTED','FAIL')){throw 'U5_YEAR_FIX_INVALID'}
                Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
            }
        }
        if($v.PSObject.Properties['cold_counts']){
            if($v.cold_reason -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_COLD_REASON_INVALID'}
            Write-Output ('U5_COLD_REASON='+$v.cold_reason)
            Write-Output ('U5_COLD_LIVE='+[int][bool]$v.PSObject.Properties['cold_live'])
            foreach($field in @('p2_start','p2_complete','blocked','transient','en_cache','final_reuse')){
                if(!$v.cold_counts.PSObject.Properties[$field] -or $v.cold_counts.$field -isnot [ValueType] -or [long]$v.cold_counts.$field -lt 0 -or [long]$v.cold_counts.$field -gt 10000000){throw 'U5_COLD_COUNT_INVALID'}
                Write-Output ('U5_COLD_'+$field.ToUpperInvariant()+'='+[long]$v.cold_counts.$field)
            }
        }
        if($v.PSObject.Properties['event_markers'] -and $v.PSObject.Properties['tail_markers']){
            foreach($scopeName in @('event','tail')){
                $counts=$v.($scopeName+'_markers')
                foreach($field in @('checkpoint_ready','checkpoint_pending','en_index_missing','ready_deferred','progressive_hold','final_reused','registry_missing','media_mismatch','flow_unbound')){
                    if(!$counts.PSObject.Properties[$field] -or $counts.$field -isnot [ValueType] -or [long]$counts.$field -lt 0 -or [long]$counts.$field -gt 10000000){throw 'U5_MARKER_COUNT_INVALID'}
                    Write-Output ('U5_'+$scopeName.ToUpperInvariant()+'_'+$field.ToUpperInvariant()+'='+[long]$counts.$field)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-reference-readout' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-readout-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.prior -cnotmatch '^[a-f0-9]{32}$' -or $v.type -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or $v.reason -cnotmatch '^[A-Z_]{2,64}$' -or [int]$v.line -lt 0 -or [int]$v.line -gt 200){throw 'AVD07_READOUT_INVALID'}
        Write-Output ('AVD07_EXCEPTION='+$v.type)
        Write-Output ('AVD07_SOURCE_LINE='+$v.line)
        Write-Output ('AVD07_REASON='+$v.reason)
        Write-Output ('AVD07_ARTIFACTS_REF_PROFILE_DEMO='+[int][bool]$v.reference+[int][bool]$v.profile+[int][bool]$v.demo)
    }
    if ($receipt.operation -ceq 'owner-embedded-live-readonly' -and $receipt.result -ceq 'SUCCESS') {
        $file=Join-Path $outbox ('embedded-live-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EMBEDDED_READ_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce){throw 'EMBEDDED_READ_NONCE'}
        $enums=@{
          scope=@('UNVERIFIED','NO_UNIQUE_MANUAL_EVENT','MULTIPLE_MANUAL_EVENTS','UNIQUE_RECENT_MANUAL','NO_UNIQUE_F3_EVENT','MULTIPLE_F3_EVENTS','UNIQUE_RECENT_F3','UNIQUE_HISTORICAL_MANUAL','PARTIAL_READ','READ_ERROR')
          event=@('NONE','PENDING','REVIEW','BLOCKED','DONE');retry=@('NONE','EMBEDDED','PREPROVIDER','CLAIMED')
          mode=@('NONE','EMBEDDED','AUTO_OR_OTHER','F3')
          p4=@('NONE','OTHER','ACTIVATE_OK','P4_ASSUMED_SOURCE_MISSING','P3_READY_NO_CURRENT_ACCEPTED_SOURCE','P4_PROGRESSIVE_FEED_BIND_FAILED','P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ROLLING_TV_SESSION_CHANGED','P3_READY_CURRENT_MEDIA_OR_CONSENT_CHANGED','UNCLASSIFIED')
          layout=@('UNVERIFIED','SINGLE','MULTI');cache=@('UNVERIFIED','METADATA_OK')
          header=@('UNKNOWN','COLD','WARM');tail=@('UNKNOWN','COLD','WARM')
        }
        foreach($k in $enums.Keys){if($v.$k -cnotin $enums[$k]){throw 'EMBEDDED_READ_ENUM'};Write-Output ('EMBEDDED_'+$k.ToUpperInvariant()+'='+$v.$k)}
        if($v.reason -cnotmatch '^(NONE|SMART_SEEK_[A-Z0-9_]{1,80})$'){throw 'EMBEDDED_READ_REASON_INVALID'}
        Write-Output ('EMBEDDED_CAPTURE_REASON='+$v.reason)
        if($v.block_reason -cnotmatch '^(NONE|UNCLASSIFIED|INVALID_VINT|TRUNCATED_EBML|UNKNOWN_ELEMENT_SIZE|(?:SMART_SEEK|AUTO_LEAN120|LEAN120|P4|VOICEOVER|V3|DUAL|AGY|OWNER_BRIDGE|BAD_SUBTITLE|TV_SUBTITLE)_[A-Z0-9_]{1,80})$'){throw 'EMBEDDED_BLOCK_REASON_INVALID'}
        Write-Output ('EMBEDDED_BLOCK_REASON='+$v.block_reason)
        if($v.key_read -cnotin @('UNVERIFIED','ADB_MISSING','ADB_NOT_RUNNING','DEVICE_UNBOUND','DEVICE_MISMATCH','PREFS_UNAVAILABLE','SOURCE_KEY_NOT_UNIQUE','NATIVE_SOURCE_MATCH')){throw 'EMBEDDED_KEY_READ_INVALID'}
        if($v.block_type -cnotin @('UNKNOWN','SmartSeekUnavailable','ValueError','TypeError','KeyError','OSError','RuntimeError','TimeoutError','FileNotFoundError','PermissionError','P3ReadyRejected','Lean120PreflightUnavailable','JSONDecodeError','HTTPError','URLError','AttributeError','IndexError')){throw 'EMBEDDED_BLOCK_TYPE_INVALID'}
        if($v.block_site -cnotin @('UNKNOWN','run_claimed','selected_media','_embedded_step','capture_embedded','selected_capture','capture','_cue','get','read_index','_range','_track','translate_segments','prepare_segments','aggregate_segments','_validate_capture','save_capture','read_segments','run_embedded_segment','_run','commit','_committed_revision','_current','refresh','deliver','publish','_resolve_embedded','verify_mode')){throw 'EMBEDDED_BLOCK_SITE_INVALID'}
        Write-Output ('EMBEDDED_KEY_READ='+$v.key_read)
        Write-Output ('EMBEDDED_BLOCK_TYPE='+$v.block_type)
        Write-Output ('EMBEDDED_BLOCK_SITE='+$v.block_site)
        if($v.PSObject.Properties.Name -contains 'block_line'){
          if($v.block_line -isnot [ValueType] -or [long]$v.block_line -lt -1 -or [long]$v.block_line -gt 2000){throw 'EMBEDDED_BLOCK_LINE_INVALID'}
          Write-Output ('EMBEDDED_BLOCK_LINE='+[long]$v.block_line)
        }
        foreach($field in @('layout_fields','layout_total','layout_fallback','layout_match')){
          if($v.PSObject.Properties.Name -contains $field){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt -1 -or [long]$v.$field -gt 5){throw 'EMBEDDED_LAYOUT_FIELD_INVALID'}
            Write-Output ('EMBEDDED_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
          }
        }
        foreach($k in @('en','index','segments','vi_committed','pieces','complete','claims','dispatches','search_markers','event_steps','event_en','event_vi','pid_p4_activate','pid_p4_200','pid_p4_204','en_near','vi_near','index_near','en_end_ms','vi_end_ms','voice_near','voice_end_ms','voice_a_ready','voice_b_ready','voice_a_near','voice_b_near','voice_a_bad','voice_b_bad','voice_a_end_ms','voice_b_end_ms','voice_a_missing_ms','voice_b_missing_ms','pid_voice_fail','pid_voice_partial','pid_voice_yield','pid_voice_register_fail','trace_read_ok','pid_voice_manifest','pid_voice_wav','pid_voice_source_hold','pid_voice_verify_hold','voice_a_sample','voice_b_sample','voice_a_build_ms','voice_b_build_ms','voice_a_audio_ms','voice_b_audio_ms','voice_a_inflight','voice_b_inflight','voice_a_prefix_ms','voice_b_prefix_ms','history_claims','voice_b_total','voice_b_verified','voice_b_60_ready','voice_b_60_total','voice_b_120_ready','voice_b_120_total','new_wav_count','new_wav_build_ms','new_wav_audio_ms','cunk_new_wav_count','cunk_new_wav_build_ms','cunk_new_wav_audio_ms','bench_candidates','bench_age_ms','bench_en_ms','bench_first_segment_ms','bench_vi_ms','bench_wav_ms','bench_wav_start_ms','bench_prior_en','bench_prior_vi','bench_prior_wav','bench_first_wav_build_ms','bench_first_wav_duration_ms','bench_event_new','bench_voice_a','bench_voice_b','bench_exact_new_count','bench_exact_build_ms','bench_exact_audio_ms','bench_tv_overlay_ms','bench_tv_audio_marks','bench_tv_log_read','ffv_step_count','ffv_first_capture_ms','ffv_first_translate_ms','ffv_first_new_en','ffv_progress_retry','ffv_first_en_count','ffv_first_segment_count','ffv_capture_sum_ms','ffv_translate_sum_ms','f3_capture2_ms','f3_capture2_count','f3_en128_ms','f3_segment2_ms','f3_segment2_count','f3_vi2_first_ms','f3_vi2_last_ms','f3_vi2_batches','f3_step2_capture_ms','f3_step2_translate_ms','f3_step2_new_en','f3_step3_capture_ms','f3_step3_translate_ms','f3_step3_new_en') ){
          if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 10000000){throw 'EMBEDDED_READ_COUNT'}
          Write-Output ('EMBEDDED_'+$k.ToUpperInvariant()+'='+[long]$v.$k)
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-p2-idle-readout' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-p2-idle-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce){throw 'AVD07_IDLE_RECEIPT_INVALID'}
        foreach($key in @('locks','old_locks','markers','old_markers','committed','ready','uncertain','inbox','browser')){
            $n=[int]$v.$key
            if($n -lt 0 -or $n -gt 100000){throw 'AVD07_IDLE_COUNT_INVALID'}
            Write-Output ('AVD07_P2_'+$key.ToUpperInvariant()+'='+$n)
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-reference-demo' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-reference-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('PASS','FAILED','MISSING') -or $v.error -cnotmatch '^(NONE|AVD07_[A-Z_]+)$'){throw 'AVD07_RECEIPT_INVALID'}
        Write-Output ('AVD07_REFERENCE_STATUS='+$v.status)
        Write-Output ('AVD07_REFERENCE_ERROR='+$v.error)
        if($v.PSObject.Properties.Name -contains 'stage'){
            if($v.stage -cnotin @('RECONCILE','REFERENCE','ENCODER','SYNTHESIS','RESULT','DONE') -or $v.exception -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or $v.python_type -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or [int]$v.line -lt 0 -or [int]$v.line -gt 300 -or [int]$v.python_line -lt 0 -or [int]$v.python_line -gt 200){throw 'AVD07_DIAGNOSTIC_INVALID'}
            Write-Output ('AVD07_STAGE='+$v.stage)
            Write-Output ('AVD07_PS_EXCEPTION='+$v.exception+' LINE='+$v.line)
            Write-Output ('AVD07_PY_EXCEPTION='+$v.python_type+' LINE='+$v.python_line)
        }
        if($v.PSObject.Properties.Name -contains 'encoder_sha256' -and $v.encoder_sha256 -cmatch '^[a-f0-9]{64}$'){Write-Output ('AVD07_ENCODER_SHA256='+$v.encoder_sha256)}
        if($v.status -ceq 'PASS'){
            if($v.reference_sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.profile_sha256 -cnotmatch '^[a-f0-9]{64}$' -or [long]$v.samples -le 4800){throw 'AVD07_PROFILE_RECEIPT_INVALID'}
            Write-Output ('AVD07_PROFILE_SHA256='+$v.profile_sha256)
            Write-Output ('AVD07_DEMO_SAMPLES='+$v.samples)
            Write-Output ('AVD07_DEMO_FOLDER=TorrentTV-AVD07-'+$nonce)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-preset-audit' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('avd07-preset-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.result -cnotmatch '^AVD07_PRESET_(PRESENT|ABSENT)_SDK385_ASSET_[a-f0-9]{64}$'){throw 'AVD07_PRESET_RECEIPT_INVALID'}
        Write-Output $v.result
    }
    if ($receipt.operation -ceq 'owner-vieneu-clone-preflight' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('clone-preflight-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.result -cnotmatch '^CLONE_PREFLIGHT_SPEAKER[01]_DENOISER[01]_CODEC_ENCODE[01]_DEPS[01]$'){throw 'CLONE_PREFLIGHT_RECEIPT_INVALID'}
        Write-Output $v.result
    }
    if ($receipt.operation -ceq 'owner-av-lab-v1' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('av-lab-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('COMPLETE','FAILED') -or $v.stage -cnotin @('PROVISION','SYNTHESIS','DONE') -or $v.error -cnotmatch '^(NONE|AV_LAB_[A-Z_]+)$'){throw 'AV_LAB_RECEIPT_INVALID'}
        Write-Output ('AV_LAB_STATUS='+$v.status)
        Write-Output ('AV_LAB_STAGE='+$v.stage)
        Write-Output ('AV_LAB_ERROR='+$v.error)
        foreach($k in @('profiles','cues','natural','adaptive','fit','rewrite','ffmpeg_missing','overrun')){
            if($v.$k -isnot [ValueType] -or [int]$v.$k -lt 0 -or [int]$v.$k -gt 16){throw 'AV_LAB_COUNT_INVALID'}
            Write-Output ('AV_LAB_'+$k.ToUpperInvariant()+'='+[int]$v.$k)
        }
        if($v.status -cne 'COMPLETE'){throw 'AV_LAB_RUN_FAILED'}
    }
    if ($receipt.operation -ceq 'owner-av04-adaptive-demo' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('av04-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('COMPLETE','PARTIAL','FAILED') -or $v.error -cnotmatch '^(NONE|AV04_[A-Z_]+)$'){throw 'AV04_RECEIPT_INVALID'}
        Write-Output ('AV04_STATUS='+$v.status)
        Write-Output ('AV04_ERROR='+$v.error)
        foreach($key in @('video','fit','rewritten','unresolved','reused')){
            if($v.$key -isnot [ValueType] -or [int]$v.$key -lt 0 -or [int]$v.$key -gt 16){throw 'AV04_COUNT_INVALID'}
            Write-Output ('AV04_'+$key.ToUpperInvariant()+'='+[int]$v.$key)
        }
        foreach($r in @($v.rows)){
            if($r.ref -cnotmatch '^(TVHay|Thu-Hien)-[12]$' -or $r.cue -notin @(1,2,3,4) -or $r.action -cnotin @('REWRITE_FIT','UNRESOLVED')){throw 'AV04_ROW_INVALID'}
            foreach($key in @('before','budget','after','attempts','rate')){if($r.$key -isnot [ValueType] -or $r.$key -lt 0 -or $r.$key -gt 60000){throw 'AV04_VALUE_INVALID'}}
            Write-Output ('AV04_CUE='+($r|ConvertTo-Json -Compress))
        }
        if($v.status -ceq 'FAILED'){throw 'AV04_RUN_FAILED'}
    }
    if ($receipt.operation -ceq 'flow3-perf-read') {
        $f=Join-Path $outbox ('perf-read-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'PERF_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-FLOW3-PERF-READ-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^PERF_[A-Z_]{3,50}$'){throw 'PERF_RECEIPT_SCHEMA'}
        Write-Output ('FLOW3_PERF_STATUS='+$v.reason)
        if($v.reason -cin @('PERF_READ_OK','PERF_PHASE_ONLY')){
            foreach($key in @('phase','markers')){
                $value=$v[$key] -join ','
                if($value -cnotmatch '^-?\d{1,8}(,-?\d{1,8}){4,5}$'){throw 'PERF_NUMERIC_SCHEMA'}
                Write-Output ('FLOW3_PERF_'+$key.ToUpperInvariant()+'='+$value)
            }
            foreach($row in $v.rows){
                $value=$row -join ','
                if($value -cnotmatch '^\d{1,8}(,\d{1,8}){3}$'){throw 'PERF_ROW_SCHEMA'}
                Write-Output ('FLOW3_PERF_EVENT='+$value)
            }
        }
    }
    if ($receipt.operation -ceq 'agy-r1b-review') {
        $f=Join-Path $outbox ('r1b-review-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R1B_REVIEW_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-R1B-AGY-REVIEW-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^AGY_[A-Z_]{3,50}$'){throw 'R1B_REVIEW_SCHEMA'}
        Write-Output ('R1B_AGY_STATUS='+$v.reason)
        if($v.Contains('elapsed_ms') -and $v.elapsed_ms -is [ValueType] -and $v.elapsed_ms -ge 0 -and $v.elapsed_ms -le 300000){Write-Output ('R1B_AGY_MS='+$v.elapsed_ms)}
        if($v.reason -ceq 'AGY_REVIEW_OK'){
            foreach($key in @('diagnosis','unknowns','experiment','proposal1','proposal2','recommendation')){
                $value=[string]$v.report[$key]
                if($value -cnotmatch '^[ -~]{40,650}$' -or $value -match 'https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|magnet:\?|[@]|(?:token|password|secret)\s*[:=]'){throw 'R1B_REPORT_INVALID'}
                Write-Output ('R1B_AGY_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
    }
    if ($receipt.operation -ceq 'agy-r1b-fixture') {
        $f=Join-Path $outbox ('r1b-fixture-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R1B_FIXTURE_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-R1B-FIXTURE-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^BENCH_[A-Z_]{3,40}$' -or $v.rows.Count -gt 4 -or $v.review_status -cnotmatch '^[A-Z_]{2,40}$' -or $v.error -cnotmatch '^[A-Z_]{2,80}$'){throw 'R1B_FIXTURE_SCHEMA'}
        Write-Output ('R1B_FIXTURE_STATUS='+$v.status)
        Write-Output ('R1B_FIXTURE_ERROR='+$v.error)
        foreach($row in $v.rows){
            if($row.case -cnotmatch '^[ABCD]$' -or $row.status -cnotmatch '^[A-Z_]{2,40}$'){throw 'R1B_ROW_INVALID'}
            foreach($key in @('wall_ms','wait_ms','tool_ms','first_ms','tail_ms','calls','eval_calls','output_bytes')){
                if($row[$key] -isnot [ValueType] -or $row[$key] -lt -1 -or $row[$key] -gt 16777216){throw 'R1B_VALUE_INVALID'}
            }
            Write-Output ('R1B_FIXTURE_ROW='+($row|ConvertTo-Json -Compress))
        }
        Write-Output ('R1B_FIXTURE_REVIEW_STATUS='+$v.review_status)
        if($v.review_status -ceq 'PASS'){
            foreach($key in @('finding','recommendation','limitation')){
                $value=[string]$v.review[$key]
                if($value -cnotmatch '^[ -~]{30,550}$' -or $value -match 'https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[@]'){throw 'R1B_FIXTURE_REVIEW_INVALID'}
                Write-Output ('R1B_FIXTURE_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
    }
    Write-Output 'HOSTOPS_OWNER_OPS=SUCCESS_OWNER_PRIVATE_LOG'
    Write-Output ('HOSTOPS_OWNER_OPS_OPERATION=' + $receipt.operation)
    if (($movieIngress -and $movieMode -ceq 'play' -and $receipt.operation -ceq 'owner-agy-movie') -or $receipt.operation -cin @('owner-breeder-handoff-resume','owner-r05-handoff-delta-resume')) {
        $playRequestId=if($receipt.operation -ceq 'owner-r05-handoff-delta-resume'){([UInt64]7361680657).ToString('x32')}elseif($receipt.operation -ceq 'owner-breeder-handoff-resume'){([UInt64]7348333373).ToString('x32')}else{$nonce}
        $stagePath=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $stagePath -Raw|ConvertFrom-Json
        $libraryReady=if($receipt.operation -ceq 'owner-r05-handoff-delta-resume'){$v.reason -cmatch '^R05_DELTA_(APPLIED|ALREADY_CURRENT)_E2_PLAY_LIBRARY_READY$'}else{$v.reason -ceq 'E2_PLAY_LIBRARY_READY'}
        if($receipt.result -cne 'SUCCESS' -or $v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or !$libraryReady){
            Write-Output 'E3_PLAY_NOT_RUN_LIBRARY_NOT_READY'
            return
        }
        $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
        if ((& git rev-parse 'HEAD:poc/p2-source/owner_movie_play.ps1').Trim() -cne '14a9639a3c1988d392bd53064f5a13dcc0a32e9c'){throw 'G2_PLAY_SOURCE_DRIFT'}
        & git diff --quiet HEAD -- 'poc/p2-source/owner_movie_play.ps1'
        if($LASTEXITCODE -ne 0){throw 'G2_PLAY_SOURCE_DRIFT'}
        & pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $playRequestId -EnableVietsub
        if($LASTEXITCODE -ne 0){throw 'G2_PLAY_HOLD_NO_REPLAY'}
        return
    }
    if ($receipt.operation -ceq 'owner-g2-flow-submit') {
        $path=Join-Path $outbox ('g2-flow-submit-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $path -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G2_SUBMIT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $path -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-HOSTOPS-SUBMIT-V1' -or $v.nonce -cne $nonce -or $v.request_id -cnotmatch '^[a-f0-9]{32}$'){throw 'G2_SUBMIT_RECEIPT_INVALID'}
        $flow=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_flow.ps1'
        $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
        if ((& git hash-object -- $flow).Trim() -cne 'cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09' -or (& git hash-object -- $play).Trim() -cne '3863ed82c0d81aa9c08feeca6318eac3b36c577e'){throw 'G2_FLOW_SOURCE_DRIFT'}
        & pwsh -NoLogo -NoProfile -NonInteractive -File $flow -RequestId $v.request_id
        if($LASTEXITCODE -ne 0){throw 'G2_FLOW_HOLD_NO_REPLAY'}
        return
    }
    if ($receipt.operation -ceq 'owner-g2-199-tos-single') {
        $stagePath=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $stagePath -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_FIXTURE_[A-Z0-9_]{1,75}$'){throw 'G2_FIXTURE_RECEIPT_INVALID'}
        Write-Output ('G2_OWNER_STAGE='+$v.reason)
        if($v.reason -ceq 'G2_FIXTURE_LIBRARY_READY'){
            $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
            if ((& git hash-object -- $play).Trim() -cne 'dccec4013ce7a9b126d47f938b141d7dac2d8943'){throw 'G2_PLAY_SOURCE_DRIFT'}
            & pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $nonce
            if($LASTEXITCODE -ne 0){throw 'G2_PLAY_HOLD_NO_RETRY'}
        }
        return
    }
    if ($receipt.operation -cin @('owner-vieneu-benchmark','owner-vieneu-int8-benchmark')) {
        $expectedPrecision = if ($receipt.operation -ceq 'owner-vieneu-int8-benchmark') {'INT8'} else {'FP32'}
        $file = Join-Path $outbox ('vieneu-benchmark-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1536 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_BENCHMARK_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($v.schema -cne 'TTV-VIENEU-BENCHMARK-V1' -or $v.nonce -cne $nonce -or
            $v.status -cnotin @('BENCHMARK_COMPLETE','BENCHMARK_FAILED','BENCHMARK_TIMEOUT','ENV_MISSING','RAM_LOW','PROBE_EXCEPTION') -or
            $v.stage -cnotin @('PREFLIGHT','IMPORT','MODEL_RESOLVE','MODEL_INIT','SYNTHESIS','DONE') -or
            $v.sdk -cnotin @('NONE','3.8.5') -or $v.precision -cne $expectedPrecision -or $v.threads -ne 8 -or
            $v.model_sha -cnotmatch '^(NONE|[a-f0-9]{40})$' -or $v.codec_sha -cnotmatch '^(NONE|[a-f0-9]{40})$') { throw 'VIENEU_BENCHMARK_SCOPE_INVALID' }
        foreach($field in @('prior_error','error_kind')) {
            if ($v.$field -cnotin @('UNKNOWN','NONE','MEMORY_TELEMETRY','MEMORY_EXHAUSTED','ASSERTION','CACHE_MISSING','OTHER')) { throw 'VIENEU_BENCHMARK_ERROR_INVALID' }
        }
        foreach($name in @('init_ms','first_ms','audio_ms','synth_ms','rtf_milli','cue_count','peak_mib','sample_rate','elapsed_s')){
            if ($v.$name -lt 0 -or $v.$name -gt 6000000) { throw 'VIENEU_BENCHMARK_METRIC_INVALID' }
        }
        foreach($name in @('status','stage','sdk','precision','threads','model_sha','codec_sha','init_ms','first_ms','audio_ms','synth_ms','rtf_milli','cue_count','peak_mib','sample_rate','elapsed_s','prior_error','error_kind')){
            Write-Output ('HOSTOPS_VIENEU_BENCHMARK_' + $name.ToUpperInvariant() + '=' + $v.$name)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-int8-benchmark') {
        $file = Join-Path $outbox ('r43-mixed-' + $nonce + '.json')
        if(Test-Path -LiteralPath $file -PathType Leaf){
            $item=Get-Item -LiteralPath $file -Force
            if($item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R43_RECEIPT_INVALID'}
            $q=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if($q.nonce -cne $nonce){throw 'R43_NONCE_INVALID'}
            foreach($key in @('prior_wavs','prior_bad','prior_clip_ppm_max','prior_rms_min_milli','baseline_ok','baseline_fail','baseline_max_ms','mixed_ok','mixed_fail','mixed_max_ms','mixed_min_free_mib','mixed_peak_cpu_pct','torr_pid','established_before','established_after')){
                if($q.$key -lt 0 -or $q.$key -gt 1000000){throw 'R43_METRIC_INVALID'}
                Write-Output ('HOSTOPS_R43_'+$key.ToUpperInvariant()+'='+[int]$q.$key)
            }
        } else {Write-Output 'HOSTOPS_R43_RECEIPT=MISSING'}
    }
    if ($receipt.operation -ceq 'owner-vieneu-provision') {
        $file = Join-Path $outbox ('vieneu-provision-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_PROVISION_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($v.schema -cne 'TTV-VIENEU-PROVISION-V1' -or $v.nonce -cne $nonce -or
            $v.status -cnotin @('ENV_READY','NO_COMPATIBLE_PYTHON','TIME_BUDGET','VENV_FAILED','RESOLVE_TIMEOUT','WHEEL_RESOLUTION_FAILED','INSTALL_TIMEOUT','INSTALL_FAILED','IMPORT_FAILED','PROVISION_EXCEPTION') -or
            $v.elapsed_s -lt 0 -or $v.elapsed_s -gt 600 -or $v.model_load -cne 'NOT_ATTEMPTED') { throw 'VIENEU_PROVISION_SCOPE_INVALID' }
        foreach ($name in @('python','sdk','onnx')) {
            if ([string]$v.$name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,47}$') { throw 'VIENEU_PROVISION_VERSION_INVALID' }
        }
        foreach ($name in @('status','python','sdk','onnx','elapsed_s','model_load')) { Write-Output ('HOSTOPS_VIENEU_PROVISION_' + $name.ToUpperInvariant() + '=' + $v.$name) }
    }
    if ($receipt.operation -ceq 'owner-g3-vieneu-install') {
        $f=Join-Path $outbox ('g3-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G3-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne '2f88208ba40ec061fc69a5e28b3bb6c0a97aa6aa' -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or [int]$v.count -notin @(0,12)){throw 'G3_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_G3_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_G3_MODULES='+$v.count+'/12')
        Write-Output ('HOSTOPS_G3_PHASE='+$v.phase)
        Write-Output ('HOSTOPS_G3_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
    }
    if ($receipt.operation -ceq 'owner-g1-postinstall-readonly') {
        $f=Join-Path $outbox ('g1-postinstall-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G1-POSTINSTALL-READ-V1' -or $v.nonce -cne $nonce){throw 'G1_POSTINSTALL_RECEIPT_INVALID'}
        foreach($key in @('health','tab','pending','archive','log_scope','browser_state','exit_marker')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G1_POSTINSTALL_VALUE_INVALID'}
            Write-Output ('G1_POSTINSTALL_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('modules','claimed','finished','blocked','preprovider','access_blocked','unknown_access','p4_200','p4_204','new_events','profile_processes','listeners','listener_profile','profile_dir','chrome_exe','pwsh_present','crash_events')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'G1_POSTINSTALL_COUNT_INVALID'}
            Write-Output ('G1_POSTINSTALL_'+$key.ToUpperInvariant()+'='+$value)
        }
    }
    if ($receipt.operation -ceq 'owner-avd15-native-timing') {
        $f=Join-Path $outbox ('avd15-native-timing-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD15-NATIVE-TIMING-V1' -or $v.nonce -cne $nonce){throw 'AVD15_TIMING_RECEIPT_INVALID'}
        if([string]$v.data.health -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_HEALTH'}
        Write-Output ('AVD15_TIMING_HEALTH='+$v.data.health)
        Write-Output ('AVD15_TIMING_MODULES='+[int]$v.data.modules)
        foreach($film in $v.data.films){
            if($film.film -cnotin @('CUNK','SHERLOCK')){throw 'AVD15_TIMING_FILM'}
            foreach($key in @('scope','event','mode','source','language','model','reason')){
                if([string]$film.$key -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_VALUE'}
            }
            foreach($key in @('candidates','age_ms','source_cues','vi','index_points','first_capture_ms','first_commit_ms','final_commit_ms','p4_exact','voice_commits','first_voice_ms','active')){
                if($film.$key -isnot [ValueType]){throw 'AVD15_TIMING_NUMBER'}
            }
            foreach($lane in @('steps','snapshots','segments','provider')){
                foreach($row in $film.$lane){
                    foreach($cell in $row){if($cell -isnot [ValueType] -and [string]$cell -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_ROW'}}
                }
            }
            Write-Output ('AVD15_TIMING_FILM='+($film|ConvertTo-Json -Depth 10 -Compress))
        }
    }
    if ($receipt.operation -ceq 'owner-avd15-preflight') {
        $f=Join-Path $outbox ('avd15-preflight-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD15-PREFLIGHT-V1' -or $v.nonce -cne $nonce){throw 'AVD15_READ_RECEIPT_INVALID'}
        foreach($key in @('health','native','parallel','pid_log')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_READ_VALUE_INVALID'}
            Write-Output ('AVD15_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('baseline','target','drift','pending','active','inflight')){
            Write-Output ('AVD15_'+$key.ToUpperInvariant()+'='+[long]$v.data.$key)
        }
    }
    if ($receipt.operation -ceq 'owner-conan-timing-readonly') {
        $f=Join-Path $outbox ('multisub-live-rca-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-CONAN-TIMING-READ-V1' -or $v.nonce -cne $nonce){throw 'CONAN_READ_RECEIPT_INVALID'}
        foreach($key in @('scope','event','mode','language','source','model','source_scope')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'CONAN_READ_VALUE_INVALID'}
            Write-Output ('CONAN_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('candidates','cues','vi','event_age_ms','provider_start_ms','provider_cli_ms','download_ms','verified_ms','cache_ms','first_commit_ms','final_commit_ms','p4_session_200','p4_job_200','voice_commits','first_voice_build_ms')){
            Write-Output ('CONAN_'+$key.ToUpperInvariant()+'='+[long]$v.data.$key)
        }
        foreach($lane in @('windows','provider_windows')){
            foreach($row in $v.data.$lane){
                if($row.Count -ne 3 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'CONAN_READ_ROW_INVALID'}
                Write-Output ('CONAN_'+$lane.ToUpperInvariant()+'='+($row -join ','))
            }
        }
    }
    if ($receipt.operation -ceq 'owner-multisub-live-rca') {
        $f=Join-Path $outbox ('multisub-live-rca-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MULTISUB-LIVE-RCA-V1' -or $v.nonce -cne $nonce){throw 'BENCH_RECEIPT_INVALID'}
        foreach($key in @('health','event','mode','reason','capture','trace','cache_state','block_type','block_code','block_site','handoff')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BENCH_VALUE_INVALID'}
            Write-Output ('PGS_BENCH_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('modules','age','claim','source_cues','vi_cues','p4_200','p4_session_200','event_trace_count','elapsed_ms','active_jobs','first_commit_ms','first_capture_ms','latest_end_ms','first_end_ms','clear_count','index_points','pending_count','ocr_blank_lines','ocr_cr_count','ocr_arrow_count')){
            $value=[long]$v.data.$key
            Write-Output ('PGS_BENCH_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($row in $v.data.steps){if($row.Count -ne 7 -or [string]$row[6] -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BENCH_STEP_INVALID'};Write-Output ('PGS_BENCH_STEP='+($row -join ','))}
        foreach($row in $v.data.snapshots){if($row.Count -ne 4 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'BENCH_SNAP_INVALID'};Write-Output ('PGS_BENCH_SNAPSHOT='+($row -join ','))}
        foreach($row in $v.data.segments){if($row.Count -ne 8 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'BENCH_SEG_INVALID'};Write-Output ('PGS_BENCH_SEGMENT='+($row -join ','))}
    }
    if ($receipt.operation -ceq 'owner-adb-reconnect') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^ADB_RESTORE_[A-Z0-9_]{3,90}$'){throw 'ADB_RESTORE_RECEIPT_INVALID'}
        Write-Output ('ADB_OWNER_RESTORE='+$v.reason)
    }
    if ($receipt.operation -ceq 'owner-g1-rca-install') {
        $f=Join-Path $outbox ('g1-rca-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        # The same pinned installer defines both source and module count.
        # Read its existing data literals; never execute it again for a receipt.
        $installer = Get-Content -LiteralPath $operationFile -Raw
        $sourceMatch = [regex]::Match($installer, '(?m)^\$sourceCommit=''([a-f0-9]{40})''\r?$')
        $recipeMatch = [regex]::Match($installer, '(?ms)^\$recipe=@''\r?\n(.*?)\r?\n''@ \| ConvertFrom-Json\r?$')
        if(!$sourceMatch.Success -or !$recipeMatch.Success){throw 'G1_RCA_INSTALL_RECIPE_INVALID'}
        $expectedSource = $sourceMatch.Groups[1].Value
        $expectedCount = @($recipeMatch.Groups[1].Value | ConvertFrom-Json).Count
        $installed = $v.result -cin @('INSTALLED_OWNER_READY','ALREADY_INSTALLED')
        if($v.schema -cne 'TTV-G1-RCA-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne $expectedSource -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or $expectedCount -lt 1 -or [int]$v.count -ne $(if($installed){$expectedCount}else{0})){throw 'G1_RCA_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_G1_RCA_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_G1_RCA_MODULES='+$v.count+'/'+$expectedCount)
        Write-Output ('HOSTOPS_G1_RCA_PHASE='+$v.phase)
        if($v.PSObject.Properties.Name -contains 'native_claim_class'){
            if($v.native_claim_class -cnotin @('UNVERIFIED','ABSENT','CLAIM_UNVERIFIED','TERMINAL_ACTIVITY_UNVERIFIED','TERMINAL_LIVE_OR_LISTENER','HISTORICAL_UNKNOWN_IDLE') -or
               $v.native_claim_preserved -isnot [bool]){throw 'G1_RCA_NATIVE_CLAIM_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_G1_RCA_NATIVE_CLAIM_CLASS='+$v.native_claim_class)
            Write-Output ('HOSTOPS_G1_RCA_NATIVE_CLAIM_PRESERVED='+$v.native_claim_preserved)
        }
        if($v.PSObject.Properties.Name -contains 'inflight_before'){
            if($v.inflight_preserved -isnot [bool] -or $v.inflight_before -isnot [ValueType] -or $v.inflight_after -isnot [ValueType] -or [long]$v.inflight_before -lt -1 -or [long]$v.inflight_after -lt -1){throw 'G1_RCA_INFLIGHT_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_BEFORE='+[long]$v.inflight_before)
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_AFTER='+[long]$v.inflight_after)
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_PRESERVED='+$v.inflight_preserved)
        }
        Write-Output ('HOSTOPS_G1_RCA_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
        if($expectedSource -ceq 'd8d457d70a81100b76e89ef9df28a7c75fddc0d0' -and $installed){
            if([int]$v.avd19_profile_count -ne 3){throw 'AVD19_PROFILE_INSTALL_RECEIPT_INVALID'}
            Write-Output 'AVD19_OWNER_FOUR_VOICE_CATALOG=PASS'
        }
        if($expectedSource -ceq 'edbd4fbcfa7895711619c3fb4dc22a6a3e1b94a3' -and $installed){
            if($v.profile_sha256 -cne 'ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73'){throw 'AVD07_PROFILE_INSTALL_RECEIPT_INVALID'}
            Write-Output ('AVD07_INSTALLED_PROFILE_SHA256='+$v.profile_sha256)
        }
    }
    if ($receipt.operation -ceq 'owner-g2-st03-readonly') {
        $f=Join-Path $outbox ('g2-st03-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST03-READ-V1' -or $v.nonce -cne $nonce){throw 'ST03_RECEIPT_INVALID'}
        foreach($key in @('state','stage','selection','site','memory_input','memory_update','memory_binding','prompt_binding','model','challenge','last_tool','last_event','last_step','stderr_class','tool_sequence','last_tool_state','tool_phases','original_binding','learning_shape','learning_reuse','learning_omit_or_merge','learning_matrix','learning_uncertainties','fault_tool','fault_class')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,240}$'){throw 'ST03_RECEIPT_INVALID'}
            Write-Output ('G2_ST03_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('trace_records','tool_records','tool_calls','eval_calls','elapsed_ms','input_revision','current_revision','output_revision','resolution','size_mb','seeds','matrix_entries','matrix_changed','terminal_records','errors','non_tool_records','last_tool_record','last_output_record','stdout_bytes','stderr_bytes','output_records','eval_output_records','request_only_records','last_output_chars','title_outputs','metadata_outputs','empty_outputs','prompt_chars','prior_prompt_chars','time_fields','original_keys','learning_sections','recognized_faults','fault_record','bluray_marker_outputs','hc_marker_outputs','spanish_marker_outputs','large_size_marker_outputs')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'ST03_COUNT_INVALID'}
            Write-Output ('G2_ST03_'+$key.ToUpperInvariant()+'='+$value)
        }
        $metadata=[string]$v.data.metadata_json
        if($metadata.Length -gt 24000 -or $metadata -match 'https?://|magnet:|[a-fA-F0-9]{32,}|[\x00-\x1f]'){throw 'ST03_METADATA_INVALID'}
        $null=$metadata|ConvertFrom-Json
        Write-Output ('G2_ST03_METADATA_JSON='+$metadata)

    }
    if ($receipt.operation -ceq 'owner-g2-st01-retrospective') {
        $f=Join-Path $outbox ('g2-st01-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST01-V1' -or $v.nonce -cne $nonce -or $v.data.model -cne 'gemini-4-neon-low' -or $v.data.status -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G2_ST01_RECEIPT_INVALID'}
        Write-Output ('G2_ST01_STATUS='+$v.data.status)
        Write-Output ('G2_ST01_MODEL='+$v.data.model)
        Write-Output ('G2_ST01_TRACE_RECORDS='+[int]$v.data.trace_records)
        Write-Output ('G2_ST01_TOOL_RECORDS='+[int]$v.data.tool_records)
        Write-Output ('G2_ST01_ELAPSED_MS='+[int]$v.data.elapsed_ms)
        if($v.data.trace_hash -cmatch '^[a-f0-9]{64}$'){Write-Output ('G2_ST01_TRACE_SHA256='+$v.data.trace_hash)}
        if($v.data.status -ceq 'ST01_LEARNING_CANDIDATE'){
            $report=$v.data.report|ConvertTo-Json -Depth 5 -Compress
            if($report.Length -gt 18000 -or $report -match 'https?://|magnet:\?|[a-fA-F0-9]{40,}'){throw 'G2_ST01_REPORT_INVALID'}
            $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($report))
            Write-Output ('G2_ST01_REPORT_BASE64='+$encoded)
        }
    }
    if ($receipt.operation -ceq 'owner-g2-st04-retrospective') {
        $f=Join-Path $outbox ('g2-st04-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST04-V1' -or $v.nonce -cne $nonce -or $v.data.model -cne 'gemini-4-neon-low' -or $v.data.status -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G2_ST04_RECEIPT_INVALID'}
        Write-Output ('G2_ST04_STATUS='+$v.data.status)
        Write-Output ('G2_ST04_MODEL='+$v.data.model)
        Write-Output ('G2_ST04_TRACE_RECORDS='+[int]$v.data.trace_records)
        Write-Output ('G2_ST04_TOOL_RECORDS='+[int]$v.data.tool_records)
        Write-Output ('G2_ST04_ELAPSED_MS='+[int]$v.data.elapsed_ms)
        if($v.data.trace_hash -cmatch '^[a-f0-9]{64}$'){Write-Output ('G2_ST04_TRACE_SHA256='+$v.data.trace_hash)}
        if($v.data.status -ceq 'ST04_LEARNING_CANDIDATE'){
            $report=$v.data.report|ConvertTo-Json -Depth 5 -Compress
            if($report.Length -gt 18000 -or $report -match 'https?://|magnet:\?|[a-fA-F0-9]{40,}'){throw 'G2_ST04_REPORT_INVALID'}
            $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($report))
            Write-Output ('G2_ST04_REPORT_BASE64='+$encoded)
        }
    }
    if ($receipt.operation -ceq 'owner-neon-low-install') {
        $f=Join-Path $outbox ('neon-low-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-NEON-LOW-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne '3522310469ed4acc9286c1f05affe98849b706d7' -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or [int]$v.count -notin @(0,1,2)){throw 'NEON_LOW_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_NEON_LOW_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_NEON_LOW_MODULES='+$v.count)
        Write-Output ('HOSTOPS_NEON_LOW_PHASE='+$v.phase)
        foreach($key in @('profile_before','profile_after','module_after')){
            $value=[string]$v.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'NEON_LOW_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_NEON_LOW_'+$key.ToUpperInvariant()+'='+$value)
        }
        Write-Output ('HOSTOPS_NEON_LOW_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
    }
    if ($receipt.operation -cin @('owner-odyssey-g3-readonly','owner-g1-claim-archive')) {
        $f=Join-Path $outbox ('g3-film-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G3-FILM-READ-V1' -or $v.nonce -cne $nonce){throw 'G3_FILM_READ_RECEIPT_INVALID'}
        if ($receipt.operation -ceq 'owner-g1-claim-archive') {
            foreach($key in @('archive_state','provider_state')) {
                $value=[string]$v.data.$key
                if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G1_ARCHIVE_RECEIPT_INVALID'}
                Write-Output ('G1_RCA_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
        foreach($key in @('scope','event','terminal','reason','block','error_type','browser_hint','result_status','first_challenge_tool','last_challenge_tool','pending_state','tab_state')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G3_FILM_READ_VALUE_INVALID'}
            Write-Output ('G3_FILM_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('p3','claim','provider','download','verified','cache','p4_200','p4_204','stdout_bytes','stderr_bytes','tool_calls','tool_errors','download_actions','browser_downloads','challenge_first','challenge_last','challenge_count','strong_challenge','ordinary_after','error_before_challenge','error_after_challenge','agy_processes','job_processes','partial_downloads','chrome_profile_processes','active_downloads')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'G3_FILM_READ_COUNT_INVALID'}
            Write-Output ('G3_FILM_'+$key.ToUpperInvariant()+'='+$value)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-readiness') {
        $file = Join-Path $outbox ('vieneu-readiness-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$v.observed_utc_epoch
        if ($v.schema -cne 'TTV-VIENEU-OWNER-READINESS-V1' -or $v.nonce -cne $nonce -or $age -lt 0 -or $age -gt 180 -or
            $v.python_scope -cnotin @('NONE','RUNNING_OWNER_EXECUTABLE','OWNER_PY_LAUNCHER_FALLBACK') -or
            $v.owner_task -cnotin @('Ready','Running','Disabled','Queued','Unknown','UNKNOWN') -or
            $v.installed_voice_adapter -cnotin @('PRESENT','MISSING') -or
            $v.free_ram_mib -lt 0 -or $v.free_ram_mib -gt 1048576) { throw 'VIENEU_RECEIPT_SCOPE_INVALID' }
        foreach ($name in @('python','vieneu','onnxruntime','numpy','soundfile')) {
            if ([string]$v.$name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,47}$') { throw 'VIENEU_RECEIPT_VERSION_INVALID' }
        }
        foreach ($name in @('owner_task','python_scope','python','vieneu','onnxruntime','numpy','soundfile','installed_voice_adapter','free_ram_mib')) {
            Write-Output ('HOSTOPS_VIENEU_' + $name.ToUpperInvariant() + '=' + $v.$name)
        }
        if ($v.PSObject.Properties.Name -contains 'benchmark_sdk') {
            if ([string]$v.benchmark_sdk -cnotmatch '^(MISSING|[0-9]+\.[0-9]+\.[0-9]+)$' -or
                $v.model_pin -cnotin @('PRESENT','MISSING') -or $v.codec_pin -cnotin @('PRESENT','MISSING') -or
                $v.codec_main -cnotin @('MATCH','DIFFERENT','MISSING')) { throw 'VIENEU_CACHE_RECEIPT_INVALID' }
            foreach ($name in @('benchmark_sdk','model_pin','codec_pin','codec_main')) {
                Write-Output ('HOSTOPS_VIENEU_'+$name.ToUpperInvariant()+'='+$v.$name)
            }
        }
        if ($v.PSObject.Properties.Name -contains 'preflight') {
            if ([string]$v.preflight -cnotmatch '^[A-Z0-9_]{1,120}$') { throw 'VIENEU_PREFLIGHT_RECEIPT_INVALID' }
            Write-Output ('HOSTOPS_VIENEU_PREFLIGHT='+$v.preflight)
        } else {
            Write-Output 'HOSTOPS_VIENEU_MODEL_LOAD=NOT_ATTEMPTED'
        }
    }
    if ($receipt.operation -ceq 'owner-srt-install-diagnostic') {
        $file=Join-Path $outbox ('srt-install-diag-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if ($item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'SRT_INSTALL_DIAG_INVALID'}
        $r=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-SRT-INSTALL-DIAG-V1' -or $r.nonce -cne $nonce -or $r.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $r.phase -cnotin @('UNKNOWN','BEFORE_BACKUP','PREFLIGHT_PASSED','BACKUP_CREATED','RECOVERY_ATTEMPTED','ROLLED_BACK') -or $r.parser -cnotin @('OLD','NEW','OTHER','MISSING') -or $r.brain -cnotin @('OLD','NEW','OTHER','MISSING') -or $r.task -cnotin @('Running','Ready','Disabled','Unknown','Queued') -or $r.health -cnotin @('READY_FRESH','NOT_VERIFIED')) {throw 'SRT_INSTALL_DIAG_INVALID'}
        foreach ($field in @('reason','phase','parser','brain','task','health','pending','inflight','locks')) {Write-Output ('HOSTOPS_SRT_DIAG_'+$field.ToUpperInvariant()+'='+$r.$field)}
    }
    if ($receipt.operation -ceq 'owner-multisub-benchmark') {
        $file=Join-Path $outbox ('multisub-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -lt 1 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'MULTISUB_BENCHMARK_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw -Encoding UTF8|ConvertFrom-Json
        if($v.schema -cne 'TTV-MULTISUB-BENCH-V1' -or $v.nonce -cne $nonce -or $v.gateway -cne 'e5b07581421cf3d1d9146e7167ae907fde6e82fe' -or $v.model -cnotmatch '^gemini-[a-z0-9-]{3,80}$' -or $v.thinking -cnotin @('low','medium','high') -or @($v.rows).Count -notin @(1,2,3,4)){throw 'MULTISUB_BENCHMARK_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_MULTISUB_MODEL='+$v.model)
        $langs=@('ja','ko','th','zh-Hans')
        for($j=0;$j -lt @($v.rows).Count;$j++){
            $row=$v.rows[$j]
            if($row.lang -cne $langs[$j] -or $row.status -cnotmatch '^[A-Z0-9_]{3,90}$' -or $row.ms -lt 0 -or $row.ms -gt 220000 -or $row.cues -notin @(0,10) -or @($row.examples).Count -ne $row.cues){throw 'MULTISUB_BENCHMARK_ROW_INVALID'}
            foreach($example in $row.examples){if($example.id -notin (1..10) -or $example.vi -isnot [string] -or $example.vi.Length -gt 400){throw 'MULTISUB_BENCHMARK_TEXT_INVALID'}}
            Write-Output ('HOSTOPS_MULTISUB_RESULT='+($row|ConvertTo-Json -Compress -Depth 5))
        }
    }
    if ($receipt.operation -ceq 'owner-hydrogen-benchmark') {
        $f=Join-Path $outbox ('hydrogen-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if ($item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'HYDROGEN_BENCHMARK_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        if ($v.schema -cne 'TTV-HYDROGEN-BENCH-V1' -or $v.nonce -cne $nonce -or $v.configured -cnotin @('gemini-4-hydrogen-high','gemini-4-hydrogen-medium','OTHER') -or $v.rows.Count -notin @(1,2)) {throw 'HYDROGEN_BENCHMARK_INVALID'}
        Write-Output ('HOSTOPS_HYDROGEN_CONFIGURED='+$v.configured)
        foreach ($row in $v.rows) {
            if ($row.level -cnotin @('high','medium','hydrogen','neon') -or $row.status -cnotmatch '^[A-Z0-9_]{3,75}$' -or $row.ms -lt 0 -or $row.ms -gt 220000 -or $row.cues -notin @(0,50) -or $row.examples.Count -gt 8) {throw 'HYDROGEN_BENCHMARK_ROW_INVALID'}
            Write-Output ('HOSTOPS_HYDROGEN_RESULT='+($row | ConvertTo-Json -Compress -Depth 5))
        }
    }
    if ($receipt.operation -ceq 'owner-srt-parser-install') {
        $file = Join-Path $outbox ('srt-parser-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'SRT_PARSER_INSTALL_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-SRT-PARSER-INSTALL-V1' -or $r.nonce -cne $nonce -or $r.status -cne 'INSTALLED' -or $r.modules -ne 2 -or $r.owner -cne 'READY_FRESH' -or $r.source -cne 'UNCHANGED') { throw 'SRT_PARSER_INSTALL_RECEIPT_INVALID' }
        foreach ($field in @('status','modules','owner','source')) { Write-Output ('HOSTOPS_SRT_PARSER_' + $field.ToUpperInvariant() + '=' + $r.$field) }
    }
    if ($receipt.operation -ceq 'owner-spiderman-en-stage') {
        $file = Join-Path $outbox ('en-stage-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'EN_STAGE_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-OWNER-EN-STAGE-V1' -or $r.nonce -cne $nonce -or $r.status -cnotin @('READY_EXISTING','READY_EXACT_MEDIA','HOLD') -or $r.media -cnotin @('EXACT_METADATA','UNVERIFIED') -or $r.reason -cnotmatch '^[A-Z][A-Z0-9_]{2,100}$' -or [int]$r.cues -lt 0 -or [int]$r.cues -gt 50000 -or [int]$r.bytes -lt 0 -or [int]$r.bytes -gt 10000000) { throw 'EN_STAGE_RECEIPT_INVALID' }
        foreach ($field in @('status','media','cues','bytes','reason')) { Write-Output ('HOSTOPS_EN_STAGE_' + $field.ToUpperInvariant() + '=' + $r.$field) }
    }
    if ($receipt.operation -ceq 'owner-lan-rebind-and-neutral-install') {
        $file = Join-Path $outbox ('lan-rebind-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'LAN_REBIND_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-LAN-REBIND-RECEIPT-V1' -or $r.nonce -cne $nonce -or $r.pc -cnotin @('REBIND_APPLIED','EXISTING_ENDPOINT') -or $r.owner -cne 'READY_FRESH' -or $r.modules -cne 'TWO_NEW_VERIFIED' -or $r.tv -cnotin @('NOT_NEEDED','ADB_NOT_READY','STAGED_PENDING_PLAYER_IMPORT','STAGE_FAILED_ROLLED_BACK','STAGE_FAILED_RECONCILE')) { throw 'LAN_REBIND_RECEIPT_INVALID' }
        foreach ($field in @('pc','owner','modules','tv')) {
            Write-Output ('HOSTOPS_LAN_REBIND_' + $field.ToUpperInvariant() + '=' + $r.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-brain-r2-startup-trace') {
        $file = Join-Path $outbox ('owner-brain-startup-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw 'HOSTOPS_BRAIN_STARTUP_RECEIPT_MISSING'
        }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_BRAIN_STARTUP_RECEIPT_INVALID'
        }
        $diag = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','observed_utc_epoch','status',
                    'stage','kind','code','boots','failures','worker','progressive','bind_state','listener')
        if ($diag.schema -cne 'TTV-OWNER-BRAIN-R2-STARTUP-DIAG-V1' -or
            $diag.nonce -cne $nonce -or
            (@($diag.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $diag.status -cnotin @('NO_MATCHING_STARTUP','LOG_MISSING',
                'LOG_NOT_READABLE','BOOT_OBSERVED',
                'FAILURE_TRACE_OBSERVED','BOUNDS_INVALID') -or
            $diag.bind_state -cnotin @('UNKNOWN','LOCAL_ADDRESS_PRESENT','LOCAL_ADDRESS_MISSING') -or
            $diag.listener -cnotin @('UNKNOWN','NONE','OTHER','TORRENT_TV_OWNED') -or
            $diag.stage -cnotmatch '^[A-Z][A-Z0-9_]{2,75}$' -or
            $diag.kind -cnotmatch '^[A-Za-z][A-Za-z0-9_]{2,50}$' -or
            $diag.code -cnotmatch '^[A-Z][A-Z0-9_]{2,90}$' -or
            $diag.worker -cnotin @('MISSING','INVALID','SUPPORTS_FIRST50','NO_FIRST50_CONSTRUCTOR') -or
            $diag.progressive -cnotin @('MISSING','INVALID','SUPPORTS_FIRST50','NO_FIRST50_CONSTRUCTOR') -or
            ($diag.boots -isnot [int] -and $diag.boots -isnot [long]) -or
            ($diag.failures -isnot [int] -and $diag.failures -isnot [long])) {
            throw 'HOSTOPS_BRAIN_STARTUP_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$diag.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $diag.boots -lt 0 -or $diag.boots -gt 20 -or
            $diag.failures -lt 0 -or $diag.failures -gt 20) {
            throw 'HOSTOPS_BRAIN_STARTUP_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_BRAIN_STARTUP_STATUS=' + $diag.status)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_STAGE=' + $diag.stage)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_KIND=' + $diag.kind)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_CODE=' + $diag.code)
        Write-Output ('HOSTOPS_BRAIN_BIND_STATE=' + $diag.bind_state)
        Write-Output ('HOSTOPS_BRAIN_LISTENER=' + $diag.listener)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_BOOT_COUNT=' + $diag.boots)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_FAILURE_COUNT=' + $diag.failures)
        Write-Output ('HOSTOPS_BRAIN_P2_WORKER_FIRST50=' + $diag.worker)
        Write-Output ('HOSTOPS_BRAIN_P2_PROGRESSIVE_FIRST50=' + $diag.progressive)
    }
    if ($receipt.operation -ceq 'owner-brain-r2-diagnostic') {
        $path = Join-Path $outbox ('owner-brain-r2-diagnostic-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw 'HOSTOPS_BRAIN_DIAG_MISSING'
        }
        $item = Get-Item -LiteralPath $path -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_BRAIN_DIAG_RECEIPT_INVALID'
        }
        $result = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','observed_utc_epoch','prior_log',
                    'reason','phase','error_kind','source_line','overlay_status','overlay_at','overlay_error','overlay_missing','task','heartbeat','matched','missing','invalid')
        $reasonCode = [string]$result.reason
        if ($result.schema -cne 'TTV-OWNER-BRAIN-R2-DIAG-V1' -or
            $result.nonce -cne $nonce -or
            (@($result.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $result.prior_log -isnot [bool] -or
            ($reasonCode -cnotmatch '^HOLD_[A-Z0-9_]{3,75}$' -and
                $reasonCode -cnotin @('NO_PRIOR_BRAIN_INSTALL_LOG',
                                     'FAILED_ROLLED_BACK','INSTALL_SUCCEEDED_IN_LOG',
                                     'UNCLASSIFIED_PRIVATE_FAILURE')) -or
            $result.phase -cnotin @('NOT_OBSERVED','BEFORE_PREFLIGHT',
                                      'PREFLIGHT_COMPLETE','BACKUP_CREATED') -or
            $result.error_kind -cnotin @('NONE','PS_MISSING_PROPERTY',
                'PS_COMMAND_NOT_FOUND','PS_PARSE','PS_ARGUMENT',
                'FILE_NOT_FOUND','PS_RUNTIME','OTHER_PRIVATE_EXCEPTION') -or
            ($result.source_line -isnot [int] -and $result.source_line -isnot [long]) -or
            $result.source_line -lt 0 -or $result.source_line -gt 999 -or
            $result.overlay_status -cnotin @('PASS','FAIL','NO_PYTHON_RESULT',
                'PYTHON_LAUNCH_FAILED') -or
            $result.overlay_at -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.overlay_error -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.overlay_missing -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.task -cnotin @('Running','Ready','Disabled') -or
            $result.heartbeat -cnotin @('FRESH_PID_BOUND','NOT_VERIFIED') -or
            ($result.matched -isnot [int] -and $result.matched -isnot [long]) -or
            ($result.missing -isnot [int] -and $result.missing -isnot [long]) -or
            ($result.invalid -isnot [int] -and $result.invalid -isnot [long])) {
            throw 'HOSTOPS_BRAIN_DIAG_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$result.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $result.matched -lt 0 -or $result.matched -gt 14 -or
            $result.missing -lt 0 -or $result.missing -gt 14 -or
            $result.invalid -lt 0 -or $result.invalid -gt 14 -or
            $result.matched + $result.missing + $result.invalid -gt 14) {
            throw 'HOSTOPS_BRAIN_DIAG_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_BRAIN_R2_PRIOR_LOG=' + [string]$result.prior_log)
        Write-Output ('HOSTOPS_BRAIN_R2_REASON=' + $reasonCode)
        Write-Output ('HOSTOPS_BRAIN_R2_PHASE=' + $result.phase)
        Write-Output ('HOSTOPS_BRAIN_R2_ERROR_KIND=' + $result.error_kind)
        Write-Output ('HOSTOPS_BRAIN_R2_SOURCE_LINE=' + $result.source_line)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_STATUS=' + $result.overlay_status)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_AT=' + $result.overlay_at)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_ERROR=' + $result.overlay_error)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_MISSING=' + $result.overlay_missing)
        Write-Output ('HOSTOPS_BRAIN_R2_TASK=' + $result.task)
        Write-Output ('HOSTOPS_BRAIN_R2_HEARTBEAT=' + $result.heartbeat)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_MATCH=' + $result.matched)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_MISSING=' + $result.missing)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_INVALID=' + $result.invalid)
    }
    if ($receipt.operation -ceq 'owner-brain-neutral-diagnostic') {
        $p = Join-Path $outbox ('owner-neutral-diag-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $p -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'NEUTRAL_DIAG_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-OWNER-NEUTRAL-DIAG-V1' -or $r.nonce -cne $nonce -or
            $r.reason -cnotin @('NO_LOG',
    'UNCLASSIFIED',
    'NOT_FOUND',
    'PINNED_SOURCE_HASH_MISMATCH',
    'PINNED_SOURCE_PATH_INVALID',
    'TRUSTED_SOURCE_BRANCH_DRIFT',
    'NETWORK_FETCH_FAILED',
    'PS_RUNTIME_ERROR',
    'ROLLED_BACK',
    'HOLD_DIRECTORY_INVALID',
    'HOLD_FILE_INVALID',
    'HOLD_OWNER_TASK_IDENTITY_DRIFT',
    'HOLD_PENDING_OWNER_EVENTS',
    'HOLD_OWNER_TASK_STATE_UNKNOWN',
    'HOLD_RESIDUAL_WORKER_SET_UNEXPECTED',
    'HOLD_RESIDUAL_IDENTITY_UNVERIFIED',
    'HOLD_RESIDUAL_TASK_REENABLED',
    'HOLD_RESIDUAL_CHANGED',
    'HOLD_RESIDUAL_NOT_STOPPED',
    'HOLD_INTERACTIVE_OWNER_REQUIRED',
    'HOLD_OWNER_TASK_NOT_RUNNING_OR_READY',
    'HOLD_OWNER_HEARTBEAT_NOT_VERIFIED',
    'HOLD_STOPPED_TASK_RESIDUAL_WORKERS',
    'HOLD_PINNED_DOWNLOAD_HASH_DRIFT',
    'HOLD_INSTALLED_ENTRYPOINT_SHA_DRIFT',
    'HOLD_STAGED_SOURCE_SHA_DRIFT',
    'HOLD_STAGED_OVERLAY_IMPORT_FAILED_OWNER_UNCHANGED',
    'HOLD_BACKUP_HASH_INVALID',
    'HOLD_OWNER_NOT_STOPPED_DURING_APPLY',
    'HOLD_SOURCE_CHANGED_DURING_APPLY',
    'HOLD_NEW_MODULE_PATH_CONFLICT',
    'HOLD_INSTALLED_BASELINE_CHANGED',
    'HOLD_TEMP_COPY_DRIFT',
    'HOLD_POST_REPLACE_HASH_CHANGED',
    'HOLD_OFFLINE_IMPORT_FAILED',
    'HOLD_FRESH_OWNER_NOT_VERIFIED',
    'HOLD_ROLLBACK_NEW_FILE_DRIFT',
    'HOLD_ROLLBACK_BACKUP_DRIFT',
    'HOLD_ROLLBACK_INSTALLED_DRIFT',
    'HOLD_ROLLBACK_ORIGINAL_HASH_CHANGED',
    'HOLD_ROLLBACK_OWNER_HEARTBEAT_FAILED_TASK_HOLD') -or
            $r.prior -cnotin @('NOT_FOUND','OTHER','FAILED_NO_RETRY','SUCCESS') -or
            $r.task -cnotin @('Ready','Disabled','Running','Queued','Unknown') -or
            $r.agy -cnotin @('OLD','NEW','DRIFT','MISSING') -or
            $r.inbox -cnotin @('OLD','NEW','DRIFT','MISSING')) { throw 'NEUTRAL_DIAG_RECEIPT_INVALID' }
        foreach ($f in @('reason','prior','task','agy','inbox')) {
            Write-Output ('HOSTOPS_NEUTRAL_DIAG_' + $f.ToUpperInvariant() + '=' + $r.$f)
        }
    }
    if ($receipt.operation -ceq 'torrserver-autostart-apply') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('ts-autostart-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-TS-AUTOSTART-V1' -or $v.nonce -cne $nonce -or $v.result -cnotin @('HOLD','CONFIGURED','TASK_CREATED_READBACK_HOLD','CONFIGURED_RUNNING_READY','CONFIGURED_RUNTIME_UNVERIFIED')){throw 'TS_AUTOSTART_RECEIPT_INVALID'}
        foreach($key in @('result','phase','error_type')){
            if([string]$v.$key -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'TS_AUTOSTART_ENUM_INVALID'}
            Write-Output ('TS_AUTOSTART_'+$key.ToUpperInvariant()+'='+$v.$key)
        }
        foreach($key in @('hash_match','data_present','task_created','boot','noninteractive','limited','restart','ignore_new','unlimited','hidden','loopback','lan','version','library','processes','error_line')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 100000){throw 'TS_AUTOSTART_COUNT_INVALID'}
            Write-Output ('TS_AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        Write-Output ('TS_AUTOSTART_ERROR_CODE='+[long]$v.error_code)
    }
    if ($receipt.operation -ceq 'owner-autostart-apply') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('autostart-apply-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AUTOSTART-APPLY-V1' -or $v.nonce -cne $nonce -or $v.owner -cnotin @('NOT_APPLIED','APPLIED','HOLD','READBACK_MISMATCH')){throw 'AUTOSTART_APPLY_RECEIPT_INVALID'}
        foreach($key in @('owner','owner_state','error_type')){
            if([string]$v.$key -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'AUTOSTART_APPLY_ENUM_INVALID'}
            Write-Output ('AUTOSTART_APPLY_'+$key.ToUpperInvariant()+'='+$v.$key)
        }
        foreach($key in @('backup','window_hidden','restart','battery_start','battery_run','ignore_new','unlimited','logon','ts_executables','ts_links','ts_config_dirs','ts_unique_link','ts_candidate_dirs','error_line')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt 0 -or [long]$v.$key -gt 65535){throw 'AUTOSTART_APPLY_COUNT_INVALID'}
            Write-Output ('AUTOSTART_APPLY_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
    }
    if ($receipt.operation -ceq 'owner-autostart-audit') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('autostart-audit-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AUTOSTART-AUDIT-V1' -or $v.nonce -cne $nonce){throw 'AUTOSTART_RECEIPT_INVALID'}
        if($v.PSObject.Properties.Name -contains 'error_line'){
            if([long]$v.error_line -lt 0 -or [long]$v.error_line -gt 1000 -or [string]$v.error_type -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'AUTOSTART_ERROR_INVALID'}
            Write-Output ('AUTOSTART_ERROR_LINE='+[long]$v.error_line)
            Write-Output ('AUTOSTART_ERROR_TYPE='+$v.error_type)
            return
        }
        foreach($key in @('owner_count','ts_count','ts_listeners','ts_exe','ts_exe_match','ts_args','ts_workdir','ts_config_arg','ts_user_match','ts_services','ts_service_auto','run_entries','startup_entries','owner_ready','ts_port','owner_elevated','ts_launcher_present')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt 0 -or [long]$v.$key -gt 65535){throw 'AUTOSTART_COUNT_INVALID'}
            Write-Output ('AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        foreach($key in @('ts_last_result','owner_last_result','ts_last_run','owner_last_run','ts_scheduler_log','ts_echo','ts_lan_echo','ts_library','ts_native_pid')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 4294967295L){throw 'AUTOSTART_RESULT_INVALID'}
            Write-Output ('AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        foreach($e in @($v.ts_events)){
            if($null -eq $e){continue}
            if([int]$e.id -notin @(100,101,102,103,107,110,129,200,201,202,203) -or [long]$e.code -lt -2147483648L -or [long]$e.code -gt 4294967295L -or [long]$e.time -lt 0){throw 'AUTOSTART_EVENT_INVALID'}
            Write-Output ('AUTOSTART_TS_EVENT='+[int]$e.id+' CODE='+[long]$e.code+' TIME='+[long]$e.time)
        }
        foreach($kind in @('owner','ts')){
            if($v.($kind+'_count') -ne 1){continue}
            $f=$v.$kind
            foreach($key in @('state','logon_type')){
               if([string]$f.$key -cnotmatch '^[A-Za-z0-9_]{1,40}$'){throw 'AUTOSTART_ENUM_INVALID'}
               Write-Output ('AUTOSTART_'+$kind.ToUpperInvariant()+'_'+$key.ToUpperInvariant()+'='+$f.$key)
            }
            foreach($key in @('logon','boot','triggers','actions','hidden','window_hidden','restart','unlimited','ignore_new','battery_start','battery_run','enabled','start_available')){
               if($f.$key -isnot [ValueType] -or [long]$f.$key -lt 0 -or [long]$f.$key -gt 10000){throw 'AUTOSTART_SETTING_INVALID'}
               Write-Output ('AUTOSTART_'+$kind.ToUpperInvariant()+'_'+$key.ToUpperInvariant()+'='+[long]$f.$key)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-runtime-audit') {
        $auditPath = Join-Path $outbox ('owner-runtime-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $auditPath -PathType Leaf)) {
            throw 'HOSTOPS_OWNER_AUDIT_RECEIPT_MISSING'
        }
        $auditItem = Get-Item -LiteralPath $auditPath -Force
        if ($auditItem.Length -le 0 -or $auditItem.Length -gt 4096 -or
            ($auditItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_AUDIT_RECEIPT_INVALID'
        }
        $audit = Get-Content -LiteralPath $auditPath -Raw -Encoding UTF8 |
            ConvertFrom-Json
        $names = @(
            'owner_p3_p4_entrypoint.py',
            'owner_p3_p4_runtime.py',
            'p3_signed_signal_to_owner.py',
            'owner_session_bridge.py',
            'automatic_vietsub_flow.py',
            'brain_english_inbox.py',
            'owner_r2_progressive_registry.py',
            'owner_full_flow_snapshot_v4.py',
            'dual_subtitle_catalog.py',
            'p3_p4_shared_https_route_r0.py'
        )
        if (@($audit.PSObject.Properties.Name | Sort-Object) -join ',' -cne
                'heartbeat,inflight_count,modules,nonce,observed_utc_epoch,schema,task_state' -or
            $audit.schema -cne 'TTV-OWNER-RUNTIME-AUDIT-V1' -or
            $audit.nonce -cne $nonce -or
            $audit.task_state -cnotin @('Running','Ready','Disabled','UNKNOWN') -or
            $audit.heartbeat -cnotin @('FRESH_PID_BOUND','NOT_VERIFIED') -or
            ($audit.inflight_count -isnot [int] -and $audit.inflight_count -isnot [long])) {
            throw 'HOSTOPS_OWNER_AUDIT_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$audit.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $audit.inflight_count -lt -1 -or $audit.inflight_count -gt 10000 -or
            (@($audit.modules.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($names | Sort-Object) -join ',')) {
            throw 'HOSTOPS_OWNER_AUDIT_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_OWNER_AUDIT_TASK=' + $audit.task_state)
        Write-Output ('HOSTOPS_OWNER_AUDIT_HEARTBEAT=' + $audit.heartbeat)
        Write-Output ('HOSTOPS_OWNER_AUDIT_INFLIGHT=' + $audit.inflight_count)
        foreach ($name in $names) {
            $value = [string]$audit.modules.$name
            if ($value -cnotmatch '^[0-9a-f]{64}$' -and
                $value -cnotin @('MISSING','INVALID','UNREADABLE')) {
                throw 'HOSTOPS_OWNER_AUDIT_MODULE_RESULT_INVALID'
            }
            $key = ($name.Replace('.','_')).ToUpperInvariant()
            Write-Output ("HOSTOPS_OWNER_AUDIT_$key=$value")
        }
    }
    if ($receipt.operation -ceq 'agy-website-srt-diagnostic') {
        $summaryFile = Join-Path $outbox ('agy-website-diag-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $summaryFile -PathType Leaf)) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_SUMMARY_MISSING'
        }
        $summaryItem = Get-Item -LiteralPath $summaryFile -Force
        if ($summaryItem.Length -le 0 -or $summaryItem.Length -gt 1024 -or
            ($summaryItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_SUMMARY_INVALID'
        }
        $summary = Get-Content -LiteralPath $summaryFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','prior','owner_log','error','agy_output',
                    'srt','bytes','cues','sha_match')
        $allowedErrors = @('UNDETERMINED','OWNER_OPS_OPERATION_EXIT',
            'OWNER_OPS_PINNED_SOURCE_FAILURE',
            'AGY_WEBSITE_SMOKE_CLI_NOT_AVAILABLE',
            'AGY_WEBSITE_SMOKE_NOT_STARTED','AGY_WEBSITE_SMOKE_TIMEOUT',
            'AGY_WEBSITE_SMOKE_COMMAND_FAILED',
            'AGY_WEBSITE_SMOKE_SRT_NOT_SAVED',
            'AGY_WEBSITE_SMOKE_SRT_SIZE_INVALID',
            'AGY_WEBSITE_SMOKE_NOT_SRT','AGY_WEBSITE_SMOKE_DIFFERENT_BYTES')
        if ($summary.schema -cne 'TTV-AGY-WEBSITE-DIAG-V1' -or
            $summary.nonce -cne $nonce -or
            (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $summary.prior -cnotin @('NOT_FOUND','FAILED_NO_RETRY','OTHER') -or
            $summary.owner_log -cnotin @('FOUND','NOT_FOUND') -or
            $summary.error -cnotin $allowedErrors -or
            $summary.agy_output -cnotin @('PRESENT','EMPTY','NOT_FOUND') -or
            $summary.srt -cnotin @('NOT_FOUND','EXACT_VALID_SRT',
                'VALID_DIFFERENT_HASH','INVALID_SRT','INVALID_SIZE_OR_LINK') -or
            $summary.sha_match -cnotin @('UNKNOWN','YES','NO') -or
            $summary.bytes -isnot [ValueType] -or
            [int]$summary.bytes -lt 0 -or [int]$summary.bytes -gt 2000000 -or
            $summary.cues -isnot [ValueType] -or
            [int]$summary.cues -lt 0 -or [int]$summary.cues -gt 50000) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_CONTRACT_INVALID'
        }
        foreach ($field in @('prior','owner_log','error','agy_output',
                             'srt','bytes','cues','sha_match')) {
            $value = [string]$summary.PSObject.Properties[$field].Value
            Write-Output ('AGY_WEBSITE_DIAG_' + $field.ToUpperInvariant() + '=' + $value)
        }
    }
    if ($receipt.operation -ceq 'owner-ef-r04a-offline') {
        $f=Join-Path $outbox ('ef-r04a-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','initial_count','initial_batches','extension_count','total_translated','mock_calls','unique_ordinals','first_batch','last_batch','timeline_match','reopen_no_calls','segment_complete','film_complete','p4_applied','p4_duplicate_noop','changed_source_rejected','elapsed_ms','real_provider_calls','media_http_requests')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04A-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.real_provider_calls -ne 0 -or $v.media_http_requests -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04A_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04b-offline') {
        $f=Join-Path $outbox ('ef-r04b-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','initial_count','initial_batches','extension_count','total_translated','mock_calls','unique_ordinals','first_batch','last_batch','timeline_match','reopen_no_calls','segment_complete','film_complete','p4_applied','p4_duplicate_noop','changed_source_rejected','elapsed_ms','real_provider_calls','media_http_requests','stable_identity','overlap_reused','overlap_conflict_rejected','receiver_source_rejected','off_preserved','p4_reopen','legacy_full_srt_pass','legacy_mock_calls')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04B-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.real_provider_calls -ne 0 -or $v.media_http_requests -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04B_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04c-live') {
        $f=Join-Path $outbox ('ef-r04c-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','total_translated','committed_batches','existing_batches','new_committed_batches','new_provider_success_batches','ms_50','ms_120','ms_200','elapsed_ms','last_end_ms','segment_complete','film_complete','timeline_match','nonempty','over_17cps','over_42chars','over_2lines','unchanged_text','nonascii_letter_cues','max_cps_x100','mean_cps_x100','output_saved','media_http_requests','tv_publish')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04C-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.media_http_requests -ne 0 -or $v.tv_publish -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200 -or $v.new_provider_success_batches -gt 3 -or $v.committed_batches -gt 3){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04C_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04d-offline') {
        $f=Join-Path $outbox ('ef-r04d-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','qa_status')
        $nums=@('checkpoint_count','forbidden_calls','replayed_batches','replayed_segments','replay_50_ms','replay_120_ms','replay_200_ms','replay_ms','recovered_cues','merged_bytes_match','live_50_ms','live_120_ms','live_200_ms','qa_flagged','qa_speed','qa_line_long','qa_many_lines','qa_non_nfc','qa_mojibake','qa_whitespace','mean_cps_x100','max_cps_x100','unchanged_text','qa_first50','qa_next70','qa_last80','originals_unchanged','original_files','elapsed_ms','plan_10_chars','plan_10_span_ms','plan_10_batches','plan_20_chars','plan_20_span_ms','plan_20_batches','plan_30_chars','plan_30_span_ms','plan_30_batches','plan_50_chars','plan_50_span_ms','plan_50_batches')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04D-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.forbidden_calls -ne 0 -or $v.recovered_cues -gt 200 -or $v.replayed_batches -gt 3 -or $v.qa_flagged -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04D_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r03-readonly') {
        $f=Join-Path $outbox ('ef-r03-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R03_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','identity','ffmpeg','ffprobe','fixture','track_choice','sub_langs','ffp_state','method','cue_cache','indexed_state','target_kind','checkpoint_state')
        $nums=@('fixture_cues','fixture_bytes','fixture_size','fixture_ms','live_cues','first_ms','fifty_ms','one20_ms','live_ms','live_bytes','requests','clusters','piece_bytes','piece_addresses','readers_before','readers_after','torrent_data_delta','loaded_before','loaded_after','en_tracks','en_utf8_tracks','en_text_other','en_forced','en_eligible','en_default','sub_tracks','sub_utf8','sub_other_text','sub_bitmap','sub_unknown_lang','sub_default_lang','en_name_only','ffp_sub_tracks','ffp_en_tracks','ffp_en_text','ffp_en_bitmap','indexed_a','indexed_b','index_entries_a','index_entries_b','cluster_first_ms','cluster_last_ms','cluster_complete_ms','track_a_cues','track_b_cues','track_a_first_ms','track_a_50_ms','track_a_120_ms','track_b_first_ms','track_b_50_ms','track_b_120_ms','track_a_first_pts_ms','track_b_first_pts_ms','index_payload_bytes','index_requests','fixture_b_cues','cold_pieces','cold_piece_nominal','cold_payload_bytes','warm_payload_bytes','cache_refreshes','window_hits','target_last_pts_ms','target_missing_relative','target_duplicate_points','target_unique_index_points','index_first_ms','resume_loaded','resume_new','resume_saved','resume_active_ms','resume_first_ms','resume_50_ms','resume_120_ms','resume_next_index','sparse_total','sparse_prefix','sparse_holes','sparse_skipped','sparse_last_ordinal','sparse_first_missing','sparse_ready_50','sparse_ready_120','sparse_first_capture_ms','map_points','map_warm','map_partial','map_missing','map_unknown','map_first_ms','map_last_ms','map_runs','map_longest','map_longest_start_ms','map_longest_end_ms','map_first120_warm','map_reader_piece','map_reader_start','map_reader_end','map_reader_before_ms','map_reader_after_ms','map_reader_near_warm','map_snapshot_ms','map_attempted','map_capture_first_ms','map_capture_last_ms','map_saved_longest','map_saved_start_ms','map_saved_end_ms','map_ready_region50','map_ready_region120')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R03-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R03_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R03_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000000){throw 'EF_R03_METRIC_INVALID'}}
        if($v.live_cues -gt 1400 -or $v.requests -gt 300 -or $v.live_bytes -gt 16777216 -or $v.cold_pieces -ne 0 -or $v.cold_payload_bytes -ne 0 -or $v.resume_saved -gt 1400 -or $v.resume_loaded -gt $v.resume_saved -or $v.sparse_total -gt 1400 -or $v.resume_new -gt 120 -or $v.map_points -gt 1400 -or $v.sparse_prefix -gt $v.sparse_total -or $v.sparse_ready_50 -ne [int]($v.sparse_prefix -ge 50) -or $v.sparse_ready_120 -ne [int]($v.sparse_prefix -ge 120)){throw 'EF_R03_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R03_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ts-ebml-owner-readonly') {
        $summaryFile = Join-Path $outbox ('owner-ebml-cues-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $summaryFile -PathType Leaf)) {
            throw 'HOSTOPS_OWNER_EBML_SUMMARY_MISSING'
        }
        $summaryItem = Get-Item -LiteralPath $summaryFile -Force
        if ($summaryItem.Length -le 0 -or $summaryItem.Length -gt 512 -or
            ($summaryItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_EBML_SUMMARY_INVALID'
        }
        $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
        $metrics = @('state','identity','en_ffp','en_mkv','cues_indexed',
                     'cues_relative','cues_verified','bytes','requests','ms','first_ten_ms')
        $expected = @('schema','nonce') + $metrics
        if ($row.schema -cne 'TTV-OWNER-EBML-CUES-V1' -or
            $row.nonce -cne $nonce -or
            (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($expected | Sort-Object) -join ',') -or
            [string]$row.state -cnotmatch '^[A-Z0-9_]{3,50}$' -or
            $row.identity -cnotin @('UNVERIFIED','OWNER_EVENT_MATCH')) {
            throw 'HOSTOPS_OWNER_EBML_FIELDS_INVALID'
        }
        $maxima = @{en_ffp=128;en_mkv=128;cues_indexed=30000;
                    cues_relative=30000;cues_verified=120;bytes=8388608;
                    requests=300;ms=160000;first_ten_ms=160000}
        foreach ($field in @($metrics | Where-Object { $_ -notin @('state','identity') })) {
            if ($row.$field -isnot [ValueType] -or
                [long]$row.$field -lt 0 -or [long]$row.$field -gt $maxima[$field]) {
                throw 'HOSTOPS_OWNER_EBML_COUNTER_INVALID'
            }
        }
        foreach ($field in $metrics) {
            Write-Output ('HOSTOPS_OWNER_EBML_' + $field.ToUpperInvariant() + '=' + $row.$field)
        }
        Write-Output 'HOSTOPS_OWNER_EBML_READONLY_PASS'
    }
    if ($receipt.operation -ceq 'owner-ts-en-sidecar-readonly') {
        $summaryFile = Join-Path $outbox 'owner-ts-en-sidecar.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $required = @('schema','nonce','state','metadata','endpoint',
                              'en_tracks','installed_reader','download','cues','byte_count')
                if ($row.schema -ceq 'TTV-OWNER-TS-EN-SIDECAR-V1' -and
                    $row.nonce -ceq $nonce -and
                    (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($required | Sort-Object) -join ',') -and
                    [string]$row.state -cmatch '^[A-Z0-9_]{3,70}$' -and
                    $row.metadata -cin @('NOT_RUN','MATCH','MISMATCH','UNAVAILABLE') -and
                    [string]$row.endpoint -cmatch '^[A-Z0-9_]{3,35}$' -and
                    $row.installed_reader -cin @('NOT_RUN','MISSING','FAILED','PRESENT') -and
                    $row.download -cin @('NOT_RUN','FAILED','VALID_SRT') -and
                    $row.en_tracks -is [ValueType] -and [int]$row.en_tracks -ge 0 -and
                    [int]$row.en_tracks -le 64 -and
                    $row.cues -is [ValueType] -and [int]$row.cues -ge 0 -and
                    [int]$row.cues -le 30000 -and
                    $row.byte_count -is [ValueType] -and [int]$row.byte_count -ge 0 -and
                    [int]$row.byte_count -le 262144) {
                    foreach ($field in @('state','metadata','endpoint','en_tracks',
                               'installed_reader','download','cues','byte_count')) {
                        Write-Output ('HOSTOPS_TS_EN_' + $field.ToUpperInvariant() +
                                      '=' + $row.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-ts-embedded-en-readonly') {
        $summaryFile = Join-Path $outbox 'owner-ts-embedded-en.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $required = @('schema','nonce','state','metadata','ffp','en_text',
                              'en_bitmap','unlabeled_text','other_subs','elapsed_ms','ffmpeg',
                              'en_default','track_choice','prefix_result','prefix_cues',
                              'prefix_elapsed_ms','prefix_bytes','en_forced',
                              'play_status','play_elapsed_ms','play_bytes',
                              'prefix_error','prefix_exit','prefix_progress_s')
                if ($row.schema -ceq 'TTV-OWNER-EMBEDDED-EN-V1' -and
                    $row.nonce -ceq $nonce -and
                    (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($required | Sort-Object) -join ',') -and
                    [string]$row.state -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $row.metadata -cin @('NOT_RUN','MATCH') -and
                    [string]$row.ffp -cmatch '^[A-Z0-9_]{3,30}$' -and
                    $row.ffmpeg -cin @('NOT_CHECKED','AVAILABLE','MISSING') -and
                    $row.track_choice -cin @('NOT_RUN','UNIQUE_DEFAULT','UNIQUE_NONFORCED','SAMPLE_ONLY') -and
                    [string]$row.play_status -cmatch '^(NOT_RUN|HTTP_[0-9]{3}|HTTP_OTHER|READ_TIMEOUT|UNAVAILABLE)$' -and
                    $row.prefix_error -cin @('NONE','HTTP_AUTH','HTTP_NOT_FOUND','TIMEOUT',
                                            'STREAM_MAP_INVALID','INVALID_MEDIA','CONNECTION_REFUSED',
                                            'INPUT_OPEN_FAILED','OTHER_FFMPEG_ERROR') -and
                    $row.prefix_exit -cin @('NOT_RUN','KILLED_AT_LIMIT','ZERO','NONZERO') -and
                    $row.prefix_result -cin @('NOT_RUN','FFMPEG_LAUNCH_FAILED',
                                               'CUES_120_REACHED','PARTIAL_CUES',
                                               'NO_CUES_BEFORE_DEADLINE','OUTPUT_CAP_REACHED') -and
                    $row.en_text -is [ValueType] -and [int]$row.en_text -ge 0 -and
                    [int]$row.en_text -le 128 -and
                    $row.en_bitmap -is [ValueType] -and [int]$row.en_bitmap -ge 0 -and
                    [int]$row.en_bitmap -le 128 -and
                    $row.unlabeled_text -is [ValueType] -and [int]$row.unlabeled_text -ge 0 -and
                    [int]$row.unlabeled_text -le 128 -and
                    $row.other_subs -is [ValueType] -and [int]$row.other_subs -ge 0 -and
                    [int]$row.other_subs -le 128 -and
                    $row.elapsed_ms -is [ValueType] -and [int]$row.elapsed_ms -ge 0 -and
                    [int]$row.elapsed_ms -le 120000 -and
                    $row.en_default -is [ValueType] -and [int]$row.en_default -ge 0 -and
                    [int]$row.en_default -le 128 -and
                    $row.prefix_cues -is [ValueType] -and [int]$row.prefix_cues -ge 0 -and
                    [int]$row.prefix_cues -le 120 -and
                    $row.prefix_elapsed_ms -is [ValueType] -and [int]$row.prefix_elapsed_ms -ge 0 -and
                    [int]$row.prefix_elapsed_ms -le 120000 -and
                    $row.prefix_bytes -is [ValueType] -and [int]$row.prefix_bytes -ge 0 -and
                    [int]$row.prefix_bytes -le 262144 -and
                    $row.en_forced -is [ValueType] -and [int]$row.en_forced -ge 0 -and
                    [int]$row.en_forced -le 128 -and
                    $row.play_elapsed_ms -is [ValueType] -and [int]$row.play_elapsed_ms -ge 0 -and
                    [int]$row.play_elapsed_ms -le 120000 -and
                    $row.play_bytes -is [ValueType] -and [int]$row.play_bytes -ge 0 -and
                    [int]$row.play_bytes -le 1048576 -and
                    $row.prefix_progress_s -is [ValueType] -and [int]$row.prefix_progress_s -ge 0 -and
                    [int]$row.prefix_progress_s -le 86400) {
                    foreach ($field in @('state','metadata','ffp','en_text',
                                         'en_bitmap','unlabeled_text','other_subs',
                                         'elapsed_ms','ffmpeg','en_default',
                                         'track_choice','prefix_result','prefix_cues',
                                         'prefix_elapsed_ms','prefix_bytes','en_forced',
                                         'play_status','play_elapsed_ms',
                                         'play_bytes','prefix_error','prefix_exit','prefix_progress_s')) {
                        Write-Output ('HOSTOPS_EMBEDDED_' + $field.ToUpperInvariant() +
                                      '=' + $row.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-en406-recovery-diagnostic') {
        $summaryFile = Join-Path $outbox 'en406-recovery-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','quarantine','restore','task','marker','p2')
                $causes = @('RECEIPT_NOT_UNIQUE','PRIVATE_LOG_MISSING','PRIVATE_LOG_INVALID',
                    'UNCLASSIFIED_PRIVATE_ERROR','MARKER_ARCHIVED_THEN_FAILED',
                    'TASK_DISABLED_MARKER_ORIGINAL','INTERACTIVE_OWNER_REQUIRED',
                    'ROOT_MISSING','ROOT_REPARSE_POINT','OWNER_TASK_IDENTITY_DRIFT',
                    'OWNER_TASK_NOT_RUNNING','PENDING_OWNER_EVENT',
                    'P2_UNKNOWN_OR_ACTIVE_EFFECT','MARKER_NOT_UNIQUE','FILE_MISSING',
                    'FILE_UNTRUSTED','MARKER_CONTENT_CHANGED','BLOCKED_EVENT_NOT_FOUND',
                    'BLOCKED_EVENT_NOT_RECENT','MULTIPLE_RECENT_BLOCKED_EVENTS',
                    'LATEST_BLOCKED_EVENT_NOT_BOUND','OWNER_EVENT_CLAIM_INVALID',
                    'MARKER_NEWER_THAN_EVENT','CURRENT_AI_EN_ALREADY_CACHED',
                    'CURRENT_LEGACY_EN_ALREADY_CACHED','CURRENT_FAILURE_TRACE_NOT_PROVEN',
                    'HEALTH_NOT_READABLE','UNEXPECTED_WORKER_COUNT',
                    'OWNER_WORKER_IDENTITY_UNVERIFIED','WORKERS_STILL_RUNNING',
                    'PREMOVE_CLAIM_DRIFT','ARCHIVED_BYTES_MISMATCH',
                    'RESTART_NEW_OWNER_NOT_VERIFIED','OWNER_INTERACTIVE_REQUIRED',
                    'OWNER_INSTALL_ROOT_INVALID','POST_QUARANTINE_TASK_NOT_DISABLED',
                    'OWNER_WORKERS_PRESENT','P2_STATE_MISSING',
                    'EXACT_B11_ARCHIVE_NOT_VERIFIED','REPARSE_PATH',
                    'B11_NO_RETRY_LEDGER_INVALID','P2_INFLIGHT_OR_ACTIVE_LOCK',
                    'PREVIOUS_HEALTH_UNREADABLE','INSTALLED_SOURCE_DRIFT',
                    'SOURCE_HASH_MISMATCH','POST_QUARANTINE_CONCURRENCY_DRIFT',
                    'BACKUP_HASH_MISMATCH','INSTALLED_HASH_MISMATCH',
                    'OFFLINE_IMPORT_FAILED','FRESH_OWNER_HEALTH_NOT_VERIFIED',
                    'POST_RESTART_SOURCE_HASH_DRIFT')
                if ($summary.schema -ceq 'TTV-OWNER-EN406-RECOVERY-DIAG-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($fields | Sort-Object) -join ',') -and
                    $summary.quarantine -cin $causes -and
                    $summary.restore -cin $causes -and
                    $summary.task -cin @('Running','Ready','Disabled','OTHER') -and
                    $summary.marker -cin @('UNKNOWN','ONE_ARCHIVED_NONE_ACTIVE',
                        'ONE_ACTIVE_NONE_ARCHIVED','MULTIPLE_ACTIVE','NO_MARKER_SEEN',
                        'MIXED_MARKER_STATE') -and
                    $summary.p2 -cin @('UNKNOWN','CLEAR','BUSY_OR_UNCERTAIN')) {
                    Write-Output ('HOSTOPS_EN406_DIAG_QUARANTINE=' + $summary.quarantine)
                    Write-Output ('HOSTOPS_EN406_DIAG_RESTORE=' + $summary.restore)
                    Write-Output ('HOSTOPS_EN406_DIAG_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_EN406_DIAG_MARKER=' + $summary.marker)
                    Write-Output ('HOSTOPS_EN406_DIAG_P2=' + $summary.p2)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-title178-diagnostic') {
        # Strictly bounded Owner-produced enum. Never print private log text.
        $summaryFile = Join-Path $outbox 'title178-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                if ($summary.schema -ceq 'TTV-OWNER-TITLE178-DIAG-V4' -and
                    $summary.nonce -ceq $nonce -and
                    $summary.code -cmatch '^[A-Z0-9_]{3,80}$' -and
                    $summary.primary -cmatch '^[A-Z0-9_]{3,80}$' -and
                    [int]$summary.new_count -ge 0 -and [int]$summary.new_count -le 6 -and
                    $summary.backup -cin @('NOT_PROVEN','ORIGINAL_SIX_MATCH','BACKUP_DIFFERS') -and
                    $summary.task -cin @('UNKNOWN','RUNNING','READY','NOT_RUNNING') -and
                    $summary.health -cin @('NOT_VERIFIED','READY_FRESH','READY_STALE') -and
                    $summary.import_issue -cmatch '^[A-Z0-9_]{3,90}$' -and
                    $summary.health_identity -cin @('NOT_VERIFIED','PID_NOT_FOUND',
                        'CMDLINE_MISMATCH','PID_SID_MATCH','PID_SID_MISMATCH')) {
                    Write-Output ('HOSTOPS_OWNER_TITLE178_DIAG=' + $summary.code)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_PRIMARY=' + $summary.primary)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_NEW_MODULES=' + [int]$summary.new_count + '/6')
                    Write-Output ('HOSTOPS_OWNER_TITLE178_BACKUP=' + $summary.backup)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_HEALTH=' + $summary.health)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_IMPORT_ISSUE=' + $summary.import_issue)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_HEALTH_IDENTITY=' + $summary.health_identity)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-source-trace-readonly') {
        $summaryFile = Join-Path $outbox 'source-trace.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','scope','title_source','search',
                    'route','download','cached','en_source','p2_outcome','p4_reject')
                $safeP4Rejects = @('NOT_OBSERVED','OTHER','UNCLASSIFIED',
                    'P4_ACTIVATE_SCHEMA_INVALID','P4_ACTIVATE_AUTH_INVALID',
                    'P4_ACTIVATE_REPLAY','P4_TOO_MANY_SESSIONS',
                    'P4_ASSUMED_SOURCE_MISSING','P4_PROGRESSIVE_FEED_BIND_FAILED',
                    'P4_READY_FEED_PUBLISH_FAILED','P4_TRANSLATION_START_FAILED',
                    'P3_READY_NO_CURRENT_ACCEPTED_SOURCE',
                    'P3_READY_CURRENT_MEDIA_OR_CONSENT_CHANGED',
                    'P3_READY_PRIVATE_SOURCE_NOT_READY',
                    'P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ROLLING_TV_SESSION_CHANGED',
                    'P4_ROLLING_CHECKPOINT_INVALID','P4_ROLLING_CHECKPOINT_NOT_VERIFIED',
                    'P4_ROLLING_CHECKPOINT_HASH_CHANGED','P4_ROLLING_CHECKPOINT_GAP',
                    'P4_ROLLING_SOURCE_NOT_VERIFIED','P4_ROLLING_SOURCE_RECEIPT_INVALID',
                    'P4_ROLLING_SOURCE_INDEX_INVALID','P4_ROLLING_ABANDONED_JOB_HOLD',
                    'P4_ROLLING_SOURCE_CHANGED','P4_ROLLING_REVISION_IDENTITY_INVALID')
                if ($summary.schema -ceq 'TTV-OWNER-SOURCE-TRACE-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','CURRENT_OWNER_REQUEST',
                        'SESSION_NOT_IN_TAIL','OWNER_HEALTH_UNVERIFIED') -and
                    $summary.title_source -cin @('NOT_OBSERVED','TORRENT_ALIAS','VIDEO_FILENAME') -and
                    $summary.search -cin @('NOT_OBSERVED','NO_TITLE','ROUTE_EVALUATED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.download -cin @('YES','NO') -and
                    $summary.cached -cin @('YES','NO') -and
                    $summary.en_source -cin @('NOT_OBSERVED','LOCAL_DIRECT',
                        'TORRENT_SIDECAR','CACHED') -and
                    $summary.p2_outcome -cin @('NOT_OBSERVED','VI_READY',
                        'VIETSUB_READY','REVIEW_REQUIRED') -and
                    $summary.p4_reject -cin $safeP4Rejects) {
                    Write-Output ('HOSTOPS_OWNER_SOURCE_SCOPE=' + $summary.scope)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_TITLE=' + $summary.title_source)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_SEARCH=' + $summary.search)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_ROUTE=' + $summary.route)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_DOWNLOAD=' + $summary.download)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_CACHED=' + $summary.cached)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_EN_SOURCE=' + $summary.en_source)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_P2_OUTCOME=' + $summary.p2_outcome)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_P4_REJECT=' + $summary.p4_reject)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-live-candidates-readonly') {
        $summaryFile = Join-Path $outbox 'live-candidates.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','scope','p3','route','reason',
                    'vi_rows','vi_ranked','vi_confident','en_rows','en_total',
                    'en_ranked','en_confident','en_top_score','en_top_confident',
                    'en_top_source','en_top_year','en_top_group',
                    'en_top_resolution','en_top_codec','download','cached','p2','p4')
                $countFields = @('vi_rows','vi_ranked','vi_confident',
                    'en_rows','en_total','en_ranked','en_confident','en_top_score')
                $matchFields = @('en_top_source','en_top_year','en_top_group',
                    'en_top_resolution','en_top_codec')
                $valid = $summary.schema -ceq 'TTV-OWNER-P2-LIVE-CANDIDATES-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','PRIVATE_LOG_UNAVAILABLE',
                        'OWNER_HEALTH_NOT_FRESH','SESSION_NOT_IN_TAIL',
                        'NO_DISPATCH_SINCE_RESTART','CURRENT_OWNER_SESSION','LOCAL_READ_ERROR') -and
                    $summary.p3 -cin @('NOT_OBSERVED','DISPATCHED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.reason -cin @('NOT_OBSERVED','CONFIDENT_VI_RELEASE',
                        'CONFIDENT_EN_RELEASE','EN_COVERAGE_INCOMPLETE',
                        'NO_CONFIDENT_UNAMBIGUOUS_RELEASE','NO_RANKABLE_SUBTITLES',
                        'VI_COVERAGE_INCOMPLETE') -and
                    $summary.en_top_confident -cin @('NOT_OBSERVED','YES','NO') -and
                    $summary.download -cin @('YES','NO') -and
                    $summary.cached -cin @('YES','NO') -and
                    $summary.p2 -cin @('NOT_OBSERVED','CLAIMED','BLOCKED',
                        'VI_READY','VIETSUB_READY','REVIEW_REQUIRED') -and
                    $summary.p4 -cin @('NOT_OBSERVED','REVISION_READY')
                foreach ($field in $matchFields) {
                    if ($summary.$field -cnotin @('NOT_OBSERVED','MATCH',
                            'MISSING','CONFLICT')) { $valid = $false }
                }
                foreach ($field in $countFields) {
                    if ($summary.$field -isnot [ValueType] -or
                        [int]$summary.$field -lt -1 -or
                        [int]$summary.$field -gt 10000000) { $valid = $false }
                }
                if ($valid) {
                    foreach ($field in @('scope','p3','route','reason')) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                    foreach ($field in $countFields) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + [int]$summary.$field)
                    }
                    foreach ($field in (@('en_top_confident') + $matchFields +
                        @('download','cached','p2','p4'))) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                } else { throw 'HOSTOPS_LIVE_CANDIDATE_RECEIPT_INVALID' }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-installed-hashes-readonly') {
        $summaryFile = Join-Path $outbox 'p2-baseline.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','opensubtitles','owner_bridge','p4_registry','owner')
                if ($summary.schema -cne 'TTV-P2-BASELINE-HASH-V1' -or
                    $summary.nonce -cne $nonce -or
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                        (@($fields | Sort-Object) -join ',') -or
                    $summary.opensubtitles -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.owner_bridge -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.p4_registry -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.owner -cnotin @('NOT_OBSERVED','RUNNING','READY','OTHER')) {
                    throw 'HOSTOPS_P2_BASELINE_INVALID'
                }
                Write-Output ('HOSTOPS_P2_BASELINE_OPENSUBTITLES=' + $summary.opensubtitles)
                Write-Output ('HOSTOPS_P2_BASELINE_OWNER_BRIDGE=' + $summary.owner_bridge)
                Write-Output ('HOSTOPS_P2_BASELINE_P4_REGISTRY=' + $summary.p4_registry)
                Write-Output ('HOSTOPS_P2_BASELINE_OWNER=' + $summary.owner)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-block-trace-readonly') {
        $summaryFile = Join-Path $outbox 'block-trace.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','scope','p3','route','claimed',
                    'blocked','reason','exception_type','exception_code',
                    'fault_site','provider_claim','cache','p4')
                $valid = $summary.schema -ceq 'TTV-OWNER-P2-BLOCK-TRACE-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($fields | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','LOG_UNAVAILABLE','HEALTH_STALE',
                        'SESSION_NOT_IN_TAIL','NO_DISPATCH','CURRENT_OWNER_SESSION','LOCAL_READ_ERROR') -and
                    $summary.p3 -cin @('NOT_OBSERVED','DISPATCHED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.claimed -cin @('YES','NO') -and
                    $summary.blocked -cin @('YES','NO') -and
                    $summary.provider_claim -cin @('YES','NO') -and
                    $summary.cache -cin @('YES','NO') -and
                    $summary.p4 -cin @('NOT_OBSERVED','REVISION_READY','P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_AUTH_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REJECTED_','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REPLAY','P4_ACTIVATE_REJECTED_P4_ACTIVATE_SCHEMA_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATION_REQUEST_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MAP_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MISSING','P4_ACTIVATE_REJECTED_P4_DERIVATION_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_DEVICE_SECRET_INVALID','P4_ACTIVATE_REJECTED_P4_EVENT_CALLBACK_INVALID','P4_ACTIVATE_REJECTED_P4_HTTPS_TLS_CONTEXT_REQUIRED','P4_ACTIVATE_REJECTED_P4_MOCK_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_MOCK_ONE_MEDIA_ONLY','P4_ACTIVATE_REJECTED_P4_MOCK_SOURCE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PAIRED_PORT_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FEED_BIND_FAILED','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FEED_PUBLISH_FAILED','P4_ACTIVATE_REJECTED_P4_REVISION_CURRENT_SOURCE_HOLD','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_200','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_204','P4_ACTIVATE_REJECTED_P4_ROLLING_ABANDONED_JOB_HOLD','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_GAP','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_HASH_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ACTIVATE_REJECTED_P4_ROLLING_REVISION_IDENTITY_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SELECTED_MEDIA_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_INDEX_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_RECEIPT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_TORRSERVER_FILE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_TV_SESSION_CHANGED','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_INVALID','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SESSIONS','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SOURCES','P4_ACTIVATE_REJECTED_P4_TRANSLATION_START_FAILED','P4_ACTIVATE_REJECTED_P4_VARIANT_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_VARIANT_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_VARIANT_UNSUPPORTED','P4_ACTIVATE_REJECTED_P4_VERIFIED_VI_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_UNCLASSIFIED','P4_ACTIVATE_REJECTED_OTHER','P4_REVISION_CURRENT_SOURCE_HOLD') -and
                    $summary.exception_type -cmatch '^(NOT_OBSERVED|OTHER|SubtitleApiError|ValueError|OSError|RuntimeError|FileNotFoundError|TimeoutError)$' -and
                    $summary.exception_code -cmatch '^[A-Z0-9_]{3,100}$' -and
                    $summary.reason -cmatch '^[A-Z0-9_]{3,100}$' -and
                    $summary.fault_site -cmatch '^[a-zA-Z0-9_]{3,80}$'
                if (-not $valid) { throw 'HOSTOPS_BLOCK_TRACE_INVALID' }
                foreach ($field in @('scope','p3','route','claimed','blocked',
                    'reason','exception_type','exception_code','fault_site',
                    'provider_claim','cache','p4')) {
                    Write-Output ('HOSTOPS_BLOCK_TRACE_' +
                        $field.ToUpperInvariant() + '=' + $summary.$field)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-candidate-audit-readonly') {
        $summaryFile = Join-Path $outbox 'candidate-audit.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','state','route','reason','title',
                    'vi_rows','vi_ranked','vi_confident','en_rows','en_ranked',
                    'en_confident','en_total','top_score','top_source','top_year',
                    'top_group','top_resolution','gap')
                if ($summary.schema -ceq 'TTV-OWNER-CANDIDATE-AUDIT-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.state -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $summary.route -cin @('UNKNOWN','VI_READY','EN_TRANSLATE','REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.reason -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $summary.title -cin @('UNKNOWN','TORRENT_ALIAS','FILENAME') -and
                    $summary.top_source -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_year -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_group -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_resolution -cin @('UNKNOWN','MATCH','MISSING','CONFLICT')) {
                    Write-Output ('HOSTOPS_CANDIDATE_STATE=' + $summary.state)
                    Write-Output ('HOSTOPS_CANDIDATE_ROUTE=' + $summary.route)
                    Write-Output ('HOSTOPS_CANDIDATE_REASON=' + $summary.reason)
                    Write-Output ('HOSTOPS_CANDIDATE_TITLE=' + $summary.title)
                    foreach ($field in @('vi_rows','vi_ranked','vi_confident',
                          'en_rows','en_ranked','en_confident','en_total',
                          'top_score','gap')) {
                        if ($summary.$field -is [ValueType] -and
                            [int]$summary.$field -ge -1 -and
                            [int]$summary.$field -le 10000000) {
                            Write-Output ('HOSTOPS_CANDIDATE_' +
                                $field.ToUpperInvariant() + '=' + [int]$summary.$field)
                        }
                    }
                    foreach ($field in @('top_source','top_year','top_group','top_resolution')) {
                        Write-Output ('HOSTOPS_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -cin @('owner-g1-year-fix-install', 'owner-u5-p4-cursor-install', 'owner-p2-selector-178-install',
                                 'owner-p2-coverage-178-install')) {
        $summaryFile = Join-Path $outbox 'selector-install.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','result','installed_modules','owner')
                $moduleCount = if ($receipt.operation -ceq 'owner-u5-p4-cursor-install' -and $manifest.script_sha256 -ceq '39e6a9cb4386d3e60a0b2d4fca8cafb1d0bb78aff2b1ab8a7e21c3a6026fca74') { 3 } elseif ($receipt.operation -cin @('owner-g1-year-fix-install','owner-p2-coverage-178-install')) { 1 } else { 2 }
                $codes = @('PREFLIGHT_PASS_NO_STOP','ALREADY_INSTALLED',
                    'INSTALLED_OWNER_READY','ROLLED_BACK_OWNER_READY',
                    'SELECTOR_PENDING_OWNER_EVENT','SELECTOR_P2_ACTIVE_OR_UNCERTAIN',
                    'SELECTOR_INSTALLED_BASELINE_DRIFT',
                    'SELECTOR_PARTIAL_INSTALL_NEEDS_RECONCILIATION',
                    'SELECTOR_OWNER_TASK_NOT_RUNNABLE',
                    'SELECTOR_READY_TASK_WITHOUT_OWNER',
                    'SELECTOR_READY_OWNER_IDENTITY_DRIFT',
                    'SELECTOR_STAGED_IMPORT_FAILED','SELECTOR_SOURCE_HASH_DRIFT',
                    'SELECTOR_PRESTOP_PREFLIGHT','SELECTOR_PRESTOP_TASK','SELECTOR_PRESTOP_BASELINE',
                    'SELECTOR_PRESTOP_STAGE','SELECTOR_PRESTOP_IMPORT','SELECTOR_PRESTOP_BACKUP')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-INSTALL-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.result -cin $codes -and
                    [int]$summary.installed_modules -in @(0,$moduleCount) -and
                    $summary.owner -cin @('RUNNING_READY','NOT_PROVEN')) {
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_INSTALL=' + $summary.result)
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_MODULES=' + [int]$summary.installed_modules + '/' + $moduleCount)
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_OWNER=' + $summary.owner)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-selector-install-diagnostic') {
        $summaryFile = Join-Path $outbox 'selector-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','flow','matcher','backup','task',
                    'health','p2_busy','failure')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-DIAG-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.flow -cin @('OLD','NEW','MISSING_OR_OTHER') -and
                    $summary.matcher -cin @('OLD','NEW','MISSING_OR_OTHER') -and
                    $summary.backup -cin @('NOT_OBSERVED','INCOMPLETE','ORIGINAL_TWO_MATCH') -and
                    $summary.task -cin @('Running','Ready','Disabled','OTHER') -and
                    $summary.health -cin @('NOT_PROVEN','STALE','READY_PID_SID_MATCH') -and
                    $summary.p2_busy -cin @('YES','NO','UNKNOWN') -and
                    $summary.failure -cin @('NOT_OBSERVED','ROLLBACK_UNCERTAIN',
                        'FAILED_BEFORE_STOP','ROLLED_BACK','FILE_REPLACE_ERROR',
                        'OWNER_FAILURE_UNCLASSIFIED','PRIVATE_LOG_MISSING')) {
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_FLOW=' + $summary.flow)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_MATCHER=' + $summary.matcher)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_BACKUP=' + $summary.backup)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_HEALTH=' + $summary.health)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_P2_BUSY=' + $summary.p2_busy)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_FAILURE=' + $summary.failure)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-selector-task-enable-recovery') {
        $summaryFile = Join-Path $outbox 'selector-recovery.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','task','owner','version')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-RECOVERY-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.task -ceq 'ENABLED' -and
                    $summary.owner -ceq 'PRESERVED_RUNNING_VERIFIED' -and
                    $summary.version -ceq 'OLD_TWO') {
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_TASK=ENABLED'
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_OWNER=PRESERVED_RUNNING_VERIFIED'
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_VERSION=OLD_TWO'
                }
            }
        }
    }
    return
}
# A Teacher wait is only an observation window. Keep the original request/nonce.
if ($manifest.operation -ceq 'agy-native-browser-readout-1124' -and
    $manifest.script_path -cin @('hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1','hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1')) {
    Write-Output ('HOSTOPS_TEACHER_SOURCE=' + $commit)
    Write-Output ('HOSTOPS_TEACHER_NONCE=' + $nonce)
    Write-Output 'HOSTOPS_TEACHER_STATE=PENDING_RECEIPT_NO_RETRY'
    return
}
throw 'HOSTOPS_OWNER_OPS_TIMEOUT_UNKNOWN_EFFECT_NO_RETRY'
){throw 'PR318_TV_APK_UNVERIFIED'}
    $remote=$Matches[1]
    $currentHash=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $currentHash -notmatch '^([a-fA-F0-9]{64})\s'){throw 'PR318_TV_HASH_UNVERIFIED'}
    if($Matches[1].ToLowerInvariant() -cnotin @('78a8ea22dfb679028b24dcab14e66f1e54c99f7de552504dedac2f535986111a',$shas[0].Substring(7))){throw 'PR318_TV_BASELINE_DRIFT'}
    Write-Output 'PR318_STAGE_AND_IDLE_TV_PREFLIGHT_PASS'
}
if($manifest.operation -ceq 'owner-avd18-dialogue-audition'){
    & py -3 -B -m unittest discover -s hostops/laptop-ops -p test_avd18_hash_isolation.py
    if($LASTEXITCODE -ne 0){throw 'AVD18_AUDITION_SOURCE_TEST_FAILED'}
    Write-Output 'AVD18_AUDITION_SOURCE_TEST_PASS'
}
$name = 'TorrentTV-Vietsub-Laptop-HostOps'
$task = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
if ($manifest.operation -ceq 'owner-ts-ebml-range-readonly') {
    # This probe only reads selected-file metadata and bounded byte ranges.
    # This read-only probe never triggers an Owner task or modifies the spool.
    $relative = 'hostops/laptop-ops/operations/owner-ts-ebml-range-readonly.ps1'
    if ($manifest.script_path -cne $relative -or
        $manifest.category -cne 'diagnostics' -or
        $manifest.arguments.Count -ne 0) {
        throw 'EBML_PROBE_MANIFEST_DRIFT'
    }
    $reader = Join-Path $env:GITHUB_WORKSPACE ($relative.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $reader -PathType Leaf)) {
        throw 'EBML_PROBE_READER_MISSING'
    }
    $expectedBlob = (& git rev-parse ('HEAD:' + $relative)).Trim()
    $actualBlob = (& git hash-object --path=$relative $reader).Trim()
    if ($expectedBlob -cnotmatch '^[0-9a-f]{40}$' -or
        $expectedBlob -cne $actualBlob) {
        throw 'EBML_PROBE_SOURCE_DRIFT'
    }
    & $reader
    Write-Output 'HOSTOPS_EBML_DISPATCH_READONLY_PASS'
    return
}
if ($null -eq $task) {
    Write-Output 'HOSTOPS_OWNER_OPS=HOSTOPS_SETUP_REQUIRED'
    throw 'HOSTOPS_OWNER_OPS_NOT_ENROLLED'
}
$owner = Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
function SidOf([string]$id) {
    if ($id -match '^S-\d+(?:-\d+){2,}$') { return $id }
    return ([Security.Principal.NTAccount]::new($id).Translate(
        [Security.Principal.SecurityIdentifier])).Value
}
# Teacher receipt-only observation. This path never triggers, archives or edits a request.
# Scope is the exact approved no-deadline Teacher operation, not all HostOps jobs.
if ($manifest.operation -ceq 'tr-ttv-teacher-receipt-readonly') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        $manifest.script_path -cne 'hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1') {
        throw 'HOSTOPS_TEACHER_RECEIPT_MANIFEST_DRIFT'
    }
    $spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $inbox = Join-Path $spool 'Requests'
    $outbox = Join-Path $spool 'Receipts'
    foreach ($dir in @($inbox,$outbox)) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
            ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_OPS_SPOOL_NOT_ENROLLED'
        }
    }
    $requestFile = Join-Path $inbox 'request.json'
    $receiptFile = Join-Path $outbox 'receipt.json'
    if (-not (Test-Path -LiteralPath $requestFile -PathType Leaf)) { throw 'HOSTOPS_TEACHER_REQUEST_MISSING' }
    $item=Get-Item -LiteralPath $requestFile -Force
    if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'HOSTOPS_TEACHER_REQUEST_INVALID' }
    $request=Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '\A[a-f0-9]{32}\z' -or $request.source_commit -cnotmatch '\A[a-f0-9]{40}\z') { throw 'HOSTOPS_TEACHER_REQUEST_INVALID' }
    # Resolve the original pinned manifest; never act on a different operation.
    $orig = (& git show ($request.source_commit + ':hostops/laptop-ops/manifests/current.json') | Out-String)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($orig)) { throw 'HOSTOPS_TEACHER_SOURCE_NOT_AVAILABLE' }
    $origManifest = $orig | ConvertFrom-Json
    if ($origManifest.operation -cne 'agy-native-browser-readout-1124' -or $origManifest.script_path -cnotin @('hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1','hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1')) { throw 'HOSTOPS_TEACHER_REQUEST_WRONG_OPERATION' }
    Write-Output ('HOSTOPS_TEACHER_SOURCE=' + $request.source_commit)
    Write-Output ('HOSTOPS_TEACHER_NONCE=' + $request.nonce)
    $receipt=$null
    if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
        $item=Get-Item -LiteralPath $receiptFile -Force
        if ($item.Length -gt 0 -and $item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $v=Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($v.schema -ceq 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -and $v.nonce -ceq $request.nonce -and $v.source_commit -ceq $request.source_commit -and $v.operation -ceq $origManifest.operation -and $v.result -cin @('SUCCESS','FAILED_NO_RETRY')) { $receipt=$v }
        }
    }
    if ($null -eq $receipt) {
        if ([string]$task.State -ceq 'Running') { Write-Output 'HOSTOPS_TEACHER_STATE=RUNNING' }
        else { Write-Output 'HOSTOPS_TEACHER_STATE=PENDING_RECEIPT_UNKNOWN_EFFECT_NO_RETRY' }
        return
    }
    Write-Output ('HOSTOPS_TEACHER_STATE=' + $receipt.result)
    $stage=Join-Path $outbox ('odyssey-stage-' + $request.nonce + '.json')
    if (Test-Path -LiteralPath $stage -PathType Leaf) {
        $item=Get-Item -LiteralPath $stage -Force
        if ($item.Length -gt 0 -and $item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $v=Get-Content -LiteralPath $stage -Raw | ConvertFrom-Json
            if ($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $request.nonce -and $v.reason -cmatch '^[A-Z0-9_]{3,90}$') { Write-Output ('HOSTOPS_ODYSSEY_STAGE=' + $v.reason) }
        }
    }
    return
}

# G1 training exact completed receipt only; do not start Owner or Neon again.
if ($manifest.operation -ceq 'owner-g1-neon-training') {
    $spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
    $receipt=Get-Content -LiteralPath (Join-Path $spool 'Receipts\receipt.json') -Raw|ConvertFrom-Json
    if($request.source_commit -cne '849fe1cf88ec8acc2ee5ecce8e6ef32ce1838a71' -or $request.nonce -cnotmatch '^[a-f0-9]{32}$' -or $receipt.nonce -cne $request.nonce -or $receipt.source_commit -cne $request.source_commit -or $receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'G1_TRAINING_READBACK_BINDING'}
    $stage=Join-Path $spool ('Receipts\odyssey-stage-'+$request.nonce+'.json')
    if(Test-Path -LiteralPath $stage -PathType Leaf){
        $v=Get-Content -LiteralPath $stage -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $request.nonce -or $v.reason -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'G1_TRAINING_STAGE_INVALID'}
        Write-Output ('G1_TRAINING_RESULT='+$v.reason)
    }else{Write-Output 'G1_TRAINING_STAGE_MISSING'}
    $file=Join-Path $spool ('Receipts\g21-full-report-'+$request.nonce+'.json')
    if(Test-Path -LiteralPath $file -PathType Leaf){
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'G21_TRAINING_FULL_REPORT_V1' -or $v.nonce -cne $request.nonce -or @($v.lines).Count -gt 100){throw 'G1_TRAINING_REPORT_INVALID'}
        foreach($line in @($v.lines)){
            if($line -isnot [string] -or $line -cnotmatch '^G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}$'){throw 'G1_TRAINING_LINE_INVALID'}
            Write-Output $line
        }
    }else{Write-Output 'G1_TRAINING_REPORT_MISSING'}
    Write-Output 'G1_TRAINING_READBACK_NO_REPLAY'
    return
}

# Receipt-only readback for the exact completed diagnostic. No task start, no spool mutation.
if ($manifest.operation -ceq 'owner-flow3-agy-trace-comparison') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        $manifest.script_path -cne 'hostops/laptop-ops/operations/flow3-agy-trace-comparison.ps1') {
        throw 'TRACE_READBACK_MANIFEST_DRIFT'
    }
    $spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $inbox = Join-Path $spool 'Requests'
    $outbox = Join-Path $spool 'Receipts'
    foreach ($dir in @($inbox,$outbox)) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
            ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_SPOOL_INVALID' }
    }
    $requestFile = Join-Path $inbox 'request.json'
    $receiptFile = Join-Path $outbox 'receipt.json'
    foreach ($file in @($requestFile,$receiptFile)) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw 'TRACE_READBACK_MISSING' }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_INVALID' }
    }
    $request = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    $receipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
        $request.source_commit -cne 'e700afaa121b5a75587037efcf84735c7e858846' -or
        $request.nonce -cnotmatch '^[a-f0-9]{32}$' -or
        $receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $receipt.nonce -cne $request.nonce -or
        $receipt.source_commit -cne $request.source_commit -or $receipt.operation -cne $manifest.operation -or
        $receipt.result -cne 'SUCCESS') { throw 'TRACE_READBACK_RECEIPT_MISMATCH' }
    $stage = Join-Path $outbox ('odyssey-stage-' + $request.nonce + '.json')
    if (-not (Test-Path -LiteralPath $stage -PathType Leaf)) { throw 'TRACE_READBACK_STAGE_MISSING' }
    $item = Get-Item -LiteralPath $stage -Force
    if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'TRACE_READBACK_STAGE_INVALID' }
    $v = Get-Content -LiteralPath $stage -Raw | ConvertFrom-Json
    if ($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $request.nonce -or
        $v.reason -cnotmatch '^FLOW3_TRACE_(?:BEFORE_[LSEO]B[01]S[01]E[01]_AFTER_[LSEO]B[01]S[01]E[01]_SRC[01]|HOLD_[A-Z0-9_]{1,65}|LOCAL_ERROR)$') { throw 'TRACE_READBACK_REASON_INVALID' }
    Write-Output ('HOSTOPS_TRACE_RESULT=' + $v.reason)
    Write-Output 'HOSTOPS_TRACE_RECEIPT_ONLY_NO_REPLAY'
    return
}
# Scoped ADB01 recovery: the previous operation's own terminal stage proved
# it connected the Redmi, but the long-lived daemon left its task running.
# Preserve verified local target + exact request + evidence before retiring only
# that maintenance instance. Never kill the daemon directly or touch OwnerAgent.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-adb-autoreconnect.ps1') {
    $sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
    $rq=Join-Path $sp 'Requests\request.json'
    $hist=Join-Path $sp 'History'
    $old=Get-Content -LiteralPath $rq -Raw|ConvertFrom-Json
    if($old.source_commit -cne '42e8a38fc8032021313c3a431c2236cbe05b247f' -or $old.nonce -cne '19dcaaab9957412ab8f0e2a910a1ddf0'){throw 'ADB01_PRIOR_REQUEST_DRIFT'}
    $st=Get-Content -LiteralPath (Join-Path $sp ('Receipts\odyssey-stage-'+$old.nonce+'.json')) -Raw|ConvertFrom-Json
    if($st.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $st.nonce -cne $old.nonce -or $st.reason -cne 'ADB_RESTORE_CONNECTED_REDMI_VERIFIED'){throw 'ADB01_PRIOR_STAGE_UNVERIFIED'}
    if($task.Description -cne 'TTV_LAPTOP_HOSTOPS_OWNER_INTERACTIVE_ROUTINE_V1' -or (SidOf ([string]$task.Principal.UserId)) -cne (SidOf ([string]$owner.Principal.UserId)) -or [string]$task.Principal.LogonType -ine 'Interactive' -or [string]$task.Principal.RunLevel -ine 'Limited' -or @($task.Actions).Count -ne 1 -or [string]$task.Actions[0].Arguments -cnotmatch '\A-NoLogo -NoProfile -NonInteractive -File "[A-Z]:\\[^"\r\n]*\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1"\z'){throw 'ADB01_TASK_IDENTITY_DRIFT'}
    $seed=Join-Path $hist ('adb01-target-'+$old.nonce+'.json')
    $arch=Join-Path $hist ('request-'+$old.nonce+'.json')
    $unknown=Join-Path $hist ('unknown-effect-'+$old.nonce+'.json')
    if((Test-Path -LiteralPath $arch) -or (Test-Path -LiteralPath $unknown)){throw 'ADB01_PRIOR_ARCHIVE_RECONCILE'}
    if(!(Test-Path -LiteralPath $seed)){
        $listen=@(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue|Select-Object -ExpandProperty OwningProcess -Unique)
        if($listen.Count -ne 1 -or (Get-Process -Id $listen[0]).ProcessName -ine 'adb'){throw 'ADB01_SERVER_NOT_VERIFIED'}
        $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
        $dev=@(& $adb -H 127.0.0.1 -P 5037 devices 2>$null)
        $ready=@($dev|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
        if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1){throw 'ADB01_TARGET_NOT_READY'}
        $endpoint=($ready[0] -split '\s+')[0]
        if($endpoint -cnotmatch '^(?<ip>(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}):5555$'){throw 'ADB01_TARGET_ENDPOINT_UNVERIFIED'}
        foreach($p in @(@('ro.product.model','MiTV-ASTR0'),@('ro.product.device','blueplanet'),@('ro.build.version.sdk','30'))){
            $v=((& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell getprop $p[0] 2>$null)|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $v -cne $p[1]){throw 'ADB01_TARGET_IDENTITY_MISMATCH'}
        }
        $id=((& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell getprop ro.serialno 2>$null)|Out-String).Trim()
        if($LASTEXITCODE -ne 0 -or $id -cnotmatch '^[A-Za-z0-9._-]{4,128}$' -or $id -in @('unknown','00000000')){throw 'ADB01_TARGET_SERIAL_UNVERIFIED'}
        $pkg=@(& $adb -H 127.0.0.1 -P 5037 -s $endpoint shell pm path com.spacesarmat.omp.test 2>$null)
        if($LASTEXITCODE -ne 0 -or @($pkg|Where-Object{$_ -match '^package:'}).Count -ne 1){throw 'ADB01_TARGET_PACKAGE_UNVERIFIED'}
        $bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-ADB01-TARGET-V1';endpoint=$endpoint;identity=$id}|ConvertTo-Json -Compress))
        $fs=[IO.File]::Open($seed,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
    }
    Write-Output 'ADB01_VERIFIED_TARGET_SAVED_PRIVATE'
    if([string]$task.State -ceq 'Running'){
        Stop-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
        for($i=0;$i -lt 15;$i++){Start-Sleep -Seconds 1;$task=Get-ScheduledTask -TaskName $name -TaskPath '\';if([string]$task.State -ceq 'Ready'){break}}
    }
    if([string]$task.State -cne 'Ready'){throw 'ADB01_PRIOR_TASK_NOT_READY'}
    $archiveRequestSha256=(Get-FileHash -LiteralPath $rq -Algorithm SHA256).Hash
    Move-Item -LiteralPath $rq -Destination $arch -ErrorAction Stop
    if((Get-FileHash -LiteralPath $arch -Algorithm SHA256).Hash -cne $archiveRequestSha256){throw 'ADB01_ARCHIVE_HASH_MISMATCH'}
    [IO.File]::WriteAllText($unknown,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit;observed_stage=$st.reason}|ConvertTo-Json -Compress))
    Write-Output 'ADB01_PRIOR_REQUEST_ARCHIVED_NO_REPLAY'
}
if ([string]$task.State -cne 'Ready' -or
    [string]$task.Description -cne 'TTV_LAPTOP_HOSTOPS_OWNER_INTERACTIVE_ROUTINE_V1' -or
    [string]$task.Principal.LogonType -ine 'Interactive' -or
    [string]$task.Principal.RunLevel -ine 'Limited' -or
    [string]$task.Settings.MultipleInstances -ine 'IgnoreNew' -or
    (SidOf ([string]$task.Principal.UserId)) -cne
        (SidOf ([string]$owner.Principal.UserId)) -or
    @($task.Actions).Count -ne 1 -or
    ($null -ne $task.Triggers -and @($task.Triggers).Count -ne 0)) {
    throw 'HOSTOPS_OWNER_OPS_TASK_IDENTITY_DRIFT'
}
$action = @($task.Actions)[0]
if (-not [IO.Path]::GetFileName([string]$action.Execute).Equals(
        'pwsh.exe', [StringComparison]::OrdinalIgnoreCase) -or
    [string]$action.Arguments -cnotmatch
        '\A-NoLogo -NoProfile -NonInteractive -File "[A-Z]:\\[^"\r\n]*\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1"\z') {
    throw 'HOSTOPS_OWNER_OPS_TASK_ACTION_DRIFT'
}

$spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$inbox = Join-Path $spool 'Requests'
$outbox = Join-Path $spool 'Receipts'
foreach ($dir in @($inbox,$outbox)) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container) -or
        ((Get-Item -LiteralPath $dir -Force).Attributes -band
            [IO.FileAttributes]::ReparsePoint)) {
        throw 'HOSTOPS_OWNER_OPS_SPOOL_NOT_ENROLLED'
    }
}
$requestFile = Join-Path $inbox 'request.json'
$receiptFile = Join-Path $outbox 'receipt.json'
$history = Join-Path $spool 'History'
if ($movieIngress) {
    $movieInput = Join-Path $inbox ('agy-movie-' + $movieNonce + '.json')
    if (Test-Path -LiteralPath $movieInput) { throw 'E1_DYNAMIC_PRIOR_DISPATCH_RECONCILE' }
}
# Human-approved recovery of ONE timed-out operation: preserve the original request,
# never fabricate its receipt, and submit only an Owner read-only reconciliation.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-control-recovery-readonly.ps1') {
    if ($manifest.category -cne 'diagnostics' -or $manifest.arguments.Count -ne 0 -or
        [string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {
        throw 'OWNER_CONTROL_RECOVERY_NOT_IDLE'
    }
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
        $old.source_commit -cne '40b23c6556bc4258b69392e6990ba4bca9e16cf3' -or
        $old.nonce -cnotmatch '^[a-f0-9]{32}$') { throw 'OWNER_CONTROL_RECOVERY_WRONG_REQUEST' }
    $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
    if ($last.LastTaskResult -ne 0 -or
        $last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2)) {
        throw 'OWNER_CONTROL_RECOVERY_TASK_RESULT_UNKNOWN'
    }
    if (-not (Test-Path -LiteralPath $history -PathType Container)) {
        New-Item -ItemType Directory -Path $history | Out-Null
    }
    $archive = Join-Path $history ('request-' + $old.nonce + '.json')
    if (Test-Path -LiteralPath $archive) { throw 'OWNER_CONTROL_RECOVERY_ARCHIVE_EXISTS' }
    $archiveHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
    Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $archiveHash) {
        throw 'OWNER_CONTROL_RECOVERY_ARCHIVE_HASH'
    }
    $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
    [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
    Write-Output 'HOSTOPS_OWNER_CONTROL_TIMEOUT_ARCHIVED_NO_REPLAY'
}
# One approved cancellation recovery, scoped to the isolated G2.1 test.
# The old effect is UNKNOWN, not success. Never replay it or modify its receipt.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/g21-skill-workspace-source-update.ps1' -and
    (Test-Path -LiteralPath $requestFile -PathType Leaf)) {
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.source_commit -ceq '2d4de5a37d01b98976114bf15b0f6288495e2edc') {
        if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $old.nonce -cnotmatch '^[a-f0-9]{32}$') {throw 'G21_CANCEL_REQUEST_INVALID'}
        if ([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {throw 'G21_CANCEL_OWNER_NOT_IDLE'}
        $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
        if ($last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2) -or $last.LastTaskResult -eq 267009) {throw 'G21_CANCEL_LAST_RUN_UNVERIFIED'}
        $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.CommandLine -and ([string]$_.CommandLine).IndexOf([string]$old.nonce,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($active.Count) {throw 'G21_CANCEL_OLD_PROCESS_STILL_ACTIVE'}
        Write-Output 'G21_CANCEL_TASK_READY_NO_NONCE_PROCESS_OBSERVED'
        $matching = $false
        if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
            $rr = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rr.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {throw 'G21_CANCEL_RECEIPT_INVALID'}
            $matching = $rr.nonce -ceq $old.nonce -and $rr.source_commit -ceq $old.source_commit
            if (-not $matching) {
                if ($rr.nonce -ceq $old.nonce) {throw 'G21_CANCEL_RECEIPT_CONFLICT'}
                $prior = Join-Path $history ('request-' + $rr.nonce + '.json')
                if (-not (Test-Path -LiteralPath $prior -PathType Leaf)) {throw 'G21_CANCEL_STALE_RECEIPT_UNBOUND'}
                $p = Get-Content -LiteralPath $prior -Raw | ConvertFrom-Json
                if ($p.nonce -cne $rr.nonce -or $p.source_commit -cne $rr.source_commit) {throw 'G21_CANCEL_STALE_RECEIPT_CONFLICT'}
            }
        }
        if (-not $matching) {
            if (-not (Test-Path -LiteralPath $history -PathType Container)) {New-Item -ItemType Directory -Path $history | Out-Null}
            $archive = Join-Path $history ('request-' + $old.nonce + '.json')
            $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
            if ((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath $record)) {throw 'G21_CANCEL_ARCHIVE_CONFLICT'}
            $priorHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
            [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
            Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $priorHash) {throw 'G21_CANCEL_ARCHIVE_HASH'}
            Write-Output 'G21_CANCEL_ARCHIVED_UNKNOWN_NO_REPLAY'
        }
    }
}

# One R04 recovery: preserve exact request and completed LAN stage; do not replay.
# The old effect is UNKNOWN, not success. Never replay it or modify its receipt.
if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/r04-tv-pair-resume.ps1' -and
    (Test-Path -LiteralPath $requestFile -PathType Leaf)) {
    $old = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($old.source_commit -ceq 'a2ec3a7aecea1c7525d18a71c8c4d2a490378013') {
        if ($old.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $old.nonce -cnotmatch '^[a-f0-9]{32}$') {throw 'R04_RECONCILE_REQUEST_INVALID'}
        if ([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -cne 'Ready') {throw 'R04_RECONCILE_OWNER_NOT_IDLE'}
        $last = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
        if ($last.LastRunTime.ToUniversalTime() -lt [DateTimeOffset]::FromUnixTimeSeconds([long]$old.requested_utc_epoch).UtcDateTime.AddSeconds(-2) -or $last.LastTaskResult -eq 267009) {throw 'R04_RECONCILE_LAST_RUN_UNVERIFIED'}
        $expected=[DateTimeOffset]::Parse('2026-12-02T23:40:56Z').ToUnixTimeSeconds()
        if ([Math]::Abs([long]$old.requested_utc_epoch-$expected) -gt 120) {throw 'R04_RECONCILE_WRONG_TIME'}
        $stageFile=Join-Path $outbox ('odyssey-stage-'+$old.nonce+'.json')
        if (!(Test-Path -LiteralPath $stageFile -PathType Leaf)) {throw 'R04_RECONCILE_STAGE_MISSING'}
        $v=Get-Content -LiteralPath $stageFile -Raw|ConvertFrom-Json
        if ($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $old.nonce -or $v.reason -cne 'LAN_REBIND_OWNER_READY_TV_ADB_NOT_READY') {throw 'R04_RECONCILE_STAGE_MISMATCH'}
        $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.CommandLine -and ([string]$_.CommandLine).IndexOf([string]$old.nonce,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($active.Count) {throw 'R04_RECONCILE_OLD_PROCESS_STILL_ACTIVE'}
        Write-Output 'R04_RECONCILE_TASK_READY_NO_NONCE_PROCESS_OBSERVED'
        $matching = $false
        if (Test-Path -LiteralPath $receiptFile -PathType Leaf) {
            $rr = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
            if ($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rr.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {throw 'R04_RECONCILE_RECEIPT_INVALID'}
            $matching = $rr.nonce -ceq $old.nonce -and $rr.source_commit -ceq $old.source_commit
            if (-not $matching) {
                if ($rr.nonce -ceq $old.nonce) {throw 'R04_RECONCILE_RECEIPT_CONFLICT'}
                $prior = Join-Path $history ('request-' + $rr.nonce + '.json')
                if (-not (Test-Path -LiteralPath $prior -PathType Leaf)) {throw 'R04_RECONCILE_STALE_RECEIPT_UNBOUND'}
                $p = Get-Content -LiteralPath $prior -Raw | ConvertFrom-Json
                if ($p.nonce -cne $rr.nonce -or $p.source_commit -cne $rr.source_commit) {throw 'R04_RECONCILE_STALE_RECEIPT_CONFLICT'}
            }
        }
        if (-not $matching) {
            if (-not (Test-Path -LiteralPath $history -PathType Container)) {New-Item -ItemType Directory -Path $history | Out-Null}
            $archive = Join-Path $history ('request-' + $old.nonce + '.json')
            $record = Join-Path $history ('unknown-effect-' + $old.nonce + '.json')
            if ((Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath $record)) {throw 'R04_RECONCILE_ARCHIVE_CONFLICT'}
            $priorHash = (Get-FileHash -LiteralPath $requestFile -Algorithm SHA256).Hash
            [IO.File]::WriteAllText($record,(@{schema='TTV-HOSTOPS-UNKNOWN-EFFECT-V1';nonce=$old.nonce;source_commit=$old.source_commit;state='ARCHIVED_NO_REPLAY';reconciliation_source=$commit}|ConvertTo-Json -Compress))
            Move-Item -LiteralPath $requestFile -Destination $archive -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $priorHash) {throw 'R04_RECONCILE_ARCHIVE_HASH'}
            Write-Output 'R04_RECONCILE_ARCHIVED_UNKNOWN_NO_REPLAY'
        }
    }
}

# Verify both exact prior receipts before sending the Owner request.
function Flow3DualTvRead([string]$requiredHash) {
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'DUAL_TV_ADB'}
    $device=($auth[0] -split '\s+')[0]
    if(((& $adb -s $device shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'DUAL_TV_MODEL'}
    $activity=((& $adb -s $device shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0){throw 'DUAL_TV_ACTIVITY'}
    if(@($activity -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){throw 'DUAL_TV_ACTIVE_PLAYBACK'}
    $paths=@(& $adb -s $device shell pm path com.spacesarmat.omp.test 2>$null|ForEach-Object{([string]$_).Trim()})
    if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'DUAL_TV_PACKAGE'}
    $remote=$Matches[1]
    $hash=((& $adb -s $device shell sha256sum $remote 2>$null)|Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $hash -notmatch '^([a-fA-F0-9]{64})\s' -or $Matches[1].ToLowerInvariant() -cne $requiredHash){throw 'DUAL_TV_INSTALLED_HASH'}
    return $device
}
if($manifest.operation -ceq 'owner-flow3-dual-apply'){
    $oldReceipt=Get-Content -LiteralPath $receiptFile -Raw|ConvertFrom-Json
    $oldRequest=Get-Content -LiteralPath $requestFile -Raw|ConvertFrom-Json
    if($oldReceipt.source_commit -cne '5b7a6f98025474a679e0947c9400f8745efe8216' -or $oldReceipt.operation -cne 'owner-flow3-dual-preflight' -or $oldReceipt.result -cne 'SUCCESS' -or $oldReceipt.nonce -cnotmatch '^[a-f0-9]{32}$' -or $oldReceipt.nonce -cne $oldRequest.nonce){throw 'DUAL_PREFLIGHT_RECEIPT'}
    $preNonce=$oldReceipt.nonce
    $cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
    $rollback=Join-Path $cache ('flow3-dual-rollback\'+$preNonce)
    $proof=Get-Content -LiteralPath (Join-Path $rollback 'preflight.json') -Raw|ConvertFrom-Json
    $candidate='d93ca6bfaa25279402ee13a2bc8960d61992c6a4'
    $newsha='9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa'
    $oldsha='5e89c35f730fa9ab4bd18fdfa898b02fbca0240fdaf828ed441d605ab2f082d8'
    if($proof.schema -cne 'TTV-FLOW3-DUAL-TV-PREFLIGHT-V1' -or $proof.nonce -cne $preNonce -or $proof.candidate -cne $candidate -or $proof.new_sha256 -cne $newsha -or $proof.old_sha256 -cne $oldsha -or $proof.signer_match -ne $true -or $proof.player_foreground -ne $false -or $proof.new_version -lt $proof.old_version){throw 'DUAL_TV_PREFLIGHT_PROOF'}
    $apk=Join-Path $cache ('flow3-dual-staged\'+$candidate+'\app-armeabi-v7a-debug.apk')
    $old=Join-Path $rollback 'previous-base.apk'
    if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newsha -or (Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant() -cne $oldsha){throw 'DUAL_APK_STAGE_DRIFT'}
    if(Test-Path -LiteralPath (Join-Path $rollback 'install-intent.json')){throw 'DUAL_PRIOR_INSTALL_RECONCILE'}
    $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
    $dualDevice=Flow3DualTvRead $oldsha
    Write-Output 'FLOW3_DUAL_TV_RECHECK_PASS'
}

# AVD18 original pre-admission failure archived by run 48582583759; use ordinary terminal receipt custody.

if (Test-Path -LiteralPath $requestFile) {
    if (-not (Test-Path -LiteralPath $receiptFile -PathType Leaf)) {
        throw 'HOSTOPS_OWNER_OPS_UNRESOLVED_PREVIOUS_REQUEST'
    }
    $oldRequest = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    $oldReceipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($oldRequest.nonce -cne $oldReceipt.nonce -or
        $oldReceipt.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {
        throw 'HOSTOPS_OWNER_OPS_UNRESOLVED_PREVIOUS_REQUEST'
    }
    if($oldRequest.source_commit -ceq 'f5be3a8dee7ece82f19269b3f1a26c309f5c1ea6' -and $oldReceipt.source_commit -ceq $oldRequest.source_commit -and $oldReceipt.result -ceq 'FAILED_NO_RETRY'){
        if($oldReceipt.operation -cin @('NONE','flow3-perf-read')){Write-Output ('PERF_PRIOR_FAILED_OPERATION='+$oldReceipt.operation)}
    }
    # Reconcile only the retired E1.2 distribution attempt before moving on.
    if ($movieIngress -and $oldRequest.source_commit -ceq 'cefe23682648f7a8c3ea67bb24c51266a77bec85') {
        $oldStage = Join-Path $outbox ('odyssey-stage-' + $oldRequest.nonce + '.json')
        if ($oldRequest.nonce -cne ([UInt64]7284152317).ToString('x32') -or
            $oldReceipt.source_commit -cne $oldRequest.source_commit -or
            $oldReceipt.result -cne 'FAILED_NO_RETRY' -or $oldReceipt.operation -cne 'NONE' -or
            (Test-Path -LiteralPath $oldStage)) {
            throw 'E1_PREVIOUS_EFFECT_RECONCILE_REQUIRED'
        }
        Write-Output ('E1_PREVIOUS_PREOP_REJECTION_SOURCE=' + $oldRequest.source_commit)
    }
    # Archive the service-owned request. The Owner-owned receipt has a
    # different ACL and must be COPIED, not moved by NETWORK_SERVICE.
    if (-not (Test-Path -LiteralPath $history -PathType Container)) {
        New-Item -ItemType Directory -Path $history -ErrorAction Stop | Out-Null
    }
    $oldRequestArchive = Join-Path $history ('request-' + $oldRequest.nonce + '.json')
    if (Test-Path -LiteralPath $oldRequestArchive) {
        throw 'HOSTOPS_OWNER_OPS_REQUEST_ARCHIVE_ALREADY_EXISTS'
    }
    Move-Item -LiteralPath $requestFile -Destination $oldRequestArchive -ErrorAction Stop
}
if (Test-Path -LiteralPath $receiptFile) {
    # Also recover the interrupted state where the prior request was moved
    # but moving its Owner-owned receipt was denied. Never erase that proof.
    $item = Get-Item -LiteralPath $receiptFile -Force -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 512 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_RECEIPT_INVALID'
    }
    $oldReceipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($oldReceipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
        $oldReceipt.nonce -cnotmatch '\A[0-9a-f]{32}\z' -or
        $oldReceipt.result -cnotin @('SUCCESS','FAILED_NO_RETRY')) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_RECEIPT_NOT_TERMINAL'
    }
    $oldRequestArchive = Join-Path $history ('request-' + $oldReceipt.nonce + '.json')
    if (-not (Test-Path -LiteralPath $oldRequestArchive -PathType Leaf)) {
        throw 'HOSTOPS_OWNER_OPS_PREVIOUS_REQUEST_ARCHIVE_MISSING'
    }
    $archivedRequest = Get-Content -LiteralPath $oldRequestArchive -Raw | ConvertFrom-Json
    if ($archivedRequest.nonce -cne $oldReceipt.nonce -or
        $archivedRequest.source_commit -cne $oldReceipt.source_commit) {
        throw 'HOSTOPS_OWNER_OPS_ARCHIVED_REQUEST_RECEIPT_MISMATCH'
    }
    $oldReceiptArchive = Join-Path $history ('receipt-' + $oldReceipt.nonce + '.json')
    if (-not (Test-Path -LiteralPath $oldReceiptArchive)) {
        Copy-Item -LiteralPath $receiptFile -Destination $oldReceiptArchive -ErrorAction Stop
    }
    if ((Get-FileHash -LiteralPath $receiptFile -Algorithm SHA256).Hash -cne
        (Get-FileHash -LiteralPath $oldReceiptArchive -Algorithm SHA256).Hash) {
        throw 'HOSTOPS_OWNER_OPS_RECEIPT_ARCHIVE_HASH_MISMATCH'
    }
    Write-Output 'HOSTOPS_OWNER_OPS=TERMINAL_RECEIPT_COPIED_NO_DELETE'
}

# Single continuous production request: avoid unnecessary provider work if a different player is active.
if ($manifest.operation -ceq 'owner-g2-production-once') {
    $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
    $devices=@(& $adb devices 2>$null)
    $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
    if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){throw 'G2_PROD_DEVICE_UNAVAILABLE'}
    $serial=($auth[0] -split '\s+')[0]
    if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'G2_PROD_MODEL'}
    $act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0){throw 'G2_PROD_ACTIVITY_UNVERIFIED'}
    if(@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count){
        Write-Output 'G2_PROD_HOLD_EXISTING_PLAYER_BEFORE_SUBMIT'
        return
    }
}

$nonce = [Guid]::NewGuid().ToString('N')
if ($movieIngress) {
    $nonce = $movieNonce
    $movieSchema = if ($movieMode -ceq 'play') {'TTV-AGY-MOVIE-PLAY-V1'} else {'TTV-AGY-MOVIE-CHECK-V1'}
    $movieBytes = [Text.UTF8Encoding]::new($false).GetBytes((@{
        schema=$movieSchema; request_id=$nonce; source_commit=$commit
        title=$movieTitle; year=$movieYear
    } | ConvertTo-Json -Compress))
    if ($movieBytes.Length -gt 2048) { throw 'E1_DYNAMIC_INPUT_TOO_LARGE' }
    $movieStream = [IO.File]::Open($movieInput,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $movieStream.Write($movieBytes,0,$movieBytes.Length); $movieStream.Flush($true) }
    finally { $movieStream.Dispose() }
    Write-Output 'E1_DYNAMIC_INPUT_ACCEPTED'
}
if ($manifestSha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw 'HOSTOPS_OWNER_OPS_MANIFEST_SHA_INVALID_BEFORE_SUBMIT' }
$request = [ordered]@{
    schema = 'TTV-LAPTOP-HOSTOPS-REQUEST-V1'
    nonce = $nonce
    source_commit = $commit
    manifest_path = $manifestRel
    manifest_sha256 = $manifestSha256
    requested_utc_epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}
$bytes = [Text.UTF8Encoding]::new($false).GetBytes(($request | ConvertTo-Json -Compress))
if ($bytes.Length -gt 1024) { throw 'HOSTOPS_OWNER_OPS_REQUEST_TOO_LARGE' }
$temp = Join-Path $inbox ('request-' + $nonce + '.tmp')
[IO.File]::WriteAllBytes($temp, $bytes)
[IO.File]::Move($temp, $requestFile)
Start-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
Write-Output 'HOSTOPS_OWNER_OPS=OWNER_TASK_TRIGGERED'
# A maintenance transaction may include two independently bounded health
# observations and rollback. The former 200 s bound expired during recovery
# and mislabeled the completed Owner-side operation as an unknown effect.
# Diagnostic jobs retain the short bound; no retry is issued on expiry.
$waitSeconds = if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-g1-rca-install.ps1' -and $manifest.script_sha256 -ceq 'cb2d55d1e7d0933030e547de68c1ea090ccfe109410c7fd0c79f921099a7f281') { 380 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd19-prosody-transfer.ps1' -and $manifest.script_sha256 -ceq '40350d80371f608270d8f04ff670556982589ab760f3017d7d8fef7864ca94ed') { 520 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd19-dual-reference-demo.ps1' -and $manifest.script_sha256 -ceq '3934cf6b5dea8494bd487a12163e15749d4648046b1536767c9d52a703bdaf5b') { 280 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd18-dialogue-audition.ps1' -and $manifest.script_sha256 -ceq 'bd7843b943e17dcd079bf87dadd20672881e8be559c1c85a7a623fb798d1ea02') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-multisub-benchmark.ps1' -and $manifest.script_sha256 -ceq 'cfb498e97226905b82d8e5e880ff2fb2f0e84f341a29f5e039260e72f10e1eac') { 850 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/agy-r1b-fixture.ps1' -and $manifest.script_sha256 -ceq 'e2ba006575c47b20f4eaad79f827b32eb995c5613cb5098c0b64186c17e6e819') { 1050 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-ef-r04c-live.ps1' -and $manifest.script_sha256 -ceq '54c1d35d0517e0fb9fa75eb62b44d42ffabea1472133fc745995e92a5927a875') { 750 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/bt09d-asr-crosscheck.ps1') { 1500 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/bt09-movie-audio-qa.ps1') { 1500 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1') { 1200 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-breeder-checkpoint-readonly.ps1' -and $manifest.script_sha256 -ceq '9700f4cf5b2f61492b0f81f90ddfa45ffc05dfa3650e3d4575f570ca49588d17') { 450 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-cinematic-demo.ps1' -and $manifest.script_sha256 -ceq '3c2745938cbd6f2c1b766bb0db53014f0df901301bdd45cbfc8f08a9d453060a') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r3b-demo.ps1' -and $manifest.script_sha256 -ceq 'bb9611db0070852ca4fe998c30caf546c1147f3a0b72aaf02e6e600f3f80a0b8') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r4b-demo.ps1' -and $manifest.script_sha256 -ceq '72bfefe1d332ce98e536f0bf030b66d17c8eeec2757d14f0c4fb9f0880ea0089') { 560 } elseif ($manifest.script_path -ceq 'hostops/laptop-ops/operations/owner-avd17-r4c-demo.ps1' -and $manifest.script_sha256 -ceq 'a44392c84ee4b8c244134d138241114d2049b12b3262e27e4f21dcae317852d4') { 560 } elseif ($manifest.category -ceq 'owner-maintenance') { 600 } else { 200 }
for ($i=0; $i -lt $waitSeconds; $i++) {
    Start-Sleep -Seconds 1
    if (-not (Test-Path -LiteralPath $receiptFile -PathType Leaf)) { continue }
    $item = Get-Item -LiteralPath $receiptFile -Force
    if ($item.Length -gt 512 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
    $receipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    if ($receipt.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or
        $receipt.nonce -cne $nonce -or
        $receipt.source_commit -cne $commit) { continue }


    if ($manifest.operation -ceq 'g1-encoding-recover') {
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'G1_ENCODING_OWNER_FAILED'}
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 512 -or $item.Length -le 0 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G1_ENCODING_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G1_ENCODING_[A-Z0-9_]{3,120}$'){throw 'G1_ENCODING_RECEIPT_UNBOUND'}
        Write-Output ('G1_ENCODING_OWNER_RESULT='+$v.reason)
        return
    }

    if ($receipt.operation -ceq 'owner-avd19-prosody-transfer') {
        if($receipt.result -cne 'SUCCESS'){throw 'AVD19_OWNER_FAILED'}
        $f=Join-Path $outbox ('avd19-prosody-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD19_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD19-PROSODY-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'AVD19_SUMMARY_UNBOUND'}
        Write-Output ('AVD19_PROSODY_TRANSFER='+($v.summary|ConvertTo-Json -Depth 12 -Compress))
        Write-Output ('AVD19_PROSODY_FOLDER=TorrentTV-AVD19-Prosody-'+$nonce)
        if($v.summary.status -cne 'PASS'){throw 'AVD19_DEMO_NOT_PASS'}
        return
    }

    if ($receipt.operation -ceq 'owner-avd19-dual-reference-demo') {
        if($receipt.result -cne 'SUCCESS'){throw 'AVD19_OWNER_FAILED'}
        $f=Join-Path $outbox ('avd19-dual-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD19_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD19-DUAL-REFERENCE-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'AVD19_SUMMARY_UNBOUND'}
        Write-Output ('AVD19_DUAL_REFERENCE='+($v.summary|ConvertTo-Json -Depth 12 -Compress))
        Write-Output ('AVD19_DEMO_FOLDER=TorrentTV-AVD19-Voices-'+$nonce)
        if($v.summary.status -cne 'PASS'){throw 'AVD19_DEMO_NOT_PASS'}
        return
    }

    if ($receipt.operation -ceq 'owner-native-retry-unlock' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('native-retry-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-NATIVE-RETRY-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_]{3,80}$'){throw 'NATIVE_RETRY_RECEIPT_UNBOUND'}
        Write-Output ('NATIVE_RETRY_STATUS='+$v.status)
    }
    if ($receipt.operation -ceq 'owner-mutiny-source-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'MUTINY_SOURCE_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('mutiny-source-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MUTINY-SOURCE-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 80){throw 'MUTINY_SOURCE_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^MUTINY_[A-Z_0-9]+=[A-Za-z0-9_,=.-]+$'){throw 'MUTINY_SOURCE_READ_INVALID'};Write-Output $line}
        return
    }
    if ($receipt.operation -ceq 'owner-sdh-clean-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'SDH_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('sdh-clean-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-SDH-CLEAN-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 80){throw 'SDH_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^SDH_[A-Z_0-9]+=[A-Za-z0-9_]+$'){throw 'SDH_READ_INVALID'};Write-Output $line}
        if(@($v.lines|Where-Object{$_ -clike 'SDH_AUDIT_ERROR=*'}).Count -gt 0){throw 'SDH_READ_INCOMPLETE'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr318-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR318_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr318-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR318-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 2 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR318_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR318_INSTALL_STATUS='+$v.status)
        Write-Output ('PR318_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR318_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 2 -or $v.status -cnotin @('PASS_TWO_MODULES_FRESH_OWNER','PASS_TWO_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR318_OWNER_HOLD'}
        Write-Output 'PR318_OWNER_TWO_MODULES_VERIFIED_BEFORE_APK'
        & (Join-Path $env:GITHUB_WORKSPACE 'hostops/jobs/g1-sdh-r2-318-tv-install.ps1')
        if(!$?){throw 'PR318_TV_INSTALL_FAILED'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr317-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR317_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr317-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR317-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 2 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR317_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR317_INSTALL_STATUS='+$v.status)
        Write-Output ('PR317_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR317_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 2 -or $v.status -cnotin @('PASS_TWO_MODULES_FRESH_OWNER','PASS_TWO_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR317_OWNER_HOLD'}
        Write-Output 'PR317_OWNER_ONLY_EXISTING_APK_UNCHANGED'
        return
    }
    if ($receipt.operation -ceq 'owner-pr316-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR316_OWNER_OPERATION_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr316-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR316-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 3 -or $v.external_idle -cnotin @('NOT_RUN','IDLE','BUSY_OR_UNVERIFIED')){throw 'PR316_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR316_INSTALL_STATUS='+$v.status)
        Write-Output ('PR316_INSTALL_MODULES='+$v.installed)
        Write-Output ('PR316_EXTERNAL_IDLE_PROBE='+$v.external_idle)
        if($v.installed -ne 3 -or $v.status -cnotin @('PASS_THREE_MODULES_FRESH_OWNER','PASS_THREE_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR316_OWNER_HOLD'}
        Write-Output 'PR316_OWNER_ONLY_EXISTING_APK_UNCHANGED'
        return
    }
    if ($receipt.operation -ceq 'owner-mutiny-reset-readonly') {
        if($receipt.result -cne 'SUCCESS'){throw 'MUTINY_READ_FAILED'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('mutiny-reset-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MUTINY-RESET-READ-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or @($v.lines).Count -gt 60){throw 'MUTINY_READ_UNBOUND'}
        foreach($line in $v.lines){if($line -cnotmatch '^MUTINY_[A-Z_0-9]+=[A-Za-z0-9_,=]+$'){throw 'MUTINY_READ_INVALID'};Write-Output $line}
        return
    }
    if ($receipt.operation -ceq 'owner-pr315-install') {
        if($receipt.result -cne 'SUCCESS'){throw 'PR315_OWNER_OPERATION_FAILED_NO_TV_INSTALL'}
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr315-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR315-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 20){throw 'PR315_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR315_INSTALL_STATUS='+$v.status)
        Write-Output ('PR315_INSTALL_MODULES='+$v.installed)
        if($v.installed -ne 20 -or $v.status -cnotin @('PASS_TWENTY_MODULES_FRESH_OWNER','PASS_TWENTY_MODULES_FRESH_OWNER_PRIOR_CLAIMS_PRESERVED')){throw 'PR315_OWNER_HOLD_NO_TV_INSTALL'}
        & (Join-Path $env:GITHUB_WORKSPACE 'hostops/jobs/g1-rst-315-tv-install.ps1')
        if(!$?){throw 'PR315_TV_INSTALL_FAILED'}
        return
    }
    if ($receipt.operation -ceq 'owner-pr313-install' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('pr313-install-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-PR313-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.status -cnotmatch '^[A-Z_0-9]{3,140}$' -or $v.installed -lt 0 -or $v.installed -gt 4){throw 'PR313_INSTALL_RECEIPT_UNBOUND'}
        Write-Output ('PR313_INSTALL_STATUS='+$v.status)
        Write-Output ('PR313_INSTALL_MODULES='+$v.installed)
    }
    if ($receipt.operation -ceq 'g1-owner-session-benchmark') {
        if($receipt.result -cne 'SUCCESS'){throw 'G1_BENCHMARK_OWNER_FAILED'}
        $f=Join-Path $outbox ('g1-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G1_BENCHMARK_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G1-READONLY-BENCHMARK-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit){throw 'G1_BENCHMARK_SUMMARY_UNBOUND'}
        Write-Output ('G1_BENCHMARK_OWNER_READONLY='+($v.summary|ConvertTo-Json -Depth 15 -Compress))
        return
    }

    if($manifest.operation -ceq 'owner-avd18-dialogue-audition'){
        $f=Join-Path $outbox ('avd18-audition-'+$nonce+'.json')
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){
            if(Test-Path -LiteralPath $f -PathType Leaf){
                $item=Get-Item -LiteralPath $f -Force
                if($item.Length -gt 0 -and $item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                    $failure=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
                    if($failure.schema -ceq 'TTV-AVD18-AUDITION-V1' -and $failure.nonce -ceq $nonce -and $failure.status -ceq 'FAILED' -and $failure.stage -cin @('PYTHON_START','BASELINE_MODULES','SDK_PROFILE','DIALOGUE_REPORT','SAMPLE_SELECTION','MODEL_PREPARE','SYNTHESIS','OUTPUT_VERIFY')){
                        Write-Output ('AVD18_AUDITION_FAILURE_STAGE='+$failure.stage)
                    }
                }
            }
            throw 'AVD18_AUDITION_FAILED_NO_RETRY'
        }
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD18_AUDITION_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD18-AUDITION-V1' -or $v.nonce -cne $nonce -or $v.status -cne 'PASS' -or $v.strategy -cne 'SAMPLING' -or $v.pool_count -ne 85 -or $v.phrase_eligible -ne 25 -or $v.baseline_reused -ne 12 -or $v.sampling_temperature -notin @(0.65,0.8) -or $v.sampling_default -lt 0 -or $v.sampling_default -gt 2 -or $v.median_delta_ms -lt -30000 -or $v.median_delta_ms -gt 30000 -or $v.samples -ne 33 -or $v.selected -lt 1 -or $v.selected -gt 6 -or $v.wav_count -ne 4*$v.selected+4 -or $v.fit_better -lt 0 -or $v.fit_worse -lt 0 -or $v.fit_equal -lt 0 -or $v.fit_better+$v.fit_worse+$v.fit_equal -ne 2*$v.selected){throw 'AVD18_AUDITION_SUMMARY_DRIFT'}
        Write-Output ('AVD18_AUDITION_STRATEGY='+$v.strategy)
        Write-Output ('AVD18_AUDITION_BASELINE_REUSED='+$v.baseline_reused)
        Write-Output ('AVD18_AUDITION_DEFAULT_TEMP='+$v.sampling_default)
        Write-Output ('AVD18_AUDITION_CANDIDATE_TEMP='+$v.sampling_temperature)
        Write-Output ('AVD18_AUDITION_MEDIAN_DELTA_MS='+$v.median_delta_ms)
        Write-Output ('AVD18_AUDITION_POOL_COUNT='+$v.pool_count)
        Write-Output ('AVD18_AUDITION_PHRASE_ELIGIBLE='+$v.phrase_eligible)
        Write-Output ('AVD18_AUDITION_SAMPLES='+$v.samples)
        Write-Output ('AVD18_AUDITION_SELECTED='+$v.selected)
        Write-Output ('AVD18_AUDITION_WAV_COUNT='+$v.wav_count)
        Write-Output ('AVD18_AUDITION_FIT_BETTER='+$v.fit_better)
        Write-Output ('AVD18_AUDITION_FIT_WORSE='+$v.fit_worse)
        Write-Output ('AVD18_AUDITION_FIT_EQUAL='+$v.fit_equal)
        Write-Output ('AVD18_AUDITION_OUTPUT_FOLDER=TorrentTV-AVD18-Audition-'+$nonce)
        Write-Output 'AVD18_AUDITION_PRIVATE_WAVS_VERIFIED'
        return
    }
    if($manifest.operation -ceq 'owner-avd18-sherlock-dialogue-read'){
        if($receipt.operation -cne $manifest.operation -or $receipt.result -cne 'SUCCESS'){throw 'AVD18_OWNER_OPERATION_FAILED_NO_RETRY'}
        $f=Join-Path $outbox ('avd18-dialogue-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD18_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD18-DIALOGUE-RESULT-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^[A-Z_]{3,64}$'){throw 'AVD18_SUMMARY_DRIFT'}
        Write-Output ('AVD18_DIALOGUE_STATUS='+$v.status)
        if($v.status -cin @('PRIVATE_REPORT_CREATED','EXISTING_REPORT')){
            if($v.paired_cues -isnot [ValueType] -or $v.paired_cues -lt 1 -or $v.examples -isnot [ValueType] -or $v.examples -lt 1 -or $v.examples -gt 36 -or $v.examples -gt $v.paired_cues -or $v.index_complete -isnot [bool]){throw 'AVD18_SUMMARY_COUNTS_INVALID'}
            Write-Output ('AVD18_PAIRED_CUES='+$v.paired_cues)
            Write-Output ('AVD18_EXAMPLES='+$v.examples)
            Write-Output ('AVD18_INDEX_COMPLETE='+$v.index_complete)
        }
        Write-Output 'AVD18_OWNER_READBACK_COMPLETE'
        return
    }
    if ($receipt.operation -ceq 'owner-movie-ingress-helper-repair') {
        $file=Join-Path $outbox ('movie-helper-'+$nonce+'.json')
        if(Test-Path -LiteralPath $file -PathType Leaf){
            $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-MOVIE-HELPER-REPAIR-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^MOVIE_[A-Z0-9_]{3,70}$'){Write-Output ('MOVIE_HELPER_RESULT='+$v.reason)}
        }
    }
    if ($receipt.operation -ceq 'owner-current-film-retest-reset') {
        $f=Join-Path $outbox ('retest-result-'+$nonce+'.json')
        if(Test-Path -LiteralPath $f -PathType Leaf){
            $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
            if($v.schema -ceq 'TTV-RETEST-RESULT-V2' -and $v.nonce -ceq $nonce){
                foreach($key in @('status','phase','prior','registry','reason')){
                    if([string]$v.$key -cmatch '^[A-Z0-9_]{2,100}$'){Write-Output ('HOSTOPS_RETEST_'+$key.ToUpperInvariant()+'='+$v.$key)}
                }
                if([int]$v.jobs -ge -1 -and [int]$v.jobs -le 3){Write-Output ('HOSTOPS_RETEST_JOBS='+$v.jobs)}
            }
        }
    }
    if ($receipt.operation -ceq 'owner-g1-delta-1124') {
        $file = Join-Path $outbox ('g1-delta-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'TTV-G1-DELTA-V1' -and $v.nonce -ceq $nonce -and
                    $v.source -ceq '5e3ce11f76828daa2d5aa72cacc7514e74dc152e' -and
                    $v.status -cin @('SUCCESS','HOLD') -and
                    $v.phase -cin @('PREFLIGHT','STAGE','OFFLINE_CHECK','BACKUP','APPLY','START','DONE') -and
                    $v.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                    Write-Output ('HOSTOPS_G1_DELTA_STATUS=' + $v.status)
                    Write-Output ('HOSTOPS_G1_DELTA_PHASE=' + $v.phase)
                    Write-Output ('HOSTOPS_G1_DELTA_REASON=' + $v.reason)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-cinematic-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-demo-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-DEMO-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 6){
                    $names=@('MA-01-Original.wav','MA-02-Cinematic.wav','MA-03-Expressive.wav','HM-01-Original.wav','HM-02-Cinematic.wav','HM-03-Expressive.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_SIX_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r3b-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r3b-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-R3B-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 4){
                    $names=@('MA-R3B-01-Rhythm.wav','MA-R3B-02-Phrasing.wav','HM-R3B-01-Rhythm.wav','HM-R3B-02-Phrasing.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R3B-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_R3B_FOUR_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r4b-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r4b-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
                if($v.schema -ceq 'TTV-AVD17-R4B-V1' -and $v.nonce -ceq $nonce -and $v.status -ceq 'PASS' -and $v.sdk -ceq '3.8.5' -and $v.profile_unchanged -eq $true -and @($v.rows).Count -eq 6){
                    $names=@('MA-R4B-T065.wav','MA-R4B-T080.wav','MA-R4B-T095.wav','HM-R4B-T065.wav','HM-R4B-T080.wav','HM-R4B-T095.wav')
                    foreach($name in $names){
                        $row=@($v.rows|Where-Object {$_.file -ceq $name})
                        if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].synth_ms -lt 0 -or $row[0].synth_ms -gt 480000 -or $row[0].speech_ms -le 0 -or $row[0].speech_ms -gt $row[0].duration_ms -or $row[0].active_rms_dbfs -lt -60 -or $row[0].active_rms_dbfs -gt 0){throw 'AVD17_RECEIPT_ROW_INVALID'}
                        Write-Output ('AVD17_WAV='+($row[0]|ConvertTo-Json -Compress))
                    }
                    Write-Output ('AVD17_SDK='+$v.sdk)
                    Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R4B-'+$nonce)
                    Write-Output ('AVD17_TEMPERATURE='+$v.temperature)
                    Write-Output ('AVD17_INIT_MS='+[int]$v.init_ms)
                    Write-Output 'AVD17_PROFILE_UNCHANGED=TRUE'
                    Write-Output 'AVD17_R4B_SIX_WAV_RECEIPT_PASS'
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd17-r4c-demo') {
        $sf=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if(Test-Path -LiteralPath $sf -PathType Leaf){
            $v=Get-Content -LiteralPath $sf -Raw|ConvertFrom-Json
            if($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^AVD17_[A-Z0-9_]{3,80}$'){Write-Output ('AVD17_STAGE='+$v.reason)}
        }
        $rf=Join-Path $outbox ('avd17-r4c-'+$nonce+'.json')
        if(Test-Path -LiteralPath $rf -PathType Leaf){
            $item=Get-Item -LiteralPath $rf -Force
            if($item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'AVD17_R4C_RECEIPT_INVALID'}
            $v=Get-Content -LiteralPath $rf -Raw|ConvertFrom-Json
            if($v.schema -cne 'TTV-AVD17-R4C-V1' -or $v.nonce -cne $nonce -or $v.status -cne 'PASS' -or $v.profile_unchanged -ne $true -or @($v.rows).Count -ne 6 -or @($v.outputs).Count -ne 2){throw 'AVD17_R4C_RECEIPT_INVALID'}
            foreach($name in @('MA-R4B-T065.wav','MA-R4B-T080.wav','MA-R4B-T095.wav','HM-R4B-T065.wav','HM-R4B-T080.wav','HM-R4B-T095.wav','MA-R4C-Cinematic.wav','HM-R4C-Cinematic.wav')){
                $row=@(@($v.rows)+@($v.outputs)|Where-Object {$_.file -ceq $name})
                if($row.Count -ne 1 -or $row[0].duration_ms -lt 1000 -or $row[0].duration_ms -gt 180000 -or $row[0].f0_hz -lt 60 -or $row[0].f0_hz -gt 450 -or $row[0].f0_span_st -lt 0 -or $row[0].f0_span_st -gt 40 -or $row[0].clipping -ne 0){throw 'AVD17_R4C_ROW_INVALID'}
                if($name -like '*-R4C-*' -and ($row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or $row[0].source_sha256 -cnotmatch '^[a-f0-9]{64}$')){throw 'AVD17_R4C_HASH_INVALID'}
                Write-Output ('AVD17_ACOUSTIC='+($row[0]|ConvertTo-Json -Depth 5 -Compress))
            }
            Write-Output ('AVD17_FOLDER=TorrentTV-AVD17-R4C-'+$nonce)
            Write-Output 'AVD17_R4C_TWO_WAV_RECEIPT_PASS'
        }
    }
    if ($receipt.operation -cin @('owner-g1-neon-training-r2','owner-flow3-attempt-readonly','owner-r05-handoff-delta-resume','owner-r04-tv-pair-resume','owner-breeder-handoff-resume','owner-breeder-handoff-audit','owner-e2-existing-receipt','owner-e2-metadata-sync','report-bridge-clayface','clayface-handoff-audit','owner-agy-movie','owner-odyssey-en-stage-1124','owner-p3-gate-readonly-1124','agy-odyssey-trained-search-1124','agy-trained-search-readout-1124','agy-odyssey-direct-test-c-1124','agy-neon-indexed-search-1124','agy-neon-indexed-readout-1124','agy-spiderman-model-compare-1124','agy-spiderman-browser-readout-1124','agy-hydrogen-tooltrace-1124','opensubtitles-spiderman-http-control-1124','agy-browser-native-preflight-1124','agy-native-browser-interactive-1124','agy-native-browser-readout-1124','owner-g21-r4-reconcile','owner-g21-r4-acceptance','owner-g21-r5-acceptance','owner-g2-sintel-library-once','owner-g2-speed-first-bunny','owner-g2-deploy-readout','owner-g2-deploy-delta','owner-g2-start-applied','owner-g2-production-once','owner-g2-production-readout','owner-g2-production-resume','owner-g2-finalize','owner-g2-finalize-reconcile','owner-g2-finalize-chain','owner-flow3-overlay-readout','owner-flow3-overlay-apply','owner-flow3-overlay-resume','owner-flow3-dual-preflight','owner-flow3-dual-apply','owner-flow3-agy-metadata-once','owner-flow3-agy-denial-readout','owner-flow3-agy-r2-replay','owner-flow3-agy-context','owner-flow3-denial-marker-reconcile','owner-flow3-post-human-verification','owner-flow3-g2-marker-repair','owner-flow3-training-audit','owner-g21-r4-readout','agy-native-browser-srt-qa-1124','agy-browser-headless-control-1124','agy-browser-headless-restore-1124')) {
        $file = Join-Path $outbox ('odyssey-stage-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -le 1024 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'TTV-ODYSSEY-STAGE-V1' -and $v.nonce -ceq $nonce -and $v.reason -cmatch '^[A-Z0-9_]{3,90}$') {
                    Write-Output ('HOSTOPS_ODYSSEY_STAGE=' + $v.reason)
                    if($receipt.operation -ceq 'owner-flow3-attempt-readonly' -and $v.reason -ceq 'W_AF8_COMPLETE'){
                        foreach($lane in @('metrics','binding')){
                            if(!$v.PSObject.Properties[$lane] -or [string]$v.$lane -cnotmatch '^[0-9X]{1,10}(_[0-9X]{1,10}){23}$'){throw 'AF8_METRIC_INVALID'}
                            Write-Output ('AF8_'+$lane.ToUpperInvariant()+'='+[string]$v.$lane)
                        }
                    }
                }
            }
        }
    }

    if ($receipt.operation -ceq 'owner-flow3-dual-apply') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($receipt.result -cne 'SUCCESS' -or $v.nonce -cne $nonce -or $v.reason -cne 'FLOW3_DUAL_OWNER_APPLY_PASS_U5_HASH10_FRESH_OWNER'){Write-Output 'FLOW3_DUAL_TV_INSTALL_NOT_RUN_OWNER_HOLD';return}
        # Existing manual playback remains compatible during the short rollout.
        # If a new Human play arrives, do not interrupt it.
        $currentDevice=Flow3DualTvRead $oldsha
        if($currentDevice -cne $dualDevice){throw 'DUAL_TV_DEVICE_DRIFT'}
        if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newsha){throw 'DUAL_APK_DRIFT'}
        $intent=Join-Path $rollback 'install-intent.json'
        $bytes=[Text.Encoding]::UTF8.GetBytes((@{schema='TTV-FLOW3-DUAL-INSTALL-INTENT-V1';owner_nonce=$nonce;preflight_nonce=$preNonce;old_sha256=$oldsha;new_sha256=$newsha;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress))
        $fs=[IO.File]::Open($intent,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$fs.Write($bytes,0,$bytes.Length);$fs.Flush($true)}finally{$fs.Dispose()}
        # One in-place package replacement. No uninstall, clear data, launch or wake.
        $result=@(& $adb -s $dualDevice install -r $apk 2>&1)
        $exitCode=$LASTEXITCODE
        if($exitCode -ne 0 -or ($result|Out-String) -notmatch '(?m)^\s*Success\s*$'){Write-Output 'FLOW3_DUAL_INSTALL_UNCERTAIN_NO_REPLAY';return}
        $verifyDevice=Flow3DualTvRead $newsha
        if($verifyDevice -cne $dualDevice){throw 'DUAL_TV_READBACK_DEVICE'}
        [IO.File]::WriteAllText((Join-Path $rollback 'installed.json'),(@{schema='TTV-FLOW3-DUAL-INSTALLED-V1';owner_nonce=$nonce;preflight_nonce=$preNonce;new_sha256=$newsha;data_clear=$false;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        Write-Output 'FLOW3_DUAL_TV_INSTALL_PASS_HASH_DATA_PRESERVED'
        Write-Output 'FLOW3_DUAL_SYNC_PASS'
        return
    }

    if ($receipt.operation -ceq 'owner-flow3-dual-preflight') {
        # Runner can see the private APK cache and existing paired ADB; Owner
        # can see its installed source. Neither side mutates the active app.
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($receipt.result -cne 'SUCCESS' -or $v.nonce -cne $nonce -or $v.reason -cne 'FLOW3_DUAL_PREFLIGHT_READY_HASH10_U5_R1_HB1'){
            Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_NOT_RUN_OWNER_HOLD'
            return
        }
        $candidate='d93ca6bfaa25279402ee13a2bc8960d61992c6a4'
        $sha='9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa'
        $cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
        $stage=Join-Path $cache ('flow3-dual-staged\'+$candidate)
        $apk=Join-Path $stage 'app-armeabi-v7a-debug.apk'
        $meta=Get-Content -LiteralPath (Join-Path $stage 'stage-receipt.txt')
        foreach($line in @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',('app_commit='+$candidate),'baseline_commit=a6bd7882054b2d942809502c34c25c5b9c682cd1','omp_commit=52ab2df11bc54749ad7ad3d8771e2f0ce1f9550f','variant=app-armeabi-v7a-debug.apk',('sha256='+$sha),'device_installed=no')){
            if($meta -cnotcontains $line){throw 'FLOW3_DUAL_STAGE_RECEIPT_DRIFT'}
        }
        if((Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha){throw 'FLOW3_DUAL_APK_DRIFT'}
        Write-Output 'FLOW3_DUAL_STAGED_APK_SHA256_PASS'
        $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
        $devices=@(& $adb devices 2>$null)
        $auth=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
        if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){Write-Output 'FLOW3_DUAL_TV_HOLD_ADB_UNAVAILABLE';return}
        $serial=($auth[0] -split '\s+')[0]
        if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'FLOW3_DUAL_TV_MODEL'}
        $abi=((& $adb -s $serial shell getprop ro.product.cpu.abilist 2>$null)|Out-String).Trim()
        if($LASTEXITCODE -ne 0 -or ($abi -split ',') -cnotcontains 'armeabi-v7a'){throw 'FLOW3_DUAL_TV_ABI'}
        $pkg='com.spacesarmat.omp.test'
        $act=((& $adb -s $serial shell dumpsys activity activities 2>$null)|Out-String)
        if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_TV_ACTIVITY'}
        $playing=@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count -gt 0
        $paths=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
        if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){Write-Output 'FLOW3_DUAL_TV_HOLD_OLD_APK_LAYOUT';return}
        $remote=$Matches[1]
        # Retain actual old base APK privately for rollback, no device writes.
        $rollback=Join-Path $cache ('flow3-dual-rollback\'+$nonce)
        New-Item -ItemType Directory -Path $rollback -ErrorAction Stop|Out-Null
        $old=Join-Path $rollback 'previous-base.apk'
        & $adb -s $serial pull $remote $old 2>$null|Out-Null
        if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $old -PathType Leaf)){throw 'FLOW3_DUAL_TV_OLD_APK_READ'}
        $oldsha=(Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash.ToLowerInvariant()
        $tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{(Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt2.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($tool.Count -ne 1){throw 'FLOW3_DUAL_SDK_TOOLS'}
        $signer=Join-Path $tool[0].FullName 'apksigner.bat'
        $aapt=Join-Path $tool[0].FullName 'aapt2.exe'
        $jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{$_.Name -like 'jdk-21*' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe'))}|Sort-Object Name -Descending|Select-Object -First 1)
        if($jdk.Count -ne 1){throw 'FLOW3_DUAL_JAVA'}
        $env:JAVA_HOME=$jdk[0].FullName
        function Cert([string]$file){
            $lines=@(& $signer verify --print-certs $file 2>$null)
            if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_SIGNATURE'}
            $digests=@($lines|ForEach-Object{if($_ -match '^Signer #\d+ certificate SHA-256 digest: ([0-9a-fA-F]{64})$'){$Matches[1].ToLowerInvariant()}})
            if($digests.Count -ne 1){throw 'FLOW3_DUAL_APK_SIGNER_COUNT'}
            return $digests[0]
        }
        function Version([string]$file){
            $lines=@(& $aapt dump badging $file 2>$null)
            if($LASTEXITCODE -ne 0){throw 'FLOW3_DUAL_APK_BADGING'}
            $p=@($lines|Where-Object{$_ -match "^package: name='com\.spacesarmat\.omp\.test' versionCode='\d+'"})
            if($p.Count -ne 1 -or $p[0] -notmatch "versionCode='(\d+)'"){throw 'FLOW3_DUAL_APK_PACKAGE'}
            return [long]$Matches[1]
        }
        $oldcert=Cert $old;$newcert=Cert $apk
        $oldver=Version $old;$newver=Version $apk
        $proof=@{schema='TTV-FLOW3-DUAL-TV-PREFLIGHT-V1';nonce=$nonce;candidate=$candidate;new_sha256=$sha;old_sha256=$oldsha;old_version=$oldver;new_version=$newver;signer_match=($oldcert -ceq $newcert);player_foreground=$playing;observed_utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
        [IO.File]::WriteAllText((Join-Path $rollback 'preflight.json'),($proof|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
        if($oldcert -cne $newcert){Write-Output 'FLOW3_DUAL_TV_HOLD_SIGNER_MISMATCH';return}
        if($newver -lt $oldver){Write-Output 'FLOW3_DUAL_TV_HOLD_VERSION_DOWNGRADE';return}
        if($playing){Write-Output 'FLOW3_DUAL_TV_HOLD_ACTIVE_PLAYBACK';return}
        Write-Output 'FLOW3_DUAL_TV_PREFLIGHT_PASS_ARM32_SIGNER_VERSION_ROLLBACK'
        Write-Output ('FLOW3_DUAL_OLD_APK_SHA256='+$oldsha)
        return
    }

    if ($receipt.operation -ceq 'owner-g2-production-once') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if($receipt.result -cne 'SUCCESS' -or -not (Test-Path -LiteralPath $f -PathType Leaf)){throw 'G2_PROD_OWNER_RECEIPT_MISSING'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_PROD_LIBRARY_READY_AGY[0-9]+_TOTAL[0-9]+$'){
            Write-Output 'G2_PROD_NO_LAUNCH_RECONCILE_OWNER_RECEIPT'
            return
        }
        $dir=Join-Path $env:RUNNER_TEMP ('g2-production-'+$nonce)
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
        $files=[ordered]@{'owner_movie_flow.ps1'='cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09';'owner_movie_play.ps1'='3863ed82c0d81aa9c08feeca6318eac3b36c577e'}
        foreach($n in $files.Keys){
            $dest=Join-Path $dir $n
            Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/47c265fc908171ab18bb0707b2e26b014fb39d40/poc/p2-source/'+$n) -OutFile $dest -TimeoutSec 25
            $hash=(& git hash-object --no-filters -- $dest|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $hash -cne $files[$n]){throw 'G2_PROD_PLAY_SOURCE_DRIFT'}
        }
        $lr=Get-Content -LiteralPath (Join-Path $outbox ('g2-'+$nonce+'.library.json')) -Raw|ConvertFrom-Json
        if($lr.request_id -cne $nonce -or $lr.status -cne 'LIBRARY_READY' -or $lr.play -ne $true){throw 'G2_PROD_RECEIPT_BINDING'}
        if($lr.torrent_hash -ceq 'c9e15763f722f23e98a29decdfae341b98d53056'){Write-Output 'G2_PROD_FIXTURE=COSMOS_LAUNDROMAT'}
        elseif($lr.torrent_hash -ceq 'dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c'){Write-Output 'G2_PROD_FIXTURE=BIG_BUCK_BUNNY'}
        else{throw 'G2_PROD_FIXTURE_UNVERIFIED'}
        Write-Output 'G2_PROD_PLAY_SOURCE_PINNED'
        & pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $dir 'owner_movie_flow.ps1') -RequestId $nonce
        if($LASTEXITCODE -ne 0){throw 'G2_PROD_PLAY_HOLD_NO_REPLAY'}
        return
    }


    if ($receipt.operation -ceq 'owner-g2-production-resume') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        if($receipt.result -cne 'SUCCESS' -or -not (Test-Path -LiteralPath $f -PathType Leaf)){throw 'G2_RESUME_RECEIPT_MISSING'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_RESUME_COSMOS_LIBRARY_READY_MS[0-9]+$'){Write-Output 'G2_RESUME_NO_LAUNCH';return}
        $pointer=Join-Path $outbox ('g2-resume-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $pointer
        if($item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G2_RESUME_POINTER'}
        $p=Get-Content -LiteralPath $pointer -Raw|ConvertFrom-Json
        if($p.schema -cne 'TTV-G2-RESUME-V1' -or $p.nonce -cne $nonce -or $p.request_id -cnotmatch '^[a-f0-9]{32}$' -or $p.fixture -cne 'COSMOS'){throw 'G2_RESUME_POINTER'}
        $lr=Get-Content -LiteralPath (Join-Path $outbox ('g2-'+$p.request_id+'.library.json')) -Raw|ConvertFrom-Json
        if($lr.request_id -cne $p.request_id -or $lr.status -cne 'LIBRARY_READY' -or $lr.play -ne $true -or $lr.torrent_hash -cne 'c9e15763f722f23e98a29decdfae341b98d53056'){throw 'G2_RESUME_LIBRARY_BINDING'}
        $dir=Join-Path $env:RUNNER_TEMP ('g2-resume-'+$nonce)
        New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
        $files=[ordered]@{'owner_movie_flow.ps1'='cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09';'owner_movie_play.ps1'='3863ed82c0d81aa9c08feeca6318eac3b36c577e'}
        foreach($n in $files.Keys){
            $dest=Join-Path $dir $n
            Invoke-WebRequest -Uri ('https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/47c265fc908171ab18bb0707b2e26b014fb39d40/poc/p2-source/'+$n) -OutFile $dest -TimeoutSec 25
            $hash=(& git hash-object --no-filters -- $dest|Out-String).Trim()
            if($LASTEXITCODE -ne 0 -or $hash -cne $files[$n]){throw 'G2_RESUME_PLAY_SOURCE_DRIFT'}
        }
        Write-Output 'G2_RESUME_ORIGINAL_REQUEST_PLAY_PINNED'
        & pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $dir 'owner_movie_flow.ps1') -RequestId $p.request_id
        if($LASTEXITCODE -ne 0){throw 'G2_RESUME_PLAY_HOLD_NO_REPLAY'}
        return
    }

    if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/g21-resume-help-readout.ps1' -and $receipt.result -ceq 'SUCCESS') {
        $file = Join-Path $outbox ('g21-agy-help-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -gt 0 -and $item.Length -le 8192 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'G21_AGY_HELP_V1' -and $v.nonce -ceq $nonce -and @($v.lines).Count -le 24) {
                    foreach ($line in @($v.lines)) {
                        if ($line -isnot [string] -or $line.Length -gt 240 -or $line -match '[\x00-\x1F\x7F]') { throw 'G21_HELP_LINE_INVALID' }
                    }
                    foreach ($line in @($v.lines)) { Write-Output ('G21_AGY_HELP=' + $line) }
                }
            }
        }
    }
    if ($manifest.script_path -cin @('hostops/laptop-ops/operations/g21-training-full-report.ps1','hostops/laptop-ops/operations/g21-student-v2-readout.ps1') -and $receipt.result -ceq 'SUCCESS') {
        $file = Join-Path $outbox ('g21-full-report-' + $nonce + '.json')
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $item = Get-Item -LiteralPath $file -Force
            if ($item.Length -gt 0 -and $item.Length -le 32768 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $v = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
                if ($v.schema -ceq 'G21_TRAINING_FULL_REPORT_V1' -and $v.nonce -ceq $nonce -and @($v.lines).Count -le 100) {
                    foreach ($line in @($v.lines)) {
                        if ($line -isnot [string] -or $line -cnotmatch '^G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}$') { throw 'G21_FULL_REPORT_LINE_INVALID' }
                    }
                    foreach ($line in @($v.lines)) { Write-Output $line }
                }
            }
        }
    }
    if ($manifest.script_path -ceq 'hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('brain-handoff-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 262144 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BRAIN_HANDOFF_BOUND'}
        $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        $nums=@('events','invalid','timed','elapsed','download','first_mcp_ms','last_mcp_ms','mcp_outcomes','final_chars','actions','recipe_steps','artifacts','cues','title_language','exact','sync','denied')
        $fields=@('schema','nonce','source','original_source','mode','state','model_status','model_release','recipe_codes','error_kind','result_code','trace')+$nums
        if((@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($fields|Sort-Object)-join ',') -or $v.schema -cne 'TTV-BRAIN-HANDOFF-V1' -or $v.nonce -cne $nonce -or $v.source -cne $commit -or $v.original_source -cnotmatch '^[a-f0-9]{40}$'){throw 'BRAIN_HANDOFF_SCHEMA'}
        if($v.mode -cnotmatch '^(LIVE|REPLAY)$' -or $v.state -cnotmatch '^(MODEL_REPORT_PRESENT|MODEL_REPORT_MISSING)$' -or $v.error_kind -cnotmatch '^(NONE|KEYERROR|VALUEERROR|TYPEERROR|NAMEERROR|ATTRIBUTEERROR|OSERROR|PERMISSIONERROR|FILENOTFOUNDERROR|RUNTIMEERROR|TIMEOUTERROR|UNICODEERROR|JSONDECODEERROR|OTHER_ERROR)$' -or $v.result_code -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'BRAIN_HANDOFF_ENUM'}
        if($v.model_status -cnotmatch '^(CANDIDATE_DOWNLOADED|NO_PLAUSIBLE_CANDIDATE|ACCESS_BLOCKED|AUTH_REQUIRED|DOWNLOAD_FAILED|TOOL_UNAVAILABLE|UNKNOWN|NOT_REPORTED)$' -or $v.model_release -cnotmatch '^(EXACT_METADATA|EVIDENCED_COMPATIBLE|UNKNOWN|CONFLICT|NOT_REPORTED)$'){throw 'BRAIN_HANDOFF_MODEL_ENUM'}
        if($v.recipe_codes -isnot [array] -or @($v.recipe_codes).Count -gt 64){throw 'BRAIN_HANDOFF_RECIPE_COUNT'}
        foreach($x in $v.recipe_codes){if($x -isnot [string] -or $x -cnotmatch '^(LIST_TASK_TAB|NAVIGATE_PROVIDER|QUERY_TITLE_YEAR|FILTER_ENGLISH|MATCH_RELEASE|CHECK_DETAIL|BIND_CANDIDATE|DOWNLOAD_ONCE|COMPACT_DOM|AVOID_REPEAT_SNAPSHOT|STOP_ON_DENIAL|MARK_UNKNOWN_METADATA|CHECK_TIMELINE|HOST_VERIFY_FILE|FINAL_REPORT)$'){throw 'BRAIN_HANDOFF_RECIPE_CODE'}}
        if($v.mode -ceq 'REPLAY' -and ($manifest.arguments -notcontains '-ReplayBT04' -or $v.original_source -cne '4cd3124ac8c7102028ff0b1f079a5b3b522b15c9')){throw 'BRAIN_HANDOFF_REPLAY_DRIFT'}
        if($v.mode -ceq 'LIVE' -and ($manifest.arguments -contains '-ReplayBT04' -or $v.original_source -cne $commit)){throw 'BRAIN_HANDOFF_LIVE_DRIFT'}
        foreach($key in $nums){if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 2147483647){throw 'BRAIN_HANDOFF_NUM'}}
        if($v.trace -isnot [array] -or @($v.trace).Count -gt 2048 -or @($v.trace).Count -gt $v.events){throw 'BRAIN_HANDOFF_COUNT'}
        foreach($line in $v.trace){if($line -isnot [string] -or $line -cnotmatch '^[0-9]{1,8}:(-1|[0-9]{1,9}):(LIST_PAGES|SELECT_PAGE|NAVIGATE_PAGE|TAKE_SNAPSHOT|CLICK|FILL|PRESS_KEY|WAIT_FOR|EVALUATE_SCRIPT|READ_FILE|WRITE_FILE|RUN_SHELL_COMMAND|EXECUTE_COMMAND|LIST_NETWORK_REQUESTS|CALL_MCP_TOOL):(ERROR|OUTPUT|CALL)$'){throw 'BRAIN_HANDOFF_ROW'}}
        Write-Output ('HOSTOPS_BRAIN_HANDOFF_JSON='+($v|ConvertTo-Json -Depth 5 -Compress))
        Write-Output 'HOSTOPS_BRAIN_REPORT_FILE_VERIFIED'
    }
    if ($receipt.result -cne 'SUCCESS') {
        Write-Output 'HOSTOPS_OWNER_OPS=FAILED_NO_RETRY_PRIVATE_LOG'
        if ($receipt.operation -ceq 'owner-srt-parser-install') {
            $diagFile=Join-Path $outbox ('srt-parser-hold-'+$nonce+'.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-SRT-INSTALL-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                        Write-Output ('HOSTOPS_SRT_INSTALL_HOLD='+$diag.reason)
                    }
                }
            }
        }
        if ($receipt.diagnostic -cmatch '^OWNER_FULL_DIAG_FAILURE_PHASE=(REPLACE_FILES|OFFLINE_IMPORT|FRESH_OWNER_START|FULL_LOG_VERIFY)$') {
            Write-Output $receipt.diagnostic
        }
        if ($receipt.operation -ceq 'owner-g1-186-install') {
            $diagFile=Join-Path $outbox ('g1-186-hold-' + $nonce + '.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-G1-INSTALL-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,80}$') {
                        Write-Output ('HOSTOPS_G1_INSTALL_HOLD=' + $diag.reason)
                    }
                }
            }
        }
        if ($receipt.operation -ceq 'owner-current-film-retest-reset') {
            $diagFile=Join-Path $outbox ('retest-hold-'+$nonce+'.json')
            if (Test-Path -LiteralPath $diagFile -PathType Leaf) {
                $item=Get-Item -LiteralPath $diagFile -Force
                if ($item.Length -le 512 -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $diag=Get-Content -LiteralPath $diagFile -Raw | ConvertFrom-Json
                    if ($diag.schema -ceq 'TTV-RETEST-HOLD-V1' -and $diag.nonce -ceq $nonce -and $diag.reason -cmatch '^[A-Z0-9_]{3,100}$') {
                        Write-Output ('HOSTOPS_RETEST_HOLD='+$diag.reason)
                    }
                }
            }
        }
        throw 'HOSTOPS_OWNER_OPS_OWNER_TASK_FAILED'
    }
    if ($receipt.operation -ceq 'owner-subtitle-reset-reconcile' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('reset-reconcile-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-RESET-RECONCILE-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $v.phase -cnotmatch '^[A-Z_]{3,80}$' -or $v.task -cnotin @('Running','Ready','Disabled','Unknown')){throw 'RESET_RECONCILE_UNBOUND'}
        foreach($key in @('reason','phase','task','cache','p2','inbox')){Write-Output ('RESET_RECONCILE_'+$key.ToUpperInvariant()+'='+$v.$key)}
    }
    if ($receipt.operation -ceq 'report-bridge-api-bt18') {
        $file=Join-Path $outbox ('report-bridge-api-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'RB_API_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-RB02-API-OWNER-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.original_source -cne 'ad010d992cd69cec1dc28185d538392efe8e04fe' -or $v.original_nonce -cne '25e73e80cfce49728e4f6c1402e6cefb' -or $v.state -cnotin @('HOLD','API_UPLOAD_VERIFIED') -or $v.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $v.tests -cnotin @('NOT_RUN','PASS','FAIL') -or $v.desktop_before -lt 0 -or $v.desktop_after -lt 0){throw 'RB_API_RECEIPT_BINDING'}
        if($v.state -ceq 'API_UPLOAD_VERIFIED'){
            if($v.tests -cne 'PASS' -or $v.reason -cne 'NONE' -or $v.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.file_count -lt 6 -or $v.file_count -gt 100 -or $v.bytes -le 0 -or $v.bytes -gt 5242880){throw 'RB_API_RECEIPT_RESULT'}
            if($v.probe_sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.desktop_before -ne 0 -or $v.desktop_after -ne 0){throw 'RB_API_DESKTOP_OFF_PROOF_INVALID'}
            Write-Output ('RB_API_PROBE_NONCE='+$nonce)
            Write-Output ('RB_API_PROBE_SHA256='+$v.probe_sha256)
            Write-Output ('RB_API_ZIP_SHA256='+$v.sha256)
            Write-Output ('RB_API_FILE_COUNT='+[int]$v.file_count)
            Write-Output ('RB_API_ZIP_BYTES='+[long]$v.bytes)
        } elseif($v.reason -ceq 'NONE'){throw 'RB_API_RECEIPT_HOLD_REASON'}
        Write-Output ('RB_API_TESTS='+$v.tests)
        Write-Output ('RB_API_DESKTOP_BEFORE='+[int]$v.desktop_before)
        Write-Output ('RB_API_DESKTOP_AFTER='+[int]$v.desktop_after)
        Write-Output ('RB_API_STATE='+$v.state)
        Write-Output ('RB_API_REASON='+$v.reason)
    }
    if ($receipt.operation -ceq 'report-bridge-bt18') {
        $file=Join-Path $outbox ('report-bridge-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'RB_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-REPORT-BRIDGE-OWNER-V1' -or $v.nonce -cne $nonce -or $v.source_commit -cne $commit -or $v.original_source -cne 'ad010d992cd69cec1dc28185d538392efe8e04fe' -or $v.original_nonce -cne '25e73e80cfce49728e4f6c1402e6cefb' -or $v.state -cnotin @('HOLD','LOCAL_EXPORT_PASS') -or $v.reason -cnotin @('INBOX_NOT_VISIBLE','INBOX_AMBIGUOUS','EXPORT_FAILED','NONE')){throw 'RB_RECEIPT_BINDING'}
        if($v.state -ceq 'LOCAL_EXPORT_PASS'){
            if($v.reason -cne 'NONE' -or $v.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.file_count -lt 6 -or $v.file_count -gt 100 -or $v.bytes -le 0 -or $v.bytes -gt 201326592){throw 'RB_RECEIPT_RESULT'}
            Write-Output ('RB_OWNER_ZIP_SHA256='+$v.sha256)
            Write-Output ('RB_OWNER_FILE_COUNT='+[int]$v.file_count)
            Write-Output ('RB_OWNER_ZIP_BYTES='+[long]$v.bytes)
        } elseif($v.reason -ceq 'NONE'){throw 'RB_RECEIPT_HOLD_REASON'}
        Write-Output ('RB_OWNER_STATE='+$v.state)
        Write-Output ('RB_OWNER_REASON='+$v.reason)
    }
    if ($receipt.operation -ceq 'owner-source-inventory-readonly') {
        $file=Join-Path $outbox ('source-inventory-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'SOURCE_INVENTORY_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-OWNER-SOURCE-INVENTORY-V1' -or $v.nonce -cne $nonce){throw 'SOURCE_INVENTORY_RECEIPT_BINDING'}
        $expected=@('poc/p2-aisub/assumed_source_handoff.py','poc/p2-aisub/automatic_lean120_worker.py','poc/p2-aisub/cached_en_direct_handoff.py','poc/p2-aisub/cue_pipeline.py','poc/p2-aisub/lan_revision_feed.py','poc/p2-aisub/lean120_api.py','poc/p2-aisub/p4_tls.py','poc/p2-aisub/paired_activation.py','poc/p2-aisub/progressive_handoff.py','poc/p2-aisub/revision_delivery.py','poc/p2-aisub/translator_gateway.py','poc/p2-aisub/verified_source_manifest.py','poc/p2-aisub/verified_vietsub_ready.py','poc/p2-sub-discovery/agy_opensubtitles_acquisition.py','poc/p2-sub-discovery/agy_owner_warm_session.py','poc/p2-sub-discovery/agy_v13_browser_evidence.py','poc/p2-sub-discovery/agy_v13_native_producer.py','poc/p2-sub-discovery/automatic_vietsub_flow.py','poc/p2-sub-discovery/brain_english_inbox.py','poc/p2-sub-discovery/dual_subtitle_catalog.py','poc/p2-sub-discovery/local_en_direct.py','poc/p2-sub-discovery/matcher.py','poc/p2-sub-discovery/opensubtitles.py','poc/p2-sub-discovery/owner_full_flow_snapshot_v4.py','poc/p2-sub-discovery/owner_g2_discovery.py','poc/p2-sub-discovery/owner_g2_inbox.py','poc/p2-sub-discovery/owner_g2_support.py','poc/p2-sub-discovery/owner_g2_submit.py','poc/p2-sub-discovery/owner_movie_handoff.py','poc/p2-sub-discovery/owner_p3_p4_diagnostics.py','poc/p2-sub-discovery/owner_p3_p4_entrypoint.py','poc/p2-sub-discovery/owner_p3_p4_policy_r0.py','poc/p2-sub-discovery/owner_p3_p4_private_policy.py','poc/p2-sub-discovery/owner_p3_p4_runtime.py','poc/p2-sub-discovery/owner_r2_progressive_registry.py','poc/p2-sub-discovery/owner_r2_progressive_worker.py','poc/p2-sub-discovery/owner_r2_verified_processor.py','poc/p2-sub-discovery/owner_selected_file_resolver.py','poc/p2-sub-discovery/owner_session_bridge.py','poc/p2-sub-discovery/owner_torrserver_readonly.py','poc/p2-sub-discovery/owner_torrserver_embedded_en.py','poc/p2-sub-discovery/owner_torrserver_ffp_tracks.py','poc/p2-sub-discovery/owner_torrserver_subs.py','poc/p2-sub-discovery/owner_vietsub_pipeline.py','poc/p2-sub-discovery/p3_ingress_telemetry.py','poc/p2-sub-discovery/p3_owner_current_redmi.py','poc/p2-sub-discovery/p3_owner_replay_journal.py','poc/p2-sub-discovery/p3_owner_state_wiring.py','poc/p2-sub-discovery/p3_owner_state_wiring_r0.py','poc/p2-sub-discovery/p3_owner_state_wiring_r2.py','poc/p2-sub-discovery/p3_p4_media_key.py','poc/p2-sub-discovery/p3_p4_ready_registry.py','poc/p2-sub-discovery/p3_p4_shared_https_route.py','poc/p2-sub-discovery/p3_p4_shared_https_route_r0.py','poc/p2-sub-discovery/p3_redmi_current_state.py','poc/p2-sub-discovery/p3_signed_playback_signal.py','poc/p2-sub-discovery/p3_signed_signal_to_owner.py','poc/p2-sub-discovery/timed_translation.py','poc/p2-sub-discovery/translation_api_contract.py','poc/p2-sub-discovery/trusted_playback_to_owner.py','poc/p2-sub-discovery/verified_v3_processor.py','poc/p2-sub-discovery/vi_en_fallback.py','poc/p2-source/owner_movie_handoff.py','poc/p3-vietsub-trigger/activation_gate.py','poc/p2-aisub/translator_profile.json','poc/p2-sub-discovery/owner_embedded_smart_seek.py','poc/p2-aisub/voiceover_audio_lane.py','poc/p2-aisub/voiceover_audio_store.py','poc/p2-aisub/voiceover_fanout.py','poc/p2-aisub/voiceover_revision.py','poc/p2-aisub/voiceover_signed_offer.py','poc/p2-aisub/voiceover_vieneu.py')
        $keys=@($v.modules.PSObject.Properties.Name)
        if((($keys|Sort-Object) -join ',') -cne (($expected|Sort-Object) -join ',')){throw 'SOURCE_INVENTORY_SCOPE'}
        foreach($key in $expected){
            $digest=$v.modules.$key
            if($digest -cnotmatch '\A(?:MISSING|[a-f0-9]{40})\z'){throw 'SOURCE_INVENTORY_HASH_INVALID'}
            Write-Output ('OWNER_SOURCE_BLOB='+$key+'='+$digest)
        }
        $labels=@('g2-delta-before','g2-delta-after','g2-finalize-before','g2-finalize-after','flow3-overlay-before','flow3-overlay-after','flow3-dual-before','flow3-dual-after')
        if(((@($v.bridge_history.PSObject.Properties.Name)|Sort-Object) -join ',') -cne (($labels|Sort-Object) -join ',')){throw 'SOURCE_HISTORY_SCOPE'}
        foreach($key in $labels){
            $values=@($v.bridge_history.$key)
            if($values.Count -gt 8){throw 'SOURCE_HISTORY_COUNT'}
            foreach($digest in $values){
                if($digest -cnotmatch '\A[a-f0-9]{40}\z'){throw 'SOURCE_HISTORY_HASH'}
                Write-Output ('OWNER_BRIDGE_HISTORY='+$key+'='+$digest)
            }
        }
        foreach($field in @('inflight_count','active_lock_count')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt -1 -or [long]$v.$field -gt 1000000){throw 'SOURCE_INVENTORY_STATE_COUNT_INVALID'}
            Write-Output ('OWNER_SOURCE_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
        Write-Output 'OWNER_SOURCE_INVENTORY_READONLY_VERIFIED'
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly') {
        $file=Join-Path $outbox ('breeder-checkpoint-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BREEDER_CHECKPOINT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-BREEDER-CHECKPOINT-READ-V1' -or $v.nonce -cne $nonce){throw 'BREEDER_CHECKPOINT_RECEIPT_INVALID'}
        foreach($field in @('status','final','first_origin','p4_cursor_source')){
            if($v.$field -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BREEDER_CHECKPOINT_CODE_INVALID'}
            Write-Output ('BREEDER_CHECKPOINT_'+$field.ToUpperInvariant()+'='+$v.$field)
        }
        foreach($field in @('en_cues','revision','windows','translated_cues','post_resume_revision_200','post_resume_revision_204','original_claims','original_done','original_blocked','new_session_events')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1000000){throw 'BREEDER_CHECKPOINT_COUNT_INVALID'}
            Write-Output ('BREEDER_CHECKPOINT_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly' -and $v.status -cin @('QA_STRUCTURE_VERIFIED','QA_EXPORT_READY')) {
        foreach($field in @('question','negation','numeric','compression','expansion','cpl42','cps17','cps30','lines2','unchanged','risk_cues')){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1240){throw 'BREEDER_QA_COUNT_INVALID'}
            Write-Output ('BREEDER_QA_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-checkpoint-readonly' -and $v.status -clike 'BENCH_*' -and $v.PSObject.Properties['medium_ms']) {
        foreach($tag in @('baseline','medium','neon')){
            foreach($key in @('ms','cues','cps17','cps30','cpl42','literal','lines2','route')){
                $field=$tag+'_'+$key
                if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 1000000){throw 'BENCH_COUNT_INVALID'}
                Write-Output ('BREEDER_BENCH_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-breeder-en-resume') {
        $file=Join-Path $outbox ('breeder-en-resume-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'BREEDER_RESUME_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if($v.schema -cne 'TTV-BREEDER-EN-RESUME-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.requeued -isnot [bool] -or $v.owner_ready -isnot [bool]){throw 'BREEDER_RESUME_RECEIPT_INVALID'}
        Write-Output ('BREEDER_EN_RESUME='+$v.status)
        Write-Output ('BREEDER_EN_EVENT_REQUEUED='+$v.requeued)
        Write-Output ('BREEDER_EN_OWNER_READY='+$v.owner_ready)
    }
    if ($receipt.operation -ceq 'owner-u5-p4-source-audit') {
        $f=Join-Path $outbox ('u5-p4-source-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'U5_AUDIT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-U5-P4-SOURCE-AUDIT-V1' -or $v.nonce -cne $nonce -or $v.event -cnotin @('UNVERIFIED','UNIQUE','MISSING','AMBIGUOUS') -or $v.p2 -cnotin @('UNVERIFIED','DONE','PENDING','BLOCKED','REVIEW') -or $v.en -cnotin @('UNVERIFIED','CACHE','ACQUIRED_OR_STAGED','LOCAL','SIDECAR') -or $v.log -cnotin @('UNVERIFIED','BOUND_NONOVERLAP','BOUND_CONCURRENT','MISSING_OR_AMBIGUOUS')){throw 'U5_AUDIT_RECEIPT_SCOPE'}
        foreach($field in @('activation','feed','registry','bridge')){
            if($v.$field -cnotmatch '^(MISSING|[a-f0-9]{40})$'){throw 'U5_AUDIT_SOURCE_HASH_INVALID'}
        }
        foreach($field in @('activation','feed','registry','bridge','event','p2','en','log')){Write-Output ('U5_OWNER_AUDIT_'+$field.ToUpperInvariant()+'='+$v.$field)}
        if($v.PSObject.Properties['p4_scope']){
            if($v.p4_scope -cnotin @('UNVERIFIED','EVENT_PLUS_UNBOUND_TAIL') -or $v.reason -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_P4_READBACK_INVALID'}
            Write-Output ('U5_P4_SCOPE='+$v.p4_scope)
            foreach($field in @('activate_200','revision_200','revision_204','source_hold','activate_rejected')){
                if($v.$field -isnot [ValueType] -or [long]$v.$field -lt 0 -or [long]$v.$field -gt 10000000){throw 'U5_P4_COUNT_INVALID'}
                Write-Output ('U5_P4_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
            }
            Write-Output ('U5_P4_REASON='+$v.reason)
        }
        if($v.PSObject.Properties['cold_frames']){
            foreach($frame in @($v.cold_frames)){
                if($frame -cnotmatch '^[A-Za-z0-9_]{1,64}\.py:[0-9]{1,6}:[A-Za-z0-9_]{1,64}$'){throw 'U5_COLD_FRAME_INVALID'}
                Write-Output ('U5_COLD_FRAME='+$frame)
            }
            foreach($field in @('cold_type','cold_code')){
                if($v.$field -cnotmatch '^[A-Za-z0-9_]{1,100}$'){throw 'U5_COLD_CODE_INVALID'}
                Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
            }
            Write-Output ('U5_NATIVE_COUNT='+[int]$v.native_count)
            if($v.native_count -eq 1){
                foreach($field in @('native_artifact','native_evidence','native_verified','native_index')){
                    if($v.$field -notin @(0,1)){throw 'U5_NATIVE_FLAG_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
                foreach($field in @('native_status','native_reason')){
                    if($v.$field -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_NATIVE_CODE_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
                }
            }
        }
        if($v.PSObject.Properties['release_probe']){
            if($v.release_probe -cnotin @('COMPLETE','UNVERIFIED')){throw 'U5_RELEASE_PROBE_INVALID'}
            Write-Output ('U5_RELEASE_PROBE='+$v.release_probe)
            if($v.release_probe -ceq 'COMPLETE'){
                foreach($field in @('release_gate','release_title_equal','release_target_breeder','release_selected_breeder','release_detail_breeder_2026','release_detail_title_match','release_row_title_match','release_row_year_conflict','release_artifact_digest_ok','release_timeline_ok')){
                    if($v.$field -notin @(0,1)){throw 'U5_RELEASE_FLAG_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
                foreach($field in @('release_target_year','release_selected_year')){
                    if($v.$field -isnot [ValueType] -or [int]$v.$field -lt 0 -or [int]$v.$field -gt 2100){throw 'U5_RELEASE_YEAR_INVALID'}
                    Write-Output ('U5_'+$field.ToUpperInvariant()+'='+[int]$v.$field)
                }
            }
        }
        if($v.PSObject.Properties['year_fix_reason']){
            if($v.year_fix_reason -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.year_fix_shape -cnotmatch '^[A-Za-z0-9 :()\[\],.\-_|]{1,100}$'){throw 'U5_YEAR_FIX_DETAIL_INVALID'}
            Write-Output ('U5_YEAR_FIX_REASON='+$v.year_fix_reason)
            Write-Output ('U5_YEAR_FIX_SHAPE='+$v.year_fix_shape)
        }
        if($v.PSObject.Properties['year_fix_baseline']){
            if($v.year_fix_module -cnotmatch '^(MISSING|[a-f0-9]{40})$'){throw 'U5_YEAR_FIX_MODULE_INVALID'}
            Write-Output ('U5_YEAR_FIX_MODULE='+$v.year_fix_module)
            foreach($field in @('year_fix_baseline','year_fix_candidate','year_fix_regression')){
                if($v.$field -cnotin @('UNVERIFIED','UNEXPECTED_PASS','EXPECTED_REJECTION','PASS','REJECTED','FAIL')){throw 'U5_YEAR_FIX_INVALID'}
                Write-Output ('U5_'+$field.ToUpperInvariant()+'='+$v.$field)
            }
        }
        if($v.PSObject.Properties['cold_counts']){
            if($v.cold_reason -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'U5_COLD_REASON_INVALID'}
            Write-Output ('U5_COLD_REASON='+$v.cold_reason)
            Write-Output ('U5_COLD_LIVE='+[int][bool]$v.PSObject.Properties['cold_live'])
            foreach($field in @('p2_start','p2_complete','blocked','transient','en_cache','final_reuse')){
                if(!$v.cold_counts.PSObject.Properties[$field] -or $v.cold_counts.$field -isnot [ValueType] -or [long]$v.cold_counts.$field -lt 0 -or [long]$v.cold_counts.$field -gt 10000000){throw 'U5_COLD_COUNT_INVALID'}
                Write-Output ('U5_COLD_'+$field.ToUpperInvariant()+'='+[long]$v.cold_counts.$field)
            }
        }
        if($v.PSObject.Properties['event_markers'] -and $v.PSObject.Properties['tail_markers']){
            foreach($scopeName in @('event','tail')){
                $counts=$v.($scopeName+'_markers')
                foreach($field in @('checkpoint_ready','checkpoint_pending','en_index_missing','ready_deferred','progressive_hold','final_reused','registry_missing','media_mismatch','flow_unbound')){
                    if(!$counts.PSObject.Properties[$field] -or $counts.$field -isnot [ValueType] -or [long]$counts.$field -lt 0 -or [long]$counts.$field -gt 10000000){throw 'U5_MARKER_COUNT_INVALID'}
                    Write-Output ('U5_'+$scopeName.ToUpperInvariant()+'_'+$field.ToUpperInvariant()+'='+[long]$counts.$field)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-reference-readout' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-readout-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.prior -cnotmatch '^[a-f0-9]{32}$' -or $v.type -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or $v.reason -cnotmatch '^[A-Z_]{2,64}$' -or [int]$v.line -lt 0 -or [int]$v.line -gt 200){throw 'AVD07_READOUT_INVALID'}
        Write-Output ('AVD07_EXCEPTION='+$v.type)
        Write-Output ('AVD07_SOURCE_LINE='+$v.line)
        Write-Output ('AVD07_REASON='+$v.reason)
        Write-Output ('AVD07_ARTIFACTS_REF_PROFILE_DEMO='+[int][bool]$v.reference+[int][bool]$v.profile+[int][bool]$v.demo)
    }
    if ($receipt.operation -ceq 'owner-embedded-live-readonly' -and $receipt.result -ceq 'SUCCESS') {
        $file=Join-Path $outbox ('embedded-live-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EMBEDDED_READ_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce){throw 'EMBEDDED_READ_NONCE'}
        $enums=@{
          scope=@('UNVERIFIED','NO_UNIQUE_MANUAL_EVENT','MULTIPLE_MANUAL_EVENTS','UNIQUE_RECENT_MANUAL','NO_UNIQUE_F3_EVENT','MULTIPLE_F3_EVENTS','UNIQUE_RECENT_F3','UNIQUE_HISTORICAL_MANUAL','PARTIAL_READ','READ_ERROR')
          event=@('NONE','PENDING','REVIEW','BLOCKED','DONE');retry=@('NONE','EMBEDDED','PREPROVIDER','CLAIMED')
          mode=@('NONE','EMBEDDED','AUTO_OR_OTHER','F3')
          p4=@('NONE','OTHER','ACTIVATE_OK','P4_ASSUMED_SOURCE_MISSING','P3_READY_NO_CURRENT_ACCEPTED_SOURCE','P4_PROGRESSIVE_FEED_BIND_FAILED','P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ROLLING_TV_SESSION_CHANGED','P3_READY_CURRENT_MEDIA_OR_CONSENT_CHANGED','UNCLASSIFIED')
          layout=@('UNVERIFIED','SINGLE','MULTI');cache=@('UNVERIFIED','METADATA_OK')
          header=@('UNKNOWN','COLD','WARM');tail=@('UNKNOWN','COLD','WARM')
        }
        foreach($k in $enums.Keys){if($v.$k -cnotin $enums[$k]){throw 'EMBEDDED_READ_ENUM'};Write-Output ('EMBEDDED_'+$k.ToUpperInvariant()+'='+$v.$k)}
        if($v.reason -cnotmatch '^(NONE|SMART_SEEK_[A-Z0-9_]{1,80})$'){throw 'EMBEDDED_READ_REASON_INVALID'}
        Write-Output ('EMBEDDED_CAPTURE_REASON='+$v.reason)
        if($v.block_reason -cnotmatch '^(NONE|UNCLASSIFIED|INVALID_VINT|TRUNCATED_EBML|UNKNOWN_ELEMENT_SIZE|(?:SMART_SEEK|AUTO_LEAN120|LEAN120|P4|VOICEOVER|V3|DUAL|AGY|OWNER_BRIDGE|BAD_SUBTITLE|TV_SUBTITLE)_[A-Z0-9_]{1,80})$'){throw 'EMBEDDED_BLOCK_REASON_INVALID'}
        Write-Output ('EMBEDDED_BLOCK_REASON='+$v.block_reason)
        if($v.key_read -cnotin @('UNVERIFIED','ADB_MISSING','ADB_NOT_RUNNING','DEVICE_UNBOUND','DEVICE_MISMATCH','PREFS_UNAVAILABLE','SOURCE_KEY_NOT_UNIQUE','NATIVE_SOURCE_MATCH')){throw 'EMBEDDED_KEY_READ_INVALID'}
        if($v.block_type -cnotin @('UNKNOWN','SmartSeekUnavailable','ValueError','TypeError','KeyError','OSError','RuntimeError','TimeoutError','FileNotFoundError','PermissionError','P3ReadyRejected','Lean120PreflightUnavailable','JSONDecodeError','HTTPError','URLError','AttributeError','IndexError')){throw 'EMBEDDED_BLOCK_TYPE_INVALID'}
        if($v.block_site -cnotin @('UNKNOWN','run_claimed','selected_media','_embedded_step','capture_embedded','selected_capture','capture','_cue','get','read_index','_range','_track','translate_segments','prepare_segments','aggregate_segments','_validate_capture','save_capture','read_segments','run_embedded_segment','_run','commit','_committed_revision','_current','refresh','deliver','publish','_resolve_embedded','verify_mode')){throw 'EMBEDDED_BLOCK_SITE_INVALID'}
        Write-Output ('EMBEDDED_KEY_READ='+$v.key_read)
        Write-Output ('EMBEDDED_BLOCK_TYPE='+$v.block_type)
        Write-Output ('EMBEDDED_BLOCK_SITE='+$v.block_site)
        if($v.PSObject.Properties.Name -contains 'block_line'){
          if($v.block_line -isnot [ValueType] -or [long]$v.block_line -lt -1 -or [long]$v.block_line -gt 2000){throw 'EMBEDDED_BLOCK_LINE_INVALID'}
          Write-Output ('EMBEDDED_BLOCK_LINE='+[long]$v.block_line)
        }
        foreach($field in @('layout_fields','layout_total','layout_fallback','layout_match')){
          if($v.PSObject.Properties.Name -contains $field){
            if($v.$field -isnot [ValueType] -or [long]$v.$field -lt -1 -or [long]$v.$field -gt 5){throw 'EMBEDDED_LAYOUT_FIELD_INVALID'}
            Write-Output ('EMBEDDED_'+$field.ToUpperInvariant()+'='+[long]$v.$field)
          }
        }
        foreach($k in @('en','index','segments','vi_committed','pieces','complete','claims','dispatches','search_markers','event_steps','event_en','event_vi','pid_p4_activate','pid_p4_200','pid_p4_204','en_near','vi_near','index_near','en_end_ms','vi_end_ms','voice_near','voice_end_ms','voice_a_ready','voice_b_ready','voice_a_near','voice_b_near','voice_a_bad','voice_b_bad','voice_a_end_ms','voice_b_end_ms','voice_a_missing_ms','voice_b_missing_ms','pid_voice_fail','pid_voice_partial','pid_voice_yield','pid_voice_register_fail','trace_read_ok','pid_voice_manifest','pid_voice_wav','pid_voice_source_hold','pid_voice_verify_hold','voice_a_sample','voice_b_sample','voice_a_build_ms','voice_b_build_ms','voice_a_audio_ms','voice_b_audio_ms','voice_a_inflight','voice_b_inflight','voice_a_prefix_ms','voice_b_prefix_ms','history_claims','voice_b_total','voice_b_verified','voice_b_60_ready','voice_b_60_total','voice_b_120_ready','voice_b_120_total','new_wav_count','new_wav_build_ms','new_wav_audio_ms','cunk_new_wav_count','cunk_new_wav_build_ms','cunk_new_wav_audio_ms','bench_candidates','bench_age_ms','bench_en_ms','bench_first_segment_ms','bench_vi_ms','bench_wav_ms','bench_wav_start_ms','bench_prior_en','bench_prior_vi','bench_prior_wav','bench_first_wav_build_ms','bench_first_wav_duration_ms','bench_event_new','bench_voice_a','bench_voice_b','bench_exact_new_count','bench_exact_build_ms','bench_exact_audio_ms','bench_tv_overlay_ms','bench_tv_audio_marks','bench_tv_log_read','ffv_step_count','ffv_first_capture_ms','ffv_first_translate_ms','ffv_first_new_en','ffv_progress_retry','ffv_first_en_count','ffv_first_segment_count','ffv_capture_sum_ms','ffv_translate_sum_ms','f3_capture2_ms','f3_capture2_count','f3_en128_ms','f3_segment2_ms','f3_segment2_count','f3_vi2_first_ms','f3_vi2_last_ms','f3_vi2_batches','f3_step2_capture_ms','f3_step2_translate_ms','f3_step2_new_en','f3_step3_capture_ms','f3_step3_translate_ms','f3_step3_new_en') ){
          if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 10000000){throw 'EMBEDDED_READ_COUNT'}
          Write-Output ('EMBEDDED_'+$k.ToUpperInvariant()+'='+[long]$v.$k)
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-p2-idle-readout' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-p2-idle-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce){throw 'AVD07_IDLE_RECEIPT_INVALID'}
        foreach($key in @('locks','old_locks','markers','old_markers','committed','ready','uncertain','inbox','browser')){
            $n=[int]$v.$key
            if($n -lt 0 -or $n -gt 100000){throw 'AVD07_IDLE_COUNT_INVALID'}
            Write-Output ('AVD07_P2_'+$key.ToUpperInvariant()+'='+$n)
        }
    }
    if ($receipt.operation -ceq 'owner-avd07-reference-demo' -and $receipt.result -ceq 'SUCCESS') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('avd07-reference-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('PASS','FAILED','MISSING') -or $v.error -cnotmatch '^(NONE|AVD07_[A-Z_]+)$'){throw 'AVD07_RECEIPT_INVALID'}
        Write-Output ('AVD07_REFERENCE_STATUS='+$v.status)
        Write-Output ('AVD07_REFERENCE_ERROR='+$v.error)
        if($v.PSObject.Properties.Name -contains 'stage'){
            if($v.stage -cnotin @('RECONCILE','REFERENCE','ENCODER','SYNTHESIS','RESULT','DONE') -or $v.exception -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or $v.python_type -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,80}$' -or [int]$v.line -lt 0 -or [int]$v.line -gt 300 -or [int]$v.python_line -lt 0 -or [int]$v.python_line -gt 200){throw 'AVD07_DIAGNOSTIC_INVALID'}
            Write-Output ('AVD07_STAGE='+$v.stage)
            Write-Output ('AVD07_PS_EXCEPTION='+$v.exception+' LINE='+$v.line)
            Write-Output ('AVD07_PY_EXCEPTION='+$v.python_type+' LINE='+$v.python_line)
        }
        if($v.PSObject.Properties.Name -contains 'encoder_sha256' -and $v.encoder_sha256 -cmatch '^[a-f0-9]{64}$'){Write-Output ('AVD07_ENCODER_SHA256='+$v.encoder_sha256)}
        if($v.status -ceq 'PASS'){
            if($v.reference_sha256 -cnotmatch '^[a-f0-9]{64}$' -or $v.profile_sha256 -cnotmatch '^[a-f0-9]{64}$' -or [long]$v.samples -le 4800){throw 'AVD07_PROFILE_RECEIPT_INVALID'}
            Write-Output ('AVD07_PROFILE_SHA256='+$v.profile_sha256)
            Write-Output ('AVD07_DEMO_SAMPLES='+$v.samples)
            Write-Output ('AVD07_DEMO_FOLDER=TorrentTV-AVD07-'+$nonce)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-preset-audit' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('avd07-preset-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.result -cnotmatch '^AVD07_PRESET_(PRESENT|ABSENT)_SDK385_ASSET_[a-f0-9]{64}$'){throw 'AVD07_PRESET_RECEIPT_INVALID'}
        Write-Output $v.result
    }
    if ($receipt.operation -ceq 'owner-vieneu-clone-preflight' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('clone-preflight-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.result -cnotmatch '^CLONE_PREFLIGHT_SPEAKER[01]_DENOISER[01]_CODEC_ENCODE[01]_DEPS[01]$'){throw 'CLONE_PREFLIGHT_RECEIPT_INVALID'}
        Write-Output $v.result
    }
    if ($receipt.operation -ceq 'owner-av-lab-v1' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('av-lab-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('COMPLETE','FAILED') -or $v.stage -cnotin @('PROVISION','SYNTHESIS','DONE') -or $v.error -cnotmatch '^(NONE|AV_LAB_[A-Z_]+)$'){throw 'AV_LAB_RECEIPT_INVALID'}
        Write-Output ('AV_LAB_STATUS='+$v.status)
        Write-Output ('AV_LAB_STAGE='+$v.stage)
        Write-Output ('AV_LAB_ERROR='+$v.error)
        foreach($k in @('profiles','cues','natural','adaptive','fit','rewrite','ffmpeg_missing','overrun')){
            if($v.$k -isnot [ValueType] -or [int]$v.$k -lt 0 -or [int]$v.$k -gt 16){throw 'AV_LAB_COUNT_INVALID'}
            Write-Output ('AV_LAB_'+$k.ToUpperInvariant()+'='+[int]$v.$k)
        }
        if($v.status -cne 'COMPLETE'){throw 'AV_LAB_RUN_FAILED'}
    }
    if ($receipt.operation -ceq 'owner-av04-adaptive-demo' -and $receipt.result -ceq 'SUCCESS') {
        $f=Join-Path $outbox ('av04-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.nonce -cne $nonce -or $v.status -cnotin @('COMPLETE','PARTIAL','FAILED') -or $v.error -cnotmatch '^(NONE|AV04_[A-Z_]+)$'){throw 'AV04_RECEIPT_INVALID'}
        Write-Output ('AV04_STATUS='+$v.status)
        Write-Output ('AV04_ERROR='+$v.error)
        foreach($key in @('video','fit','rewritten','unresolved','reused')){
            if($v.$key -isnot [ValueType] -or [int]$v.$key -lt 0 -or [int]$v.$key -gt 16){throw 'AV04_COUNT_INVALID'}
            Write-Output ('AV04_'+$key.ToUpperInvariant()+'='+[int]$v.$key)
        }
        foreach($r in @($v.rows)){
            if($r.ref -cnotmatch '^(TVHay|Thu-Hien)-[12]$' -or $r.cue -notin @(1,2,3,4) -or $r.action -cnotin @('REWRITE_FIT','UNRESOLVED')){throw 'AV04_ROW_INVALID'}
            foreach($key in @('before','budget','after','attempts','rate')){if($r.$key -isnot [ValueType] -or $r.$key -lt 0 -or $r.$key -gt 60000){throw 'AV04_VALUE_INVALID'}}
            Write-Output ('AV04_CUE='+($r|ConvertTo-Json -Compress))
        }
        if($v.status -ceq 'FAILED'){throw 'AV04_RUN_FAILED'}
    }
    if ($receipt.operation -ceq 'flow3-perf-read') {
        $f=Join-Path $outbox ('perf-read-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'PERF_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-FLOW3-PERF-READ-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^PERF_[A-Z_]{3,50}$'){throw 'PERF_RECEIPT_SCHEMA'}
        Write-Output ('FLOW3_PERF_STATUS='+$v.reason)
        if($v.reason -cin @('PERF_READ_OK','PERF_PHASE_ONLY')){
            foreach($key in @('phase','markers')){
                $value=$v[$key] -join ','
                if($value -cnotmatch '^-?\d{1,8}(,-?\d{1,8}){4,5}$'){throw 'PERF_NUMERIC_SCHEMA'}
                Write-Output ('FLOW3_PERF_'+$key.ToUpperInvariant()+'='+$value)
            }
            foreach($row in $v.rows){
                $value=$row -join ','
                if($value -cnotmatch '^\d{1,8}(,\d{1,8}){3}$'){throw 'PERF_ROW_SCHEMA'}
                Write-Output ('FLOW3_PERF_EVENT='+$value)
            }
        }
    }
    if ($receipt.operation -ceq 'agy-r1b-review') {
        $f=Join-Path $outbox ('r1b-review-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R1B_REVIEW_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-R1B-AGY-REVIEW-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^AGY_[A-Z_]{3,50}$'){throw 'R1B_REVIEW_SCHEMA'}
        Write-Output ('R1B_AGY_STATUS='+$v.reason)
        if($v.Contains('elapsed_ms') -and $v.elapsed_ms -is [ValueType] -and $v.elapsed_ms -ge 0 -and $v.elapsed_ms -le 300000){Write-Output ('R1B_AGY_MS='+$v.elapsed_ms)}
        if($v.reason -ceq 'AGY_REVIEW_OK'){
            foreach($key in @('diagnosis','unknowns','experiment','proposal1','proposal2','recommendation')){
                $value=[string]$v.report[$key]
                if($value -cnotmatch '^[ -~]{40,650}$' -or $value -match 'https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|magnet:\?|[@]|(?:token|password|secret)\s*[:=]'){throw 'R1B_REPORT_INVALID'}
                Write-Output ('R1B_AGY_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
    }
    if ($receipt.operation -ceq 'agy-r1b-fixture') {
        $f=Join-Path $outbox ('r1b-fixture-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if($item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R1B_FIXTURE_RECEIPT_SIZE'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json -AsHashtable
        if($v.schema -cne 'TTV-R1B-FIXTURE-V1' -or $v.nonce -cne $nonce -or $v.status -cnotmatch '^BENCH_[A-Z_]{3,40}$' -or $v.rows.Count -gt 4 -or $v.review_status -cnotmatch '^[A-Z_]{2,40}$' -or $v.error -cnotmatch '^[A-Z_]{2,80}$'){throw 'R1B_FIXTURE_SCHEMA'}
        Write-Output ('R1B_FIXTURE_STATUS='+$v.status)
        Write-Output ('R1B_FIXTURE_ERROR='+$v.error)
        foreach($row in $v.rows){
            if($row.case -cnotmatch '^[ABCD]$' -or $row.status -cnotmatch '^[A-Z_]{2,40}$'){throw 'R1B_ROW_INVALID'}
            foreach($key in @('wall_ms','wait_ms','tool_ms','first_ms','tail_ms','calls','eval_calls','output_bytes')){
                if($row[$key] -isnot [ValueType] -or $row[$key] -lt -1 -or $row[$key] -gt 16777216){throw 'R1B_VALUE_INVALID'}
            }
            Write-Output ('R1B_FIXTURE_ROW='+($row|ConvertTo-Json -Compress))
        }
        Write-Output ('R1B_FIXTURE_REVIEW_STATUS='+$v.review_status)
        if($v.review_status -ceq 'PASS'){
            foreach($key in @('finding','recommendation','limitation')){
                $value=[string]$v.review[$key]
                if($value -cnotmatch '^[ -~]{30,550}$' -or $value -match 'https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[@]'){throw 'R1B_FIXTURE_REVIEW_INVALID'}
                Write-Output ('R1B_FIXTURE_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
    }
    Write-Output 'HOSTOPS_OWNER_OPS=SUCCESS_OWNER_PRIVATE_LOG'
    Write-Output ('HOSTOPS_OWNER_OPS_OPERATION=' + $receipt.operation)
    if (($movieIngress -and $movieMode -ceq 'play' -and $receipt.operation -ceq 'owner-agy-movie') -or $receipt.operation -cin @('owner-breeder-handoff-resume','owner-r05-handoff-delta-resume')) {
        $playRequestId=if($receipt.operation -ceq 'owner-r05-handoff-delta-resume'){([UInt64]7361680657).ToString('x32')}elseif($receipt.operation -ceq 'owner-breeder-handoff-resume'){([UInt64]7348333373).ToString('x32')}else{$nonce}
        $stagePath=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $stagePath -Raw|ConvertFrom-Json
        $libraryReady=if($receipt.operation -ceq 'owner-r05-handoff-delta-resume'){$v.reason -cmatch '^R05_DELTA_(APPLIED|ALREADY_CURRENT)_E2_PLAY_LIBRARY_READY$'}else{$v.reason -ceq 'E2_PLAY_LIBRARY_READY'}
        if($receipt.result -cne 'SUCCESS' -or $v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or !$libraryReady){
            Write-Output 'E3_PLAY_NOT_RUN_LIBRARY_NOT_READY'
            return
        }
        $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
        if ((& git rev-parse 'HEAD:poc/p2-source/owner_movie_play.ps1').Trim() -cne '14a9639a3c1988d392bd53064f5a13dcc0a32e9c'){throw 'G2_PLAY_SOURCE_DRIFT'}
        & git diff --quiet HEAD -- 'poc/p2-source/owner_movie_play.ps1'
        if($LASTEXITCODE -ne 0){throw 'G2_PLAY_SOURCE_DRIFT'}
        & pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $playRequestId -EnableVietsub
        if($LASTEXITCODE -ne 0){throw 'G2_PLAY_HOLD_NO_REPLAY'}
        return
    }
    if ($receipt.operation -ceq 'owner-g2-flow-submit') {
        $path=Join-Path $outbox ('g2-flow-submit-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $path -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G2_SUBMIT_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $path -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-HOSTOPS-SUBMIT-V1' -or $v.nonce -cne $nonce -or $v.request_id -cnotmatch '^[a-f0-9]{32}$'){throw 'G2_SUBMIT_RECEIPT_INVALID'}
        $flow=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_flow.ps1'
        $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
        if ((& git hash-object -- $flow).Trim() -cne 'cd5551d6d3d0d0b590e44cee9a97b4fbab7a5b09' -or (& git hash-object -- $play).Trim() -cne '3863ed82c0d81aa9c08feeca6318eac3b36c577e'){throw 'G2_FLOW_SOURCE_DRIFT'}
        & pwsh -NoLogo -NoProfile -NonInteractive -File $flow -RequestId $v.request_id
        if($LASTEXITCODE -ne 0){throw 'G2_FLOW_HOLD_NO_REPLAY'}
        return
    }
    if ($receipt.operation -ceq 'owner-g2-199-tos-single') {
        $stagePath=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $stagePath -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^G2_FIXTURE_[A-Z0-9_]{1,75}$'){throw 'G2_FIXTURE_RECEIPT_INVALID'}
        Write-Output ('G2_OWNER_STAGE='+$v.reason)
        if($v.reason -ceq 'G2_FIXTURE_LIBRARY_READY'){
            $play=Join-Path $env:GITHUB_WORKSPACE 'poc\p2-source\owner_movie_play.ps1'
            if ((& git hash-object -- $play).Trim() -cne 'dccec4013ce7a9b126d47f938b141d7dac2d8943'){throw 'G2_PLAY_SOURCE_DRIFT'}
            & pwsh -NoLogo -NoProfile -NonInteractive -File $play -RequestId $nonce
            if($LASTEXITCODE -ne 0){throw 'G2_PLAY_HOLD_NO_RETRY'}
        }
        return
    }
    if ($receipt.operation -cin @('owner-vieneu-benchmark','owner-vieneu-int8-benchmark')) {
        $expectedPrecision = if ($receipt.operation -ceq 'owner-vieneu-int8-benchmark') {'INT8'} else {'FP32'}
        $file = Join-Path $outbox ('vieneu-benchmark-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1536 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_BENCHMARK_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($v.schema -cne 'TTV-VIENEU-BENCHMARK-V1' -or $v.nonce -cne $nonce -or
            $v.status -cnotin @('BENCHMARK_COMPLETE','BENCHMARK_FAILED','BENCHMARK_TIMEOUT','ENV_MISSING','RAM_LOW','PROBE_EXCEPTION') -or
            $v.stage -cnotin @('PREFLIGHT','IMPORT','MODEL_RESOLVE','MODEL_INIT','SYNTHESIS','DONE') -or
            $v.sdk -cnotin @('NONE','3.8.5') -or $v.precision -cne $expectedPrecision -or $v.threads -ne 8 -or
            $v.model_sha -cnotmatch '^(NONE|[a-f0-9]{40})$' -or $v.codec_sha -cnotmatch '^(NONE|[a-f0-9]{40})$') { throw 'VIENEU_BENCHMARK_SCOPE_INVALID' }
        foreach($field in @('prior_error','error_kind')) {
            if ($v.$field -cnotin @('UNKNOWN','NONE','MEMORY_TELEMETRY','MEMORY_EXHAUSTED','ASSERTION','CACHE_MISSING','OTHER')) { throw 'VIENEU_BENCHMARK_ERROR_INVALID' }
        }
        foreach($name in @('init_ms','first_ms','audio_ms','synth_ms','rtf_milli','cue_count','peak_mib','sample_rate','elapsed_s')){
            if ($v.$name -lt 0 -or $v.$name -gt 6000000) { throw 'VIENEU_BENCHMARK_METRIC_INVALID' }
        }
        foreach($name in @('status','stage','sdk','precision','threads','model_sha','codec_sha','init_ms','first_ms','audio_ms','synth_ms','rtf_milli','cue_count','peak_mib','sample_rate','elapsed_s','prior_error','error_kind')){
            Write-Output ('HOSTOPS_VIENEU_BENCHMARK_' + $name.ToUpperInvariant() + '=' + $v.$name)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-int8-benchmark') {
        $file = Join-Path $outbox ('r43-mixed-' + $nonce + '.json')
        if(Test-Path -LiteralPath $file -PathType Leaf){
            $item=Get-Item -LiteralPath $file -Force
            if($item.Length -gt 2048 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'R43_RECEIPT_INVALID'}
            $q=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if($q.nonce -cne $nonce){throw 'R43_NONCE_INVALID'}
            foreach($key in @('prior_wavs','prior_bad','prior_clip_ppm_max','prior_rms_min_milli','baseline_ok','baseline_fail','baseline_max_ms','mixed_ok','mixed_fail','mixed_max_ms','mixed_min_free_mib','mixed_peak_cpu_pct','torr_pid','established_before','established_after')){
                if($q.$key -lt 0 -or $q.$key -gt 1000000){throw 'R43_METRIC_INVALID'}
                Write-Output ('HOSTOPS_R43_'+$key.ToUpperInvariant()+'='+[int]$q.$key)
            }
        } else {Write-Output 'HOSTOPS_R43_RECEIPT=MISSING'}
    }
    if ($receipt.operation -ceq 'owner-vieneu-provision') {
        $file = Join-Path $outbox ('vieneu-provision-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_PROVISION_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($v.schema -cne 'TTV-VIENEU-PROVISION-V1' -or $v.nonce -cne $nonce -or
            $v.status -cnotin @('ENV_READY','NO_COMPATIBLE_PYTHON','TIME_BUDGET','VENV_FAILED','RESOLVE_TIMEOUT','WHEEL_RESOLUTION_FAILED','INSTALL_TIMEOUT','INSTALL_FAILED','IMPORT_FAILED','PROVISION_EXCEPTION') -or
            $v.elapsed_s -lt 0 -or $v.elapsed_s -gt 600 -or $v.model_load -cne 'NOT_ATTEMPTED') { throw 'VIENEU_PROVISION_SCOPE_INVALID' }
        foreach ($name in @('python','sdk','onnx')) {
            if ([string]$v.$name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,47}$') { throw 'VIENEU_PROVISION_VERSION_INVALID' }
        }
        foreach ($name in @('status','python','sdk','onnx','elapsed_s','model_load')) { Write-Output ('HOSTOPS_VIENEU_PROVISION_' + $name.ToUpperInvariant() + '=' + $v.$name) }
    }
    if ($receipt.operation -ceq 'owner-g3-vieneu-install') {
        $f=Join-Path $outbox ('g3-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G3-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne '2f88208ba40ec061fc69a5e28b3bb6c0a97aa6aa' -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or [int]$v.count -notin @(0,12)){throw 'G3_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_G3_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_G3_MODULES='+$v.count+'/12')
        Write-Output ('HOSTOPS_G3_PHASE='+$v.phase)
        Write-Output ('HOSTOPS_G3_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
    }
    if ($receipt.operation -ceq 'owner-g1-postinstall-readonly') {
        $f=Join-Path $outbox ('g1-postinstall-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G1-POSTINSTALL-READ-V1' -or $v.nonce -cne $nonce){throw 'G1_POSTINSTALL_RECEIPT_INVALID'}
        foreach($key in @('health','tab','pending','archive','log_scope','browser_state','exit_marker')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G1_POSTINSTALL_VALUE_INVALID'}
            Write-Output ('G1_POSTINSTALL_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('modules','claimed','finished','blocked','preprovider','access_blocked','unknown_access','p4_200','p4_204','new_events','profile_processes','listeners','listener_profile','profile_dir','chrome_exe','pwsh_present','crash_events')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'G1_POSTINSTALL_COUNT_INVALID'}
            Write-Output ('G1_POSTINSTALL_'+$key.ToUpperInvariant()+'='+$value)
        }
    }
    if ($receipt.operation -ceq 'owner-avd15-native-timing') {
        $f=Join-Path $outbox ('avd15-native-timing-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD15-NATIVE-TIMING-V1' -or $v.nonce -cne $nonce){throw 'AVD15_TIMING_RECEIPT_INVALID'}
        if([string]$v.data.health -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_HEALTH'}
        Write-Output ('AVD15_TIMING_HEALTH='+$v.data.health)
        Write-Output ('AVD15_TIMING_MODULES='+[int]$v.data.modules)
        foreach($film in $v.data.films){
            if($film.film -cnotin @('CUNK','SHERLOCK')){throw 'AVD15_TIMING_FILM'}
            foreach($key in @('scope','event','mode','source','language','model','reason')){
                if([string]$film.$key -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_VALUE'}
            }
            foreach($key in @('candidates','age_ms','source_cues','vi','index_points','first_capture_ms','first_commit_ms','final_commit_ms','p4_exact','voice_commits','first_voice_ms','active')){
                if($film.$key -isnot [ValueType]){throw 'AVD15_TIMING_NUMBER'}
            }
            foreach($lane in @('steps','snapshots','segments','provider')){
                foreach($row in $film.$lane){
                    foreach($cell in $row){if($cell -isnot [ValueType] -and [string]$cell -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_TIMING_ROW'}}
                }
            }
            Write-Output ('AVD15_TIMING_FILM='+($film|ConvertTo-Json -Depth 10 -Compress))
        }
    }
    if ($receipt.operation -ceq 'owner-avd15-preflight') {
        $f=Join-Path $outbox ('avd15-preflight-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AVD15-PREFLIGHT-V1' -or $v.nonce -cne $nonce){throw 'AVD15_READ_RECEIPT_INVALID'}
        foreach($key in @('health','native','parallel','pid_log')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'AVD15_READ_VALUE_INVALID'}
            Write-Output ('AVD15_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('baseline','target','drift','pending','active','inflight')){
            Write-Output ('AVD15_'+$key.ToUpperInvariant()+'='+[long]$v.data.$key)
        }
    }
    if ($receipt.operation -ceq 'owner-conan-timing-readonly') {
        $f=Join-Path $outbox ('multisub-live-rca-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-CONAN-TIMING-READ-V1' -or $v.nonce -cne $nonce){throw 'CONAN_READ_RECEIPT_INVALID'}
        foreach($key in @('scope','event','mode','language','source','model','source_scope')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'CONAN_READ_VALUE_INVALID'}
            Write-Output ('CONAN_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('candidates','cues','vi','event_age_ms','provider_start_ms','provider_cli_ms','download_ms','verified_ms','cache_ms','first_commit_ms','final_commit_ms','p4_session_200','p4_job_200','voice_commits','first_voice_build_ms')){
            Write-Output ('CONAN_'+$key.ToUpperInvariant()+'='+[long]$v.data.$key)
        }
        foreach($lane in @('windows','provider_windows')){
            foreach($row in $v.data.$lane){
                if($row.Count -ne 3 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'CONAN_READ_ROW_INVALID'}
                Write-Output ('CONAN_'+$lane.ToUpperInvariant()+'='+($row -join ','))
            }
        }
    }
    if ($receipt.operation -ceq 'owner-multisub-live-rca') {
        $f=Join-Path $outbox ('multisub-live-rca-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-MULTISUB-LIVE-RCA-V1' -or $v.nonce -cne $nonce){throw 'BENCH_RECEIPT_INVALID'}
        foreach($key in @('health','event','mode','reason','capture','trace','cache_state','block_type','block_code','block_site','handoff')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BENCH_VALUE_INVALID'}
            Write-Output ('PGS_BENCH_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('modules','age','claim','source_cues','vi_cues','p4_200','p4_session_200','event_trace_count','elapsed_ms','active_jobs','first_commit_ms','first_capture_ms','latest_end_ms','first_end_ms','clear_count','index_points','pending_count','ocr_blank_lines','ocr_cr_count','ocr_arrow_count')){
            $value=[long]$v.data.$key
            Write-Output ('PGS_BENCH_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($row in $v.data.steps){if($row.Count -ne 7 -or [string]$row[6] -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'BENCH_STEP_INVALID'};Write-Output ('PGS_BENCH_STEP='+($row -join ','))}
        foreach($row in $v.data.snapshots){if($row.Count -ne 4 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'BENCH_SNAP_INVALID'};Write-Output ('PGS_BENCH_SNAPSHOT='+($row -join ','))}
        foreach($row in $v.data.segments){if($row.Count -ne 8 -or @($row|Where-Object{$_ -isnot [ValueType]}).Count){throw 'BENCH_SEG_INVALID'};Write-Output ('PGS_BENCH_SEGMENT='+($row -join ','))}
    }
    if ($receipt.operation -ceq 'owner-adb-reconnect') {
        $f=Join-Path $outbox ('odyssey-stage-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ODYSSEY-STAGE-V1' -or $v.nonce -cne $nonce -or $v.reason -cnotmatch '^ADB_RESTORE_[A-Z0-9_]{3,90}$'){throw 'ADB_RESTORE_RECEIPT_INVALID'}
        Write-Output ('ADB_OWNER_RESTORE='+$v.reason)
    }
    if ($receipt.operation -ceq 'owner-g1-rca-install') {
        $f=Join-Path $outbox ('g1-rca-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        # The same pinned installer defines both source and module count.
        # Read its existing data literals; never execute it again for a receipt.
        $installer = Get-Content -LiteralPath $operationFile -Raw
        $sourceMatch = [regex]::Match($installer, '(?m)^\$sourceCommit=''([a-f0-9]{40})''\r?$')
        $recipeMatch = [regex]::Match($installer, '(?ms)^\$recipe=@''\r?\n(.*?)\r?\n''@ \| ConvertFrom-Json\r?$')
        if(!$sourceMatch.Success -or !$recipeMatch.Success){throw 'G1_RCA_INSTALL_RECIPE_INVALID'}
        $expectedSource = $sourceMatch.Groups[1].Value
        $expectedCount = @($recipeMatch.Groups[1].Value | ConvertFrom-Json).Count
        $installed = $v.result -cin @('INSTALLED_OWNER_READY','ALREADY_INSTALLED')
        if($v.schema -cne 'TTV-G1-RCA-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne $expectedSource -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or $expectedCount -lt 1 -or [int]$v.count -ne $(if($installed){$expectedCount}else{0})){throw 'G1_RCA_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_G1_RCA_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_G1_RCA_MODULES='+$v.count+'/'+$expectedCount)
        Write-Output ('HOSTOPS_G1_RCA_PHASE='+$v.phase)
        if($v.PSObject.Properties.Name -contains 'native_claim_class'){
            if($v.native_claim_class -cnotin @('UNVERIFIED','ABSENT','CLAIM_UNVERIFIED','TERMINAL_ACTIVITY_UNVERIFIED','TERMINAL_LIVE_OR_LISTENER','HISTORICAL_UNKNOWN_IDLE') -or
               $v.native_claim_preserved -isnot [bool]){throw 'G1_RCA_NATIVE_CLAIM_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_G1_RCA_NATIVE_CLAIM_CLASS='+$v.native_claim_class)
            Write-Output ('HOSTOPS_G1_RCA_NATIVE_CLAIM_PRESERVED='+$v.native_claim_preserved)
        }
        if($v.PSObject.Properties.Name -contains 'inflight_before'){
            if($v.inflight_preserved -isnot [bool] -or $v.inflight_before -isnot [ValueType] -or $v.inflight_after -isnot [ValueType] -or [long]$v.inflight_before -lt -1 -or [long]$v.inflight_after -lt -1){throw 'G1_RCA_INFLIGHT_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_BEFORE='+[long]$v.inflight_before)
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_AFTER='+[long]$v.inflight_after)
            Write-Output ('HOSTOPS_G1_RCA_INFLIGHT_PRESERVED='+$v.inflight_preserved)
        }
        Write-Output ('HOSTOPS_G1_RCA_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
        if($expectedSource -ceq 'd8d457d70a81100b76e89ef9df28a7c75fddc0d0' -and $installed){
            if([int]$v.avd19_profile_count -ne 3){throw 'AVD19_PROFILE_INSTALL_RECEIPT_INVALID'}
            Write-Output 'AVD19_OWNER_FOUR_VOICE_CATALOG=PASS'
        }
        if($expectedSource -ceq 'edbd4fbcfa7895711619c3fb4dc22a6a3e1b94a3' -and $installed){
            if($v.profile_sha256 -cne 'ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73'){throw 'AVD07_PROFILE_INSTALL_RECEIPT_INVALID'}
            Write-Output ('AVD07_INSTALLED_PROFILE_SHA256='+$v.profile_sha256)
        }
    }
    if ($receipt.operation -ceq 'owner-g2-st03-readonly') {
        $f=Join-Path $outbox ('g2-st03-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST03-READ-V1' -or $v.nonce -cne $nonce){throw 'ST03_RECEIPT_INVALID'}
        foreach($key in @('state','stage','selection','site','memory_input','memory_update','memory_binding','prompt_binding','model','challenge','last_tool','last_event','last_step','stderr_class','tool_sequence','last_tool_state','tool_phases','original_binding','learning_shape','learning_reuse','learning_omit_or_merge','learning_matrix','learning_uncertainties','fault_tool','fault_class')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,240}$'){throw 'ST03_RECEIPT_INVALID'}
            Write-Output ('G2_ST03_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('trace_records','tool_records','tool_calls','eval_calls','elapsed_ms','input_revision','current_revision','output_revision','resolution','size_mb','seeds','matrix_entries','matrix_changed','terminal_records','errors','non_tool_records','last_tool_record','last_output_record','stdout_bytes','stderr_bytes','output_records','eval_output_records','request_only_records','last_output_chars','title_outputs','metadata_outputs','empty_outputs','prompt_chars','prior_prompt_chars','time_fields','original_keys','learning_sections','recognized_faults','fault_record','bluray_marker_outputs','hc_marker_outputs','spanish_marker_outputs','large_size_marker_outputs')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'ST03_COUNT_INVALID'}
            Write-Output ('G2_ST03_'+$key.ToUpperInvariant()+'='+$value)
        }
        $metadata=[string]$v.data.metadata_json
        if($metadata.Length -gt 24000 -or $metadata -match 'https?://|magnet:|[a-fA-F0-9]{32,}|[\x00-\x1f]'){throw 'ST03_METADATA_INVALID'}
        $null=$metadata|ConvertFrom-Json
        Write-Output ('G2_ST03_METADATA_JSON='+$metadata)

    }
    if ($receipt.operation -ceq 'owner-g2-st01-retrospective') {
        $f=Join-Path $outbox ('g2-st01-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST01-V1' -or $v.nonce -cne $nonce -or $v.data.model -cne 'gemini-4-neon-low' -or $v.data.status -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G2_ST01_RECEIPT_INVALID'}
        Write-Output ('G2_ST01_STATUS='+$v.data.status)
        Write-Output ('G2_ST01_MODEL='+$v.data.model)
        Write-Output ('G2_ST01_TRACE_RECORDS='+[int]$v.data.trace_records)
        Write-Output ('G2_ST01_TOOL_RECORDS='+[int]$v.data.tool_records)
        Write-Output ('G2_ST01_ELAPSED_MS='+[int]$v.data.elapsed_ms)
        if($v.data.trace_hash -cmatch '^[a-f0-9]{64}$'){Write-Output ('G2_ST01_TRACE_SHA256='+$v.data.trace_hash)}
        if($v.data.status -ceq 'ST01_LEARNING_CANDIDATE'){
            $report=$v.data.report|ConvertTo-Json -Depth 5 -Compress
            if($report.Length -gt 18000 -or $report -match 'https?://|magnet:\?|[a-fA-F0-9]{40,}'){throw 'G2_ST01_REPORT_INVALID'}
            $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($report))
            Write-Output ('G2_ST01_REPORT_BASE64='+$encoded)
        }
    }
    if ($receipt.operation -ceq 'owner-g2-st04-retrospective') {
        $f=Join-Path $outbox ('g2-st04-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G2-ST04-V1' -or $v.nonce -cne $nonce -or $v.data.model -cne 'gemini-4-neon-low' -or $v.data.status -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G2_ST04_RECEIPT_INVALID'}
        Write-Output ('G2_ST04_STATUS='+$v.data.status)
        Write-Output ('G2_ST04_MODEL='+$v.data.model)
        Write-Output ('G2_ST04_TRACE_RECORDS='+[int]$v.data.trace_records)
        Write-Output ('G2_ST04_TOOL_RECORDS='+[int]$v.data.tool_records)
        Write-Output ('G2_ST04_ELAPSED_MS='+[int]$v.data.elapsed_ms)
        if($v.data.trace_hash -cmatch '^[a-f0-9]{64}$'){Write-Output ('G2_ST04_TRACE_SHA256='+$v.data.trace_hash)}
        if($v.data.status -ceq 'ST04_LEARNING_CANDIDATE'){
            $report=$v.data.report|ConvertTo-Json -Depth 5 -Compress
            if($report.Length -gt 18000 -or $report -match 'https?://|magnet:\?|[a-fA-F0-9]{40,}'){throw 'G2_ST04_REPORT_INVALID'}
            $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($report))
            Write-Output ('G2_ST04_REPORT_BASE64='+$encoded)
        }
    }
    if ($receipt.operation -ceq 'owner-neon-low-install') {
        $f=Join-Path $outbox ('neon-low-install-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-NEON-LOW-OWNER-INSTALL-V1' -or $v.nonce -cne $nonce -or $v.source -cne '3522310469ed4acc9286c1f05affe98849b706d7' -or $v.result -cnotmatch '^[A-Z0-9_]{1,100}$' -or $v.phase -cnotmatch '^[A-Z]+$' -or [int]$v.count -notin @(0,1,2)){throw 'NEON_LOW_INSTALL_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_NEON_LOW_OWNER_INSTALL='+$v.result)
        Write-Output ('HOSTOPS_NEON_LOW_MODULES='+$v.count)
        Write-Output ('HOSTOPS_NEON_LOW_PHASE='+$v.phase)
        foreach($key in @('profile_before','profile_after','module_after')){
            $value=[string]$v.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'NEON_LOW_RECEIPT_INVALID'}
            Write-Output ('HOSTOPS_NEON_LOW_'+$key.ToUpperInvariant()+'='+$value)
        }
        Write-Output ('HOSTOPS_NEON_LOW_PID_CHANGED='+([long]$v.new_pid -gt 0 -and [long]$v.new_pid -ne [long]$v.old_pid))
    }
    if ($receipt.operation -cin @('owner-odyssey-g3-readonly','owner-g1-claim-archive')) {
        $f=Join-Path $outbox ('g3-film-'+$nonce+'.json')
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-G3-FILM-READ-V1' -or $v.nonce -cne $nonce){throw 'G3_FILM_READ_RECEIPT_INVALID'}
        if ($receipt.operation -ceq 'owner-g1-claim-archive') {
            foreach($key in @('archive_state','provider_state')) {
                $value=[string]$v.data.$key
                if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G1_ARCHIVE_RECEIPT_INVALID'}
                Write-Output ('G1_RCA_'+$key.ToUpperInvariant()+'='+$value)
            }
        }
        foreach($key in @('scope','event','terminal','reason','block','error_type','browser_hint','result_status','first_challenge_tool','last_challenge_tool','pending_state','tab_state')){
            $value=[string]$v.data.$key
            if($value -cnotmatch '^[A-Z0-9_]{1,100}$'){throw 'G3_FILM_READ_VALUE_INVALID'}
            Write-Output ('G3_FILM_'+$key.ToUpperInvariant()+'='+$value)
        }
        foreach($key in @('p3','claim','provider','download','verified','cache','p4_200','p4_204','stdout_bytes','stderr_bytes','tool_calls','tool_errors','download_actions','browser_downloads','challenge_first','challenge_last','challenge_count','strong_challenge','ordinary_after','error_before_challenge','error_after_challenge','agy_processes','job_processes','partial_downloads','chrome_profile_processes','active_downloads')){
            $value=[int]$v.data.$key
            if($value -lt -1 -or $value -gt 1073741824){throw 'G3_FILM_READ_COUNT_INVALID'}
            Write-Output ('G3_FILM_'+$key.ToUpperInvariant()+'='+$value)
        }
    }
    if ($receipt.operation -ceq 'owner-vieneu-readiness') {
        $file = Join-Path $outbox ('vieneu-readiness-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'VIENEU_RECEIPT_INVALID' }
        $v = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$v.observed_utc_epoch
        if ($v.schema -cne 'TTV-VIENEU-OWNER-READINESS-V1' -or $v.nonce -cne $nonce -or $age -lt 0 -or $age -gt 180 -or
            $v.python_scope -cnotin @('NONE','RUNNING_OWNER_EXECUTABLE','OWNER_PY_LAUNCHER_FALLBACK') -or
            $v.owner_task -cnotin @('Ready','Running','Disabled','Queued','Unknown','UNKNOWN') -or
            $v.installed_voice_adapter -cnotin @('PRESENT','MISSING') -or
            $v.free_ram_mib -lt 0 -or $v.free_ram_mib -gt 1048576) { throw 'VIENEU_RECEIPT_SCOPE_INVALID' }
        foreach ($name in @('python','vieneu','onnxruntime','numpy','soundfile')) {
            if ([string]$v.$name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]{0,47}$') { throw 'VIENEU_RECEIPT_VERSION_INVALID' }
        }
        foreach ($name in @('owner_task','python_scope','python','vieneu','onnxruntime','numpy','soundfile','installed_voice_adapter','free_ram_mib')) {
            Write-Output ('HOSTOPS_VIENEU_' + $name.ToUpperInvariant() + '=' + $v.$name)
        }
        if ($v.PSObject.Properties.Name -contains 'benchmark_sdk') {
            if ([string]$v.benchmark_sdk -cnotmatch '^(MISSING|[0-9]+\.[0-9]+\.[0-9]+)$' -or
                $v.model_pin -cnotin @('PRESENT','MISSING') -or $v.codec_pin -cnotin @('PRESENT','MISSING') -or
                $v.codec_main -cnotin @('MATCH','DIFFERENT','MISSING')) { throw 'VIENEU_CACHE_RECEIPT_INVALID' }
            foreach ($name in @('benchmark_sdk','model_pin','codec_pin','codec_main')) {
                Write-Output ('HOSTOPS_VIENEU_'+$name.ToUpperInvariant()+'='+$v.$name)
            }
        }
        if ($v.PSObject.Properties.Name -contains 'preflight') {
            if ([string]$v.preflight -cnotmatch '^[A-Z0-9_]{1,120}$') { throw 'VIENEU_PREFLIGHT_RECEIPT_INVALID' }
            Write-Output ('HOSTOPS_VIENEU_PREFLIGHT='+$v.preflight)
        } else {
            Write-Output 'HOSTOPS_VIENEU_MODEL_LOAD=NOT_ATTEMPTED'
        }
    }
    if ($receipt.operation -ceq 'owner-srt-install-diagnostic') {
        $file=Join-Path $outbox ('srt-install-diag-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if ($item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'SRT_INSTALL_DIAG_INVALID'}
        $r=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-SRT-INSTALL-DIAG-V1' -or $r.nonce -cne $nonce -or $r.reason -cnotmatch '^[A-Z0-9_]{3,80}$' -or $r.phase -cnotin @('UNKNOWN','BEFORE_BACKUP','PREFLIGHT_PASSED','BACKUP_CREATED','RECOVERY_ATTEMPTED','ROLLED_BACK') -or $r.parser -cnotin @('OLD','NEW','OTHER','MISSING') -or $r.brain -cnotin @('OLD','NEW','OTHER','MISSING') -or $r.task -cnotin @('Running','Ready','Disabled','Unknown','Queued') -or $r.health -cnotin @('READY_FRESH','NOT_VERIFIED')) {throw 'SRT_INSTALL_DIAG_INVALID'}
        foreach ($field in @('reason','phase','parser','brain','task','health','pending','inflight','locks')) {Write-Output ('HOSTOPS_SRT_DIAG_'+$field.ToUpperInvariant()+'='+$r.$field)}
    }
    if ($receipt.operation -ceq 'owner-multisub-benchmark') {
        $file=Join-Path $outbox ('multisub-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -lt 1 -or $item.Length -gt 32768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'MULTISUB_BENCHMARK_RECEIPT_INVALID'}
        $v=Get-Content -LiteralPath $file -Raw -Encoding UTF8|ConvertFrom-Json
        if($v.schema -cne 'TTV-MULTISUB-BENCH-V1' -or $v.nonce -cne $nonce -or $v.gateway -cne 'e5b07581421cf3d1d9146e7167ae907fde6e82fe' -or $v.model -cnotmatch '^gemini-[a-z0-9-]{3,80}$' -or $v.thinking -cnotin @('low','medium','high') -or @($v.rows).Count -notin @(1,2,3,4)){throw 'MULTISUB_BENCHMARK_RECEIPT_INVALID'}
        Write-Output ('HOSTOPS_MULTISUB_MODEL='+$v.model)
        $langs=@('ja','ko','th','zh-Hans')
        for($j=0;$j -lt @($v.rows).Count;$j++){
            $row=$v.rows[$j]
            if($row.lang -cne $langs[$j] -or $row.status -cnotmatch '^[A-Z0-9_]{3,90}$' -or $row.ms -lt 0 -or $row.ms -gt 220000 -or $row.cues -notin @(0,10) -or @($row.examples).Count -ne $row.cues){throw 'MULTISUB_BENCHMARK_ROW_INVALID'}
            foreach($example in $row.examples){if($example.id -notin (1..10) -or $example.vi -isnot [string] -or $example.vi.Length -gt 400){throw 'MULTISUB_BENCHMARK_TEXT_INVALID'}}
            Write-Output ('HOSTOPS_MULTISUB_RESULT='+($row|ConvertTo-Json -Compress -Depth 5))
        }
    }
    if ($receipt.operation -ceq 'owner-hydrogen-benchmark') {
        $f=Join-Path $outbox ('hydrogen-benchmark-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force
        if ($item.Length -gt 16384 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'HYDROGEN_BENCHMARK_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        if ($v.schema -cne 'TTV-HYDROGEN-BENCH-V1' -or $v.nonce -cne $nonce -or $v.configured -cnotin @('gemini-4-hydrogen-high','gemini-4-hydrogen-medium','OTHER') -or $v.rows.Count -notin @(1,2)) {throw 'HYDROGEN_BENCHMARK_INVALID'}
        Write-Output ('HOSTOPS_HYDROGEN_CONFIGURED='+$v.configured)
        foreach ($row in $v.rows) {
            if ($row.level -cnotin @('high','medium','hydrogen','neon') -or $row.status -cnotmatch '^[A-Z0-9_]{3,75}$' -or $row.ms -lt 0 -or $row.ms -gt 220000 -or $row.cues -notin @(0,50) -or $row.examples.Count -gt 8) {throw 'HYDROGEN_BENCHMARK_ROW_INVALID'}
            Write-Output ('HOSTOPS_HYDROGEN_RESULT='+($row | ConvertTo-Json -Compress -Depth 5))
        }
    }
    if ($receipt.operation -ceq 'owner-srt-parser-install') {
        $file = Join-Path $outbox ('srt-parser-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 512 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'SRT_PARSER_INSTALL_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-SRT-PARSER-INSTALL-V1' -or $r.nonce -cne $nonce -or $r.status -cne 'INSTALLED' -or $r.modules -ne 2 -or $r.owner -cne 'READY_FRESH' -or $r.source -cne 'UNCHANGED') { throw 'SRT_PARSER_INSTALL_RECEIPT_INVALID' }
        foreach ($field in @('status','modules','owner','source')) { Write-Output ('HOSTOPS_SRT_PARSER_' + $field.ToUpperInvariant() + '=' + $r.$field) }
    }
    if ($receipt.operation -ceq 'owner-spiderman-en-stage') {
        $file = Join-Path $outbox ('en-stage-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'EN_STAGE_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-OWNER-EN-STAGE-V1' -or $r.nonce -cne $nonce -or $r.status -cnotin @('READY_EXISTING','READY_EXACT_MEDIA','HOLD') -or $r.media -cnotin @('EXACT_METADATA','UNVERIFIED') -or $r.reason -cnotmatch '^[A-Z][A-Z0-9_]{2,100}$' -or [int]$r.cues -lt 0 -or [int]$r.cues -gt 50000 -or [int]$r.bytes -lt 0 -or [int]$r.bytes -gt 10000000) { throw 'EN_STAGE_RECEIPT_INVALID' }
        foreach ($field in @('status','media','cues','bytes','reason')) { Write-Output ('HOSTOPS_EN_STAGE_' + $field.ToUpperInvariant() + '=' + $r.$field) }
    }
    if ($receipt.operation -ceq 'owner-lan-rebind-and-neutral-install') {
        $file = Join-Path $outbox ('lan-rebind-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'LAN_REBIND_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-LAN-REBIND-RECEIPT-V1' -or $r.nonce -cne $nonce -or $r.pc -cnotin @('REBIND_APPLIED','EXISTING_ENDPOINT') -or $r.owner -cne 'READY_FRESH' -or $r.modules -cne 'TWO_NEW_VERIFIED' -or $r.tv -cnotin @('NOT_NEEDED','ADB_NOT_READY','STAGED_PENDING_PLAYER_IMPORT','STAGE_FAILED_ROLLED_BACK','STAGE_FAILED_RECONCILE')) { throw 'LAN_REBIND_RECEIPT_INVALID' }
        foreach ($field in @('pc','owner','modules','tv')) {
            Write-Output ('HOSTOPS_LAN_REBIND_' + $field.ToUpperInvariant() + '=' + $r.$field)
        }
    }
    if ($receipt.operation -ceq 'owner-brain-r2-startup-trace') {
        $file = Join-Path $outbox ('owner-brain-startup-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw 'HOSTOPS_BRAIN_STARTUP_RECEIPT_MISSING'
        }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_BRAIN_STARTUP_RECEIPT_INVALID'
        }
        $diag = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','observed_utc_epoch','status',
                    'stage','kind','code','boots','failures','worker','progressive','bind_state','listener')
        if ($diag.schema -cne 'TTV-OWNER-BRAIN-R2-STARTUP-DIAG-V1' -or
            $diag.nonce -cne $nonce -or
            (@($diag.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $diag.status -cnotin @('NO_MATCHING_STARTUP','LOG_MISSING',
                'LOG_NOT_READABLE','BOOT_OBSERVED',
                'FAILURE_TRACE_OBSERVED','BOUNDS_INVALID') -or
            $diag.bind_state -cnotin @('UNKNOWN','LOCAL_ADDRESS_PRESENT','LOCAL_ADDRESS_MISSING') -or
            $diag.listener -cnotin @('UNKNOWN','NONE','OTHER','TORRENT_TV_OWNED') -or
            $diag.stage -cnotmatch '^[A-Z][A-Z0-9_]{2,75}$' -or
            $diag.kind -cnotmatch '^[A-Za-z][A-Za-z0-9_]{2,50}$' -or
            $diag.code -cnotmatch '^[A-Z][A-Z0-9_]{2,90}$' -or
            $diag.worker -cnotin @('MISSING','INVALID','SUPPORTS_FIRST50','NO_FIRST50_CONSTRUCTOR') -or
            $diag.progressive -cnotin @('MISSING','INVALID','SUPPORTS_FIRST50','NO_FIRST50_CONSTRUCTOR') -or
            ($diag.boots -isnot [int] -and $diag.boots -isnot [long]) -or
            ($diag.failures -isnot [int] -and $diag.failures -isnot [long])) {
            throw 'HOSTOPS_BRAIN_STARTUP_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$diag.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $diag.boots -lt 0 -or $diag.boots -gt 20 -or
            $diag.failures -lt 0 -or $diag.failures -gt 20) {
            throw 'HOSTOPS_BRAIN_STARTUP_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_BRAIN_STARTUP_STATUS=' + $diag.status)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_STAGE=' + $diag.stage)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_KIND=' + $diag.kind)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_CODE=' + $diag.code)
        Write-Output ('HOSTOPS_BRAIN_BIND_STATE=' + $diag.bind_state)
        Write-Output ('HOSTOPS_BRAIN_LISTENER=' + $diag.listener)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_BOOT_COUNT=' + $diag.boots)
        Write-Output ('HOSTOPS_BRAIN_STARTUP_FAILURE_COUNT=' + $diag.failures)
        Write-Output ('HOSTOPS_BRAIN_P2_WORKER_FIRST50=' + $diag.worker)
        Write-Output ('HOSTOPS_BRAIN_P2_PROGRESSIVE_FIRST50=' + $diag.progressive)
    }
    if ($receipt.operation -ceq 'owner-brain-r2-diagnostic') {
        $path = Join-Path $outbox ('owner-brain-r2-diagnostic-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw 'HOSTOPS_BRAIN_DIAG_MISSING'
        }
        $item = Get-Item -LiteralPath $path -Force
        if ($item.Length -le 0 -or $item.Length -gt 768 -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_BRAIN_DIAG_RECEIPT_INVALID'
        }
        $result = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','observed_utc_epoch','prior_log',
                    'reason','phase','error_kind','source_line','overlay_status','overlay_at','overlay_error','overlay_missing','task','heartbeat','matched','missing','invalid')
        $reasonCode = [string]$result.reason
        if ($result.schema -cne 'TTV-OWNER-BRAIN-R2-DIAG-V1' -or
            $result.nonce -cne $nonce -or
            (@($result.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $result.prior_log -isnot [bool] -or
            ($reasonCode -cnotmatch '^HOLD_[A-Z0-9_]{3,75}$' -and
                $reasonCode -cnotin @('NO_PRIOR_BRAIN_INSTALL_LOG',
                                     'FAILED_ROLLED_BACK','INSTALL_SUCCEEDED_IN_LOG',
                                     'UNCLASSIFIED_PRIVATE_FAILURE')) -or
            $result.phase -cnotin @('NOT_OBSERVED','BEFORE_PREFLIGHT',
                                      'PREFLIGHT_COMPLETE','BACKUP_CREATED') -or
            $result.error_kind -cnotin @('NONE','PS_MISSING_PROPERTY',
                'PS_COMMAND_NOT_FOUND','PS_PARSE','PS_ARGUMENT',
                'FILE_NOT_FOUND','PS_RUNTIME','OTHER_PRIVATE_EXCEPTION') -or
            ($result.source_line -isnot [int] -and $result.source_line -isnot [long]) -or
            $result.source_line -lt 0 -or $result.source_line -gt 999 -or
            $result.overlay_status -cnotin @('PASS','FAIL','NO_PYTHON_RESULT',
                'PYTHON_LAUNCH_FAILED') -or
            $result.overlay_at -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.overlay_error -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.overlay_missing -cnotmatch '^[A-Za-z0-9_]{2,80}$' -or
            $result.task -cnotin @('Running','Ready','Disabled') -or
            $result.heartbeat -cnotin @('FRESH_PID_BOUND','NOT_VERIFIED') -or
            ($result.matched -isnot [int] -and $result.matched -isnot [long]) -or
            ($result.missing -isnot [int] -and $result.missing -isnot [long]) -or
            ($result.invalid -isnot [int] -and $result.invalid -isnot [long])) {
            throw 'HOSTOPS_BRAIN_DIAG_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$result.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $result.matched -lt 0 -or $result.matched -gt 14 -or
            $result.missing -lt 0 -or $result.missing -gt 14 -or
            $result.invalid -lt 0 -or $result.invalid -gt 14 -or
            $result.matched + $result.missing + $result.invalid -gt 14) {
            throw 'HOSTOPS_BRAIN_DIAG_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_BRAIN_R2_PRIOR_LOG=' + [string]$result.prior_log)
        Write-Output ('HOSTOPS_BRAIN_R2_REASON=' + $reasonCode)
        Write-Output ('HOSTOPS_BRAIN_R2_PHASE=' + $result.phase)
        Write-Output ('HOSTOPS_BRAIN_R2_ERROR_KIND=' + $result.error_kind)
        Write-Output ('HOSTOPS_BRAIN_R2_SOURCE_LINE=' + $result.source_line)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_STATUS=' + $result.overlay_status)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_AT=' + $result.overlay_at)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_ERROR=' + $result.overlay_error)
        Write-Output ('HOSTOPS_BRAIN_R2_OVERLAY_MISSING=' + $result.overlay_missing)
        Write-Output ('HOSTOPS_BRAIN_R2_TASK=' + $result.task)
        Write-Output ('HOSTOPS_BRAIN_R2_HEARTBEAT=' + $result.heartbeat)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_MATCH=' + $result.matched)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_MISSING=' + $result.missing)
        Write-Output ('HOSTOPS_BRAIN_R2_INSTALLED_INVALID=' + $result.invalid)
    }
    if ($receipt.operation -ceq 'owner-brain-neutral-diagnostic') {
        $p = Join-Path $outbox ('owner-neutral-diag-' + $nonce + '.json')
        $item = Get-Item -LiteralPath $p -Force
        if ($item.Length -le 0 -or $item.Length -gt 1024 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'NEUTRAL_DIAG_RECEIPT_INVALID' }
        $r = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ($r.schema -cne 'TTV-OWNER-NEUTRAL-DIAG-V1' -or $r.nonce -cne $nonce -or
            $r.reason -cnotin @('NO_LOG',
    'UNCLASSIFIED',
    'NOT_FOUND',
    'PINNED_SOURCE_HASH_MISMATCH',
    'PINNED_SOURCE_PATH_INVALID',
    'TRUSTED_SOURCE_BRANCH_DRIFT',
    'NETWORK_FETCH_FAILED',
    'PS_RUNTIME_ERROR',
    'ROLLED_BACK',
    'HOLD_DIRECTORY_INVALID',
    'HOLD_FILE_INVALID',
    'HOLD_OWNER_TASK_IDENTITY_DRIFT',
    'HOLD_PENDING_OWNER_EVENTS',
    'HOLD_OWNER_TASK_STATE_UNKNOWN',
    'HOLD_RESIDUAL_WORKER_SET_UNEXPECTED',
    'HOLD_RESIDUAL_IDENTITY_UNVERIFIED',
    'HOLD_RESIDUAL_TASK_REENABLED',
    'HOLD_RESIDUAL_CHANGED',
    'HOLD_RESIDUAL_NOT_STOPPED',
    'HOLD_INTERACTIVE_OWNER_REQUIRED',
    'HOLD_OWNER_TASK_NOT_RUNNING_OR_READY',
    'HOLD_OWNER_HEARTBEAT_NOT_VERIFIED',
    'HOLD_STOPPED_TASK_RESIDUAL_WORKERS',
    'HOLD_PINNED_DOWNLOAD_HASH_DRIFT',
    'HOLD_INSTALLED_ENTRYPOINT_SHA_DRIFT',
    'HOLD_STAGED_SOURCE_SHA_DRIFT',
    'HOLD_STAGED_OVERLAY_IMPORT_FAILED_OWNER_UNCHANGED',
    'HOLD_BACKUP_HASH_INVALID',
    'HOLD_OWNER_NOT_STOPPED_DURING_APPLY',
    'HOLD_SOURCE_CHANGED_DURING_APPLY',
    'HOLD_NEW_MODULE_PATH_CONFLICT',
    'HOLD_INSTALLED_BASELINE_CHANGED',
    'HOLD_TEMP_COPY_DRIFT',
    'HOLD_POST_REPLACE_HASH_CHANGED',
    'HOLD_OFFLINE_IMPORT_FAILED',
    'HOLD_FRESH_OWNER_NOT_VERIFIED',
    'HOLD_ROLLBACK_NEW_FILE_DRIFT',
    'HOLD_ROLLBACK_BACKUP_DRIFT',
    'HOLD_ROLLBACK_INSTALLED_DRIFT',
    'HOLD_ROLLBACK_ORIGINAL_HASH_CHANGED',
    'HOLD_ROLLBACK_OWNER_HEARTBEAT_FAILED_TASK_HOLD') -or
            $r.prior -cnotin @('NOT_FOUND','OTHER','FAILED_NO_RETRY','SUCCESS') -or
            $r.task -cnotin @('Ready','Disabled','Running','Queued','Unknown') -or
            $r.agy -cnotin @('OLD','NEW','DRIFT','MISSING') -or
            $r.inbox -cnotin @('OLD','NEW','DRIFT','MISSING')) { throw 'NEUTRAL_DIAG_RECEIPT_INVALID' }
        foreach ($f in @('reason','prior','task','agy','inbox')) {
            Write-Output ('HOSTOPS_NEUTRAL_DIAG_' + $f.ToUpperInvariant() + '=' + $r.$f)
        }
    }
    if ($receipt.operation -ceq 'torrserver-autostart-apply') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('ts-autostart-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-TS-AUTOSTART-V1' -or $v.nonce -cne $nonce -or $v.result -cnotin @('HOLD','CONFIGURED','TASK_CREATED_READBACK_HOLD','CONFIGURED_RUNNING_READY','CONFIGURED_RUNTIME_UNVERIFIED')){throw 'TS_AUTOSTART_RECEIPT_INVALID'}
        foreach($key in @('result','phase','error_type')){
            if([string]$v.$key -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'TS_AUTOSTART_ENUM_INVALID'}
            Write-Output ('TS_AUTOSTART_'+$key.ToUpperInvariant()+'='+$v.$key)
        }
        foreach($key in @('hash_match','data_present','task_created','boot','noninteractive','limited','restart','ignore_new','unlimited','hidden','loopback','lan','version','library','processes','error_line')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 100000){throw 'TS_AUTOSTART_COUNT_INVALID'}
            Write-Output ('TS_AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        Write-Output ('TS_AUTOSTART_ERROR_CODE='+[long]$v.error_code)
    }
    if ($receipt.operation -ceq 'owner-autostart-apply') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('autostart-apply-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AUTOSTART-APPLY-V1' -or $v.nonce -cne $nonce -or $v.owner -cnotin @('NOT_APPLIED','APPLIED','HOLD','READBACK_MISMATCH')){throw 'AUTOSTART_APPLY_RECEIPT_INVALID'}
        foreach($key in @('owner','owner_state','error_type')){
            if([string]$v.$key -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'AUTOSTART_APPLY_ENUM_INVALID'}
            Write-Output ('AUTOSTART_APPLY_'+$key.ToUpperInvariant()+'='+$v.$key)
        }
        foreach($key in @('backup','window_hidden','restart','battery_start','battery_run','ignore_new','unlimited','logon','ts_executables','ts_links','ts_config_dirs','ts_unique_link','ts_candidate_dirs','error_line')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt 0 -or [long]$v.$key -gt 65535){throw 'AUTOSTART_APPLY_COUNT_INVALID'}
            Write-Output ('AUTOSTART_APPLY_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
    }
    if ($receipt.operation -ceq 'owner-autostart-audit') {
        $v=Get-Content -LiteralPath (Join-Path $outbox ('autostart-audit-'+$nonce+'.json')) -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-AUTOSTART-AUDIT-V1' -or $v.nonce -cne $nonce){throw 'AUTOSTART_RECEIPT_INVALID'}
        if($v.PSObject.Properties.Name -contains 'error_line'){
            if([long]$v.error_line -lt 0 -or [long]$v.error_line -gt 1000 -or [string]$v.error_type -cnotmatch '^[A-Za-z_]{1,100}$'){throw 'AUTOSTART_ERROR_INVALID'}
            Write-Output ('AUTOSTART_ERROR_LINE='+[long]$v.error_line)
            Write-Output ('AUTOSTART_ERROR_TYPE='+$v.error_type)
            return
        }
        foreach($key in @('owner_count','ts_count','ts_listeners','ts_exe','ts_exe_match','ts_args','ts_workdir','ts_config_arg','ts_user_match','ts_services','ts_service_auto','run_entries','startup_entries','owner_ready','ts_port','owner_elevated','ts_launcher_present')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt 0 -or [long]$v.$key -gt 65535){throw 'AUTOSTART_COUNT_INVALID'}
            Write-Output ('AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        foreach($key in @('ts_last_result','owner_last_result','ts_last_run','owner_last_run','ts_scheduler_log','ts_echo','ts_lan_echo','ts_library','ts_native_pid')){
            if($v.$key -isnot [ValueType] -or [long]$v.$key -lt -1 -or [long]$v.$key -gt 4294967295L){throw 'AUTOSTART_RESULT_INVALID'}
            Write-Output ('AUTOSTART_'+$key.ToUpperInvariant()+'='+[long]$v.$key)
        }
        foreach($e in @($v.ts_events)){
            if($null -eq $e){continue}
            if([int]$e.id -notin @(100,101,102,103,107,110,129,200,201,202,203) -or [long]$e.code -lt -2147483648L -or [long]$e.code -gt 4294967295L -or [long]$e.time -lt 0){throw 'AUTOSTART_EVENT_INVALID'}
            Write-Output ('AUTOSTART_TS_EVENT='+[int]$e.id+' CODE='+[long]$e.code+' TIME='+[long]$e.time)
        }
        foreach($kind in @('owner','ts')){
            if($v.($kind+'_count') -ne 1){continue}
            $f=$v.$kind
            foreach($key in @('state','logon_type')){
               if([string]$f.$key -cnotmatch '^[A-Za-z0-9_]{1,40}$'){throw 'AUTOSTART_ENUM_INVALID'}
               Write-Output ('AUTOSTART_'+$kind.ToUpperInvariant()+'_'+$key.ToUpperInvariant()+'='+$f.$key)
            }
            foreach($key in @('logon','boot','triggers','actions','hidden','window_hidden','restart','unlimited','ignore_new','battery_start','battery_run','enabled','start_available')){
               if($f.$key -isnot [ValueType] -or [long]$f.$key -lt 0 -or [long]$f.$key -gt 10000){throw 'AUTOSTART_SETTING_INVALID'}
               Write-Output ('AUTOSTART_'+$kind.ToUpperInvariant()+'_'+$key.ToUpperInvariant()+'='+[long]$f.$key)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-runtime-audit') {
        $auditPath = Join-Path $outbox ('owner-runtime-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $auditPath -PathType Leaf)) {
            throw 'HOSTOPS_OWNER_AUDIT_RECEIPT_MISSING'
        }
        $auditItem = Get-Item -LiteralPath $auditPath -Force
        if ($auditItem.Length -le 0 -or $auditItem.Length -gt 4096 -or
            ($auditItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_AUDIT_RECEIPT_INVALID'
        }
        $audit = Get-Content -LiteralPath $auditPath -Raw -Encoding UTF8 |
            ConvertFrom-Json
        $names = @(
            'owner_p3_p4_entrypoint.py',
            'owner_p3_p4_runtime.py',
            'p3_signed_signal_to_owner.py',
            'owner_session_bridge.py',
            'automatic_vietsub_flow.py',
            'brain_english_inbox.py',
            'owner_r2_progressive_registry.py',
            'owner_full_flow_snapshot_v4.py',
            'dual_subtitle_catalog.py',
            'p3_p4_shared_https_route_r0.py'
        )
        if (@($audit.PSObject.Properties.Name | Sort-Object) -join ',' -cne
                'heartbeat,inflight_count,modules,nonce,observed_utc_epoch,schema,task_state' -or
            $audit.schema -cne 'TTV-OWNER-RUNTIME-AUDIT-V1' -or
            $audit.nonce -cne $nonce -or
            $audit.task_state -cnotin @('Running','Ready','Disabled','UNKNOWN') -or
            $audit.heartbeat -cnotin @('FRESH_PID_BOUND','NOT_VERIFIED') -or
            ($audit.inflight_count -isnot [int] -and $audit.inflight_count -isnot [long])) {
            throw 'HOSTOPS_OWNER_AUDIT_SCHEMA_INVALID'
        }
        $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -
            [long]$audit.observed_utc_epoch
        if ($age -lt 0 -or $age -gt 180 -or
            $audit.inflight_count -lt -1 -or $audit.inflight_count -gt 10000 -or
            (@($audit.modules.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($names | Sort-Object) -join ',')) {
            throw 'HOSTOPS_OWNER_AUDIT_BOUNDS_INVALID'
        }
        Write-Output ('HOSTOPS_OWNER_AUDIT_TASK=' + $audit.task_state)
        Write-Output ('HOSTOPS_OWNER_AUDIT_HEARTBEAT=' + $audit.heartbeat)
        Write-Output ('HOSTOPS_OWNER_AUDIT_INFLIGHT=' + $audit.inflight_count)
        foreach ($name in $names) {
            $value = [string]$audit.modules.$name
            if ($value -cnotmatch '^[0-9a-f]{64}$' -and
                $value -cnotin @('MISSING','INVALID','UNREADABLE')) {
                throw 'HOSTOPS_OWNER_AUDIT_MODULE_RESULT_INVALID'
            }
            $key = ($name.Replace('.','_')).ToUpperInvariant()
            Write-Output ("HOSTOPS_OWNER_AUDIT_$key=$value")
        }
    }
    if ($receipt.operation -ceq 'agy-website-srt-diagnostic') {
        $summaryFile = Join-Path $outbox ('agy-website-diag-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $summaryFile -PathType Leaf)) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_SUMMARY_MISSING'
        }
        $summaryItem = Get-Item -LiteralPath $summaryFile -Force
        if ($summaryItem.Length -le 0 -or $summaryItem.Length -gt 1024 -or
            ($summaryItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_SUMMARY_INVALID'
        }
        $summary = Get-Content -LiteralPath $summaryFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $fields = @('schema','nonce','prior','owner_log','error','agy_output',
                    'srt','bytes','cues','sha_match')
        $allowedErrors = @('UNDETERMINED','OWNER_OPS_OPERATION_EXIT',
            'OWNER_OPS_PINNED_SOURCE_FAILURE',
            'AGY_WEBSITE_SMOKE_CLI_NOT_AVAILABLE',
            'AGY_WEBSITE_SMOKE_NOT_STARTED','AGY_WEBSITE_SMOKE_TIMEOUT',
            'AGY_WEBSITE_SMOKE_COMMAND_FAILED',
            'AGY_WEBSITE_SMOKE_SRT_NOT_SAVED',
            'AGY_WEBSITE_SMOKE_SRT_SIZE_INVALID',
            'AGY_WEBSITE_SMOKE_NOT_SRT','AGY_WEBSITE_SMOKE_DIFFERENT_BYTES')
        if ($summary.schema -cne 'TTV-AGY-WEBSITE-DIAG-V1' -or
            $summary.nonce -cne $nonce -or
            (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($fields | Sort-Object) -join ',') -or
            $summary.prior -cnotin @('NOT_FOUND','FAILED_NO_RETRY','OTHER') -or
            $summary.owner_log -cnotin @('FOUND','NOT_FOUND') -or
            $summary.error -cnotin $allowedErrors -or
            $summary.agy_output -cnotin @('PRESENT','EMPTY','NOT_FOUND') -or
            $summary.srt -cnotin @('NOT_FOUND','EXACT_VALID_SRT',
                'VALID_DIFFERENT_HASH','INVALID_SRT','INVALID_SIZE_OR_LINK') -or
            $summary.sha_match -cnotin @('UNKNOWN','YES','NO') -or
            $summary.bytes -isnot [ValueType] -or
            [int]$summary.bytes -lt 0 -or [int]$summary.bytes -gt 2000000 -or
            $summary.cues -isnot [ValueType] -or
            [int]$summary.cues -lt 0 -or [int]$summary.cues -gt 50000) {
            throw 'HOSTOPS_AGY_WEBSITE_DIAG_CONTRACT_INVALID'
        }
        foreach ($field in @('prior','owner_log','error','agy_output',
                             'srt','bytes','cues','sha_match')) {
            $value = [string]$summary.PSObject.Properties[$field].Value
            Write-Output ('AGY_WEBSITE_DIAG_' + $field.ToUpperInvariant() + '=' + $value)
        }
    }
    if ($receipt.operation -ceq 'owner-ef-r04a-offline') {
        $f=Join-Path $outbox ('ef-r04a-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','initial_count','initial_batches','extension_count','total_translated','mock_calls','unique_ordinals','first_batch','last_batch','timeline_match','reopen_no_calls','segment_complete','film_complete','p4_applied','p4_duplicate_noop','changed_source_rejected','elapsed_ms','real_provider_calls','media_http_requests')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04A-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.real_provider_calls -ne 0 -or $v.media_http_requests -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04A_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04b-offline') {
        $f=Join-Path $outbox ('ef-r04b-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','initial_count','initial_batches','extension_count','total_translated','mock_calls','unique_ordinals','first_batch','last_batch','timeline_match','reopen_no_calls','segment_complete','film_complete','p4_applied','p4_duplicate_noop','changed_source_rejected','elapsed_ms','real_provider_calls','media_http_requests','stable_identity','overlap_reused','overlap_conflict_rejected','receiver_source_rejected','off_preserved','p4_reopen','legacy_full_srt_pass','legacy_mock_calls')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04B-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.real_provider_calls -ne 0 -or $v.media_http_requests -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04B_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04c-live') {
        $f=Join-Path $outbox ('ef-r04c-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','scope')
        $nums=@('checkpoint_count','window_count','start_ordinal','end_ordinal','start_ms','end_ms','source_roundtrip','total_translated','committed_batches','existing_batches','new_committed_batches','new_provider_success_batches','ms_50','ms_120','ms_200','elapsed_ms','last_end_ms','segment_complete','film_complete','timeline_match','nonempty','over_17cps','over_42chars','over_2lines','unchanged_text','nonascii_letter_cues','max_cps_x100','mean_cps_x100','output_saved','media_http_requests','tv_publish')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04C-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.media_http_requests -ne 0 -or $v.tv_publish -ne 0 -or $v.film_complete -ne 0 -or $v.total_translated -gt 200 -or $v.new_provider_success_batches -gt 3 -or $v.committed_batches -gt 3){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04C_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r04d-offline') {
        $f=Join-Path $outbox ('ef-r04d-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R04_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','qa_status')
        $nums=@('checkpoint_count','forbidden_calls','replayed_batches','replayed_segments','replay_50_ms','replay_120_ms','replay_200_ms','replay_ms','recovered_cues','merged_bytes_match','live_50_ms','live_120_ms','live_200_ms','qa_flagged','qa_speed','qa_line_long','qa_many_lines','qa_non_nfc','qa_mojibake','qa_whitespace','mean_cps_x100','max_cps_x100','unchanged_text','qa_first50','qa_next70','qa_last80','originals_unchanged','original_files','elapsed_ms','plan_10_chars','plan_10_span_ms','plan_10_batches','plan_20_chars','plan_20_span_ms','plan_20_batches','plan_30_chars','plan_30_span_ms','plan_30_batches','plan_50_chars','plan_50_span_ms','plan_50_batches')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R04D-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R04_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R04_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000){throw 'EF_R04_METRIC_INVALID'}}
        if($v.forbidden_calls -ne 0 -or $v.recovered_cues -gt 200 -or $v.replayed_batches -gt 3 -or $v.qa_flagged -gt 200){throw 'EF_R04_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R04D_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ef-r03-readonly') {
        $f=Join-Path $outbox ('ef-r03-'+$nonce+'.json')
        $item=Get-Item -LiteralPath $f -Force -ErrorAction Stop
        if($item.Length -le 0 -or $item.Length -gt 8192 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'EF_R03_SUMMARY_INVALID'}
        $v=Get-Content -LiteralPath $f -Raw|ConvertFrom-Json
        $strings=@('state','identity','ffmpeg','ffprobe','fixture','track_choice','sub_langs','ffp_state','method','cue_cache','indexed_state','target_kind','checkpoint_state')
        $nums=@('fixture_cues','fixture_bytes','fixture_size','fixture_ms','live_cues','first_ms','fifty_ms','one20_ms','live_ms','live_bytes','requests','clusters','piece_bytes','piece_addresses','readers_before','readers_after','torrent_data_delta','loaded_before','loaded_after','en_tracks','en_utf8_tracks','en_text_other','en_forced','en_eligible','en_default','sub_tracks','sub_utf8','sub_other_text','sub_bitmap','sub_unknown_lang','sub_default_lang','en_name_only','ffp_sub_tracks','ffp_en_tracks','ffp_en_text','ffp_en_bitmap','indexed_a','indexed_b','index_entries_a','index_entries_b','cluster_first_ms','cluster_last_ms','cluster_complete_ms','track_a_cues','track_b_cues','track_a_first_ms','track_a_50_ms','track_a_120_ms','track_b_first_ms','track_b_50_ms','track_b_120_ms','track_a_first_pts_ms','track_b_first_pts_ms','index_payload_bytes','index_requests','fixture_b_cues','cold_pieces','cold_piece_nominal','cold_payload_bytes','warm_payload_bytes','cache_refreshes','window_hits','target_last_pts_ms','target_missing_relative','target_duplicate_points','target_unique_index_points','index_first_ms','resume_loaded','resume_new','resume_saved','resume_active_ms','resume_first_ms','resume_50_ms','resume_120_ms','resume_next_index','sparse_total','sparse_prefix','sparse_holes','sparse_skipped','sparse_last_ordinal','sparse_first_missing','sparse_ready_50','sparse_ready_120','sparse_first_capture_ms','map_points','map_warm','map_partial','map_missing','map_unknown','map_first_ms','map_last_ms','map_runs','map_longest','map_longest_start_ms','map_longest_end_ms','map_first120_warm','map_reader_piece','map_reader_start','map_reader_end','map_reader_before_ms','map_reader_after_ms','map_reader_near_warm','map_snapshot_ms','map_attempted','map_capture_first_ms','map_capture_last_ms','map_saved_longest','map_saved_start_ms','map_saved_end_ms','map_ready_region50','map_ready_region120')
        $expected=@('schema','nonce')+$strings+$nums
        if($v.schema -cne 'TTV-EF-R03-V1' -or $v.nonce -cne $nonce -or (@($v.PSObject.Properties.Name|Sort-Object)-join ',') -cne (@($expected|Sort-Object)-join ',')){throw 'EF_R03_FIELDS_INVALID'}
        foreach($k in $strings){if([string]$v.$k -cnotmatch '^[A-Za-z0-9._+\-]{1,100}$'){throw 'EF_R03_STRING_INVALID'}}
        foreach($k in $nums){if($v.$k -isnot [ValueType] -or [long]$v.$k -lt -1 -or [long]$v.$k -gt 1000000000000000){throw 'EF_R03_METRIC_INVALID'}}
        if($v.live_cues -gt 1400 -or $v.requests -gt 300 -or $v.live_bytes -gt 16777216 -or $v.cold_pieces -ne 0 -or $v.cold_payload_bytes -ne 0 -or $v.resume_saved -gt 1400 -or $v.resume_loaded -gt $v.resume_saved -or $v.sparse_total -gt 1400 -or $v.resume_new -gt 120 -or $v.map_points -gt 1400 -or $v.sparse_prefix -gt $v.sparse_total -or $v.sparse_ready_50 -ne [int]($v.sparse_prefix -ge 50) -or $v.sparse_ready_120 -ne [int]($v.sparse_prefix -ge 120)){throw 'EF_R03_BUDGET_INVALID'}
        foreach($k in ($strings+$nums)){Write-Output ('HOSTOPS_EF_R03_'+$k.ToUpperInvariant()+'='+$v.$k)}
    }
    if ($receipt.operation -ceq 'owner-ts-ebml-owner-readonly') {
        $summaryFile = Join-Path $outbox ('owner-ebml-cues-' + $nonce + '.json')
        if (-not (Test-Path -LiteralPath $summaryFile -PathType Leaf)) {
            throw 'HOSTOPS_OWNER_EBML_SUMMARY_MISSING'
        }
        $summaryItem = Get-Item -LiteralPath $summaryFile -Force
        if ($summaryItem.Length -le 0 -or $summaryItem.Length -gt 512 -or
            ($summaryItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'HOSTOPS_OWNER_EBML_SUMMARY_INVALID'
        }
        $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
        $metrics = @('state','identity','en_ffp','en_mkv','cues_indexed',
                     'cues_relative','cues_verified','bytes','requests','ms','first_ten_ms')
        $expected = @('schema','nonce') + $metrics
        if ($row.schema -cne 'TTV-OWNER-EBML-CUES-V1' -or
            $row.nonce -cne $nonce -or
            (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                (@($expected | Sort-Object) -join ',') -or
            [string]$row.state -cnotmatch '^[A-Z0-9_]{3,50}$' -or
            $row.identity -cnotin @('UNVERIFIED','OWNER_EVENT_MATCH')) {
            throw 'HOSTOPS_OWNER_EBML_FIELDS_INVALID'
        }
        $maxima = @{en_ffp=128;en_mkv=128;cues_indexed=30000;
                    cues_relative=30000;cues_verified=120;bytes=8388608;
                    requests=300;ms=160000;first_ten_ms=160000}
        foreach ($field in @($metrics | Where-Object { $_ -notin @('state','identity') })) {
            if ($row.$field -isnot [ValueType] -or
                [long]$row.$field -lt 0 -or [long]$row.$field -gt $maxima[$field]) {
                throw 'HOSTOPS_OWNER_EBML_COUNTER_INVALID'
            }
        }
        foreach ($field in $metrics) {
            Write-Output ('HOSTOPS_OWNER_EBML_' + $field.ToUpperInvariant() + '=' + $row.$field)
        }
        Write-Output 'HOSTOPS_OWNER_EBML_READONLY_PASS'
    }
    if ($receipt.operation -ceq 'owner-ts-en-sidecar-readonly') {
        $summaryFile = Join-Path $outbox 'owner-ts-en-sidecar.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $required = @('schema','nonce','state','metadata','endpoint',
                              'en_tracks','installed_reader','download','cues','byte_count')
                if ($row.schema -ceq 'TTV-OWNER-TS-EN-SIDECAR-V1' -and
                    $row.nonce -ceq $nonce -and
                    (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($required | Sort-Object) -join ',') -and
                    [string]$row.state -cmatch '^[A-Z0-9_]{3,70}$' -and
                    $row.metadata -cin @('NOT_RUN','MATCH','MISMATCH','UNAVAILABLE') -and
                    [string]$row.endpoint -cmatch '^[A-Z0-9_]{3,35}$' -and
                    $row.installed_reader -cin @('NOT_RUN','MISSING','FAILED','PRESENT') -and
                    $row.download -cin @('NOT_RUN','FAILED','VALID_SRT') -and
                    $row.en_tracks -is [ValueType] -and [int]$row.en_tracks -ge 0 -and
                    [int]$row.en_tracks -le 64 -and
                    $row.cues -is [ValueType] -and [int]$row.cues -ge 0 -and
                    [int]$row.cues -le 30000 -and
                    $row.byte_count -is [ValueType] -and [int]$row.byte_count -ge 0 -and
                    [int]$row.byte_count -le 262144) {
                    foreach ($field in @('state','metadata','endpoint','en_tracks',
                               'installed_reader','download','cues','byte_count')) {
                        Write-Output ('HOSTOPS_TS_EN_' + $field.ToUpperInvariant() +
                                      '=' + $row.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-ts-embedded-en-readonly') {
        $summaryFile = Join-Path $outbox 'owner-ts-embedded-en.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $row = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $required = @('schema','nonce','state','metadata','ffp','en_text',
                              'en_bitmap','unlabeled_text','other_subs','elapsed_ms','ffmpeg',
                              'en_default','track_choice','prefix_result','prefix_cues',
                              'prefix_elapsed_ms','prefix_bytes','en_forced',
                              'play_status','play_elapsed_ms','play_bytes',
                              'prefix_error','prefix_exit','prefix_progress_s')
                if ($row.schema -ceq 'TTV-OWNER-EMBEDDED-EN-V1' -and
                    $row.nonce -ceq $nonce -and
                    (@($row.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($required | Sort-Object) -join ',') -and
                    [string]$row.state -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $row.metadata -cin @('NOT_RUN','MATCH') -and
                    [string]$row.ffp -cmatch '^[A-Z0-9_]{3,30}$' -and
                    $row.ffmpeg -cin @('NOT_CHECKED','AVAILABLE','MISSING') -and
                    $row.track_choice -cin @('NOT_RUN','UNIQUE_DEFAULT','UNIQUE_NONFORCED','SAMPLE_ONLY') -and
                    [string]$row.play_status -cmatch '^(NOT_RUN|HTTP_[0-9]{3}|HTTP_OTHER|READ_TIMEOUT|UNAVAILABLE)$' -and
                    $row.prefix_error -cin @('NONE','HTTP_AUTH','HTTP_NOT_FOUND','TIMEOUT',
                                            'STREAM_MAP_INVALID','INVALID_MEDIA','CONNECTION_REFUSED',
                                            'INPUT_OPEN_FAILED','OTHER_FFMPEG_ERROR') -and
                    $row.prefix_exit -cin @('NOT_RUN','KILLED_AT_LIMIT','ZERO','NONZERO') -and
                    $row.prefix_result -cin @('NOT_RUN','FFMPEG_LAUNCH_FAILED',
                                               'CUES_120_REACHED','PARTIAL_CUES',
                                               'NO_CUES_BEFORE_DEADLINE','OUTPUT_CAP_REACHED') -and
                    $row.en_text -is [ValueType] -and [int]$row.en_text -ge 0 -and
                    [int]$row.en_text -le 128 -and
                    $row.en_bitmap -is [ValueType] -and [int]$row.en_bitmap -ge 0 -and
                    [int]$row.en_bitmap -le 128 -and
                    $row.unlabeled_text -is [ValueType] -and [int]$row.unlabeled_text -ge 0 -and
                    [int]$row.unlabeled_text -le 128 -and
                    $row.other_subs -is [ValueType] -and [int]$row.other_subs -ge 0 -and
                    [int]$row.other_subs -le 128 -and
                    $row.elapsed_ms -is [ValueType] -and [int]$row.elapsed_ms -ge 0 -and
                    [int]$row.elapsed_ms -le 120000 -and
                    $row.en_default -is [ValueType] -and [int]$row.en_default -ge 0 -and
                    [int]$row.en_default -le 128 -and
                    $row.prefix_cues -is [ValueType] -and [int]$row.prefix_cues -ge 0 -and
                    [int]$row.prefix_cues -le 120 -and
                    $row.prefix_elapsed_ms -is [ValueType] -and [int]$row.prefix_elapsed_ms -ge 0 -and
                    [int]$row.prefix_elapsed_ms -le 120000 -and
                    $row.prefix_bytes -is [ValueType] -and [int]$row.prefix_bytes -ge 0 -and
                    [int]$row.prefix_bytes -le 262144 -and
                    $row.en_forced -is [ValueType] -and [int]$row.en_forced -ge 0 -and
                    [int]$row.en_forced -le 128 -and
                    $row.play_elapsed_ms -is [ValueType] -and [int]$row.play_elapsed_ms -ge 0 -and
                    [int]$row.play_elapsed_ms -le 120000 -and
                    $row.play_bytes -is [ValueType] -and [int]$row.play_bytes -ge 0 -and
                    [int]$row.play_bytes -le 1048576 -and
                    $row.prefix_progress_s -is [ValueType] -and [int]$row.prefix_progress_s -ge 0 -and
                    [int]$row.prefix_progress_s -le 86400) {
                    foreach ($field in @('state','metadata','ffp','en_text',
                                         'en_bitmap','unlabeled_text','other_subs',
                                         'elapsed_ms','ffmpeg','en_default',
                                         'track_choice','prefix_result','prefix_cues',
                                         'prefix_elapsed_ms','prefix_bytes','en_forced',
                                         'play_status','play_elapsed_ms',
                                         'play_bytes','prefix_error','prefix_exit','prefix_progress_s')) {
                        Write-Output ('HOSTOPS_EMBEDDED_' + $field.ToUpperInvariant() +
                                      '=' + $row.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-en406-recovery-diagnostic') {
        $summaryFile = Join-Path $outbox 'en406-recovery-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','quarantine','restore','task','marker','p2')
                $causes = @('RECEIPT_NOT_UNIQUE','PRIVATE_LOG_MISSING','PRIVATE_LOG_INVALID',
                    'UNCLASSIFIED_PRIVATE_ERROR','MARKER_ARCHIVED_THEN_FAILED',
                    'TASK_DISABLED_MARKER_ORIGINAL','INTERACTIVE_OWNER_REQUIRED',
                    'ROOT_MISSING','ROOT_REPARSE_POINT','OWNER_TASK_IDENTITY_DRIFT',
                    'OWNER_TASK_NOT_RUNNING','PENDING_OWNER_EVENT',
                    'P2_UNKNOWN_OR_ACTIVE_EFFECT','MARKER_NOT_UNIQUE','FILE_MISSING',
                    'FILE_UNTRUSTED','MARKER_CONTENT_CHANGED','BLOCKED_EVENT_NOT_FOUND',
                    'BLOCKED_EVENT_NOT_RECENT','MULTIPLE_RECENT_BLOCKED_EVENTS',
                    'LATEST_BLOCKED_EVENT_NOT_BOUND','OWNER_EVENT_CLAIM_INVALID',
                    'MARKER_NEWER_THAN_EVENT','CURRENT_AI_EN_ALREADY_CACHED',
                    'CURRENT_LEGACY_EN_ALREADY_CACHED','CURRENT_FAILURE_TRACE_NOT_PROVEN',
                    'HEALTH_NOT_READABLE','UNEXPECTED_WORKER_COUNT',
                    'OWNER_WORKER_IDENTITY_UNVERIFIED','WORKERS_STILL_RUNNING',
                    'PREMOVE_CLAIM_DRIFT','ARCHIVED_BYTES_MISMATCH',
                    'RESTART_NEW_OWNER_NOT_VERIFIED','OWNER_INTERACTIVE_REQUIRED',
                    'OWNER_INSTALL_ROOT_INVALID','POST_QUARANTINE_TASK_NOT_DISABLED',
                    'OWNER_WORKERS_PRESENT','P2_STATE_MISSING',
                    'EXACT_B11_ARCHIVE_NOT_VERIFIED','REPARSE_PATH',
                    'B11_NO_RETRY_LEDGER_INVALID','P2_INFLIGHT_OR_ACTIVE_LOCK',
                    'PREVIOUS_HEALTH_UNREADABLE','INSTALLED_SOURCE_DRIFT',
                    'SOURCE_HASH_MISMATCH','POST_QUARANTINE_CONCURRENCY_DRIFT',
                    'BACKUP_HASH_MISMATCH','INSTALLED_HASH_MISMATCH',
                    'OFFLINE_IMPORT_FAILED','FRESH_OWNER_HEALTH_NOT_VERIFIED',
                    'POST_RESTART_SOURCE_HASH_DRIFT')
                if ($summary.schema -ceq 'TTV-OWNER-EN406-RECOVERY-DIAG-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($fields | Sort-Object) -join ',') -and
                    $summary.quarantine -cin $causes -and
                    $summary.restore -cin $causes -and
                    $summary.task -cin @('Running','Ready','Disabled','OTHER') -and
                    $summary.marker -cin @('UNKNOWN','ONE_ARCHIVED_NONE_ACTIVE',
                        'ONE_ACTIVE_NONE_ARCHIVED','MULTIPLE_ACTIVE','NO_MARKER_SEEN',
                        'MIXED_MARKER_STATE') -and
                    $summary.p2 -cin @('UNKNOWN','CLEAR','BUSY_OR_UNCERTAIN')) {
                    Write-Output ('HOSTOPS_EN406_DIAG_QUARANTINE=' + $summary.quarantine)
                    Write-Output ('HOSTOPS_EN406_DIAG_RESTORE=' + $summary.restore)
                    Write-Output ('HOSTOPS_EN406_DIAG_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_EN406_DIAG_MARKER=' + $summary.marker)
                    Write-Output ('HOSTOPS_EN406_DIAG_P2=' + $summary.p2)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-title178-diagnostic') {
        # Strictly bounded Owner-produced enum. Never print private log text.
        $summaryFile = Join-Path $outbox 'title178-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                if ($summary.schema -ceq 'TTV-OWNER-TITLE178-DIAG-V4' -and
                    $summary.nonce -ceq $nonce -and
                    $summary.code -cmatch '^[A-Z0-9_]{3,80}$' -and
                    $summary.primary -cmatch '^[A-Z0-9_]{3,80}$' -and
                    [int]$summary.new_count -ge 0 -and [int]$summary.new_count -le 6 -and
                    $summary.backup -cin @('NOT_PROVEN','ORIGINAL_SIX_MATCH','BACKUP_DIFFERS') -and
                    $summary.task -cin @('UNKNOWN','RUNNING','READY','NOT_RUNNING') -and
                    $summary.health -cin @('NOT_VERIFIED','READY_FRESH','READY_STALE') -and
                    $summary.import_issue -cmatch '^[A-Z0-9_]{3,90}$' -and
                    $summary.health_identity -cin @('NOT_VERIFIED','PID_NOT_FOUND',
                        'CMDLINE_MISMATCH','PID_SID_MATCH','PID_SID_MISMATCH')) {
                    Write-Output ('HOSTOPS_OWNER_TITLE178_DIAG=' + $summary.code)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_PRIMARY=' + $summary.primary)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_NEW_MODULES=' + [int]$summary.new_count + '/6')
                    Write-Output ('HOSTOPS_OWNER_TITLE178_BACKUP=' + $summary.backup)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_HEALTH=' + $summary.health)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_IMPORT_ISSUE=' + $summary.import_issue)
                    Write-Output ('HOSTOPS_OWNER_TITLE178_HEALTH_IDENTITY=' + $summary.health_identity)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-source-trace-readonly') {
        $summaryFile = Join-Path $outbox 'source-trace.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','scope','title_source','search',
                    'route','download','cached','en_source','p2_outcome','p4_reject')
                $safeP4Rejects = @('NOT_OBSERVED','OTHER','UNCLASSIFIED',
                    'P4_ACTIVATE_SCHEMA_INVALID','P4_ACTIVATE_AUTH_INVALID',
                    'P4_ACTIVATE_REPLAY','P4_TOO_MANY_SESSIONS',
                    'P4_ASSUMED_SOURCE_MISSING','P4_PROGRESSIVE_FEED_BIND_FAILED',
                    'P4_READY_FEED_PUBLISH_FAILED','P4_TRANSLATION_START_FAILED',
                    'P3_READY_NO_CURRENT_ACCEPTED_SOURCE',
                    'P3_READY_CURRENT_MEDIA_OR_CONSENT_CHANGED',
                    'P3_READY_PRIVATE_SOURCE_NOT_READY',
                    'P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ROLLING_TV_SESSION_CHANGED',
                    'P4_ROLLING_CHECKPOINT_INVALID','P4_ROLLING_CHECKPOINT_NOT_VERIFIED',
                    'P4_ROLLING_CHECKPOINT_HASH_CHANGED','P4_ROLLING_CHECKPOINT_GAP',
                    'P4_ROLLING_SOURCE_NOT_VERIFIED','P4_ROLLING_SOURCE_RECEIPT_INVALID',
                    'P4_ROLLING_SOURCE_INDEX_INVALID','P4_ROLLING_ABANDONED_JOB_HOLD',
                    'P4_ROLLING_SOURCE_CHANGED','P4_ROLLING_REVISION_IDENTITY_INVALID')
                if ($summary.schema -ceq 'TTV-OWNER-SOURCE-TRACE-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','CURRENT_OWNER_REQUEST',
                        'SESSION_NOT_IN_TAIL','OWNER_HEALTH_UNVERIFIED') -and
                    $summary.title_source -cin @('NOT_OBSERVED','TORRENT_ALIAS','VIDEO_FILENAME') -and
                    $summary.search -cin @('NOT_OBSERVED','NO_TITLE','ROUTE_EVALUATED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.download -cin @('YES','NO') -and
                    $summary.cached -cin @('YES','NO') -and
                    $summary.en_source -cin @('NOT_OBSERVED','LOCAL_DIRECT',
                        'TORRENT_SIDECAR','CACHED') -and
                    $summary.p2_outcome -cin @('NOT_OBSERVED','VI_READY',
                        'VIETSUB_READY','REVIEW_REQUIRED') -and
                    $summary.p4_reject -cin $safeP4Rejects) {
                    Write-Output ('HOSTOPS_OWNER_SOURCE_SCOPE=' + $summary.scope)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_TITLE=' + $summary.title_source)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_SEARCH=' + $summary.search)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_ROUTE=' + $summary.route)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_DOWNLOAD=' + $summary.download)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_CACHED=' + $summary.cached)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_EN_SOURCE=' + $summary.en_source)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_P2_OUTCOME=' + $summary.p2_outcome)
                    Write-Output ('HOSTOPS_OWNER_SOURCE_P4_REJECT=' + $summary.p4_reject)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-live-candidates-readonly') {
        $summaryFile = Join-Path $outbox 'live-candidates.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','scope','p3','route','reason',
                    'vi_rows','vi_ranked','vi_confident','en_rows','en_total',
                    'en_ranked','en_confident','en_top_score','en_top_confident',
                    'en_top_source','en_top_year','en_top_group',
                    'en_top_resolution','en_top_codec','download','cached','p2','p4')
                $countFields = @('vi_rows','vi_ranked','vi_confident',
                    'en_rows','en_total','en_ranked','en_confident','en_top_score')
                $matchFields = @('en_top_source','en_top_year','en_top_group',
                    'en_top_resolution','en_top_codec')
                $valid = $summary.schema -ceq 'TTV-OWNER-P2-LIVE-CANDIDATES-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','PRIVATE_LOG_UNAVAILABLE',
                        'OWNER_HEALTH_NOT_FRESH','SESSION_NOT_IN_TAIL',
                        'NO_DISPATCH_SINCE_RESTART','CURRENT_OWNER_SESSION','LOCAL_READ_ERROR') -and
                    $summary.p3 -cin @('NOT_OBSERVED','DISPATCHED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.reason -cin @('NOT_OBSERVED','CONFIDENT_VI_RELEASE',
                        'CONFIDENT_EN_RELEASE','EN_COVERAGE_INCOMPLETE',
                        'NO_CONFIDENT_UNAMBIGUOUS_RELEASE','NO_RANKABLE_SUBTITLES',
                        'VI_COVERAGE_INCOMPLETE') -and
                    $summary.en_top_confident -cin @('NOT_OBSERVED','YES','NO') -and
                    $summary.download -cin @('YES','NO') -and
                    $summary.cached -cin @('YES','NO') -and
                    $summary.p2 -cin @('NOT_OBSERVED','CLAIMED','BLOCKED',
                        'VI_READY','VIETSUB_READY','REVIEW_REQUIRED') -and
                    $summary.p4 -cin @('NOT_OBSERVED','REVISION_READY')
                foreach ($field in $matchFields) {
                    if ($summary.$field -cnotin @('NOT_OBSERVED','MATCH',
                            'MISSING','CONFLICT')) { $valid = $false }
                }
                foreach ($field in $countFields) {
                    if ($summary.$field -isnot [ValueType] -or
                        [int]$summary.$field -lt -1 -or
                        [int]$summary.$field -gt 10000000) { $valid = $false }
                }
                if ($valid) {
                    foreach ($field in @('scope','p3','route','reason')) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                    foreach ($field in $countFields) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + [int]$summary.$field)
                    }
                    foreach ($field in (@('en_top_confident') + $matchFields +
                        @('download','cached','p2','p4'))) {
                        Write-Output ('HOSTOPS_LIVE_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                } else { throw 'HOSTOPS_LIVE_CANDIDATE_RECEIPT_INVALID' }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-installed-hashes-readonly') {
        $summaryFile = Join-Path $outbox 'p2-baseline.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','opensubtitles','owner_bridge','p4_registry','owner')
                if ($summary.schema -cne 'TTV-P2-BASELINE-HASH-V1' -or
                    $summary.nonce -cne $nonce -or
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -cne
                        (@($fields | Sort-Object) -join ',') -or
                    $summary.opensubtitles -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.owner_bridge -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.p4_registry -cnotmatch '^(NOT_OBSERVED|[0-9a-f]{64})$' -or
                    $summary.owner -cnotin @('NOT_OBSERVED','RUNNING','READY','OTHER')) {
                    throw 'HOSTOPS_P2_BASELINE_INVALID'
                }
                Write-Output ('HOSTOPS_P2_BASELINE_OPENSUBTITLES=' + $summary.opensubtitles)
                Write-Output ('HOSTOPS_P2_BASELINE_OWNER_BRIDGE=' + $summary.owner_bridge)
                Write-Output ('HOSTOPS_P2_BASELINE_P4_REGISTRY=' + $summary.p4_registry)
                Write-Output ('HOSTOPS_P2_BASELINE_OWNER=' + $summary.owner)
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-block-trace-readonly') {
        $summaryFile = Join-Path $outbox 'block-trace.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $fields = @('schema','nonce','scope','p3','route','claimed',
                    'blocked','reason','exception_type','exception_code',
                    'fault_site','provider_claim','cache','p4')
                $valid = $summary.schema -ceq 'TTV-OWNER-P2-BLOCK-TRACE-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($fields | Sort-Object) -join ',') -and
                    $summary.scope -cin @('NOT_OBSERVED','LOG_UNAVAILABLE','HEALTH_STALE',
                        'SESSION_NOT_IN_TAIL','NO_DISPATCH','CURRENT_OWNER_SESSION','LOCAL_READ_ERROR') -and
                    $summary.p3 -cin @('NOT_OBSERVED','DISPATCHED') -and
                    $summary.route -cin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE',
                        'REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.claimed -cin @('YES','NO') -and
                    $summary.blocked -cin @('YES','NO') -and
                    $summary.provider_claim -cin @('YES','NO') -and
                    $summary.cache -cin @('YES','NO') -and
                    $summary.p4 -cin @('NOT_OBSERVED','REVISION_READY','P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_AUTH_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REJECTED_','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REPLAY','P4_ACTIVATE_REJECTED_P4_ACTIVATE_SCHEMA_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATION_REQUEST_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MAP_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MISSING','P4_ACTIVATE_REJECTED_P4_DERIVATION_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_DEVICE_SECRET_INVALID','P4_ACTIVATE_REJECTED_P4_EVENT_CALLBACK_INVALID','P4_ACTIVATE_REJECTED_P4_HTTPS_TLS_CONTEXT_REQUIRED','P4_ACTIVATE_REJECTED_P4_MOCK_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_MOCK_ONE_MEDIA_ONLY','P4_ACTIVATE_REJECTED_P4_MOCK_SOURCE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PAIRED_PORT_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FEED_BIND_FAILED','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FEED_PUBLISH_FAILED','P4_ACTIVATE_REJECTED_P4_REVISION_CURRENT_SOURCE_HOLD','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_200','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_204','P4_ACTIVATE_REJECTED_P4_ROLLING_ABANDONED_JOB_HOLD','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_GAP','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_HASH_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ACTIVATE_REJECTED_P4_ROLLING_REVISION_IDENTITY_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SELECTED_MEDIA_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_INDEX_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_RECEIPT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_TORRSERVER_FILE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_TV_SESSION_CHANGED','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_INVALID','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SESSIONS','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SOURCES','P4_ACTIVATE_REJECTED_P4_TRANSLATION_START_FAILED','P4_ACTIVATE_REJECTED_P4_VARIANT_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_VARIANT_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_VARIANT_UNSUPPORTED','P4_ACTIVATE_REJECTED_P4_VERIFIED_VI_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_UNCLASSIFIED','P4_ACTIVATE_REJECTED_OTHER','P4_REVISION_CURRENT_SOURCE_HOLD') -and
                    $summary.exception_type -cmatch '^(NOT_OBSERVED|OTHER|SubtitleApiError|ValueError|OSError|RuntimeError|FileNotFoundError|TimeoutError)$' -and
                    $summary.exception_code -cmatch '^[A-Z0-9_]{3,100}$' -and
                    $summary.reason -cmatch '^[A-Z0-9_]{3,100}$' -and
                    $summary.fault_site -cmatch '^[a-zA-Z0-9_]{3,80}$'
                if (-not $valid) { throw 'HOSTOPS_BLOCK_TRACE_INVALID' }
                foreach ($field in @('scope','p3','route','claimed','blocked',
                    'reason','exception_type','exception_code','fault_site',
                    'provider_claim','cache','p4')) {
                    Write-Output ('HOSTOPS_BLOCK_TRACE_' +
                        $field.ToUpperInvariant() + '=' + $summary.$field)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-candidate-audit-readonly') {
        $summaryFile = Join-Path $outbox 'candidate-audit.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 1024 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','state','route','reason','title',
                    'vi_rows','vi_ranked','vi_confident','en_rows','en_ranked',
                    'en_confident','en_total','top_score','top_source','top_year',
                    'top_group','top_resolution','gap')
                if ($summary.schema -ceq 'TTV-OWNER-CANDIDATE-AUDIT-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.state -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $summary.route -cin @('UNKNOWN','VI_READY','EN_TRANSLATE','REVIEW_REQUIRED','NO_MATCH') -and
                    $summary.reason -cmatch '^[A-Z0-9_]{3,60}$' -and
                    $summary.title -cin @('UNKNOWN','TORRENT_ALIAS','FILENAME') -and
                    $summary.top_source -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_year -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_group -cin @('UNKNOWN','MATCH','MISSING','CONFLICT') -and
                    $summary.top_resolution -cin @('UNKNOWN','MATCH','MISSING','CONFLICT')) {
                    Write-Output ('HOSTOPS_CANDIDATE_STATE=' + $summary.state)
                    Write-Output ('HOSTOPS_CANDIDATE_ROUTE=' + $summary.route)
                    Write-Output ('HOSTOPS_CANDIDATE_REASON=' + $summary.reason)
                    Write-Output ('HOSTOPS_CANDIDATE_TITLE=' + $summary.title)
                    foreach ($field in @('vi_rows','vi_ranked','vi_confident',
                          'en_rows','en_ranked','en_confident','en_total',
                          'top_score','gap')) {
                        if ($summary.$field -is [ValueType] -and
                            [int]$summary.$field -ge -1 -and
                            [int]$summary.$field -le 10000000) {
                            Write-Output ('HOSTOPS_CANDIDATE_' +
                                $field.ToUpperInvariant() + '=' + [int]$summary.$field)
                        }
                    }
                    foreach ($field in @('top_source','top_year','top_group','top_resolution')) {
                        Write-Output ('HOSTOPS_CANDIDATE_' +
                            $field.ToUpperInvariant() + '=' + $summary.$field)
                    }
                }
            }
        }
    }
    if ($receipt.operation -cin @('owner-g1-year-fix-install', 'owner-u5-p4-cursor-install', 'owner-p2-selector-178-install',
                                 'owner-p2-coverage-178-install')) {
        $summaryFile = Join-Path $outbox 'selector-install.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','result','installed_modules','owner')
                $moduleCount = if ($receipt.operation -ceq 'owner-u5-p4-cursor-install' -and $manifest.script_sha256 -ceq '39e6a9cb4386d3e60a0b2d4fca8cafb1d0bb78aff2b1ab8a7e21c3a6026fca74') { 3 } elseif ($receipt.operation -cin @('owner-g1-year-fix-install','owner-p2-coverage-178-install')) { 1 } else { 2 }
                $codes = @('PREFLIGHT_PASS_NO_STOP','ALREADY_INSTALLED',
                    'INSTALLED_OWNER_READY','ROLLED_BACK_OWNER_READY',
                    'SELECTOR_PENDING_OWNER_EVENT','SELECTOR_P2_ACTIVE_OR_UNCERTAIN',
                    'SELECTOR_INSTALLED_BASELINE_DRIFT',
                    'SELECTOR_PARTIAL_INSTALL_NEEDS_RECONCILIATION',
                    'SELECTOR_OWNER_TASK_NOT_RUNNABLE',
                    'SELECTOR_READY_TASK_WITHOUT_OWNER',
                    'SELECTOR_READY_OWNER_IDENTITY_DRIFT',
                    'SELECTOR_STAGED_IMPORT_FAILED','SELECTOR_SOURCE_HASH_DRIFT',
                    'SELECTOR_PRESTOP_PREFLIGHT','SELECTOR_PRESTOP_TASK','SELECTOR_PRESTOP_BASELINE',
                    'SELECTOR_PRESTOP_STAGE','SELECTOR_PRESTOP_IMPORT','SELECTOR_PRESTOP_BACKUP')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-INSTALL-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.result -cin $codes -and
                    [int]$summary.installed_modules -in @(0,$moduleCount) -and
                    $summary.owner -cin @('RUNNING_READY','NOT_PROVEN')) {
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_INSTALL=' + $summary.result)
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_MODULES=' + [int]$summary.installed_modules + '/' + $moduleCount)
                    Write-Output ('HOSTOPS_OWNER_SELECTOR_OWNER=' + $summary.owner)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-p2-selector-install-diagnostic') {
        $summaryFile = Join-Path $outbox 'selector-diag.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','flow','matcher','backup','task',
                    'health','p2_busy','failure')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-DIAG-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.flow -cin @('OLD','NEW','MISSING_OR_OTHER') -and
                    $summary.matcher -cin @('OLD','NEW','MISSING_OR_OTHER') -and
                    $summary.backup -cin @('NOT_OBSERVED','INCOMPLETE','ORIGINAL_TWO_MATCH') -and
                    $summary.task -cin @('Running','Ready','Disabled','OTHER') -and
                    $summary.health -cin @('NOT_PROVEN','STALE','READY_PID_SID_MATCH') -and
                    $summary.p2_busy -cin @('YES','NO','UNKNOWN') -and
                    $summary.failure -cin @('NOT_OBSERVED','ROLLBACK_UNCERTAIN',
                        'FAILED_BEFORE_STOP','ROLLED_BACK','FILE_REPLACE_ERROR',
                        'OWNER_FAILURE_UNCLASSIFIED','PRIVATE_LOG_MISSING')) {
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_FLOW=' + $summary.flow)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_MATCHER=' + $summary.matcher)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_BACKUP=' + $summary.backup)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_TASK=' + $summary.task)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_HEALTH=' + $summary.health)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_P2_BUSY=' + $summary.p2_busy)
                    Write-Output ('HOSTOPS_SELECTOR_DIAG_FAILURE=' + $summary.failure)
                }
            }
        }
    }
    if ($receipt.operation -ceq 'owner-selector-task-enable-recovery') {
        $summaryFile = Join-Path $outbox 'selector-recovery.json'
        if (Test-Path -LiteralPath $summaryFile -PathType Leaf) {
            $item = Get-Item -LiteralPath $summaryFile -Force
            if ($item.Length -gt 0 -and $item.Length -le 512 -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
                $expected = @('schema','nonce','task','owner','version')
                if ($summary.schema -ceq 'TTV-OWNER-SELECTOR-RECOVERY-V1' -and
                    $summary.nonce -ceq $nonce -and
                    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -ceq
                        (@($expected | Sort-Object) -join ',') -and
                    $summary.task -ceq 'ENABLED' -and
                    $summary.owner -ceq 'PRESERVED_RUNNING_VERIFIED' -and
                    $summary.version -ceq 'OLD_TWO') {
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_TASK=ENABLED'
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_OWNER=PRESERVED_RUNNING_VERIFIED'
                    Write-Output 'HOSTOPS_SELECTOR_RECOVERY_VERSION=OLD_TWO'
                }
            }
        }
    }
    return
}
# A Teacher wait is only an observation window. Keep the original request/nonce.
if ($manifest.operation -ceq 'agy-native-browser-readout-1124' -and
    $manifest.script_path -cin @('hostops/laptop-ops/operations/tr-ttv-04b-teacher-no-deadline.ps1','hostops/laptop-ops/operations/tr-ttv-06-student-v3.ps1')) {
    Write-Output ('HOSTOPS_TEACHER_SOURCE=' + $commit)
    Write-Output ('HOSTOPS_TEACHER_NONCE=' + $nonce)
    Write-Output 'HOSTOPS_TEACHER_STATE=PENDING_RECEIPT_NO_RETRY'
    return
}
throw 'HOSTOPS_OWNER_OPS_TIMEOUT_UNKNOWN_EFFECT_NO_RETRY'
