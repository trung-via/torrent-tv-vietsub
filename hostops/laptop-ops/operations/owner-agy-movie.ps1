# E1: one cold AGY invocation in the existing enrolled Owner context.
# Smoke uses the dedicated browser only. No provider fallback, media or TV effects.
param([switch]$Smoke,[switch]$RequestCheck,[switch]$RequestMovie)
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
nonce, mode, source_commit = sys.argv[4:7]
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


def terminal_diagnostics(records, stderr, final):
    """Classify actual tool failures, never treat them as site evidence."""
    faults = set()
    snapshot_without_output = False
    for event in records:
        step = event.get("step_update")
        if not isinstance(step, dict):
            continue
        info = step.get("tool_info")
        if not isinstance(info, dict):
            continue
        params = info.get("parameters")
        params = params if isinstance(params, dict) else {}
        error = info.get("error") or step.get("error")
        message = error.get("message", "") if isinstance(error, dict) else str(error or "")
        if step.get("tool_name") == "call_mcp_tool":
            if error and ("permission check failed" in str(message).lower()
                          or "denied permission" in str(message).lower()):
                faults.add("E1_MCP_PERMISSION_DENIED")
            if error and "a dialog is open" in str(message).lower():
                faults.add("E1_BROWSER_DIALOG_ERROR")
            if (params.get("ToolName") == "take_snapshot" and step.get("state") == "DONE"
                    and not info.get("output") and not error):
                snapshot_without_output = True
        if step.get("tool_name") == "run_command":
            output = info.get("output")
            if isinstance(output, str) and "CommandNotFoundException" in output and re.search(r"(?im)^rg\s*:", output):
                faults.add("E1_RG_UNAVAILABLE")
    if "headless mode cannot prompt" in stderr.lower() and '"mcp" permission' in stderr.lower():
        faults.add("E1_MCP_PERMISSION_DENIED")
    responses = [e["result"].get("response") for e in records
                 if e.get("event") == "result" and isinstance(e.get("result"), dict)]
    if final is None:
        if not responses or not isinstance(responses[-1], str) or not responses[-1].strip():
            faults.add("E1_EMPTY_MODEL_RESPONSE")
        else:
            faults.add("E1_MODEL_RESPONSE_INVALID")
    order = ("E1_MCP_PERMISSION_DENIED", "E1_BROWSER_DIALOG_ERROR", "E1_EMPTY_MODEL_RESPONSE",
             "E1_MODEL_RESPONSE_INVALID", "E1_RG_UNAVAILABLE")
    return {"faults": [code for code in order if code in faults],
            "snapshot_without_inline_output": snapshot_without_output}


def terminal_failure(diagnostics, final):
    """Explain a failed terminal result without granting permission or retrying."""
    if final is not None:
        return None
    faults = diagnostics["faults"]
    return faults[0] if faults else None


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

def movie_request(raw, nonce, source_commit, allow_play=False):
    obj = json.loads(raw)
    if not isinstance(obj, dict) or set(obj) != {"schema","request_id","source_commit","title","year"}:
        raise ValueError("E1_REQUEST_SCHEMA")
    schemas = {"TTV-AGY-MOVIE-CHECK-V1", "TTV-AGY-MOVIE-PLAY-V1"} if allow_play else {"TTV-AGY-MOVIE-CHECK-V1"}
    if obj["schema"] not in schemas or obj["request_id"] != nonce or obj["source_commit"] != source_commit:
        raise ValueError("E1_REQUEST_BINDING")
    title, year = obj["title"], obj["year"]
    if not isinstance(title,str) or not 1 <= len(title) <= 160 or not title[0].isalnum() or any(not (c.isalnum() or c in " .,:!?&()'_-") for c in title):
        raise ValueError("E1_REQUEST_TITLE")
    if year is not None and (type(year) is not int or not 1 <= year <= 9999):
        raise ValueError("E1_REQUEST_YEAR")
    result = {"title":title,"year":year}
    if allow_play:
        result["play"] = obj["schema"] == "TTV-AGY-MOVIE-PLAY-V1"
    return result

