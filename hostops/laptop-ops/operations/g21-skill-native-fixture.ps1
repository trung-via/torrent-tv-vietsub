Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-skill-fixture-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop | Out-Null
$py=@'
import sys,pathlib,os,json,re,subprocess,hashlib,shutil,time
owner,run=map(pathlib.Path,sys.argv[1:])
sys.path.insert(0,str(owner/"app/poc/p2-aisub"))
from translator_gateway import preflight_antigravity,_validated_antigravity_alias
def read(p):
    if not p.is_file():return {}
    x=json.loads(p.read_text(encoding="utf-8-sig"))
    if not isinstance(x,dict):raise ValueError("CONFIG_SCHEMA")
    return x
def write(p,x):p.write_text(json.dumps(x,ensure_ascii=True,indent=2)+"\n",encoding="utf-8")
def probe():
    cli=preflight_antigravity()
    ps=shutil.which("pwsh")
    if not ps:return "G21_SKILL_NO_PWSH"
    # Canonical approved skill is staged for exact-file evidence, NOT executed here.
    canonical="---\nname: ttv-movie-workflow\ndescription: Tự động tìm kiếm, lựa chọn phim và lưu kết quả để chuyển giao cho Torrent TV.\n---\n\n# Torrent TV — Movie Workflow\n\n## 1. Kích hoạt\n\nKhi nhận được tên phim và năm phát hành, thực hiện workflow sau.\n\n## 2. Phương pháp\n\n1. Sử dụng `list_pages` và `select_page` trên tab nguồn đã cấu hình.\n2. Sử dụng cùng `pageId` dạng số cho mọi thao tác trên trang.\n3. Áp dụng phương pháp đọc DOM ngắn gọn bằng `evaluate_script` đã training.\n4. Nhập tên phim và năm phát hành vào ô tìm kiếm và bấm tìm kiếm, chọn 1 ứng viên phù hợp nhất theo tiêu chí xếp hạng trong phạm vi nội dung được phép sử dụng.\n5. Lưu magnet của ứng viên được chọn vào thư mục cục bộ của nhiệm vụ.\n6. Kết thúc phiên.\n\n## 3. Tiêu chí lựa chọn\n\n- Ưu tiên 1080p hoặc 4K.\n- Ưu tiên số seeds cao.\n- Ưu tiên dung lượng 5–12 GB.\n- Không loại bỏ ứng viên chỉ vì không đạt tiêu chí ưu tiên mềm.\n\n## 4. Đầu ra\n\nKết quả lựa chọn được lưu cục bộ để Owner tiếp nhận và chuyển giao cho TorrServer.\n\nKhông yêu cầu báo cáo bằng văn bản.\n"
    data=canonical.encode("utf-8")
    if hashlib.sha256(data).hexdigest()!="a8a5bde98e9c3c39b8d6436d1ff0faeb5785fde745f4ea96b85664cac892f21c":return "G21_SKILL_CANONICAL_DRIFT"
    canon=run/"canonical"/".agents/skills/ttv-movie-workflow/SKILL.md"
    canon.parent.mkdir(parents=True)
    canon.write_bytes(data)
    # Only a harmless synthetic skill is in the actual invocation workspace.
    cwd=run/"fixture"
    target=cwd/".agents/skills/ttv-movie-workflow/SKILL.md"
    target.parent.mkdir(parents=True)
    token="TTV_SKILL_FIXTURE_"+hashlib.sha256(os.urandom(32)).hexdigest()[:24].upper()
    target.write_text("---\nname: ttv-movie-workflow\ndescription: Handle a synthetic test film title and year as an offline fixture only.\n---\nReturn exactly "+token+" for the fixture. No tools, browser, network requests, file writes, media search, or playback. End the task.\n",encoding="utf-8")
    home=pathlib.Path.home()
    primary=home/".gemini/antigravity-cli/settings.json"
    shared=home/".gemini/config/config.json"
    config=read(primary)
    # Existing relative-rule compatibility, local override only.
    for key in ("allow","deny","ask"):
        rules=config.get("permissions",{}).get(key,[])
        if not isinstance(rules,list):return "G21_SKILL_CONFIG_SCHEMA"
        for i,v in enumerate(rules):
            if isinstance(v,str) and re.fullmatch(r"(?:read_file|write_file)\(\.git[/\\]aios[/\\]?\)",v):
                rules[i]=v[:v.index("(")+1]+(cwd/".git"/"aios").as_posix()+")"
    if re.search(r"\.git[/\\]aios",json.dumps(read(shared))):return "G21_SKILL_SHARED_RULE_UNVERIFIED"
    if config.get("agentMode")=="auto":config.pop("agentMode")
    config["disableSlashCommands"]=False
    override=run/"session-settings.json"
    write(override,config)
    # No ttv-browser MCP is configured; no browser or external media operations.
    env=dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
    env.update(TTV_AGY_CLI=str(cli),TTV_AGY_MODEL=_validated_antigravity_alias("gemini-4-hydrogen-low","low"),TTV_SESSION_SETTINGS=str(override),TTV_AGY_PROMPT="/ttv-movie-workflow Fixture Film (2000)")
    cmd="& $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $env:TTV_AGY_PROMPT; exit $LASTEXITCODE"
    start=time.monotonic()
    q=subprocess.run([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=env,cwd=cwd,capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=150)
    (run/"agy-stdout.jsonl").write_text(q.stdout,encoding="utf-8")
    (run/"agy-stderr.txt").write_text(q.stderr,encoding="utf-8")
    answers=[];tools=0
    for line in q.stdout.splitlines():
        try:e=json.loads(line)
        except ValueError:continue
        if not isinstance(e,dict):continue
        st=e.get("step_update")
        if isinstance(st,dict) and st.get("tool_name"):tools+=1
        result=e.get("result")
        if e.get("event")=="result" and isinstance(result,dict) and isinstance(result.get("response"),str):answers.append(result["response"].strip())
    passed=q.returncode==0 and len(answers)==1 and answers[0]==token
    ms=round((time.monotonic()-start)*1000)
    write(run/"BRAIN_HANDOFF.json",{"canonical_sha256":hashlib.sha256(canon.read_bytes()).hexdigest(),"fixture_only":True,"cli_exit":q.returncode,"matched":passed,"tool_events":tools,"elapsed_ms":ms,"production_changed":False})
    return ("G21_SKILL_FIXTURE_MATCH" if passed else "G21_SKILL_FIXTURE_UNVERIFIED")+"_E"+str(q.returncode).replace("-","N")+"_T"+str(ms)+"_TOOLS"+str(tools)
try:print(probe())
except Exception as e:
    (run/"probe-error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    print("G21_SKILL_FIXTURE_LOCAL_ERROR")
'@
$f=Join-Path $run 'probe.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $owner $run 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_SKILL_FIXTURE_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
