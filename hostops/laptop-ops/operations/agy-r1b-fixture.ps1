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
import pathlib,sys,json,re
root,run,spool=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
original="000000000000000000000001be9913d4"
base=root/"LaptopHostOps"/("r1b-fixture-"+original)
rows=[];status="BENCH_LOCAL_ERROR";error="NONE"
def read(p,cap=16777216):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("missing data")
    return p.read_text(encoding="utf-8-sig")
def safe_keys(obj):
    return sorted(k for k in obj if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,40}",k))
try:
    prior=json.loads(read(spool/"Receipts"/("r1b-fixture-"+original+".json")))
    if prior.get("nonce")!=original or prior.get("status")!="BENCH_COMPLETE" or prior.get("review_status")!="PASS":raise ValueError("unbound")
    for label,trial in (("A",1),("A",2),("B",2)):
        d=base/(label+str(trial))
        raw=read(d/"agy-stdout.jsonl").splitlines()
        timing=json.loads(read(d/"cli-event-timing.json"))
        ts=timing.get("observed_ms")
        if timing.get("schema")!="TTV-CLI-EVENT-OBSERVATION-V1" or timing.get("complete") is not True or not isinstance(ts,list) or len(ts)!=len(raw) or ts!=sorted(ts) or len(ts)>2000:raise ValueError("trace")
        ev=[json.loads(x) for x in raw]
        orig=[x for x in prior["rows"] if x["case"]==label and x["trial"]==trial]
        if len(orig)!=1 or orig[0]["status"]!="PASS":raise ValueError("result")
        row=dict(orig[0]);calls=[];pending=None;event_types={};step_keys=set();info_keys=set();timestamp_keys=set();other=[]
        for i,e in enumerate(ev):
            et=e.get("event")
            if not isinstance(et,str) or not re.fullmatch(r"[A-Za-z_]{1,40}",et):et="OTHER"
            event_types[et]=event_types.get(et,0)+1
            st=e.get("step_update")
            for obj in (e,st if isinstance(st,dict) else {}):
                for k in safe_keys(obj):
                    if re.search(r"time|duration|latency|elapsed|timestamp",k,re.I):timestamp_keys.add(k)
            if isinstance(st,dict):
                step_keys.update(safe_keys(st))
                inf=st.get("tool_info")
                if isinstance(inf,dict):
                    info_keys.update(safe_keys(inf))
                    p=inf.get("parameters")
                    if isinstance(p,dict) and p.get("ToolName") in ("list_pages","evaluate_script") and pending is None:pending=(i,ts[i])
                    if "output" in inf and pending is not None:
                        calls.append((pending[0],pending[1],i,ts[i]));pending=None
                        continue
            if pending is None:other.append((i,ts[i],et))
        if pending is not None or len(calls)!=row["calls"]:raise ValueError("call binding")
        gaps=[]
        for x,y in zip(calls,calls[1:]):
            between=[(t,k) for i,t,k in other if x[2]<i<y[0]]
            gaps.append({"ms":y[1]-x[3],"intermediate_events":len(between),"first_event_after_ms":between[0][0]-x[3] if between else -1,"last_event_before_call_ms":y[1]-between[-1][0] if between else -1})
        if sum(g["ms"] for g in gaps)!=row["wait_ms"]:raise ValueError("wait binding")
        row.update(event_types=event_types,step_keys=sorted(step_keys),tool_info_keys=sorted(info_keys),timing_field_names=sorted(timestamp_keys),gaps=gaps)
        rows.append(row)
    status="BENCH_COMPLETE"
except Exception as e:
    error=type(e).__name__.upper()
    status="BENCH_PARTIAL" if rows else "BENCH_LOCAL_ERROR"
(spool/"Receipts"/("r1b-fixture-"+nonce+".json")).write_text(json.dumps(dict(schema="TTV-R1B-FIXTURE-V1",nonce=nonce,status=status,error=error,rows=rows,review_status="NOT_RUN",review=None),ensure_ascii=True),encoding="utf-8")
print(status)
'@
& py -3 -I -B -c $py $root $run $spool $rq.nonce
if($LASTEXITCODE -ne 0){throw 'R1B_FIXTURE_LOCAL_FAILED'}
