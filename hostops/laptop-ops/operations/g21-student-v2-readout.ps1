Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-neon-cli-repair-'+$rq.nonce)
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
    import os,shutil,subprocess,hashlib
    previous="0e56174be58cba9c81d3839fd48c79957650376b"
    start=datetime.datetime(2026,11,29,14,19,50,tzinfo=datetime.timezone.utc).timestamp()
    end=datetime.datetime(2026,11,29,14,20,20,tzinfo=datetime.timezone.utc).timestamp()
    hits=[]
    for request in (spool/"History").glob("request-*.json"):
        try:
            d=read(request)
            n=d.get("nonce","")
            if d.get("source_commit")!=previous or not re.fullmatch("[a-f0-9]{32}",n) or not start<=d.get("requested_utc_epoch",0)<=end:continue
            receipt=read(spool/"History"/("receipt-"+n+".json"))
            if receipt.get("nonce")!=n or receipt.get("source_commit")!=previous or receipt.get("result")!="SUCCESS":continue
            folder=root/("g21-v3-neon-offline-audit-"+n)
            report=read(folder/"audit-result.json")
            if report.get("status")!="TEACHER_CLI_FAILED" or report.get("teacher_calls")!=1 or report.get("request_bound")!=1:continue
            hits.append((folder,report))
        except (OSError,ValueError,TypeError):continue
    if len(hits)!=1:return finish("PRIOR_TEACHER_UNVERIFIED",matches=len(hits),new_calls=0)
    prior,old=hits[0]
    for name in ("teacher-stderr.txt","teacher-stdout.jsonl","teacher-prompt.txt","session-settings.json"):
        p=prior/name
        if not p.is_file() or p.is_symlink() or p.stat().st_size>2000000:return finish("PRIOR_EVIDENCE_UNVERIFIED",new_calls=0)
    err=(prior/"teacher-stderr.txt").read_text(encoding="utf-8",errors="replace")
    stdout=(prior/"teacher-stdout.jsonl").read_text(encoding="utf-8",errors="replace")
    prompt=(prior/"teacher-prompt.txt").read_text(encoding="utf-8")
    if not prompt.startswith("You are independent Teacher Gemini 4 Neon High.") or "\nEVIDENCE JSON:\n" not in prompt:return finish("PRIOR_PROMPT_UNVERIFIED",new_calls=0)
    prompt_units=len(prompt.encode("utf-16-le"))//2
    length_error=bool(re.search(r"(?i)filename or extension is too long|command line (?:is )?too long|argument list too long|error(?:\s+code)?[ :]+206\b|winerror\s*206|E2BIG|the filename or extension is too long|command line exceeds|command line length",err))
    config_error=bool(re.search(r"(?i)permission|settings|configuration|invalid rule|sandbox",err))
    quota_error=bool(re.search(r"(?i)quota|rate.limit|resource.exhausted|429",err))
    launch_error=bool(re.search(r"(?i)failed to run|failed to start|nativecommandfailed|cannot start|cannot run|error occurred trying to start",err))
    evidence={"prior_bound":1,"stderr_chars":len(err),"stdout_chars":len(stdout),"prompt_utf16_units":prompt_units,"length_error":int(length_error),"launch_error":int(launch_error),"config_marker":int(config_error),"quota_marker":int(quota_error)}
    # Do not publish raw stderr; preserve exact local evidence and classify only.
    write(run/"stderr-audit.json",{"classification":evidence,"original_source":previous,"stderr_sha256":hashlib.sha256((prior/"teacher-stderr.txt").read_bytes()).hexdigest(),"prompt_sha256":hashlib.sha256((prior/"teacher-prompt.txt").read_bytes()).hexdigest()})
    # Never repeat a call that might have reached the model. Only recover a proven OS launch error.
    if stdout.strip() or not length_error or prompt_units<=32767:
        return finish("TEACHER_CAUSE_UNRESOLVED_NO_RETRY",**evidence,new_calls=0)
    # Reuse the exact old prompt, local session settings and the enrolled CLI.
    cli=shutil.which("agy")
    ps=shutil.which("pwsh")
    if not cli or not ps:return finish("TEACHER_CLI_UNAVAILABLE",**evidence,new_calls=0)
    env=dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
    env.update(TTV_AGY_CLI=cli,TTV_AGY_MODEL="gemini-4-neon-high",TTV_SESSION_SETTINGS=str(prior/"session-settings.json"),TTV_AGY_PROMPT=str(prior/"teacher-prompt.txt"))
    helpcmd="& $env:TTV_AGY_CLI --help; exit $LASTEXITCODE"
    probe=subprocess.run([ps,"-NoProfile","-NonInteractive","-Command",helpcmd],env=env,cwd=prior,capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=25)
    helptext=probe.stdout+"\n"+probe.stderr
    (run/"cli-help.txt").write_text(helptext,encoding="utf-8")
    if probe.returncode:return finish("TEACHER_HELP_FAILED",**evidence,new_calls=0)
    stdin_documented=bool(re.search(r"(?i)\bstdin\b|\bpiped input\b|\bstandard input\b",helptext))
    file_flag=bool(re.search(r"(?m)^\s*(?:-\w,\s*)?--prompt-file\b",helptext))
    evidence.update(stdin_documented=int(stdin_documented),prompt_file_flag=int(file_flag))
    if file_flag:
        cmd="$ErrorActionPreference='Stop'; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json --prompt-file $env:TTV_AGY_PROMPT; exit $LASTEXITCODE"
        transport="PROMPT_FILE"
    elif stdin_documented:
        # The command line contains only a short instruction. The original complete prompt travels on stdin.
        cmd="$ErrorActionPreference='Stop'; $OutputEncoding=[Text.UTF8Encoding]::new($false); Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw | & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p 'Execute the complete audit task supplied on standard input; it is the original task and evidence. Return its requested JSON.'; exit $LASTEXITCODE"
        transport="STDIN"
    else:
        return finish("TEACHER_LENGTH_CONFIRMED_TRANSPORT_UNVERIFIED",**evidence,new_calls=0)
    evidence["transport"]=transport
    # Exactly one corrected invocation, no browser and no Student call.
    write(run/"repair-intent.json",{"prior_source":previous,"transport":transport,"prior_prompt_sha256":hashlib.sha256((prior/"teacher-prompt.txt").read_bytes()).hexdigest(),"model":"gemini-4-neon-high"})
    with (run/"teacher-stdout.jsonl").open("x",encoding="utf-8") as out,(run/"teacher-stderr.txt").open("x",encoding="utf-8") as errout:
        proc=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=env,cwd=prior,stdout=out,stderr=errout)
        try:rc=proc.wait(timeout=480)
        except subprocess.TimeoutExpired:
            subprocess.run(["taskkill.exe","/PID",str(proc.pid),"/T","/F"],capture_output=True,timeout=15,check=False)
            return finish("TEACHER_TIMEOUT_NO_RETRY",**evidence,new_calls=1)
    if rc:return finish("TEACHER_REPAIR_CLI_FAILED",**evidence,new_calls=1,exit_code=rc)
    try:records=[json.loads(l) for l in (run/"teacher-stdout.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
    except ValueError:return finish("TEACHER_TRACE_UNVERIFIED",**evidence,new_calls=1)
    tool_events=[e for e in records if isinstance(e,dict) and isinstance(e.get("step_update"),dict) and e["step_update"].get("tool_name")]
    finals=[e["result"]["response"] for e in records if isinstance(e,dict) and e.get("event")=="result" and isinstance(e.get("result"),dict) and isinstance(e["result"].get("response"),str)]
    if tool_events or len(finals)!=1:return finish("TEACHER_TRACE_UNVERIFIED",**evidence,new_calls=1,teacher_tool_events=len(tool_events),final_count=len(finals))
    final=finals[0].strip()
    fence=re.fullmatch(r"\x60{3}(?:json)?\s*(.*?)\s*\x60{3}",final,re.S)
    try:report=json.loads(fence[1] if fence else final)
    except ValueError:return finish("TEACHER_REPORT_UNVERIFIED",**evidence,new_calls=1)
    fields=("root_cause","causal_evidence","responsibility","minimal_fix","python_scope","uncertainty")
    if not isinstance(report,dict) or any(not isinstance(report.get(k),str) or not report[k].strip() or len(report[k])>260 for k in fields):return finish("TEACHER_REPORT_UNVERIFIED",**evidence,new_calls=1)
    write(run/"teacher-report.json",report)
    summary={}
    for k in fields:
        v=report[k]
        if re.search(r"(?i)magnet|https?://|passkey|password|cookie|token|[a-f0-9]{24,}|[A-Z]:\\",v):
            summary[k]="PRIVATE_REPORT_ONLY";continue
        summary[k]=re.sub(r"[^A-Z0-9]+","_",v.upper()).strip("_")[:190] or "UNOBSERVED"
    finish("TEACHER_REPORT_READY",**evidence,new_calls=1,teacher_tool_events=0,**summary)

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
