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
rid="000000000000000000000001babd9383"
pin="ed3f499b9c19e3d9dde7840968a11c48f654ef9a"
start=datetime.datetime.fromisoformat("2026-12-05T00:11:01+00:00").timestamp()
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
    from urllib.parse import urlsplit
    run=root/"LaptopHostOps"/("agy-movie-"+rid)
    x=read(run/"result.json",131072)
    if x.get("request_id")!=rid or x.get("cli_exit")!=0 or x.get("site_evidence")!="SITE_UNVERIFIED":return "W_AF8_RESULT_UNBOUND"
    f=x.get("model_final") or {}
    c=f.get("candidate") or {}
    label=c.get("release");magnet=c.get("magnet")
    label=" ".join(label.casefold().split()) if isinstance(label,str) else ""
    magnet=magnet if isinstance(magnet,str) and magnet.startswith("magnet:?") else ""
    trace=run/"agy-stdout.jsonl"
    if flag(trace)!=1 or trace.stat().st_size>16*1024*1024:return "W_AF8_TRACE_UNBOUND"
    raw=trace.read_bytes().decode("utf-8-sig").splitlines()
    try:doc=read(run/"cli-event-timing.json",2097152)
    except (OSError,ValueError):doc={}
    stamps=doc.get("observed_ms",[])
    ok=(doc.get("schema")=="TTV-CLI-EVENT-OBSERVATION-V1" and doc.get("complete") is True and isinstance(stamps,list) and len(stamps)==len(raw) and all(type(v)is int and 0<=v<=10000000 for v in stamps) and stamps==sorted(stamps))
    def stamp(i):return stamps[i] if ok and i is not None else "X"
    def page_arg(params):
        vals=[params]
        for k in ("Arguments","arguments","ToolArguments","toolArguments","Args","args","Parameters","parameters"):
            v=params.get(k)
            if isinstance(v,str):
                try:v=json.loads(v)
                except ValueError:continue
            if isinstance(v,dict):vals.append(v)
        return next((v["pageId"] for v in vals if type(v.get("pageId"))is int and v["pageId"]>=0),None)
    def source_page(output,host):
        matches=[]
        if not isinstance(output,str):return None
        for line in output.splitlines():
            row=re.match(r"^\s*(\d+):\s*(.*)$",line)
            if not row:continue
            urls=re.findall(r"https?://[^\s\]\)<>\"']+",row[2],re.I)
            if len(urls)!=1:continue
            try:
                u=urlsplit(urls[0])
                if u.scheme=="https" and u.hostname==host and not u.username and not u.password and u.port in (None,443):matches.append(int(row[1]))
            except ValueError:continue
        return matches[0] if len(matches)==1 else None
    first=finalidx=None;outs=[];counts=[0]*6;bad=parsed=errs=0
    pending=None;byid={};selected=None
    lp=unique=reads=matched=haslabel=hasmag=both=unbound=wrongpage=nonstring=0
    all_label=all_mag=all_both=argerr=0
    names=("list_pages","select_page","navigate_page","evaluate_script","take_snapshot")
    for i,line in enumerate(raw):
        try:q=json.loads(line)
        except ValueError:bad+=1;continue
        if not isinstance(q,dict):bad+=1;continue
        parsed+=1
        if q.get("event")=="result":finalidx=i
        step=q.get("step_update")
        if not isinstance(step,dict) or step.get("tool_name")!="call_mcp_tool":continue
        if first is None:first=i
        info=step.get("tool_info")
        if not isinstance(info,dict):continue
        key=None
        for obj in (info,step,q):
            for k in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId"):
                v=obj.get(k)
                if type(v) in (str,int) and v!="":key=(k,str(v));break
            if key is not None:break
        params=info.get("parameters")
        if isinstance(params,dict) and params.get("ToolName"):
            pending=(params["ToolName"],next((params[k] for k in ("ServerName","Server","serverName","server") if k in params),None),page_arg(params))
            if key is not None:byid[key]=pending
        err=info.get("error") or step.get("error")
        if "output" not in info and not err:continue
        outs.append(i)
        pair=byid.pop(key,None) if key is not None else pending
        n=pair[0] if pair else None
        counts[names.index(n) if n in names else 5]+=1
        if err:
            errs+=1
            if re.search(r"pageid|page id|invalid arguments|invalid params|required argument",str(err),re.I):argerr+=1
        output=info.get("output")
        il=bool(label and isinstance(output,str) and label in " ".join(output.casefold().split()))
        im=bool(magnet and isinstance(output,str) and magnet in output)
        all_label+=il;all_mag+=im;all_both+=il and im
        if not pair or pair[1]!="ttv-browser":unbound+=1
        elif not err:
            if n=="list_pages":
                lp+=1
                pages=[v for h in ("ext.to","www.ext.to") if (v:=source_page(output,h)) is not None]
                selected=pages[0] if len(pages)==1 else None
                unique+=selected is not None
            elif n in ("take_snapshot","evaluate_script"):
                reads+=1
                if selected is None or pair[2]!=selected:wrongpage+=1
                elif not isinstance(output,str) or not output.strip():nonstring+=1
                else:
                    matched+=1;haslabel+=il;hasmag+=im;both+=il and im
        if pair==pending:pending=None
    t=run/"cli-timing.json"
    gap=lambda ids:max((stamps[b]-stamps[a] for a,b in zip(ids,ids[1:])),default=0) if ok else "X"
    a=[timing(t,k) for k in ("cli_ms","pre_cli_ms","total_observed_ms","parse_ms")]
    a += [len(raw),parsed,len(stamps) if isinstance(stamps,list) else 0,int(doc.get("complete") is True),int(ok),stamp(0 if raw else None),stamp(first),stamp(outs[0] if outs else None),stamp(outs[-1] if outs else None),gap(outs),gap(list(range(len(raw)))),stamp(finalidx),len(outs),errs,*counts]
    inbox=root/"OwnerBridge/inbox"
    b=[{"CANDIDATE_SELECTED":1,"NO_MATCH":2,"ACCESS_BLOCKED":3,"UNKNOWN":4}.get(f.get("status"),0),int(f.get("request_id")==rid),int(bool(label)),int(bool(magnet)),lp,unique,reads,matched,haslabel,hasmag,both,unbound,wrongpage,nonstring,all_label,all_mag,all_both,argerr,bad,int(exists(inbox/("g2-"+rid+".selected.json"))),int(exists(inbox/("g2-"+rid+".library.json"))),int(x.get("learning",{}).get("update") is not None),int(x.get("learning",{}).get("revision") or 0),int(bool(x.get("diagnostics",{}).get("faults")))]
    return "W_AF8_COMPLETE|"+"_".join(map(str,a))+"|"+"_".join(map(str,b))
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
