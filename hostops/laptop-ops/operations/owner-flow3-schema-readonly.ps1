# Exact F3 final result validation audit; no provider or playback.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re,ast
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
    if not found:return "F3_SCHEMA_ORIGINAL_UNBOUND"
    stage=read(spool/"Receipts"/("odyssey-stage-"+rid+".json"),4096)
    if stage.get("nonce")!=rid or stage.get("reason")!="E1_EXTTO_SITE_UNVERIFIED":return "F3_SCHEMA_STAGE_UNBOUND"
    run=root/"LaptopHostOps"/("agy-movie-"+rid)
    obs=read(run/"result.json",2097152)
    if obs.get("request_id")!=rid or obs.get("site_evidence")!="SITE_UNVERIFIED":return "F3_SCHEMA_RESULT_UNBOUND"
    final=obs.get("model_final") or {}
    # Reconstruct exact authenticated input from the pinned original command.
    request={"title":"Batman Knightfall Part 2: Knightquest","year":None,"play":True}
    candidate=final.get("candidate")
    if not isinstance(candidate,dict):return "F3_SCHEMA_CANDIDATE_INVALID"
    fields={"release","resolution","seeds","size_mb","codec","magnet"}
    scope={"re":re}
    # Execute only the two pure validation functions from the exact saved script.
    tree=ast.parse(raw(run/"owner-agy-movie.py",1048576))
    names={"selection_result","site_evidence"}
    nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in names]
    if len(nodes)!=2:return "F3_SCHEMA_SOURCE_UNBOUND"
    exec(compile(ast.Module(body=nodes,type_ignores=[]),"<saved-validation>","exec"),scope)
    status=scope["selection_result"](final,request)
    errors=[]
    if final.get("title")!=request["title"]:errors.append("TITLE")
    if "year" not in final or final["year"] is not None:errors.append("YEAR")
    if final.get("status")!="CANDIDATE_SELECTED":errors.append("STATUS")
    if set(candidate)!=fields:errors.append("FIELDS")
    label=candidate.get("release");magnet=candidate.get("magnet")
    if not isinstance(label,str) or not label.strip() or len(label)>512:errors.append("RELEASE")
    if not isinstance(magnet,str) or not magnet.startswith("magnet:?") or len(magnet)>16384:errors.append("LINK")
    for field in ("resolution","seeds","size_mb"):
        val=candidate.get(field)
        if val is not None and (type(val) is not int or val<0):
            kind="FLOAT" if type(val) is float else "STR" if type(val) is str else "OTHER"
            errors.append(field.upper()+"_"+kind)
    codec=candidate.get("codec")
    if codec is not None and (not isinstance(codec,str) or not codec.strip() or len(codec)>80):errors.append("CODEC")
    sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-sub-discovery"))
    from agy_owner_warm_session import _source_page,_page_argument
    records=[]
    for line in raw(run/"agy-stdout.jsonl",16777216).splitlines():
        try:v=json.loads(line)
        except ValueError:continue
        if isinstance(v,dict):records.append(v)
    a=scope["site_evidence"](records,_source_page,_page_argument,label if status=="CANDIDATE_SELECTED" else None,magnet if status=="CANDIDATE_SELECTED" else None)
    b=scope["site_evidence"](records,_source_page,_page_argument,label,magnet)
    return "F3_SCHEMA_"+("VALID" if status=="CANDIDATE_SELECTED" else "INVALID")+"_A"+str(int(a=="SITE_READ"))+"_B"+str(int(b=="SITE_READ"))+"_"+("_".join(errors) or "NONE")
try:print(main())
except Exception:print("F3_SCHEMA_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='F3_SCHEMA_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^F3_SCHEMA_[A-Z0-9_]{3,78}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
