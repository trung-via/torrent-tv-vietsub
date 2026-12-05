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
    from urllib.parse import urlsplit
    p=job/"agy-stdout.jsonl"
    if timing(job/"cli-timing.json","cli_ms")!="160813" or p.is_symlink() or not 0<p.stat().st_size<=16*1024*1024:return "W_AF7_UNBOUND"
    names={"list_pages":"L","select_page":"S","navigate_page":"N","evaluate_script":"E","take_snapshot":"T","click":"C","fill":"F","press_key":"K","wait_for":"W"}
    seq=[];errors=[];nav=[];urls=[]
    for line in p.read_text(encoding="utf-8-sig").splitlines():
        if not line.strip():continue
        q=json.loads(line);step=q.get("step_update") or {};info=step.get("tool_info") or {}
        if step.get("tool_name")!="call_mcp_tool" or not ("output" in info or "error" in info):continue
        params=info.get("parameters") or {};name=params.get("ToolName")
        if name not in names:return "W_AF7_UNKNOWN_TOOL"
        err=info.get("error") or step.get("error")
        seq.append(names[name]+("X" if err else ""))
        if err:
            msg=str(err).lower()
            category=next((label for label,pattern in (("ARG",r"pageid|page id|required argument|invalid argument|invalid params"),("DIALOG",r"dialog is open|dialog"),("PERM",r"permission|denied"),("TIME",r"timed? ?out|timeout"),("JS",r"javascript|referenceerror|typeerror|syntaxerror|evaluation failed"),("NAV",r"navigation|net::err"),("TAB",r"no page|target closed|not selected|no tab"),("ACCESS",r"captcha|403|access blocked")) if re.search(pattern,msg)),"OTHER")
            errors.append(names[name]+str(len(seq))+category)
        if name=="navigate_page":
            args=params
            for key in ("Arguments","arguments","ToolArguments","toolArguments","Args","args","Parameters","parameters"):
                v=params.get(key)
                if isinstance(v,str):
                    try:v=json.loads(v)
                    except ValueError:continue
                if isinstance(v,dict):args=v;break
            url=args.get("url")
            if not isinstance(url,str):nav.append("U");continue
            if url not in urls:urls.append(url)
            nav.append(str(urls.index(url)+1))
    if len(seq)!=11 or len(errors)!=1 or len(nav)!=4:return "W_AF7_TRACE_DRIFT"
    return "W_AF7_"+''.join(seq)+"_ERR"+''.join(errors)+"_NAV"+''.join(nav)
try:print(main())
except Exception:print("W_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='W_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^W_[A-Z0-9_]{3,86}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
