# Read only the exact completed ST03 CHECK, never launch AGY or Chrome.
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
def read(p):
    if p.is_symlink() or not p.is_file() or p.stat().st_size>8_000_000:raise ValueError("file")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def token(v):
    return v if isinstance(v,str) and re.fullmatch(r"[A-Z0-9_]{1,90}",v) else "UNVERIFIED"
def integer(v):
    return v if type(v) is int and 0<=v<=1073741824 else -1
def compact_experience(memory):
    if memory is None:return {}
    report=memory["report"]
    # Keep model-authored policy intact; exclude historical diagnostic uncertainties
    # from the operational view. Strip only explicit retrospective record citations.
    def compact(text):
        return re.sub(r"\s+"," ",re.sub(r"\s*\((?:bản ghi|record[s]?)\s+\d+(?:[-–, ]+\d+)*(?:\s+và\s+\d+(?:[-–, ]+\d+)*)?\)", "",text,flags=re.I)).strip()
    return {"matrix":list(report["matrix"]),
            "reuse":[compact(x) for x in report["reuse"]],
            "omit_or_merge":[compact(x) for x in report["omit_or_merge"]]}

LEARNING_KEYS=("reuse","omit_or_merge","matrix","uncertainties")
def valid_learning(value):
    # Data only; never execute saved text or grant permissions.
    return (isinstance(value,dict) and set(value)==set(LEARNING_KEYS)
            and all(isinstance(items,list) and 1<=len(items)<=6 and
                    all(isinstance(x,str) and x.strip() and len(x)<=420 and
                        not re.search(r"https?://|magnet:\?|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[\x00-\x1f]",x)
                        for x in items) for items in value.values()))

def final_result(records, nonce):
    results = [e["result"]["response"] for e in records
               if e.get("event") == "result" and isinstance(e.get("result"), dict)
               and isinstance(e["result"].get("response"), str)]
    if not results:
        return None
    answer = results[-1].strip()
    fence = chr(96) * 3
    if answer.startswith(fence) and answer.endswith(fence):
        answer = answer[len(fence):-len(fence)].strip()
        if answer.startswith("json"):
            answer = answer[4:].strip()
    try:
        obj = json.loads(answer)
    except ValueError:
        return None
    if not isinstance(obj, dict) or obj.get("request_id") != nonce:
        return None
    return obj



