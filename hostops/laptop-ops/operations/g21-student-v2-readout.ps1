Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-live-selection-readout-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re
root,spool,run=map(pathlib.Path,sys.argv[1:4])
source="a90108a232ddaf281311a3815496d76694e322fe"
def read(p,limit=16777216):
    if not p.is_file() or p.is_symlink() or p.stat().st_size>limit:return ""
    return p.read_text(encoding="utf-8-sig",errors="replace")
def obj(p):
    try:
        v=json.loads(read(p))
        return v if isinstance(v,dict) else {}
    except ValueError:return {}
prior=[]
for p in (spool/"History").glob("receipt-*.json"):
    v=obj(p);n=v.get("nonce","")
    if v.get("source_commit")!=source or v.get("result")!="SUCCESS" or not re.fullmatch("[a-f0-9]{32}",str(n)):continue
    q=obj(spool/"History"/("request-"+n+".json"))
    if q.get("nonce")==n and q.get("source_commit")==source:prior.append(n)
if len(prior)!=1:print("G21_READOUT_RECEIPT_COUNT_"+str(len(prior)));sys.exit(0)
d=root/("g21-student-v2-live-selection-"+prior[0])
report=obj(d/"BRAIN_HANDOFF.json");result=obj(d/"BRAIN_RESULT.json")
if report.get("source_commit")!=source or result.get("metrics")!=report or report.get("schema")!="G21_STUDENT_V2_LIVE_SELECTION":print("G21_LIVE_BIND_DRIFT");sys.exit(0)
if report.get("status")!="UNKNOWN" or report.get("process_state")!="EXITED" or report.get("mcp_outcomes")!=5 or round(report.get("elapsed_seconds",0)*1000)!=67505:print("G21_LIVE_METRIC_DRIFT");sys.exit(0)
raw=read(d/"agy-stdout.jsonl").splitlines()
ts=[json.loads(x) for x in read(d/"event-arrivals.jsonl").splitlines()]
if not raw or len(raw)!=len(ts) or any(t.get("ordinal")!=i for i,t in enumerate(ts,1)):print("G21_LIVE_TRACE_DRIFT");sys.exit(0)
def page_fields(v):
    found=[]
    if isinstance(v,dict):
        for k,x in v.items():
            if k.casefold().replace("_","")=="pageid":
                found.append("NUMBER" if type(x) in (int,float) else "STRING" if isinstance(x,str) else "NULL" if x is None else "OTHER")
            else:found.extend(page_fields(x))
    elif isinstance(v,list):
        for x in v:found.extend(page_fields(x))
    elif isinstance(v,str) and v.lstrip().startswith(("{","[")):
        try:found.extend(page_fields(json.loads(v)))
        except ValueError:pass
    return found
allowed={"list_pages","select_page","take_snapshot","click","evaluate_script","navigate_page","fill","press_key","wait_for"}
def flags(v):
    return [k for k,p in (("RIGHTS_UNVERIFIED",r"RIGHTS_UNVERIFIED|(?:rights|authorization|permission|licen[cs]e).{0,80}(?:unclear|unverified|unknown|not (?:found|available|clear|established|verified)|no evidence)|(?:cannot|could not|unable to).{0,80}(?:verify|establish|confirm).{0,80}(?:rights|authorization|permission|licen[cs]e)"),("ACCESS_BLOCKED",r"access.blocked|access denied|forbidden|captcha|cloudflare challenge"),("NO_MATCH",r"no.match|no results|no matching"),("TITLE_YEAR",r"heart of the beast\s*(?:\(\s*2026\s*\)|[-–—,:]\s*2026\b|2026\b)"),("EXTTO_DOMAIN",r"\bext\.to\b"),("TOOL_ERROR",r"invalid argument|invalid parameter|validation error|timeout|timed out")) if re.search(p,v,re.I)]
