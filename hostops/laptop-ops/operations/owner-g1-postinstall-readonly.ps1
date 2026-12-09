# Read-only postinstall observation; no film, provider navigation or process start.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$py=@'
import pathlib,sys,json,re,time,hashlib
from urllib.request import build_opener,ProxyHandler
from urllib.parse import urlsplit
root=pathlib.Path(sys.argv[1])
out=dict(health="UNVERIFIED",modules=0,tab="UNVERIFIED",pending="UNVERIFIED",archive="UNVERIFIED",log_scope="UNVERIFIED",claimed=-1,finished=-1,blocked=-1,preprovider=-1,access_blocked=-1,unknown_access=-1,p4_200=-1,p4_204=-1,new_events=-1)
# Distinguish absent browser from a running profile with no listener.
out.update(profile_processes=-1,listeners=-1,listener_profile=-1,profile_dir=-1,chrome_exe=-1,pwsh_present=-1,crash_events=-1,exit_marker="UNVERIFIED",browser_state="UNVERIFIED")
try:
    import os,subprocess,shutil
    profile=root.parent/"NativeBrowserTest/CDP9555Profile"
    out["profile_dir"]=int(profile.is_dir() and not profile.is_symlink())
    out["chrome_exe"]=int((pathlib.Path(os.environ["ProgramFiles"])/"Google/Chrome/Application/chrome.exe").is_file())
    out["pwsh_present"]=int(shutil.which("pwsh") is not None)
    cmd="$ErrorActionPreference='Stop'; $profile=$env:TTV_NATIVE_PROFILE; $p=@(Get-CimInstance Win32_Process -Filter \"Name='chrome.exe'\" | Where-Object {$_.CommandLine -and $_.CommandLine.IndexOf($profile,[StringComparison]::OrdinalIgnoreCase) -ge 0}); $l=@(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object {$_.LocalPort -eq 9555}); $match=@($l | Where-Object {$_.OwningProcess -in @($p.ProcessId)}); @{profile_processes=$p.Count;listeners=$l.Count;listener_profile=$match.Count}|ConvertTo-Json -Compress"
    # Strictly read process names/command lines locally, emit only counts.
    # Empty process list is handled without accessing a missing property.
    cmd=cmd.replace("@($p.ProcessId)","@($p | ForEach-Object {$_.ProcessId})")
    proc=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command",cmd],env=dict(os.environ,TTV_NATIVE_PROFILE=str(profile)),capture_output=True,timeout=15,check=True)
    out.update(json.loads(proc.stdout))
    if out["listeners"]==0 and out["profile_processes"]==0:out["browser_state"]="ABSENT"
    elif out["listeners"]==0:out["browser_state"]="PROFILE_RUNNING_NO_LISTENER"
    elif out["listeners"]!=out["listener_profile"]:out["browser_state"]="LISTENER_MISMATCH"
    else:out["browser_state"]="PROFILE_LISTENING"
    try:
        prefs=json.loads((profile/"Default/Preferences").read_text(encoding="utf-8-sig"))
        status=prefs.get("profile",{}).get("exit_type")
        if status in ("Normal","Crashed","SessionEnded"):out["exit_marker"]=status.upper()
    except Exception:pass
    try:
        # Application crash records are not necessarily attributable to 9555.
        cmd="$ErrorActionPreference='Stop'; $e=@(Get-WinEvent -FilterHashtable @{LogName='Application';Id=1000,1001;StartTime=[datetime]'2026-12-03T15:24:38Z'} -ErrorAction SilentlyContinue | Where-Object {$_.Message -match '(?i)chrome\\.exe'}); $e.Count"
        proc=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command",cmd],capture_output=True,timeout=15,check=True)
        out["crash_events"]=int(proc.stdout.strip())
    except Exception:pass
except Exception:pass
def blob(p):
    raw=p.read_text(encoding="utf-8-sig").encode("utf-8")
    return hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()
# G1-MULTI R1 exact deployed source 24f2a48c059f1c6840d253ece5939de31449b1e1
for name,expected in [["p2-aisub/cached_en_direct_handoff.py","15379fceb6697a242aa1bc071fb729120664a38d"],["p2-aisub/verified_vietsub_ready.py","b64e44df9b8260251cf155a19ca24756d7bb0e06"],["p2-sub-discovery/agy_v13_browser_evidence.py","d811c5f0542bd98aa4d9ea1cf7fb8c91ae259f28"],["p2-sub-discovery/agy_v13_native_producer.py","617ecd51927bfed6594606e036c547b8cef92049"],["p2-sub-discovery/automatic_vietsub_flow.py","601d68ad0a664dcf647c02744473f7ab487fce2a"],["p2-sub-discovery/dual_subtitle_catalog.py","f740302f8f1e33e5f710c2c4555d4b4d18ecffae"],["p2-sub-discovery/owner_r2_progressive_registry.py","62995bb731212375a82700515e31e4f2ac42d299"],["p2-sub-discovery/owner_vietsub_pipeline.py","79479a44da2168d21ce67bdcb5248a50aae0076a"],["p2-sub-discovery/p3_p4_ready_registry.py","18b67c24c4aafae6570d8fd970d017d825a554ac"]]:
    try:out["modules"]+=int(blob(root/"app/poc"/name)==expected)
    except Exception:pass
