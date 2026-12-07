# Four-cell local synthetic agent latency experiment; no production browser or media operations.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\r1b-fixture-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import json,os,pathlib,re,shutil,subprocess,sys,time,hashlib,urllib.request
root,run,spool=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
rows=[];review=None;review_status="NOT_RUN";status="BENCH_LOCAL_ERROR";error="NONE"
def dump(p,v):p.write_text(json.dumps(v,ensure_ascii=True),encoding="utf-8")
def receipt():
    dump(spool/"Receipts"/("r1b-fixture-"+nonce+".json"),dict(schema="TTV-R1B-FIXTURE-V1",nonce=nonce,status=status,error=error,rows=rows,review_status=review_status,review=review))
def final_json(events):
    f=[e["result"]["response"] for e in events if e.get("event")=="result" and isinstance(e.get("result"),dict) and isinstance(e["result"].get("response"),str)]
    if not f:return None
    a=f[-1].strip()
    if a.startswith(chr(96)*3) and a.endswith(chr(96)*3):
        a=a[3:-3].strip()
        if a.startswith("json"):a=a[4:].strip()
    try:return json.loads(a)
    except ValueError:return None
def invoke(work,prompt,settings=None):
    work.mkdir(exist_ok=True)
    (work/"prompt.txt").write_text(prompt,encoding="utf-8")
    env=dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
    env["TTV_FIX_CLI"]=cli;env["TTV_FIX_PROMPT"]=str(work/"prompt.txt")
    cmd="$ErrorActionPreference='Stop';$p=Get-Content -LiteralPath $env:TTV_FIX_PROMPT -Raw;& $env:TTV_FIX_CLI --model gemini-4-neon-low --sandbox --output-format stream-json"
    if settings is not None:
        env["TTV_FIX_SETTINGS"]=str(settings);cmd+=" --settings $env:TTV_FIX_SETTINGS"
    cmd+=" -p $p;exit $LASTEXITCODE"
    start=time.monotonic()
    with (work/"agy-stdout.jsonl").open("w",encoding="utf-8") as out,(work/"agy-stderr.txt").open("w",encoding="utf-8") as err:
        proc=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=env,cwd=work,stdout=out,stderr=err)
        try:rc=wait_observed_cli(proc,run=work,started=start,timeout=180)
        except subprocess.TimeoutExpired:
            subprocess.run(["taskkill.exe","/PID",str(proc.pid),"/T","/F"],capture_output=True,timeout=10,check=False)
            proc.wait(timeout=10)
            return None,None,round((time.monotonic()-start)*1000),"TIMEOUT"
    ms=round((time.monotonic()-start)*1000)
    if rc:return None,None,ms,"CLI_FAILED"
    raw=(work/"agy-stdout.jsonl").read_text(encoding="utf-8-sig").splitlines()
    t=json.loads((work/"cli-event-timing.json").read_text(encoding="utf-8-sig"));ts=t.get("observed_ms")
    if t.get("schema")!="TTV-CLI-EVENT-OBSERVATION-V1" or t.get("complete") is not True or not isinstance(ts,list) or len(ts)!=len(raw) or ts!=sorted(ts):return None,None,ms,"TRACE_INVALID"
    try:events=[json.loads(l) for l in raw]
    except ValueError:return None,None,ms,"TRACE_INVALID"
    return events,ts,ms,"OK"
