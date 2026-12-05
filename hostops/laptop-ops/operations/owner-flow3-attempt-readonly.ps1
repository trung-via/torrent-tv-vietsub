# Read only original Flow 3 attempt; no provider, browser or TV operation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re,hashlib,datetime
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001bac7f9b0"
pin="45e465aba2ce9c3e78ec58c21b79724c065966fb"
start=datetime.datetime.fromisoformat("2026-12-05T00:50:22+00:00").timestamp()
def read(p,cap=65536):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError()
    return json.loads(p.read_bytes())
def exists(p):
    return not p.is_symlink() and p.is_file() and p.stat().st_size>0
def flag(p):
    return 0 if not exists(p) else (1 if p.stat().st_mtime>=start else 2)
def timing(p,key):
    try:
        r=read(p,4096);v=r.get(key)
        return str(v) if r.get("schema")=="TTV-CLI-PHASE-TIMING-V1" and type(v) is int and 0<=v<=10000000 else "X"
    except (ValueError,OSError):return "X"
def main():
    receipts=[spool/"History"/("receipt-"+rid+".json"),spool/"Receipts"/("receipt-"+rid+".json")]
    if not any(exists(p) and (lambda q:q.get("schema")=="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" and q.get("nonce")==rid and q.get("source_commit")==pin and q.get("operation")=="owner-agy-movie" and q.get("result")=="SUCCESS")(read(p)) for p in receipts):return "W_ORIGINAL_UNBOUND"
    inbox=root/"OwnerBridge/inbox"
    r=read(inbox/("g2-"+rid+".library.json"));s=read(inbox/("g2-"+rid+".selected.json"))
    h=r.get("torrent_hash");idx=r.get("file_id")
    if r.get("schema")!="TTV-G2-LIBRARY-RECEIPT-V1" or r.get("request_id")!=rid or r.get("status")!="LIBRARY_READY" or r.get("play") is not True or s.get("schema")!="TTV-G2-SELECTED-RELEASE-V1" or s.get("request_id")!=rid or s.get("selection",{}).get("expected_hash")!=h or r.get("selection_digest")!=hashlib.sha256(json.dumps(s,sort_keys=True,separators=(",",":")).encode()).hexdigest() or not isinstance(h,str) or not re.fullmatch("[a-f0-9]{40}",h) or type(idx) is not int:return "W_LIBRARY_UNBOUND"
    g2=root/"LaptopHostOps"/("agy-movie-"+rid)
    x=read(g2/"result.json",131072);f=x.get("model_final") or {}
    if x.get("request_id")!=rid or x.get("cli_exit")!=0 or x.get("site_evidence")!="SITE_READ" or f.get("request_id")!=rid or f.get("status")!="CANDIDATE_SELECTED" or not str(f.get("candidate",{}).get("magnet","")).startswith("magnet:?"):return "W_G2_RESULT_UNBOUND"
    def summary(run):
        p=run/"agy-stdout.jsonl"
        if not exists(p) or p.stat().st_size>16*1024*1024:raise ValueError()
        raw=p.read_bytes().decode("utf-8-sig").splitlines()
        d=read(run/"cli-event-timing.json",2097152);stamps=d.get("observed_ms")
        if d.get("schema")!="TTV-CLI-EVENT-OBSERVATION-V1" or d.get("complete") is not True or not isinstance(stamps,list) or len(stamps)!=len(raw) or not all(type(v)is int and 0<=v<=10000000 for v in stamps) or stamps!=sorted(stamps):raise ValueError()
        records=[json.loads(line) for line in raw]
        if not all(isinstance(q,dict) for q in records):raise ValueError()
        tools=("list_pages","select_page","navigate_page","evaluate_script","take_snapshot","click","fill","press_key","wait_for")
        def kind(params):
            n=params.get("ToolName") if isinstance(params,dict) else None
            return tools.index(n)+1 if n in tools else 0
        first=None;outs=[];pending=0;byid={};errtype=errtool=0;request_only=[];pre_steps=0;init=0;listtools=0;first_plan=None
        for i,q in enumerate(records):
            step=q.get("step_update");step=step if isinstance(step,dict) else {}
            info=step.get("tool_info");info=info if isinstance(info,dict) else {}
            name=step.get("tool_name")
            ev=q.get("event")
            # Match only explicit structural markers, not text in model messages.
            if first is None:
                pre_steps+=bool(step)
                if ev in ("mcp_initialize","mcp_initialized","mcp_server_started","mcp_server_ready") or name in ("mcp_initialize","mcp_server_start"):init+=1
                if ev in ("tools_list","mcp_tools_list") or name in ("list_tools","mcp_list_tools"):listtools+=1
                if first_plan is None and (ev in ("planner_response","PLANNER_RESPONSE","thinking") or step.get("type") in ("thinking","THOUGHT","planner_response")):first_plan=i
            if name!="call_mcp_tool":continue
            if first is None:first=i
            key=None
            for obj in (info,step,q):
                for k in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId"):
                    v=obj.get(k)
                    if type(v) in (int,str) and v!="":key=(k,str(v));break
                if key is not None:break
            params=info.get("parameters")
            if isinstance(params,dict) and params.get("ToolName"):
                pending=kind(params)
                if key is not None:byid[key]=pending
            error=info.get("error") or step.get("error")
            if "output" not in info and not error:
                request_only.append(i);continue
            n=byid.pop(key,0) if key is not None else pending
            outs.append((i,n))
            if error:
                msg=str(error).lower();errtool=n
                errtype=next((j for j,pat in enumerate((r"pageid.*(?:undefined|required|missing)",r"invalid argument|invalid params|pageid",r"timeout|timed out",r"permission|denied",r"dialog",r"navigation|net::err"),1) if re.search(pat,msg)),9)
            if key is None:pending=0
        if first is None or not outs:raise ValueError()
        gaps=[(stamps[b[0]]-stamps[a[0]],a,b) for a,b in zip(outs,outs[1:])]
        gap,ga,gb=max(gaps,key=lambda v:v[0]) if gaps else (0,(first,0),(first,0))
        between=records[ga[0]+1:gb[0]]
        between_steps=sum(isinstance(q.get("step_update"),dict) for q in between)
        between_mcp=sum(isinstance(q.get("step_update"),dict) and q["step_update"].get("tool_name")=="call_mcp_tool" for q in between)
        return [len(raw),first,stamps[0],stamps[first-1] if first else 0,stamps[first],stamps[outs[0][0]],len(request_only),stamps[request_only[0]] if request_only else "X",pre_steps,init,listtools,stamps[first_plan] if first_plan is not None else "X",len(outs),gap,ga[1],gb[1],stamps[ga[0]],stamps[gb[0]],between_steps,between_mcp,errtool*10+errtype]
    events=[]
    for p in inbox.glob("event-*"):
        if p.suffix not in (".json",".done",".blocked",".review") or p.is_symlink() or not p.is_file() or p.stat().st_mtime<start:continue
        try:q=read(p,4096)
        except (ValueError,OSError):continue
        a=q.get("authorized_selection")
        if not isinstance(a,dict) or a.get("torrent_hash")!=h or a.get("file_index")!=idx:continue
        server=a.get("server_id");fp=q.get("source_fingerprint")
        if q.get("schema")!="TTV-OWNER-VIDEO-EVENT-V4" or not isinstance(server,str) or not isinstance(fp,str) or not re.fullmatch("[a-f0-9]{64}",fp) or hashlib.sha256("\0".join((server,h,str(idx))).encode()).hexdigest()!=fp or p.stem!="event-"+str(q.get("event_id")):continue
        events.append((p,fp))
    fps={fp for _,fp in events}
    if len(fps)>1:return "W_EVENT_FINGERPRINT_AMBIGUOUS"
    counts=[sum(p.suffix==suffix for p,_ in events) for suffix in (".json",".done",".blocked",".review")]
    job=root/"subtitle-trials"/".native-v13"/next(iter(fps)) if fps else None
    if job is not None and job.is_symlink():return "W_NATIVE_UNBOUND"
    flags=[flag(job/n) for n in ("provider.started.json","download.bin","evidence.json","verified.json","terminal.json")] if job is not None else [0]*5
    term=0
    if job is not None and flags[-1]:
        try:term={"PRE_PROVIDER_BLOCKED":1,"ACCESS_BLOCKED":2,"NO_SOURCE":3,"SOURCE_REJECTED":4,"RESULT_UNKNOWN_REVIEW_REQUIRED":5}.get(read(job/"terminal.json",4096).get("status"),9)
        except (OSError,ValueError):term=9
    g1=summary(job) if job is not None and flags[0] else ["X"]*21
    # 21 timing fields + 3 status fields per lane, fixed-width numeric receipt.
    # G2 status: learning revision, candidate, library; G1 status: encoded event counts,
    # artifact freshness flags, terminal class. No private locators or text.
    if any(v>99 for v in counts):return "W_EVENT_COUNT_EXCESS"
    g2m=summary(g2)+[int(x.get("learning",{}).get("revision") or 0),1,1]
    g1m=g1+[sum(v*100**i for i,v in enumerate(counts)),sum(v*10**i for i,v in enumerate(flags)),term]
    return "W_AF8_COMPLETE|"+"_".join(map(str,g2m))+"|"+"_".join(map(str,g1m))
try:print(main())
except Exception:print("W_READ_UNAVAILABLE")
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
