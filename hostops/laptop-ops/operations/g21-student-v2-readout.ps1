Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-neon-final-readout-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,datetime,collections
root,spool,run=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def write(p,v):p.write_text(json.dumps(v,ensure_ascii=True,sort_keys=True),encoding="utf-8")
def finish(status,**data):
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",OFFLINE_AUDIT:1,NO_LIVE_SEARCH:1"]
    for i,(k,v) in enumerate(data.items(),1):
        s=str(v).upper()
        if not re.fullmatch("[A-Z0-9_:+,]{1,200}",s):s="UNOBSERVED"
        lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{s}")
    write(run/"audit-result.json",{"status":status,**data})
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    print("G21_V3_ACCEPTANCE_AUDIT_"+status)
def norm(s):return " ".join(s.casefold().split())
def main():
    import hashlib,textwrap
    previous="e22132f640dddfd01ba4de30ac787b4fcbcb4f82"
    start=datetime.datetime(2026,11,29,14,25,30,tzinfo=datetime.timezone.utc).timestamp()
    end=datetime.datetime(2026,11,29,14,26,0,tzinfo=datetime.timezone.utc).timestamp()
    hits=[]
    for req in (spool/"History").glob("request-*.json"):
        try:
            d=read(req);n=d.get("nonce","")
            if d.get("source_commit")!=previous or not re.fullmatch("[a-f0-9]{32}",n) or not start<=d.get("requested_utc_epoch",0)<=end:continue
            receipt=read(spool/"History"/("receipt-"+n+".json"))
            if receipt.get("nonce")!=n or receipt.get("source_commit")!=previous or receipt.get("result")!="SUCCESS":continue
            folder=root/("g21-v3-neon-cli-repair-"+n)
            report=read(folder/"audit-result.json")
            if report.get("status")!="TEACHER_TRACE_UNVERIFIED" or report.get("new_calls")!=1 or report.get("final_count")!=1:continue
            hits.append((folder,report))
        except (OSError,ValueError,TypeError):continue
    if len(hits)!=1:return finish("PRIOR_TEACHER_UNVERIFIED",matches=len(hits),new_calls=0)
    prior,old=hits[0]
    trace=prior/"teacher-stdout.jsonl"
    if not trace.is_file() or trace.is_symlink() or not 0<trace.stat().st_size<=16000000:return finish("TRACE_FILE_UNVERIFIED",new_calls=0)
    records=[json.loads(l) for l in trace.read_text(encoding="utf-8").splitlines() if l.strip()]
    tools=[e["step_update"] for e in records if isinstance(e,dict) and isinstance(e.get("step_update"),dict) and e["step_update"].get("tool_name")]
    finals=[e["result"]["response"] for e in records if isinstance(e,dict) and e.get("event")=="result" and isinstance(e.get("result"),dict) and isinstance(e["result"].get("response"),str)]
    if len(tools)!=8 or len(finals)!=1:return finish("TRACE_COUNTS_DRIFT",new_calls=0)
    final=finals[0].strip()
    fence=re.fullmatch(r"\x60{3}(?:json)?\s*(.*?)\s*\x60{3}",final,re.S)
    try:report=json.loads(fence[1] if fence else final)
    except ValueError:report=None
    fields=("root_cause","causal_evidence","responsibility","minimal_fix","python_scope","uncertainty","detailed_report")
    # Only export the designated model answer, not raw trace, tool arguments/results,
    # prompts, candidate rows, or arbitrary additional JSON fields. Redact sensitive
    # material before rendering in the existing human-readable receipt grammar.
    def sanitize(v):
        v=re.sub(r"(?i)magnet:\S+|https?://[^\s\"'<>]+"," REDACTED_LOCATOR ",v)
        v=re.sub(r"(?i)\b[a-f0-9]{24,}\b"," REDACTED_ID ",v)
        v=re.sub(r"(?i)(?:token|password|passkey|authorization|cookie|api[_-]?key)\s*[:=]\s*[^\s,;]+"," REDACTED_SECRET ",v)
        v=re.sub(r"(?i)[A-Z]:\\[^\r\n\"']+"," REDACTED_PATH ",v)
        v=re.sub(r"[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}"," REDACTED_EMAIL ",v)
        v=re.sub(r"\b(?:\d{1,3}\.){3}\d{1,3}\b"," REDACTED_IP ",v)
        v=re.sub(r"[^A-Z0-9_]+"," ",v.upper()).strip()
        return v
    data={"prior_bound":1,"new_calls":0,"tool_event_count":len(tools),"final_count":len(finals),"final_chars":len(final),"json_object":int(isinstance(report,dict))}
    counts=collections.Counter()
    for t in tools:
        name=str(t.get("tool_name",""))
        counts[re.sub(r"[^A-Z0-9_]","_",name.upper())[:50] or "UNKNOWN"]+=1
    data["tool_types"]=",".join(k+":"+str(v) for k,v in counts.items())
    # Refuse to publish an arbitrary nonconforming answer. Keep it privately for
    # inspection rather than output possible unrelated personal files.
    if not isinstance(report,dict):return finish("TEACHER_FINAL_NOT_JSON",**data)
    chunks=[]
    for key in fields:
        value=report.get(key)
        if value is None:continue
        if not isinstance(value,str):return finish("TEACHER_FIELD_TYPE_UNVERIFIED",**data)
        clean=sanitize(value)
        if not clean:continue
        for j,part in enumerate(textwrap.wrap(clean,width=165,break_long_words=True,break_on_hyphens=False),1):
            chunks.append((key.upper()+"_"+str(j),part.replace(" ","_")))
    data["additional_fields"]=len(set(report)-set(fields))
    data["report_fields"]=sum(isinstance(report.get(k),str) for k in fields)
    data["chunks_total"]=len(chunks)
    if len(chunks)>75:return finish("TEACHER_REPORT_TOO_LARGE",**data)
    for k,v in chunks:data[k]=v
    write(run/"teacher-report-private.json",report)
    finish("TEACHER_FINAL_READ",**data)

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
