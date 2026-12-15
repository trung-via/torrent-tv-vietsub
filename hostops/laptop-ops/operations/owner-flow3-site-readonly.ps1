# Exact F3 site observation audit; no provider, playback or settings changes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re,collections
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001cd3a38a4"
pin="8361b7e2fe9ce8e145650b3f2be79144a47f1202"
def raw(p,cap):
    if not p.is_file() or p.is_symlink() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return p.read_text(encoding="utf-8-sig",errors="strict")
def read(p,cap=4194304):return json.loads(raw(p,cap))
def main():
    found=False
    for folder in (spool/"History",spool/"Receipts"):
        for p in folder.glob("receipt*.json"):
            try:q=read(p,4096)
            except Exception:continue
            if q.get("schema")=="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" and q.get("nonce")==rid and q.get("source_commit")==pin and q.get("operation")=="owner-agy-movie" and q.get("result")=="SUCCESS":found=True
    if not found:return "F3_SITE_ORIGINAL_UNBOUND"
    stage=read(spool/"Receipts"/("odyssey-stage-"+rid+".json"),4096)
    if stage.get("nonce")!=rid or stage.get("reason")!="E1_EXTTO_SITE_UNVERIFIED":return "F3_SITE_STAGE_UNBOUND"
    run=root/"LaptopHostOps"/("agy-movie-"+rid)
    obs=read(run/"result.json",2097152)
    if obs.get("request_id")!=rid or obs.get("site_evidence")!="SITE_UNVERIFIED":return "F3_SITE_RESULT_UNBOUND"
    final=obs.get("model_final") or {}
    status={"CANDIDATE_SELECTED":"C","NO_MATCH":"N","ACCESS_BLOCKED":"B","UNKNOWN":"U"}.get(final.get("status"),"X")
    c=collections.Counter()
    last=("","",None); pending={}
    denial=re.compile(r"access denied|403 forbidden|verify (?:you are|that you are) human|making sure you.re not a bot|anti.bot challenge|just a moment|captcha",re.I)
    def pageid(p):
        for v in [p]+[p.get(k) for k in ("Arguments","arguments","ToolArguments","toolArguments","Args","args","Parameters","parameters")]:
            if isinstance(v,str):
                try:v=json.loads(v)
                except ValueError:continue
            if isinstance(v,dict) and type(v.get("pageId")) is int:return v["pageId"]
        return None
    for line in raw(run/"agy-stdout.jsonl",16777216).splitlines():
        try:e=json.loads(line)
        except ValueError:continue
        s=e.get("step_update")
        if not isinstance(s,dict) or s.get("tool_name")!="call_mcp_tool":continue
        i=s.get("tool_info")
        if not isinstance(i,dict):continue
        key=next(((k,str(o[k])) for o in (i,s,e) for k in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId") if type(o.get(k)) in (int,str) and o[k]!=""),None)
        p=i.get("parameters")
        if isinstance(p,dict) and p.get("ToolName"):
            last=(p["ToolName"],next((p[k] for k in ("ServerName","Server","serverName","server") if k in p),None),pageid(p))
            if key is not None:pending[key]=last
        err=i.get("error") or s.get("error")
        if "output" not in i and not err:continue
        name,server,page=pending.pop(key,last) if key is not None else last
        c["total"]+=1
        if err:
            c["err"]+=1
            c["perm"]+=bool(re.search("permission|denied permission",str(err),re.I))
            continue
        o=i.get("output")
        if not isinstance(o,str):
            c["nonstr"]+=1
            continue
        if not o.strip():continue
        c["out"]+=1
        if server=="ttv-browser":c["server"]+=1
        if name=="list_pages":
            c["list"]+=1
            if re.search(r"(?im)^\s*\d+:\s*.*https://(?:www\.)?ext\.to(?:[/\s]|$)",o):c["source"]+=1
        if name in ("evaluate_script","take_snapshot"):
            c["read"]+=1
            c["page"]+=page is not None
            c["challenge"]+=bool(denial.search(o))
        if name=="navigate_page":c["nav"]+=1
    faults=obs.get("diagnostics",{}).get("faults",[])
    c["fault"]=int("E1_MCP_PERMISSION_DENIED" in faults)
    c["snapshot"]=int(bool(obs.get("diagnostics",{}).get("snapshot_without_inline_output")))
    # Count only; no title, URLs, content, identifiers or tool payloads leave Windows.
    return "F3_SITE_"+status+"_"+"_".join(str(min(c[k],999)) for k in ("total","out","err","perm","server","list","source","read","page","challenge","nav","nonstr","fault","snapshot"))
try:print(main())
except Exception:print("F3_SITE_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='F3_SITE_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^F3_SITE_[A-Z0-9_]{3,80}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
