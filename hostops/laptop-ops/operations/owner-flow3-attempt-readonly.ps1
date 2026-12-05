# Read only original Flow 3 attempt; no provider, browser or TV operation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,os,subprocess,time,threading,shutil
root,spool=map(pathlib.Path,sys.argv[1:3])
nonce=json.loads((spool/"Requests/request.json").read_text(encoding="utf-8-sig"))["nonce"]
MODEL="gemini-4-neon-low"
FIXTURE="import sys,json,time,pathlib\nlog=pathlib.Path(__file__).with_name(\"fixture-events.jsonl\")\ndef emit(x):\n    print(json.dumps(x,separators=(\",\",\":\")),flush=True)\ndef record(method,ok=True):\n    with log.open(\"a\",encoding=\"utf-8\") as f:f.write(json.dumps({\"method\":method,\"ok\":ok,\"ms\":time.monotonic_ns()//1000000})+\"\\n\")\nrecord(\"started\")\nfor line in sys.stdin:\n    try:\n        q=json.loads(line)\n        method=q.get(\"method\",\"\")\n        if \"id\" not in q:continue\n        rid=q[\"id\"];params=q.get(\"params\",{});ok=True\n        if method==\"initialize\":\n            v={\"protocolVersion\":params.get(\"protocolVersion\",\"2025-03-26\"),\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"af-r02-fixture\",\"version\":\"1.0.0\"}}\n        elif method==\"tools/list\":\n            v={\"tools\":[{\"name\":\"read_fixture\",\"description\":\"Read one status field on a synthetic local page; pageId must be an integer.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"pageId\":{\"type\":\"integer\"},\"field\":{\"type\":\"string\",\"enum\":[\"status\"]}},\"required\":[\"pageId\",\"field\"],\"additionalProperties\":False}}]}\n        elif method==\"tools/call\":\n            a=params.get(\"arguments\",{});ok=params.get(\"name\")==\"read_fixture\" and isinstance(a,dict) and type(a.get(\"pageId\")) is int and a.get(\"pageId\")==1 and a.get(\"field\")==\"status\"\n            v={\"content\":[{\"type\":\"text\",\"text\":\"AF_R02_FIXTURE_7C29\" if ok else \"Invalid fixture parameters\"}],\"isError\":not ok}\n        elif method==\"ping\":v={}\n        else:\n            record(\"other\",False);emit({\"jsonrpc\":\"2.0\",\"id\":rid,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}});continue\n        record(method,ok);emit({\"jsonrpc\":\"2.0\",\"id\":rid,\"result\":v})\n    except Exception:record(\"parse_error\",False)\n"
def main():
    base=root/"LaptopHostOps"/("af-r093-"+nonce)
    if base.exists():return "W_AF93_ALREADY_EXISTS"
    base.mkdir()
    sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-aisub"))
    from translator_gateway import preflight_antigravity
    cli=preflight_antigravity()
    ps=shutil.which("pwsh")
    if not ps:return "W_AF93_PWSH_MISSING"
    cfgpath=pathlib.Path.home()/".gemini/antigravity-cli/settings.json"
    cfg=json.loads(cfgpath.read_text(encoding="utf-8-sig")) if cfgpath.is_file() else {}
    if not isinstance(cfg,dict):return "W_AF93_CONFIG_INVALID"
    cfg.pop("agentMode",None)
    perms=cfg.setdefault("permissions",{})
    if not isinstance(perms,dict):return "W_AF93_CONFIG_INVALID"
    for k in ("allow","ask","deny"):
        if not isinstance(perms.setdefault(k,[]),list):return "W_AF93_CONFIG_INVALID"
    if any(isinstance(x,str) and (x=="mcp(*)" or x.startswith("mcp(af-r02")) for k in ("ask","deny") for x in perms[k]):
        return "W_AF93_EXISTING_RESTRICTION"
    grant="mcp(af-r02/read_fixture)"
    if grant not in perms["allow"]:perms["allow"].append(grant)
    report={"schema":"TTV-AF93-AB-V1","model":MODEL,"arms":[]}
    for use_tool in (False,True):
        arm=base/("B" if use_tool else "A");arm.mkdir()
        server=arm/"fixture.py";server.write_text(FIXTURE,encoding="utf-8")
        agents=arm/".agents";agents.mkdir()
        (agents/"mcp_config.json").write_text(json.dumps({"mcpServers":{"af-r02":{"command":sys.executable,"args":["-I","-B",str(server)]}}}),encoding="utf-8")
        settings=arm/"session-settings.json";settings.write_text(json.dumps(cfg,ensure_ascii=False),encoding="utf-8")
        prompt=("This is a neutral synthetic local fixture. Call only af-r02 read_fixture once with pageId integer 1 and field status. Return the exact status text from its response, without commentary. No other tools, web, shell, or file reads." if use_tool else "This is a neutral synthetic local fixture. Return exactly AF_R02_FIXTURE_7C29 without commentary. Do not call any tools, web, shell, or file reads.")
        (arm/"prompt.txt").write_text(prompt,encoding="utf-8")
        env=dict(os.environ)
        for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
        env.update(TTV_AGY_CLI=str(cli),TTV_AGY_MODEL=MODEL,TTV_AGY_PROMPT=str(arm/"prompt.txt"),TTV_SESSION_SETTINGS=str(settings))
        cmd="$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json --print-timeout 100s -p $p; exit $LASTEXITCODE"
        events=[];errors=[];timed=False
        start=time.monotonic_ns()//1000000
        with (arm/"agy-stderr.txt").open("wb") as err:
            proc=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],cwd=arm,env=env,stdout=subprocess.PIPE,stderr=err)
            def collect():
                try:
                    with (arm/"agy-stdout.jsonl").open("wb") as raw,(arm/"arrival.jsonl").open("w",encoding="utf-8") as clock:
                        for i,line in enumerate(proc.stdout,1):
                            ms=time.monotonic_ns()//1000000-start
                            raw.write(line);clock.write(json.dumps({"record":i,"arrival_ms":ms})+"\n")
                            try:
                                q=json.loads(line.decode("utf-8-sig"))
                                if isinstance(q,dict):events.append((ms,q))
                                else:errors.append("record")
                            except (ValueError,UnicodeError):errors.append("parse")
                except OSError:errors.append("reader")
            thread=threading.Thread(target=collect,daemon=True);thread.start()
            try:rc=proc.wait(timeout=120)
            except subprocess.TimeoutExpired:
                timed=True
                subprocess.run(["taskkill.exe","/PID",str(proc.pid),"/T","/F"],capture_output=True,timeout=10)
                rc=proc.wait(timeout=10)
            thread.join(timeout=5)
        elapsed=time.monotonic_ns()//1000000-start
        server_events=[]
        f=arm/"fixture-events.jsonl"
        if f.is_file():
            server_events=[json.loads(line) for line in f.read_text(encoding="utf-8").splitlines()]
        methods=[x.get("method") for x in server_events]
        calls=[x for x in server_events if x.get("method")=="tools/call"]
        def first(method):
            return next((x["ms"]-start for x in server_events if x.get("method")==method),"X")
        first_tool="X";result_ms="X";final=False;tool_errors=0;other_tools=0;tool_records=0
        for ms,obj in events:
            step=obj.get("step_update") or {}
            info=step.get("tool_info") or {} if isinstance(step,dict) else {}
            if isinstance(info,dict) and info:
                tool_records+=1
                if first_tool=="X":first_tool=ms
                if info.get("error") or step.get("error"):tool_errors+=1
                n=step.get("tool_name")
                params=info.get("parameters") or {}
                if n not in ("call_mcp_tool","read_fixture","mcp_af-r02_read_fixture","mcp_af_r02_read_fixture"):other_tools+=1
                elif isinstance(params,dict) and params.get("ToolName") not in (None,"read_fixture"):other_tools+=1
            if obj.get("event")=="result":
                result_ms=ms
                x=obj.get("result") or {}
                response=x.get("response","") if isinstance(x,dict) else ""
                final=isinstance(response,str) and response.strip()=="AF_R02_FIXTURE_7C29"
        expected=int(use_tool)
        valid=not timed and not thread.is_alive() and rc==0 and not errors and not tool_errors and not other_tools and final and len(calls)==expected and all(x.get("ok") is True for x in calls) and (not use_tool or methods.count("initialize")==1 and methods.count("tools/list")==1) and not any(m in ("other","parse_error") for m in methods)
        # Fixed numeric fields; no raw logs or private paths exported.
        row=[elapsed,events[0][0] if events else "X",first("started"),first("initialize"),first("tools/list"),first("tools/call"),first_tool,result_ms,methods.count("initialize"),methods.count("tools/list"),len(calls),sum(x.get("ok") is True for x in calls),len(events),len(errors),tool_errors,other_tools,int(final),int(timed),int(valid),tool_records,max(0,rc),int(thread.is_alive()),0,0]
        report["arms"].append(row)
        (base/"summary.json").write_text(json.dumps(report,separators=(",",":")),encoding="utf-8")
        if not valid:
            # Keep completed measurement; never retry or execute the other arm after failure.
            if not use_tool:report["arms"].append(["X"]*24)
            break
    return "W_AF8_COMPLETE|"+"|".join("_".join(map(str,row)) for row in report["arms"])
try:print(main())
except Exception:print("W_AF93_LOCAL_ERROR")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='W_READ_UNAVAILABLE'
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1){
    $parts=([string]$lines[0]).Split('|')
    if($parts.Count -eq 3 -and $parts[0] -ceq 'W_AF8_COMPLETE' -and $parts[1] -cmatch '^[0-9X]{1,10}(_[0-9X]{1,10}){23}$' -and $parts[2] -cmatch '^[0-9X]{1,10}(_[0-9X]{1,10}){23}$'){
        $code=$parts[0];$doc.reason=$code;$doc.metrics=$parts[1];$doc.binding=$parts[2]
    }elseif($parts.Count -eq 1 -and $parts[0] -cmatch '^W_[A-Z0-9_]{3,86}$'){$code=$parts[0];$doc.reason=$code}
}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
