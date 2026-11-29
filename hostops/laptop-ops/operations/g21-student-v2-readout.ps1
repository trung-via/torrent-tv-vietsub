Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-human-draft-readout-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,hashlib
root,spool,run=map(pathlib.Path,sys.argv[1:4])
source="7af904634e53c6d111bd551d25d9e8247d01e37a"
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
if report.get("source_commit")!=source or result.get("metrics")!=report or report.get("schema")!="G21_STUDENT_V2_HUMAN_DRAFT":print("G21_DRAFT_BIND_DRIFT");sys.exit(0)
if report.get("status")!="REPORT_RECEIVED" or report.get("process_state")!="EXITED" or report.get("mcp_outcomes")!=10 or round(report.get("elapsed_seconds",0)*1000)!=179436:print("G21_DRAFT_METRIC_DRIFT");sys.exit(0)
p=d/"student-prompt.txt"
if p.is_symlink() or not p.is_file():print("G21_DRAFT_PROMPT_MISSING");sys.exit(0)
prompt_raw=p.read_bytes()
if hashlib.sha256(prompt_raw).hexdigest()!=report.get("prompt_sha256"):print("G21_DRAFT_PROMPT_RECEIPT_DRIFT");sys.exit(0)
normalized=prompt_raw.replace(b"\r\n",b"\n")
if hashlib.sha256(normalized).hexdigest()!="73039b0c977adc02442f618e102384be00e8a638273378562c6ca3c0a6d31d34":print("G21_DRAFT_PROMPT_CONTENT_DRIFT");sys.exit(0)
raw=read(d/"agy-stdout.jsonl").splitlines()
ts=[json.loads(x) for x in read(d/"event-arrivals.jsonl").splitlines()]
if not raw or len(raw)!=len(ts) or any(t.get("ordinal")!=i for i,t in enumerate(ts,1)):print("G21_DRAFT_TRACE_DRIFT");sys.exit(0)
def page_fields(v):
    found=[]
    if isinstance(v,dict):
        for k,x in v.items():
            if k.casefold().replace("_","")=="pageid":
                found.append(str(x) if type(x) is int and 0<=x<=1000000 else "STRING" if isinstance(x,str) else "OTHER")
            else:found.extend(page_fields(x))
    elif isinstance(v,list):
        for x in v:found.extend(page_fields(x))
    elif isinstance(v,str) and v.lstrip().startswith(("{","[")):
        try:found.extend(page_fields(json.loads(v)))
        except ValueError:pass
    return found
allowed={"list_pages","select_page","take_snapshot","click","evaluate_script","navigate_page","fill","press_key","wait_for","list_network_requests","get_network_request"}
def flags(v):
    return [k for k,p in (("TITLE_YEAR",r"heart of the beast\s*(?:\(\s*2026\s*\)|[-–—,:]\s*2026\b|2026\b)"),("TITLE",r"heart.of.the.beast"),("EXTTO",r"\bext\.to\b"),("ACCESS_BLOCKED",r"access denied|forbidden|captcha|cloudflare challenge"),("NO_MATCH",r"no.match|no results|no matching"),("RESOLUTION",r"\b(?:720p|1080p|2160p|4k)\b"),("SEED",r"\bseeds?\b"),("SIZE",r"\b(?:[0-9]+(?:\.[0-9]+)?\s*(?:gb|mb|gib|mib)|size)\b"),("CODEC",r"\b(?:h[ .]?26[45]|hevc|x26[45]|av1|codec)\b"),("LOCATOR_MENTION",r"magnet:|magnet"),("TOOL_ERROR",r"invalid argument|invalid parameter|validation error|timeout|timed out")) if re.search(p,v,re.I)]
