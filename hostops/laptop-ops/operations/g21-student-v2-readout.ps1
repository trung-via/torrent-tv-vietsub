Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v4-log-readout-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,os,json,re,hashlib,subprocess,time,uuid
root,spool,run=map(pathlib.Path,sys.argv[1:4])
nonce=sys.argv[4]
started=time.monotonic()
def write(p,v): p.write_text(json.dumps(v,ensure_ascii=True,sort_keys=True),encoding="utf-8")
def finish(status,**extra):
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",PORT:9556,METADATA_ONLY:1,PRODUCTION_CHANGED:0"]
    vals={"elapsed_ms":round((time.monotonic()-started)*1000),**extra}
    for i,(k,v) in enumerate(vals.items(),1):
        v=str(v).upper()
        if not re.fullmatch("[A-Z0-9_]{1,180}",v):v="UNOBSERVED"
        lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{v}")
    write(run/"V4_LOG_READOUT.json",{"status":status,**vals})
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    print("G21_V4_9556_"+status)
def read(p):
    return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    import datetime,collections
    begin=datetime.datetime(2026,11,29,14,54,20,tzinfo=datetime.timezone.utc).timestamp()
    end=datetime.datetime(2026,11,29,14,55,58,tzinfo=datetime.timezone.utc).timestamp()
    prior=[]
    for p in (spool/"History").glob("request-*.json"):
        try:
            req=read(p);n=req.get("nonce","")
            if req.get("source_commit")!="910e4f89355cad89275dbf4904850931e8f2c65c" or not re.fullmatch("[a-f0-9]{32}",n) or not begin<=req.get("requested_utc_epoch",0)<=end:continue
            rec=read(spool/"History"/("receipt-"+n+".json"))
            if rec.get("source_commit")!=req["source_commit"] or rec.get("nonce")!=n or rec.get("result")!="SUCCESS":continue
            report=read(root/("g21-v4-9556-acceptance-"+n)/"V4_NATIVE_RESULT.json")
            if report.get("status")=="OBSERVED" and report.get("agy_calls")==1 and report.get("source_sha","").lower()=="fa87456cb9e105769d3e727dbdcbc38716cefdd0" and report.get("outcome")=="MATCH_FOUND" and report.get("elapsed_ms")==82399:prior.append(n)
        except (OSError,ValueError,TypeError):continue
    if len(prior)!=1:return finish("PRIOR_RECEIPT_UNVERIFIED",agy_calls=0)
    cache=root.parent/"subtitle-trials"/"movie-discovery"/".native-v13"
    matches=[]
    for p in cache.glob("g2-*/completed.json"):
        try:
            if not begin<=p.stat().st_mtime<=end:continue
            doc=read(p);req=read(p.parent/"request.json")
            rows=doc.get("results",[])
            if len(rows)!=1 or doc.get("status")!="COMPLETE" or doc.get("clean_exit") is not True:continue
            r=rows[0];q=r.get("query",{})
            if q.get("title")!="Heart of the Beast" or q.get("year")!=2026 or q.get("select_release") or q.get("play"):continue
            if req.get("source_url")!="https://ext.to/" or doc.get("owner_request_id")!=req.get("owner_request_id") or p.parent.name!="g2-"+doc["owner_request_id"] or r.get("owner_request_id")!=doc["owner_request_id"]:continue
            if r.get("status")!="MATCH_FOUND" or len(r.get("candidates",[]))!=5 or not re.fullmatch("[a-f0-9]{32}",r.get("turn_request_id","")):continue
            t=p.parent/r["turn_request_id"]/"agy-stdout.jsonl"
            if t.is_file() and not t.is_symlink() and 0<t.stat().st_size<=16*1024*1024:matches.append((r,t))
        except (OSError,ValueError,TypeError,KeyError):continue
    if len(matches)!=1:return finish("JOURNAL_UNVERIFIED",agy_calls=0,matches=len(matches))
    row,trace=matches[0]
    data=trace.read_bytes()
    records=[json.loads(l) for l in data.decode("utf-8").splitlines() if l.strip()]
    finals=[];seq=[];pending=None;other=0;events=collections.Counter()
    allowed={"list_pages","select_page","navigate_page","take_snapshot","click","fill","press_key","wait_for","evaluate_script"}
    for e in records:
        if not isinstance(e,dict):continue
        ev=e.get("event")
        if isinstance(ev,str) and re.fullmatch("[a-z_]{1,32}",ev):events[ev]+=1
        st=e.get("step_update")
        if isinstance(st,dict) and st.get("tool_name"):
            if st["tool_name"]!="call_mcp_tool":other+=1;continue
            info=st.get("tool_info") or {}
            if not isinstance(info,dict):continue
            p=info.get("parameters")
            if isinstance(p,dict) and p.get("ToolName"):
                name=p["ToolName"];args=next((p[k] for k in ("Arguments","arguments","ToolArguments","toolArguments","Args","args","Parameters","parameters") if isinstance(p.get(k),dict)),{})
                pid=args.get("pageId",p.get("pageId"))
                pending=(name if name in allowed else "OTHER",type(pid) is int)
            if "output" in info or info.get("error"):
                name,numeric=pending or ("UNBOUND",False)
                out=info.get("output")
                seq.append((name,int(bool(info.get("error") or st.get("error"))),int(numeric),len(str(out))))
                pending=None
        if ev=="result" and isinstance(e.get("result"),dict):
            f=e["result"].get("response")
            if isinstance(f,str):finals.append(f.strip())
    if len(finals)!=1 or len(seq)!=5 or other!=0:return finish("TRACE_COUNTS_UNVERIFIED",agy_calls=0)
    f=finals[0];fence=re.fullmatch(r"\x60{3}(?:json)?\s*(.*?)\s*\x60{3}",f,re.S)
    payload=json.loads(fence[1] if fence else f)
    if payload.get("request_id")!=row["turn_request_id"] or payload.get("status")!=row["status"] or payload.get("candidates")!=row["candidates"]:return finish("FINAL_BINDING_UNVERIFIED",agy_calls=0)
    # Export only typed summaries, not raw website output, URLs, identifiers or tool arguments.
    result={"agy_calls":0,"prior_bound":1,"trace_lines":len(records),"trace_bytes":len(data),"final_chars":len(f),"final_count":len(finals),"mcp_outcomes":len(seq),"other_tools":other,"clean_exit":1,"request_bound":1,"order_preserved":1}
    stderr=trace.parent/"agy-stderr.txt"
    result["stderr_bytes"]=stderr.stat().st_size if stderr.is_file() else -1
    for i,(name,error,numeric,chars) in enumerate(seq,1):
        result["mcp"+str(i)]=name.upper()+"_ERR_"+str(error)+"_NUMPAGE_"+str(numeric)+"_OUTCHARS_"+str(chars)
    for i,c in enumerate(payload["candidates"],1):
        if not isinstance(c,dict):return finish("ROW_UNVERIFIED",agy_calls=0)
        title=c.get("title");year=c.get("year")
        exact=isinstance(title,str) and " ".join(title.casefold().split())=="heart of the beast" and type(year) is int and year==2026
        resolution=c.get("resolution");codec=c.get("codec")
        resolution=resolution.upper() if resolution in ("720p","1080p","2160p") else "NULL"
        codec=codec if codec in ("H264","H265","AV1","VP9") else "NULL"
        size=c.get("size_mb");seeds=c.get("seeds")
        size=str(size) if type(size) is int and 0<=size<=100000000 else "NULL"
        seeds=str(seeds) if type(seeds) is int and 0<=seeds<=100000000 else "NULL"
        result["row"+str(i)]="EXACT_"+str(int(exact))+"_RES_"+resolution+"_CODEC_"+codec+"_SIZE_MB_"+size+"_SEEDS_"+seeds
    result["snapshot_count"]=int((trace.parent/"captured-snapshot.json").exists())
    finish("V4_TRACE_READ",**result)

try:main()
except Exception as e:
    (run/"error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    finish("LOCAL_ERROR",error_kind=type(e).__name__)

'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
