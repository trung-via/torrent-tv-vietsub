# Resume only the retained Breeder request after before/after proof. No new AGY session.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import hashlib,json,os,pathlib,re,sys
from urllib.parse import urlsplit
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

def _page_argument(params):
    """AGY emits MCP args either as objects or JSON strings."""
    if not isinstance(params, dict):
        return None
    values = [params]
    for key in ("Arguments", "arguments", "ToolArguments", "toolArguments", "Args", "args", "Parameters", "parameters"):
        value = params.get(key)
        if isinstance(value, str):
            try:
                value = json.loads(value)
            except ValueError:
                continue
        if isinstance(value, dict):
            values.append(value)
    for value in values:
        p = value.get("pageId")
        if type(p) is int and p >= 0:
            return p
    return None

def _source_page(output, host):
    """Native list_pages has optional label/title text before the URL."""
    if not isinstance(output, str):
        return None
    matches = []
    for line in output.splitlines():
        row = re.match(r"^\s*(\d+):\s*(.*)$", line)
        if not row:
            continue
        # Require exactly one HTTP(S) URL in the numbered row; a title
        # containing a second URL is ambiguous, not additional evidence.
        urls = re.findall(r"https?://[^\s\]\)<>\"']+", row[2], re.I)
        if len(urls) != 1:
            continue
        try:
            u = urlsplit(urls[0])
            if (u.scheme == "https" and u.hostname == host
                    and not u.username and not u.password and u.port in (None, 443)):
                matches.append(int(row[1]))
        except ValueError:
            continue
    return matches[0] if len(matches) == 1 else None

def previous_site_evidence(records, source_page, page_argument, selected_release=None, selected_magnet=None):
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

def site_evidence(records, source_page, page_argument, selected_release=None, selected_magnet=None):
    """Observe a bound browser read; never authorize acquisition."""
    pending = None
    by_id = {}
    selected = None
    bound_read = False
    release_seen = magnet_seen = False
    page_context = None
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
                next_page = pages[0] if len(pages)==1 else None
                # Keep split evidence only within the same unambiguous page context.
                rows = [row.strip() for row in output.splitlines()
                        if next_page is not None and re.match(r"^\s*"+str(next_page)+r":",row)] if isinstance(output,str) else []
                urls = re.findall(r"https?://[^\s\]\)<>\"']+",rows[0],re.I) if len(rows)==1 else []
                context = (next_page,urls[0]) if len(urls)==1 else None
                if context is None or context != page_context:
                    release_seen = magnet_seen = False
                page_context = context
                selected = next_page
            elif pair[0] in ("navigate_page","new_page","close_page","reload_page","select_page"):
                if pair[0] != "select_page" or pair[2] != selected:
                    release_seen = magnet_seen = False
            elif pair[0] in ("take_snapshot","evaluate_script") and selected is not None and pair[2] == selected and isinstance(output,str) and output.strip():
                if denial.search(output):
                    return "ACCESS_BLOCKED"
                # The native CLI may return a DOM read via evaluate_script,
                # rather than a snapshot. For that path require the model's
                # selected release label in the actual bound read output.
                if selected_magnet is not None:
                    release_here = bool(label and label in normalize(output))
                    magnet_here = selected_magnet in output
                    release_seen = release_seen or release_here
                    magnet_seen = magnet_seen or magnet_here
                    if (release_here and magnet_here) or (page_context is not None and release_seen and magnet_seen):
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


