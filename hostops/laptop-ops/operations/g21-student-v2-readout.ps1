Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-9556-audit-readout-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,datetime
root,spool,run=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
def write(p,v):p.write_text(json.dumps(v,ensure_ascii=True,sort_keys=True),encoding="utf-8")
def finish(status,**data):
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",READ_ONLY:1,AGY_CALLS:0"]
    for i,(k,v) in enumerate(data.items(),1):
        s=str(v).upper().replace("-","_")
        if not re.fullmatch("[A-Z0-9_+]{1,90}",s):s="UNOBSERVED"
        lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{s}")
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    print("G21_V3_AUDIT_READOUT_"+status)
def main():
    start=datetime.datetime(2026,11,29,11,11,14,tzinfo=datetime.timezone.utc).timestamp()
    end=datetime.datetime(2026,11,29,11,11,21,tzinfo=datetime.timezone.utc).timestamp()
    matches=[]
    for p in root.glob("g21-v3-9556-offline-audit-*/audit-result.json"):
        if not start<=p.stat().st_mtime<=end:continue
        d=json.loads(p.read_text(encoding="utf-8"))
        if d.get("status")=="BOUND" and d.get("identity_bound")==1 and d.get("mcp_count")==5:matches.append(d)
    if len(matches)!=1:return finish("UNVERIFIED",matches=len(matches))
    d=matches[0]
    keys=["identity_bound","mcp_count","mcp_errors","final_format","marker","browser","page_count","blank_pages","browser_restored","cleanup_reason","snapshot_exists","mcp1","mcp2","mcp3","mcp4","mcp5","error1"]
    finish("BOUND",**{k:d.get(k,"UNOBSERVED") for k in keys})
try:main()
except Exception as e:finish("LOCAL_ERROR",error_kind=type(e).__name__)

'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
