Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-9556-acceptance-audit-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,datetime,collections
root,spool,run=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def write(p,v):p.write_text(json.dumps(v,ensure_ascii=True,sort_keys=True),encoding="utf-8")
def finish(status,**data):
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",READ_ONLY:1,AGY_CALLS:0"]
    for i,(k,v) in enumerate(data.items(),1):
        s=str(v).upper()
        if not re.fullmatch("[A-Z0-9_:+,]{1,200}",s):s="UNOBSERVED"
        lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{s}")
    write(run/"audit-result.json",{"status":status,**data})
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    print("G21_V3_ACCEPTANCE_AUDIT_"+status)
def norm(s):return " ".join(s.casefold().split())
def main():
    start=datetime.datetime(2026,11,29,13,45,45,tzinfo=datetime.timezone.utc).timestamp()
    end=datetime.datetime(2026,11,29,13,47,15,tzinfo=datetime.timezone.utc).timestamp()
    hits=[]
    for p in root.glob("g21-v3-9556-acceptance-*/V3_NATIVE_RESULT.json"):
        if not start<=p.stat().st_mtime<=end:continue
        d=read(p)
        if d.get("status")=="OBSERVED" and d.get("elapsed_ms")==72153 and d.get("outcome")=="NO_EXACT_MATCH_REPORTED" and d.get("agy_calls")==1 and d.get("snapshot_count")==1:hits.append(p)
    if len(hits)!=1:return finish("PROBE_UNVERIFIED",matches=len(hits))
    parent=root.parent/"subtitle-trials"/"movie-discovery"/".native-v13"
    hits=[]
    for p in parent.glob("g2-*/completed.json"):
        if not start<=p.stat().st_mtime<=end:continue
        d=read(p); rows=d.get("results")
        if not isinstance(rows,list) or len(rows)!=1 or rows[0].get("status")!="NO_EXACT_MATCH_REPORTED":continue
        q=rows[0].get("query",{})
        if q.get("title")!="Heart of the Beast" or q.get("year")!=2026:continue
        ts=list(p.parent.glob("*/captured-snapshot.json"))
        if len(ts)!=1:continue
        snap=ts[0];trace=snap.parent/"agy-stdout.jsonl";req=p.parent/"request.json"
        if not trace.is_file() or not req.is_file() or trace.stat().st_size>16*1024*1024 or snap.stat().st_size>16*1024*1024:continue
        if read(req).get("owner_request_id")!=d.get("owner_request_id"):continue
        if rows[0].get("turn_request_id")!=snap.parent.name:continue
        payload=read(snap)
        if payload.get("request_id")!=snap.parent.name:continue
        hits.append((p,d,snap,trace,payload,rows[0]))
    if len(hits)!=1:return finish("JOURNAL_UNVERIFIED",matches=len(hits))
    p,d,snap,trace,payload,row=hits[0]
    if set(payload)!={"request_id","status","candidates"} or not isinstance(payload["candidates"],list):return finish("SCHEMA_UNVERIFIED")
    counts=collections.Counter()
    for c in payload["candidates"]:
        if not isinstance(c,dict):counts["invalid_row"]+=1;continue
        title=c.get("title");year=c.get("year")
        title_ok=isinstance(title,str) and norm(title)==norm("Heart of the Beast")
        year_ok=type(year) is int and year==2026
        counts["exact_both"]+=int(title_ok and year_ok)
        counts["title_mismatch"]+=int(not title_ok)
        counts["title_missing"]+=int(not isinstance(title,str) or not title.strip())
        counts["year_missing"]+=int(year is None)
        counts["year_wrong_type"]+=int(year is not None and type(year) is not int)
        counts["year_conflict"]+=int(type(year) is int and year!=2026)
        counts["title_ok_year_invalid"]+=int(title_ok and not year_ok)
        counts["year_ok_title_invalid"]+=int(year_ok and not title_ok)
    events=[json.loads(x) for x in trace.read_text(encoding="utf-8").splitlines() if x.strip()]
    seq=[];tool="UNKNOWN";finals=[];err=0
    allowed={"list_pages","select_page","evaluate_script","take_snapshot","navigate_page","click","fill","press_key","wait_for"}
    for e in events:
        if not isinstance(e,dict):continue
        st=e.get("step_update")
        if isinstance(st,dict) and st.get("tool_name")=="call_mcp_tool":
            i=st.get("tool_info")
            if isinstance(i,dict):
                args=i.get("parameters")
                if isinstance(args,dict) and args.get("ToolName"):tool=args["ToolName"] if args["ToolName"] in allowed else "OTHER"
                if "output" in i or i.get("error"):
                    failed=bool(i.get("error") or st.get("error"));err+=int(failed);seq.append(tool+("_ERROR" if failed else "_OK"));tool="UNKNOWN"
        if e.get("event")=="result" and isinstance(e.get("result"),dict):finals.append(str(e["result"].get("response","")).strip())
    if len(seq)!=4 or err!=0 or finals!=["SNAPSHOT_RECEIVED"]:return finish("TRACE_UNVERIFIED",mcp_count=len(seq),errors=err)
    result={"raw_status":payload["status"],"raw_count":len(payload["candidates"]),"processed_status":row.get("status"),"processed_count":len(row.get("candidates",[])),"request_bound":1,"mcp_count":len(seq),"mcp_errors":err,"final_ack":1,"clean_exit":int(bool(d.get("clean_exit")))}
    for k in ("exact_both","title_mismatch","title_missing","year_missing","year_wrong_type","year_conflict","title_ok_year_invalid","year_ok_title_invalid","invalid_row"):result[k]=counts[k]
    for i,v in enumerate(seq,1):result["mcp"+str(i)]=v
    # No original candidate contents, locator, release or source text leaves the host.
    finish("BOUND",**result)
try:main()
except Exception as e:finish("LOCAL_ERROR",error_kind=type(e).__name__)

'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
