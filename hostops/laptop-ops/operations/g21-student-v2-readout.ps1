Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-agy-musk-fixture-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,os,json,re,hashlib,subprocess,shutil,time,statistics,copy
root,spool,run=map(pathlib.Path,sys.argv[1:4])
nonce=sys.argv[4]
clock=time.perf_counter_ns
started=clock()
timings={}; marks={}
def mark(name,t):timings[name]=round((clock()-t)/1e6)
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def digest(p):return hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else "MISSING"
def write(p,v):p.write_text(json.dumps(v,ensure_ascii=True,sort_keys=True),encoding="utf-8")
def finish(status,extra):
    lines=[f"G21_FULL_R1_SUMMARY=STATUS:{status},FIXTURE:LOCAL_SYNTHETIC,AGY_CALLS:{extra.pop('agy_calls',0)},PRODUCTION_CHANGED:0"]
    vals={**timings,**extra}
    for i,(k,v) in enumerate(vals.items(),1):
        val=str(v).upper()
        if not re.fullmatch("[A-Z0-9_+-]{1,90}",val):val="UNOBSERVED"
        lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{val}")
    write(run/"V3_PROFILE_RESULT.json",{"status":status,"measurements":vals})
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    print("G21_V3_PROFILE_"+status)
STATIC_FIELDS=("label","unit","category")
DYNAMIC_FIELDS=("value","available","revision")
def fixture(revision,session="fixture-session",schema=1):
    return {"session":session,"schema":schema,"revision":revision,
            "records":[{"id":f"item-{i:02d}","label":f"Sample {i}","unit":"points",
                        "category":"synthetic","value":i+revision,"available":(i+revision)%3!=0,
                        "revision":revision} for i in range(1,13)]}
class Reader:
    def __init__(self,path):
        self.path=path;self.reads=0
    def read(self):
        self.reads+=1
        return json.loads(self.path.read_text(encoding="utf-8"))
def checked(doc,session,revision):
    if not isinstance(doc,dict) or doc.get("session")!=session or doc.get("revision")!=revision:
        return "SESSION_OR_REVISION_MISMATCH"
    if doc.get("schema")!=1:return "SCHEMA_UNSUPPORTED"
    if not isinstance(doc.get("records"),list) or not doc["records"]:return "MISSING_RECORDS"
    seen=set()
    for row in doc["records"]:
        if not isinstance(row,dict) or not isinstance(row.get("id"),str) or not row["id"] or row["id"] in seen:return "IDENTITY_INVALID"
        seen.add(row["id"])
        if any(not isinstance(row.get(k),str) or not row[k] for k in STATIC_FIELDS):return "STATIC_FIELD_UNKNOWN"
        if type(row.get("value")) is not int or type(row.get("available")) is not bool or type(row.get("revision")) is not int:return "DYNAMIC_FIELD_UNKNOWN"
        if row["revision"]!=revision:return "STALE_RECORD"
    return "READY"
def project(doc):
    return [{"id":r["id"],**{k:r[k] for k in STATIC_FIELDS+DYNAMIC_FIELDS}} for r in doc["records"]]
def deterministic(reader,session,revision):
    doc=reader.read()
    status=checked(doc,session,revision)
    return {"status":status,"records":project(doc) if status=="READY" else []}
def reference(reader,session,revision):
    doc=reader.read()
    status=checked(doc,session,revision)
    if status!="READY":return {"status":status,"records":[]}
    ids=[r["id"] for r in doc["records"]]
    rows={i:{"id":i} for i in ids}
    # Deliberately repeated reference fixture reads of independent field groups.
    # This is not a replay or measurement of actual browser tool calls.
    for fields in (STATIC_FIELDS,DYNAMIC_FIELDS):
        fresh=reader.read()
        status=checked(fresh,session,revision)
        if status!="READY":return {"status":status,"records":[]}
        if [r["id"] for r in fresh["records"]]!=ids:return {"status":"IDENTITY_CHANGED","records":[]}
        for r in fresh["records"]:
            rows[r["id"]].update({k:r[k] for k in fields})
    return {"status":"READY","records":list(rows.values())}
# V3.4 extends only the synthetic V3.3 producer. No external catalog or source.
import hashlib,os
SCHEMA="V34_SYNTHETIC_REPORT_V1"
def encode_report(result,session,revision):
    if result["status"]!="READY" and result["records"]:raise ValueError("NONREADY_RECORDS")
    rows=sorted(result["records"],key=lambda r:r["id"])
    return (json.dumps({"schema":SCHEMA,"session":session,"revision":revision,
                        "status":result["status"],"records":rows},
                       ensure_ascii=False,sort_keys=True,separators=(",",":"),allow_nan=False)+"\n").encode("utf-8")
