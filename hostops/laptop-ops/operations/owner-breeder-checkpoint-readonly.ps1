# Read only: exact Breeder EN receipt, existing P2 checkpoints, contextual P4 logs.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'BREEDER_READ_CONTEXT'}
$py=@'
import os,sys,pathlib,json,re,hashlib
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
out={"schema":"TTV-BREEDER-CHECKPOINT-READ-V1","nonce":sys.argv[1],"status":"UNVERIFIED","en_cues":0,"revision":0,"windows":0,"translated_cues":0,"final":"UNVERIFIED","first_origin":"UNVERIFIED","p4_cursor_source":"UNVERIFIED","post_resume_revision_200":0,"post_resume_revision_204":0,"original_claims":0,"original_done":0,"original_blocked":0,"new_session_events":0}
def blob(p):
    raw=p.read_bytes().replace(b"\r\n",b"\n")
    return hashlib.sha1(("blob "+str(len(raw))+"\0").encode()+raw).hexdigest()
def main():
    app=root/"app"/"poc"/"p2-aisub"
    out["first_origin"]="WORKER_"+blob(app/"automatic_lean120_worker.py").upper()
    out["p4_cursor_source"]="GATEWAY_"+blob(app/"translator_gateway.py").upper()
    p=app/"translator_profile.json"
    out["final"]="PROFILE_"+(blob(p).upper() if p.is_file() else "MISSING")
    if p.is_file():
        j=json.loads(p.read_text(encoding="utf-8-sig"))
        alias=j.get("model","")
        level=j.get("thinking_level","")
        allow={"gemini-4-hydrogen-high":"high","gemini-4-hydrogen-low":"low","gemini-4-hydrogen-medium":"medium","gemini-4-neon-low":"low"}
        if j.get("provider")=="antigravity" and allow.get(alias)==level:
            out["status"]="QUALITY_PROFILE_"+alias.replace("-","_").upper()
        else:out["status"]="QUALITY_PROFILE_OTHER"
    else:out["status"]="QUALITY_PROFILE_MISSING"
    # Counts only. Never expose any private state path, configuration or media key.
    state=root.parent/"P2"/"auto-lean120-state"
    out["original_claims"]=sum(1 for p in state.rglob("active.lock"))
    out["original_blocked"]=sum(1 for p in state.rglob("batch-*.inflight"))
    out["new_session_events"]=sum(1 for p in (root/"inbox").glob("event-*.json"))

    spool=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub"/"LaptopHostOps"
    matches=[]
    for f in (spool/"History").glob("request-*.json"):
        try:
            v=json.loads(f.read_text(encoding="utf-8-sig"))
            if v.get("source_commit")=="df42dd056a1bffc4309138f3edfd15d99f9d9433" and re.fullmatch("[a-f0-9]{32}",v["nonce"]):matches.append(v)
        except (OSError,ValueError,KeyError):pass
    status="NO_UNIQUE_REQUEST"
    if len(matches)==1:
        receipt=json.loads((spool/"History"/("receipt-"+matches[0]["nonce"]+".json")).read_text(encoding="utf-8-sig"))
        if receipt.get("source_commit")!=matches[0]["source_commit"] or receipt.get("nonce")!=matches[0]["nonce"] or receipt.get("result")!="FAILED_NO_RETRY":raise ValueError("RECEIPT_MISMATCH")
        out["windows"]=int(receipt.get("operation")=="owner-u5-p4-cursor-install")
        log=root.parent/"LaptopHostOps"/("run-"+matches[0]["nonce"])/"full-owner-output.log"
        if log.is_file():
            raw=log.read_bytes()
            txt=raw.decode("utf-16" if raw.startswith((b"\xff\xfe",b"\xfe\xff")) else "utf-8-sig",errors="replace")
            status="LOG_UNCLASSIFIED"
            for code in ("OWNER_SELECTOR_INSTALL_FAILED_BEFORE_STOP_PRIVATE_LOG","OWNER_SELECTOR_INSTALL_ROLLBACK_UNCERTAIN_PRIVATE_LOG","OWNER_SELECTOR_REQUEST_INVALID","SELECTOR_INSTALLED_BASELINE_DRIFT","SELECTOR_SOURCE_HASH_DRIFT","SELECTOR_STAGED_IMPORT_FAILED","SELECTOR_PENDING_OWNER_EVENT","SELECTOR_P2_ACTIVE_OR_UNCERTAIN"):
                if code in txt:status=code;break
            if status=="LOG_UNCLASSIFIED":
                for pattern,code in ((r"(?i)parseerror|parsererror","PARSER"),(r"(?i)HashData|methodinvocationexception","HASH_OR_METHOD"),(r"(?i)access.*denied","ACCESS_DENIED"),(r"(?i)not recognized|commandnotfound","COMMAND_NOT_FOUND")):
                    if re.search(pattern,txt):status=code;break
        else:status="PRIVATE_LOG_MISSING"
    out["status"]="PR246_"+status
    out["original_done"]=sum(1 for p in (root/"backups").glob("owner-pr246-quality-*") if (p/"recovery.json").is_file())
    health=root/"agent-health.json"
    if health.is_file():
        import time
        h=json.loads(health.read_text(encoding="utf-8-sig"))
        out["revision"]=int(h.get("pid",0)>0 and h.get("state")=="READY" and 0<=time.time()-h.get("observed_utc_epoch",0)<=30)
try:main()
except Exception:out["status"]="QUALITY_PREFLIGHT_UNVERIFIED"
print(json.dumps(out,separators=(",",":")))
'@
$pyFile=Join-Path ([IO.Path]::GetTempPath()) ('ttv-breeder-read-'+[Guid]::NewGuid().ToString('N')+'.py')
try {
    [IO.File]::WriteAllText($pyFile,$py,[Text.UTF8Encoding]::new($false))
    $raw=& py -3 -I -B $pyFile $rq.nonce 2>$null
    if($LASTEXITCODE -ne 0){throw 'BREEDER_READ_FAILED'}
}finally{Remove-Item -LiteralPath $pyFile -Force -ErrorAction SilentlyContinue}
$v=($raw|Out-String).Trim()|ConvertFrom-Json
if($v.schema -cne 'TTV-BREEDER-CHECKPOINT-READ-V1' -or $v.nonce -cne $rq.nonce){throw 'BREEDER_READ_BINDING'}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\breeder-checkpoint-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
