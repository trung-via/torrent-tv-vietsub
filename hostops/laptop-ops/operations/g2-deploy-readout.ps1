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
import ast,json,re,pathlib,sys,os,hashlib,unicodedata
from urllib.request import Request,build_opener,ProxyHandler,HTTPRedirectHandler
run=pathlib.Path(sys.argv[1]);root=run.parent.parent
result=json.loads((run/"result.json").read_text(encoding="utf-8-sig"));f=result.get("model_final")
if not isinstance(f,dict) or f.get("status")!="CANDIDATE_SELECTED" or f.get("title")!="Model Citizen" or f.get("year")!=2026 or f.get("request_id")!=result.get("request_id"):
    print("E2_LOCAL_CANDIDATE_INVALID");sys.exit(0)
candidate=f.get("candidate",{})
if not isinstance(candidate,dict) or not isinstance(candidate.get("release"),str) or not candidate["release"].strip():
    print("E2_LOCAL_CANDIDATE_INVALID");sys.exit(0)
# Check only the exact retained request and existing private paths. Do not export any identifiers.
rid=result["request_id"];spool=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub/LaptopHostOps"
name="g2-"+rid+".selected.json";roots=(run,root/"OwnerBridge",root/"OwnerBridge/app/poc/p2-source",root/"movie-discovery",spool/"Requests")
selected=[p/name for p in roots if (p/name).is_file()]
installed=root/"OwnerBridge/app/poc/p2-source/owner_movie_handoff.py"
# Read-only inventory includes files whose Library title may be an alias.
class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self,*a,**k):return None
op=build_opener(ProxyHandler({}),NoRedirect())
def post(payload):
    req=Request("http://127.0.0.1:8090/torrents",data=json.dumps(payload).encode(),headers={"Content-Type":"application/json"},method="POST")
    with op.open(req,timeout=4) as r:
        raw=r.read(2*1024*1024+1)
        if r.status!=200 or len(raw)>2*1024*1024:raise ValueError("response")
        return json.loads(raw)
def norm(x):
    return " ".join(re.sub(r"[^a-z0-9]+"," ",unicodedata.normalize("NFKC",str(x)).casefold()).split())
def title(x):return bool(re.search(r"(?:^| )model citizen(?: |$)",norm(x)))
def year(x):return bool(re.search(r"(?:^| )2026(?: |$)",norm(x)))
def video(x):return bool(re.search(r"\.(mp4|mkv|webm|avi|mov|m4v|ts|m2ts)$",x,re.I)) and not bool(re.search(r"(?:^|[\\/\s._-])(sample|trailer|extras?|bonus)(?:[\\/\s._-]|$)",x,re.I))
try:
    rows=post({"action":"list"})
    if rows is None:rows=[]
    if not isinstance(rows,list) or len(rows)>1000:raise ValueError("inventory")
    matches=0;errors=0;complete=0
    for row in rows:
        try:
            if not isinstance(row,dict):raise ValueError()
            h=row.get("hash","")
            if not isinstance(h,str) or not re.fullmatch(r"[a-fA-F0-9]{40}",h):raise ValueError()
            m=post({"action":"get","hash":h})
            if not isinstance(m,dict) or str(m.get("hash","")).lower()!=h.lower():raise ValueError()
            files=m.get("file_stats")
            if not files:
                files=json.loads(m.get("data") or "{}").get("TorrServer",{}).get("Files",[])
            if not isinstance(files,list) or not files:raise ValueError()
            complete+=1
            context=[row.get("name",""),row.get("title",""),m.get("name",""),m.get("title","")]
            for v in files:
                if not isinstance(v,dict) or not isinstance(v.get("path"),str):continue
                p=v["path"];leaf=re.split(r"[\\/]",p)[-1]
                if video(p) and title(leaf) and (year(p) or any(title(x) and year(x) for x in context)):
                    matches+=1
        except Exception:errors+=1
    loc=int(any(k in candidate for k in ("link","magnet","expected_hash","source_url")))
    print("E2_LOCAL_LIBRARY_N"+str(len(rows))+"_READ"+str(complete)+"_ERR"+str(errors)+"_MATCH"+str(matches)+"_LOC"+str(loc)+"_SEL"+str(len(selected))+"_HELP"+str(int(installed.is_file())))
except Exception:print("E2_LOCAL_LIBRARY_READ_ERROR")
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
