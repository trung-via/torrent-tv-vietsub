# AF-R03 isolated synthetic MCP fixture; no production browser, media or TV.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re,hashlib
root,spool=map(pathlib.Path,sys.argv[1:3])
request_id=None
base=root/"LaptopHostOps"
run=None
out=dict(state="UNVERIFIED",stage="UNVERIFIED",selection="UNVERIFIED",site="UNVERIFIED",memory_input="UNVERIFIED",memory_update="UNVERIFIED",memory_binding="UNVERIFIED",prompt_binding="UNVERIFIED",model="UNVERIFIED",trace_records=-1,tool_records=-1,tool_calls=-1,eval_calls=-1,elapsed_ms=-1,input_revision=-1,current_revision=-1,output_revision=-1,resolution=-1,size_mb=-1,seeds=-1,matrix_entries=-1,matrix_changed=-1,terminal_records=-1,errors=-1,non_tool_records=-1,last_tool_record=-1,last_output_record=-1,stdout_bytes=-1,stderr_bytes=-1,challenge="UNVERIFIED",last_tool="UNVERIFIED",last_event="UNVERIFIED",last_step="UNVERIFIED",tool_sequence="UNVERIFIED",stderr_class="UNVERIFIED",last_tool_state="UNVERIFIED",tool_phases="UNVERIFIED",output_records=-1,eval_output_records=-1,request_only_records=-1,last_output_chars=-1,title_outputs=-1,metadata_outputs=-1,empty_outputs=-1,prompt_chars=-1,prior_prompt_chars=-1,time_fields=-1,original_binding="UNVERIFIED",learning_shape="UNVERIFIED",learning_reuse="UNVERIFIED",learning_omit_or_merge="UNVERIFIED",learning_matrix="UNVERIFIED",learning_uncertainties="UNVERIFIED",fault_tool="UNVERIFIED",fault_class="UNVERIFIED",original_keys=-1,learning_sections=-1,recognized_faults=-1,fault_record=-1,bluray_marker_outputs=-1,hc_marker_outputs=-1,spanish_marker_outputs=-1,large_size_marker_outputs=-1)
FIXTURE="import sys,json,time,pathlib\nlog=pathlib.Path(__file__).with_name(\"fixture-events.jsonl\")\nfields={\"status\":\"READY_7C29\",\"label\":\"BLUE_6F18\",\"count\":\"42_A93D\"}\ndef emit(x):\n    print(json.dumps(x,separators=(\",\",\":\")),flush=True)\ndef record(method,ok=True,field=None,size=0,duration=0):\n    with log.open(\"a\",encoding=\"utf-8\") as f:f.write(json.dumps({\"method\":method,\"ok\":ok,\"field\":field,\"bytes\":size,\"exec_us\":duration,\"ms\":time.monotonic_ns()//1000000})+\"\\n\")\nrecord(\"started\")\nfor line in sys.stdin:\n    try:\n        q=json.loads(line)\n        method=q.get(\"method\",\"\")\n        if \"id\" not in q:continue\n        rid=q[\"id\"];params=q.get(\"params\",{});ok=True;field=None;size=0;duration=0\n        if method==\"initialize\":\n            v={\"protocolVersion\":params.get(\"protocolVersion\",\"2025-03-26\"),\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"af-r03-fixture\",\"version\":\"1.0.0\"}}\n        elif method==\"tools/list\":\n            v={\"tools\":[{\"name\":\"read_fixture\",\"description\":\"Read independent fields of a synthetic local record; all returns the same three fields together.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"pageId\":{\"type\":\"integer\"},\"field\":{\"type\":\"string\",\"enum\":[\"status\",\"label\",\"count\",\"all\"]}},\"required\":[\"pageId\",\"field\"],\"additionalProperties\":False}}]}\n        elif method==\"tools/call\":\n            start=time.monotonic_ns()\n            a=params.get(\"arguments\",{});field=a.get(\"field\") if isinstance(a,dict) else None\n            ok=params.get(\"name\")==\"read_fixture\" and isinstance(a,dict) and type(a.get(\"pageId\")) is int and a.get(\"pageId\")==1 and isinstance(field,str) and field in (\"status\",\"label\",\"count\",\"all\")\n            payload=json.dumps(fields if field==\"all\" else {field:fields[field]},separators=(\",\",\":\")) if ok else \"Invalid fixture parameters\"\n            size=len(payload.encode(\"utf-8\"));duration=(time.monotonic_ns()-start)//1000\n            v={\"content\":[{\"type\":\"text\",\"text\":payload}],\"isError\":not ok}\n        elif method==\"ping\":v={}\n        else:\n            record(\"other\",False);emit({\"jsonrpc\":\"2.0\",\"id\":rid,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}});continue\n        record(method,ok,field if ok else None,size,duration);emit({\"jsonrpc\":\"2.0\",\"id\":rid,\"result\":v})\n    except Exception:record(\"parse_error\",False)\n"
import os,subprocess,time,threading,shutil
root=pathlib.Path(sys.argv[1])
spool=pathlib.Path(sys.argv[2])
request=json.loads((spool/"Requests/request.json").read_text(encoding="utf-8-sig"))
nonce=request["nonce"]
out["metadata_json"]="{}"
MODEL="gemini-4-neon-low"
def main():
    base=root/"LaptopHostOps"/("af-r03-"+nonce)
    if base.exists():out["state"]="FIXTURE_ALREADY_EXISTS";return
    base.mkdir()
    sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-aisub"))
    from translator_gateway import preflight_antigravity
    cli=preflight_antigravity()
    ps=shutil.which("pwsh")
    if not ps:out["state"]="POWERSHELL_UNAVAILABLE";return
    cfgpath=pathlib.Path.home()/".gemini/antigravity-cli/settings.json"
    cfg=json.loads(cfgpath.read_text(encoding="utf-8-sig")) if cfgpath.is_file() else {}
    if not isinstance(cfg,dict):out["state"]="CONFIG_INVALID";return
    cfg.pop("agentMode",None)
    perms=cfg.setdefault("permissions",{})
    if not isinstance(perms,dict):out["state"]="CONFIG_INVALID";return
    for k in ("allow","ask","deny"):
        if not isinstance(perms.setdefault(k,[]),list):out["state"]="CONFIG_INVALID";return
    if any(isinstance(x,str) and (x=="mcp(*)" or x.startswith("mcp(af-r03")) for k in ("ask","deny") for x in perms[k]):
        out["state"]="EXISTING_FIXTURE_RESTRICTION";return
    grant="mcp(af-r03/read_fixture)"
    if grant not in perms["allow"]:perms["allow"].append(grant)
    common="Neutral synthetic local record. Read status, label and count using only af-r03 read_fixture, pageId integer 1. Return a single JSON object with status, label, count and exact values from the tool. No other tools, web, shell, or file reads."
    report={"fixture":"SYNTHETIC_INDEPENDENT_READS","model":MODEL,"arms":[],"same_schema":True,"same_eager_setting":True,"chrome_touched":False,"order":"BATCH_THEN_SERIAL"}
    for batch in (True,False):
        arm=base/("batch" if batch else "serial")
        prompt=common+(" Call once with field all." if batch else " Call separately for each field status, label, count, never field all.")
        arm.mkdir()
        server=arm/"fixture.py"
        server.write_text(FIXTURE,encoding="utf-8")
        agents=arm/".agents";agents.mkdir()
        config={"command":sys.executable,"args":["-I","-B",str(server)]}
        # Both arms keep the default MCP loading configuration.
        (agents/"mcp_config.json").write_text(json.dumps({"mcpServers":{"af-r03":config}},ensure_ascii=False),encoding="utf-8")
        settings=arm/"session-settings.json"
        settings.write_text(json.dumps(cfg,ensure_ascii=False),encoding="utf-8")
        (arm/"prompt.txt").write_text(prompt,encoding="utf-8")
        env=dict(os.environ)
        for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
        env.update(TTV_AGY_CLI=str(cli),TTV_AGY_MODEL=MODEL,TTV_AGY_PROMPT=str(arm/"prompt.txt"),TTV_SESSION_SETTINGS=str(settings))
        cmd="$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json --print-timeout 150s -p $p; exit $LASTEXITCODE"
        events=[];errors=[]
        start=time.monotonic_ns()//1000000
        with (arm/"agy-stderr.txt").open("wb") as err:
            proc=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],cwd=arm,env=env,stdout=subprocess.PIPE,stderr=err)
            def collect():
                try:
                    with (arm/"agy-stdout.jsonl").open("wb") as raw, (arm/"arrival.jsonl").open("w",encoding="utf-8") as clock:
                        for i,line in enumerate(proc.stdout,1):
                            ms=time.monotonic_ns()//1000000-start
                            raw.write(line)
                            clock.write(json.dumps({"record":i,"arrival_ms":ms})+"\n")
                            try:
                                obj=json.loads(line.decode("utf-8-sig"))
                                if isinstance(obj,dict):events.append((ms,obj))
                            except (UnicodeError,ValueError):errors.append("malformed")
                except OSError:errors.append("reader")
            thread=threading.Thread(target=collect,daemon=True);thread.start()
            timed=False
            try:rc=proc.wait(timeout=170)
            except subprocess.TimeoutExpired:
                timed=True;proc.kill();rc=proc.wait(timeout=10)
            thread.join(timeout=5)
        elapsed=time.monotonic_ns()//1000000-start
        server_events=[]
        f=arm/"fixture-events.jsonl"
        if f.is_file():
            for line in f.read_text(encoding="utf-8").splitlines():
                try:server_events.append(json.loads(line))
                except ValueError:pass
        methods=[x.get("method") for x in server_events]
        calls=[x for x in server_events if x.get("method")=="tools/call"]
        tools=[];tool_errors=0;final=False;first=None;result_ms=None;first_tool=None;last_tool=None
        for ms,obj in events:
            if first is None:first=ms
            step=obj.get("step_update",{})
            info=step.get("tool_info",{}) if isinstance(step,dict) else {}
            if isinstance(info,dict) and info:
                if first_tool is None:first_tool=ms
                last_tool=ms
                p=info.get("parameters",{})
                name=p.get("ToolName") if isinstance(p,dict) else None
                if isinstance(name,str):
                    if name in ("read_fixture","call_mcp_tool","read_file") or re.fullmatch(r"mcp_af[-_]r02_read_fixture",name):tools.append(name)
                    else:tools.append("OTHER")
                if info.get("error") or step.get("error"):tool_errors+=1
            if obj.get("event")=="result":
                result_ms=ms
                x=obj.get("result",{})
                response=x.get("response","") if isinstance(x,dict) else ""
                try:
                    text=response.strip()
                    if text.startswith("```") and text.endswith("```"):
                        text=text[3:-3].strip()
                        if text.startswith("json"):text=text[4:].strip()
                    final=json.loads(text)=={"status":"READY_7C29","label":"BLUE_6F18","count":"42_A93D"}
                except (ValueError,AttributeError,TypeError):final=False
        row={"arm":"BATCH" if batch else "SERIAL","exit_code":rc,"elapsed_ms":elapsed,"first_stdout_ms":first,"first_tool_event_ms":first_tool,"last_tool_event_ms":last_tool,"result_arrival_ms":result_ms,"server_started_ms":next((x["ms"]-start for x in server_events if x.get("method")=="started"),None),"server_initialize_count":methods.count("initialize"),"server_list_count":methods.count("tools/list"),"server_call_count":len(calls),"server_valid_calls":sum(x.get("ok") is True for x in calls),"fields_read":[x.get("field") for x in calls],"server_payload_bytes":sum(x.get("bytes",0) for x in calls),"server_exec_us":sum(x.get("exec_us",0) for x in calls),"observed_tool_names":tools[:20],"trace_errors":tool_errors,"trace_records":len(events),"reader_errors":len(errors),"fixture_result_exact":final,"timed_out":timed}
        report["arms"].append(row)
        out["metadata_json"]=json.dumps(report,separators=(",",":"))
        if timed or thread.is_alive():out["state"]="AF_R03_TIMEOUT_UNKNOWN";return
        expected=["all"] if batch else ["count","label","status"]
        observed=sorted(str(x.get("field")) for x in calls)
        if rc!=0 or observed!=expected or not all(x.get("ok") for x in calls) or not final or errors:
            out["state"]="AF_R03_ARM_UNVERIFIED";return
    out["state"]="AF_R03_FIXTURE_COMPLETE"
try:main()
except Exception as e:
    out["state"]="AF_R03_LOCAL_ERROR"
    # Export only exception class, never paths or data.
    out["metadata_json"]=json.dumps({"error_class":type(e).__name__},separators=(",",":"))
print(json.dumps(out,separators=(",",":")))

'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'ST03_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-G2-ST03-READ-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\g2-st03-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'ST03_READ_COMPLETE'
