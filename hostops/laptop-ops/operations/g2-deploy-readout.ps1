# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b31d507b'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne 'f523754ed0a42ff6f4fa56cb8c398cb17f99bb57' -or $q.schema -cne 'TTV-AGY-MOVIE-PLAY-V1' -or $q.title -cne 'Model Citizen' -or $q.year -ne 2026){throw 'E1_READ_BINDING'}
 $py=@'
import json,pathlib,sys,collections
run=pathlib.Path(sys.argv[1])
result=json.loads((run/"result.json").read_text(encoding="utf-8-sig"))
final=result.get("model_final")
if result.get("cli_exit")!=0 or result.get("site_evidence")!="SITE_UNVERIFIED":
    print("E1_PLAY_DIAG_RESULT_DRIFT");sys.exit(0)
if not isinstance(final,dict):
    print("E1_PLAY_DIAG_NO_FINAL");sys.exit(0)
if final.get("request_id")!=result["request_id"] or final.get("title")!="Model Citizen" or final.get("year")!=2026:
    print("E1_PLAY_DIAG_FINAL_UNBOUND");sys.exit(0)
status=final.get("status")
status={"CANDIDATE_SELECTED":"C","NO_MATCH":"N","ACCESS_BLOCKED":"B","UNKNOWN":"U"}.get(status,"X")
candidate=final.get("candidate")
present=isinstance(candidate,dict) and isinstance(candidate.get("magnet"),str) and bool(candidate["magnet"].strip())
counts=collections.Counter()
for line in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
    try:e=json.loads(line)
    except ValueError:counts["invalid"]+=1;continue
    if not isinstance(e,dict):continue
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info")
    if not isinstance(info,dict):continue
    p=info.get("parameters")
    if isinstance(p,dict) and p.get("ToolName") in ("take_snapshot","evaluate_script"):counts["read"]+=1
    if "output" in info:
        counts["output"]+=1
        if isinstance(info["output"],str) and info["output"].strip():counts["text"]+=1
    if info.get("error") or st.get("error"):counts["error"]+=1
print("E1_PLAY_DIAG_"+status+"_M"+str(int(present))+"_R"+str(counts["read"])+"_O"+str(counts["output"])+"_T"+str(counts["text"])+"_E"+str(counts["error"])+"_J"+str(counts["invalid"]))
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
