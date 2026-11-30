# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b27e0df3'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne '54838cc2947df326976433db5858e54c47a0bc9d' -or $q.schema -cne 'TTV-AGY-MOVIE-CHECK-V1' -or $q.title -cne 'Model Citizen' -or $q.year -ne 2026){throw 'E1_READ_BINDING'}
 $py=@'
import ast,json,re,pathlib,sys,collections
from urllib.parse import urlsplit
run=pathlib.Path(sys.argv[1]);root=run.parent.parent
result=json.loads((run/"result.json").read_text(encoding="utf-8-sig"))
final=result.get("model_final") or {}
status=final.get("status")
s={"CANDIDATE_SELECTED":"C","NO_MATCH":"N","ACCESS_BLOCKED":"A","UNKNOWN":"U"}.get(status,"X")
if final.get("title")!="Model Citizen" or final.get("year")!=2026 or final.get("request_id")!=result["request_id"]:s="X"
release=(final.get("candidate") or {}).get("release") if isinstance(final.get("candidate"),dict) else None
needle=" ".join(release.casefold().split()) if isinstance(release,str) else ""
helper=root/"OwnerBridge/app/poc/p2-sub-discovery/agy_owner_warm_session.py"
tree=ast.parse(helper.read_text(encoding="utf-8-sig"))
ns={"json":json,"re":re,"urlsplit":urlsplit}
exec(compile(ast.Module(body=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in ("_source_page","_page_argument")],type_ignores=[]),str(helper),"exec"),ns)
counts=collections.Counter();pending=None;page=None;byid={}
def ident(st,info,e):
    for obj in (info,st,e):
        for k in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId"):
            v=obj.get(k)
            if type(v) in (str,int) and v!="":return (k,str(v))
    return None
for line in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
    try:e=json.loads(line)
    except ValueError:continue
    if not isinstance(e,dict):continue
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info")
    if not isinstance(info,dict):continue
    key=ident(st,info,e);p=info.get("parameters")
    if isinstance(p,dict) and p.get("ToolName"):
        server=next((p[k] for k in ("ServerName","Server","serverName","server") if k in p),None)
        pending=(p["ToolName"],server,ns["_page_argument"](p))
        if key is not None:byid[key]=pending
        if server=="ttv-browser":
            counts["calls"]+=1
            if pending[0] in ("take_snapshot","evaluate_script"):counts["reads"]+=1
    err=info.get("error") or st.get("error")
    if err:
        counts["errors"]+=1
        if re.search(r"page.?id|select.page|no page",str(err),re.I):counts["pageerr"]+=1
    if "output" not in info and not err:continue
    pair=byid.pop(key,None) if key is not None else pending
    if "output" in info:
        counts["output"]+=1
        if pair is None:counts["unpaired"]+=1
    if pair and pair[1]=="ttv-browser" and not err:
        t,_,pid=pair;out=info.get("output")
        if t=="list_pages":
            ids=[ns["_source_page"](out,h) for h in ("ext.to","www.ext.to")]
            ids=[i for i in ids if i is not None]
            page=ids[0] if len(ids)==1 else None
            if page is not None:counts["listed"]+=1
        elif t in ("take_snapshot","evaluate_script"):
            if isinstance(out,str) and out.strip():
                counts["text"]+=1
                if page is not None and pid==page:
                    counts["bound"]+=1
                    if needle and needle in " ".join(out.casefold().split()):counts["hit"]+=1
            elif isinstance(out,(dict,list)):counts["structured"]+=1
    if pair==pending:pending=None
print("E1_DIAG_"+s+"_C"+str(counts["calls"])+"_R"+str(counts["reads"])+"_O"+str(counts["output"])+"_U"+str(counts["unpaired"])+"_L"+str(counts["listed"])+"_T"+str(counts["text"])+"_J"+str(counts["structured"])+"_B"+str(counts["bound"])+"_H"+str(counts["hit"])+"_E"+str(counts["errors"])+"_P"+str(counts["pageerr"]))
'@
 $tmp=Join-Path $env:TEMP ('ttv-e1-trace-'+$rq.nonce+'.py')
 [IO.File]::WriteAllText($tmp,$py,[Text.UTF8Encoding]::new($false))
 try{
  $out=@(& py -3 -I -B $tmp $run 2>$null)
  if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
 }finally{Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}
}catch{$code='E1_READ_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
