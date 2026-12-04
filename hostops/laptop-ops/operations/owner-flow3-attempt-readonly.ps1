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
rid="000000000000000000000001ba2bb4f5"
pin="c7312d34497d7a150ed1b233648c51a4b773bb37"
start=datetime.datetime.fromisoformat("2026-12-04T17:07:26+00:00").timestamp()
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
    t=g2/"cli-timing.json"
    tail="_G2C"+timing(t,"cli_ms")+"_G2T"+timing(t,"total_observed_ms")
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
    if not events:return "W_E0"+tail
    fps={fp for _,fp in events}
    if len(fps)!=1:return "W_EVENT_FINGERPRINT_AMBIGUOUS"
    fp=next(iter(fps))
    job=root/"subtitle-trials"/".native-v13"/fp
    if job.is_symlink():return "W_NATIVE_UNBOUND"
    if flag(job/"verified.json")!=1 or flag(job/"provider.started.json")!=1 or flag(job/"agy-stdout.jsonl")!=1:return "W_AF6_G1_UNBOUND"
    def summarize(run,expected):
        if timing(run/"cli-timing.json","cli_ms")!=expected:raise ValueError()
        p=run/"agy-stdout.jsonl"
        if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=16*1024*1024:raise ValueError()
        tools=("list_pages","select_page","navigate_page","take_snapshot","click","fill","press_key","wait_for","evaluate_script")
        counts=[0]*len(tools)
        records=bad=errs=stamps=total=maxout=unknown=0
        for line in p.read_text(encoding="utf-8-sig",errors="strict").splitlines():
            if not line.strip():continue
            try:q=json.loads(line)
            except ValueError:bad+=1;continue
            if not isinstance(q,dict):bad+=1;continue
            records+=1
            step=q.get("step_update")
            step=step if isinstance(step,dict) else {}
            info=step.get("tool_info")
            info=info if isinstance(info,dict) else {}
            if any(any(k in d for k in ("timestamp","created_at","createdAt","time","elapsed_ms","duration_ms")) for d in (q,step,info)):stamps+=1
            if step.get("tool_name")!="call_mcp_tool" or not ("output" in info or "error" in info):continue
            params=info.get("parameters")
            params=params if isinstance(params,dict) else {}
            n=params.get("ToolName")
            if n not in tools:unknown+=1;continue
            counts[tools.index(n)]+=1
            if info.get("error"):errs+=1
            v=info.get("output","")
            size=len((v if isinstance(v,str) else json.dumps(v,ensure_ascii=False,separators=(",",":"))).encode("utf-8"))
            total+=size;maxout=max(maxout,size)
        phases=[timing(run/"cli-timing.json",k) for k in ("pre_cli_ms","cli_ms","parse_ms","artifact_observation_ms","learning_ms","owner_handoff_ms","total_observed_ms")]
        prompt=run/"prompt.txt"
        pb=prompt.stat().st_size if exists(prompt) else 0
        return "_".join(map(str,[records,bad,errs,stamps,total,maxout,unknown,pb,*counts,*phases]))
    return "W_AF6_COMPLETE|"+summarize(job,"160813")+"|"+summarize(g2,"126254")
try:print(main())
except Exception:print("W_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='W_READ_UNAVAILABLE'
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1){
    $parts=([string]$lines[0]).Split('|')
    if($parts.Count -eq 3 -and $parts[0] -ceq 'W_AF6_COMPLETE' -and $parts[1] -cmatch '^[0-9X]{1,10}(_[0-9X]{1,10}){23}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
 -and $parts[2] -cmatch '^[0-9X]{1,10}(_[0-9X]{1,10}){23}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
){
        $code=$parts[0];$doc.reason=$code;$doc.g1=$parts[1];$doc.g2=$parts[2]
    }elseif($parts.Count -eq 1 -and $parts[0] -cmatch '^W_[A-Z0-9_]{3,86}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
){$code=$parts[0];$doc.reason=$code}
}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
