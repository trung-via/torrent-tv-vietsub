# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b25c7e22'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne 'd661cdab4ed721ef879ffa8659c5052cc6b50c9e' -or $q.schema -cne 'TTV-AGY-MOVIE-CHECK-V1' -or $q.title -cne 'Model Citizen' -or $q.year -ne 2026){throw 'E1_READ_BINDING'}
 $py=@'
import json,re,pathlib,sys,collections
run=pathlib.Path(sys.argv[1])
rows=[]
for l in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
    try:
        x=json.loads(l)
        if isinstance(x,dict):rows.append(x)
    except ValueError:pass
# Fixed categories only; no source URLs, private content or free text exported.
def classify(v):
    t=json.dumps(v,ensure_ascii=True).lower()
    for name,p in (("ACCESS",r"access denied|forbidden|captcha|verify.*human|403"),("PAGE",r"page.?id|no page|page.*not found|no selected page"),("ARGS",r"invalid argument|invalid params|required|validation|schema"),("TIMEOUT",r"timeout|timed out"),("MCP",r"mcp|connection|transport"),("OTHER",r".")):
        if re.search(p,t):return name
    return "UNKNOWN"
errors=[]; direct=0; other=0; snap_steps=0; title=0; types=collections.Counter()
for e in rows:
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info")
    if not isinstance(info,dict):continue
    p=info.get("parameters")
    tool=p.get("ToolName") if isinstance(p,dict) else None
    if tool=="take_snapshot":snap_steps+=1
    err=info.get("error") or st.get("error")
    if err:errors.append(classify(err))
    if "output" in info:direct+=1
    for obj in (info,st,e):
        for k in ("result","response","tool_result","tool_output","output","content"):
            if k not in obj or (obj is info and k=="output"):continue
            v=obj[k];other+=1
            raw=json.dumps(v,ensure_ascii=True)
            if re.search(r"Model[ ._-]+Citizen",raw,re.I) and re.search(r"\b2026\b",raw):title+=1
            types[k]+=1
# Count independent payload locations, never claim title hit is bound page proof.
kind=errors[0] if len(set(errors))==1 else ("MULTIPLE" if errors else "NONE")
print("E1_TRACE_ERR_"+kind+"_D"+str(direct)+"_O"+str(other)+"_M"+str(title)+"_S"+str(snap_steps))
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
