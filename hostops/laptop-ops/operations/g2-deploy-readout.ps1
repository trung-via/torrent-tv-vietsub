# One local ordinary-alert fixture in existing Owner session. No external site, media, or TV effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\g2-234-dialog-test-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='G2_DEPLOY_LOCAL_ERROR'
try {
$py=@'
import hashlib,json,os,pathlib,secrets,shutil,subprocess,sys,urllib.parse,urllib.request
root,run,spool=map(pathlib.Path,sys.argv[1:4])
nonce=sys.argv[4]
port=9556
dest=root/"OwnerBridge/app/poc/p2-sub-discovery"
sys.path.insert(0,str(dest))
from owner_g2_support import preflight_antigravity,_ensure_browser_listener,_session_settings
def get(opener,url):
    with opener.open(url,timeout=5) as f:return json.load(f)
def main():
    data=(dest/"owner_g2_support.py").read_bytes()
    if hashlib.sha1(("blob "+str(len(data))+"\0").encode()+data).hexdigest()!="a883f4482fdc10bd65e509eb960b2040d5b59374":return "E1_DIALOG_TEST_SOURCE_DRIFT"
    cli=preflight_antigravity()
    ps=shutil.which("pwsh")
    if not ps:return "E1_DIALOG_TEST_PWSH_MISSING"
    profile=root/"NativeBrowserTest/CDP9556MovieProfile"
    profile.mkdir(parents=True,exist_ok=True)
    _ensure_browser_listener(ps,profile,browser_port=port)
    opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    base="http://127.0.0.1:9556"
    version=get(opener,base+"/json/version")
    if not str(version.get("webSocketDebuggerUrl","")).startswith("ws://127.0.0.1:9556/"):return "E1_DIALOG_TEST_BROWSER_UNVERIFIED"
    marker="TTV_DIALOG_"+secrets.token_hex(8)
    # A local ordinary alert, not a website challenge, login, or access restriction.
    html='<html><head><title>'+marker+'</title></head><body><button id="probe" onclick="alert(\'Local diagnostic alert\');document.title+=\'_DONE\';this.disabled=true">Local dialog test</button></body></html>'
    url="data:text/html,"+urllib.parse.quote(html,safe="")
    with opener.open(urllib.request.Request(base+"/json/new?"+urllib.parse.quote(url,safe=""),method="PUT"),timeout=5) as f:tab=json.load(f)
    target=tab.get("id")
    if not isinstance(target,str) or not target:return "E1_DIALOG_TEST_TARGET_UNVERIFIED"
    try:
        settings=_session_settings(run,pathlib.Path.home(),browser_port=port)
        cfg=json.loads(settings.read_text(encoding="utf-8"))
        if "mcp(ttv-browser/handle_dialog)" not in cfg["permissions"]["allow"]:return "E1_DIALOG_TEST_PERMISSION_MISSING"
        prompt=("Local diagnostic fixture only. Use only ttv-browser MCP on the page whose title is "+marker+". "
                "List pages, select this exact local fixture, take a snapshot and click its Local dialog test button once. "
                "The ordinary JavaScript alert is expected. Use handle_dialog to dismiss this local alert. "
                "Read the resulting title of that same fixture. Do not interact with any other tab or website, "
                "do not navigate, run commands, or access files. Stop if the fixture is unavailable. "
                "Return one JSON object with request_id="+nonce+", status=DIALOG_OK or UNKNOWN and title=observed title.")
        (run/"prompt.txt").write_text(prompt,encoding="utf-8")
        env=dict(os.environ)
        for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):env.pop(k,None)
        env.update(TTV_AGY_CLI=cli,TTV_SESSION_SETTINGS=str(settings),TTV_AGY_MODEL="gemini-4-hydrogen-low",TTV_AGY_PROMPT=str(run/"prompt.txt"))
        cmd="$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
        with (run/"agy-stdout.jsonl").open("w",encoding="utf-8") as out,(run/"agy-stderr.txt").open("w",encoding="utf-8") as err:
            proc=subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],cwd=run,env=env,stdout=out,stderr=err)
            try:rc=proc.wait(timeout=180)
            except subprocess.TimeoutExpired:
                subprocess.run(["taskkill.exe","/PID",str(proc.pid),"/T","/F"],capture_output=True,timeout=10,check=False)
                return "E1_DIALOG_TEST_TIMEOUT_NO_REPLAY"
        if rc:return "E1_DIALOG_TEST_CLI_FAILED"
        records=[]
        for line in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
            try:e=json.loads(line)
            except ValueError:continue
            if isinstance(e,dict):records.append(e)
        stderr=(run/"agy-stderr.txt").read_text(encoding="utf-8-sig",errors="replace")
        called=False;done=False
        for e in records:
            st=e.get("step_update")
            if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
            info=st.get("tool_info")
            if not isinstance(info,dict):continue
            p=info.get("parameters")
            if not isinstance(p,dict):continue
            if p.get("ToolName")=="handle_dialog" and p.get("ServerName")=="ttv-browser":
                called=True
                if st.get("state")=="DONE" and not info.get("error") and not st.get("error"):done=True
        pages=get(opener,base+"/json/list")
        changed=any(x.get("id")==target and x.get("title")==marker+"_DONE" for x in pages)
        (run/"dialog-result.json").write_text(json.dumps({"request_id":nonce,"cli_exit":rc,"tool_called":called,"tool_done":done,"fixture_title_changed":changed}),encoding="utf-8")
        if called and changed:return "E1_DIALOG_LOCAL_FIXTURE_PASS"
        if "headless mode cannot prompt" in stderr.lower():return "E1_DIALOG_TEST_PERMISSION_DENIED"
        return "E1_DIALOG_TEST_UNVERIFIED_C"+str(int(called))+"_D"+str(int(done))+"_T"+str(int(changed))
    finally:
        try:opener.open(base+"/json/close/"+urllib.parse.quote(target,safe=""),timeout=5).close()
        except Exception:pass
try:print(main())
except Exception:
    import traceback
    (run/"private-error.txt").write_text(traceback.format_exc(),encoding="utf-8")
    print("E1_DIALOG_TEST_LOCAL_ERROR")
'@
$f=Join-Path $run 'deploy.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run $spool $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{[IO.File]::WriteAllText((Join-Path $run 'host-private-error.txt'),($_|Out-String),[Text.UTF8Encoding]::new($false))}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
