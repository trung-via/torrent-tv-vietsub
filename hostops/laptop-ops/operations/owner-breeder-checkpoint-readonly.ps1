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
def digest(data):return hashlib.sha256(data).hexdigest()
def require(ok,code):
    if not ok:raise ValueError(code)
def main():
    sys.path.insert(0,str(root/"app"/"poc"/"p2-aisub"))
    from cue_pipeline import parse_cues
    folder=pathlib.Path.home()/"Downloads"/"Breeder-QA-20261203"
    en=(folder/"Breeder.en.srt").read_bytes()
    vi=(folder/"Breeder.vi.srt").read_bytes()
    require(digest(en)=="6a6271648ea81895737e4ffc0e35d51c96f4241ca5b81e02a17be202448a0da9" and digest(vi)=="fd92b756755e27d156bdee35751db58f791e4d50d3ba88fcca9b054e5d61a082","NEON_QA_SOURCE_HASH")
    a,b=parse_cues(en,"srt"),parse_cues(vi,"srt")
    require(len(a)==len(b)==1240,"NEON_QA_SOURCE_COUNT")
    payload={"schema":"BREEDER-NEON-SEMANTIC-QA-V1","source_sha256":digest(en),"baseline_sha256":digest(vi),"candidate":"ba8614a0bf7ad6dc862f1ae825f45aa34c5ff8b1","requested_model":"gemini-4-neon-low","windows":[]}
    for lo,hi,suffix in ((1,50,"first50"),(291,410,"291-410"),(651,770,"651-770")):
        dest=folder/("Model-Benchmark-R1-"+suffix)
        attempt=json.loads((dest/"neon.attempt.json").read_text(encoding="utf-8"))
        result=json.loads((dest/"neon.result.json").read_text(encoding="utf-8"))
        raw=(dest/("neon-"+suffix+".srt")).read_bytes()
        require(attempt["model_requested"]==result["model_requested"]=="gemini-4-neon-low" and attempt["source_sha256"]==digest(en) and attempt["candidate"]==payload["candidate"] and attempt["ids"]==list(range(lo,hi+1)),"NEON_QA_BINDING")
        require(result["sha256"]==digest(raw),"NEON_QA_OUTPUT_HASH")
        target=parse_cues(raw,"srt")
        require(len(target)==hi-lo+1==result["cues"],"NEON_QA_OUTPUT_COUNT")
        rows=[]
        for src,old,new in zip(a[lo-1:hi],b[lo-1:hi],target):
            require((src.start_ms,src.end_ms)==(old.start_ms,old.end_ms)==(new.start_ms,new.end_ms),"NEON_QA_TIME_MISMATCH")
            rows.append({"id":src.number,"start_ms":src.start_ms,"end_ms":src.end_ms,"en":src.text,"baseline_vi":old.text,"neon_vi":new.text})
        payload["windows"].append({"first":lo,"last":hi,"sha256":digest(raw),"elapsed_ms":result["elapsed_ms"],"reported_model_metadata":result["reported_model_metadata"],"rows":rows})
    data=(json.dumps(payload,ensure_ascii=False,indent=2)+"\n").encode("utf-8")
    path=folder/"Breeder.NeonLow.SemanticQA.json"
    if path.exists():require(path.read_bytes()==data,"NEON_QA_EXISTING_DIFFERENT")
    else:
        with path.open("xb") as f:f.write(data)
    out.update(status="NEON_SEMANTIC_QA_EXPORT_READY",final="VERIFIED",en_cues=1240,translated_cues=sum(len(x["rows"]) for x in payload["windows"]),windows=3)
try:main()
except Exception as exc:
    code=str(exc)
    out["status"]=code if re.fullmatch(r"[A-Z0-9_]{1,90}",code) else "NEON_QA_EXPORT_UNVERIFIED"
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
