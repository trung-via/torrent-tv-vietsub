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
import ast,json,re,pathlib,sys,collections,unicodedata
from urllib.parse import urlsplit
run=pathlib.Path(sys.argv[1]);root=run.parent.parent
result=json.loads((run/"result.json").read_text(encoding="utf-8-sig"))
final=result["model_final"]
if final.get("status")!="CANDIDATE_SELECTED" or final.get("title")!="Model Citizen" or final.get("year")!=2026 or final.get("request_id")!=result["request_id"]:print("E1_BIND_FINAL_INVALID");sys.exit(0)
candidate=final.get("candidate",{})
release=candidate.get("release")
if not isinstance(release,str) or not release.strip():print("E1_BIND_RELEASE_INVALID");sys.exit(0)
def norm(s):return " ".join(unicodedata.normalize("NFKC",s).casefold().split())
needle=norm(release)
helper=root/"OwnerBridge/app/poc/p2-sub-discovery/agy_owner_warm_session.py"
tree=ast.parse(helper.read_text(encoding="utf-8-sig"))
ns={"json":json,"re":re,"urlsplit":urlsplit}
exec(compile(ast.Module(body=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in ("_source_page","_page_argument")],type_ignores=[]),str(helper),"exec"),ns)
rows=[]
for l in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
    try:
        x=json.loads(l)
        if isinstance(x,dict):rows.append(x)
    except ValueError:pass
counts=collections.Counter();pending=None;page=None;byid={}
def ident(st,info,e):
    for obj in (info,st,e):
        for k in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId"):
            v=obj.get(k)
            if type(v) in (str,int) and v!="":return (k,str(v))
    return None
for e in rows:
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
    if "output" not in info:continue
    counts["output"]+=1
    pair=byid.get(key) if key is not None else pending
    if pair is None:counts["unpaired"]+=1
    if pair and pair[1]=="ttv-browser" and not info.get("error") and not st.get("error"):
        t,_,pid=pair;out=info["output"]
        if t=="list_pages":
            ids=[ns["_source_page"](out,h) for h in ("ext.to","www.ext.to")]
            ids=[i for i in ids if i is not None]
            page=ids[0] if len(ids)==1 else None
        elif t in ("take_snapshot","evaluate_script"):
            counts["readout"]+=1
            if t=="evaluate_script":counts["evalout"]+=1
            if t=="take_snapshot":counts["snapout"]+=1
            if isinstance(out,str) and needle in norm(out):
                counts["hit"]+=1
                if page is not None and pid==page:counts["boundhit"]+=1
    if key is not None:byid.pop(key,None)
    if pair==pending:pending=None
# The stage exports only counts, no release names, source links or content.
print("E1_BIND_C"+str(counts["calls"])+"_R"+str(counts["reads"])+"_O"+str(counts["output"])+"_U"+str(counts["unpaired"])+"_S"+str(counts["snapout"])+"_E"+str(counts["evalout"])+"_H"+str(counts["hit"])+"_B"+str(counts["boundhit"]))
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
