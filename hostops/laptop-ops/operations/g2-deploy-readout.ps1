# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b2642cf8'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne '36dc9faf31804e947e00a71fe006c956ebbe09eb' -or $q.schema -cne 'TTV-AGY-MOVIE-CHECK-V1' -or $q.title -cne 'Model Citizen' -or $q.year -ne 2026){throw 'E1_READ_BINDING'}
 $py=@'
import ast,json,re,pathlib,sys,collections
from urllib.parse import urlsplit
run=pathlib.Path(sys.argv[1]);root=run.parent.parent
result=json.loads((run/"result.json").read_text(encoding="utf-8-sig"))
rows=[]
for l in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
    try:
        x=json.loads(l)
        if isinstance(x,dict):rows.append(x)
    except ValueError:pass
# Reuse actual installed page parsing helpers without executing provider code.
helper=root/"OwnerBridge/app/poc/p2-sub-discovery/agy_owner_warm_session.py"
tree=ast.parse(helper.read_text(encoding="utf-8-sig"))
ns={"json":json,"re":re,"urlsplit":urlsplit}
exec(compile(ast.Module(body=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in ("_source_page","_page_argument")],type_ignores=[]),str(helper),"exec"),ns)
page=ns["_source_page"];arg=ns["_page_argument"]
final=result.get("model_final")
kind="NONE"
if isinstance(final,dict):
    status=final.get("status")
    kind={"CANDIDATE_SELECTED":"CAND","NO_MATCH":"NO","UNKNOWN":"UNK","ACCESS_BLOCKED":"DENY","MATCH_FOUND":"MATCH"}.get(status,"OTHER")
    if kind=="CAND":
        c=final.get("candidate")
        kind="CAND" if isinstance(c,dict) and set(c)=={"release","resolution","seeds","size_mb","codec"} and isinstance(c["release"],str) and c["release"].strip() else "BAD"
        if final.get("title")!="Model Citizen" or final.get("year")!=2026 or final.get("request_id")!=result.get("request_id"):kind="BAD"
pending=None;page_id=None;counts=collections.Counter();errors=[]
for e in rows:
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info")
    if not isinstance(info,dict):continue
    p=info.get("parameters")
    if isinstance(p,dict) and p.get("ToolName"):
        t=p["ToolName"];server=next((p[k] for k in ("ServerName","Server","serverName","server") if k in p),None)
        pending=(t,server,arg(p))
        if server=="ttv-browser":counts[t]+=1
    err=info.get("error") or st.get("error")
    if err:
        er=json.dumps(err,ensure_ascii=True).lower()
        if re.search(r"page.?id|page id|no selected page",er):errors.append("ID")
        elif re.search(r"denied|forbidden|captcha|403",er):errors.append("DENY")
        else:errors.append("OTHER")
    if "output" not in info:continue
    out=info["output"]
    if pending and pending[1]=="ttv-browser" and not err:
        if pending[0]=="list_pages":
            ids=[page(out,h) for h in ("ext.to","www.ext.to")]
            ids=[i for i in ids if i is not None]
            if len(ids)==1:page_id=ids[0];counts["boundlist"]+=1
        elif pending[0]=="take_snapshot":
            counts["snapout"]+=1
            if page_id is not None and pending[2]==page_id:counts["bound"]+=1
    pending=None
e=errors[0] if len(set(errors))==1 else ("MULTI" if errors else "NONE")
print("E1_NEW_"+kind+"_ERR_"+e+"_L"+str(counts["boundlist"])+"_S"+str(counts["take_snapshot"])+"_O"+str(counts["snapout"])+"_B"+str(counts["bound"]))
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
