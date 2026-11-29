Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-extto-steps-readout-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re
root,spool,run=map(pathlib.Path,sys.argv[1:4])
source="e506074093541b9c17ebd9cb74b485c0e0c8b2be"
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
    if q.get("nonce")==n and q.get("source_commit")==source:prior.append((q.get("requested_utc_epoch",0),n))
if len(prior)!=1:print("G21_READOUT_RECEIPT_COUNT_"+str(len(prior)));sys.exit(0)
# Read only the completed optimized Steps 2026 metadata benchmark.
n=prior[0][1]
d=root/("g21-student-v2-"+n)
report=obj(d/"BRAIN_HANDOFF.json");result=obj(d/"BRAIN_RESULT.json")
if report.get("source_commit")!=source or result.get("metrics")!=report:print("G21_EXTTO_BIND_DRIFT");sys.exit(0)
raw=read(d/"agy-stdout.jsonl").splitlines()
ts=[json.loads(x) for x in read(d/"event-arrivals.jsonl").splitlines()]
if len(raw)!=len(ts) or any(t.get("ordinal")!=i for i,t in enumerate(ts,1)):print("G21_EXTTO_TRACE_DRIFT");sys.exit(0)
if report.get("final_ms")!=62022 or round(report.get("elapsed_seconds",0)*1000)!=62513 or report.get("mcp_outcomes")!=5 or report.get("process_state")!="EXITED" or report.get("status")!="MATCH_FOUND":print("G21_EXTTO_METRIC_DRIFT");sys.exit(0)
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
pending=None;errors=[];observed=[];lines=[];private=[]
for l,t in zip(raw,ts):
    try:e=json.loads(l)
    except ValueError:continue
    if not isinstance(e,dict):continue
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info") or {}
    if not isinstance(info,dict):continue
    p=info.get("parameters") or {}
    name=p.get("ToolName") if isinstance(p,dict) else None
    bad=bool(info.get("error") or st.get("error"))
    if bad or "output" in info:
        prev=pending or {}
        name=name or prev.get("name")
        if name not in ("list_pages","select_page","take_snapshot","click","evaluate_script","navigate_page","fill","press_key","wait_for"):name="other"
        types=page_fields(p) or prev.get("page_types",[])
        msg=json.dumps([info.get("error"),st.get("error"),info.get("output") if bad else None],ensure_ascii=True)
        flags=[k for k,pat in (("INVALID_ARGUMENT",r"invalid argument|invalid parameter|validation error"),("PAGE_ID",r"page.?id"),("NUMBER",r"number|integer"),("STRING",r"string"),("MISSING",r"missing|required|undefined"),("UID",r"\buid\b"),("TIMEOUT",r"timeout|timed out"),("SCHEMA",r"schema|zod"),("UNRECOGNIZED",r"unrecognized|unknown key"),("DENIAL",r"access denied|forbidden|captcha")) if bad and re.search(pat,msg,re.I)]
        out=json.dumps(info.get("output",""),ensure_ascii=True)
        # Report only public title/year presence, not release data, links or page contents.
        title=bool(re.search(r"\bsteps\b",out,re.I))
        year=bool(re.search(r"\b2026\b",out))
        domain=bool(re.search(r"\bext\.to\b",out,re.I))
        # Require a literal adjacent title/year in a returned observation, not model final alone.
        pair=bool(re.search(r"\bsteps\s*(?:\(\s*2026\s*\)|[-–—,:]\s*2026\b|2026\b)",out,re.I))
        observed.append((name,bad,t["elapsed_ms"],title,year,domain,pair))
        if bad:errors.append({"name":name,"ms":t["elapsed_ms"],"page_types":types,"flags":flags})
        private.append({"name":name,"ms":t["elapsed_ms"],"page_types":types,"flags":flags,"title":title,"year":year,"domain":domain,"pair":pair,"call_ms":prev.get("call_ms")})
        pending=None
    else:pending={"name":name,"page_types":page_fields(p),"call_ms":t["elapsed_ms"]}
