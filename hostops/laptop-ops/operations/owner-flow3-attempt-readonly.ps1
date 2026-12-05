# Read only original Flow 3 attempt; no provider, browser or TV operation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001bad11db3"
pin="3d7b1136d1868822284c9a2830952c6d06cd5b20"
def read(p,cap=131072):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=cap:raise ValueError()
    return json.loads(p.read_bytes())
def main():
    receipts=[spool/"History"/("receipt-"+rid+".json"),spool/"Receipts"/("receipt-"+rid+".json")]
    if not any(p.is_file() and not p.is_symlink() and (lambda q:q.get("nonce")==rid and q.get("source_commit")==pin and q.get("operation")=="owner-flow3-attempt-readonly" and q.get("result")=="SUCCESS")(read(p)) for p in receipts):return "W_AF93_ORIGINAL_UNBOUND"
    base=root/"LaptopHostOps"/("af-r093-"+rid)
    doc=read(base/"summary.json")
    expected=[41118,3340,3385,3386,3387,"X","X",40524,1,1,0,0,6,0,0,0,1,0,0,0,0,0,0,0]
    if doc.get("schema")!="TTV-AF93-AB-V1" or doc.get("model")!="gemini-4-neon-low" or doc.get("arms")!=[expected]:return "W_AF93_SUMMARY_UNBOUND"
    f=base/"A"/"fixture-events.jsonl"
    if f.is_symlink() or not f.is_file() or f.stat().st_size>131072:return "W_AF93_LOG_UNBOUND"
    rows=[json.loads(line) for line in f.read_text(encoding="utf-8").splitlines()]
    methods=[x.get("method") for x in rows]
    if any(m not in ("started","initialize","tools/list","tools/call","ping","other","parse_error") for m in methods):return "W_AF93_LOG_UNBOUND"
    if methods.count("initialize")!=1 or methods.count("tools/list")!=1 or methods.count("tools/call")!=0:return "W_AF93_LOG_UNBOUND"
    first=next(x["ms"] for x in rows if x["method"]=="started")
    other=next((x["ms"]-first for x in rows if x["method"]=="other"),0)
    parse=next((x["ms"]-first for x in rows if x["method"]=="parse_error"),0)
    return "W_AF93_A_"+"_".join(map(str,[len(rows),methods.count("other"),methods.count("parse_error"),methods.count("ping"),sum(x.get("ok") is False for x in rows),other,parse,int((base/"B").exists())]))
try:print(main())
except Exception:print("W_AF93_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='W_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^W_[A-Z0-9_]{3,86}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
