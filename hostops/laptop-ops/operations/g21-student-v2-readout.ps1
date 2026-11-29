Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-human-draft-readout-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,base64,hashlib
root,spool,run=map(pathlib.Path,sys.argv[1:4])
source="9581e6e4501417bd7afe9c2742d2111377faa50c"
def read(p):
    if not p.is_file() or p.is_symlink() or p.stat().st_size>4194304:return ""
    return p.read_text(encoding="utf-8-sig",errors="strict")
def obj(p):
    try:
        v=json.loads(read(p))
        return v if isinstance(v,dict) else {}
    except (ValueError,OSError):return {}
prior=[]
for p in (spool/"History").glob("receipt-*.json"):
    v=obj(p);n=v.get("nonce","")
    if v.get("source_commit")!=source or v.get("result")!="SUCCESS" or not re.fullmatch("[a-f0-9]{32}",str(n)):continue
    q=obj(spool/"History"/("request-"+n+".json"))
    if q.get("nonce")==n and q.get("source_commit")==source:prior.append(n)
if len(prior)!=1:print("G21_NEON_READOUT_RECEIPT_COUNT_"+str(len(prior)));sys.exit(0)
d=root/("g21-human-draft-readout-"+prior[0])
result=obj(d/"NEON_AUDIT_RESULT.json")
answer=read(d/"NEON_AUDIT_REPORT.txt")
evidence=obj(d/"audit-evidence.json")
if result.get("status")!="REPORT_RECEIVED" or result.get("model")!="gemini-4-neon-high" or result.get("elapsed_ms")!=166988 or result.get("tool_events")!=0 or evidence.get("source_commit")!="f8aefcf03d07e675d87e4c0313c6c311de092840" or evidence.get("source_run")!=46236347676:print("G21_NEON_READOUT_BIND_DRIFT");sys.exit(0)
records=[json.loads(l) for l in read(d/"neon-stdout.jsonl").splitlines()]
answers=[e["result"]["response"] for e in records if isinstance(e,dict) and e.get("event")=="result" and isinstance(e.get("result"),dict) and isinstance(e["result"].get("response"),str) and e["result"]["response"].strip()]
if not answers or answers[-1].replace("\r\n","\n")!=answer or len(answers[-1].encode("utf-8"))!=10224:print("G21_NEON_REPORT_DRIFT");sys.exit(0)
parsed={}
for match in re.finditer(r"\{",answer):
    try:v,_=json.JSONDecoder().raw_decode(answer[match.start():])
    except ValueError:continue
    if isinstance(v,dict) and isinstance(v.get("findings"),list):parsed=v;break
if parsed!=result.get("findings") or len(parsed.get("findings",[]))!=7:print("G21_NEON_JSON_DRIFT");sys.exit(0)
expected=[("CLI_STARTUP","MEASURE_FIRST","OBSERVED"),("CONFIG","PREPARE_DETERMINISTIC","MIXED"),("TOOL_INIT","REUSE_STATIC","MIXED"),("SESSION_IDENTITY","READ_FRESH","MIXED"),("METADATA","REDUCE_REDUNDANT_READS","MIXED"),("REPORT","DETERMINISTIC_REPORT","MIXED"),("BENCHMARK","TEST_FIXTURE","HYPOTHESIS")]
clean=[]
redactions=0
def safe_text(v):
    global redactions
    if not isinstance(v,str):raise ValueError("REPORT_TEXT_TYPE")
    # The audit received only generic timing data. Remove locators, credentials and private absolute paths if unexpectedly present.
    for pattern in (r"(?i)(?:https?://|magnet:\?|file://)[^\s<>\"']+",r"(?i)\b(?:[A-Z]:[\\/]|\\\\)[^\r\n\"'<>|]+",r"(?i)\b(?:bearer|api[_ -]?key|password|secret|token)\s*[:=]\s*[^\s,;]+",r"\b[0-9a-fA-F]{40,}\b"):
        v,n=re.subn(pattern,"[REDACTED]",v);redactions+=n
    return v
for row,ex in zip(parsed["findings"],expected):
    if tuple(row.get(k) for k in ("stage","recommendation","basis"))!=ex:print("G21_NEON_FINDING_DRIFT");sys.exit(0)
    clean.append({"stage":ex[0],"recommendation":ex[1],"basis":ex[2],"rationale":safe_text(row.get("rationale"))})
summary=safe_text(parsed.get("summary"))
data=json.dumps({"findings":clean,"summary":summary},ensure_ascii=False,separators=(",",":")).encode("utf-8")
# Explicit UTF-8 Base32 transport for the existing uppercase-only diagnostic receipt.
encoded=base64.b32encode(data).decode("ascii").rstrip("=")
chunks=[encoded[i:i+400] for i in range(0,len(encoded),400)]
lines=[f"G21_FULL_R1_SUMMARY=BOUND:1,MODEL:NEON_HIGH,ELAPSED_MS:166988,ORIGINAL_BYTES:10224,FINDINGS:7,ENCODING:BASE32,CHUNKS:{len(chunks)},REDACTIONS:{redactions},PAYLOAD_SHA256:{hashlib.sha256(data).hexdigest().upper()}"]
lines.extend(f"G21_FULL_R2_A{i}="+v for i,v in enumerate(chunks,1))
assert len(lines)<=100
assert all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",l) for l in lines)
nonce=sys.argv[4]
assert re.fullmatch("[a-f0-9]{32}",nonce)
payload=json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
assert len(payload.encode("utf-8"))<=32768
(spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(payload,encoding="utf-8")
print("G21_NEON_DETAIL_READOUT_READY")
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