def read(p,limit):
    if not p.is_file() or p.is_symlink() or not 0<p.stat().st_size<=limit:raise ValueError("MISSING")
    return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"
    spool=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub"/"LaptopHostOps"
    target=f"{7348333373:032x}"
    run=root/"LaptopHostOps"/("agy-movie-"+target)
    old=read(spool/"Receipts"/("odyssey-stage-"+target+".json"),1024)
    if old.get("schema")!="TTV-ODYSSEY-STAGE-V1" or old.get("nonce")!=target or old.get("reason")!="E1_EXTTO_SITE_UNVERIFIED":return "BREEDER_AUDIT_STAGE_MISMATCH"
    obs=read(run/"result.json",2097152)
    if obs.get("request_id")!=target or obs.get("site_evidence")!="SITE_UNVERIFIED" or obs.get("cli_exit")!=0:return "BREEDER_AUDIT_RESULT_MISMATCH"
    log=run/"agy-stdout.jsonl"
    if not log.is_file() or log.is_symlink() or not 0<log.stat().st_size<=33554432:return "BREEDER_AUDIT_LOG_UNAVAILABLE"
    records=[]
    for line in log.read_text(encoding="utf-8-sig",errors="replace").splitlines():
        try:
            e=json.loads(line)
            if isinstance(e,dict):records.append(e)
        except ValueError:continue
    final=final_result(records,target)
    if final!=obs.get("model_final"):return "BREEDER_AUDIT_FINAL_MISMATCH"
    original=read(spool/"Requests"/("agy-movie-"+target+".json"),2048)
    if original!={"schema":"TTV-AGY-MOVIE-PLAY-V1","request_id":target,"source_commit":"4b0493b3996bfcfc3cd37af0925047efeebe0e44","title":"Breeder","year":2026}:return "BREEDER_RESUME_ORIGINAL_REQUEST_MISMATCH"
    request={"title":original["title"],"year":original["year"],"play":True}
    status=selection_result(final,request)
    if status!="CANDIDATE_SELECTED":
        return "BREEDER_FINAL_"+(status if status in ("NO_MATCH","ACCESS_BLOCKED","UNKNOWN") else "INVALID")
    c=final["candidate"]
    label,link=c["release"],c["magnet"]
    if previous_site_evidence(records,_source_page,_page_argument,label,link)!="SITE_UNVERIFIED":return "BREEDER_RESUME_BASELINE_MISMATCH"
    if site_evidence(records,_source_page,_page_argument,label,link)!="SITE_READ":return "BREEDER_RESUME_SPLIT_UNVERIFIED"
    # Targeted offline regression checks: split on same page, different page, denial.
    def event(tool,page,output):
        return {"step_update":{"tool_name":"call_mcp_tool","tool_info":{"parameters":{"ToolName":tool,"ServerName":"ttv-browser","Arguments":{"pageId":page}},"output":output}}}
    label_test="Fixture Release"
    link_test="magnet:?xt=urn:btih:"+"a"*40
    first=event("list_pages",1,"1: https://ext.to/fixture")
    l=event("evaluate_script",1,label_test)
    g=event("evaluate_script",1,link_test)
    second=event("list_pages",2,"2: https://ext.to/other")
    moved=event("evaluate_script",2,link_test)
    denied=event("evaluate_script",1,"access denied")
    cases=([first,l,g],[first,l,second,moved],[first,l,g,denied])
    expected=("SITE_READ","SITE_UNVERIFIED","ACCESS_BLOCKED")
    if previous_site_evidence(cases[0],_source_page,_page_argument,label_test,link_test)!="SITE_UNVERIFIED":return "BREEDER_RESUME_FIXTURE_BASELINE_FAIL"
    if tuple(site_evidence(x,_source_page,_page_argument,label_test,link_test) for x in cases)!=expected:return "BREEDER_RESUME_FIXTURE_FAIL"
    inbox=root/"OwnerBridge"/"inbox"
    for p in (inbox/("g2-"+target+".selected.json"),inbox/("g2-"+target+".library.json"),spool/"Receipts"/("g2-"+target+".library.json")):
        if p.exists() or p.is_symlink():return "BREEDER_RESUME_PRIOR_EFFECT_HOLD"
    source_dir=root/"OwnerBridge/app/poc/p2-source"
    consumer=source_dir/"owner_movie_handoff.py"
    if not consumer.is_file() or consumer.is_symlink():return "BREEDER_RESUME_CONSUMER_MISSING"
    raw=consumer.read_bytes().replace(b"\r\n",b"\n")
    if hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()!="ba09c0c791876a6543b0300ddafb7b37e413d2a1":return "BREEDER_RESUME_CONSUMER_DRIFT"
    sys.path.insert(0,str(source_dir))
    from owner_movie_handoff import publish_observed_magnet,HandoffHold
    checked=dict(obs,site_evidence="SITE_READ")
    # Original observation remains immutable; the corrected verifier is rerun in memory.
    try:
        result=handoff_play_result(request,checked,target,inbox,publish_observed_magnet)
    except HandoffHold as exc:
        code=str(exc)
        return code if re.fullmatch(r"[A-Z0-9_]{3,90}",code) else "BREEDER_RESUME_HANDOFF_HOLD"
    return result
try:print(main())
except Exception:print("BREEDER_RESUME_UNKNOWN_EFFECT_RECONCILE")

'@
$out=@(& py -3 -I -B -c $py 2>$null)
if($LASTEXITCODE -ne 0 -or $out.Count -ne 1 -or [string]$out[0] -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'BREEDER_AUDIT_OUTPUT_INVALID'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=[string]$out[0]}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
