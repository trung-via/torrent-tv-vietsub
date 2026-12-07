# One text-only model review of sanitized generic agent timing; no browser or production effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\agy-r1b-review-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$prompt=@'
You are Gemini 4 Neon Low. Critique latency of a prior agent session from sanitized telemetry only. You are NOT the prior session and have no access to its private reasoning or server timing. No tools, file operations, shell, browser, network research, or source changes. This is generic research about a local synthetic browser fixture; do not discuss media acquisition.
Prior same-model CLI wall time 131053 ms; first tool at 43909; eight tool starts and outputs (ms): list_pages 43909/43909; select_page 52843/52843; evaluate_script 52843/53097; navigate_page 59999/61781; evaluate_script 69236/69490; navigate_page 84100/85900; evaluate_script 105381/105632; evaluate_script 118448/119230. Final result 130981. Observed inter-tool waits 8934,0,6902,7455,14610,19481,12816; sum 70198. Tool execution intervals sum 4869 ms; observations are local stdout polls every 250 ms, not server timestamps. Prior instructions already favor concise DOM observations, combining independent reads and avoiding redundant reads when state unchanged; no fixed tool count. R1-B ONLY: explain likely inter-tool delay contributors, what cannot be inferred, smallest discriminating fixture experiment with controls and metrics, two or three generic optimization proposals ranked by expected effect and risk, and recommendation. Keep Neon Low, CLI, existing MCP, exact data binding and validation. Do not change startup or final-output stages, add mechanisms, claim actual speedup or invent internal telemetry. Answer in English ASCII, concise, using only JSON with exactly six string fields: diagnosis, unknowns, experiment, proposal1, proposal2, recommendation. Each value 40-650 characters, no URLs, paths, private identifiers, or code. No Markdown.
'@
$py=@'
import json,os,pathlib,re,shutil,subprocess,sys,time
root,run,spool=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
keys=("diagnosis","unknowns","experiment","proposal1","proposal2","recommendation")
def main():
    sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-aisub"))
    from translator_gateway import preflight_antigravity
    cli=preflight_antigravity()
    env=dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
    ps=shutil.which("pwsh")
    if not ps:return {"reason":"AGY_PWSH_MISSING"}
    env["TTV_REVIEW_CLI"]=cli
    env["TTV_REVIEW_PROMPT"]=str(run/"prompt.txt")
    cmd="$ErrorActionPreference='Stop';$p=Get-Content -LiteralPath $env:TTV_REVIEW_PROMPT -Raw;& $env:TTV_REVIEW_CLI --model gemini-4-neon-low --sandbox --output-format stream-json -p $p;exit $LASTEXITCODE"
    started=time.monotonic()
    with (run/"stdout.jsonl").open("w",encoding="utf-8") as out,(run/"stderr.txt").open("w",encoding="utf-8") as err:
        p=subprocess.run([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=env,cwd=run,stdout=out,stderr=err,timeout=195)
    ms=round((time.monotonic()-started)*1000)
    if p.returncode!=0:return {"reason":"AGY_CLI_FAILED","elapsed_ms":ms}
    raw=(run/"stdout.jsonl").read_text(encoding="utf-8-sig")
    rows=[json.loads(l) for l in raw.splitlines() if l.strip()]
    for e in rows:
        st=e.get("step_update")
        if (isinstance(st,dict) and (st.get("tool_name") or st.get("tool_info"))) or e.get("event") in ("tool_use","tool_call","tool_result"):
            return {"reason":"AGY_UNEXPECTED_TOOL","elapsed_ms":ms}
    finals=[e["result"]["response"] for e in rows if e.get("event")=="result" and isinstance(e.get("result"),dict) and isinstance(e["result"].get("response"),str)]
    if not finals:return {"reason":"AGY_RESULT_MISSING","elapsed_ms":ms}
    ans=finals[-1].strip()
    if ans.startswith(chr(96)*3) and ans.endswith(chr(96)*3):
        ans=ans[3:-3].strip()
        if ans.startswith("json"):ans=ans[4:].strip()
    try:v=json.loads(ans)
    except ValueError:return {"reason":"AGY_RESULT_INVALID","elapsed_ms":ms}
    if not isinstance(v,dict) or set(v)!=set(keys) or not all(isinstance(v[k],str) and 40<=len(v[k])<=650 and re.fullmatch(r"[ -~]+",v[k]) and not re.search(r"https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|magnet:\?|[@]|(?:token|password|secret)\s*[:=]",v[k],re.I) for k in keys):
        return {"reason":"AGY_REPORT_REJECTED","elapsed_ms":ms}
    return {"reason":"AGY_REVIEW_OK","elapsed_ms":ms,"report":v}
try:d=main()
except subprocess.TimeoutExpired:d={"reason":"AGY_TIMEOUT_UNKNOWN"}
except Exception:d={"reason":"AGY_REVIEW_LOCAL_ERROR"}
d.update(schema="TTV-R1B-AGY-REVIEW-V1",nonce=nonce)
(spool/"Receipts"/("r1b-review-"+nonce+".json")).write_text(json.dumps(d,ensure_ascii=True),encoding="utf-8")
print(d["reason"])
'@
[IO.File]::WriteAllText((Join-Path $run 'prompt.txt'),$prompt,[Text.UTF8Encoding]::new($false))
& py -3 -I -B -c $py $root $run $spool $rq.nonce
if($LASTEXITCODE -ne 0){throw 'AGY_REVIEW_LOCAL_FAILED'}
