Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$g2root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$pending=Join-Path $g2root 'subtitle-trials\movie-discovery\.native-v13\browser.pending'
$inbox=Join-Path $g2root 'OwnerBridge\inbox'
if(Test-Path -LiteralPath $pending){throw 'G2_BUSY'}
if(-not (Test-Path -LiteralPath $inbox -PathType Container)){throw 'G2_INBOX_UNVERIFIED'}
$unhandled=@(Get-ChildItem -LiteralPath $inbox -File -Filter 'g2-*.json' | Where-Object {$_.Name -cmatch '^g2-[a-f0-9]{32}\.json$' -and -not (Test-Path -LiteralPath ([IO.Path]::ChangeExtension($_.FullName,'.receipt.json')))})
if($unhandled.Count){throw 'G2_BUSY'}
$profile=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest\CDP9556MovieProfile'
$chrome=Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'
function Listeners([int]$port){@(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)}
function Roots {@(Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object {$_.CommandLine -and $_.CommandLine -notmatch '--type=' -and $_.CommandLine.IndexOf($profile,[StringComparison]::OrdinalIgnoreCase) -ge 0})}
function Ready {
 $ls=@(Listeners 9556)
 if($ls.Count -eq 0){return $false}
 $ids=@($ls.OwningProcess | Sort-Object -Unique)
 if($ids.Count -ne 1 -or @($ls | Where-Object {$_.LocalAddress -notin @('127.0.0.1','::1')}).Count){throw 'G21_CDP_PORT_IDENTITY_CONFLICT'}
 $r=@(Roots)
 if($r.Count -ne 1 -or $r[0].ProcessId -ne $ids[0] -or $r[0].CommandLine -notmatch '--remote-debugging-port=9556(?:\s|"|$)'){throw 'G21_CDP_PROFILE_CONFLICT'}
 try{$v=Invoke-RestMethod -Uri 'http://127.0.0.1:9556/json/version' -NoProxy -TimeoutSec 3; return ($v.Browser -match '^Chrome/' -and $v.webSocketDebuggerUrl -match '^ws://127\.0\.0\.1:9556/')}catch{return $false}
}
$before9444=@(Listeners 9444 | ForEach-Object OwningProcess | Sort-Object -Unique) -join ','
$before9555=@(Listeners 9555 | ForEach-Object OwningProcess | Sort-Object -Unique) -join ','
$action='REUSED'
if(-not (Ready)){
 if(-not (Test-Path -LiteralPath $profile -PathType Container) -or -not (Test-Path -LiteralPath $chrome -PathType Leaf)){throw 'G21_EXISTING_PROFILE_OR_CHROME_MISSING'}
 $r=@(Roots)
 if($r.Count -gt 1){throw 'G21_PROFILE_NOT_UNIQUE'}
 if($r.Count -eq 1){throw 'G21_PROFILE_RUNNING_NO_LISTENER'}else{$action='STARTED'}
 if(@(Listeners 9556).Count -ne 0 -or @(Roots).Count -ne 0){throw 'G21_RECOVERY_PRECONDITION_CHANGED'}
 Start-Process -FilePath $chrome -ArgumentList @('--user-data-dir="'+$profile+'"','--remote-debugging-port=9556','--remote-debugging-address=127.0.0.1','--no-first-run','--no-default-browser-check','--new-window','about:blank')
 $ok=$false
 for($i=0;$i -lt 20;$i++){Start-Sleep -Milliseconds 500;if(Ready){$ok=$true;break}}
 if(-not $ok){throw 'G21_CDP_RECOVERY_NOT_READY'}
}
if(-not (Ready)){throw 'G21_CDP_FINAL_NOT_READY'}
$after9444=@(Listeners 9444 | ForEach-Object OwningProcess | Sort-Object -Unique) -join ','
$after9555=@(Listeners 9555 | ForEach-Object OwningProcess | Sort-Object -Unique) -join ','
if($before9444 -cne $after9444 -or $before9555 -cne $after9555){throw 'G21_OTHER_CDP_CHANGED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-skill-street-fighter-metadata-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop | Out-Null
$env:TTV_PINNED_SOURCE=[string]$rq.source_commit
$env:TTV_READOUT_NONCE=[string]$rq.nonce
$py=@'
import sys,pathlib,os,json,re,subprocess,hashlib,shutil,urllib.request,urllib.parse,time,threading,queue
owner,run,profile=map(pathlib.Path,sys.argv[1:])
sys.path.insert(0,str(owner/"app/poc/p2-aisub"))
from translator_gateway import preflight_antigravity,_validated_antigravity_alias
def read(p):
    if not p.is_file(): return {}
    if p.is_symlink() or p.stat().st_size>4194304: raise ValueError("CONFIG_UNSAFE")
    x=json.loads(p.read_text(encoding="utf-8-sig"))
    if not isinstance(x,dict): raise ValueError("CONFIG_NOT_OBJECT")
    return x
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else "MISSING"
def write(p,x):p.write_text(json.dumps(x,ensure_ascii=True,indent=2)+"\n",encoding="utf-8")
def probe():
    cli=preflight_antigravity()
    ps=shutil.which("pwsh")
    if not ps:return "TR04A_NO_PWSH"
    env=dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
    env["TTV_AGY_CLI"]=str(cli)
    env["TTV_SOURCE_SHA"]=os.environ.get("TTV_PINNED_SOURCE","")
    helpcmd="& $env:TTV_AGY_CLI --help; exit $LASTEXITCODE"
    q=subprocess.run([ps,"-NoProfile","-NonInteractive","-Command",helpcmd],env=env,cwd=run,capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=20)
    helptext=q.stdout+"\n"+q.stderr
    (run/"cli-help.txt").write_text(helptext,encoding="utf-8")
    home=pathlib.Path.home()
    settings=home/".gemini"/"antigravity-cli"/"settings.json"
    shared=home/".gemini"/"config"/"config.json"
    global_mcp=home/".gemini"/"config"/"mcp_config.json"
    paths=[settings,shared,global_mcp]
    config_before=[sha(p) for p in paths]
    config=read(settings); sharedconfig=read(shared); servers=read(global_mcp).get("mcpServers",{})
    if not isinstance(servers,dict):return "TR04A_MCP_SCHEMA_UNKNOWN"
    if "ttv-browser" in servers:return "TR04A_GLOBAL_TTV_CONFLICT"
    # Identify exact relative rule, with structural locations only, no exported values.
    hits=[]
    def scan(v,trail,idx):
        if isinstance(v,dict):
            for k,x in v.items():scan(x,trail+[k],idx)
        elif isinstance(v,list):
            for i,x in enumerate(v):scan(x,trail+[i],idx)
        elif isinstance(v,str) and re.search(r"(?<![A-Za-z0-9_./\\])\.git[/\\]aios[/\\]?(?=[)\s]*$)",v):hits.append((idx,trail,v))
    scan(config,[],0);scan(sharedconfig,[],1)
    session_flag=bool(re.search(r"(?m)^\s*--?settings(?:[ =\t]|$)",helptext))
    # Retain actual documented CLI flag evidence in the private run directory.
    write(run/"config-audit.json",{"relative_rule_locations":[{"source":i,"path":[str(v) for v in t]} for i,t,_ in hits],"session_settings_flag":session_flag,"global_mcp_count":len(servers),"global_ttv_conflict":False})
    agents=run/".agents";agents.mkdir()
    installed=run.parent/"G21MovieSkillWorkspace"/".agents/skills/ttv-movie-workflow/SKILL.md"
    data=installed.read_bytes()
    if hashlib.sha256(data).hexdigest()!="aaea45b7be34a57e4ab115cd0486c168f395bebc22fa5af90fc754021b70ac12":return "G21_SKILL_INSTALLED_HASH_MISMATCH"
    local=agents/"skills/ttv-movie-workflow/SKILL.md"
    local.parent.mkdir(parents=True)
    local.write_bytes(data)
    write(agents/"mcp_config.json",{"mcpServers":{"ttv-browser":{"command":"cmd.exe","args":["/d","/c","npx","-y","chrome-devtools-mcp@1.14.0","--browser-url=http://127.0.0.1:9556","--no-usage-statistics"]}}})
    # Confirm loopback Chrome without reading tabs or visiting a website.
    opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open("http://127.0.0.1:9556/json/version",timeout=3) as f:version=json.load(f)
    if not str(version.get("Browser","")).startswith("Chrome/") or not str(version.get("webSocketDebuggerUrl","")).startswith("ws://127.0.0.1:9556/"):return "TR04A_ENDPOINT_UNVERIFIED"
    if not session_flag:
        return "TR04A_NO_SESSION_FLAG_R%dS%d"%(sum(i==0 for i,_,_ in hits),sum(i==1 for i,_,_ in hits))
    if any(i!=0 for i,_,_ in hits):return "TR04A_SHARED_RULE_NEEDS_SCOPE"
    # Only transform an exact file rule. Keep its original allow/deny/ask intent.
    for idx,t,val in hits:
        if not re.fullmatch(r"(?:read_file|write_file)\(\.git[/\\]aios[/\\]?\)",val):
            return "TR04A_RULE_FORM_UNKNOWN"
        if len(t)!=3 or t[0]!="permissions" or t[1] not in ("allow","deny","ask") or not isinstance(t[2],int):return "TR04A_RULE_SCOPE_UNKNOWN"
        config[t[0]][t[1]][t[2]]=val[:val.index("(")+1]+(run/".git"/"aios").as_posix()+")"
    perms=config.setdefault("permissions",{})
    if not isinstance(perms,dict):return "TR04A_PERM_SCHEMA_UNKNOWN"
    for key in ("allow","deny","ask"):
        if not isinstance(perms.get(key,[]),list):return "TR04A_PERM_SCHEMA_UNKNOWN"
    # Respect any existing explicit deny or ask; no global wildcard grant.
    for key in ("deny","ask"):
        for rule in perms.get(key,[]):
            if isinstance(rule,str) and (rule.startswith("mcp(ttv-browser") or rule=="mcp(*)"):return "TR04A_EXISTING_RESTRICTION"
    # Explicit tool grants limited to this benchmark and native 9556 server.
    tools=("list_pages","select_page","evaluate_script")
    for k in ("deny","ask"):
        if any(isinstance(v,str) and (v.startswith("mcp(ttv-browser") or v=="mcp(*)") for v in perms.get(k,[])):return "TR04B_EXISTING_RESTRICTION"
    allowed=perms.setdefault("allow",[])
    for tool in tools:
        rule="mcp(ttv-browser/"+tool+")"
        if rule not in allowed:allowed.append(rule)
    if config.get("agentMode")=="auto":config.pop("agentMode")
    config["disableSlashCommands"]=False
    override=run/"session-settings.json"
    write(override,config)
    env["TTV_SESSION_SETTINGS"]=str(override)
    env["TTV_AGY_MODEL"]=_validated_antigravity_alias("gemini-4-hydrogen-low","low")
    # Public official movie page only; no release acquisition or handoff.
    source="https://www.paramount.com/movies/street-fighter"
    with opener.open("http://127.0.0.1:9556/json/list",timeout=3) as f:tabs=json.load(f)
    site=[t for t in tabs if t.get("type")=="page" and t.get("url","").rstrip("/")==source]
    if len(site)>1:return "G21_METADATA_OFFICIAL_TAB_AMBIGUOUS"
    if not site:
        with opener.open(urllib.request.Request("http://127.0.0.1:9556/json/new?"+source,method="PUT"),timeout=5) as f:target=json.load(f)
    else:target=site[0]
    if not target.get("id"):return "G21_METADATA_TAB_UNVERIFIED"
    ready=False
    for _ in range(15):
        with opener.open("http://127.0.0.1:9556/json/list",timeout=3) as f:pages=json.load(f)
        if any(t.get("id")==target["id"] and t.get("url","").rstrip("/")==source for t in pages):
            ready=True;break
        time.sleep(.5)
    if not ready:return "G21_METADATA_OFFICIAL_PAGE_UNVERIFIED"
    prompt="/ttv-movie-workflow Street Fighter (2026)\nKiểm nghiệm metadata công khai: chỉ đọc tab Paramount chính thức https://www.paramount.com/movies/street-fighter bằng list_pages, select_page và evaluate_script; không tương tác tab khác, không tìm nguồn tải phim, không lấy magnet, torrent hoặc định danh phát. Lưu candidate.json trong thư mục nhiệm vụ với đúng các trường title, year, release_date (YYYY-MM-DD), source_url (trang Paramount chính thức). Nếu không xác minh được, không tạo kết quả. Không chuyển giao TorrServer, không phát phim."
    (run/"student-prompt.txt").write_text(prompt,encoding="utf-8")
    env["TTV_AGY_PROMPT"]=str(run/"student-prompt.txt")
    cmd="$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
    start=time.monotonic()
    events=queue.Queue()
    def reader(pipe):
        try:
            for line in pipe:events.put((time.monotonic(),line))
        finally:events.put((time.monotonic(),None))
    final_time=None; first_mcp=None; last_mcp=None; eof=False
    lines=[]; rc=-1; process_state="TIMEOUT"
    with (run/"agy-stderr.txt").open("w",encoding="utf-8") as ef, (run/"agy-stdout.jsonl").open("w",encoding="utf-8") as rf, (run/"event-arrivals.jsonl").open("w",encoding="utf-8") as tf:
        p=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],env=env,cwd=run,stdout=subprocess.PIPE,stderr=ef,text=True,encoding="utf-8",errors="replace",bufsize=1)
        threading.Thread(target=reader,args=(p.stdout,),daemon=True).start()
        def ingest(at,line):
            nonlocal final_time,first_mcp,last_mcp,eof
            if line is None:eof=True;return
            lines.append(line);rf.write(line);rf.flush()
            ms=round((at-start)*1000)
            tf.write(json.dumps({"ordinal":len(lines),"elapsed_ms":ms})+"\n");tf.flush()
            try:e=json.loads(line)
            except ValueError:return
            if not isinstance(e,dict):return
            st=e.get("step_update")
            if isinstance(st,dict) and st.get("tool_name")=="call_mcp_tool":
                if first_mcp is None:first_mcp=ms
                last_mcp=ms
            r=e.get("result")
            if final_time is None and e.get("event")=="result" and isinstance(r,dict) and isinstance(r.get("response"),str):
                if r["response"].strip():
                    final_time=ms
                    (run/"AGY_REPORT_EARLY.txt").write_text(r["response"],encoding="utf-8")
        while True:
            try:ingest(*events.get(timeout=.2))
            except queue.Empty:pass
            if p.poll() is not None and eof:rc=p.returncode;process_state="EXITED";break
        if process_state=="EXITED" and rc!=0:process_state="CLI_FAILED"
    raw="".join(lines)
    err=(run/"agy-stderr.txt").read_text(encoding="utf-8",errors="replace")
    records=[]
    for line in raw.splitlines():
        try:
            e=json.loads(line)
            if isinstance(e,dict):records.append(e)
        except ValueError:pass
    outcomes=0; answers=[]; errors=0
    for e in records:
        st=e.get("step_update") or {}
        if isinstance(st,dict) and st.get("tool_name")=="call_mcp_tool":
            info=st.get("tool_info") or {}
            if isinstance(info,dict):
                if "output" in info:outcomes+=1
                if info.get("error") or st.get("error"):errors+=1
        result=e.get("result")
        if e.get("event")=="result" and isinstance(result,dict) and isinstance(result.get("response"),str):answers.append(result["response"])
    elapsed=round(time.monotonic()-start,3)
    result_file=run/"candidate.json"
    valid=False
    if result_file.is_file() and not result_file.is_symlink() and result_file.stat().st_size<=4096:
        try:
            meta=json.loads(result_file.read_text(encoding="utf-8-sig"))
            valid=(isinstance(meta,dict) and set(meta)=={"title","year","release_date","source_url"} and meta.get("title")=="Street Fighter" and type(meta.get("year")) is int and meta["year"]==2026 and meta.get("release_date")=="2026-10-16" and meta.get("source_url","").rstrip("/")==source)
        except (ValueError,TypeError,AttributeError):pass
    source_observed=False
    for e in records:
        st=e.get("step_update") or {}
        info=st.get("tool_info") or {} if isinstance(st,dict) else {}
        if isinstance(info,dict) and isinstance(info.get("output"),str):
            o=info["output"]
            if "Street Fighter" in o and ("Oct 16" in o or "October 16" in o or "2026-10-16" in o) and "2026" in o:
                source_observed=True
    config_unchanged=config_before==[sha(p) for p in paths]
    status="METADATA_PASS" if valid and source_observed and outcomes>0 and errors==0 and process_state=="EXITED" and rc==0 and config_unchanged else "METADATA_UNVERIFIED"
    report={"schema":"G21_SKILL_PUBLIC_METADATA_TRIAL_V1","scope":"OFFICIAL_METADATA_ONLY","skill_sha256":hashlib.sha256(local.read_bytes()).hexdigest(),"status":status,"process_state":process_state,"cli_exit":rc,"final_ms":final_time,"first_mcp_ms":first_mcp,"last_mcp_ms":last_mcp,"elapsed_seconds":elapsed,"mcp_outcomes":outcomes,"mcp_errors":errors,"file_present":result_file.is_file(),"file_valid":valid,"official_metadata_observed":source_observed,"global_config_unchanged":config_unchanged,"production_changed":False,"source_commit":os.environ.get("TTV_PINNED_SOURCE","")}
    write(run/"BRAIN_HANDOFF.json",report)
    code="G21_SKILL_"+status+"_M"+str(outcomes)+"_E"+str(errors)+"_F"+str(int(valid))+"_T"+str(round(elapsed*1000))
    return code if len(code)<=90 else "G21_SKILL_METADATA_READOUT_REQUIRED"
try: print(probe())
except Exception as e:
    (run/"probe-error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    print("G21_SKILL_METADATA_LOCAL_ERROR")
'@
$f=Join-Path $run 'student.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $owner $run $profile 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_SKILL_METADATA_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
