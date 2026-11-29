Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$pin='981c9ca702055253b9c8dde907e3cf622e48dedd'
$hist=Join-Path $spool 'History'
$code='G21_HEART_READOUT_UNAVAILABLE'
try {
    $old=@(Get-ChildItem -LiteralPath $hist -File -Filter 'request-*.json'|ForEach-Object{Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json}|Where-Object{$_.source_commit -ceq $pin})
    if($old.Count -ne 1 -or $old[0].nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_BIND'}
    $nonce=$old[0].nonce
    $rr=Get-Content -LiteralPath (Join-Path $hist ('receipt-'+$nonce+'.json')) -Raw|ConvertFrom-Json
    if($rr.schema -cne 'TTV-LAPTOP-HOSTOPS-RECEIPT-V1' -or $rr.source_commit -cne $pin -or $rr.nonce -cne $nonce -or $rr.result -cne 'SUCCESS'){throw 'RECEIPT_BIND'}
    $stage=Get-Content -LiteralPath (Join-Path $spool ('Receipts\odyssey-stage-'+$nonce+'.json')) -Raw|ConvertFrom-Json
    if($stage.nonce -cne $nonce -or $stage.reason -cne 'G21_HEART_METADATA_UNVERIFIED_M4_E0_F1_T68101'){throw 'STAGE_BIND'}
    $run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\NativeBrowserTest\g21-skill-heart-public-metadata-'+$nonce)
    $meta=Get-Content -LiteralPath (Join-Path $run 'metadata.json') -Raw|ConvertFrom-Json
    $b=Get-Content -LiteralPath (Join-Path $run 'BRAIN_HANDOFF.json') -Raw|ConvertFrom-Json
    if($meta.title -cne 'Heart of the Beast' -or $meta.year -ne 2026 -or $meta.source -cne 'ext.to' -or $meta.match -cnotin @('FOUND','NOT_FOUND','UNKNOWN')){throw 'META_BIND'}
    if($b.scope -cne 'PUBLIC_TITLE_YEAR_ONLY' -or $b.skill_sha256 -cne '08491c8683527188fc703a591d6ab34a77e8afe7e33b3965fdeb06ffe4a67135' -or $b.match_reported -cne $meta.match -or $b.elapsed_ms -ne 68101 -or $b.mcp_outcomes -ne 4 -or $b.mcp_errors -ne 0 -or $b.file_valid -ne $true -or $b.status -cne 'METADATA_UNVERIFIED'){throw 'HANDOFF_BIND'}
    $trace=Join-Path $run 'agy-stdout.jsonl'
    $item=Get-Item -LiteralPath $trace -Force
    if($item.Length -le 0 -or $item.Length -gt 16777216 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'TRACE_INVALID'}
    # Inspect original trace only; report allowlisted operation names and abstract flags.
    # Never emit raw scripts, page contents, arguments, URLs, or media identifiers.
    $py=@'
import json,re,sys,pathlib
p=pathlib.Path(sys.argv[1])
names={"list_pages":"L","select_page":"S","evaluate_script":"D","fill":"F","click":"C","press_key":"K"}
title=re.compile(r"heart\s+of\s+the\s+beast",re.I)
year=re.compile(r"\b2026\b")
def walk(v,depth=0):
    if depth>20:return
    if isinstance(v,str):
        yield v
        if v.lstrip().startswith(("{","[")):
            try:yield from walk(json.loads(v),depth+1)
            except (ValueError,RecursionError):pass
    elif isinstance(v,dict):
        for k,x in v.items():
            if k.lower() not in ("output","response","result","stdout","stderr"):yield from walk(x,depth+1)
    elif isinstance(v,list):
        for x in v:yield from walk(x,depth+1)
def flags(parts):
    ids=set()
    for x in parts:
        if len(x)<160:
            leaf=re.split(r"[/.:]",x.strip())[-1]
            if leaf in names:ids.add(names[leaf])
        for n in names:
            if re.search(r'(?<![a-zA-Z0-9_])'+n+r'(?![a-zA-Z0-9_])',x):ids.add(names[n])
    tool=next(iter(ids)) if len(ids)==1 else "U"
    q=int(any(title.search(x) for x in parts))
    y=int(any(year.search(x) for x in parts))
    dom=int(any(re.search(r'\b(?:document|querySelector|querySelectorAll|innerText|textContent)\b',x) for x in parts))
    mutate=int(any(re.search(r'\b(?:click|dispatchEvent|submit|fill)\s*\(|\.(?:value|location)\s*=',x) for x in parts))
    return tool+str(q)+str(y)+str(dom)+str(mutate)
rows=[];pending=[];unknown=0
for line in p.read_text(encoding="utf-8",errors="replace").splitlines():
    try:e=json.loads(line)
    except ValueError:continue
    if not isinstance(e,dict):continue
    st=e.get("step_update")
    if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
    info=st.get("tool_info")
    if not isinstance(info,dict):continue
    parts=list(walk(st))
    if "output" not in info:
        pending.append(parts)
        continue
    # Use preceding input event only when uniquely paired within the same sequential trace.
    if len(pending)==1:parts=pending[0]+parts
    elif len(pending)>1:unknown+=1
    pending=[]
    rows.append(flags(parts))
if len(rows)!=4:print("G21_CALL_BIND_MISMATCH")
else:print("G21_CALL_"+"_".join(rows)+"_P"+str(min(unknown,99))+"_R"+str(min(len(pending),99)))
'@
    $out=@(& py -3 -I -B -c $py $trace)
    if($LASTEXITCODE -ne 0 -or $out.Count -ne 1 -or [string]$out[0] -cnotmatch '^G21_CALL_(?:[LSDFCKU][01]{4}_){4}P[0-9]{1,2}_R[0-9]{1,2}$|^G21_CALL_BIND_MISMATCH$'){throw 'CALL_READ'}
    $code=[string]$out[0]
} catch {
    $code='G21_HEART_READOUT_UNAVAILABLE'
}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