def audit_original(rows, inp):
    v=final_result(rows,request_id)
    if v is None:return
    observation=read(run/"result.json")
    stripped=dict(v)
    present="learning" in stripped
    proposal=stripped.pop("learning",None)
    out["original_binding"]="MATCH" if stripped==observation.get("model_final") else "MISMATCH"
    out["original_keys"]=len(v)
    out["learning_shape"]="ABSENT" if not present else "NULL" if proposal is None else "NOT_OBJECT" if not isinstance(proposal,dict) else "EMPTY_OBJECT" if not proposal else "UNKNOWN_KEYS" if not set(proposal)<=set(LEARNING_KEYS) else "OBJECT"
    if proposal=={"status":"NO_CHANGE"}:
        out["learning_shape"]="EXPLICIT_NO_CHANGE"
        proposal=None
    elif isinstance(proposal,dict) and set(proposal)=={"status","delta"} and proposal.get("status")=="LEARNING_DELTA":
        proposal=proposal["delta"]
        out["learning_shape"]="INVALID_DELTA"
    elif present:
        proposal=None
        out["learning_shape"]="INVALID_WRAPPER"
    if isinstance(proposal,dict):
        out["learning_sections"]=len(proposal)
        for k in LEARNING_KEYS:
            value=proposal.get(k)
            out["learning_"+k]=("ABSENT" if k not in proposal else "NOT_LIST" if not isinstance(value,list) else "EMPTY" if not value else "TOO_MANY" if len(value)>6 else "NOT_STRING" if any(not isinstance(x,str) for x in value) else "BLANK" if any(not x.strip() for x in value) else "TOO_LONG" if any(len(x)>420 for x in value) else "DISALLOWED_TEXT" if any(re.search(r"https?://|magnet:\?|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[\x00-\x1f]",x) for x in value) else "VALID")
        if proposal and set(proposal)<=set(LEARNING_KEYS):
            merged={**inp["report"],**proposal}
            out["learning_shape"]="VALID_UNCHANGED" if valid_learning(merged) and merged==inp["report"] else "VALID_DELTA" if valid_learning(merged) else "INVALID_MERGED"
    out["recognized_faults"]=len(observation.get("diagnostics",{}).get("faults",[]))
    for index,e in enumerate(rows,1):
        step=e.get("step_update")
        if not isinstance(step,dict):continue
        info=step.get("tool_info")
        if not isinstance(info,dict):continue
        error=info.get("error") or step.get("error")
        if not error:continue
        out["fault_record"]=index
        params=info.get("parameters")
        tool=params.get("ToolName") if isinstance(params,dict) else None
        out["fault_tool"]=tool.upper() if tool in ("evaluate_script","list_pages","select_page","take_snapshot","navigate_page","click","fill") else "OTHER"
        message=error.get("message","") if isinstance(error,dict) else str(error)
        checks=(("PERMISSION",r"permission|denied"),("DIALOG",r"dialog"),("SYNTAX",r"syntax|unexpected token"),("JS_REFERENCE",r"ReferenceError|is not defined"),("JS_TYPE",r"TypeError|is not a function|cannot read propert"),("TIMEOUT",r"timeout|timed out"),("CONTEXT",r"execution context|detached|destroyed"),("INVALID_ARGUMENT",r"invalid argument|invalid parameter|invalid input|validation"),("NOT_FOUND",r"not found|no such"))
        out["fault_class"]=next((label for label,pattern in checks if re.search(pattern,str(message),re.I)),"OTHER")
    # Count only public metadata markers in actual tool output, no locators or release identifiers exported.
    out.update(bluray_marker_outputs=0,hc_marker_outputs=0,spanish_marker_outputs=0,large_size_marker_outputs=0)
    for e in rows:
        st=e.get("step_update",{})
        if not isinstance(st,dict):continue
        info=st.get("tool_info",{})
        if not isinstance(info,dict) or "output" not in info:continue
        value=info["output"]
        text=value if isinstance(value,str) else json.dumps(value,ensure_ascii=False)
        out["bluray_marker_outputs"]+=int(bool(re.search(r"blu.?ray",text,re.I)))
        out["hc_marker_outputs"]+=int(bool(re.search(r"\bHC\b|hard.?coded",text,re.I)))
        out["spanish_marker_outputs"]+=int(bool(re.search(r"\[Esp\]|\bSpanish\b|\bEspañol\b",text,re.I)))
        out["large_size_marker_outputs"]+=int(bool(re.search(r"\b9[.,]01\s*GB\b",text,re.I)))