if len(observed)!=5 or len(errors)!=report.get("mcp_errors"):print("G21_EXTTO_OUTCOME_DRIFT");sys.exit(0)
for i,x in enumerate(private,1):
    lines.append(f"G21_FULL_R1_A{i}=TOOL:{x['name'].upper()},CALL_MS:{x['call_ms'] if x['call_ms'] is not None else 'UNKNOWN'},OUT_MS:{x['ms']},PAGE_ID_TYPE:{'+'.join(x['page_types']) or 'UNOBSERVED'},ERROR:{'+'.join(x['flags']) or 'NONE'},TITLE_PRESENT:{int(x['title'])},YEAR_PRESENT:{int(x['year'])},DOMAIN_PRESENT:{int(x['domain'])},PAIR_PRESENT:{int(x['pair'])}")
final=result.get("model_final",{})
cs=final.get("candidates",[]) if isinstance(final,dict) else []
match=len(cs)==1 and isinstance(cs[0],dict) and bool(re.fullmatch(r"steps(?:\s*\(2026\))?",str(cs[0].get("title",cs[0].get("name",""))),re.I)) and (str(cs[0].get("year",""))=="2026" or "(2026)" in str(cs[0].get("title","")))
pair=any(x[6] and not x[1] for x in observed)
domain=any(x[5] and not x[1] for x in observed)
lines.append(f"G21_FULL_R1_SUMMARY=BOUND:1,OUTCOMES:5,ERRORS:{len(errors)},FIRST_MCP_MS:{report['first_mcp_ms']},LAST_MCP_MS:{report['last_mcp_ms']},FINAL_MS:62022,TOTAL_MS:62513,MODEL_MATCH:{int(match)},TRACE_PAIR:{int(pair)},EXTTO_DOMAIN:{int(domain)},AGY_CALLS:0")

# Aggregate only event category timing; never export thoughts, text, page content or locators.
first={}
counts={}
for l,t in zip(raw,ts):
    try:e=json.loads(l)
    except ValueError:continue
    if not isinstance(e,dict):continue
    kind=e.get("event")
    st=e.get("step_update")
    if isinstance(st,dict):
        tool=st.get("tool_name")
        kind="MCP" if tool=="call_mcp_tool" else "NON_MCP_STEP"
    elif kind not in ("init","result","message","error","system","assistant","user"):
        kind="OTHER"
    kind=str(kind).upper()
    first.setdefault(kind,t["elapsed_ms"])
    counts[kind]=counts.get(kind,0)+1
for i,kind in enumerate(sorted(first),1):
    lines.append(f"G21_FULL_R1_C{i}=EVENT:{kind},FIRST_MS:{first[kind]},COUNT:{counts[kind]}")
# Offline startup audit: only counts, fixed categories and timing. Never export raw messages,
# model reasoning, configuration values, commands, URLs, or user files.
audit=obj(d/"config-audit.json")
settings=obj(d/"session-settings.json")
mcp=obj(d/".agents"/"mcp_config.json")
perms=settings.get("permissions",{})
if not isinstance(perms,dict):perms={}
servers=mcp.get("mcpServers",{})
if not isinstance(servers,dict):servers={}
def countlist(x):return len(x) if isinstance(x,list) else "UNKNOWN"
def num(x):return x if type(x) is int and 0<=x<=1000000 else "UNKNOWN"
lines.append(f"G21_FULL_R1_C10=GLOBAL_MCP_COUNT:{num(audit.get('global_mcp_count'))},LOCAL_MCP_COUNT:{len(servers)},ALLOW_COUNT:{countlist(perms.get('allow'))},DENY_COUNT:{countlist(perms.get('deny'))},ASK_COUNT:{countlist(perms.get('ask'))},RELATIVE_RULE_COUNT:{countlist(audit.get('relative_rule_locations'))},SESSION_FLAG:{int(audit.get('session_settings_flag') is True)}")
# Presence only; these keys may affect startup, but presence is not attribution.
groups={"CONTEXT":("context","contextFileName","contextFileNames","memory","memoryFileName","includeDirectories"),"MCP_FILTER":("mcpServers","mcp","allowedMcpServers","excludedMcpServers"),"EXTENSIONS":("extensions","plugins","skills","enabledExtensions"),"MODEL":("model","models","modelConfig"),"TOOLS":("tools","toolConfig","allowedTools","excludeTools"),"TELEMETRY":("telemetry","debug","logging")}
def keys(v,depth=0):
    if depth>8:return set()
    if isinstance(v,dict):
        return {str(k).casefold() for k in v}|set().union(*(keys(x,depth+1) for x in v.values()))
    if isinstance(v,list):return set().union(*(keys(x,depth+1) for x in v))
    return set()
