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
source="f8aefcf03d07e675d87e4c0313c6c311de092840"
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
if report.get("status")!="REPORT_RECEIVED" or report.get("process_state")!="EXITED" or report.get("mcp_outcomes")!=9 or round(report.get("elapsed_seconds",0)*1000)!=105737:print("G21_DRAFT_METRIC_DRIFT");sys.exit(0)
p=d/"student-prompt.txt"
if p.is_symlink() or not p.is_file():print("G21_DRAFT_PROMPT_MISSING");sys.exit(0)
prompt_raw=p.read_bytes()
if hashlib.sha256(prompt_raw).hexdigest()!=report.get("prompt_sha256"):print("G21_DRAFT_PROMPT_RECEIPT_DRIFT");sys.exit(0)
normalized=prompt_raw.replace(b"\r\n",b"\n")
if hashlib.sha256(normalized).hexdigest()!="500f69f43103f63dfc0293014ea27fc052b555b2de92ac7cabc2ed89195e0c7f":print("G21_DRAFT_PROMPT_CONTENT_DRIFT");sys.exit(0)
raw=read(d/"agy-stdout.jsonl").splitlines()
ts=[json.loads(x) for x in read(d/"event-arrivals.jsonl").splitlines()]
if not raw or len(raw)!=len(ts) or any(t.get("ordinal")!=i for i,t in enumerate(ts,1)):print("G21_DRAFT_TRACE_DRIFT");sys.exit(0)
# Use only source-bound timing, generic event categories and aggregate metrics.
import os,subprocess,shutil,time
records=[json.loads(l) for l in raw]
safe_tools={"list_pages","select_page","evaluate_script","navigate_page","write_file"}
events=[]
for e,t in zip(records,ts):
    if not isinstance(e,dict):continue
    st=e.get("step_update") or {}
    if not isinstance(st,dict):st={}
    tool=st.get("tool_name")
    info=st.get("tool_info") or {}
    if not isinstance(info,dict):info={}
    if tool=="call_mcp_tool":
        params=info.get("parameters") or {}
        tool=params.get("ToolName") if isinstance(params,dict) else None
        if tool not in safe_tools:tool="mcp"
    if tool not in safe_tools|{"mcp"}:continue
    phase="error" if info.get("error") or st.get("error") else "output" if "output" in info else "call"
    events.append({"ms":t["elapsed_ms"],"tool":tool,"phase":phase})
evidence={"source_commit":source,"source_run":46236347676,"metrics":{k:report.get(k) for k in ("elapsed_seconds","first_mcp_ms","last_mcp_ms","final_ms","mcp_outcomes","mcp_errors","process_state")},"events":events,"event_count":len(records),"wrapper_observations":["Before measured start, wrapper preflights CLI, invokes --help, reads settings, generates session settings and MCP configuration, verifies existing browser and task page.","Timer starts immediately before launching pwsh/AGY; INIT precedes first MCP by tens of seconds. No detailed initialization telemetry available.","A package-manager command starts the MCP adapter; exact package/cache/network latency not separately measured.","A fresh local directory and report are used per run. The process waits for CLI exit; no forced deadline."]}
(run/"audit-evidence.json").write_text(json.dumps(evidence,indent=2),encoding="utf-8")
prompt="""You are Gemini Neon High, acting as an independent offline performance auditor. Review the supplied source-bound timing evidence only. The owner wants to reduce repeated deterministic work and unnecessary inference while retaining correctness. Audit generic CLI startup, configuration preparation, tool initialization, event overhead, repetitive public catalog metadata reads, freshness of dynamic values, deterministic reporting, and measurement. Distinguish measured facts from hypotheses. Explain what can be cached or precomputed, what must be read fresh, what evidence is missing, and the smallest A/B benchmark on a synthetic or openly licensed catalog. Do not browse, call tools, run commands, modify files, or optimize locating or acquiring copyrighted releases, source-specific locators, navigation paths or retrieval. No implementation, no changes to the approved Student prompt. Return one JSON object with findings array and summary. Each finding contains stage, recommendation, basis, rationale. Use stage values CLI_STARTUP, CONFIG, TOOL_INIT, SESSION_IDENTITY, METADATA, REPORT, BENCHMARK. recommendation values MEASURE_FIRST, REUSE_STATIC, PREPARE_DETERMINISTIC, READ_FRESH, REDUCE_REDUNDANT_READS, DETERMINISTIC_REPORT, KEEP_CURRENT, TEST_FIXTURE. basis values OBSERVED, HYPOTHESIS, MIXED. rationale and summary are concise Vietnamese prose; include testable predictions but never invent measurements. One finding per stage if relevant. Evidence follows:\n"""+json.dumps(evidence,ensure_ascii=True)
(run/"audit-prompt.txt").write_text(prompt,encoding="utf-8")
owner=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
sys.path.insert(0,str(owner/"app/poc/p2-aisub"))
from translator_gateway import preflight_antigravity,_validated_antigravity_alias
cli=preflight_antigravity()
model=_validated_antigravity_alias("gemini-4-neon-high","high")
if model!="gemini-4-neon-high":print("G21_NEON_ALIAS_UNVERIFIED");sys.exit(0)
ps=shutil.which("pwsh")
if not ps:print("G21_NEON_NO_PWSH");sys.exit(0)
env=dict(os.environ)
for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
home=pathlib.Path.home()
settings=home/".gemini"/"antigravity-cli"/"settings.json"
shared=home/".gemini"/"config"/"config.json"
paths=[settings,shared]
def file_hash(p):return hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else "MISSING"
before=[file_hash(p) for p in paths]
cfg=obj(settings)
# Same narrow relative-rule repair as Student, with no tool grants or browser configuration.
perms=cfg.setdefault("permissions",{})
if not isinstance(perms,dict):print("G21_NEON_CONFIG_UNKNOWN");sys.exit(0)
for key in ("allow","deny","ask"):
    vals=perms.get(key,[])
    if not isinstance(vals,list):print("G21_NEON_CONFIG_UNKNOWN");sys.exit(0)
    for i,v in enumerate(vals):
        if isinstance(v,str) and re.fullmatch(r"(?:read_file|write_file)\(\.git[/\\]aios[/\\]?\)",v):
            vals[i]=v[:v.index("(")+1]+(run/".git"/"aios").as_posix()+")"