pending=None; observed=[]; lines=[]; errors=0;events={}; nonmcp={}; invalid=0
for l,t in zip(raw,ts):
    try:e=json.loads(l)
    except ValueError:invalid+=1;continue
    if not isinstance(e,dict):invalid+=1;continue
    st=e.get("step_update")
    kind=e.get("event")
    kind=kind.upper() if isinstance(kind,str) and kind in ("init","message","result","error","step_update","system","assistant","user") else "OTHER"
    ev=events.setdefault(kind,[0,t["elapsed_ms"],t["elapsed_ms"]]);ev[0]+=1;ev[2]=t["elapsed_ms"]
    if not isinstance(st,dict):continue
    if st.get("tool_name")!="call_mcp_tool":
        tool=st.get("tool_name")
        category=tool.upper() if isinstance(tool,str) and tool in ("read_file","write_file","list_files","shell","run_command","list_tools") else "OTHER"
        ev=nonmcp.setdefault(category,[0,t["elapsed_ms"],t["elapsed_ms"]]);ev[0]+=1;ev[2]=t["elapsed_ms"];continue
    info=st.get("tool_info") or {}
    if not isinstance(info,dict):continue
    p=info.get("parameters") or {};name=p.get("ToolName") if isinstance(p,dict) else None
    bad=bool(info.get("error") or st.get("error"))
    if bad or "output" in info:
        prev=pending or {};name=name or prev.get("name")
        if name not in allowed:name="other"
        ids=page_fields(p) or prev.get("ids",[])
        out=json.dumps(info.get("output",""),ensure_ascii=True)
        fl=flags(out)
        if bad:errors+=1
        observed.append((name,t["elapsed_ms"],bad,ids,fl,prev.get("call_ms"),prev.get("flags",[]),len(out)))
        pending=None
    else:pending={"name":name,"ids":page_fields(p),"call_ms":t["elapsed_ms"],"flags":flags(json.dumps(p,ensure_ascii=True))}
if len(observed)!=10 or errors!=report.get("mcp_errors"):print("G21_DRAFT_OUTCOME_DRIFT");sys.exit(0)
for i,(name,ms,bad,ids,fl,call,pfl,n) in enumerate(observed,1):
    lines.append(f"G21_FULL_R1_A{i}=TOOL:{name.upper()},CALL_MS:{call if call is not None else 'UNKNOWN'},OUT_MS:{ms},PAGE_ID:{'+'.join(ids) or 'UNOBSERVED'},ERROR:{int(bad)},INPUT_FLAGS:{'+'.join(pfl) or 'NONE'},OUTPUT_FLAGS:{'+'.join(fl) or 'NONE'},OUTPUT_CHARS:{n}")
def num(k):
    x=report.get(k)
    return x if type(x) is int and x>=0 else "UNKNOWN"
lines.append(f"G21_FULL_R1_SUMMARY=BOUND:1,STATUS:REPORT_RECEIVED,PROCESS:EXITED,OUTCOMES:10,ERRORS:{errors},FIRST_MCP_MS:{num('first_mcp_ms')},LAST_MCP_MS:{num('last_mcp_ms')},FINAL_MS:{num('final_ms')},TOTAL_MS:179436,REPORT_PRESENT:{int(bool(report.get('report_present')))},AGY_CALLS:0")
err=read(d/"agy-stderr.txt")
lines.append("G21_FULL_R1_C1=STDERR_LINES:"+str(len(err.splitlines()))+",TIMEOUT_FLAGS:"+str(sum(bool(re.search(r"timeout|timed out",l,re.I)) for l in err.splitlines()))+",QUOTA_FLAGS:"+str(sum(bool(re.search(r"429|rate.limit|quota",l,re.I)) for l in err.splitlines()))+",EVENT_LINES:"+str(len(raw))+",INVALID_EVENTS:"+str(invalid))
lines.append("G21_FULL_R1_C2=PENDING_MCP:"+str(int(bool(pending)))+",LAST_EVENT_MS:"+str(ts[-1]["elapsed_ms"])+",PROMPT_HASH_MATCH:1,CRLF_NORMALIZED:"+str(int(prompt_raw!=normalized)))
if pending:
    name=pending.get("name")
    lines.append("G21_FULL_R1_C3=PENDING_TOOL:"+str(name.upper() if name in allowed else "OTHER")+",CALL_MS:"+str(pending["call_ms"]))
for i,(k,v) in enumerate(sorted(events.items()),4):
    lines.append(f"G21_FULL_R1_C{i}=EVENT:{k},COUNT:{v[0]},FIRST_MS:{v[1]},LAST_MS:{v[2]}")
for i,(k,v) in enumerate(sorted(nonmcp.items()),20):
    lines.append(f"G21_FULL_R1_C{i}=NON_MCP:{k},COUNT:{v[0]},FIRST_MS:{v[1]},LAST_MS:{v[2]}")
# Inspect only presence/size of known report files; never publish raw model internals or locators.
for i,name in enumerate(("AGY_REPORT.txt","AGY_REPORT_EARLY.txt","BRAIN_RESULT.json","agy-stdout.jsonl","agy-stderr.txt","event-arrivals.jsonl"),40):
    p=d/name
    present=p.is_file() and not p.is_symlink()
    label=name.upper().replace(".","_").replace("-","_")
    lines.append(f"G21_FULL_R1_C{i}=FILE:{label},PRESENT:{int(present)},BYTES:{p.stat().st_size if present else 0}")
