# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b27e0df3'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne '54838cc2947df326976433db5858e54c47a0bc9d' -or $q.schema -cne 'TTV-AGY-MOVIE-CHECK-V1' -or $q.title -cne 'Model Citizen' -or $q.year -ne 2026){throw 'E1_READ_BINDING'}
 $py=@'
import json,pathlib,sys,collections,re
run=pathlib.Path(sys.argv[1])
result=json.loads((run/"result.json").read_text(encoding="utf-8-sig"))
final=result.get("model_final") or {}
if final.get("status")!="CANDIDATE_SELECTED" or final.get("request_id")!=result["request_id"] or final.get("title")!="Model Citizen" or final.get("year")!=2026:
    print("E1_SHAPE_FINAL_UNBOUND");sys.exit(0)
label=" ".join(final["candidate"]["release"].casefold().split())
c=collections.Counter()
readtools={"take_snapshot","evaluate_script"}
payloadkeys={"output","result","response","content","data","tool_result","toolResult","tool_output","toolOutput"}
def ident(st,info,e):
    for obj in (info,st,e):
        for k in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId"):
            v=obj.get(k)
            if type(v) in (str,int) and v!="":return (k,str(v))
    return None
def hits(value):
    if isinstance(value,str):return bool(label and label in " ".join(value.casefold().split()))
    if isinstance(value,list):return any(hits(v) for v in value)
    if isinstance(value,dict):return any(hits(v) for v in value.values())
    return False
def payloads(v,path=()):
    if isinstance(v,dict):
        for k,x in v.items():
            if k in ("parameters","arguments","input","prompt","model_final"):continue
            p=path+(k,)
            if k in payloadkeys and x not in (None,"",[],{}):yield p,x
            if isinstance(x,(dict,list)):yield from payloads(x,p)
    elif isinstance(v,list):
        for x in v:yield from payloads(x,path+("[]",))
byid={};pending=None
for line in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
    try:e=json.loads(line)
    except ValueError:c["bad"]+=1;continue
    if not isinstance(e,dict):continue
    st=e.get("step_update")
    if not isinstance(st,dict):
        if any("tool" in k.casefold() for k in e):c["other_tool"]+=1
        continue
    if st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info")
    if not isinstance(info,dict):c["missing_info"]+=1;continue
    key=ident(st,info,e);p=info.get("parameters")
    if isinstance(p,dict) and p.get("ToolName"):
        pending=p["ToolName"]
        if key is not None:byid[key]=pending
    tool=byid.get(key) if key is not None else pending
    direct=info.get("output")
    if "output" in info:
        c["direct"]+=1
        if tool in readtools:c["directread"]+=1
        elif tool:c["otherdirect"]+=1
        else:c["unpaired"]+=1
    alt=[(p,x) for p,x in payloads(e) if p!=("step_update","tool_info","output") and p[:3]!=("step_update","tool_info","output")]
    if alt:
        c["alt"]+=1
        if tool in readtools:
            c["altread"]+=1
            if any(hits(x) for _,x in alt):c["althit"]+=1
        elif tool is None:c["altunknown"]+=1
    if "output" in info or info.get("error") or st.get("error"):
        if key is not None:byid.pop(key,None)
        if tool==pending:pending=None
print("E1_SHAPE_D"+str(c["direct"])+"_R"+str(c["directread"])+"_O"+str(c["otherdirect"])+"_U"+str(c["unpaired"])+"_A"+str(c["alt"])+"_AR"+str(c["altread"])+"_H"+str(c["althit"])+"_X"+str(c["altunknown"])+"_M"+str(c["missing_info"])+"_T"+str(c["other_tool"])+"_J"+str(c["bad"]))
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
