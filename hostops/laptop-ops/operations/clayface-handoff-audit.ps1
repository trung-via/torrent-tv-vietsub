# Exact prior-request read-only audit; no ADD, browser, play, or receipt modification.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\clayface-audit-'+$rq.nonce)
New-Item -ItemType Directory -Path $run | Out-Null
$code='CLAY_AUDIT_LOCAL_ERROR'
try {
$py=@'
import hashlib,json,pathlib,re,sys,urllib.request
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001b378e23e"
def read(p,limit=262144):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:raise ValueError("file")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def post(d):
    req=urllib.request.Request("http://127.0.0.1:8090/torrents",data=json.dumps(d).encode(),headers={"Content-Type":"application/json"},method="POST")
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req,timeout=5) as f:
        b=f.read(2*1024*1024+1)
        if len(b)>2*1024*1024:raise ValueError("size")
        return json.loads(b)
def main():
    prior=root/"LaptopHostOps"/("agy-movie-"+rid)
    inbox=root/"OwnerBridge/inbox"
    outbox=spool/"Receipts"
    o=read(prior/"result.json")
    selected=read(inbox/("g2-"+rid+".selected.json"))
    receipt=read(inbox/("g2-"+rid+".library.json"))
    stage=read(outbox/("odyssey-stage-"+rid+".json"))
    f=o["model_final"]; c=f["candidate"]; s=selected["selection"]
    h=s["expected_hash"]
    if not isinstance(h,str) or not re.fullmatch("[a-f0-9]{40}",h):return "CLAY_AUDIT_HASH_INVALID"
    digest=hashlib.sha256(json.dumps(selected,sort_keys=True,separators=(",",":")).encode()).hexdigest()
    bound=(o["request_id"]==rid and o["cli_exit"]==0 and o["site_evidence"]=="SITE_READ" and f["request_id"]==rid and f["title"]=="Clayface" and f["year"]==2026 and f["status"]=="CANDIDATE_SELECTED" and c["magnet"]==s["link"] and selected["request_id"]==rid and selected["schema"]=="TTV-G2-SELECTED-RELEASE-V1" and selected["observed_release"]==c["release"] and selected["observed_year"]==2026 and selected["play"] is True and receipt["schema"]=="TTV-G2-LIBRARY-RECEIPT-V1" and receipt["request_id"]==rid and receipt["torrent_hash"]==h and receipt["selection_digest"]==digest and stage["nonce"]==rid and stage["reason"]=="E2_PLAY_FILE_SELECTION_PENDING")
    if not bound:return "CLAY_AUDIT_PRIOR_BINDING_MISMATCH"
    if receipt["status"]!="FILE_SELECTION_PENDING" or receipt["file_id"] is not None:return "CLAY_AUDIT_PRIOR_STATE_CHANGED"
    installed=root/"OwnerBridge/app/poc/p2-source/owner_movie_handoff.py"
    raw=installed.read_bytes()
    blob=hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()
    mod=int(blob=="c250e854d386626aaa1f8e17b5c9afb769e2ae0f")
    claim=int((inbox/("g22-"+h+".claim")).is_file())
    pub=int((outbox/("g2-"+rid+".library.json")).is_file())
    rows=post({"action":"list"})
    if not isinstance(rows,list):return "CLAY_AUDIT_LIST_SCHEMA"
    n=sum(isinstance(r,dict) and str(r.get("hash","")).lower()==h for r in rows)
    if n!=1:return "CLAY_AUDIT_BOUND_LIST"+str(min(n,999))+"_M"+str(mod)+"_C"+str(claim)+"_P"+str(pub)
    meta=post({"action":"get","hash":h})
    if not isinstance(meta,dict) or str(meta.get("hash","")).lower()!=h:return "CLAY_AUDIT_META_HASH_MISMATCH"
    fs=meta.get("file_stats")
    origin="S"
    if not isinstance(fs,list) or not fs:
        origin="D"
        try:fs=json.loads(meta.get("data") or "{}")["TorrServer"]["Files"]
        except (ValueError,KeyError,TypeError):fs=[];origin="N"
    if not isinstance(fs,list) or len(fs)>4096:return "CLAY_AUDIT_FILE_SCHEMA"
    video=0;primary=0;ids=set()
    for r in fs:
        if not isinstance(r,dict) or type(r.get("id")) is not int or r["id"]<0 or not isinstance(r.get("path"),str) or r["id"] in ids:return "CLAY_AUDIT_ROW_SCHEMA"
        ids.add(r["id"])
        p=r["path"]
        if re.search(r"\.(mp4|mkv|webm|avi|mov|m4v|ts|m2ts)$",p,re.I):
            video+=1
            if not re.search(r"(?:^|[\\/\s._-])(sample|trailer|extras?|bonus)(?:[\\/\s._-]|$)",p,re.I):primary+=1
    return f"CLAY_AUDIT_BOUND_M{mod}_C{claim}_P{pub}_LIST1_{origin}_F{len(fs)}_V{video}_MAIN{primary}"
try:print(main())
except Exception as e:print("CLAY_AUDIT_READ_ERROR_"+type(e).__name__.upper()[:30])
'@
$f=Join-Path $run 'audit.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