cfg.pop("agentMode",None)
override=run/"audit-settings.json"
override.write_text(json.dumps(cfg,ensure_ascii=True),encoding="utf-8")
(run/".agents").mkdir()
(run/".agents"/"mcp_config.json").write_text('{"mcpServers":{}}',encoding="utf-8")
env.update(TTV_AGY_CLI=str(cli),TTV_AGY_MODEL=model,TTV_SESSION_SETTINGS=str(override),TTV_AGY_PROMPT=str(run/"audit-prompt.txt"))
cmd="$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
start=time.monotonic()
with (run/"neon-stdout.jsonl").open("w",encoding="utf-8") as out,(run/"neon-stderr.txt").open("w",encoding="utf-8") as err:
    proc=subprocess.run([ps,"-NoProfile","-NonInteractive","-Command",cmd],cwd=run,env=env,stdout=out,stderr=err,text=True,encoding="utf-8",errors="replace")
elapsed=round((time.monotonic()-start)*1000)
answers=[];tool_events=0
for l in read(run/"neon-stdout.jsonl").splitlines():
    try:e=json.loads(l)
    except ValueError:continue
    if not isinstance(e,dict):continue
    st=e.get("step_update") or {}
    if isinstance(st,dict) and st.get("tool_name"):tool_events+=1
    r=e.get("result")
    if e.get("event")=="result" and isinstance(r,dict) and isinstance(r.get("response"),str):answers.append(r["response"])
answer=next((v for v in reversed(answers) if v.strip()),"")
(run/"NEON_AUDIT_REPORT.txt").write_text(answer,encoding="utf-8")
parsed={}
for match in re.finditer(r"\{",answer):
    try:v,_=json.JSONDecoder().raw_decode(answer[match.start():])
    except ValueError:continue
    if isinstance(v,dict) and isinstance(v.get("findings"),list):parsed=v;break
stages={"CLI_STARTUP","CONFIG","TOOL_INIT","SESSION_IDENTITY","METADATA","REPORT","BENCHMARK"}
recommendations={"MEASURE_FIRST","REUSE_STATIC","PREPARE_DETERMINISTIC","READ_FRESH","REDUCE_REDUNDANT_READS","DETERMINISTIC_REPORT","KEEP_CURRENT","TEST_FIXTURE"}
basis={"OBSERVED","HYPOTHESIS","MIXED"}
findings=[]
for v in parsed.get("findings",[]):
    if not isinstance(v,dict):continue
    a,b,c=(v.get(k) for k in ("stage","recommendation","basis"))
    if isinstance(a,str) and isinstance(b,str) and isinstance(c,str) and a in stages and b in recommendations and c in basis:findings.append((a,b,c))
status="REPORT_RECEIVED" if proc.returncode==0 and answer and findings else "UNVERIFIED"
if tool_events:status="TOOL_ACTIVITY_OBSERVED"
if before!=[file_hash(p) for p in paths]:status="CONFIG_CHANGED"
lines=[f"G21_FULL_R1_SUMMARY=STATUS:{status},MODEL:NEON_HIGH,ELAPSED_MS:{elapsed},REPORT_BYTES:{len(answer.encode('utf-8'))},FINDINGS:{len(findings)},TOOL_EVENTS:{tool_events},EXIT_CODE:{proc.returncode if proc.returncode>=0 else 'NONZERO'}"]
for i,(a,b,c) in enumerate(findings[:30],1):
    lines.append(f"G21_FULL_R1_C{i}=STAGE:{a},RECOMMENDATION:{b},BASIS:{c}")
(run/"NEON_AUDIT_RESULT.json").write_text(json.dumps({"status":status,"model":model,"elapsed_ms":elapsed,"findings":parsed,"tool_events":tool_events},ensure_ascii=True,indent=2),encoding="utf-8")
nonce=sys.argv[4]
assert re.fullmatch("[a-f0-9]{32}",nonce)
assert all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",l) for l in lines)
(spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines}),encoding="utf-8")
print("G21_NEON_AUDIT_"+status)
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
