Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-startup-profile-'+$rq.nonce)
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
    # Compare package launcher with exact local entry point, offline help only; no browser connection or install.
    npm=shutil.which("npm.cmd") or shutil.which("npm")
    node=shutil.which("node")
    adapter="UNOBSERVED"
    if npm and node:
        try:
            def shell(command):
                return subprocess.run([ps,"-NoProfile","-NonInteractive","-Command",command],cwd=run,env=env,capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=30)
            t=clock();p=shell("npm config get cache");mark("npm_cache_lookup_ms",t)
            cache_root=pathlib.Path(p.stdout.strip()) if p.returncode==0 and p.stdout.strip() else None
            candidates=[]
            if cache_root and cache_root.is_absolute() and (cache_root/"_npx").is_dir():
                for pkg in (cache_root/"_npx").glob("*/node_modules/chrome-devtools-mcp/package.json"):
                    try:
                        q=read(pkg)
                        if q.get("name")!="chrome-devtools-mcp" or q.get("version")!="1.14.0":continue
                        b=q.get("bin");b=b.get("chrome-devtools-mcp") if isinstance(b,dict) else b
                        if not isinstance(b,str):continue
                        entry=(pkg.parent/b).resolve()
                        if entry.is_relative_to(pkg.parent.resolve()) and entry.is_file():candidates.append(entry)
                    except (ValueError,OSError,TypeError):continue
            if len(candidates)==1:
                env["TTV_ADAPTER_ENTRY"]=str(candidates[0]);env["TTV_NODE"]=node
                t=clock();a=shell("npm exec --offline --yes --package=chrome-devtools-mcp@1.14.0 -- chrome-devtools-mcp --help");mark("adapter_package_help_ms",t)
                t=clock();b=shell("& $env:TTV_NODE $env:TTV_ADAPTER_ENTRY --help; exit $LASTEXITCODE");mark("adapter_direct_help_ms",t)
                adapter="HELP_PARITY" if a.returncode==b.returncode==0 and a.stdout.strip()==b.stdout.strip() and a.stdout.strip() else "HELP_UNVERIFIED"
            else:adapter="LOCAL_ENTRY_MISSING_OR_AMBIGUOUS"
        except (subprocess.TimeoutExpired,OSError,ValueError):adapter="PROBE_UNVERIFIED"
    # Synthetic stdio MCP server: timestamps allow actual startup/initialize/list/call separation.
    server=run/"fixture_mcp.py"
    server.write_text('''import sys,json,time,pathlib
p=pathlib.Path(__file__).with_name("fixture-events.jsonl")
def log(s):
    with p.open("a",encoding="utf-8") as f:f.write(json.dumps({"stage":s,"ns":time.time_ns()})+"\\n")
log("spawn")
for line in sys.stdin:
    try:
        q=json.loads(line);m=q.get("method");i=q.get("id");a=q.get("params") or {}
        if m=="initialize":
            log("initialize");r={"protocolVersion":a.get("protocolVersion","2024-11-05"),"capabilities":{"tools":{}},"serverInfo":{"name":"v3-fixture","version":"1.0"}}
        elif m=="tools/list":
            log("tools_list");r={"tools":[{"name":"read_fixture","description":"Return a synthetic measurement value","inputSchema":{"type":"object","properties":{},"additionalProperties":False}}]}
        elif m=="tools/call" and a.get("name")=="read_fixture":
            log("tools_call");r={"content":[{"type":"text","text":"FIXTURE_VALUE=42"}]}
        elif m=="ping":r={}
        elif i is None:continue
        else:
            print(json.dumps({"jsonrpc":"2.0","id":i,"error":{"code":-32601,"message":"Method not found"}}),flush=True);continue
        if i is not None:print(json.dumps({"jsonrpc":"2.0","id":i,"result":r}),flush=True)
    except Exception:continue
''',encoding="utf-8")
    compile(server.read_text(encoding="utf-8"),str(server),"exec")
    agents=run/".agents";agents.mkdir()
    write(agents/"mcp_config.json",{"mcpServers":{"v3-fixture":{"command":sys.executable,"args":["-I","-B",str(server)]}}})
    prompt=run/"fixture-prompt.txt"
    prompt.write_text("Use the v3-fixture read_fixture tool exactly once. Return its synthetic value verbatim. Do not use any other tool.",encoding="utf-8")
    env.update(TTV_AGY_MODEL=model,TTV_SESSION_SETTINGS=str(override),TTV_AGY_PROMPT=str(prompt))
    cmd="$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
    mark("pre_cli_total_ms",started)
    t=clock();wall=time.time_ns()
    init=first=last=final=None;answer="";tool_calls=tool_errors=0;other_tools=0
    with (run/"fixture-stderr.txt").open("w",encoding="utf-8") as err,(run/"fixture-stdout.jsonl").open("w",encoding="utf-8") as out:
        p=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=env,cwd=run,stdout=subprocess.PIPE,stderr=err,text=True,encoding="utf-8",errors="replace",bufsize=1)
        mark("popen_return_ms",t)
        for line in p.stdout:
            ms=round((clock()-t)/1e6);out.write(line);out.flush()
            try:e=json.loads(line)
            except ValueError:continue
            if not isinstance(e,dict):continue
            if e.get("event")=="init" and init is None:init=ms
            st=e.get("step_update") or {};info=st.get("tool_info") or {} if isinstance(st,dict) else {}
            if isinstance(st,dict) and st.get("tool_name"):
                if st["tool_name"]=="call_mcp_tool":
                    params=info.get("parameters") or {} if isinstance(info,dict) else {}
                    if isinstance(params,dict):
                        tn=params.get("ToolName")
                        if tn is not None and tn!="read_fixture":other_tools+=1
                    if first is None:first=ms
                    last=ms
                    if isinstance(info,dict) and "output" in info:tool_calls+=1
                    if isinstance(info,dict) and (info.get("error") or st.get("error")):tool_errors+=1
                else:other_tools+=1
            r=e.get("result")
            if e.get("event")=="result" and isinstance(r,dict) and isinstance(r.get("response"),str):answer=r["response"];final=ms
        rc=p.wait()
    mark("cli_total_ms",t)
    evfile=run/"fixture-events.jsonl"
    ev=[json.loads(l) for l in evfile.read_text(encoding="utf-8").splitlines()] if evfile.is_file() else []
    for name in ("spawn","initialize","tools_list","tools_call"):
        vals=[v["ns"] for v in ev if v.get("stage")==name]
        timings["fixture_"+name+"_ms"]=round((vals[0]-wall)/1e6) if vals else "UNOBSERVED"
    for k,v in (("cli_init_ms",init),("first_mcp_ms",first),("last_mcp_ms",last),("final_ms",final)):timings[k]=v if v is not None else "UNOBSERVED"
    unchanged=before==[digest(p) for p in paths]
    count=sum(v.get("stage")=="tools_call" for v in ev)
    ok=rc==0 and count==1 and tool_calls==1 and tool_errors==0 and other_tools==0 and "FIXTURE_VALUE=42" in answer and unchanged
    finish("FIXTURE_PASS" if ok else "FIXTURE_UNVERIFIED",{"agy_calls":1,"cache_hit":int(hit),"cache_parity":int(actual==expected),"changed_key_miss":int(miss),"adapter":adapter,"fixture_calls":count,"mcp_outputs":tool_calls,"mcp_errors":tool_errors,"other_tools":other_tools,"config_unchanged":int(unchanged),"exit_code":rc,"final_value_match":int("FIXTURE_VALUE=42" in answer)})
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
