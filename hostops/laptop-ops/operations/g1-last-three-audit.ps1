# Owner-context scoped diagnostics. Reads existing event, receipt and checkpoint only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$id=[Security.Principal.WindowsIdentity]::GetCurrent()
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive -or $id.User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20')){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$python=@'
import json,pathlib,sys,re,sqlite3,datetime,contextlib,time
root=pathlib.Path(sys.argv[1]); base=root.parent
def read(p):
    if p.is_symlink() or not p.is_file() or p.stat().st_size>65536:return {}
    return json.loads(p.read_text(encoding="utf-8-sig"))
def safe(v):
    return v if isinstance(v,str) and re.fullmatch(r"[A-Z][A-Z0-9_]{2,110}",v) else None
def main():
    dirs=[base/"subtitle-trials/.native-v13"]
    archives=base/"CacheArchives"
    for p in archives.iterdir() if archives.is_dir() else []:
        if p.is_symlink() or not p.is_dir():continue
        if p.name.startswith("purge-all-"):dirs.append(p/"subtitle-trials/.native-v13")
        if p.name.startswith("manual-native-retry-"):dirs.append(p)
    runs={}
    for p in dirs:
        if not p.is_dir() or p.is_symlink():continue
        for run in p.iterdir():
            if not run.is_dir() or run.is_symlink() or not re.match(r"^[a-f0-9]{64}(?:$|\.)",run.name):continue
            try:
                wall=read(run/"provider.started.json").get("started")
                if type(wall) not in (int,float) or not 0<wall<=time.time():continue
                runs[(wall,run.name[:64])]=run
            except (OSError,ValueError):continue
    newest=sorted(runs.items(),reverse=True)[:3]
    out=[]
    for j,((wall,key),run) in enumerate(newest):
        term=read(run/"terminal.json");timing=read(run/"cli-timing.json")
        v={"attempt":j+1,"started_utc":datetime.datetime.fromtimestamp(wall,datetime.timezone.utc).isoformat(timespec="seconds"),"terminal":safe(term.get("status")),"reason":safe(term.get("reason")),"timing_ms":{k:n for k,n in timing.items() if k.endswith("_ms") and type(n) is int},"verified":(run/"verified.json").is_file(),"artifact":(run/"download.bin").is_file(),"tools":{},"click_confirmed":False,"access_challenge":False,"final":None}
        p=run/"agy-stdout.jsonl"
        if p.is_file() and not p.is_symlink() and p.stat().st_size<32*1024*1024:
            for line in p.read_text(encoding="utf-8",errors="replace").splitlines():
                try:e=json.loads(line)
                except ValueError:continue
                if not isinstance(e,dict):continue
                if e.get("event")=="result":
                    q=e.get("result",{});q=q if isinstance(q,dict) else {}
                    payload=q.get("structured_output") or q.get("response")
                    if isinstance(payload,str):
                        try:payload=json.loads(payload.strip().removeprefix(chr(96)*3+"json").removesuffix(chr(96)*3).strip())
                        except ValueError:payload={}
                    if isinstance(payload,dict):v["final"]=safe(payload.get("status"))
                    v["cli_result"]=safe(q.get("status"))
                step=e.get("step_update")
                if not isinstance(step,dict):continue
                info=step.get("tool_info") or {}; params=info.get("parameters") or {}
                tool=params.get("ToolName")
                if tool not in ("list_pages","select_page","navigate_page","evaluate_script","take_snapshot","click","fill","press_key","wait_for"):continue
                if "output" not in info and "error" not in info:continue
                c=v["tools"].setdefault(tool,{"ok":0,"error":0})
                c["error" if info.get("error") else "ok"]+=1
                if info.get("error"):
                    err=str(info["error"])
                    patterns={
                      "NAV_TIMEOUT":r"timed?\s*out|timeout|deadline",
                      "PAGE_ID_REQUIRED":r"pageId.*(?:required|missing|invalid)|(?:required|missing|invalid).*pageId",
                      "TARGET_CLOSED":r"target closed|session closed|page closed|no page|no target",
                      "NAV_ABORTED":r"ERR_ABORTED|navigation.*abort",
                      "DNS_ERROR":r"ERR_NAME_NOT_RESOLVED|DNS",
                      "CONNECTION_ERROR":r"ERR_CONNECTION|ERR_NETWORK|ERR_INTERNET",
                      "INVALID_URL":r"invalid URL|URL.*invalid",
                      "ACCESS_DENIED":r"access denied|403|captcha",
                      "PROTOCOL_ERROR":r"protocol error|CDP",
                      "MCP_ERROR":r"MCP|tool error"
                    }
                    net=re.findall(r"net::(ERR_[A-Z0-9_]{3,64})",err)
                    v.setdefault("error_classes",[]).append({"tool":tool,"classes":[k for k,p in patterns.items() if re.search(p,err,re.I)],"net":net[:3]})
                    # Return only fixed safe classifications and numeric timeouts, never raw URLs.
                    vals=re.findall(r"(?:timeout|timed out).*?(\d{3,7})\s*ms",err,re.I)
                    if vals:v["error_classes"][-1]["timeout_ms"]=int(vals[0])
                if tool=="navigate_page":
                    u=params.get("url") or params.get("URL")
                    rawargs=params.get("Arguments") or params.get("arguments")
                    if isinstance(rawargs,str):
                        try:rawargs=json.loads(rawargs)
                        except ValueError:rawargs={}
                    if isinstance(rawargs,dict):u=rawargs.get("url",u)
                    if isinstance(u,str):
                        from urllib.parse import urlsplit
                        url=urlsplit(u)
                        v["navigate_provider"]=url.hostname in ("www.opensubtitles.org","opensubtitles.org")
                        v["navigate_path_type"]="HOME" if url.path in ("","/") else "SEARCH" if "search" in url.path else "DETAIL_OR_OTHER"

                raw=info.get("output",""); raw=raw if isinstance(raw,str) else json.dumps(raw)
                if re.search(r'"clicked"\s*:\s*true',raw,re.I):v["click_confirmed"]=True
                if re.search(r"making sure you.re not a bot|anti.bot challenge|captcha|access denied",raw,re.I):v["access_challenge"]=True
        history=base/"NativeBrowserTest/CDP9555Profile/Default/History"
        try:
            with contextlib.closing(sqlite3.connect(history.resolve().as_uri()+"?mode=ro",uri=True,timeout=3)) as c:
                lo=int((wall+11644473600)*1e6); hi=int(((newest[j-1][0][0] if j else time.time())+11644473600)*1e6)
                rows=c.execute("select state,received_bytes from downloads where start_time>=? and start_time<?",(lo,hi)).fetchall()
                v["history_states"]={str(s):sum(1 for x in rows if x[0]==s) for s in sorted(set(x[0] for x in rows))}
                v["download_bytes"]=sum(max(0,x[1] or 0) for x in rows)
        except (OSError,sqlite3.Error):v["history_states"]="UNAVAILABLE"
        out.append(v)
    return {"status":"READ_ONLY","attempt_count":len(out),"attempts":out}
