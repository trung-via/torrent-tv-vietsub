Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$taskName = 'TorrentTV-Vietsub-OwnerAgent'
$base = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$owner = Join-Path $base 'OwnerBridge'
$cache = Join-Path $base 'subtitle-trials'
$p2 = Join-Path $base 'P2\auto-lean120-state'
$inbox = Join-Path $owner 'inbox'
$healthFile = Join-Path $owner 'agent-health.json'
$archives = Join-Path $base 'CacheArchives'
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
function Hold([string]$code) { throw ('OWNER_CACHE_PURGE_HOLD_' + $code) }
function AssertDir([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { Hold 'ROOT_MISSING' }
    if ((Get-Item -LiteralPath $path -Force).Attributes -band
        [IO.FileAttributes]::ReparsePoint) { Hold 'ROOT_REPARSE' }
}
function OwnerTask {
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    $taskSid = [string]$task.Principal.UserId
    if ($taskSid -cnotmatch '^S-\d+(?:-\d+){2,}$') {
        $taskSid = ([Security.Principal.NTAccount]::new($taskSid).Translate(
            [Security.Principal.SecurityIdentifier])).Value
    }
    if ($taskSid -cne $sid -or [string]$task.Principal.LogonType -ine 'Interactive' -or
        @($task.Actions).Count -ne 1 -or
        [string]$task.Actions[0].Arguments -notmatch '(?i)start-owner-session-agent\.ps1') {
        Hold 'OWNER_TASK_IDENTITY_DRIFT'
    }
    return $task
}
function OwnerWorkers {
    @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('py.exe','python.exe','pythonw.exe') -and
        [string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'
    })
}
function AssertIdle {
    # Preserve any in-flight markers in the archive rather than replay old events.
    # Do not stop or clear a still-running dedicated provider invocation.
    $active = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $line = [string]$_.CommandLine
        $line -and (
          ($line -match '(?i)TTV_AGY_PROMPT|TTV_AGY_CLI|TTV_SESSION_SETTINGS') -or
          ($line -match '(?i)--output-format\s+stream-json' -and
           $line -match '(?i)TorrentTVVietsub|\.native-v13|auto-lean120-state')
        )
    })
    if ($active.Count -ne 0) { Hold 'DEDICATED_PROVIDER_STILL_ACTIVE' }
}
function StopVerifiedWorkers {
    for ($i=0; $i -lt 5; $i++) {
        if (@(OwnerWorkers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    $workers = @(OwnerWorkers)
    if ($workers.Count -gt 4) { Hold 'UNEXPECTED_WORKERS' }
    $app = Join-Path $owner 'app\poc\p2-sub-discovery'
    $allowed = @((Join-Path $app 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $app 'owner_session_bridge.py'))
    foreach ($worker in $workers) {
        AssertIdle
        if ([string](OwnerTask).State -cne 'Disabled') { Hold 'OWNER_TASK_REENABLED' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $pathHits = @($allowed | Where-Object {
            [string]$live.CommandLine -and
            $live.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        if ($pathHits.Count -ne 1 -or $live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate) { Hold 'WORKER_IDENTITY_CHANGED' }
        try {
            $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid -ErrorAction Stop
        } catch {
            if ($null -eq (Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$live.ProcessId))) { continue }
            throw
        }
        if ($who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            if ($null -eq (Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$live.ProcessId))) { continue }
            Hold 'WORKER_IDENTITY_UNVERIFIED'
        }
        try { Stop-Process -Id ([int]$live.ProcessId) -Force -ErrorAction Stop }
        catch {
            if ($null -ne (Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$live.ProcessId))) { throw }
        }
    }
    for($i=0;$i -lt 10;$i++){
        if(@(OwnerWorkers).Count -eq 0){return}
        Start-Sleep -Seconds 1
    }
    Hold 'WORKERS_STILL_RUNNING'
}
function StartOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i=0; $i -lt 45; $i++) {
        Start-Sleep -Seconds 1
        if ([string](OwnerTask).State -cne 'Running') { continue }
        try {
            $h = Get-Content -LiteralPath $healthFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($h.state -cne 'READY' -or [long]$h.pid -le 0 -or
                [long]$h.pid -eq $oldPid -or [long]$h.observed_utc_epoch -lt $since - 2) {
                continue
            }
            $worker = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [long]$h.pid)
            if ($null -eq $worker -or [string]$worker.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
            if ($who.ReturnValue -eq 0 -and $who.Sid -ceq $sid) { return }
        } catch { continue }
    }
    Hold 'FRESH_OWNER_NOT_VERIFIED'
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if ($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive -or
    [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0 -or
    $sid -in @('S-1-5-18','S-1-5-19','S-1-5-20')) { Hold 'INTERACTIVE_OWNER_REQUIRED' }
foreach ($dir in @($base,$owner,$cache,$p2,$inbox)) { AssertDir $dir }
$state = [string](OwnerTask).State
if ($state -cnotin @('Running','Ready')) { Hold 'OWNER_TASK_NOT_RUNNABLE' }
AssertIdle
if (Test-Path -LiteralPath $archives) { AssertDir $archives }
else { [IO.Directory]::CreateDirectory($archives) | Out-Null }
$oldPid = 0L
if (Test-Path -LiteralPath $healthFile -PathType Leaf) {
    try { $oldPid = [long](Get-Content -LiteralPath $healthFile -Raw -Encoding UTF8 | ConvertFrom-Json).pid }
    catch { Hold 'PREVIOUS_HEALTH_INVALID' }
}

$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$py=@'
import json,pathlib,sys,re,hashlib,time,sqlite3,uuid,contextlib
owner=pathlib.Path(sys.argv[1]); cache=owner.parent/"subtitle-trials"; parent=cache/".native-v13"; pending=parent/"browser.pending"; inbox=owner/"inbox"
profile=owner.parent/"NativeBrowserTest/CDP9555Profile"
mode=sys.argv[2]
def read(p):
    if p.is_symlink() or not p.is_file() or p.stat().st_size>65536:raise ValueError("PRIVATE_RECORD_INVALID")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    if not parent.is_dir() or parent.is_symlink() or pending.is_symlink():return "NO_SAFE_NATIVE_LOCK"
    events=[]
    for p in inbox.glob("event-*"):
        if p.suffix not in (".json",".blocked",".review",".done"):continue
        e=read(p); a=e.get("authorized_selection") or {}; h=a.get("torrent_hash");s=a.get("server_id");i=a.get("file_index")
        if not isinstance(s,str) or not isinstance(h,str) or type(i) is not int:continue
        k=hashlib.sha256("\0".join((s,h.lower(),str(i))).encode()).hexdigest()
        if not re.fullmatch("[a-f0-9]{32}",e.get("event_id","")) or e.get("source_fingerprint")!=k:continue
        events.append((getattr(p.stat(),"st_birthtime",p.stat().st_ctime),p,k))
    if not events:return "NO_EVENT"
    t,p,key=max(events,key=lambda x:x[0])
    if not 0<=time.time()-t<1800:return "STALE_EVENT"
    if p.suffix!=".blocked" or any(x[1].suffix==".json" for x in events):return "PENDING_EVENT"
    if pending.exists() and (not pending.is_file() or pending.stat().st_size>256 or pending.read_text("utf-8").strip()!=key):return "OTHER_LOCK"
    run=parent/key
    if run.is_symlink() or not run.is_dir():return "NO_EXACT_JOB"
    terminal=read(run/"terminal.json");timing=read(run/"cli-timing.json");wall=read(run/"provider.started.json").get("started")
    if terminal.get("status")!="RESULT_UNKNOWN_REVIEW_REQUIRED" or terminal.get("reason")!="AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED":return "OTHER_TERMINAL"
    if any((run/n).exists() or (run/n).is_symlink() for n in ("download.bin","verified.json","evidence.json")):return "ARTIFACT_REVIEW_REQUIRED"
    if type(timing.get("cli_ms")) is not int or timing["cli_ms"]<0 or type(wall) not in (int,float) or not 0<wall<time.time():return "CLI_NOT_PROVEN_COMPLETE"
    history=profile/"Default/History"
    if history.is_symlink() or not history.is_file():return "HISTORY_UNAVAILABLE"
    sys.path[:0]=[str(owner/"app/poc"/x) for x in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
    from agy_v13_native_producer import _download_destination,_download_refs
    dest=_download_destination(profile)
    def obs():
        with contextlib.closing(sqlite3.connect(history.resolve().as_uri()+"?mode=ro",uri=True,timeout=3)) as c:
            rows=c.execute("select id,state,start_time,received_bytes,total_bytes,target_path,current_path from downloads where start_time>=?",(int((wall+11644473600)*1000000),)).fetchall()
            if any(x[1] not in (1,2,3) for x in rows):return None
            # Existing successful provider artifact is a review case, not a retry.
            if any(x[1]==1 and _download_refs(v[0] for v in c.execute("select url from downloads_url_chains where id=? order by chain_index",(x[0],))) for x in rows):return "COMPLETED_PROVIDER_DOWNLOAD"
        files=[]
        for f in dest.iterdir():
            if f.is_symlink():continue
            st=f.stat()
            if f.suffix.lower() in (".crdownload",".part",".download",".tmp") and st.st_mtime>=wall-1:return None
            if f.suffix.lower() in (".zip",".srt") and st.st_mtime>=wall-1:return "POSSIBLE_LATE_ARTIFACT"
            if f.is_file():files.append((f.name,st.st_size,st.st_mtime_ns))
        return (rows,sorted(files))
    one=obs()
    if isinstance(one,str):return one
    if one is None:return "DOWNLOAD_ACTIVE_OR_UNKNOWN"
    time.sleep(2)
    if obs()!=one:return "DOWNLOAD_STATE_CHANGED"
    if mode=="plan":return "SAFE_TO_ARCHIVE"
    if read(run/"terminal.json")!=terminal:return "ATTEMPT_CHANGED"
    archive=owner.parent/"CacheArchives"/("manual-native-retry-"+uuid.uuid4().hex)
    archive.mkdir()
    # Move the exact failure and its lock, retaining both original receipts.
    run.rename(archive/key)
    try:
        if pending.exists():pending.rename(archive/"browser.pending")
    except Exception:
        (archive/key).rename(run);raise
    if run.exists() or pending.exists():return "ARCHIVE_UNVERIFIED"
    return "RESET_ARCHIVED"
try:print(main())
except Exception as e:
    print("HISTORY_READ_FAILED" if isinstance(e,sqlite3.Error) else "PRIVATE_CHECK_FAILED")
'@
$f=Join-Path $PSScriptRoot 'native-retry.py'
$disabled=$false
$status='NOT_RUN'
try{
 [IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
 $plan=@(& py -3 -I -B $f $owner plan 2>$null)
 if($LASTEXITCODE -ne 0 -or $plan.Count -ne 1 -or $plan[0] -cnotmatch '^[A-Z_]{3,80}$'){throw 'RETRY_PLAN_INVALID'}
 $status=[string]$plan[0]
 if($status -ceq 'SAFE_TO_ARCHIVE'){
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
    $disabled=$true
    Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue
    StopVerifiedWorkers
    AssertIdle
    $result=@(& py -3 -I -B $f $owner apply 2>$null)
    if($LASTEXITCODE -ne 0 -or $result.Count -ne 1 -or $result[0] -cnotmatch '^[A-Z_]{3,80}$'){throw 'RETRY_APPLY_INVALID'}
    $status=[string]$result[0]
    StartOwner $oldPid
    $disabled=$false
 }
}catch{
 $status='OWNER_RETRY_OPERATION_FAILED'
 if($disabled -and @(OwnerWorkers).Count -eq 0){try{StartOwner $oldPid;$disabled=$false}catch{}}
}finally{
 Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
 $doc=[ordered]@{schema='TTV-NATIVE-RETRY-V1';nonce=$q.nonce;source_commit=$q.source_commit;status=$status}
 [IO.File]::WriteAllText((Join-Path $spool ('Receipts\native-retry-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
}