def metadata_readout(rows):
    import os
    # Only exact retained trial and locally installed package declaration. Never execute MCP or visit a page.
    raw=(run/"agy-stdout.jsonl").read_bytes()
    if hashlib.sha256(raw).hexdigest()!="22574fa476698aa4c496ab01013426933f575371b6313e86a281659708017bd6":return
    report={"trace_binding":True,"calls":[],"error_message":"UNVERIFIED","schema_status":"NOT_FOUND","schema_snippets":[]}
    for i in (7,8,9,10,12,13,21,22):
        if i>len(rows):continue
        st=rows[i-1].get("step_update",{})
        info=st.get("tool_info",{})
        if not isinstance(info,dict):continue
        params=info.get("parameters",{})
        if not isinstance(params,dict):continue
        args=params.get("Arguments",params.get("arguments",{}))
        if isinstance(args,str):
            try:args=json.loads(args)
            except ValueError:args={}
        if not isinstance(args,dict):args={}
        report["calls"].append({"record":i,"tool":params.get("ToolName") if params.get("ToolName") in ("select_page","navigate_page") else "OTHER","arg_types":{k:type(args[k]).__name__ for k in ("pageId","type","url","timeout","ignoreCache") if k in args},"error":bool(info.get("error") or st.get("error"))})
        if i==10:
            error=info.get("error") or st.get("error")
            msg=error.get("message","") if isinstance(error,dict) else str(error or "")
            # Preserve literal schema diagnostic only when safe; redact private URLs/paths and long identifiers.
            msg=re.sub(r"https?://[^\s\"<>]+|magnet:[^\s\"<>]+|[A-Za-z]:\\[^\r\n\"<>]+|[a-fA-F0-9]{32,}","[REDACTED]",str(msg),flags=re.I)
            msg=" ".join(msg.split())
            if msg and len(msg)<=700 and not re.search(r"https?://|magnet:|[A-Za-z]:\\|[a-fA-F0-9]{32,}",msg,re.I):
                report["error_message"]=msg
    # Installed package is pinned in the retained session config. Cache inspection is read-only.
    cfg=read(run/".agents/mcp_config.json")
    args=cfg.get("mcpServers",{}).get("ttv-browser",{}).get("args",[])
    report["package_pin"]="1.14.0" if "chrome-devtools-mcp@1.14.0" in args else "UNVERIFIED"
    roots=[]
    for rawpath in (os.environ.get("npm_config_cache"),str(pathlib.Path(os.environ.get("LOCALAPPDATA",""))/"npm-cache"),str(pathlib.Path.home()/".npm")):
        if rawpath:
            p=pathlib.Path(rawpath)/"_npx"
            if p.is_absolute() and p.is_dir() and p not in roots:roots.append(p)
    sources=[]
    for cache in roots:
        for folder in list(cache.iterdir())[:300]:
            pkg=folder/"node_modules/chrome-devtools-mcp"
            try:
                if read(pkg/"package.json").get("version")!="1.14.0":continue
                for f in (pkg/"build/src/tools/navigation.js",pkg/"build/src/tools/navigation.ts",pkg/"build/tools/navigation.js",pkg/"src/tools/navigation.ts"):
                    if f.is_file() and not f.is_symlink() and f.stat().st_size<500000:
                        sources.append(f.read_text(encoding="utf-8"))
            except (OSError,ValueError,AttributeError):continue
    unique=list(dict.fromkeys(sources))
    if len(unique)==1:
        code=unique[0]
        report["schema_status"]="LOCAL_PINNED_SOURCE"
        report["schema_source_sha256"]=hashlib.sha256(code.encode("utf-8")).hexdigest()
        for m in re.finditer(r"navigate_page",code):
            part=code[max(0,m.start()-120):m.start()+4500]
            # Return only schema declarations, not navigation logic.
            lines=[]
            for line in part.splitlines():
                line=line.strip()
                if re.search(r"^(?:pageId|type|url|timeout|ignoreCache|schema|inputSchema)\s*:",line) or re.search(r"^name:\s*['\"]navigate_page",line):
                    if len(line)<=250 and not re.search(r"https?://|magnet:|[A-Za-z]:\\",line):lines.append(line)
            if lines:
                report["schema_snippets"]=list(dict.fromkeys(lines))[:12]
                break
    elif len(unique)>1:report["schema_status"]="AMBIGUOUS_LOCAL_SOURCE"
    report["schema_page_id_declaration_observed"]=any("pageId" in x for x in report["schema_snippets"])
    out["metadata_json"]=json.dumps(report,ensure_ascii=True,separators=(",",":"))