def blank(ms,code):return dict(status=code,wall_ms=ms,wait_ms=-1,tool_ms=-1,first_ms=-1,tail_ms=-1,calls=0,eval_calls=0,output_bytes=0)
def score(events,ts,groups,verbose,ms):
    r=blank(ms,"BINDING_FAIL");calls=[];pending=None;bad=False;page=None
    for i,e in enumerate(events):
        st=e.get("step_update")
        if not isinstance(st,dict):continue
        name=st.get("tool_name");info=st.get("tool_info")
        if not name and not info:continue
        if name!="call_mcp_tool" or not isinstance(info,dict):bad=True;continue
        p=info.get("parameters")
        if isinstance(p,dict) and p.get("ToolName"):
            n=p["ToolName"];server=next((p[k] for k in ("ServerName","Server","serverName","server") if k in p),None)
            if server!="ttv-browser" or n not in ("list_pages","evaluate_script"):bad=True
            if pending is None:pending=(ts[i],n,_page_argument(p))
            elif pending[1:]!=(n,_page_argument(p)):bad=True
        if info.get("error") or st.get("error"):bad=True
        if "output" in info:
            if pending is None:bad=True;continue
            o=info["output"];s=o if isinstance(o,str) else json.dumps(o,ensure_ascii=True)
            calls.append((*pending,ts[i],s));pending=None
    if pending is not None:bad=True
    if not calls:return r
    r.update(calls=len(calls),eval_calls=sum(c[1]=="evaluate_script" for c in calls),first_ms=calls[0][0],tail_ms=ms-calls[-1][3],output_bytes=sum(len(c[4].encode("utf-8")) for c in calls),tool_ms=sum(c[3]-c[0] for c in calls))
    gaps=[b[0]-a[3] for a,b in zip(calls,calls[1:])]
    if any(v<0 for v in gaps):bad=True
    else:r["wait_ms"]=sum(gaps)
    if calls[0][1]=="list_pages":
        found=re.findall(r"(?m)^\s*(\d+):[^\r\n]*r1b-synthetic\.html[^\r\n]*$",calls[0][4])
        if len(found)==1:page=int(found[0])
    if bad or page is None or len(calls)!=1+len(groups) or any(c[1]!="evaluate_script" or c[2]!=page for c in calls[1:]):return r
    for c,g in zip(calls[1:],groups):
        if [j for j in range(8) if values[j] in c[4]]!=g:return r
        if verbose and any(notes[j] not in c[4] for j in g):return r
        if not verbose and any(notes[j] in c[4] for j in range(8)):return r
    if final_json(events)!={"fixture":"R1B_SYNTHETIC","values":values}:return r
    r["status"]="PASS";return r
