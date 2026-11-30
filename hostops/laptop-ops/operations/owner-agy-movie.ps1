# E1: one cold AGY invocation in the existing enrolled Owner context.
# Smoke uses the dedicated browser only. No provider fallback, media or TV effects.
param([switch]$Smoke)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\agy-movie-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E1_LOCAL_ERROR'
try {
$py=@'
import json, os, pathlib, re, secrets, shutil, subprocess, sys, time, urllib.parse, urllib.request
root, run, spool = map(pathlib.Path, sys.argv[1:4])
nonce, mode = sys.argv[4:6]
MODEL = "gemini-4-hydrogen-low"
PORT = 9556
PROFILE = root / "NativeBrowserTest" / "CDP9556MovieProfile"

def write(path, value):
    path.write_text(json.dumps(value, ensure_ascii=True, indent=2), encoding="utf-8")

def final_result(records, nonce):
    results = [e["result"]["response"] for e in records
               if e.get("event") == "result" and isinstance(e.get("result"), dict)
               and isinstance(e["result"].get("response"), str)]
    if not results:
        return None
    answer = results[-1].strip()
    fence = chr(96) * 3
    if answer.startswith(fence) and answer.endswith(fence):
        answer = answer[len(fence):-len(fence)].strip()
        if answer.startswith("json"):
            answer = answer[4:].strip()
    try:
        obj = json.loads(answer)
    except ValueError:
        return None
    if not isinstance(obj, dict) or obj.get("request_id") != nonce:
        return None
    return obj

def marker_observed(records, marker):
    pending = None
    for e in records:
        st = e.get("step_update")
        if not isinstance(st, dict) or st.get("tool_name") != "call_mcp_tool":
            continue
        info = st.get("tool_info")
        if not isinstance(info, dict):
            continue
        params = info.get("parameters")
        if isinstance(params, dict) and params.get("ToolName"):
            pending = (params["ToolName"], next((params[k] for k in ("ServerName","Server","serverName","server") if k in params), None))
        if "output" in info:
            if pending == ("list_pages","ttv-browser") and not info.get("error") and marker in json.dumps(info["output"],ensure_ascii=True):
                return True
            pending = None
    return False

def main():
    # Production ingress is added separately. Missing payload must not trigger
    # an unintended provider call.
    if mode != "SMOKE":
        return "E1_PRODUCTION_INGRESS_NOT_ENABLED"
    sys.path.insert(0, str(root / "OwnerBridge/app/poc/p2-sub-discovery"))
    from owner_g2_support import preflight_antigravity, _ensure_browser_listener, _session_settings
    cli = preflight_antigravity()
    ps = shutil.which("pwsh")
    if not ps:
        return "E1_PWSH_MISSING"
    PROFILE.mkdir(parents=True, exist_ok=True)
    _ensure_browser_listener(ps, PROFILE, browser_port=PORT)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open("http://127.0.0.1:9556/json/version", timeout=5) as f:
        version = json.load(f)
    if not str(version.get("Browser","")).startswith("Chrome/") or not str(version.get("webSocketDebuggerUrl","")).startswith("ws://127.0.0.1:9556/"):
        return "E1_CDP_UNVERIFIED"
    # One local tab with an independent random marker not in the model prompt.
    prefix = "TTV_E1_" + nonce + "_"
    marker = prefix + secrets.token_hex(8)
    page = "data:text/html," + urllib.parse.quote("<html><head><title>"+marker+"</title></head><body>Local Torrent TV smoke</body></html>")
    with opener.open(urllib.request.Request("http://127.0.0.1:9556/json/new?" + urllib.parse.quote(page,safe=""), method="PUT"), timeout=5) as f:
        tab = json.load(f)
    target = tab.get("id")
    if not isinstance(target,str) or not target:
        return "E1_LOCAL_TAB_UNVERIFIED"
    try:
        env = dict(os.environ)
        for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):
            env.pop(k,None)
        env["TTV_AGY_CLI"] = cli
        env["TTV_SESSION_SETTINGS"] = str(_session_settings(run, pathlib.Path.home(), browser_port=PORT))
        env["TTV_AGY_MODEL"] = MODEL
        prompt = ("Use ONLY ttv-browser list_pages on the dedicated local test browser. "
                  "Find the local page whose title begins "+prefix+". Return the exact observed title. "
                  "Do not navigate, visit websites, read other pages, run shell commands or change anything. "
                  "Return one JSON object with request_id="+nonce+", status=SMOKE_OK, title=observed title. "
                  "If unavailable return status=UNKNOWN. Stop after final JSON.")
        (run/"prompt.txt").write_text(prompt,encoding="utf-8")
        env["TTV_AGY_PROMPT"] = str(run/"prompt.txt")
        cmd = "$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
        start = time.monotonic()
        with (run/"agy-stdout.jsonl").open("w",encoding="utf-8") as out, (run/"agy-stderr.txt").open("w",encoding="utf-8") as err:
            proc = subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],cwd=run,env=env,stdout=out,stderr=err)
            try:
                rc = proc.wait(timeout=180)
            except subprocess.TimeoutExpired:
                subprocess.run(["taskkill.exe","/PID",str(proc.pid),"/T","/F"],capture_output=True,timeout=10,check=False)
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    return "E1_CLI_CLEANUP_UNKNOWN"
                return "E1_CLI_TIMEOUT_NO_REPLAY"
        records=[]
        for line in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
            try:
                event=json.loads(line)
            except ValueError:
                continue
            if isinstance(event,dict):
                records.append(event)
        final=final_result(records,nonce)
        observed=marker_observed(records,marker)
        write(run/"result.json",{"request_id":nonce,"cli_exit":rc,"browser_marker_observed":observed,"model_final":final,"elapsed_seconds":round(time.monotonic()-start,3)})
        if rc != 0:
            return "E1_CLI_FAILED"
        if not observed or not final or final.get("status")!="SMOKE_OK" or final.get("title")!=marker:
            return "E1_SMOKE_EVIDENCE_MISSING"
        return "E1_SINGLE_COLD_9556_SMOKE_PASS"
    finally:
        # Close only this operation's local tab, never Chrome or another profile.
        try:
            opener.open("http://127.0.0.1:9556/json/close/"+urllib.parse.quote(target,safe=""),timeout=5).close()
        except Exception:
            pass
try:
    print(main())
except Exception:
    import traceback
    (run/"private-error.txt").write_text(traceback.format_exc(),encoding="utf-8")
    print("E1_LOCAL_ERROR")
'@
$f=Join-Path $run 'owner-agy-movie.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$mode=if($Smoke){'SMOKE'}else{'PRODUCTION'}
$out=@(& py -3 -I -B $f $root $run $spool $rq.nonce $mode 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{[IO.File]::WriteAllText((Join-Path $run 'host-private-error.txt'),($_|Out-String),[Text.UTF8Encoding]::new($false))}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
