# Read-only audit of the exact Breeder attempt; no AGY, network, handoff or TV calls.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import json,os,pathlib,re,sys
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
                audit["bound"]=True
                audit["label"] |= bool(label and label in normalize(output))
                audit["magnet"] |= bool(selected_magnet is not None and selected_magnet in output)
                audit["same"] |= bool(label and label in normalize(output) and selected_magnet is not None and selected_magnet in output)
                if selected_magnet is not None:
                    if label and label in normalize(output) and selected_magnet in output:
                        bound_read = True
                elif pair[0] == "take_snapshot" or (label and label in normalize(output)):
                    bound_read = True
        if pair == pending:
            pending = None
    return "SITE_READ" if bound_read else "SITE_UNVERIFIED"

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
    request={"title":"Breeder","year":2026,"play":True}
    status=selection_result(final,request)
    if status!="CANDIDATE_SELECTED":
        return "BREEDER_FINAL_"+(status if status in ("NO_MATCH","ACCESS_BLOCKED","UNKNOWN") else "INVALID")
    c=final["candidate"]
    label,link=c["release"],c["magnet"]
    audit.update(bound=False,label=False,magnet=False,same=False)
    actual=site_evidence(records,_source_page,_page_argument,label,link)
    if actual!="SITE_UNVERIFIED":return "BREEDER_AUDIT_REPRODUCTION_MISMATCH"
    inbox=root/"OwnerBridge"/"inbox"
    selected=(inbox/("g2-"+target+".selected.json")).exists()
    library=(inbox/("g2-"+target+".library.json")).exists() or (spool/"Receipts"/("g2-"+target+".library.json")).exists()
    return "BREEDER_TRACE_C1_M1_B%d_L%d_G%d_S%d_H%d_R%d"%(
        audit["bound"],audit["label"],audit["magnet"],audit["same"],selected,library)
audit={}
try:print(main())
except Exception:print("BREEDER_AUDIT_READ_UNVERIFIED")

'@
$out=@(& py -3 -I -B -c $py 2>$null)
if($LASTEXITCODE -ne 0 -or $out.Count -ne 1 -or [string]$out[0] -cnotmatch '^BREEDER_(TRACE_C1_M1_B[01]_L[01]_G[01]_S[01]_H[01]_R[01]|AUDIT_[A-Z_]{3,45}|FINAL_(NO_MATCH|ACCESS_BLOCKED|UNKNOWN|INVALID))$'){throw 'BREEDER_AUDIT_OUTPUT_INVALID'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=[string]$out[0]}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