def main():
    global request_id,run
    import datetime
    lo=datetime.datetime.fromisoformat("2026-12-04T13:40:56+00:00").timestamp()
    hi=datetime.datetime.fromisoformat("2026-12-04T13:43:02+00:00").timestamp()
    matches=[]
    for folder in base.glob("agy-movie-*"):
        m=re.fullmatch(r"agy-movie-([a-f0-9]{32})",folder.name)
        if m is None or folder.is_symlink():continue
        rid=m.group(1)
        receipt=spool/"Receipts"/("odyssey-stage-"+rid+".json")
        try:
            if not lo<=receipt.stat().st_mtime<=hi:continue
            st=read(receipt)
            v=read(folder/"result.json")
            f=v.get("model_final",{})
            metrics=v.get("handoff_metrics",{})
            if st.get("schema")=="TTV-ODYSSEY-STAGE-V1" and st.get("nonce")==rid and st.get("reason")=="E2_PLAY_LIBRARY_READY" and v.get("request_id")==rid and f.get("request_id")==rid and f.get("title")=="Thor: Love and Thunder" and f.get("year")==2022 and v.get("learning",{}).get("revision")==4 and metrics.get("play") is False and metrics.get("auto_vietsub") is False and metrics.get("status")=="E2_PLAY_LIBRARY_READY":
                matches.append((rid,folder))
        except (OSError,ValueError,TypeError,AttributeError):continue
    if len(matches)!=1:
        out["state"]="TRIAL_NOT_UNIQUE" if matches else "TRIAL_NOT_FOUND"
        return
    request_id,run=matches[0]
    stage=read(spool/"Receipts"/("odyssey-stage-"+request_id+".json"))
    if stage.get("schema")!="TTV-ODYSSEY-STAGE-V1" or stage.get("nonce")!=request_id:return
    out["stage"]=token(stage.get("reason"))
    out["state"]="STAGE_BOUND"
    if (run/"result.json").is_file():
        v=read(run/"result.json")
        if v.get("request_id")!=request_id:return
        out["state"]="RESULT_BOUND"
        out["site"]=token(v.get("site_evidence"))
        elapsed=v.get("elapsed_seconds")
        if type(elapsed) in (float,int) and 0<=elapsed<600:out["elapsed_ms"]=round(elapsed*1000)
        final=v.get("model_final")
        if isinstance(final,dict) and final.get("request_id")==request_id and final.get("title")=="Thor: Love and Thunder" and final.get("year")==2022:
            out["selection"]=token(final.get("status"))
            candidate=final.get("candidate")
            if isinstance(candidate,dict) and "magnet" in candidate:
                for k in ("resolution","size_mb","seeds"):out[k]=integer(candidate.get(k))
        l=v.get("learning",{})
        out["memory_input"]=token(l.get("input"))
        out["memory_update"]=token(l.get("update"))
        out["input_revision"]=integer(l.get("revision"))
    else:
        out["state"]="NO_RESULT_FILE"
        out["memory_update"]="NO_FINAL_UPDATE"
    raw=(run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig")
    rows=[]
    for line in raw.splitlines():
        try:
            e=json.loads(line)
            if isinstance(e,dict):rows.append(e)
        except ValueError:pass
    out["trace_records"]=len(rows)
    out["stdout_bytes"]=len(raw.encode("utf-8"))
    out["terminal_records"]=sum(e.get("event")=="result" for e in rows)
    out["last_event"]=token(str(rows[-1].get("event","")).upper()) if rows else "EMPTY"
    if rows:
        step=rows[-1].get("step_update",{})
        if isinstance(step,dict):out["last_step"]=token(str(step.get("step_type","")).upper())
    stderr=(run/"agy-stderr.txt").read_text(encoding="utf-8-sig",errors="replace")
    out["stderr_bytes"]=len(stderr.encode("utf-8"))
    out["stderr_class"]="EMPTY" if not stderr.strip() else "RATE_LIMIT" if re.search(r"rate.limit|quota|429",stderr,re.I) else "PERMISSION" if re.search(r"permission|denied",stderr,re.I) else "MCP" if re.search(r"mcp|browser",stderr,re.I) else "OTHER"
    out["challenge"]="NOT_OBSERVED"
    out["errors"]=0
    out["non_tool_records"]=0
    calls=[]
    tool_records=0
    phases=[]
    out.update(output_records=0,eval_output_records=0,request_only_records=0,title_outputs=0,metadata_outputs=0,empty_outputs=0,time_fields=0)
    known={"list_pages":"L","select_page":"S","evaluate_script":"E","take_snapshot":"T","navigate_page":"N","click":"C","fill":"F","press_key":"K","wait_for":"W","handle_dialog":"D"}
    for idx,e in enumerate(rows,1):
        st=e.get("step_update")
        if not isinstance(st,dict):continue
        if any(k in e or k in st for k in ("timestamp","time","elapsed_ms","duration_ms","created_at")):out["time_fields"]+=1
        info=st.get("tool_info")
        if not isinstance(info,dict):continue
        params=info.get("parameters")
        name=params.get("ToolName") if isinstance(params,dict) else None
        state=token(str(st.get("state","")).upper())
        out["last_tool_state"]=state
        has="output" in info
        if name and not has:out["request_only_records"]+=1
        if has:
            value=info.get("output")
            v=value if isinstance(value,str) else json.dumps(value,ensure_ascii=False) if value is not None else ""
            out["last_output_chars"]=len(v)
            out["output_records"]+=1
            out["eval_output_records"]+=int(name=="evaluate_script")
            out["title_outputs"]+=int(bool(re.search(r"thor[\s._:-]+love[\s._:-]+and[\s._:-]+thunder",v,re.I)))
            out["metadata_outputs"]+=int(bool(re.search(r"\b(?:seeds?|seeders?|resolution|size|1080p|2160p)\b|\b\d+(?:\.\d+)?\s*(?:GB|MB)\b",v,re.I)))
            out["empty_outputs"]+=int(not v.strip())
        phases.append(str(idx)+known.get(name,"X")+("O" if has else "R")+("D" if state=="DONE" else "X"))
    out["tool_phases"]="_".join(phases)[:240] or "NONE"
    for idx,e in enumerate(rows,1):
        st=e.get("step_update")
        if not isinstance(st,dict):continue
        info=st.get("tool_info")
        if not isinstance(info,dict):
            out["non_tool_records"]+=1
            continue
        tool_records+=1
        out["last_tool_record"]=idx
        if info.get("error") or st.get("error"):out["errors"]+=1
        if "output" in info:
            out["last_output_record"]=idx
            v=info.get("output")
            if isinstance(v,str) and re.search(r"captcha|access denied|verify.{0,20}human|just a moment|making sure you.re not a bot",v,re.I):out["challenge"]="OBSERVED"

        params=info.get("parameters")
        if isinstance(params,dict) and isinstance(params.get("ToolName"),str):calls.append(params["ToolName"])
    out["tool_records"]=tool_records
    out["tool_calls"]=len(calls)
    out["eval_calls"]=calls.count("evaluate_script")
    allowed={"list_pages","select_page","navigate_page","new_page","reload_page","take_snapshot","evaluate_script","click","fill","fill_form","press_key","wait_for","handle_dialog","get_console_message","list_console_messages","close_page"}
    out["last_tool"]=calls[-1].upper() if calls and calls[-1] in allowed else "OTHER" if calls else "NONE"
    out["tool_sequence"]="_".join(c.upper() if c in allowed else "OTHER" for c in calls[:12]) or "NONE"
    out["tool_sequence"]=out["tool_sequence"][:240]

    if any(e.get("event")=="init" and "gemini-4-neon-low" in json.dumps(e) for e in rows):out["model"]="NEON_LOW_TRACE"
    elif 'MODEL = "gemini-4-neon-low"' in (run/"owner-agy-movie.py").read_text(encoding="utf-8-sig"):out["model"]="NEON_LOW_CONFIG"
    inp=read(run/"learning-input.json")
    if out["input_revision"]<0:out["input_revision"]=integer(inp.get("revision"))
    if out["memory_input"]=="UNVERIFIED":out["memory_input"]="INPUT_FILE_PRESENT"
    prompt=(run/"prompt.txt").read_text(encoding="utf-8-sig")
    out["prompt_chars"]=len(prompt)
    try:out["prior_prompt_chars"]=len((base/"agy-movie-000000000000000000000001b8de352e/prompt.txt").read_text(encoding="utf-8-sig"))
    except OSError:pass
    if (inp.get("schema")=="TTV-G2-LEARNING-V1" and inp.get("revision")==out["input_revision"]
            and json.dumps(compact_experience(inp),ensure_ascii=False,separators=(",",":")) in prompt):
        out["prompt_binding"]="COMPACT_CONFIRMED"
    current=read(base/"movie-learning.json")
    out["current_revision"]=integer(current.get("revision"))
    candidate=run/"learning-candidate.json"
    matrix=inp.get("report",{}).get("matrix")
    if isinstance(matrix,list):out["matrix_entries"]=len(matrix)
    if candidate.is_file() and read(candidate).get("source_request")==request_id:
        new=read(candidate)
        out["output_revision"]=integer(new.get("revision"))
        if new.get("source_request")==request_id and current==new and out["output_revision"]==out["input_revision"]+1:
            out["memory_binding"]="UPDATED_EXACT_REQUEST"
            mat=new.get("report",{}).get("matrix")
            if isinstance(mat,list):
                out["matrix_entries"]=len(mat)
                out["matrix_changed"]=int(mat!=inp.get("report",{}).get("matrix"))
        else:out["memory_binding"]="CANDIDATE_NOT_CURRENT"
    elif current==inp:out["memory_binding"]="PRESERVED_INPUT"
    audit_original(rows,inp)
    metadata_readout(rows)
out["metadata_json"]="{}"
try:main()
except Exception:pass
print(json.dumps(out,separators=(",",":")))
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'ST03_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-G2-ST03-READ-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\g2-st03-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'ST03_READ_COMPLETE'
