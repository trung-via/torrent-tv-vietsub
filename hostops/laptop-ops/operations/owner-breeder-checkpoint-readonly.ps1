# Read only: exact Breeder EN receipt, existing P2 checkpoints, contextual P4 logs.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'BREEDER_READ_CONTEXT'}
$py=@'
import os,sys,pathlib,json,hashlib,re,datetime
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
spool=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub"/"LaptopHostOps"
out={"schema":"TTV-BREEDER-CHECKPOINT-READ-V1","nonce":sys.argv[1],"status":"UNVERIFIED","en_cues":0,"revision":0,"windows":0,"translated_cues":0,"final":"UNVERIFIED","first_origin":"UNVERIFIED","p4_cursor_source":"UNVERIFIED","post_resume_revision_200":0,"post_resume_revision_204":0,"original_claims":0,"original_done":0,"original_blocked":0,"new_session_events":0}
def read(p,limit=32768):
    if not p.is_file() or p.is_symlink() or not 0<p.stat().st_size<=limit:raise ValueError("RECORD_INVALID")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def blob(p):
    b=p.read_bytes().replace(b"\r\n",b"\n")
    return hashlib.sha1(("blob "+str(len(b))+"\0").encode()+b).hexdigest()
def birth(p):
    return getattr(p.stat(),"st_birthtime",p.stat().st_ctime)
