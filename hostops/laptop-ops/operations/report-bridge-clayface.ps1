# Scoped RB01 adapter for the prior Clayface execution and two failed audits.
# Reuses the enrolled RB02 Drive API, with no provider, add, play or credential export.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rq.source_commit -cnotmatch '^[a-f0-9]{40}$'){throw 'REQUEST_INVALID'}
$homeDir=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\ReportBridgeApi'
$code=Join-Path $homeDir 'source-ccb686eccac4b07bb527e9235e5b84247c21e5bc'
$python=Join-Path $homeDir 'venv\Scripts\python.exe'
$reason='RB_CLAY_LOCAL_SETUP_MISSING'
try{
if(!(Test-Path -LiteralPath $python -PathType Leaf)){throw 'RB_CLAY_LOCAL_SETUP_MISSING'}
foreach($pair in @(@('report_bridge.py','b1e32d16339103f8bbca7fcf1b0fd36e40052754'),@('drive_api.py','fca9a07e9f7b604fab5337577e99d78835ab67fc'))){
 $actual=(& git hash-object --no-filters (Join-Path $code $pair[0]) 2>$null|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $actual -cne $pair[1]){$reason='RB_CLAY_SOURCE_HASH_MISMATCH';throw $reason}
}
$py=@'
import sys,os,re,json,io,zipfile,hashlib,pathlib,urllib.request
sys.path.insert(0,sys.argv[1])
import report_bridge as rb
import drive_api as api
from google.oauth2.credentials import Credentials
source,nonce=sys.argv[2:]
rid="000000000000000000000001b378e23e"
targets={
 "play":"71f03c69ddc18e0ec002b6bc216b6bc92cfd2cb2",
 "audit_r1":"206664831d72a0f015ffed329bd1160b95ba07a8",
 "audit_r2":"7656288b59cca8b0e397b6a35d671a235124c00f",
}
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"
spool=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub"/"LaptopHostOps"
def jread(p):return rb.read_json(p)
def code(v):
    return v if isinstance(v,str) and re.fullmatch(r"[A-Z][A-Z0-9_]{1,100}",v) else "UNRECOGNIZED"
def locate_receipt(sha):
    hits=[]
    for p in (spool/"History").glob("receipt-*.json"):
        try:
            x=jread(p)
            if x.get("source_commit")==sha and x.get("schema")=="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" and re.fullmatch("[a-f0-9]{32}",x.get("nonce","")) and x.get("result") in ("SUCCESS","FAILED_NO_RETRY"):
                hits.append(x)
        except Exception:continue
    if len(hits)!=1:return {"state":"MISSING_OR_AMBIGUOUS","count":len(hits)}
    x=hits[0]
    return {k:x[k] for k in ("schema","nonce","source_commit","operation","result") if k in x}
def sanitized_log(path):
    # Extract only error identifiers, exception class and line numbers; no raw
    # arbitrary text, command arguments, secrets, locators, account or path.
    try: raw=rb.read(path,1024*1024).decode("utf-8-sig",errors="replace")
    except Exception:return {"state":"UNREADABLE_OR_EMPTY"}
    patterns={
      "codes":r"\b(?:HOSTOPS|OWNER|RB|CLAY|G2|E1|E2|E3|TTV|TS)_[A-Z0-9_]{3,100}\b",
      "exceptions":r"\b(?:[A-Za-z][A-Za-z0-9_.]*Exception|[A-Za-z][A-Za-z0-9_]*Error)\b",
      "line_numbers":r"(?i)(?:line(?:number)?\s*[:=]?\s*|\.ps1:)(\d{1,6})",
    }
    return {"state":"READ","bytes":len(raw.encode()),"lines":len(raw.splitlines()),**{k:list(dict.fromkeys(re.findall(p,raw)))[:80] for k,p in patterns.items()}}
def log_inventory(n):
    if not re.fullmatch("[a-f0-9]{32}",n):return []
    out=[]
    # Only known Owner maintenance and job-log roots. Read only text logs
    # explicitly associated with the exact prior request nonce.
    for base in (root/"OwnerBridge/Maintenance",root/"LaptopHostOps"):
        if not base.is_dir():continue
        for current,dirs,files in os.walk(base,followlinks=False):
            dirs[:]=[d for d in dirs if not (pathlib.Path(current)/d).is_symlink()]
            rel=pathlib.Path(current).relative_to(base)
            if len(rel.parts)>5:dirs[:]=[];continue
            for f in files:
                p=pathlib.Path(current)/f
                if n not in f and not any(n in part for part in rel.parts):continue
                if p.suffix.lower() not in (".log",".txt",".jsonl"):continue
                if not re.search(r"(log|error|stderr|stdout|trace)",f,re.I):continue
                # Raw AGY streams are not exported; just extracted error labels.
                if len(out)>=40:return out
                out.append({"slot":len(out)+1,"kind":"STDERR" if "stderr" in f.lower() else "ERROR" if "error" in f.lower() else "LOG",**sanitized_log(p)})
    return out
def getstage(n):
    try:
        v=jread(spool/"Receipts"/("odyssey-stage-"+n+".json"))
        if v.get("nonce")==n:return code(v.get("reason"))
    except Exception:pass
    return "MISSING"
def handoff():
    r={}
    try:
        o=jread(root/"LaptopHostOps"/("agy-movie-"+rid)/"result.json")
        r.update(observation_nonce_match=o.get("request_id")==rid,cli_exit=o.get("cli_exit"),site_evidence=code(o.get("site_evidence")),model_status=code(o.get("model_final",{}).get("status")))
        selected=jread(root/"OwnerBridge/inbox"/("g2-"+rid+".selected.json"))
        lib=jread(root/"OwnerBridge/inbox"/("g2-"+rid+".library.json"))
        s=selected["selection"];h=s["expected_hash"]
        r.update(selection_bound=selected.get("request_id")==rid and selected.get("observed_year")==2026 and selected.get("selection",{}).get("title")=="Clayface" and o.get("model_final",{}).get("candidate",{}).get("magnet")==s.get("link"),library_status=code(lib.get("status")),receipt_bound=lib.get("request_id")==rid and lib.get("torrent_hash")==h,selection_digest_match=lib.get("selection_digest")==hashlib.sha256(json.dumps(selected,sort_keys=True,separators=(",",":")).encode()).hexdigest(),file_id_present=lib.get("file_id") is not None)
        if not (r["selection_bound"] and r["receipt_bound"] and r["selection_digest_match"] and re.fullmatch("[a-f0-9]{40}",h)):return r
        r["claim_present"]=(root/"OwnerBridge/inbox"/("g22-"+h+".claim")).is_file()
        def post(d):
            req=urllib.request.Request("http://127.0.0.1:8090/torrents",data=json.dumps(d).encode(),headers={"Content-Type":"application/json"},method="POST")
            with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req,timeout=5) as f:
                b=f.read(2*1024*1024+1)
                if len(b)>2*1024*1024:raise ValueError("size")
                return json.loads(b)
        rows=post({"action":"list"})
        r["library_matches"]=sum(isinstance(x,dict) and str(x.get("hash","")).lower()==h for x in rows)
        if r["library_matches"]==1:
            m=post({"action":"get","hash":h})
            r["metadata_hash_match"]=str(m.get("hash","")).lower()==h
            fs=m.get("file_stats");origin="FILE_STATS"
            if not isinstance(fs,list) or not fs:
                try:fs=json.loads(m.get("data") or "{}")["TorrServer"]["Files"];origin="DATA_FILES"
                except Exception:fs=[];origin="MISSING"
            r["metadata_origin"]=origin
            if isinstance(fs,list) and len(fs)<=4096:
                r["file_count"]=len(fs)
                videos=[x for x in fs if isinstance(x,dict) and isinstance(x.get("path"),str) and re.search(r"\.(mp4|mkv|webm|avi|mov|m4v|ts|m2ts)$",x["path"],re.I)]
                r["video_count"]=len(videos)
                r["primary_count"]=sum(not re.search(r"(?:^|[\\/\s._-])(sample|trailer|extras?|bonus)(?:[\\/\s._-]|$)",x["path"],re.I) for x in videos)
                r["row_schema_valid"]=all(isinstance(x,dict) and type(x.get("id")) is int and x["id"]>=0 and isinstance(x.get("path"),str) for x in fs)
        p=root/"OwnerBridge/app/poc/p2-source/owner_movie_handoff.py"
        raw=rb.read(p)
        r["module_matches_main"]=hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()=="c250e854d386626aaa1f8e17b5c9afb769e2ae0f"
    except Exception as e:r["read_error_class"]=type(e).__name__
    return r