pending=None; observed=[]; lines=[]; errors=0
for l,t in zip(raw,ts):
    try:e=json.loads(l)
    except ValueError:continue
    if not isinstance(e,dict):continue
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info") or {}
    if not isinstance(info,dict):continue
    p=info.get("parameters") or {};name=p.get("ToolName") if isinstance(p,dict) else None
    bad=bool(info.get("error") or st.get("error"))
    if bad or "output" in info:
        prev=pending or {};name=name or prev.get("name")
        if name not in allowed:name="other"
        types=page_fields(p) or prev.get("page_types",[])
        out=json.dumps(info.get("output",""),ensure_ascii=True)
        fl=flags(out)
        if bad:errors+=1
        observed.append((name,t["elapsed_ms"],bad,types,fl,prev.get("call_ms")))
        pending=None
    else:pending={"name":name,"page_types":page_fields(p),"call_ms":t["elapsed_ms"]}
if len(observed)!=5 or errors!=report.get("mcp_errors"):print("G21_LIVE_OUTCOME_DRIFT");sys.exit(0)
for i,(name,ms,bad,types,fl,call) in enumerate(observed,1):
    lines.append(f"G21_FULL_R1_A{i}=TOOL:{name.upper()},CALL_MS:{call if call is not None else 'UNKNOWN'},OUT_MS:{ms},PAGE_ID_TYPE:{'+'.join(types) or 'UNOBSERVED'},ERROR:{int(bad)},OBS:{'+'.join(fl) or 'NONE'}")
final=result.get("model_final",{})
obs=final.get("observations")
observed_flags=flags(json.dumps(obs,ensure_ascii=False))
reason=final.get("reason")
reason_exact=reason if reason in ("RIGHTS_UNVERIFIED","ACCESS_BLOCKED","NO_MATCH","TOOL_UNAVAILABLE","UNKNOWN") else "UNREPORTED"
codes=report.get("recipe_codes",[])
allowed_codes={"LIST_TASK_TAB","QUERY_TITLE_YEAR","READ_VISIBLE_RESULTS","FILTER_EXACT_TITLE","RANK_SIZE_SEEDS","READ_DETAIL_IF_NEEDED","STOP_ON_DENIAL","MARK_UNKNOWN_METADATA","FINAL_REPORT"}
codes=[x for x in codes if x in allowed_codes]
def num(k):
    x=report.get(k)
    return x if type(x) is int and x>=0 else "UNKNOWN"
lines.append(f"G21_FULL_R1_SUMMARY=BOUND:1,STATUS:UNKNOWN,PROCESS:EXITED,OUTCOMES:5,ERRORS:{errors},FIRST_MCP_MS:{num('first_mcp_ms')},LAST_MCP_MS:{num('last_mcp_ms')},FINAL_MS:{num('final_ms')},TOTAL_MS:67505,CANDIDATES:{num('candidate_count')},AGY_CALLS:0")
lines.append("G21_FULL_R1_RECIPE="+("+".join(codes) or "UNREPORTED"))
lines.append("G21_FULL_R1_C1=FINAL_REASON:"+reason_exact+",OBS_FLAGS:"+("+".join(observed_flags) or "NONE")+",OBS_PRESENT:"+str(int(bool(obs)))+",RIGHTS_LITERAL:"+str(int("RIGHTS_UNVERIFIED" in json.dumps(obs,ensure_ascii=False))))
lines.append("G21_FULL_R1_C2=MODEL_STATUS:"+str(report.get("model_status") if report.get("model_status") in ("UNKNOWN","MATCH_FOUND","NO_MATCH","ACCESS_BLOCKED","TOOL_UNAVAILABLE") else "UNREPORTED")+",RANK_MATCH:"+str(int(report.get("rank_match") is True))+",OBSERVED_ROWS:"+str(num("observed_row_count"))+",SELECTED_BOUND:"+str(int(report.get("selected_row_bound") is True)))
err=read(d/"agy-stderr.txt")
lines.append("G21_FULL_R1_C3=STDERR_LINES:"+str(len(err.splitlines()))+",TIMEOUT_FLAGS:"+str(sum(bool(re.search(r"timeout|timed out",l,re.I)) for l in err.splitlines()))+",QUOTA_FLAGS:"+str(sum(bool(re.search(r"429|rate.limit|quota",l,re.I)) for l in err.splitlines())))
assert all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",l) for l in lines)
nonce=sys.argv[4]
assert re.fullmatch("[a-f0-9]{32}",nonce)
(spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines}),encoding="utf-8")
print("G21_LIVE_READOUT_READY")
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
