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
request_id="000000000000000000000001b832546b"
base=root/"LaptopHostOps"
run=base/("agy-movie-"+request_id)
out=dict(state="UNVERIFIED",stage="UNVERIFIED",selection="UNVERIFIED",site="UNVERIFIED",memory_input="UNVERIFIED",memory_update="UNVERIFIED",memory_binding="UNVERIFIED",prompt_binding="UNVERIFIED",model="UNVERIFIED",trace_records=-1,tool_records=-1,tool_calls=-1,eval_calls=-1,elapsed_ms=-1,input_revision=-1,current_revision=-1,output_revision=-1,resolution=-1,size_mb=-1,seeds=-1,matrix_entries=-1,matrix_changed=-1)
def read(p):
    if p.is_symlink() or not p.is_file() or p.stat().st_size>8_000_000:raise ValueError("file")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def token(v):
    return v if isinstance(v,str) and re.fullmatch(r"[A-Z0-9_]{1,90}",v) else "UNVERIFIED"
def integer(v):
    return v if type(v) is int and 0<=v<=1073741824 else -1
def main():
    stage=read(spool/"Receipts"/("odyssey-stage-"+request_id+".json"))
    if stage.get("schema")!="TTV-ODYSSEY-STAGE-V1" or stage.get("nonce")!=request_id:return
    out["stage"]=token(stage.get("reason"))
    v=read(run/"result.json")
    if v.get("request_id")!=request_id:return
    out["state"]="RESULT_BOUND"
    out["site"]=token(v.get("site_evidence"))
    elapsed=v.get("elapsed_seconds")
    if type(elapsed) in (float,int) and 0<=elapsed<600:out["elapsed_ms"]=round(elapsed*1000)
    final=v.get("model_final")
    if isinstance(final,dict) and final.get("request_id")==request_id and final.get("title")=="Big Buck Bunny" and final.get("year")==2008:
        out["selection"]=token(final.get("status"))
        c=final.get("candidate")
        if isinstance(c,dict) and "magnet" not in c:
            for k in ("resolution","size_mb","seeds"):out[k]=integer(c.get(k))
    l=v.get("learning",{})
    out["memory_input"]=token(l.get("input"))
    out["memory_update"]=token(l.get("update"))
    out["input_revision"]=integer(l.get("revision"))
    raw=(run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig")
    rows=[]
    for line in raw.splitlines():
        try:
            e=json.loads(line)
            if isinstance(e,dict):rows.append(e)
        except ValueError:pass
    out["trace_records"]=len(rows)
    calls=[]
    tool_records=0
    for e in rows:
        st=e.get("step_update")
        if not isinstance(st,dict):continue
        info=st.get("tool_info")
        if not isinstance(info,dict):continue
        tool_records+=1
        params=info.get("parameters")
        if isinstance(params,dict) and isinstance(params.get("ToolName"),str):calls.append(params["ToolName"])
    out["tool_records"]=tool_records
    out["tool_calls"]=len(calls)
    out["eval_calls"]=calls.count("evaluate_script")
    if any(e.get("event")=="init" and "gemini-4-neon-low" in json.dumps(e) for e in rows):out["model"]="NEON_LOW_TRACE"
    elif 'MODEL = "gemini-4-neon-low"' in (run/"owner-agy-movie.py").read_text(encoding="utf-8-sig"):out["model"]="NEON_LOW_CONFIG"
    inp=read(run/"learning-input.json")
    prompt=(run/"prompt.txt").read_text(encoding="utf-8-sig")
    if (inp.get("schema")=="TTV-G2-LEARNING-V1" and inp.get("revision")==out["input_revision"]
            and json.dumps(inp.get("report"),ensure_ascii=False,separators=(",",":")) in prompt):
        out["prompt_binding"]="CONFIRMED"
    current=read(base/"movie-learning.json")
    out["current_revision"]=integer(current.get("revision"))
    candidate=run/"learning-candidate.json"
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