def main():
    rb.valid_id(source,nonce)
    p=api.state_dir()
    state=api.load(p/"folder.json")
    creds=Credentials.from_authorized_user_info(api.load(p/"oauth.json"),scopes=[api.SCOPE])
    drive=api.session_from_credentials(creds)
    api.ensure(drive.account()==state["account"],"OAUTH_WRONG_ACCOUNT")
    folder=state["folder"];drive.check_folder(folder)
    report={"schema":"TTV-HOSTOPS-DIAGNOSTIC-V1","source":source,"nonce":nonce,"original_request":rid,"runs":{},"handoff":handoff()}
    for key,sha in targets.items():
        rec=locate_receipt(sha)
        n=rec.get("nonce","")
        report["runs"][key]={"expected_source":sha,"receipt":rec,"stage":getstage(n) if n else "MISSING","logs":log_inventory(n)}
    payload=rb.json_bytes(report)
    manifest={"schema":"TTV-HOSTOPS-DIAGNOSTIC-V1","source":source,"nonce":nonce,"files":[{"name":"diagnostic.json","bytes":len(payload),"sha256":rb.digest(payload)}]}
    buf=io.BytesIO()
    with zipfile.ZipFile(buf,"w",compression=zipfile.ZIP_STORED) as z:
        for name,b in (("diagnostic.json",payload),("manifest.json",rb.json_bytes(manifest))):
            z.writestr(zipfile.ZipInfo(name,(1980,1,1,0,0,0)),b)
    data=buf.getvalue()
    name="ttv-hostops-diagnostic-"+source+"-"+nonce
    ready=rb.json_bytes({"schema":"TTV-HOSTOPS-DIAGNOSTIC-V1","source":source,"nonce":nonce,"zip":name+".zip","sha256":rb.digest(data),"bytes":len(data),"file_count":1})
    api.ensure(len(data)<=api.MAX_UPLOAD,"API_MULTIPART_LIMIT")
    staging=p/"staging";staging.mkdir(exist_ok=True)
    rb.write_once(staging/(name+".zip"),data);rb.write_once(staging/(name+".ready.json"),ready)
    journal=p/("diagnostic-upload-"+source+"-"+nonce+".json")
    identity={"folder":folder,"source":source,"nonce":nonce,"zip_sha256":rb.digest(data),"ready_sha256":rb.digest(ready)}
    if journal.exists():
        j=api.load(journal);api.ensure(j.get("identity")==identity,"LOCAL_JOURNAL_CONFLICT")
    else:
        ids=drive.ids(2);j={"identity":identity,"zip_id":ids[0],"ready_id":ids[1]};api.atomic(journal,j)
    drive.checked_bytes(j["zip_id"],folder,name+".zip","application/zip",data)
    drive.checked_bytes(j["ready_id"],folder,name+".ready.json","application/json",ready)
    return "RB_CLAY_API_UPLOAD_VERIFIED"
try: print(main())
except api.Hold as e:print("RB_CLAY_"+code(str(e)))
except Exception as e:print("RB_CLAY_ERROR_"+type(e).__name__.upper()[:45])
'@
$raw=& $python -B -c $py $code $rq.source_commit $rq.nonce 2>$null
$reason=($raw|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $reason -cnotmatch '^RB_CLAY_[A-Z0-9_]{3,80}$'){$reason='RB_CLAY_PYTHON_FAILED'}
}catch{
if($reason -cnotmatch '^RB_CLAY_[A-Z0-9_]{3,80}$'){$reason='RB_CLAY_LOCAL_ERROR'}
}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$reason}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $reason
