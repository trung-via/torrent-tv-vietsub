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
# Classify only fixed metadata/parameter shapes; never export site URLs or private content.
def args(p):
    vals=[p]
    for k in ("Arguments","arguments","ToolArguments","toolArguments","Args","args","Parameters","parameters"):
        v=p.get(k)
        if isinstance(v,str):
            try:v=json.loads(v)
            except ValueError:continue
        if isinstance(v,dict):vals.append(v)
    return [v["pageId"] for v in vals if "pageId" in v]
sel=[];snap=[];missing=0;wrongtype=0;errs=[];listed=set();outputs=0;pending=None
for e in rows:
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info")
    if not isinstance(info,dict):continue
    p=info.get("parameters")
    if isinstance(p,dict) and p.get("ToolName"):
        t=p["ToolName"];pending=t
        if t in ("select_page","take_snapshot"):
            v=args(p)
            if not v:missing+=1
            elif not all(type(x) is int for x in v):wrongtype+=1
            else:(sel if t=="select_page" else snap).extend(v)
    if "output" in info:
        raw=info["output"]
        if pending=="list_pages":
            s=raw if isinstance(raw,str) else json.dumps(raw,ensure_ascii=True)
            for line in s.splitlines():
                m=re.match(r"^\s*(\d+)\s*:\s*https://(?:www\.)?ext\.to(?:/|$)",line,re.I)
                if m:listed.add(int(m[1]))
        if pending=="take_snapshot":outputs+=1
        pending=None
    err=info.get("error") or st.get("error")
    if err:
        s=json.dumps(err,ensure_ascii=True).lower()
        if re.search(r"(page.?id|page id).{0,70}(required|missing|must|expected)|required.{0,70}page.?id",s):kind="ID_REQUIRED"
        elif re.search(r"no page|page.{0,70}(not found|does not exist|not exist)|unknown page",s):kind="PAGE_NOT_FOUND"
        elif re.search(r"select.{0,50}page|no selected page",s):kind="NO_SELECTION"
        elif re.search(r"page.?id|page id",s):kind="ID_OTHER"
        else:kind="OTHER"
        errs.append(kind)
kind=errs[0] if len(set(errs))==1 else ("MULTI" if errs else "NONE")
match=int(bool(listed and snap and all(x in listed for x in snap)))
print("E1_PAGE_"+kind+"_L"+str(len(listed))+"_S"+str(len(sel))+"_N"+str(len(snap))+"_M"+str(missing)+"_T"+str(wrongtype)+"_B"+str(match)+"_O"+str(outputs))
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
