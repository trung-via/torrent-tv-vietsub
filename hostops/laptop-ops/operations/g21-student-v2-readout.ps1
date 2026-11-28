Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('NativeBrowserTest\g21-r7-recipe-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import os,sys,pathlib,json,re,time,queue,threading,subprocess,shutil,hashlib
root,spool,run=map(pathlib.Path,sys.argv[1:4])
nonce=sys.argv[4]
source="c53d426a89c62b8f0116e61fd2a6a8b33aef68fb"
def read(p,limit=16777216):
    if not p.is_file() or p.is_symlink() or p.stat().st_size>limit:raise ValueError("FILE_BOUND")
    return p.read_text(encoding="utf-8-sig")
def obj(p):return json.loads(read(p))
def write(p,v):p.write_text(json.dumps(v,ensure_ascii=True,indent=2),encoding="utf-8")
def ms(t,start):return round((t-start)*1000)
def bound(source,prefix):
    ids=set()
    for p in (spool/"History").glob("receipt-*.json"):
        try:r=obj(p)
        except (OSError,ValueError):continue
        n=r.get("nonce","")
        if r.get("source_commit")==source and r.get("result")=="SUCCESS" and re.fullmatch("[a-f0-9]{32}",str(n)):
            q=obj(spool/"History"/("request-"+n+".json"))
            if q.get("nonce")==n and q.get("source_commit")==source:ids.add(n)
    if len(ids)!=1:raise ValueError("R7_RECEIPT_UNRESOLVED")
    return root/"NativeBrowserTest"/(prefix+next(iter(ids)))
def main():
    cold=bound("c53d426a89c62b8f0116e61fd2a6a8b33aef68fb","g21-r6-mcp-")
    warm=bound("acea72596eb46bc4e56658d430431182bc643ac8","g21-r6-persistent-")
    old=obj(cold/"r6-metrics.json");new=obj(warm/"r6-metrics.json")
    if not isinstance(old,list) or len(old)!=2 or not isinstance(new,list) or len(new)!=4:return "G21_R7_METRICS_UNVERIFIED"
    lines=[];private=[];idx=1
    allowed=("list_pages","select_page","evaluate_script","take_snapshot","navigate_page","click","new_page","wait_for","get_console_message","list_console_messages","list_network_requests","get_network_request","take_screenshot","fill","press_key")
    # Inspect only actual tool metadata, never export raw text, URLs, ids, or arguments.
    def tool(info):
        hits=[]
        def visit(v,depth=0):
            if depth>4:return
            if isinstance(v,dict):
                for k,x in v.items():
                    if k.lower() not in ("output","error","response","result","content","text"):
                        visit(x,depth+1)
            elif isinstance(v,list):
                for x in v:visit(x,depth+1)
            elif isinstance(v,str):
                for name in allowed:
                    if v==name or re.search(r"(?:^|[./: _-])"+name+r"$",v):hits.append(name.upper())
        visit(info)
        return hits[0] if len(set(hits))==1 else "UNKNOWN"
    for case,folder,turn,metric,expected in (
        ("COLD_A",cold/"COLD_A",1,old[0],(42654,67767,6,1)),
        ("COLD_B",cold/"COLD_B",1,old[1],(39872,62479,6,1)),
        ("WARM_A",warm/"PERSISTENT",1,new[2],(41562,80614,6,1)),
        ("WARM_B",warm/"PERSISTENT",2,new[3],(36746,49502,3,0))):
        raw=read(folder/"stdout.jsonl").splitlines()
        ts=[json.loads(x) for x in read(folder/"arrivals.jsonl").splitlines()]
        events=[]
        for l in raw:
            try:e=json.loads(l)
            except ValueError:continue
            if isinstance(e,dict):events.append(e)
        if len(events)!=len(ts) or any(t.get("event")!=e.get("event") for t,e in zip(ts,events)):return "G21_R7_TRACE_DRIFT"
        first=None;final=None;outs=0;errs=0;updates=[];seq=[];pending={};last_tool="UNKNOWN"
        for e,t in zip(events,ts):
            if t.get("turn")!=turn:continue
            ms=t["elapsed_ms"];st=e.get("step_update")
            if isinstance(st,dict) and st.get("tool_name")=="call_mcp_tool":
                if first is None:first=ms
                info=st.get("tool_info") or {}
                if not isinstance(info,dict):info={}
                name=tool(info)
                if name!="UNKNOWN":last_tool=name
                bad=bool(info.get("error") or st.get("error"));out="output" in info
                if bad:errs+=1
                if out:outs+=1
                kind="ERROR" if bad else "OUTPUT" if out else "UPDATE"
                actual=name if name!="UNKNOWN" else last_tool
                # Parameter-type diagnostics only; do not leak parameter values.
                param=info.get("parameters",info.get("arguments",info.get("input",{})))
                if isinstance(param,str):
                    try:param=json.loads(param)
                    except ValueError:param={}
                def paramtype(v):
                    if isinstance(v,dict):
                        for k,x in v.items():
                            if k.casefold().replace("_","")=="pageid":return "NUMBER" if type(x) in (int,float) else "STRING" if isinstance(x,str) else "OTHER"
                        for x in v.values():
                            y=paramtype(x)
                            if y!="UNOBSERVED":return y
                    if isinstance(v,list):
                        for x in v:
                            y=paramtype(x)
                            if y!="UNOBSERVED":return y
                    return "UNOBSERVED"
                ptype=paramtype(param)
                err=json.dumps([info.get("error"),st.get("error"),info.get("output") if bad else None],ensure_ascii=True)
                flags=[k for k,pat in (("INVALID_ARGUMENT",r"invalid argument|invalid parameter|validation error"),("PAGE_ID",r"page.?id"),("NUMBER",r"number|integer"),("STRING",r"string"),("MISSING",r"missing|required"),("TIMEOUT",r"timeout|timed out"),("NOT_FOUND",r"not found|no such"),("SCHEMA",r"schema|zod")) if bad and re.search(pat,err,re.I)]
                updates.append({"ms":ms,"tool":actual,"direct_name":name,"kind":kind,"has_output":out,"page_id_type":ptype,"flags":flags,"metadata_keys":list(info)})
                if out or bad:seq.append(actual+("_ERROR" if bad else "_OK"))
            if e.get("event")=="result" and isinstance(e.get("result"),dict):final=ms;break
        observed=(first,final,outs,errs)
        if observed!=expected or observed!=tuple(metric.get(k) for k in ("first","final","outcomes","errors")):return "G21_R7_METRIC_DRIFT"
        lines.append(f"G21_FULL_R2_A{idx}=CASE:{case},FIRST_MCP_MS:{first},FINAL_MS:{final},OUTCOMES:{outs},ERRORS:{errs},UPDATES:{len(updates)},RECIPE:{'+'.join(seq) or 'UNKNOWN'}")
        idx+=1
        for u in updates:
            if idx>90:return "G21_R7_REPORT_BOUND"
            lines.append(f"G21_FULL_R2_A{idx}=CASE:{case},MS:{u['ms']},TOOL:{u['tool']},DIRECT:{int(u['direct_name']!='UNKNOWN')},KIND:{u['kind']},OUTPUT:{int(u['has_output'])},PAGE_ID_TYPE:{u['page_id_type']},ERROR:{'+'.join(u['flags']) or 'NONE'}")
            idx+=1
        private.append({"case":case,"updates":updates,"sequence":seq})
    write(run/"r7-recipe-index.json",private)
    lines.append("G21_FULL_R2_SUMMARY=BOUND:1,CASES:4,AGY_CALLS:0")
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    return "G21_R7_RECIPE_READOUT_READY"
try:print(main())
except Exception:
    import traceback
    (run/"private-error.txt").write_text(traceback.format_exc(),encoding="utf-8")
    print("G21_INIT_STUDY_LOCAL_ERROR")
'@
$f=Join-Path $run 'study.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_INIT_STUDY_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
