# Exact F3 year regression: offline only; no provider or playback.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re,ast,copy
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001cd3a38a4"
pin="8361b7e2fe9ce8e145650b3f2be79144a47f1202"
def raw(p,cap):
    if not p.is_file() or p.is_symlink() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return p.read_text(encoding="utf-8-sig",errors="strict")
def read(p,cap=4194304):return json.loads(raw(p,cap))
def bind_requested_year(final, request):
    """Keep request identity separate from an observed year when none was requested."""
    if not isinstance(final, dict) or request["year"] is not None:
        return final, None
    observed = final.get("year")
    if observed is not None and (type(observed) is not int or not 1 <= observed <= 9999):
        return final, None
    result = dict(final)
    result["year"] = None
    return result, observed



def main():
    found=False
    for folder in (spool/"History",spool/"Receipts"):
        for p in folder.glob("receipt*.json"):
            try:q=read(p,4096)
            except Exception:continue
            if q.get("schema")=="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" and q.get("nonce")==rid and q.get("source_commit")==pin and q.get("operation")=="owner-agy-movie" and q.get("result")=="SUCCESS":found=True
    if not found:return "F3_YEAR_ORIGINAL_UNBOUND"
    stage=read(spool/"Receipts"/("odyssey-stage-"+rid+".json"),4096)
    if stage.get("nonce")!=rid or stage.get("reason")!="E1_EXTTO_SITE_UNVERIFIED":return "F3_YEAR_STAGE_UNBOUND"
    run=root/"LaptopHostOps"/("agy-movie-"+rid)
    obs=read(run/"result.json",2097152)
    if obs.get("request_id")!=rid or obs.get("site_evidence")!="SITE_UNVERIFIED":return "F3_YEAR_RESULT_UNBOUND"
    final=obs.get("model_final") or {}
    req={"title":"Batman Knightfall Part 2: Knightquest","year":None,"play":True}
    scope={"re":re}
    tree=ast.parse(raw(run/"owner-agy-movie.py",1048576))
    names={"selection_result","site_evidence"}
    nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in names]
    if len(nodes)!=2:return "F3_YEAR_SOURCE_UNBOUND"
    exec(compile(ast.Module(body=nodes,type_ignores=[]),"<saved-validation>","exec"),scope)
    select=scope["selection_result"]
    if select(final,req) is not None:return "F3_YEAR_BEFORE_NOT_REPRODUCED"
    fixed,observed=bind_requested_year(final,req)
    if select(fixed,req)!="CANDIDATE_SELECTED":
        kind="MISSING" if "year" not in final else "NULL" if final["year"] is None else "INT" if type(final["year"]) is int else "STR" if type(final["year"]) is str else "OTHER"
        return "F3_YEAR_AFTER_INVALID_"+kind
    if fixed["candidate"]!=final["candidate"] or fixed["title"]!=final["title"] or fixed["request_id"]!=final["request_id"]:return "F3_YEAR_IDENTITY_CHANGED"
    sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-sub-discovery"))
    from agy_owner_warm_session import _source_page,_page_argument
    records=[]
    for line in raw(run/"agy-stdout.jsonl",16777216).splitlines():
        try:v=json.loads(line)
        except ValueError:continue
        if isinstance(v,dict):records.append(v)
    c=fixed["candidate"]
    if scope["site_evidence"](records,_source_page,_page_argument,c["release"],c["magnet"])!="SITE_READ":return "F3_YEAR_SITE_FAILED"
    for yr in (2024,2025):
        explicit={**req,"year":yr}
        good={**fixed,"year":yr}
        bad={**fixed,"year":yr+1}
        if select(bind_requested_year(good,explicit)[0],explicit)!="CANDIDATE_SELECTED":return "F3_YEAR_EXPLICIT_GOOD_FAILED"
        if select(bind_requested_year(bad,explicit)[0],explicit) is not None:return "F3_YEAR_EXPLICIT_BAD_ACCEPTED"
    for bad in (True,0,10000,"invalid"):
        if select(bind_requested_year({**fixed,"year":bad},req)[0],req) is not None:return "F3_YEAR_MALFORMED_ACCEPTED"
    if select(bind_requested_year({**fixed,"title":"different title"},req)[0],req) is not None:return "F3_YEAR_TITLE_ACCEPTED"
    if select(bind_requested_year({**fixed,"candidate":{**c,"magnet":"invalid"}},req)[0],req) is not None:return "F3_YEAR_LINK_ACCEPTED"
    return "F3_YEAR_REGRESSION_PASS"
try:print(main())
except Exception:print("F3_YEAR_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='F3_YEAR_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^F3_YEAR_[A-Z0-9_]{3,78}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
