# One-time Human-authorized historical G1 claim archive and ordinary browser startup; existing Owner route.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$py=@'
import pathlib,sys,json,re,time,ast
root=pathlib.Path(sys.argv[1])
out={"scope":"UNAVAILABLE","event":"NONE","p3":0,"claim":0,"provider":0,"download":0,"verified":0,"cache":0,"terminal":"NONE","reason":"NONE","block":"NONE","p4_200":0,"p4_204":0,"error_type":"NONE","browser_hint":"NONE","stdout_bytes":0,"stderr_bytes":0,"tool_calls":0,"tool_errors":0,"download_actions":0,"browser_downloads":-1,"challenge_first":0,"challenge_last":0,"challenge_count":0,"strong_challenge":0,"ordinary_after":0,"result_status":"NONE","first_challenge_tool":"NONE","last_challenge_tool":"NONE","error_before_challenge":0,"error_after_challenge":0}
def read(p,limit=65536):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:raise ValueError()
    return json.loads(p.read_text(encoding="utf-8-sig"))

# Observe the existing browser locally only, without navigating or executing JS.
out.update(pending_state="UNREAD",tab_state="UNREAD",agy_processes=-1,job_processes=-1,partial_downloads=-1,chrome_profile_processes=-1,active_downloads=-1,archive_state="NOT_ATTEMPTED",provider_state="NOT_ATTEMPTED")
def inspect_browser():
    from urllib.request import build_opener,ProxyHandler
    from urllib.parse import urlsplit
    try:
        op=build_opener(ProxyHandler({}))
        with op.open("http://127.0.0.1:9555/json/list",timeout=3) as f:
            tabs=[v for v in json.loads(f.read(65536)) if v.get("type")=="page"]
        if len(tabs)!=1:out["tab_state"]="AMBIGUOUS"
        else:
            tab=tabs[0];u=urlsplit(tab.get("url",""))
            if re.search(r"captcha|access denied|just a moment|making sure you.re not a bot|/\.within\.website/",str(tab.get("title",""))+" "+str(tab.get("url","")),re.I):out["tab_state"]="CHALLENGE"
            elif u.scheme=="https" and u.hostname in ("opensubtitles.org","www.opensubtitles.org"):out["tab_state"]="PROVIDER_TAB"
            else:out["tab_state"]="OTHER_TAB"
    except Exception:out["tab_state"]="CDP_UNAVAILABLE"
    try:
        # Use the installed production destination resolver, including its default.
        sys.path[:0]=[str(root/"app/poc"/x) for x in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
        from agy_v13_native_producer import _download_destination
        profile=root.parent/"NativeBrowserTest/CDP9555Profile"
        dest=_download_destination(profile)
        out["partial_downloads"]=sum(1 for f in dest.iterdir() if f.suffix.lower() in (".crdownload",".part",".tmp",".download"))
    except Exception:pass

def run():
    inspect_browser()
    h=read(root/"agent-health.json")
    if h.get("state")!="READY" or not 0<=time.time()-h["observed_utc_epoch"]<=30:
        out["scope"]="HEALTH_STALE";return
    log=root/"diagnostics/owner-full.log"
    with log.open("rb") as f:
        size=f.seek(0,2); off=max(0,size-8388608);f.seek(off);raw=f.read(8388608)
    if off:raw=raw.partition(b"\n")[2]
    lines=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(lines) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:out["scope"]="PID_LOG_UNBOUND";return
    lines=lines[starts[-1]+1:]
    out["p3"]=sum("OWNER_FULL_TRACE 'P3_SELECTION_ACCEPTED'" in l and "'status': 'DISPATCH'" in l for l in lines)
    # Only events matching the requested film and launched time. No raw title or identifiers leave Owner.
    launch=1796305705
    events=[]
    for f in (root/"inbox").glob("event-*"):
        if f.suffix not in (".json",".done",".blocked",".review") or f.stat().st_mtime<launch-10:continue
        try:
            e=read(f)
            name=re.sub(r"[^a-z0-9]+"," ",str(e.get("selected_video_filename","")).lower())
            if not re.search(r"\bodyssey\b",name):continue
            if not re.fullmatch(r"[0-9a-f]{32}",str(e.get("event_id",""))):continue
            events.append((f.stat().st_mtime,f,e))
        except (OSError,ValueError):pass
    out["scope"]="FILM_EVENT_NOT_FOUND"
    if not events:return
    _,f,e=max(events,key=lambda v:v[0])
    fp=e["source_fingerprint"];eid=e["event_id"]
    sys.path[:0]=[str(root/"app/poc"/x) for x in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
    from owner_session_bridge import _authorized_selection
    from matcher import Media
    from agy_v13_native_producer import _job
    from dual_subtitle_catalog import DualSubtitleCatalog
    coords=_authorized_selection(e["authorized_selection"],fp,e["tv_session_id"])
    media=Media(coords["server_id"],coords["torrent_hash"],coords["file_index"],e["selected_video_filename"])
    cache=root.parent/"subtitle-trials";job=_job(cache,media)
    out["scope"]="EXACT_FILM_EVENT"
    try:
        pending=job.parent/"browser.pending"
        if pending.is_symlink():out["pending_state"]="INVALID"
        elif not pending.exists():out["pending_state"]="ABSENT"
        elif not pending.is_file() or pending.stat().st_size>128:out["pending_state"]="INVALID"
        else:out["pending_state"]="MATCH_ORIGINAL" if pending.read_text("utf-8")==job.name else "OTHER_JOB"
    except Exception:out["pending_state"]="READ_ERROR"
    try:
        import subprocess
        # Local process inventory only. Never export command lines.
        cmd="$ErrorActionPreference='Stop'; @(Get-CimInstance Win32_Process | Where-Object {$_.Name -match 'agy|antigravity|pwsh|powershell|node|chrome'}) | Select-Object Name,CommandLine | ConvertTo-Json -Compress"
        proc=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command",cmd],capture_output=True,timeout=12,check=True)
        records=json.loads(proc.stdout or b"[]")
        if isinstance(records,dict):records=[records]
        out["agy_processes"]=sum(1 for v in records if re.search(r"agy|antigravity",str(v.get("Name","")),re.I))
        out["job_processes"]=sum(1 for v in records if job.name.lower() in str(v.get("CommandLine","")).lower())
        out["chrome_profile_processes"]=sum(1 for v in records if str(v.get("Name","")).lower()=="chrome.exe" and "cdp9555profile" in str(v.get("CommandLine","")).lower())
    except Exception:pass
    out["event"]={".json":"PENDING",".done":"DONE",".blocked":"BLOCKED",".review":"REVIEW"}[f.suffix]
    out["claim"]=int(any("P2_EVENT_CLAIMED" in l and eid in l for l in lines))
    out["provider"]=int((job/"provider.started.json").is_file())
    out["download"]=int((job/"download.bin").is_file())
    out["verified"]=int((job/"verified.json").is_file())
    # Validate cache with production reader, not a guessed filename.
    try:
        receipt=DualSubtitleCatalog(cache,native=True).read(media,fp,"ai_en")
        out["cache"]=int(receipt is not None)
    except Exception:out["cache"]=-1
    allowed=set()
    for n in ("agy_v13_native_producer.py","agy_v13_browser_evidence.py","agy_opensubtitles_acquisition.py","owner_session_bridge.py","owner_r2_verified_processor.py","auto_vietsub_flow.py"):
        p=root/"app/poc/p2-sub-discovery"/n
        if not p.is_file():continue
        for node in ast.walk(ast.parse(p.read_text(encoding="utf-8-sig"))):
            if isinstance(node,ast.Constant) and isinstance(node.value,str) and re.fullmatch(r"[A-Z][A-Z0-9_]{3,100}",node.value):
                allowed.add(node.value)
            if isinstance(node,ast.Call) and isinstance(node.func,ast.Name) and node.func.id=="_hold" and node.args and isinstance(node.args[0],ast.Constant) and isinstance(node.args[0].value,str) and re.fullmatch(r"[A-Z0-9_]{2,80}",node.args[0].value):
                allowed.add("AGY_EN_NATIVE_"+node.args[0].value)
    if (job/"terminal.json").is_file():
        t=read(job/"terminal.json")
        status=t.get("status")
        out["terminal"]=status if status in ("SOURCE_REJECTED","RESULT_UNKNOWN_REVIEW_REQUIRED","PRE_PROVIDER_BLOCKED","NO_SOURCE") else "OTHER"
        reason=t.get("reason")
        out["reason"]=reason if reason in allowed else "OTHER" if reason else "NONE"
        typ=t.get("error_type")
        out["error_type"]=typ.upper() if typ in ("AgyEnglishUnavailable","TimeoutExpired","OSError","PermissionError","ValueError","UnicodeDecodeError","FileNotFoundError","RuntimeError","HTTPError","URLError") else "OTHER"
    stdout=job/"agy-stdout.jsonl"
    stderr=job/"agy-stderr.txt"
    out["stdout_bytes"]=stdout.stat().st_size if stdout.is_file() else 0
    out["stderr_bytes"]=stderr.stat().st_size if stderr.is_file() else 0
    out["tool_calls"]=0;out["tool_errors"]=0;out["download_actions"]=0
    out["browser_hint"]="NONE"
    out["challenge_first"]=0;out["challenge_last"]=0;out["challenge_count"]=0;out["strong_challenge"]=0;out["ordinary_after"]=0;out["result_status"]="NONE";out["first_challenge_tool"]="NONE";out["last_challenge_tool"]="NONE";out["error_before_challenge"]=0;out["error_after_challenge"]=0
    if stdout.is_file() and 0<stdout.stat().st_size<=16*1024*1024:
        for ordinal,line in enumerate(stdout.read_text(encoding="utf-8",errors="replace").splitlines(),1):
            try:ev=json.loads(line)
            except ValueError:continue
            if not isinstance(ev,dict):continue
            if ev.get("event")=="result":
                result=ev.get("result")
                try:
                    if isinstance(result,str):result=json.loads(result)
                    status=result.get("status") if isinstance(result,dict) else None
                    if status in ("ACCESS_BLOCKED","AUTH_REQUIRED","DOWNLOAD_FAILED","DOWNLOAD_INITIATED","NO_PLAUSIBLE_CANDIDATE","TOOL_UNAVAILABLE","UNKNOWN"):out["result_status"]=status
                except (ValueError,TypeError):pass
            st=ev.get("step_update")
            if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
            info=st.get("tool_info")
            if not isinstance(info,dict):continue
            params=info.get("parameters")
            if isinstance(params,dict) and params.get("ToolName"):
                out["tool_calls"]+=1
                if params["ToolName"] in ("click","click_element","handle_dialog"):out["download_actions"]+=1
            if info.get("error") or st.get("error"):out["tool_errors"]+=1
            raw=str(info.get("error",""))+" "+str(info.get("output",""))
            # Only fixed classifications, no DOM, URLs, prompts or subtitle contents exported.
            output=str(info.get("output",""))
            tool=params.get("ToolName","") if isinstance(params,dict) else ""
            tool=tool.upper() if tool in ("list_pages","select_page","navigate_page","evaluate_script","take_snapshot","click","fill","press_key","wait_for") else "OTHER"
            if info.get("error") or st.get("error"):
                out["error_after_challenge" if out["challenge_first"] else "error_before_challenge"]+=1
            if re.search(r"making sure you.re not a bot|/\.within\.website/|anti.bot challenge|captcha",output,re.I):
                out["browser_hint"]="ACCESS_CHALLENGE"
                out["challenge_count"]+=1
                if not out["challenge_first"]:out["challenge_first"]=ordinal;out["first_challenge_tool"]=tool
                out["challenge_last"]=ordinal;out["last_challenge_tool"]=tool
                if re.search(r"making sure you.re not a bot|/\.within\.website/|anti.bot challenge",output,re.I):out["strong_challenge"]+=1
            elif out["challenge_first"] and ("output" in info) and re.search(r"sub_languageid|sublanguageid-eng|bt-dwl-bt|search_submit|search_text|total_english",output,re.I) and not (info.get("error") or st.get("error")):
                out["ordinary_after"]+=1
            elif out["browser_hint"]=="NONE" and re.search(r"permission denied|auto.denied|not allowed",raw,re.I):out["browser_hint"]="TOOL_DENIAL"
    # Read only the local Chrome download database for completed OpenSubtitles
    # downloads after the exact provider started marker. Do not open artifacts.
    out["browser_downloads"]=-1
    try:
        import sqlite3
        from urllib.parse import urlsplit
        stamp=read(job/"provider.started.json")["started"]
        history=root.parent/"NativeBrowserTest/CDP9555Profile/Default/History"
        with sqlite3.connect(history.resolve().as_uri()+"?mode=ro",uri=True,timeout=3) as con:
            rows=con.execute("select id,state,received_bytes from downloads where start_time>=? order by start_time desc limit 50",(int((stamp+11644473600)*1000000),)).fetchall()
            out["active_downloads"]=con.execute("select count(*) from downloads where state not in (1,2,3) or state is null").fetchone()[0]
            count=0
            for rid,state,size in rows:
                if state!=1 or size<=0:continue
                urls=con.execute("select url from downloads_url_chains where id=?",(rid,)).fetchall()
                if any(urlsplit(row[0]).hostname in {"opensubtitles.org","www.opensubtitles.org","dl.opensubtitles.org"} for row in urls):count+=1
            out["browser_downloads"]=count
    except Exception:pass
    for l in lines:
        if "P2_EVENT_BLOCKED" in l and eid in l:
            # Trace only known literal error codes, not provider output.
            tokens=re.findall(r"\b[A-Z][A-Z0-9_]{3,100}\b",l)
            codes=[x for x in tokens if x in allowed and x not in ("P2_EVENT_BLOCKED","OWNER_FULL_TRACE")]
            out["block"]=codes[-1] if codes else "OTHER"
    # contextual HTTP counts only, not a cue render proof
    start=next((i for i,l in enumerate(lines) if "P2_EVENT_CLAIMED" in l and eid in l),len(lines))
    out["p4_200"]=sum("P4_REVISION_HTTP_200" in l for l in lines[start:])
    out["p4_204"]=sum("P4_REVISION_HTTP_204" in l for l in lines[start:])
    # Human-authorized single historical claim archive. No terminal/event/cache rewrite.
    out["archive_state"]="HOLD_RECHECK"
    if not (out["scope"]=="EXACT_FILM_EVENT" and out["event"]=="BLOCKED"
        and out["terminal"]=="RESULT_UNKNOWN_REVIEW_REQUIRED"
        and out["reason"]=="AGY_EN_NATIVE_ACCESS_BLOCKED"
        and out["stdout_bytes"]==33545 and out["tool_errors"]==2
        and out["challenge_first"]==32 and out["strong_challenge"]==1
        and out["ordinary_after"]==0 and out["download_actions"]==0
        and out["provider"]==1 and out["download"]==out["verified"]==out["cache"]==0
        and out["browser_downloads"]==out["active_downloads"]==out["partial_downloads"]==0
        and out["agy_processes"]==out["job_processes"]==out["chrome_profile_processes"]==0
        and out["tab_state"]=="CDP_UNAVAILABLE" and out["pending_state"]=="MATCH_ORIGINAL"):
        return
    import os,hashlib,sqlite3,subprocess,shutil
    from agy_v13_native_producer import _download_destination,_ensure_browser_listener
    pending=job.parent/"browser.pending"
    archive=job.parent/"browser.pending.unknown-effect-20261203"
    if os.name!="nt" or pending.is_symlink() or job.parent.is_symlink() or archive.exists() or archive.is_symlink():
        out["archive_state"]="HOLD_ARCHIVE_PATH";return
    retained=[job/"terminal.json",job/"provider.started.json",stdout,stderr,f]
    def hashes():
        return [hashlib.sha256(x.read_bytes()).digest() for x in retained]
    before=hashes()
    profile=root.parent/"NativeBrowserTest/CDP9555Profile"
    dest=_download_destination(profile)
    if any(x.suffix.lower() in (".crdownload",".part",".tmp",".download") for x in dest.iterdir()):
        out["archive_state"]="HOLD_PARTIAL_DOWNLOAD";return
    history=profile/"Default/History"
    with sqlite3.connect(history.resolve().as_uri()+"?mode=ro",uri=True,timeout=3) as con:
        if con.execute("select count(*) from downloads where state not in (1,2,3) or state is null").fetchone()[0]:
            out["archive_state"]="HOLD_ACTIVE_DOWNLOAD";return
    # Repeat only the immediate process/listener observation before the atomic move.
    cmd="$ErrorActionPreference='Stop'; $p=@(Get-CimInstance Win32_Process | Where-Object {$_.Name -match 'agy|antigravity' -or ($_.CommandLine -and ($_.CommandLine -match 'cdp9555profile|remote-debugging-port=9555')) -and $_.Name -match 'chrome|node|agy|antigravity'}); $l=@(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object {$_.LocalPort -eq 9555}); Write-Output ($p.Count+$l.Count)"
    count=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command",cmd],capture_output=True,timeout=12,check=True)
    if int(count.stdout.strip())!=0 or hashes()!=before or pending.read_text("utf-8")!=job.name:
        out["archive_state"]="HOLD_STATE_CHANGED";return
    # Windows os.rename does not replace an existing destination.
    os.rename(pending,archive)
    if archive.read_text("utf-8")!=job.name or hashes()!=before:
        out["archive_state"]="ARCHIVED_READBACK_UNVERIFIED";return
    out["archive_state"]="ARCHIVED_UNKNOWN_EFFECT"
    out["provider_state"]="NOT_ATTEMPTED"
    # Use existing enrolled Chrome startup only, ordinary public homepage.
    # No AGY, film lookup, download, challenge interaction, reload or alternate route.
    if pending.exists():
        out["provider_state"]="NEW_JOB_ACTIVE";return
    try:
        _ensure_browser_listener(shutil.which("pwsh"),profile)
        time.sleep(3)
        inspect_browser()
        out["provider_state"]=out["tab_state"]
    except Exception:
        out["provider_state"]="NORMAL_START_UNVERIFIED"

try:run()
except Exception:
    if out["scope"]=="UNAVAILABLE":out["scope"]="READ_ERROR"
    elif out["scope"]=="EXACT_FILM_EVENT":out["scope"]="PARTIAL_READ"
print(json.dumps(out,separators=(",",":")))
'@
$lines=@(& py -3 -I -B -c $py $owner 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'G3_FILM_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-G3-FILM-READ-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\g3-film-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'G3_FILM_READ_COMPLETE'
