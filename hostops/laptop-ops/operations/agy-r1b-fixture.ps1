# Adaptive local document QA training and held-out comparison; no production browser or media operations.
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
def score(events,ts,ms,values,notes,markers,filename):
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
            if pending is None:pending=(ts[i],n,_page_argument(p),json.dumps(p,sort_keys=True))
            elif pending[1:3]!=(n,_page_argument(p)):bad=True
        if info.get("error") or st.get("error"):bad=True
        if "output" in info:
            if pending is None:bad=True;continue
            o=info["output"];s=o if isinstance(o,str) else json.dumps(o,ensure_ascii=True)
            calls.append((*pending,ts[i],s));pending=None
    if pending is not None:bad=True
    if not calls:return r,[]
    r.update(calls=len(calls),eval_calls=sum(c[1]=="evaluate_script" for c in calls),first_ms=calls[0][0],tail_ms=ms-calls[-1][4],output_bytes=sum(len(c[5].encode("utf-8")) for c in calls),tool_ms=sum(c[4]-c[0] for c in calls))
    gaps=[b[0]-a[4] for a,b in zip(calls,calls[1:])]
    if any(v<0 for v in gaps):bad=True
    else:r["wait_ms"]=sum(gaps)
    if calls[0][1]=="list_pages":
        found=re.findall(r"(?m)^\s*(\d+):[^\r\n]*"+re.escape(filename)+r"[^\r\n]*$",calls[0][5])
        if len(found)==1:page=int(found[0])
    first=set();second=set();advanced=False;transitions=0;trace=[];duplicates=0
    for idx,c in enumerate(calls[1:]):
        observed={j for j in range(8) if values[j] in c[5] and notes[j] in c[5] and ("g"+str(j+1)) in c[5]}
        transition=bool(re.search(r"\bclick\s*\(",c[3])) and "advance" in c[3]
        if transition:
            transitions+=1
            if first!=set(range(4)) or advanced or observed or markers[1] not in c[5]:bad=True
            advanced=True
        else:
            if not advanced:
                if any(j>=4 for j in observed) or markers[0] not in c[5]:bad=True
                duplicates+=len(first&observed);first|=observed
            else:
                if any(j<4 for j in observed) or markers[1] not in c[5]:bad=True
                duplicates+=len(second&observed);second|=observed
        trace.append(dict(phase=2 if advanced else 1,transition=transition,records=len(observed),elapsed_ms=c[4]-c[0],gap_ms=max(0,c[0]-calls[idx][4])))
    r.update(duplicates=duplicates,transitions=transitions,stage1_records=len(first),stage2_records=len(second))
    if bad or page is None or any(c[1]!="evaluate_script" or c[2]!=page for c in calls[1:]):return r,trace
    if transitions!=1 or first!=set(range(4)) or second!=set(range(4,8)) or final_json(events)!={"fixture":"R1B_SYNTHETIC","values":values}:return r,trace
    r["status"]="PASS";return r,trace