def selection_prompt(request, nonce):
    """One AGY decision, not a second Python ranking engine."""
    example={"request_id":nonce,"title":request["title"],"year":request["year"],
             "status":"CANDIDATE_SELECTED|NO_MATCH|ACCESS_BLOCKED|UNKNOWN",
             "candidate":{"release":"observed release label","resolution":1080,
                          "seeds":None,"size_mb":None,"codec":None}}
    # CHECK and PLAY share the same metadata selection; only PLAY can hand off a link.
    play = request.get("play") is True
    if play:
        example["candidate"]["magnet"] = None
    return ("Use existing ttv-browser MCP on CDP 9556, EXT.TO only. "
            "Read the available release metadata for the requested movie: "
            +json.dumps(request,ensure_ascii=True)+". "
            "Use the installed tool schemas; use the actual numeric pageId from list_pages "
            "for calls whose schema requires pageId. If a call reports an ID error, "
            "read its schema and re-identify the current page; do not guess an ID. "
            "Use the ordinary site interface. Compare available matching release rows "
            "and select one best candidate for later TorrServer handoff. "
            "After choosing, read the public details of that same row, not another release. "
            "Keep its exact observed release label, confirm title/year, and retain visible file metadata in a private observation when available. "
            "Do not guess missing fields or select a second release. "
            "Match the requested film and year; prefer 1080p/2160p, high observed seeds, "
            "and 5000-12000 MB as a soft preference, not a mandatory size range. "
            "Choose using observed metadata; preserve uncertainty and use null for unknown fields. "
            +("For PLAY, retain the ordinary available magnet of that same selected release "
              "in the private result; preserve its exact observed value. If unavailable return UNKNOWN. "
              "Never download or play media yourself. " if play else
              "Do not obtain locators, download or add media in this read-only check. ")
            +"Do not invent a release, log in, bypass restrictions, solve challenges, use other sites, shell or private tabs. "
            "Stop on access restriction. Return one JSON object: "
            +json.dumps(example,ensure_ascii=True)+". "
            "Choose exactly one status. For statuses other than CANDIDATE_SELECTED set candidate to null. "
            "For CANDIDATE_SELECTED return exactly one observed release with its metadata. "
            +("Owner handles the subsequent handoff." if play else "No download or add in this read-only check."))


def selection_result(final, request):
    """Validate the model handoff shape, not quality/rights or site proof."""
    if (not isinstance(final,dict) or final.get("title")!=request["title"]
            or "year" not in final or final["year"]!=request["year"]
            or type(final["year"]) is not type(request["year"])):
        return None
    status=final.get("status")
    candidate=final.get("candidate")
    if status in ("NO_MATCH","ACCESS_BLOCKED","UNKNOWN"):
        return status if candidate is None else None
    if status!="CANDIDATE_SELECTED" or not isinstance(candidate,dict):
        return None
    fields={"release","resolution","seeds","size_mb","codec"}
    if request.get("play") is True:
        fields.add("magnet")
    if set(candidate)!=fields:
        return None
    if "magnet" in fields and (not isinstance(candidate["magnet"],str) or not candidate["magnet"].startswith("magnet:?") or len(candidate["magnet"])>16384):
        return None
    release=candidate["release"]
    if not isinstance(release,str) or not release.strip() or len(release)>512:
        return None
    for field in ("resolution","seeds","size_mb"):
        value=candidate[field]
        if value is not None and (type(value) is not int or value<0):
            return None
    codec=candidate["codec"]
    if codec is not None and (not isinstance(codec,str) or not codec.strip() or len(codec)>80):
        return None
    return status


