Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,sqlite3,time,collections
base=pathlib.Path(sys.argv[1]); owner=base/"OwnerBridge"; root=base/"subtitle-trials/.native-v13"; profile=base/"NativeBrowserTest/CDP9555Profile"
sys.path[:0]=[str(owner/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger","p4-auto-sub")]
def emit(k,v): print("SDH_WW_"+k+"="+re.sub(r"[^A-Za-z0-9_]","_",str(v)))
def main():
    from agy_v13_native_producer import _download_destination,_download_refs,_terminal_no_source,_completed_download_failure_idle,_explicit_reset_browser_idle
    from owner_session_bridge import reset_external_idle
    key=(root/"browser.pending").read_text().strip()
    assert re.fullmatch(r"[a-f0-9]{64}",key)
    run=root/key; t=json.loads((run/"terminal.json").read_bytes()); wall=json.loads((run/"provider.started.json").read_bytes())["started"]
    if t.get("reason")!="AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED": emit("CHANGED",True); return
    stream=(run/"agy-stdout.jsonl").read_text(encoding="utf-8"); counts=collections.Counter(); statuses=collections.Counter(); finals=0
    for line in stream.splitlines():
        try: row=json.loads(line)
        except ValueError: continue
        if not isinstance(row,dict): continue
        step=row.get("step_update")
        if isinstance(step,dict) and step.get("tool_name")=="call_mcp_tool":
            info=step.get("tool_info") or {}; params=info.get("parameters") or {}; tool=params.get("ToolName")
            if isinstance(tool,str) and re.fullmatch("[a-z_]{1,40}",tool) and ("output" in info or "error" in info):
                counts[tool]+=1
                if info.get("error"):
                    counts["error"]+=1
                    err=str(info.get("error")).lower()
                    for word in ("timeout","timed out","navigation","net::err","aborted","detached","closed","captcha","access denied","blocked","not found","connection","failed","target"):
                        if word in err: emit("ERROR_"+re.sub("[^A-Z0-9]","_",word.upper()),True)
                    emit("ERROR_TOOL",tool.upper())
        result=row.get("result")
        if not isinstance(result,dict) and row.get("type")=="result": result=row
        if isinstance(result,dict):
            finals+=1
            response=result.get("response")
            try: val=json.loads(response) if isinstance(response,str) else {}
            except ValueError: val={}
            status=val.get("status") if isinstance(val,dict) else None
            statuses[status if isinstance(status,str) and re.fullmatch("[A-Z_]{1,60}",status) else "OTHER"]+=1
            body=str(response).lower()
            for word in ("timeout","timed out","navigation","net::err","aborted","detached","closed","captcha","access denied","blocked","no plausible","not found","connection","failed","cloudflare","error","download"):
                if word in body: emit("FINAL_HINT_"+re.sub("[^A-Z0-9]","_",word.upper()),True)
    for k,v in counts.items(): emit("TOOL_"+k.upper(),v)
    for k,v in statuses.items(): emit("FINAL_"+k,v)
    emit("FINAL_RECORDS",finals);emit("NO_SOURCE_TRACE",_terminal_no_source(stream));emit("ACCESS_BLOCKED_TRACE",_terminal_no_source(stream,expected="ACCESS_BLOCKED"))
    timing=json.loads((run/"cli-timing.json").read_bytes());emit("CLI_MS",timing.get("cli_ms",-1))
    dest=_download_destination(profile)
    emit("DEST_FILES_FRESH",sum(p.is_file() and not p.is_symlink() and p.stat().st_mtime>=wall-1 for p in dest.iterdir()))
    emit("DEST_SUB_FRESH",sum(p.is_file() and not p.is_symlink() and p.suffix.lower() in (".zip",".srt") and p.stat().st_mtime>=wall-1 for p in dest.iterdir()))
    emit("DEST_PARTIAL",sum(p.suffix.lower() in (".crdownload",".part",".tmp",".download") for p in dest.iterdir()))
    history=profile/"Default/History"; cutoff=int((wall+11644473600)*1000000)
    emit("HISTORY_PRESENT",history.is_file());emit("HISTORY_SIZE",history.stat().st_size if history.is_file() else 0)
    try:
        with sqlite3.connect(history.resolve().as_uri()+"?mode=ro",uri=True,timeout=3) as con:
            names={v[0] for v in con.execute("select name from sqlite_master where type='table'")}
            emit("HISTORY_DOWNLOADS_TABLE","downloads" in names);emit("HISTORY_URL_CHAINS_TABLE","downloads_url_chains" in names)
    except sqlite3.Error as ex:
        msg=str(ex).lower()
        emit("HISTORY_OPEN_ERROR",getattr(ex,"sqlite_errorname","OTHER"))
        for word in ("locked","busy","unable to open","disk i/o","no such table","malformed","readonly","access"):
            if word in msg: emit("HISTORY_ERROR_"+re.sub("[^A-Z0-9]","_",word.upper()),True)
    emit("EXTERNAL_IDLE",reset_external_idle())
    emit("KNOWN_NO_ARTIFACT_IDLE",_completed_download_failure_idle(profile,run))
    emit("EXPLICIT_IDLE",_explicit_reset_browser_idle(profile,run))
    with sqlite3.connect(history.resolve().as_uri()+"?mode=ro",uri=True,timeout=3) as con:
        rows=con.execute("select id,state,received_bytes,total_bytes,target_path,current_path from downloads where start_time>=?",(cutoff,)).fetchall()
        emit("DOWNLOAD_ROWS",len(rows))
        for i,(did,state,received,total,target,current) in enumerate(rows[-8:]):
            f=pathlib.Path(target)
            refs=_download_refs(v[0] for v in con.execute("select url from downloads_url_chains where id=? order by chain_index",(did,)))
            prefix="ROW_"+str(i)+"_";emit(prefix+"STATE",state);emit(prefix+"BYTES",received);emit(prefix+"TOTAL",total);emit(prefix+"SITE",bool(refs));emit(prefix+"IN_DEST",f.parent.resolve()==dest.resolve());emit(prefix+"EXISTS",f.is_file());emit(prefix+"SUPPORTED_SUFFIX",f.suffix.lower() in (".zip",".srt"));emit(prefix+"FRESH",f.is_file() and f.stat().st_mtime>=wall-1)

try: main()
except Exception as e:
    emit("DIAG_ERROR",type(e).__name__)
    if isinstance(e,sqlite3.Error): emit("SQLITE_ERROR_NAME",getattr(e,"sqlite_errorname","OTHER"))
    if isinstance(e,ModuleNotFoundError): emit("MISSING_MODULE",e.name or "UNKNOWN")
'@
$lines=@(& py -3 -I -B -c $code $base 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'WW_OWNER_READ_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
