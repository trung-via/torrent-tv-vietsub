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
You are Gemini 4 Neon Low. Review and rewrite ONLY the generic read-only browser guidance below, extracted from the current source selection_prompt() at main 4496e8a4 and translated faithfully into English. Task domain for this review is a local synthetic document with permitted data. Do not discuss media acquisition, external sources, navigation strategy, transfers or playback. No tools, file operations, shell, browser, external research or source changes. Existing guidance: (1) Flexible instructions, no mandatory order or number of MCP calls; keep sufficient evidence. (2) Use list_pages to identify the task page; select_page only when changing the selected page is needed. (3) Pass the observed numeric pageId explicitly to every page-specific action including evaluate_script; identify again only if the task page changes or ID becomes invalid. (4) Read DOM concisely via evaluate_script on normal UI; prefer combining independent data on the same page into one read when appropriate. Do not reread confirmed information if page state is unchanged. Existing validation and result schema must stay unchanged. Measured local synthetic A/B pairs: 8 reads 35399,55645,39671 ms; 4 reads 23054,20817,16965 ms; all six binding PASS; median R1-B reduction 47.53 percent. Payload compaction alone did not help. Human chose Reduced Turns only. R1-A startup and R1-C final result are excluded. Review whether a rewrite of clause (4) is useful versus existing wording; if so supply ONE standalone replacement clause in English, ready to use for lawful read-only document tasks, combining only independent reads of an unchanged state; no fixed call cap, no skipped checks, no invented improvement. If no meaningful change, say so. Output JSON exactly six ASCII string fields: diagnosis (what is weak in existing wording), unknowns (limits), experiment (minimal offline check), proposal1 (exact replacement clause or no-change recommendation), proposal2 (preserved invariants), recommendation (verdict and reason). Each value 40-650 characters, no URLs, paths, private identifiers or code. No Markdown.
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
