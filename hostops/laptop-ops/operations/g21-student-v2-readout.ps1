Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-9556-offline-audit-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,datetime,urllib.request
root,spool,run=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
def write(p,v):p.write_text(json.dumps(v,ensure_ascii=True,sort_keys=True),encoding="utf-8")
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def finish(status,**data):
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",READ_ONLY:1,AGY_CALLS:0"]
    for i,(k,v) in enumerate(data.items(),1):
        s=str(v).upper()
        if not re.fullmatch("[A-Z0-9_+-]{1,90}",s):s="UNOBSERVED"
        lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{s}")
    write(run/"audit-result.json",{"status":status,**data})
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    print("G21_V3_AUDIT_"+status)
def kind(s):
    if isinstance(s,dict):return "OBJECT"
    if not isinstance(s,str):return type(s).__name__.upper()
    t=s.strip()
    if re.search(r"access denied|403 forbidden|captcha|verify.*human",t,re.I):return "ACCESS_RESTRICTION"
    if re.match(r"^script ran on page and returned",t,re.I):return "SCRIPT_RETURN_WRAPPER"
    if re.match(r"^##\s*(?:pages|latest page snapshot)",t,re.I):return "BROWSER_TEXT"
    if t.startswith(chr(96)*3):return "FENCED_TEXT"
    try:
        v=json.loads(t)
        return "JSON_"+type(v).__name__.upper()
    except ValueError:return "PLAIN_TEXT"
def error_kind(s):
    t=str(s)
    for regex,name in [(r"timed?\s*out|timeout","TIMEOUT"),(r"access denied|403|captcha","ACCESS_RESTRICTION"),(r"invalid.*(argument|parameter)|validation|required","ARGUMENT_VALIDATION"),(r"no page|page.*not found|target closed","PAGE_NOT_FOUND"),(r"not selected|select.page","PAGE_SELECTION"),(r"javascript|referenceerror|syntaxerror|typeerror","SCRIPT_ERROR"),(r"connection|disconnect|socket","CONNECTION")]:
        if re.search(regex,t,re.I):return name
    return "OTHER"
def main():
    # Bind uniquely to the terminal observation time and exact previous summary.
    start=datetime.datetime(2026,11,29,10,52,0,tzinfo=datetime.timezone.utc).timestamp()
    end=datetime.datetime(2026,11,29,10,53,30,tzinfo=datetime.timezone.utc).timestamp()
    hits=[]
    for p in root.glob("g21-v3-9556-metadata-*/V3_NATIVE_RESULT.json"):
        if not start<=p.stat().st_mtime<=end:continue
        x=read(p)
        if x.get("status")=="OBSERVED" and x.get("elapsed_ms")==70910 and x.get("reason")=="G2_COLD_STRUCTURED_METADATA_UNOBSERVED" and x.get("mcp_outcomes")==5 and x.get("agy_calls")==1:hits.append(p)
    if len(hits)!=1:return finish("PROBE_IDENTITY_UNVERIFIED",matches=len(hits))
    parent=root.parent/"subtitle-trials"/"movie-discovery"/".native-v13"
    candidates=[]
    for p in parent.glob("g2-*/terminal.json"):
        if not start<=p.stat().st_mtime<=end:continue
        d=read(p)
        if d.get("reason")!="G2_COLD_STRUCTURED_METADATA_UNOBSERVED" or d.get("browser_restored") is not False:continue
        traces=list(p.parent.glob("*/agy-stdout.jsonl"))
        if len(traces)!=1 or traces[0].stat().st_size>16*1024*1024:continue
        t=traces[0]
        prompt=t.parent/"capture-prompt.txt"
        if not prompt.is_file() or "Heart of the Beast (2026)" not in prompt.read_text(encoding="utf-8"):continue
        events=[json.loads(line) for line in t.read_text(encoding="utf-8").splitlines() if line.strip()]
        count=sum(1 for e in events if isinstance(e,dict) and isinstance(e.get("step_update"),dict) and e["step_update"].get("tool_name")=="call_mcp_tool" and isinstance(e["step_update"].get("tool_info"),dict) and ("output" in e["step_update"]["tool_info"] or e["step_update"]["tool_info"].get("error")))
        if count==5:candidates.append((p,d,t,events))
    if len(candidates)!=1:return finish("JOURNAL_IDENTITY_UNVERIFIED",matches=len(candidates))
    p,d,t,events=candidates[0]
    safe_tools={"list_pages","select_page","navigate_page","take_snapshot","evaluate_script","click","fill","press_key","wait_for"}
    seq=[];current="UNKNOWN";errors=[];final="UNOBSERVED"
    for e in events:
        if not isinstance(e,dict):continue
        st=e.get("step_update")
        if isinstance(st,dict) and st.get("tool_name")=="call_mcp_tool":
            info=st.get("tool_info")
            if not isinstance(info,dict):continue
            params=info.get("parameters")
            if isinstance(params,dict) and params.get("ToolName"):current=params["ToolName"] if params["ToolName"] in safe_tools else "OTHER_TOOL"
            if "output" in info or info.get("error"):
                o=info.get("output");err=info.get("error") or st.get("error")
                seq.append((current,kind(o),"ERROR" if err else "OK"))
                if err:errors.append(error_kind(str(err)+" "+str(o)))
                current="UNKNOWN"
        if e.get("event")=="result" and isinstance(e.get("result"),dict):
            v=e["result"].get("response")
            if isinstance(v,str):
                v=v.strip()
                final=v if v in ("UNKNOWN","SNAPSHOT_RECEIVED") else kind(v)
    pending=parent/"browser.pending"
    marker="ABSENT"
    if pending.is_file() and not pending.is_symlink():
        marker="SAME_JOB" if pending.read_text(encoding="utf-8")==p.parent.name else "OTHER_JOB"
    elif pending.exists() or pending.is_symlink():marker="UNVERIFIED"
    # Local browser metadata only; no new tab, no webpage or AGY invocation.
    browser="UNOBSERVED";pages=-1;blank=-1
    try:
        op=urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with op.open("http://127.0.0.1:9556/json/list",timeout=3) as f:tabs=json.load(f)
        pp=[x for x in tabs if isinstance(x,dict) and x.get("type")=="page"]
        pages=len(pp);blank=sum(x.get("url") in ("about:blank","chrome://newtab/","chrome://new-tab-page/") for x in pp);browser="REACHABLE"
    except Exception:browser="UNREACHABLE"
    result={"identity_bound":1,"mcp_count":len(seq),"mcp_errors":len(errors),"final_format":final,"marker":marker,"browser":browser,"page_count":pages,"blank_pages":blank,"browser_restored":int(bool(d.get("browser_restored"))),"cleanup_reason":d.get("cleanup_reason") or "NONE","snapshot_exists":int((t.parent/"captured-snapshot.json").is_file())}
    for i,(tool,fmt,state) in enumerate(seq,1):result["mcp"+str(i)]=tool+"-"+fmt+"-"+state
    for i,v in enumerate(errors,1):result["error"+str(i)]=v
    finish("BOUND",**result)
try:main()
except Exception as e:finish("LOCAL_ERROR",error_kind=type(e).__name__)

'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
