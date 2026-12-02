# Exact prior-request read-only audit; no ADD, browser, play, or receipt modification.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\derry-audit-'+$rq.nonce)
New-Item -ItemType Directory -Path $run | Out-Null
$code='DERRY_AUDIT_LOCAL_ERROR'
try {
$py=@'
import hashlib,json,pathlib,re,sys,urllib.request,urllib.error,socket
root,spool=map(pathlib.Path,sys.argv[1:3])
rid=f"{7361680657:032x}"
def read(p,cap=262144):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError("FILE")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def post(d):
    req=urllib.request.Request("http://127.0.0.1:8090/torrents",data=json.dumps(d).encode(),headers={"Content-Type":"application/json","Accept":"application/json"},method="POST")
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self,*args):return None
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()).open(req,timeout=5) as f:
            b=f.read(2*1024*1024+1)
            if f.status!=200:return "HTTP"+str(f.status),None
            if len(b)>2*1024*1024:return "SIZE",None
            try:return "OK",json.loads(b)
            except (ValueError,UnicodeError):return "JSON",None
    except urllib.error.HTTPError as e:return "HTTP"+str(e.code),None
    except (TimeoutError,socket.timeout):return "TIMEOUT",None
    except urllib.error.URLError as e:
        return ("TIMEOUT" if isinstance(e.reason,TimeoutError) else "CONNECT"),None
    except Exception:return "OTHER",None
def main():
    inbox=root/"OwnerBridge/inbox"; outbox=spool/"Receipts"
    stage=read(outbox/("odyssey-stage-"+rid+".json"))
    if stage.get("schema")!="TTV-ODYSSEY-STAGE-V1" or stage.get("nonce")!=rid or stage.get("reason")!="TS_RESPONSE_UNVERIFIED":return "DERRY_AUDIT_STAGE_MISMATCH"
    o=read(root/"LaptopHostOps"/("agy-movie-"+rid)/"result.json",2097152)
    f=o.get("model_final") or {}; c=f.get("candidate") or {}
    if not (o.get("request_id")==rid and o.get("cli_exit")==0 and o.get("site_evidence")=="SITE_READ" and f.get("request_id")==rid and f.get("title")=="A Story of Derry" and f.get("year")==2026 and f.get("status")=="CANDIDATE_SELECTED"):return "DERRY_AUDIT_OBSERVATION_UNBOUND"
    selected=inbox/("g2-"+rid+".selected.json")
    if not selected.is_file():return "DERRY_AUDIT_SELECTED_ABSENT"
    s=read(selected,32768); v=s.get("selection") or {}; h=v.get("expected_hash")
    if not (s.get("schema")=="TTV-G2-SELECTED-RELEASE-V1" and s.get("request_id")==rid and s.get("play") is True and s.get("auto_vietsub") is True and v.get("title")==f.get("title") and s.get("observed_year")==2026 and s.get("observed_release")==c.get("release") and isinstance(c.get("magnet"),str) and c["magnet"]==v.get("link") and isinstance(h,str) and re.fullmatch("[a-f0-9]{40}",h)):return "DERRY_AUDIT_SELECTED_UNBOUND"
    raw=(root/"OwnerBridge/app/poc/p2-source/owner_movie_handoff.py").read_bytes().replace(b"\r\n",b"\n")
    mod=int(hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()=="ba09c0c791876a6543b0300ddafb7b37e413d2a1")
    claim=int((inbox/("g22-"+h+".claim")).is_file())
    rec=int((inbox/("g2-"+rid+".library.json")).is_file())
    pub=int((outbox/("g2-"+rid+".library.json")).is_file())
    prefix=f"DERRY_AUDIT_BOUND_M{mod}_C{claim}_R{rec}_P{pub}"
    st,rows=post({"action":"list"})
    if st!="OK":return prefix+"_LIST_"+st
    if rows is None:rows=[]
    if not isinstance(rows,list) or any(not isinstance(r,dict) or not isinstance(r.get("hash"),str) for r in rows):return prefix+"_LIST_SCHEMA"
    n=sum(r["hash"].lower()==h for r in rows)
    if n!=1:return prefix+"_LIST"+str(min(n,999))
    st,meta=post({"action":"get","hash":h})
    if st!="OK":return prefix+"_LIST1_GET_"+st
    if not isinstance(meta,dict) or str(meta.get("hash","")).lower()!=h:return prefix+"_LIST1_GET_SCHEMA"
    fs=meta.get("file_stats")
    if not isinstance(fs,list) or not fs:
        try:fs=json.loads(meta.get("data") or "{}")["TorrServer"]["Files"]
        except (ValueError,KeyError,TypeError):fs=[]
    if not isinstance(fs,list) or len(fs)>4096:return prefix+"_LIST1_FILE_SCHEMA"
    ids=set(); primary=0
    for r in fs:
        if not isinstance(r,dict) or type(r.get("id")) is not int or r["id"]<0 or r["id"] in ids or not isinstance(r.get("path"),str):return prefix+"_LIST1_ROW_SCHEMA"
        ids.add(r["id"]); p=r["path"]
        if re.search(r"\.(mp4|mkv|webm|avi|mov|m4v|ts|m2ts)$",p,re.I) and not re.search(r"(?:^|[\\/\s._-])(sample|trailer|extras?|bonus)(?:[\\/\s._-]|$)",p,re.I):primary+=1
    return prefix+f"_LIST1_F{len(fs)}_MAIN{primary}"
try:print(main())
except Exception:print("DERRY_AUDIT_LOCAL_READ_UNVERIFIED")
'@
$f=Join-Path $run 'audit.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
