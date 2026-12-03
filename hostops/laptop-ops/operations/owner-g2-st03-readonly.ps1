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
request_id="000000000000000000000001b8cc7817"
base=root/"LaptopHostOps"
run=base/("agy-movie-"+request_id)
out=dict(state="UNVERIFIED",stage="UNVERIFIED",selection="UNVERIFIED",site="UNVERIFIED",memory_input="UNVERIFIED",memory_update="UNVERIFIED",memory_binding="UNVERIFIED",prompt_binding="UNVERIFIED",model="UNVERIFIED",trace_records=-1,tool_records=-1,tool_calls=-1,eval_calls=-1,elapsed_ms=-1,input_revision=-1,current_revision=-1,output_revision=-1,resolution=-1,size_mb=-1,seeds=-1,matrix_entries=-1,matrix_changed=-1,terminal_records=-1,errors=-1,non_tool_records=-1,last_tool_record=-1,last_output_record=-1,stdout_bytes=-1,stderr_bytes=-1,challenge="UNVERIFIED",last_tool="UNVERIFIED",last_event="UNVERIFIED",last_step="UNVERIFIED",tool_sequence="UNVERIFIED",stderr_class="UNVERIFIED",last_tool_state="UNVERIFIED",tool_phases="UNVERIFIED",output_records=-1,eval_output_records=-1,request_only_records=-1,last_output_chars=-1,title_outputs=-1,metadata_outputs=-1,empty_outputs=-1,prompt_chars=-1,prior_prompt_chars=-1,time_fields=-1)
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

def main():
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
        if isinstance(final,dict) and final.get("request_id")==request_id and final.get("title")=="Clayface" and final.get("year")==2026:
            out["selection"]=token(final.get("status"))
            candidate=final.get("candidate")
            if isinstance(candidate,dict) and "magnet" not in candidate:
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
            out["title_outputs"]+=int(bool(re.search(r"clayface",v,re.I)))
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
    try:out["prior_prompt_chars"]=len((base/"agy-movie-000000000000000000000001b832546b/prompt.txt").read_text(encoding="utf-8-sig"))
    except OSError:pass
    if (inp.get("schema")=="TTV-G2-LEARNING-V1" and inp.get("revision")==out["input_revision"]
            and json.dumps(compact_experience(inp),ensure_ascii=False,separators=(",",":")) in prompt):
        out["prompt_binding"]="COMPACT_CONFIRMED"
    current=read(base/"movie-learning.json")
    out["current_revision"]=integer(current.get("revision"))
    candidate=run/"learning-candidate.json"
    matrix=inp.get("report",{}).get("matrix")
    if isinstance(matrix,list):out["matrix_entries"]=len(matrix)
    if candidate.is_file():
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
