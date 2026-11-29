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
    $audit=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\NativeBrowserTest\g21-neon-skill-audit-'+$rq.nonce)
    New-Item -ItemType Directory -Path $audit -ErrorAction Stop|Out-Null
    $owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
    $installed=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest\G21MovieSkillWorkspace\.agents\skills\ttv-movie-workflow\SKILL.md'
    $py=@'
import sys,pathlib,os,json,re,hashlib,subprocess,shutil,time
owner,original,audit,installed=map(pathlib.Path,sys.argv[1:])
sys.path.insert(0,str(owner/"app/poc/p2-aisub"))
from translator_gateway import preflight_antigravity,_validated_antigravity_alias
def write(p,x):p.write_text(json.dumps(x,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
def read(p):
    if not p.is_file():return {}
    v=json.loads(p.read_text(encoding="utf-8-sig"))
    if not isinstance(v,dict):raise ValueError("CONFIG")
    return v
def probe():
    data=installed.read_bytes()
    if hashlib.sha256(data).hexdigest()!="08491c8683527188fc703a591d6ab34a77e8afe7e33b3965fdeb06ffe4a67135":return "G21_NEON_SKILL_DRIFT"
    skill=data.decode("utf-8")
    # Derive sanitized evidence from the actual original run. No raw browser content or links sent.
    rows=[]
    for line in (original/"agy-stdout.jsonl").read_text(encoding="utf-8",errors="replace").splitlines():
        try:e=json.loads(line)
        except ValueError:continue
        if not isinstance(e,dict):continue
        st=e.get("step_update")
        if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
        info=st.get("tool_info")
        if not isinstance(info,dict) or "output" not in info:continue
        out=info["output"]
        raw=json.dumps(out,ensure_ascii=False)
        rows.append({"shape":type(out).__name__,"title_present":bool(re.search(r"heart\s+of\s+the\s+beast",raw,re.I)),"year_present":bool(re.search(r"\b2026\b",raw)),"empty":not bool(out),"characters":len(str(out))})
    if len(rows)!=4 or any(x["title_present"] for x in rows):return "G21_NEON_TRACE_DRIFT"
    evidence={"scope":"metadata-only","reported":"FOUND","observed":rows,"call_order_from_bound_audit":["list_pages","select_page","evaluate_script","evaluate_script"],"third_call_flags":"input title/year, DOM, mutation","fourth_call_flags":"DOM read, no input title/year","cli_exit":0,"mcp_errors":0,"elapsed_ms":68101,"uncertainty":"No raw page evidence of title. Tool log may not contain complete page state."}
    write(audit/"evidence.json",evidence)
    options={
      "A":"Chỉ xác nhận tìm thấy khi dữ liệu thực tế đọc được từ trang chứng minh tên phim và năm phát hành phù hợp. Nếu chưa xác minh được, không xác nhận đã tìm thấy và không chuyển giao ứng viên.",
      "B":"Không dùng tên phim và năm trong yêu cầu làm bằng chứng kết quả. Chỉ xác nhận ứng viên khi dữ liệu quan sát thực tế chứng minh khớp tên phim và năm; nếu chưa đủ bằng chứng, không chuyển giao ứng viên."
    }
    prompt="Bạn là Neon High, kiểm toán độc lập kết quả thử nghiệm metadata. Không dùng công cụ, không duyệt web, không truy cập hoặc tải nội dung phim, không thực thi workflow. Dữ liệu dưới đây là bằng chứng đã lọc từ nhật ký phiên cũ. Xác định điểm thất bại đầu tiên, phân biệt nguyên nhân gốc đã chứng minh với suy luận. Chọn một bổ sung tối thiểu A hoặc B để tránh báo cáo FOUND thiếu bằng chứng (hoặc HOLD nếu chưa thể đề xuất). Giữ nguyên các phương pháp khác và giới hạn nội dung được phép sử dụng. Không đề xuất cải tiến tìm/tải bản phát hành. Trả đúng JSON duy nhất với cause thuộc UNSUPPORTED_FOUND, TRACE_INCOMPLETE, OTHER; confidence thuộc CONFIRMED, PARTIAL, UNKNOWN; patch thuộc A,B,HOLD; rationale là giải thích ngắn. Không gọi tool.\nEVIDENCE:\n"+json.dumps(evidence,ensure_ascii=False)+"\nOPTIONS:\n"+json.dumps(options,ensure_ascii=False)+"\nCURRENT SKILL:\n"+skill
    cli=preflight_antigravity()
    model=_validated_antigravity_alias("gemini-4-neon-high","high")
    ps=shutil.which("pwsh")
    if not ps:return "G21_NEON_NO_PWSH"
    home=pathlib.Path.home()
    primary=home/".gemini/antigravity-cli/settings.json"
    shared=home/".gemini/config/config.json"
    config=read(primary)
    for key in ("allow","deny","ask"):
        rules=config.get("permissions",{}).get(key,[])
        if not isinstance(rules,list):return "G21_NEON_CONFIG_SCHEMA"
        for i,v in enumerate(rules):
            if isinstance(v,str) and re.fullmatch(r"(?:read_file|write_file)\(\.git[/\\]aios[/\\]?\)",v):rules[i]=v[:v.index("(")+1]+(audit/".git"/"aios").as_posix()+")"
    if re.search(r"\.git[/\\]aios",json.dumps(read(shared))):return "G21_NEON_SHARED_RULE_UNVERIFIED"
    if config.get("agentMode")=="auto":config.pop("agentMode")
    override=audit/"session-settings.json";write(override,config)
    # No browser MCP or skill invocation in this workspace: one independent text review only.
    env=dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
    promptfile=audit/"audit-prompt.txt";promptfile.write_text(prompt,encoding="utf-8")
    env.update(TTV_AGY_CLI=str(cli),TTV_AGY_MODEL=model,TTV_SESSION_SETTINGS=str(override),TTV_AGY_PROMPT=str(promptfile))
    cmd="$p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
    start=time.monotonic()
    with (audit/"agy-stdout.jsonl").open("w",encoding="utf-8") as of,(audit/"agy-stderr.txt").open("w",encoding="utf-8") as ef:
        child=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],cwd=audit,env=env,stdout=of,stderr=ef)
        try:rc=child.wait(timeout=240)
        except subprocess.TimeoutExpired:
            if child.poll() is None:subprocess.run(["taskkill.exe","/PID",str(child.pid),"/T","/F"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10)
            child.wait(timeout=10);return "G21_NEON_TIMEOUT"
    answers=[];tools=0
    for line in (audit/"agy-stdout.jsonl").read_text(encoding="utf-8",errors="replace").splitlines():
        try:e=json.loads(line)
        except ValueError:continue
        if not isinstance(e,dict):continue
        st=e.get("step_update")
        if isinstance(st,dict) and st.get("tool_name"):tools+=1
        result=e.get("result")
        if e.get("event")=="result" and isinstance(result,dict) and isinstance(result.get("response"),str):answers.append(result["response"].strip())
    if rc or len(answers)!=1 or tools:return "G21_NEON_REVIEW_UNVERIFIED_E"+str(rc).replace("-","N")+"_TOOLS"+str(tools)
    raw=answers[0]
    if raw.startswith("\x60\x60\x60"):raw=re.sub(r"^\x60\x60\x60(?:json)?\s*|\s*\x60\x60\x60$","",raw,flags=re.I)
    try:r=json.loads(raw)
    except ValueError:return "G21_NEON_INVALID_JSON"
    if not isinstance(r,dict) or set(r)!={"cause","confidence","patch","rationale"} or r["cause"] not in ("UNSUPPORTED_FOUND","TRACE_INCOMPLETE","OTHER") or r["confidence"] not in ("CONFIRMED","PARTIAL","UNKNOWN") or r["patch"] not in ("A","B","HOLD") or not isinstance(r["rationale"],str):return "G21_NEON_INVALID_REVIEW"
    write(audit/"neon-review.json",r)
    if r["patch"] in options:
        marker="5. Lưu thông tin cần thiết"
        i=skill.index(marker)
        proposed=skill[:i]+options[r["patch"]]+"\n"+skill[i:]
        (audit/"SKILL.proposed.md").write_bytes(proposed.encode("utf-8"))
    return "G21_NEON_"+r["cause"]+"_"+r["confidence"]+"_PATCH_"+r["patch"]+"_T"+str(round((time.monotonic()-start)*1000))
try:print(probe())
except Exception as e:
    (audit/"audit-error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    print("G21_NEON_LOCAL_ERROR")
'@
    $f=Join-Path $audit 'review.py'
    [IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
    $out=@(& py -3 -I -B $f $owner $run $audit $installed 2> (Join-Path $audit 'python-stderr.txt'))
    if($LASTEXITCODE -ne 0 -or $out.Count -ne 1 -or [string]$out[0] -cnotmatch '^G21_NEON_[A-Z0-9_]{3,80}$'){throw 'NEON_READ'}
    $code=[string]$out[0]
} catch {
    $code='G21_HEART_READOUT_UNAVAILABLE'
}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
