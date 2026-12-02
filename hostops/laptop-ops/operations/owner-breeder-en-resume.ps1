# Resume only the original Breeder SOURCE_REJECTED event via existing native recovery; no browser/TV call.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$owner = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$installed = Join-Path $owner 'app\poc\p2-sub-discovery'
$entryRoot = Join-Path $owner 'app\poc\p2-sub-discovery'
$stateRoot = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\P2\auto-lean120-state'
$taskName = 'TorrentTV-Vietsub-OwnerAgent'
$spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$request = Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
    [string]$request.nonce -cnotmatch '^[0-9a-f]{32}$') {
    throw 'OWNER_SELECTOR_REQUEST_INVALID'
}
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$stopped = $false
$code = 'HOLD_UNVERIFIED'
$oldPid = 0L

function Fail([string]$reason) { throw ('SELECTOR_' + $reason) }
function Hash([string]$file) {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes([IO.File]::ReadAllText($file).Replace("`r`n","`n"))
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}
function ExactFile([string]$file) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
        ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Fail 'UNTRUSTED_SOURCE'
    }
}
function Task {
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    $taskSid = [string]$task.Principal.UserId
    if ($taskSid -notmatch '^S-\d+(?:-\d+){2,}$') {
        $taskSid = ([Security.Principal.NTAccount]::new($taskSid).Translate(
            [Security.Principal.SecurityIdentifier])).Value
    }
    if ($taskSid -cne $sid -or [string]$task.Principal.LogonType -ine 'Interactive' -or
        @($task.Actions).Count -ne 1 -or
        [string]$task.Actions[0].Arguments -notmatch '(?i)start-owner-session-agent\.ps1') {
        Fail 'TASK_IDENTITY_DRIFT'
    }
    return $task
}
function Workers {
    @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('python.exe','pythonw.exe','py.exe') -and
        [string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'
    })
}
function NoWork {
    $inbox = Join-Path $owner 'inbox'
    if (-not (Test-Path -LiteralPath $inbox -PathType Container)) { Fail 'INBOX_MISSING' }
    if (@(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json').Count -gt 0) {
        Fail 'PENDING_OWNER_EVENT'
    }
    NoP2InFlight
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        foreach ($pattern in @('batch-*.inflight','active.lock')) {
            if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter $pattern).Count -gt 0) {
                Fail 'P2_ACTIVE_OR_UNCERTAIN'
            }
        }
    }
}
function WaitOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 1
        if ([string](Task).State -cne 'Running') { continue }
        $healthPath = Join-Path $owner 'agent-health.json'
        if (-not (Test-Path -LiteralPath $healthPath -PathType Leaf)) { continue }
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw | ConvertFrom-Json
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            if ($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or
                $health.state -cne 'READY' -or [long]$health.pid -le 0 -or
                [long]$health.pid -eq $oldPid -or
                [long]$health.observed_utc_epoch -lt ($since - 2) -or
                $now - [long]$health.observed_utc_epoch -gt 30 -or
                [long]$health.observed_utc_epoch -gt $now) { continue }
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$health.pid)
            if ($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $identity = Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            if ($identity.ReturnValue -eq 0 -and $identity.Sid -ceq $sid) { return $true }
        } catch { continue }
    }
    return $false
}
function Quiesce {
    NoWork
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    # Windows may stop the scheduled-task wrapper yet leave its child Python
    # Owner process alive. The old six-file installer already handled this.
    # Stop only an exact, identity-verified Owner process, never arbitrary py.
    $left = @(Workers)
    if ($left.Count -gt 3) { Fail 'RESIDUAL_WORKER_COUNT_UNVERIFIED' }
    $allowed = @((Join-Path $entryRoot 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $entryRoot 'owner_session_bridge.py'))
    foreach ($worker in $left) {
        $matching = @($allowed | Where-Object {
            [string]$worker.CommandLine -and
            $worker.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
        if ($matching.Count -ne 1 -or $null -eq $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_IDENTITY_UNVERIFIED'
        }
    }
    foreach ($worker in $left) {
        NoP2InFlight
        if ([string](Task).State -ne 'Disabled') { Fail 'TASK_REENABLED_DURING_STOP' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
        if ($live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_CHANGED'
        }
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    Fail 'OWNER_WORKER_STILL_RUNNING'
}

$py=@'
import os, sys, pathlib, hashlib, json, re, datetime, shutil
root=pathlib.Path(sys.argv[1])
spool=pathlib.Path(sys.argv[2])
mode=sys.argv[3]
nonce=sys.argv[4]
def read(p,limit=32768):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:
        raise ValueError("PRIVATE_RECORD_INVALID")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def require(ok,code):
    if not ok:raise ValueError(code)
def blob(p):
    b=p.read_bytes().replace(b"\r\n",b"\n")
    return hashlib.sha1(("blob "+str(len(b))+"\0").encode()+b).hexdigest()
def main():
    app=root/"app"/"poc"
    sys.path[:0]=[str(app/"p2-sub-discovery"),str(app/"p2-aisub"),str(app/"p2-source"),str(app/"p3-vietsub-trigger")]
    import agy_v13_browser_evidence as v
    from agy_v13_native_producer import _retained_proof,recover_comparison_rejected
    from owner_session_bridge import _parse_event
    from matcher import Media
    require(blob(pathlib.Path(v.__file__))=="dd47e36b1497b53454a2bcf17b0652dd8bf302d6","INSTALLED_G1_DRIFT")
    rid=f"{7348333373:032x}"
    lib=read(spool/"Receipts"/("g2-"+rid+".library.json"))
    require(lib.get("request_id")==rid and lib.get("status")=="LIBRARY_READY","LIBRARY_BINDING")
    h,idx=lib["torrent_hash"],lib["file_id"]
    profile=read(root/"p3-p4-policy.json")["profile_id"]
    fp=hashlib.sha256("\0".join((profile,h,str(idx))).encode()).hexdigest()
    begin=datetime.datetime(2026,12,2,14,39,37,tzinfo=datetime.timezone.utc).timestamp()
    inbox=root/"inbox"
    hits=[]
    for p in inbox.glob("event-*"):
        if p.suffix not in (".done",".json",".blocked",".review"):continue
        d=read(p)
        if d.get("source_fingerprint")!=fp:continue
        created=getattr(p.stat(),"st_birthtime",p.stat().st_ctime)
        if begin-2<=created<=begin+280:hits.append((p,d))
        elif created>begin and p.suffix in (".done",".json",".blocked",".review"):raise ValueError("NEWER_EVENT_EXISTS")
    require(len(hits)==1,"EVENT_NOT_UNIQUE")
    p,d=hits[0]
    eid=d.get("event_id")
    require(isinstance(eid,str) and re.fullmatch("[a-f0-9]{32}",eid) and p.name=="event-"+eid+".blocked","EVENT_NOT_BLOCKED")
    require(d.get("authorized_selection")=={"server_id":profile,"torrent_hash":h,"file_index":idx} and isinstance(d.get("tv_session_id"),str),"EVENT_SCOPE_CHANGED")
    claim=inbox/("claim-"+eid)
    queued=inbox/("event-"+eid+".json")
    require(not claim.is_symlink() and claim.is_file() and claim.read_bytes()==b"CLAIMED_DO_NOT_AUTO_REPLAY\n" and not queued.exists(),"CLAIM_CHANGED")
    log=root/"diagnostics"/"owner-full.log"
    with log.open("rb") as f:
        f.seek(max(0,log.stat().st_size-16777216)); lines=f.read(16777216).splitlines()
    starts=[i for i,l in enumerate(lines) if b"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'" in l and eid.encode() in l]
    ends=[i for i,l in enumerate(lines) if b"OWNER_FULL_TRACE 'P2_EVENT_BLOCKED'" in l and eid.encode() in l]
    require(len(starts)==len(ends)==1 and starts[0]<=ends[0],"ORIGINAL_ATTEMPT_UNBOUND")
    segment=lines[starts[0]:ends[0]+1]
    require(not any(b"AUTO_EN_TO_P2=STARTED" in l or (b"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'" in l and eid.encode() not in l) for l in segment),"P2_EFFECT_UNCERTAIN")
    # Same bounded cache search that located the original native receipt.
    jobs=[]
    for n,(dirname,dirs,files) in enumerate(os.walk(root.parent)):
        if n>=2000:break
        base=pathlib.Path(dirname)
        dirs[:]=[name for name in dirs if name.lower() not in ("app","diagnostics","inbox","__pycache__",".git","nativebrowsertest","laptophostops","node_modules","chrome","user data") and not (base/name).is_symlink()]
        if ".native-v13" in dirs:
            j=base/".native-v13"/fp
            if j.is_dir() and not j.is_symlink():jobs.append(j)
            dirs.remove(".native-v13")
        if len(base.relative_to(root.parent).parts)>=5:dirs[:]=[]
    require(len(jobs)==1,"NATIVE_JOB_NOT_UNIQUE")
    job=jobs[0]
    terminal=read(job/"terminal.json",4096)
    require(terminal.get("status")=="SOURCE_REJECTED" and terminal.get("reason")=="AGY_EN_MEDIA_RELEASE_MISMATCH","NATIVE_RESULT_CHANGED")
    require(not (job.parent/"browser.pending").exists() and (job/"provider.started.json").is_file(),"NATIVE_EFFECT_UNCERTAIN")
    media=Media(**read(job/"evidence.json",16777216)["media"])
    require(media.key==(profile,h,idx) and media.filename==d["selected_video_filename"],"NATIVE_MEDIA_CHANGED")
    proof,asset=_retained_proof(job,media)
    require(asset.cues>0,"EN_INVALID")
    if mode=="check":return "RETAINED_EN_VERIFIED"
    require(mode=="apply","MODE_INVALID")
    # Owner is stopped by existing maintenance transaction. Preserve old event
    # and claim in the existing backup directory before releasing exact claim.
    backup=root/"backups"/("breeder-en-resume-"+nonce)
    backup.mkdir(parents=True,exist_ok=False)
    copied=backup/queued.name
    shutil.copyfile(p,copied)
    parsed=_parse_event(copied)
    require(parsed.event_id==eid and parsed.source_fingerprint==fp,"EVENT_PARSE_FAILED")
    archived=backup/claim.name
    shutil.copyfile(claim,archived)
    recovered=recover_comparison_rejected(job,media)
    require(recovered.sha256==asset.sha256 and recovered.cues==asset.cues,"EN_RECEIPT_CHANGED")
    # Rename the claim to a separate preserved original; do not delete receipts.
    saved=backup/("original-"+claim.name)
    os.replace(claim,saved)
    try:
        os.rename(p,queued)
    except BaseException:
        if p.exists() and not queued.exists() and not claim.exists():os.rename(saved,claim)
        raise
    return "ORIGINAL_EVENT_REQUEUED"
try:
    print(main())
except Exception as exc:
    code=str(exc)
    print("HOLD_"+code if re.fullmatch(r"[A-Z0-9_]{1,85}",code) else "HOLD_PRIVATE_ERROR")
    sys.exit(2)
'@
$pyFile=Join-Path ([IO.Path]::GetTempPath()) ('ttv-breeder-resume-'+[Guid]::NewGuid().ToString('N')+'.py')
function InvokeRecovery([string]$mode) {
    $result=@(& py -3 -I -B $pyFile $owner $spool $mode $request.nonce 2>$null)
    $exitCode=$LASTEXITCODE
    if($result.Count -ne 1 -or [string]$result[0] -cnotmatch '^(RETAINED_EN_VERIFIED|ORIGINAL_EVENT_REQUEUED|HOLD_[A-Z0-9_]{1,85})$'){throw 'RESUME_PRIVATE_ERROR'}
    if($exitCode -ne 0){throw [string]$result[0]}
    return [string]$result[0]
}
$requeued=$false
$ownerReady=$false
try {
    if ($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
    [IO.File]::WriteAllText($pyFile,$py,[Text.UTF8Encoding]::new($false))
    $oldPid=[long](Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw | ConvertFrom-Json).pid
    if((InvokeRecovery 'check') -cne 'RETAINED_EN_VERIFIED'){throw 'RESUME_PREFLIGHT_UNVERIFIED'}
    NoWork
    Quiesce
    NoWork
    if((InvokeRecovery 'apply') -cne 'ORIGINAL_EVENT_REQUEUED'){throw 'RESUME_APPLY_UNVERIFIED'}
    $requeued=$true
    $code='ORIGINAL_EVENT_REQUEUED'
} catch {
    $reason=[string]$_.Exception.Message
    $code=if($reason -cmatch '^[A-Z0-9_]{1,90}$'){$reason}else{'HOLD_PRIVATE_ERROR'}
} finally {
    if($stopped -and @(Workers).Count -eq 0){
        try{$ownerReady=WaitOwner $oldPid}catch{$ownerReady=$false}
    }
    Remove-Item -LiteralPath $pyFile -Force -ErrorAction SilentlyContinue
}
$result=[ordered]@{schema='TTV-BREEDER-EN-RESUME-V1';nonce=$request.nonce;status=$code;requeued=$requeued;owner_ready=$ownerReady}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\breeder-en-resume-'+$request.nonce+'.json')),($result|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('BREEDER_EN_RESUME='+$code)