browser=None
try:
    for p in ("p2-aisub","p2-sub-discovery"):sys.path.insert(0,str(root/"OwnerBridge/app/poc"/p))
    from owner_g2_support import preflight_antigravity,_session_settings,wait_observed_cli
    from agy_owner_warm_session import _page_argument
    cli=preflight_antigravity();ps=shutil.which("pwsh")
    chrome=pathlib.Path(os.environ["ProgramFiles"])/"Google/Chrome/Application/chrome.exe"
    if not ps or not chrome.is_file():raise ValueError("fixture dependencies")
    profile=run/"fixture-chrome";profile.mkdir()
    values=["V"+hashlib.sha256((nonce+str(i)).encode()).hexdigest()[:10].upper() for i in range(8)]
    notes=["".join(hashlib.sha256(("note"+str(i)+":"+str(j)).encode()).hexdigest()[:16] for j in range(32)) for i in range(8)]
    html='<html><head><title>R1B_SYNTHETIC</title></head><body>'+''.join('<section id="g'+str(i+1)+'"><span class="value">'+values[i]+'</span><span class="note">'+notes[i]+'</span></section>' for i in range(8))+'</body></html>'
    fixture=run/"r1b-synthetic.html";fixture.write_text(html,encoding="utf-8")
    browser=subprocess.Popen([str(chrome),"--headless=new","--remote-debugging-port=0","--remote-debugging-address=127.0.0.1","--user-data-dir="+str(profile),"--no-first-run","--no-default-browser-check","--disable-background-networking","--disable-extensions","--disable-sync",fixture.as_uri()],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    endpoint=profile/"DevToolsActivePort";port=None
    for _ in range(60):
        if browser.poll() is not None:break
        if endpoint.is_file():
            try:port=int(endpoint.read_text().splitlines()[0]);break
            except (ValueError,OSError,IndexError):pass
        time.sleep(.25)
    if not port or port in (9444,9555,9556) or browser.poll() is not None:raise ValueError("fixture browser")
    opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open("http://127.0.0.1:"+str(port)+"/json/list",timeout=5) as f:pages=json.load(f)
    pages=[p for p in pages if p.get("type")=="page"]
    if len(pages)!=1 or not pages[0].get("url","").endswith("/r1b-synthetic.html"):raise ValueError("fixture identity")
    status="BENCH_RUNNING"
    for label,trial,reduced,verbose in (("B",2,True,True),("A",2,False,True),("A",3,False,True),("B",3,True,True)):
        work=run/(label+str(trial));work.mkdir()
        settings=_session_settings(work,pathlib.Path.home(),browser_port=9556)
        mcp=work/".agents/mcp_config.json";config=json.loads(mcp.read_text(encoding="utf-8-sig"))
        args=config["mcpServers"]["ttv-browser"]["args"]
        if args.count("--browser-url=http://127.0.0.1:9556")!=1:raise ValueError("fixture config")
        config["mcpServers"]["ttv-browser"]["args"]=[("--browser-url=http://127.0.0.1:"+str(port)) if x=="--browser-url=http://127.0.0.1:9556" else x for x in args]
        dump(mcp,config)
        step=2 if reduced else 1;groups=[list(range(i,i+step)) for i in range(0,8,step)]
        fields="id, value, note" if verbose else "id, value"
        prompt=("Local synthetic fixture experiment. Use ONLY ttv-browser list_pages once then evaluate_script on that exact numeric pageId. Do not navigate, click, select, write, use other tools, access external pages or change anything. Fixture title R1B_SYNTHETIC, local file r1b-synthetic.html. It contains eight sections id g1..g8, each with span.value and span.note. Read these groups in this order, one sequential evaluate_script call per group, wait for the tool result before the next: "+json.dumps([[j+1 for j in g] for g in groups])+". Each call returns a JSON array of records with exactly these fields: "+fields+". id is section id, value is textContent of span.value; note is textContent of span.note when requested. Use compact JSON, no other fields. Do not inspect a section outside the current group. Return only JSON object with fixture R1B_SYNTHETIC and values array of all eight observed value strings in numeric section order. No prose.")
        ev,ts,ms,code=invoke(work,prompt,settings)
        r=blank(ms,code) if ev is None else score(ev,ts,groups,verbose,ms)
        r["case"]=label;r["trial"]=trial;rows.append(r);dump(run/"partial.json",rows);receipt()
    status="BENCH_COMPLETE"
    prompt=("You are Gemini 4 Neon Low. Review four additional local synthetic fixture runs together with the earlier A/B results. No tools, browser, shell, code changes or file access. A=8 reads verbose, B=4 reads verbose. Initial A1 wait_ms=35399, wall_ms=84644, output_bytes=5098; B1 wait_ms=23054, wall_ms=73135, output_bytes=4906. Both PASS. wait_ms is observed inter-tool gap total, not model-only latency. Two counterbalanced pairs in this follow-up; three observations per configuration including the initial result if all pass. Small sample, no production conclusion. Compare medians and paired consistency. Prior R1-B was 70198 ms, tool execution 5123 ms. Compare only PASS cells, check actual eval counts and payload bytes, distinguish measurement from inference, recommend a follow-up or no change. Do not extrapolate to production. Reply JSON exactly keys finding, recommendation, limitation, each ASCII string 30-550 characters, no links or private data. Measured rows: "+json.dumps(rows,separators=(",",":")))
    ev,ts,ms,code=invoke(run/"review",prompt);review_status=code
    if ev is not None:
        v=final_json(ev);has_tools=any(isinstance(e.get("step_update"),dict) and (e["step_update"].get("tool_name") or e["step_update"].get("tool_info")) for e in ev)
        if not has_tools and isinstance(v,dict) and set(v)=={"finding","recommendation","limitation"} and all(isinstance(x,str) and 30<=len(x)<=550 and re.fullmatch(r"[ -~]+",x) and not re.search(r"https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[@]",x) for x in v.values()):
            review=v;review_status="PASS"
        else:review_status="REPORT_INVALID"
except Exception as e:
    status="BENCH_PARTIAL" if rows else "BENCH_LOCAL_ERROR";error=type(e).__name__.upper()
finally:
    if browser is not None and browser.poll() is None:
        try:subprocess.run(["taskkill.exe","/PID",str(browser.pid),"/T","/F"],capture_output=True,timeout=10,check=False)
        except Exception:pass
    receipt()
print(status)
'@
& py -3 -I -B -c $py $root $run $spool $rq.nonce
if($LASTEXITCODE -ne 0){throw 'R1B_FIXTURE_LOCAL_FAILED'}