def main():
    app=root/"app"/"poc"
    sys.path[:0]=[str(app/"p2-sub-discovery"),str(app/"p2-aisub"),str(app/"p2-source"),str(app/"p3-vietsub-trigger")]
    from matcher import Media
    from dual_subtitle_catalog import DualSubtitleCatalog
    from cached_en_direct_handoff import CachedEnReceipt,prepare_local_translation_source
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
    from agy_v13_native_producer import _retained_verified
    rid=f"{7348333373:032x}"
    lib=read(spool/"Receipts"/("g2-"+rid+".library.json"))
    if lib.get("request_id")!=rid or lib.get("status")!="LIBRARY_READY":raise ValueError("LIBRARY_BINDING")
    h,idx=lib["torrent_hash"],lib["file_id"]
    profile=read(root/"p3-p4-policy.json")["profile_id"]
    fp=hashlib.sha256("\0".join((profile,h,str(idx))).encode()).hexdigest()
    jobs=[]
    for n,(dirname,dirs,files) in enumerate(os.walk(root.parent)):
        if n>=2000:break
        base=pathlib.Path(dirname)
        dirs[:]=[name for name in dirs if name.lower() not in ("app","diagnostics","inbox","__pycache__",".git","nativebrowsertest","laptophostops","node_modules","chrome","user data") and not (base/name).is_symlink()]
        if ".native-v13" in dirs:
            j=base/".native-v13"/fp
            if j.is_dir() and not j.is_symlink():jobs.append((base,j))
            dirs.remove(".native-v13")
        if len(base.relative_to(root.parent).parts)>=5:dirs[:]=[]
    if len(jobs)!=1:raise ValueError("NATIVE_JOB_NOT_UNIQUE")
    base,job=jobs[0]
    media=Media(**read(job/"evidence.json",16777216)["media"])
    if media.key!=(profile,h,idx):raise ValueError("MEDIA_BINDING")
    proof,asset=_retained_verified(job,media)
    receipt=DualSubtitleCatalog(base,native=True).read(media,fp,"ai_en")
    if receipt is None or (receipt.sha256,receipt.cues)!=(asset.sha256,asset.cues):raise ValueError("EN_INDEX_NOT_BOUND")
    out["en_cues"]=receipt.cues
    source=prepare_local_translation_source(CachedEnReceipt(receipt.file,receipt.sha256,receipt.cues),private_root=base)
    state=root.parent/"P2"/"auto-lean120-state"
    worker=AutomaticLean120Worker(state_root=state,profile=load_profile(app/"p2-aisub"/"translator_profile.json"),glossary={},first_window_cues=50,preserve_hydrogen_jobs=True)
    digest=worker.job_fingerprint(source)
    folder=state/digest
    latest=R2OwnerProgressiveRegistry._committed_revision(worker,source)
    if latest is not None:
        out["revision"]=latest.version
        session=worker.progressive_session(source)
        out["windows"]=len(session.windows)
        out["translated_cues"]=sum(len(w.ids) for w in session.windows[:latest.version])
        first=folder/"batch-0001.json"
        resumed=datetime.datetime(2026,12,2,15,39,0,tzinfo=datetime.timezone.utc).timestamp()
        out["first_origin"]="AFTER_RESUME" if birth(first)>=resumed else "BEFORE_RESUME"
        final=folder/"vi-final.srt"
        if final.is_file() and not final.is_symlink():
            out["final"]="VERIFIED" if latest.version==out["windows"] and hashlib.sha256(final.read_bytes()).hexdigest()==latest.sha256 else "NOT_VERIFIED"
        else:out["final"]="PENDING"
    out["status"]="CHECKPOINT_VERIFIED" if latest is not None else "EN_VERIFIED_P2_PENDING"
    if out["final"]!="VERIFIED":raise ValueError("QA_FINAL_NOT_VERIFIED")
    from cue_pipeline import parse_cues
    en=receipt.file.read_bytes()
    vi=final.read_bytes()
    if hashlib.sha256(en).hexdigest()!=receipt.sha256:raise ValueError("QA_EN_HASH_MISMATCH")
    a,b=parse_cues(en,"srt"),parse_cues(vi,"srt")
    if len(a)!=len(b) or len(a)!=1240:raise ValueError("QA_COUNT_MISMATCH")
    if any((x.start_ms,x.end_ms)!=(y.start_ms,y.end_ms) for x,y in zip(a,b)):raise ValueError("QA_TIMECODE_MISMATCH")
    neg_en=re.compile(r"\b(?:not|never|no|none|nobody|nothing|without|cannot|can't|won't|don't|didn't|isn't|wasn't|wouldn't|couldn't|shouldn't)\b",re.I)
    neg_vi=re.compile(r"\b(?:kh\u00f4ng|ch\u1eb3ng|ch\u1ea3|\u0111\u1eebng|ch\u01b0a|\u0111\u00e2u|mi\u1ec5n|kh\u1ecfi|v\u00f4|thi\u1ebfu|ch\u1ed1i)\b",re.I)
    nums=re.compile(r"(?<!\w)\d+(?:[.,]\d+)?(?!\w)")
    def plain(t):return re.sub(r"<[^>]+>|\{\\[^}]+\}","",t)
    counts=dict(question=0,negation=0,numeric=0,compression=0,expansion=0,cpl42=0,cps17=0,cps30=0,lines2=0,unchanged=0,risk_cues=0)
    risks=[]
    for x,y in zip(a,b):
        e,v=plain(x.text),plain(y.text)
        flags=[]
        def flag(k,cond):
            if cond:counts[k]+=1;flags.append(k)
        flag("question",("?" in e)!=("?" in v))
        flag("negation",bool(neg_en.search(e)) and not neg_vi.search(v))
        flag("numeric",nums.findall(e)!=nums.findall(v))
        flag("compression",len(e.strip())>=35 and len(v.strip())<.27*len(e.strip()))
        flag("expansion",len(e.strip())>=14 and len(v.strip())>3*len(e.strip()))
        flag("cpl42",any(len(line)>42 for line in v.splitlines()))
        cps=len(v.replace("\n",""))/((y.end_ms-y.start_ms)/1000)
        flag("cps17",cps>17)
        flag("cps30",cps>30)
        flag("lines2",len(v.splitlines())>2)
        flag("unchanged",e.strip().casefold()==v.strip().casefold() and bool(re.search(r"[a-z]{3,}",e,re.I)))
        if flags:
            counts["risk_cues"]+=1
            risks.append({"id":x.number,"flags":flags})
    out.update(counts)
    out["status"]="QA_STRUCTURE_VERIFIED"
    # Private user-local export only. No dialogue or filenames containing media locators in CI logs.
    download=pathlib.Path.home()/"Downloads"
    if not download.is_dir() or download.is_symlink():raise ValueError("QA_DOWNLOADS_UNAVAILABLE")
    dest=download/"Breeder-QA-20261203"
    dest.mkdir(exist_ok=True)
    if dest.is_symlink() or getattr(dest.stat(),"st_file_attributes",0)&1024:raise ValueError("QA_EXPORT_PATH_INVALID")
    report=json.dumps({"schema":"BREEDER-QA-TRIAGE-V1","source_sha256":hashlib.sha256(en).hexdigest(),"target_sha256":hashlib.sha256(vi).hexdigest(),"cue_count":len(a),"timecodes_aligned":True,"warnings":counts,"flagged_cues":risks,"semantic_verdict":"NOT_RUN"},ensure_ascii=True,indent=2).encode()
    for name,data in (("Breeder.en.srt",en),("Breeder.vi.srt",vi),("Breeder.qa.json",report)):
        p=dest/name
        if p.exists():
            if p.is_symlink() or p.read_bytes()!=data:raise ValueError("QA_EXPORT_CONFLICT")
        else:
            with p.open("xb") as f:f.write(data)
    # Use the previously enrolled RB02 API client, never expose OAuth material.
    api=root.parent/"ReportBridgeApi"
    code=api/"source-ccb686eccac4b07bb527e9235e5b84247c21e5bc"
    for name,wanted in (("drive_api.py","fca9a07e9f7b604fab5337577e99d78835ab67fc"),("report_bridge.py","b1e32d16339103f8bbca7fcf1b0fd36e40052754")):
        f=code/name
        if not f.is_file() or f.is_symlink():raise ValueError("QA_DRIVE_SOURCE_MISSING")
        data=f.read_bytes()
        if hashlib.sha1(("blob "+str(len(data))+"\0").encode()+data).hexdigest()!=wanted:raise ValueError("QA_DRIVE_SOURCE_DRIFT")
    sys.path.insert(0,str(code))
    import drive_api as da
    from google.oauth2.credentials import Credentials
    state=da.load(api/"folder.json")
    if state.get("folder")!="1Yg7kRqVyz84XKML3eactw4ySR-RIqFML":raise ValueError("QA_DRIVE_FOLDER_MISMATCH")
    # Stage only an interactive reauthorization helper. No OAuth or upload in the Owner job.
    from google_auth_oauthlib.flow import InstalledAppFlow
    old=json.loads((api/"oauth.json").read_text(encoding="utf-8-sig"))
    if not old.get("client_id") or not old.get("client_secret"):raise ValueError("QA_DRIVE_CLIENT_CONFIG_MISSING")
    dest=pathlib.Path.home()/"Downloads"/"Breeder-QA-20261203"
    launcher=dest/"RB02-Reauthorize.cmd"
    worker=dest/"RB02-Reauthorize.py"
    payload="# Run interactively by the Windows Owner after checking Google Auth Platform Audience.\nimport hashlib,json,os,pathlib,sys,datetime\napi=pathlib.Path(os.environ[\"LOCALAPPDATA\"])/\"TorrentTVVietsub\"/\"ReportBridgeApi\"\ncode=api/\"source-ccb686eccac4b07bb527e9235e5b84247c21e5bc\"\nfor name,wanted in ((\"drive_api.py\",\"fca9a07e9f7b604fab5337577e99d78835ab67fc\"),(\"report_bridge.py\",\"b1e32d16339103f8bbca7fcf1b0fd36e40052754\")):\n    data=(code/name).read_bytes()\n    if hashlib.sha1((\"blob \"+str(len(data))+\"\\0\").encode()+data).hexdigest()!=wanted:raise SystemExit(\"SOURCE_DRIFT\")\nsys.path.insert(0,str(code))\nimport drive_api as da\nfrom google_auth_oauthlib.flow import InstalledAppFlow\nfrom google.auth.transport.requests import Request\nold=da.load(api/\"oauth.json\")\nstate=da.load(api/\"folder.json\")\nif state.get(\"folder\")!=\"1Yg7kRqVyz84XKML3eactw4ySR-RIqFML\":raise SystemExit(\"FOLDER_MISMATCH\")\nconfig={\"installed\":{\"client_id\":old[\"client_id\"],\"client_secret\":old[\"client_secret\"],\"auth_uri\":\"https://accounts.google.com/o/oauth2/auth\",\"token_uri\":\"https://oauth2.googleapis.com/token\",\"redirect_uris\":[\"http://localhost\"]}}\ntry:\n    flow=InstalledAppFlow.from_client_config(config,[da.SCOPE],autogenerate_code_verifier=True)\n    cred=flow.run_local_server(host=\"127.0.0.1\",port=0,access_type=\"offline\",prompt=\"consent\",login_hint=state[\"account\"],authorization_prompt_message=\"\",timeout_seconds=300)\n    da.ensure(cred.refresh_token and cred.has_scopes([da.SCOPE]),\"OAUTH_REFRESH_OR_SCOPE_MISSING\")\n    cred.refresh(Request())\n    drive=da.session_from_credentials(cred)\n    da.ensure(drive.account()==state[\"account\"],\"OAUTH_WRONG_ACCOUNT\")\n    drive.check_folder(state[\"folder\"])\n    da.atomic(api/(\"oauth.backup-\"+datetime.datetime.now(datetime.timezone.utc).strftime(\"%Y%m%dT%H%M%SZ\")+\".json\"),old)\n    da.atomic(api/\"oauth.json\",json.loads(cred.to_json()))\n    print(\"RB02_REAUTH_VERIFIED\")\nexcept da.Hold as e:\n    print(\"RB02_REAUTH_HOLD:\"+str(e))\n    sys.exit(2)\nexcept Exception as e:\n    print(\"RB02_REAUTH_HOLD:\"+type(e).__name__)\n    sys.exit(2)\n".encode("utf-8")
    cmd=b'@echo off\r\n"%LOCALAPPDATA%\\TorrentTVVietsub\\ReportBridgeApi\\venv\\Scripts\\python.exe" -I -B "%~dp0RB02-Reauthorize.py"\r\npause\r\n'
    for p,data in ((worker,payload),(launcher,cmd)):
        if p.exists():
            if p.is_symlink() or p.read_bytes()!=data:raise ValueError("QA_REAUTH_HELPER_CONFLICT")
        else:
            with p.open("xb") as f:f.write(data)
    out["status"]="QA_DRIVE_REAUTH_HELPER_READY"
