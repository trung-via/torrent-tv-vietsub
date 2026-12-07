# Read only exact original Flow 3 private timing and trace; no runtime/provider calls.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001be5a1d40"
pin="88df20bef4b5265bf5e5f60354982a08be65b4c8"
def data(p,cap=2097152):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError()
    return p.read_text(encoding="utf-8-sig")
def read(p,cap=2097152):return json.loads(data(p,cap))
def main():
    req=read(spool/"Requests"/("agy-movie-"+rid+".json"))
    stage=read(spool/"Receipts"/("odyssey-stage-"+rid+".json"))
    if req.get("request_id")!=rid or req.get("source_commit")!=pin or stage.get("nonce")!=rid or stage.get("reason")!="E2_PLAY_LIBRARY_READY":return {"reason":"PERF_ORIGINAL_UNBOUND"}
    run=root/"LaptopHostOps"/("agy-movie-"+rid)
    result=read(run/"result.json");final=result.get("model_final") or {}
    if result.get("request_id")!=rid or result.get("cli_exit")!=0 or final.get("request_id")!=rid or final.get("status")!="CANDIDATE_SELECTED":return {"reason":"PERF_RESULT_UNBOUND"}
    phase=read(run/"cli-timing.json",4096)
    if phase.get("schema")!="TTV-CLI-PHASE-TIMING-V1":return {"reason":"PERF_PHASE_SCHEMA"}
    keys=("pre_cli_ms","cli_ms","parse_ms","learning_ms","owner_handoff_ms","total_observed_ms")
    vals=[phase.get(k,-1) for k in keys]
    if not all(type(v)is int and -1<=v<=10000000 for v in vals):return {"reason":"PERF_PHASE_INVALID"}
    d={"reason":"PERF_PHASE_ONLY","phase":vals,"markers":[-1]*5,"rows":[]}
    try:
        raw=data(run/"agy-stdout.jsonl",16777216).splitlines()
        t=read(run/"cli-event-timing.json");ts=t.get("observed_ms")
        if t.get("schema")!="TTV-CLI-EVENT-OBSERVATION-V1" or t.get("complete") is not True or not isinstance(ts,list) or len(ts)!=len(raw) or ts!=sorted(ts) or not all(type(v)is int and 0<=v<=10000000 for v in ts):return d
        rows=[json.loads(l) for l in raw]
        if not all(isinstance(q,dict) for q in rows):return d
        release=str((final.get("candidate") or {}).get("release") or "").casefold()
        names=("list_pages","select_page","navigate_page","evaluate_script","take_snapshot","click","fill","press_key","wait_for","handle_dialog")
        pending=0;seen=-1;hint=-1;final_ms=-1;first=-1;last=-1;out=[]
        for i,q in enumerate(rows):
            if q.get("event")=="result":final_ms=ts[i]
            st=q.get("step_update") or {}
            if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
            info=st.get("tool_info") or {}
            if not isinstance(info,dict):continue
            p=info.get("parameters")
            if isinstance(p,dict) and p.get("ToolName"):
                name=p["ToolName"];pending=names.index(name)+1 if name in names else 0
                if first<0:first=ts[i]
                if hint<0 and re.search(r"copy.{0,30}magnet|magnet.{0,30}copy",json.dumps(p,ensure_ascii=False),re.I):hint=ts[i]
                out.append([i,ts[i],pending,0])
            error=bool(info.get("error") or st.get("error"))
            if "output" in info or error:
                if seen<0 and release and release in json.dumps(info.get("output"),ensure_ascii=False).casefold() and not error:seen=ts[i]
                last=ts[i]
                out.append([i,ts[i],pending,2 if error else 1])
        if len(out)>200:return d
        d.update(reason="PERF_READ_OK",markers=[first,seen,hint,last,final_ms],rows=out)
        return d
    except (OSError,ValueError,TypeError):return d
try:print(json.dumps(main(),separators=(",",":")))
except Exception:print('{"reason":"PERF_READ_UNAVAILABLE"}')
'@
$out=@(& py -3 -I -B -c $py $root $spool 2>$null)
if($LASTEXITCODE -ne 0 -or $out.Count -ne 1){throw 'PERF_READ_LOCAL_FAILURE'}
$v=ConvertFrom-Json -InputObject ([string]$out[0]) -AsHashtable
if($v.reason -cnotmatch '^PERF_[A-Z_]{3,50}$'){throw 'PERF_READ_SCHEMA'}
$v.schema='TTV-FLOW3-PERF-READ-V1'
$v.nonce=$rq.nonce
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\perf-read-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Depth 8 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $v.reason