try:result=main()
except Exception as e:result={"status":"READ_INCOMPLETE","error_type":type(e).__name__}
print(json.dumps(result,ensure_ascii=True,separators=(",",":")))

'@
$f=Join-Path $PSScriptRoot 'g1-readonly.py'
try{
 [IO.File]::WriteAllText($f,$python,[Text.UTF8Encoding]::new($false))
 $rows=@(& py -3 -I -B $f $root 2>$null)
 if($LASTEXITCODE -ne 0 -or $rows.Count -ne 1){throw 'DIAGNOSTIC_PYTHON_FAILED'}
 $v=$rows[0]|ConvertFrom-Json
 if($v.status -cnotmatch '^[A-Z_]{3,64}$'){throw 'DIAGNOSTIC_STATUS_INVALID'}
 $doc=[ordered]@{schema='TTV-G1-READONLY-BENCHMARK-V1';nonce=$q.nonce;source_commit=$q.source_commit;summary=$v}
 $bytes=[Text.UTF8Encoding]::new($false).GetBytes(($doc|ConvertTo-Json -Depth 15 -Compress))
 if($bytes.Length -gt 32768){throw 'DIAGNOSTIC_SUMMARY_TOO_LARGE'}
 $dest=Join-Path $spool ('Receipts\g1-benchmark-'+$q.nonce+'.json')
 $stream=[IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
 try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
}finally{Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue}