def site_evidence(records, source_page, page_argument, selected_release=None, selected_magnet=None):
    """Observe a bound browser read; never authorize acquisition."""
    pending = None
    by_id = {}
    selected = None
    bound_read = False
    denial = re.compile(r"access denied|403 forbidden|verify (?:you are|that you are) human|making sure you.re not a bot|anti.bot challenge|just a moment|captcha",re.I)

    def identity(event, step, info):
        for obj in (info, step, event):
            for key in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId"):
                value = obj.get(key)
                if type(value) in (str,int) and value != "":
                    return key, str(value)
        return None

    def normalize(text):
        return " ".join(text.casefold().split())

    label = normalize(selected_release) if isinstance(selected_release,str) else ""
    for event in records:
        step = event.get("step_update")
        if not isinstance(step,dict) or step.get("tool_name") != "call_mcp_tool":
            continue
        info = step.get("tool_info")
        if not isinstance(info,dict):
            continue
        key = identity(event,step,info)
        params = info.get("parameters")
        if isinstance(params,dict) and params.get("ToolName"):
            pending = (params["ToolName"],next((params[k] for k in ("ServerName","Server","serverName","server") if k in params),None),page_argument(params))
            if key is not None:
                by_id[key] = pending
        if "output" not in info and not info.get("error") and not step.get("error"):
            continue
        pair = by_id.pop(key,None) if key is not None else pending
        if pair and pair[1] == "ttv-browser" and not info.get("error") and not step.get("error"):
            output = info.get("output")
            if pair[0] == "list_pages":
                pages = [source_page(output,h) for h in ("ext.to","www.ext.to")]
                pages = [p for p in pages if p is not None]
                selected = pages[0] if len(pages)==1 else None
            elif pair[0] in ("take_snapshot","evaluate_script") and selected is not None and pair[2] == selected and isinstance(output,str) and output.strip():
                if denial.search(output):
                    return "ACCESS_BLOCKED"
                # The native CLI may return a DOM read via evaluate_script,
                # rather than a snapshot. For that path require the model's
                # selected release label in the actual bound read output.
                if selected_magnet is not None:
                    if label and label in normalize(output) and selected_magnet in output:
                        bound_read = True
                elif pair[0] == "take_snapshot" or (label and label in normalize(output)):
                    bound_read = True
        if pair == pending:
            pending = None
    return "SITE_READ" if bound_read else "SITE_UNVERIFIED"


def handoff_play_result(request, observation, nonce, private_root, handoff):
    """The existing Owner consumes the same bound result once, no second selection."""
    if request.get("play") is not True:
        return "E1_CHECK_NO_HANDOFF"
    final = observation.get("model_final")
    if (observation.get("request_id") != nonce or observation.get("cli_exit") != 0
            or observation.get("site_evidence") != "SITE_READ"
            or not isinstance(final,dict) or final.get("request_id") != nonce
            or selection_result(final,request) != "CANDIDATE_SELECTED"):
        return "E2_PLAY_INPUT_UNVERIFIED"
    # The authenticated Owner PLAY operation grants operation scope, not a legal
    # conclusion. Same-release evidence is from the bound browser observation.
    status = handoff(private_root,nonce,observation,title=request["title"],
                     year=request["year"],play=True,auto_vietsub=True,
                     source_authorized=True,media_authorized=True,release_matched=True)
    return "E2_PLAY_" + status if status in ("LIBRARY_READY","FILE_SELECTION_PENDING") else "E2_PLAY_RESULT_UNVERIFIED"


