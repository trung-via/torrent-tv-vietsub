# E2.1: read-only exact merged Library helper against previously accepted open-film fixture.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\e2-library-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E2_LIBRARY_LOCAL_ERROR'
try{
$py=@'
import hashlib, json, pathlib, re, sys, urllib.request
spool,run=map(pathlib.Path,sys.argv[1:3])
def read(p):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=1048576:
        raise ValueError("PRIVATE_RECEIPT_INVALID")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    matches=set()
    for folder in (spool/"History",spool/"Receipts"):
        for p in folder.glob("receipt*.json"):
            try:
                r=read(p)
                n=r.get("nonce","")
                if r.get("source_commit")!="890dd00767a3f5efb496d16910aeb41c7415ec20" or r.get("result")!="SUCCESS" or not re.fullmatch(r"[a-f0-9]{32}",str(n)):continue
                stage=read(spool/"Receipts"/("odyssey-stage-"+n+".json"))
                if stage.get("nonce")==n and stage.get("reason")=="G2_RESUME_COSMOS_LIBRARY_READY_MS5253":matches.add(n)
            except (OSError,ValueError,AttributeError):continue
    if len(matches)!=1:return "E2_LIBRARY_PRIOR_RECEIPT_UNVERIFIED"
    n=next(iter(matches))
    p=read(spool/"Receipts"/("g2-resume-"+n+".json"))
    rid=p.get("request_id")
    if p.get("schema")!="TTV-G2-RESUME-V1" or p.get("nonce")!=n or p.get("fixture")!="COSMOS" or not isinstance(rid,str) or not re.fullmatch(r"[a-f0-9]{32}",rid):
        return "E2_LIBRARY_FIXTURE_BINDING_UNVERIFIED"
    lib=read(spool/"Receipts"/("g2-"+rid+".library.json"))
    if lib.get("schema")!="TTV-G2-LIBRARY-RECEIPT-V1" or lib.get("request_id")!=rid or lib.get("status")!="LIBRARY_READY" or type(lib.get("file_id")) is not int:
        return "E2_LIBRARY_PRIOR_SELECTION_UNVERIFIED"
    url="https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/398d8b8cf62485db6ae927c5932cd6e2730bf73c/poc/p2-source/owner_movie_handoff.py"
    with urllib.request.urlopen(url,timeout=20) as response:b=response.read(1048577)
    if len(b)>1048576 or hashlib.sha1(("blob "+str(len(b))+"\0").encode()+b).hexdigest()!="5a0c21f7cbde8491546242d9ef0029b203f200bd":
        return "E2_LIBRARY_SOURCE_DRIFT"
    (run/"owner_movie_handoff.py").write_bytes(b)
    sys.path.insert(0,str(run))
    from owner_movie_handoff import resolve_existing_file,HandoffHold
    try:
        result=resolve_existing_file(lib.get("torrent_hash"),lib["file_id"])
    except HandoffHold as e:
        reason=str(e)
        return "E2_LIBRARY_"+reason if re.fullmatch(r"[A-Z0-9_]{3,60}",reason) else "E2_LIBRARY_LOCAL_ERROR"
    (run/"result.json").write_text(json.dumps({"fixture":"COSMOS","original_request":rid,"status":result.status,"file_match":result.file_id==lib["file_id"],"hash_match":result.torrent_hash==str(lib["torrent_hash"]).lower(),"added_now":result.added_now}),encoding="utf-8")
    if result.status=="LIBRARY_READY" and result.file_id==lib["file_id"] and not result.added_now:
        return "E2_LIBRARY_EXACT_FILE_READBACK_PASS"
    return "E2_LIBRARY_"+result.status
try: print(main())
except Exception:
    import traceback
    (run/"private-error.txt").write_text(traceback.format_exc(),encoding="utf-8")
    print("E2_LIBRARY_LOCAL_ERROR")
'@
$f=Join-Path $run 'readback.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $spool $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