base=root.parent/"subtitle-trials/.native-v13"
for field,name in (("pending","browser.pending"),("archive","browser.pending.unknown-effect-20261203")):
    try:
        p=base/name
        out[field]="INVALID" if p.is_symlink() else "PRESENT" if p.is_file() else "ABSENT" if not p.exists() else "INVALID"
    except Exception:pass
# Classify only the retained claim and the existing production recovery rule.
# No acquisition, file move, provider invocation or browser startup.
if out["pending"]=="PRESENT":
    out["pending"]="PRESENT_UNVERIFIED"
    try:
        p=base/"browser.pending"
        key=p.read_text(encoding="utf-8")
        if not re.fullmatch(r"[a-f0-9]{64}",key):raise ValueError()
        job=base/key
        if job.is_symlink() or not job.is_dir():raise ValueError()
        tp=job/"terminal.json"
        if tp.is_symlink() or not tp.is_file() or not 0<tp.stat().st_size<=4096:raise ValueError()
        t=json.loads(tp.read_text(encoding="utf-8"))
        if t.get("status")=="RESULT_UNKNOWN_REVIEW_REQUIRED":
            reason=t.get("reason")
            if reason=="AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED":
                sys.path[:0]=[str(root/"app/poc"/x) for x in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
                from agy_v13_native_producer import _completed_download_failure_idle
                eligible=_completed_download_failure_idle(root.parent/"NativeBrowserTest/CDP9555Profile",job)
                out["pending"]="PRESENT_DOWNLOAD_UNVERIFIED_RECOVERABLE" if eligible else "PRESENT_DOWNLOAD_UNVERIFIED_HOLD"
            elif reason=="AGY_EN_NATIVE_ACCESS_BLOCKED":
                out["pending"]="PRESENT_ACCESS_BLOCKED_UNKNOWN_HOLD"
            else:
                out["pending"]="PRESENT_OTHER_UNKNOWN_HOLD"
        elif t.get("status")=="ACCESS_BLOCKED":
            out["pending"]="PRESENT_ACCESS_BLOCKED_TERMINAL_HOLD"
    except Exception:pass
try:
    op=build_opener(ProxyHandler({}))
    with op.open("http://127.0.0.1:9555/json/list",timeout=3) as f:tabs=[x for x in json.loads(f.read(65536)) if x.get("type")=="page"]
    if len(tabs)!=1:out["tab"]="AMBIGUOUS"
    else:
        v=tabs[0];u=urlsplit(v.get("url",""))
        if re.search(r"captcha|access denied|just a moment|making sure you.re not a bot|/\.within\.website/",str(v.get("title",""))+" "+str(v.get("url","")),re.I):out["tab"]="CHALLENGE"
        elif u.scheme=="https" and u.hostname in ("opensubtitles.org","www.opensubtitles.org"):out["tab"]="PROVIDER_TAB"
        else:out["tab"]="OTHER_TAB"
except Exception:out["tab"]="CDP_UNAVAILABLE"
try:
    h=json.loads((root/"agent-health.json").read_text(encoding="utf-8-sig"))
    if h.get("schema")=="TTV-OWNER-AGENT-HEALTH-V1" and h.get("state")=="READY" and 0<=time.time()-h["observed_utc_epoch"]<=30 and int(h["pid"])>0:
        import subprocess
        proc=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command","$p=Get-CimInstance Win32_Process -Filter ('ProcessId="+str(int(h["pid"]))+"'); if($p -and $p.CommandLine -match 'owner_p3_p4_entrypoint\\.py'){ 'READY' }"],capture_output=True,timeout=10,check=True)
        if proc.stdout.strip()==b"READY":out["health"]="READY_PID"
        log=root/"diagnostics/owner-full.log"
        with log.open("rb") as f:
            size=f.seek(0,2);off=max(0,size-8388608);f.seek(off);raw=f.read(8388608)
        if off:raw=raw.partition(b"\n")[2]
        lines=raw.decode("utf-8","replace").splitlines()
        starts=[i for i,l in enumerate(lines) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
        if starts:
            out["log_scope"]="CURRENT_PID"
            text="\n".join(lines[starts[-1]+1:])
            for field,needle in (("claimed","OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'"),("finished","OWNER_FULL_TRACE 'P2_EVENT_FINISHED'"),("blocked","OWNER_FULL_TRACE 'P2_EVENT_BLOCKED'"),("preprovider","OWNER_FULL_TRACE 'P2_PREPROVIDER_TRANSIENT'"),("access_blocked","OWNER_BRIDGE_BLOCK_REASON=AGY_EN_NATIVE_ACCESS_BLOCKED\n"),("unknown_access","OWNER_BRIDGE_BLOCK_REASON=AGY_EN_NATIVE_ACCESS_BLOCKED_RESULT_UNKNOWN"),("p4_200","P4_REVISION_HTTP_200"),("p4_204","P4_REVISION_HTTP_204")):out[field]=text.count(needle)
    else:out["health"]="STALE_OR_NOT_READY"
except Exception:pass
try:
    out["new_events"]=sum(1 for p in (root/"inbox").glob("event-*") if p.suffix in (".json",".done",".blocked",".review") and p.stat().st_mtime>=1796825764)
except Exception:pass
print(json.dumps(out,separators=(",",":")))
'@
$lines=@(& py -3 -I -B -c $py $root 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'G1_POSTINSTALL_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-G1-POSTINSTALL-READ-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\g1-postinstall-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'G1_POSTINSTALL_READ_COMPLETE'