ks=keys(settings)
lines.append("G21_FULL_R1_C11="+",".join(k+":"+str(int(any(a.casefold() in ks for a in names))) for k,names in groups.items()))
# Classify structured event labels only, not content or thoughts.
allowed={"call_mcp_tool":"MCP","think":"THINK","thinking":"THINK","reasoning":"THINK","thought":"THINK","read_file":"FILE_READ","list_files":"FILE_LIST","list_directory":"FILE_LIST","search_files":"FILE_SEARCH","glob":"FILE_SEARCH","grep":"FILE_SEARCH","list_tools":"TOOL_DISCOVERY","discover_tools":"TOOL_DISCOVERY","initialize":"INITIALIZE","init":"INITIALIZE","load_context":"CONTEXT","load_memory":"CONTEXT","load_skills":"CONTEXT","model_call":"MODEL_CALL","generate_content":"MODEL_CALL","request":"REQUEST","response":"RESPONSE","retry":"RETRY","auth":"AUTH","error":"ERROR","text":"TEXT","message":"MESSAGE"}
buckets={}
for l,t in zip(raw,ts):
    if t["elapsed_ms"]>=report["first_mcp_ms"]:break
    try:e=json.loads(l)
    except ValueError:continue
    if not isinstance(e,dict):continue
    st=e.get("step_update")
    if not isinstance(st,dict):continue
    labels=[st.get(k) for k in ("tool_name","type","step_type","status","event")]
    categories={allowed.get(str(x).casefold(),"OTHER") for x in labels if isinstance(x,str)}
    if not categories:categories={"UNLABELED"}
    for category in categories:
        if category not in buckets:buckets[category]=[0,t["elapsed_ms"],t["elapsed_ms"]]
        b=buckets[category];b[0]+=1;b[2]=t["elapsed_ms"]
for i,(category,b) in enumerate(sorted(buckets.items()),12):
    if i>30:break
    lines.append(f"G21_FULL_R1_C{i}=PRE_MCP:{category},COUNT:{b[0]},FIRST_MS:{b[1]},LAST_MS:{b[2]}")
# stderr is captured without timestamps; only fixed diagnostic flag counts are reported.
err=read(d/"agy-stderr.txt")
patterns={"MCP":r"\bmcp\b","NPM":r"\bnpm\b|\bnpx\b","AUTH":r"oauth|authenticat|credential","RETRY":r"retry|backoff","TIMEOUT":r"timeout|timed out","NETWORK":r"network|connection|socket|\bfetch\b","RATE_LIMIT":r"429|rate.limit|quota","CONTEXT":r"context|memory|skill|extension","SANDBOX":r"sandbox","WARN":r"warn","ERROR":r"error"}
lines.append("G21_FULL_R1_C31="+",".join(k+":"+str(sum(bool(re.search(pat,line,re.I)) for line in err.splitlines())) for k,pat in patterns.items()))
lines.append(f"G21_FULL_R1_C32=STDERR_LINES:{len(err.splitlines())},STDERR_TIMESTAMPS:{sum(bool(re.search(r'\\b\\d{2}:\\d{2}:\\d{2}',line)) for line in err.splitlines())},CONFIG_AUDIT_PRESENT:{int(bool(audit))},SESSION_SETTINGS_PRESENT:{int(bool(settings))}")
assert all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",line) for line in lines), "REPORT_FORMAT"
(run/"snapshot-diagnostic.json").write_text(json.dumps(private,indent=2),encoding="utf-8")
nonce=sys.argv[4]
assert re.fullmatch("[a-f0-9]{32}",nonce)
(spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines}),encoding="utf-8")
print("G21_EXTTO_STEPS_STARTUP_AUDIT_READY")
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