def consume(data,session,revision):
    doc=json.loads(data)
    if doc.get("schema")!=SCHEMA or doc.get("session")!=session or doc.get("revision")!=revision:
        raise ValueError("REPORT_BIND_MISMATCH")
    if doc.get("status")=="READY":
        if checked({**doc,"schema":1},session,revision)!="READY":raise ValueError("REPORT_RECORDS_INVALID")
    elif doc.get("records")!=[]:raise ValueError("NONREADY_RECORDS")
    return doc
def publish(path,data):
    tmp=path.with_suffix(".tmp")
    with tmp.open("xb") as f:
        f.write(data);f.flush();os.fsync(f.fileno())
    os.replace(tmp,path)

def main():
    owner=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
    sys.path.insert(0,str(owner/"app/poc/p2-aisub"))
    t=clock()
    from translator_gateway import preflight_antigravity,_validated_antigravity_alias
    cli=pathlib.Path(preflight_antigravity())
    model=_validated_antigravity_alias("gemini-4-hydrogen-low","low")
    mark("preflight_ms",t)
    ps=shutil.which("pwsh")
    if not ps or not cli.is_file() or model!="gemini-4-hydrogen-low":return finish("PREFLIGHT_UNVERIFIED",{})
    env=dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
    env["TTV_AGY_CLI"]=str(cli)
    def cli_probe(flag):
        cmd="& $env:TTV_AGY_CLI "+flag+"; exit $LASTEXITCODE"
        return subprocess.run([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=env,cwd=run,capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=30)
    t=clock();version=cli_probe("--version");mark("version_probe_ms",t)
    t=clock();helpres=cli_probe("--help");mark("help_uncached_ms",t)
    helptext=helpres.stdout+"\n"+helpres.stderr
    if version.returncode!=0 or helpres.returncode!=0 or not re.search(r"(?m)^\s*--?settings(?:[ =\t]|$)",helptext):return finish("CLI_CAPABILITY_UNVERIFIED",{})
    home=pathlib.Path.home()
    paths=[home/".gemini"/"antigravity-cli"/"settings.json",home/".gemini"/"config"/"config.json",home/".gemini"/"config"/"mcp_config.json"]
    before=[digest(p) for p in paths]
    t=clock()
    key=hashlib.sha256(json.dumps([str(cli),digest(cli),version.stdout.strip(),before],sort_keys=True).encode()).hexdigest()
    cache=run/"static-config-cache.json"
    cfg=read(paths[0]) if paths[0].is_file() else {}
    if not isinstance(cfg,dict):return finish("CONFIG_UNKNOWN",{})
    global_servers=read(paths[2]).get("mcpServers",{}) if paths[2].is_file() else {}
    if not isinstance(global_servers,dict) or "v3-fixture" in global_servers:return finish("GLOBAL_MCP_SCHEMA_OR_CONFLICT",{})
    timings["global_mcp_count"]=len(global_servers)
    # Preserve the existing global configuration; restrict this synthetic run to its single fixture tool.
    if any(not isinstance(k,str) or not re.fullmatch(r"[A-Za-z0-9_-]+",k) for k in global_servers):return finish("GLOBAL_MCP_NAME_UNVERIFIED",{})
    # Preserve explicit denies/asks; never modify the installed configuration.
    def render(source,work):
        obj=copy.deepcopy(source)
        perms=obj.setdefault("permissions",{})
        if not isinstance(perms,dict):raise ValueError("PERMISSIONS")
        for k in ("allow","deny","ask"):
            vals=perms.get(k,[])
            if not isinstance(vals,list):raise ValueError("PERMISSIONS")
            for i,v in enumerate(vals):
                if isinstance(v,str) and re.fullmatch(r"(?:read_file|write_file)\(\.git[/\\]aios[/\\]?\)",v):
                    vals[i]=v[:v.index("(")+1]+(work/".git"/"aios").as_posix()+")"
        if any(isinstance(v,str) and (v=="mcp(*)" or v.startswith("mcp(v3-fixture")) for k in ("deny","ask") for v in perms.get(k,[])):raise ValueError("EXISTING_RESTRICTION")
        allow=perms.setdefault("allow",[])
        if "mcp(v3-fixture/read_fixture)" not in allow:allow.append("mcp(v3-fixture/read_fixture)")
        deny=perms.setdefault("deny",[])
        for name in global_servers:
            rule="mcp("+name+"/*)"
            if rule not in deny:deny.append(rule)
        obj.pop("agentMode",None)
        return obj
    expected=render(cfg,run)
    write(cache,{"key":key,"template":cfg,"settings_supported":True})
    mark("cache_build_ms",t)
    t=clock();cached=read(cache)
    hit=cached.get("key")==key and cached.get("settings_supported") is True
    actual=render(cached["template"],run) if hit else None
    mark("cache_hit_render_ms",t)
    miss=hashlib.sha256((key+"changed").encode()).hexdigest()!=cached.get("key")
    if not hit or expected!=actual or not miss:return finish("CACHE_PARITY_FAIL",{})
    override=run/"session-settings.json";write(override,actual)
    # Musk (2026) is a query label only, not a claim about an actual release.
    doc=fixture(1,session="musk-2026-synthetic")
    doc["query"]={"title":"Musk","year":2026,"synthetic":True}
    for i,row in enumerate(doc["records"],1):row["label"]="Synthetic sample "+str(i)
    expected_report=encode_report({"status":"READY","records":project(doc)},doc["session"],1)
    server_source=r'''import sys,json,pathlib
base=pathlib.Path(__file__).parent
doc=json.loads((base/"fixture.json").read_text(encoding="utf-8"))
def log(group):
    with (base/"calls.jsonl").open("a",encoding="utf-8") as f:f.write(json.dumps({"group":group})+"\n")
for line in sys.stdin:
    q={}
    try:
        q=json.loads(line);m=q.get("method");i=q.get("id");a=q.get("params") or {}
        if m=="initialize":
            r={"protocolVersion":a.get("protocolVersion","2024-11-05"),"capabilities":{"tools":{}},"serverInfo":{"name":"v3-fixture","version":"1.0"}}
        elif m=="tools/list":
            r={"tools":[{"name":"read_fixture","description":"Read synthetic catalog only, by group","inputSchema":{"type":"object","properties":{"group":{"type":"string","enum":["identity","static","dynamic","all"]}},"required":["group"],"additionalProperties":False}}]}
        elif m=="tools/call" and a.get("name")=="read_fixture":
            group=(a.get("arguments") or {}).get("group");log(group)
            if group=="all":
                result=doc
                (base/"captured-snapshot.json").write_text(json.dumps(doc,ensure_ascii=False),encoding="utf-8")
            elif group=="identity":
                result={k:doc[k] for k in ("session","schema","revision","query")};result["ids"]=[v["id"] for v in doc["records"]]
            elif group in ("static","dynamic"):
                fields=("label","unit","category") if group=="static" else ("value","available","revision")
                result=[{"id":v["id"],**{k:v[k] for k in fields}} for v in doc["records"]]
            else:raise ValueError("GROUP")
            r={"content":[{"type":"text","text":json.dumps(result,ensure_ascii=False)}]}
        elif m=="ping":r={}
        elif i is None:continue
        else:
            print(json.dumps({"jsonrpc":"2.0","id":i,"error":{"code":-32601,"message":"Method not found"}}),flush=True);continue
        if i is not None:print(json.dumps({"jsonrpc":"2.0","id":i,"result":r}),flush=True)
    except Exception:
        if isinstance(q,dict) and q.get("id") is not None:print(json.dumps({"jsonrpc":"2.0","id":q["id"],"error":{"code":-32602,"message":"Invalid fixture request"}}),flush=True)
'''
    compile(server_source,"fixture_mcp.py","exec")
    prompts={
      "A":"Synthetic fixture benchmark for query Musk (2026), not real film data. Use only v3-fixture/read_fixture. Call exactly once for each group in order: identity, static, dynamic. Join the records by id and return only one JSON object containing schema=V34_SYNTHETIC_REPORT_V1, session and revision from identity, status=READY, records with id,label,unit,category,value,available,revision. Preserve all rows and exact field values. No browsing, other tools or file writes.",
      "B":"Synthetic fixture benchmark for query Musk (2026), not real film data. Use only v3-fixture/read_fixture exactly once with group=all. Return only SNAPSHOT_RECEIVED after receiving the snapshot. Python will process and serialize it. No browsing, other tools or file writes."
    }
    def run_arm(arm):
        work=run/arm;work.mkdir()
        write(work/"fixture.json",doc)
        server=work/"fixture_mcp.py";server.write_text(server_source,encoding="utf-8")
        agents=work/".agents";agents.mkdir()
        write(agents/"mcp_config.json",{"mcpServers":{"v3-fixture":{"command":sys.executable,"args":["-I","-B",str(server)]}}})
        settings=work/"session-settings.json";write(settings,render(cfg,work))
        prompt=work/"fixture-prompt.txt";prompt.write_text(prompts[arm],encoding="utf-8")
        session_env=dict(env,TTV_AGY_MODEL=model,TTV_SESSION_SETTINGS=str(settings),TTV_AGY_PROMPT=str(prompt))
        cmd="$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
        t=clock()
        first=last=final=None;answer="";outputs=errors=other=0
        with (work/"agy-stderr.txt").open("w",encoding="utf-8") as err,(work/"agy-stdout.jsonl").open("w",encoding="utf-8") as out:
            proc=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=session_env,cwd=work,stdout=subprocess.PIPE,stderr=err,text=True,encoding="utf-8",errors="replace",bufsize=1)
            for line in proc.stdout:
                ms=round((clock()-t)/1e6);out.write(line);out.flush()
                try:e=json.loads(line)
                except ValueError:continue
                if not isinstance(e,dict):continue
                st=e.get("step_update") or {}
                if isinstance(st,dict) and st.get("tool_name"):
                    if st["tool_name"]=="call_mcp_tool":
                        if first is None:first=ms
                        last=ms
                        info=st.get("tool_info") or {}
                        if isinstance(info,dict):
                            params=info.get("parameters") or {}
                            if isinstance(params,dict) and params.get("ToolName") not in (None,"read_fixture"):other+=1
                            if "output" in info:outputs+=1
                            if info.get("error") or st.get("error"):errors+=1
                    else:other+=1
                r=e.get("result")
                if e.get("event")=="result" and isinstance(r,dict) and isinstance(r.get("response"),str):answer=r["response"];final=ms
            rc=proc.wait()
        cli_ms=round((clock()-t)/1e6)
        calls_path=work/"calls.jsonl"
        groups=[json.loads(l).get("group") for l in calls_path.read_text(encoding="utf-8").splitlines()] if calls_path.is_file() else []
        report_ok=False;local_us=0
        try:
            local_start=clock()
            if arm=="A":
                payload=answer.strip()
                fence=chr(96)*3
                if payload.startswith(fence):
                    ls=payload.splitlines()
                    if ls[-1].strip()!=fence:raise ValueError("FENCE")
                    payload="\n".join(ls[1:-1])
                received=json.loads(payload)
                consume(payload.encode("utf-8"),doc["session"],1)
                data=encode_report({"status":received["status"],"records":received["records"]},doc["session"],1)
                expected_groups=["identity","static","dynamic"]
            else:
                if answer.strip()!="SNAPSHOT_RECEIVED":raise ValueError("ACK")
                reader=Reader(work/"captured-snapshot.json")
                result=deterministic(reader,doc["session"],1)
                data=encode_report(result,doc["session"],1)
                expected_groups=["all"]
                if reader.reads!=1:raise ValueError("READ_COUNT")
            publish(work/"report.json",data)
            consume((work/"report.json").read_bytes(),doc["session"],1)
            report_ok=data==expected_report and groups==expected_groups and outputs==len(expected_groups)
            local_us=round((clock()-local_start)/1000)
        except (ValueError,KeyError,TypeError,OSError,AttributeError):
            report_ok=False
        (work/"model-report.txt").write_text(answer,encoding="utf-8")
        return {"cli_ms":cli_ms,"first_ms":first,"last_ms":last,"final_ms":final,"local_us":local_us,"total_ms":round((clock()-t)/1e6),"calls":len(groups),"outputs":outputs,"errors":errors,"other":other,"exit":rc,"parity":int(report_ok),"pass":int(rc==0 and report_ok and errors==0 and other==0)}
    a=run_arm("A")
    if a["other"] or a["exit"]!=0:
        return finish("REFERENCE_UNVERIFIED",{"agy_calls":1,**{"a_"+k:v if v is not None else "UNOBSERVED" for k,v in a.items()}})
    b=run_arm("B")
    unchanged=before==[digest(p) for p in paths]
    status="AGY_FIXTURE_PASS" if a["pass"] and b["pass"] and unchanged else "AGY_FIXTURE_UNVERIFIED"
    finish(status,{"agy_calls":2,"config_unchanged":int(unchanged),**{"a_"+k:v if v is not None else "UNOBSERVED" for k,v in a.items()},**{"b_"+k:v if v is not None else "UNOBSERVED" for k,v in b.items()}})
try:main()
except Exception as e:
    (run/"profile-error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    finish("LOCAL_ERROR",{"error_kind":type(e).__name__})
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