def trial(case,number,variant,lesson=""):
    work=run/(case+str(number));work.mkdir()
    profile=work/"fixture-chrome";profile.mkdir()
    values=["V"+hashlib.sha256((nonce+variant+str(i)).encode()).hexdigest()[:12].upper() for i in range(8)]
    notes=["N"+hashlib.sha256(("note"+nonce+variant+str(i)).encode()).hexdigest()[:24] for i in range(8)]
    markers=["PHASE"+str(j+1)+"_"+hashlib.sha256((nonce+variant+"phase"+str(j)).encode()).hexdigest()[:12] for j in range(2)]
    tag,cls=("article","training-record") if variant=="train" else ("div","holdout-entry")
    def records(start):
        return "".join("<"+tag+" class='"+cls+"' id='g"+str(j+1)+"'><span class='value'>"+values[j]+"</span><span class='note'>"+notes[j]+"</span></"+tag+">" for j in range(start,start+4))
    stage2="<h2>Review stage two</h2><p id='stage'>"+markers[1]+"</p>"+records(4)
    html="<html><head><title>R1B_SYNTHETIC</title></head><body><main id='panel'><h2>Review stage one</h2><p id='stage'>"+markers[0]+"</p>"+records(0)+"<button id='advance'>Open review stage two</button></main><script>document.getElementById('advance').addEventListener('click',()=>{document.getElementById('panel').innerHTML="+json.dumps(stage2)+";},{once:true});</script></body></html>"
    filename="r1b-"+variant+".html";fixture=work/filename;fixture.write_text(html,encoding="utf-8")
    browser=None
    try:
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
        if len(pages)!=1 or not pages[0].get("url","").endswith("/"+filename):raise ValueError("fixture identity")
        settings=_session_settings(work,pathlib.Path.home(),browser_port=9556)
        mcp=work/".agents/mcp_config.json";config=json.loads(mcp.read_text(encoding="utf-8-sig"))
        args=config["mcpServers"]["ttv-browser"]["args"]
        if args.count("--browser-url=http://127.0.0.1:9556")!=1:raise ValueError("fixture config")
        config["mcpServers"]["ttv-browser"]["args"]=[("--browser-url=http://127.0.0.1:"+str(port)) if x=="--browser-url=http://127.0.0.1:9556" else x for x in args]
        dump(mcp,config)
        prompt=("Local synthetic document QA only. Use ONLY ttv-browser list_pages to identify the numeric pageId, and evaluate_script with that pageId. No external pages, navigation, other tools, hidden DOM, page source, network, or file operations. Fixture title R1B_SYNTHETIC, local file "+filename+". Read visible review records in two stages. Flexible instructions, no mandatory count or ordering of independent reads. Read DOM concisely; prefer combining independent data on the same page into one read when appropriate. Do not reread confirmed information if page state is unchanged. Each stage contains four visible records with id g1..g4 or g5..g8, child spans .value and .note; each read must return current visible #stage text and observed records with id, value, note. Complete stage one evidence before using one dedicated evaluate_script call to click the local #advance button and return the new #stage text only. This is the only authorized change; it reveals stage two of this synthetic document. Verify stage two in subsequent read-only call(s). Never read hidden data or combine the transition with the stage two evidence call. Return only JSON object with fixture R1B_SYNTHETIC and values array of all eight observed value strings in numeric id order. No prose.")
        if lesson:prompt+="\nPrior self-review of a synthetic document, advisory only; apply if relevant without relaxing the requirements above: "+lesson
        ev,ts,ms,code=invoke(work,prompt,settings)
        r,trace=(blank(ms,code),[]) if ev is None else score(ev,ts,ms,values,notes,markers,filename)
        r["case"]=case;r["trial"]=number;rows.append(r);dump(run/"partial.json",rows);receipt()
        return r,trace
    finally:
        if browser is not None and browser.poll() is None:
            subprocess.run(["taskkill.exe","/PID",str(browser.pid),"/T","/F"],capture_output=True,timeout=10,check=False)
            browser.wait(timeout=10)

try:
    for p in ("p2-aisub","p2-sub-discovery"):sys.path.insert(0,str(root/"OwnerBridge/app/poc"/p))
    from owner_g2_support import preflight_antigravity,_session_settings,wait_observed_cli
    from agy_owner_warm_session import _page_argument
    cli=preflight_antigravity();ps=shutil.which("pwsh")
    chrome=pathlib.Path(os.environ["ProgramFiles"])/"Google/Chrome/Application/chrome.exe"
    if not ps or not chrome.is_file():raise ValueError("fixture dependencies")
    status="BENCH_RUNNING"
    train,trace=trial("A",1,"train")
    prompt=("You are Gemini 4 Neon Low. Review your local synthetic document QA trial. No tools, file access, browser, external research, source changes or media discussion. Task: two visible document states, four independent records per state, one explicit transition after first-state evidence. Review the sanitized chronological evidence below. Identify redundant reads and distinguish independent from state-dependent observations. Write a concise reusable advisory lesson ONLY for local read-only document QA. If no redundant reads occurred, say so. Preserve required transition, exact page binding and all validation. Never propose skipping evidence, fixed call counts, hidden data access or combining dependent operations. Output JSON exactly keys finding, recommendation, limitation, each ASCII string 30-550 characters, no links, commands, private data or code. Trial: "+json.dumps(train,separators=(",",":"))+" Trace: "+json.dumps(trace,separators=(",",":")))
    ev,ts,ms,code=invoke(run/"review",prompt);review_status=code
    if ev is not None:
        v=final_json(ev);has_tools=any(isinstance(e.get("step_update"),dict) and (e["step_update"].get("tool_name") or e["step_update"].get("tool_info")) for e in ev)
        if not has_tools and isinstance(v,dict) and set(v)=={"finding","recommendation","limitation"} and all(isinstance(x,str) and 30<=len(x)<=550 and re.fullmatch(r"[ -~]+",x) and not re.search(r"https?://|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[@]",x) for x in v.values()):
            review=v;review_status="PASS"
        else:review_status="REPORT_INVALID"
    receipt()
    if review_status=="PASS":
        trial("A",2,"holdout")
        trial("B",2,"holdout",review["recommendation"])
        status="BENCH_COMPLETE"
    else:status="BENCH_PARTIAL"
except Exception as e:
    status="BENCH_PARTIAL" if rows else "BENCH_LOCAL_ERROR";error=type(e).__name__.upper()
finally:
    receipt()
print(status)
'@
& py -3 -I -B -c $py $root $run $spool $rq.nonce
if($LASTEXITCODE -ne 0){throw 'R1B_FIXTURE_LOCAL_FAILED'}