try:main()
except Exception as exc:
    code=str(exc)
    out["status"]=code if re.fullmatch(r"[A-Z0-9_]{1,90}",code) else "UNVERIFIED_PRIVATE_ERROR"
print(json.dumps(out,separators=(",",":")))
'@
$pyFile=Join-Path ([IO.Path]::GetTempPath()) ('ttv-breeder-read-'+[Guid]::NewGuid().ToString('N')+'.py')
try {
    [IO.File]::WriteAllText($pyFile,$py,[Text.UTF8Encoding]::new($false))
    $python=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\ReportBridgeApi\venv\Scripts\python.exe'
    if(-not (Test-Path -LiteralPath $python -PathType Leaf)){throw 'QA_DRIVE_VENV_MISSING'}
    $raw=& $python -I -B $pyFile $rq.nonce 2>$null
    if($LASTEXITCODE -ne 0){throw 'BREEDER_READ_FAILED'}
}finally{Remove-Item -LiteralPath $pyFile -Force -ErrorAction SilentlyContinue}
$v=($raw|Out-String).Trim()|ConvertFrom-Json
if($v.schema -cne 'TTV-BREEDER-CHECKPOINT-READ-V1' -or $v.nonce -cne $rq.nonce){throw 'BREEDER_READ_BINDING'}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\breeder-checkpoint-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
