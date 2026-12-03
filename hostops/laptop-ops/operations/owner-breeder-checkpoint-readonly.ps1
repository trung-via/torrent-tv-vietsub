# Read only: exact Breeder EN receipt, existing P2 checkpoints, contextual P4 logs.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'BREEDER_READ_CONTEXT'}
$py=@'
import os,sys,pathlib,json,re,subprocess,shutil
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
out={"schema":"TTV-BREEDER-CHECKPOINT-READ-V1","nonce":sys.argv[1],"status":"UNVERIFIED","en_cues":0,"revision":0,"windows":0,"translated_cues":0,"final":"UNVERIFIED","first_origin":"UNVERIFIED","p4_cursor_source":"UNVERIFIED","post_resume_revision_200":0,"post_resume_revision_204":0,"original_claims":0,"original_done":0,"original_blocked":0,"new_session_events":0}
def main():
    sys.path.insert(0,str(root/"app"/"poc"/"p2-aisub"))
    from translator_gateway import preflight_antigravity
    cli=preflight_antigravity()
    result=subprocess.run([cli,"--help"],capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=30)
    if result.returncode!=0:raise ValueError("AGY_HELP_FAILED")
    helptext=result.stdout+"\n"+result.stderr
    if "--list-models" in helptext:
        inv=subprocess.run([cli,"--list-models"],capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=45)
        if inv.returncode!=0:raise ValueError("AGY_MODEL_LIST_FAILED")
        helptext=inv.stdout+"\n"+inv.stderr
    elif re.search(r"(?m)^\s+models\s{2,}",helptext):
        inv=subprocess.run([cli,"models","--help"],capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=30)
        if inv.returncode==0 and re.search(r"(?m)^\s+list\s{2,}",inv.stdout):
            inv=subprocess.run([cli,"models","list"],capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=45)
            if inv.returncode==0:helptext=inv.stdout+"\n"+inv.stderr
    med=bool(re.search(r"(?<![\w-])gemini-4-hydrogen-medium(?![\w-])",helptext,re.I))
    neon=bool(re.search(r"(?<![\w-])gemini-4-neon-low(?![\w-])",helptext,re.I))
    out["status"]="AGY_ALIAS_MEDIUM_"+("FOUND" if med else "NOT_ADVERTISED")+"_NEON_"+("FOUND" if neon else "NOT_ADVERTISED")
try:main()
except Exception as exc:
    code=str(exc)
    out["status"]=code if re.fullmatch(r"[A-Z0-9_]{1,90}",code) else "AGY_MODEL_PREFLIGHT_UNVERIFIED"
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