def main():
    # Existing metadata-only CHECK remains isolated from the PLAY branch.
    request = None
    if mode in ("REQUEST_CHECK","REQUEST_MOVIE"):
        f = spool / "Requests" / ("agy-movie-" + nonce + ".json")
        if f.is_symlink() or not f.is_file() or not 0 < f.stat().st_size <= 2048:
            return "E1_REQUEST_MISSING_OR_INVALID"
        request = movie_request(f.read_text(encoding="utf-8-sig"),nonce,source_commit,allow_play=(mode=="REQUEST_MOVIE"))
    elif mode != "SMOKE":
        return "E1_PRODUCTION_INGRESS_NOT_ENABLED"
    sys.path.insert(0, str(root / "OwnerBridge/app/poc/p2-sub-discovery"))
    from owner_g2_support import preflight_antigravity, _ensure_browser_listener, _session_settings
    from agy_owner_warm_session import _source_page, _page_argument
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
    # The historical local smoke remains unchanged; dynamic mode uses the real site.
    prefix = "TTV_E1_" + nonce + "_"
    marker = prefix + secrets.token_hex(8)
    created = True
    if request is not None:
        with opener.open("http://127.0.0.1:9556/json/list",timeout=5) as f:
            tabs = json.load(f)
        site = [t for t in tabs if t.get("type")=="page" and urllib.parse.urlsplit(t.get("url","")).hostname in ("ext.to","www.ext.to")]
        if len(site)>1:
            return "E1_EXTTO_TAB_AMBIGUOUS"
        if site:
            tab = site[0]
            created = False
        else:
            with opener.open(urllib.request.Request("http://127.0.0.1:9556/json/new?https://ext.to/",method="PUT"),timeout=5) as f:
                tab = json.load(f)
    else:
        page = "data:text/html," + urllib.parse.quote("<html><head><title>"+marker+"</title></head><body>Local Torrent TV smoke</body></html>")
        with opener.open(urllib.request.Request("http://127.0.0.1:9556/json/new?" + urllib.parse.quote(page,safe=""), method="PUT"), timeout=5) as f:
            tab = json.load(f)
    target = tab.get("id")
    if not isinstance(target,str) or not target:
        return "E1_TASK_TAB_UNVERIFIED"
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
        if request is not None:
            prompt = selection_prompt(request,nonce)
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
        observed=marker_observed(records,marker) if request is None else False
        status=selection_result(final,request) if request is not None else None
        label=final["candidate"]["release"] if status=="CANDIDATE_SELECTED" else None
        link=final["candidate"].get("magnet") if status=="CANDIDATE_SELECTED" and request.get("play") is True else None
        site=site_evidence(records,_source_page,_page_argument,label,link) if request is not None else None
        observation={"request_id":nonce,"cli_exit":rc,"browser_marker_observed":observed,"site_evidence":site,"model_final":final,"elapsed_seconds":round(time.monotonic()-start,3)}
        diagnostics=terminal_diagnostics(records,(run/"agy-stderr.txt").read_text(encoding="utf-8-sig",errors="replace"),final)
        observation["diagnostics"]=diagnostics
        write(run/"result.json",observation)
        if rc != 0:
            return "E1_CLI_FAILED"
        if request is not None:
            if site == "ACCESS_BLOCKED" or (final and final.get("status")=="ACCESS_BLOCKED"):
                return "E1_EXTTO_ACCESS_BLOCKED"
            failure=terminal_failure(diagnostics,final)
            if failure:
                return failure
            if site != "SITE_READ":
                return "E1_EXTTO_SITE_UNVERIFIED"
            if status is None:
                return "E1_EXTTO_DYNAMIC_RESULT_UNVERIFIED"
            if request.get("play") is True and status=="CANDIDATE_SELECTED":
                sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-source"))
                from owner_movie_handoff import publish_observed_magnet, HandoffHold
                try:
                    return handoff_play_result(request,observation,nonce,root/"OwnerBridge/inbox",publish_observed_magnet)
                except HandoffHold as exc:
                    return str(exc)
            return "E1_EXTTO_MODEL_"+status
        if not observed or not final or final.get("status")!="SMOKE_OK" or final.get("title")!=marker:
            return "E1_SMOKE_EVIDENCE_MISSING"
        return "E1_SINGLE_COLD_9556_SMOKE_PASS"
    finally:
        # Keep the real site tab persistent; close only the historical local smoke tab.
        try:
            if request is not None or not created:
                return_close = False
            else:
                return_close = True
            if return_close:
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
$mode=if($RequestCheck){'REQUEST_CHECK'}elseif($RequestMovie){'REQUEST_MOVIE'}elseif($Smoke){'SMOKE'}else{'PRODUCTION'}
$out=@(& py -3 -I -B $f $root $run $spool $rq.nonce $mode $rq.source_commit 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{[IO.File]::WriteAllText((Join-Path $run 'host-private-error.txt'),($_|Out-String),[Text.UTF8Encoding]::new($false))}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
