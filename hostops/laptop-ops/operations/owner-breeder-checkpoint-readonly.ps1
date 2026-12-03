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