# Reconcile prior write side effect; export only counts and whether a file exists in the isolated run.
write_calls=write_out=write_err=0
path_candidates=[]
def collect_paths(v):
    if isinstance(v,dict):
        for k,x in v.items():
            if k.lower().replace("_","") in ("path","filepath","filename","absolutepath","targetpath") and isinstance(x,str):path_candidates.append(x)
            elif isinstance(x,(list,dict)):collect_paths(x)
    elif isinstance(v,list):
        for x in v:collect_paths(x)
for l in raw:
    e=json.loads(l)
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="write_file":continue
    info=st.get("tool_info") or {}
    if not isinstance(info,dict):continue
    if info.get("error") or st.get("error"):write_err+=1
    elif "output" in info:write_out+=1
    else:
        write_calls+=1
        collect_paths(info.get("parameters") or {})
inside=outside=exists=0
for x in set(path_candidates):
    try:
        p=pathlib.Path(x)
        p=(p if p.is_absolute() else d/p).resolve()
        if not p.is_relative_to(d.resolve()):outside+=1;continue
        inside+=1
        if p.is_file() and not p.is_symlink():exists+=1
    except (OSError,ValueError):continue
lines.append(f"G21_FULL_R1_C46=WRITE_CALLS:{write_calls},WRITE_OUTPUTS:{write_out},WRITE_ERRORS:{write_err},PATHS_IN_RUN:{inside},PATHS_OUTSIDE_RUN:{outside},FILES_PRESENT:{exists}")
# Report only non-locator outcome observations from the exact final event.
answer=result.get("model_report","")
stored=read(d/"AGY_REPORT.txt")
early=read(d/"AGY_REPORT_EARLY.txt")
if not isinstance(answer,str) or not answer or stored!=answer.replace("\r\n","\n") or early!=stored:print("G21_FINAL_REPORT_BIND_DRIFT");sys.exit(0)
lines.append("G21_FULL_R1_C47=FINAL_REPORT_BOUND:1,REPORT_BYTES:"+str(len(answer.encode("utf-8")))+",FLAGS:"+("+".join(flags(answer)) or "NONE"))
# Separate model assertions from verified file side effects; no raw release identifiers or paths exported.
claims=[]
for label,pattern in (("SELECTED",r"\b(?:selected|chosen|best candidate|selection)\b|(?:đã chọn|ứng viên tốt nhất)"),("SAVED",r"\b(?:saved|written|successfully stored)\b|(?:đã lưu|lưu thành công)"),("FAILED",r"\b(?:failed|unable|could not|not saved|error)\b|(?:không thể|thất bại|chưa lưu)")):
    if re.search(pattern,answer,re.I):claims.append(label)
lines.append("G21_FULL_R1_C48=MODEL_CLAIM_FLAGS:"+("+".join(claims) or "NONE"))
# Emit a full event chronology with safe fixed tool categories, without raw parameters or output text.
trace_rows=[]
for i,(l,t) in enumerate(zip(raw,ts),1):
    try:e=json.loads(l)
    except ValueError:continue
    if not isinstance(e,dict):continue
    st=e.get("step_update") or {}
    kind=e.get("event","")
    kind=kind.upper() if kind in ("init","step_update","result","error","message","system","assistant","user") else "OTHER"
    tool=st.get("tool_name","") if isinstance(st,dict) else ""
    info=st.get("tool_info") or {} if isinstance(st,dict) else {}
    if not isinstance(info,dict):info={}
    if tool=="call_mcp_tool":
        par=info.get("parameters") or {}
        tn=par.get("ToolName") if isinstance(par,dict) else None
        tool=tn if tn in allowed else "call_mcp_tool"
    tool=tool.upper() if tool in allowed|{"call_mcp_tool","write_file","read_file","list_files","shell","run_command","list_tools"} else "OTHER"
    phase="ERROR" if info.get("error") or (isinstance(st,dict) and st.get("error")) else "OUTPUT" if "output" in info else "CALL" if info else "EVENT"
    trace_rows.append(f"{i}:{t['elapsed_ms']}:{kind}:{tool}:{phase}")
for i in range(0,len(trace_rows),5):
    lines.append(f"G21_FULL_R2_A{i//5+1}="+",".join(trace_rows[i:i+5]))
assert len(lines)<=100
assert all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",l) for l in lines)
nonce=sys.argv[4]
assert re.fullmatch("[a-f0-9]{32}",nonce)
(spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines}),encoding="utf-8")
print("G21_DRAFT_READOUT_READY")
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
