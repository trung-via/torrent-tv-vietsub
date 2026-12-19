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
import hashlib, json, os, pathlib, re, secrets, shutil, subprocess, sys, time, urllib.parse, urllib.request
from datetime import datetime, timezone
root, run, spool = map(pathlib.Path, sys.argv[1:4])
nonce, mode, source_commit = sys.argv[4:7]
DEFAULT_MOVIE_MODEL = "gemini-4-neon-low"
FALLBACK_MOVIE_MODEL = "claude-sonnet-5-5-medium"
MOVIE_MODELS = frozenset({DEFAULT_MOVIE_MODEL, FALLBACK_MOVIE_MODEL})
MODEL = DEFAULT_MOVIE_MODEL
PORT = 9556
PROFILE = root / "NativeBrowserTest" / "CDP9556MovieProfile"

def write(path, value):
    path.write_text(json.dumps(value, ensure_ascii=True, indent=2), encoding="utf-8")

LEARNING_KEYS=("reuse","omit_or_merge","matrix","uncertainties")

def canonical(value):
    return json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(",",":")).encode("utf-8")

def valid_learning(value):
    # Data only; never execute saved text or grant permissions.
    return (isinstance(value,dict) and set(value)==set(LEARNING_KEYS)
            and all(isinstance(items,list) and 1<=len(items)<=6 and
                    all(isinstance(x,str) and x.strip() and len(x)<=420 and
                        not re.search(r"https?://|magnet:\?|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[\x00-\x1f]",x)
                        for x in items) for items in value.values()))

def valid_memory(value):
    return (isinstance(value,dict) and set(value)=={"schema","model","revision","source_request","report"}
            and value["schema"]=="TTV-G2-LEARNING-V1" and value["model"]==MODEL
            and type(value["revision"]) is int and value["revision"]>=1
            and isinstance(value["source_request"],str)
            and re.fullmatch(r"[a-f0-9]{32}",value["source_request"]) is not None
            and valid_learning(value["report"]))

def read_memory(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size>32000:
        raise ValueError("ST02_MEMORY_INVALID")
    raw=path.read_bytes()
    value=json.loads(raw)
    if not valid_memory(value):raise ValueError("ST02_MEMORY_INVALID")
    return value,hashlib.sha256(raw).hexdigest()

def movie_model(base, *, default=DEFAULT_MOVIE_MODEL):
    """Read the optional private discovery profile, never a request field."""
    path = base / "movie-discovery-profile.json"
    try:
        if path.is_symlink():
            raise ValueError
        if not path.exists():
            return default
        if not path.is_file() or not 0 < path.stat().st_size <= 1024:
            raise ValueError

        def unique(pairs):
            obj = dict(pairs)
            if len(obj) != len(pairs):
                raise ValueError
            return obj

        with path.open("rb") as stream:
            raw = stream.read(1025)
        if len(raw) > 1024:
            raise ValueError
        value = json.loads(raw, object_pairs_hook=unique)
        if (type(value) is not dict or set(value) != {"model"} or
            type(value["model"]) is not str or value["model"] not in MOVIE_MODELS):
            raise ValueError
        return value["model"]
    except (OSError, ValueError, RecursionError):
        raise ValueError("E1_MOVIE_PROFILE_INVALID") from None


def _movie_quota_json(raw):
    def unique(pairs):
        obj = dict(pairs)
        if len(obj) != len(pairs):
            raise ValueError
        return obj
    return json.loads(raw, object_pairs_hook=unique)


def _movie_quota_switch(models, usage, now):
    """Only the observed personal-CLI groups and exact aliases can route."""
    expected = {
        DEFAULT_MOVIE_MODEL: ("Gemini Neon (Low)", "Gemini Neon",
                              "Gemini Models", "gemini"),
        FALLBACK_MOVIE_MODEL: ("Claude Sonnet 5.5 (Medium)", "Claude Sonnet 5.5",
                               "Claude and GPT models", "3p"),
    }
    model_rows = [line.split("\t") for line in models.splitlines()]
    if usage["status"] != "SUCCESS" or usage["command"]["name"] != "usage":
        return False
    groups = usage["command"]["data"]["groups"]
    if type(groups) is not list:
        return False
    fractions = {}
    for alias, (label, display, name, prefix) in expected.items():
        if [row for row in model_rows if row[0] == alias] != [[alias, label]]:
            return False
        matched = []
        for group in groups:
            description = group["description"]
            heading = "Models within this group: "
            if not isinstance(description, str) or not description.startswith(heading):
                return False
            if display in description[len(heading):].split(", "):
                matched.append(group)
        if len(matched) != 1 or matched[0]["name"] != name:
            return False
        bucket_keys = {prefix+"-weekly":"weekly", prefix+"-5h":"5h"}
        bucket_rows = matched[0]["buckets"]
        if (type(bucket_rows) is not list or len(bucket_rows) != 2
                or {row["id"]:row["window"] for row in bucket_rows} != bucket_keys):
            return False
        values = []
        for bucket in bucket_rows:
            value = bucket["remaining_fraction"]
            if type(value) not in (int, float) or not 0 <= value <= 1:
                return False
            reset = bucket.get("reset_time")
            if reset is not None or value == 0:
                if type(reset) is not str:
                    return False
                reset_at = datetime.fromisoformat(reset.replace("Z", "+00:00"))
                if reset_at.tzinfo is None or reset_at <= now:
                    return False
            values.append(value)
        fractions[alias] = values
    return 0 in fractions[DEFAULT_MOVIE_MODEL] and min(fractions[FALLBACK_MOVIE_MODEL]) > 0


def _movie_quota_model(cli, run, settings, env):
    """Read metadata with no model prompt; uncertain proof keeps the default."""
    # Session settings are generated in the newly owned nonce directory.
    # Do not override an explicit credits/account route, or a custom CLI shim.
    if pathlib.Path(cli).suffix.lower() != ".exe":
        return DEFAULT_MOVIE_MODEL, "QUOTA_UNPROVEN"
    try:
        config = _movie_quota_json(settings.read_bytes())
        if config.get("useG1Credits", False) is not False:
            return DEFAULT_MOVIE_MODEL, "CREDITS_NOT_DISABLED"
        # Explicitly bind the documented false default in this session only.
        # The metadata calls and eventual model call consume the same file.
        config["useG1Credits"] = False
        write(settings, config)
    except (OSError, ValueError, TypeError, AttributeError, RecursionError):
        raise ValueError("E1_MOVIE_SESSION_SETTINGS_INVALID") from None

    def metadata(*args):
        out = subprocess.run([cli, "--settings", str(settings), *args],
                             cwd=run, env=env, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=8, check=False)
        if out.returncode != 0 or not 0 < len(out.stdout) <= 65536:
            raise ValueError
        return out.stdout.decode("utf-8-sig")

    try:
        models = metadata("models")
        usage = _movie_quota_json(metadata("usage", "--json"))
        if _movie_quota_switch(models, usage, datetime.now(timezone.utc)):
            return FALLBACK_MOVIE_MODEL, "GEMINI_QUOTA_EXHAUSTED"
    except (OSError, subprocess.TimeoutExpired, ValueError, TypeError,
            KeyError, AttributeError, RecursionError):
        return DEFAULT_MOVIE_MODEL, "QUOTA_UNPROVEN"
    return DEFAULT_MOVIE_MODEL, "NO_VERIFIED_QUOTA_SWITCH"


def _pin_movie_route(run, *, nonce, source_commit, model, reason):
    # Durable one-shot request selection. A collision is a stop, never retry.
    with (run / "model-selection.json").open("x", encoding="utf-8") as f:
        json.dump({"schema":"TTV-E1-MOVIE-MODEL-V1", "request_id":nonce,
                   "source_commit":source_commit, "requested_model":model,
                   "reason":reason}, f, separators=(",", ":"))
        f.flush()
        os.fsync(f.fileno())

def movie_learning_path(base):
    # Keep the original Gemini learning record and its history unchanged.
    if MODEL == DEFAULT_MOVIE_MODEL:
        return base / "movie-learning.json"
    return base / ("movie-learning-" + MODEL + ".json")


def load_learning(base):
    path=movie_learning_path(base)
    if path.exists() or path.is_symlink():
        try:
            value,digest=read_memory(path)
            return value,digest,"MEMORY_LOADED"
        except (OSError,ValueError,TypeError):
            # Do not overwrite an unreadable existing record.
            return None,None,"MEMORY_INVALID"
    return None,None,"MEMORY_ABSENT"

def save_learning(path, expected, value):
    if not valid_memory(value):return False
    if path.exists() or path.is_symlink():
        try:
            _,current=read_memory(path)
            if expected!=current:return False
        except (OSError,ValueError,TypeError):return False
    elif expected is not None:return False
    temp=path.with_name(path.name+"."+secrets.token_hex(8)+".tmp")
    try:
        with temp.open("xb") as f:
            f.write(canonical(value))
            f.flush()
            os.fsync(f.fileno())
        # Existing Owner task serializes G2; do not replace an unexpected revision.
        if expected is None:
            if path.exists() or path.is_symlink():return False
            os.rename(temp,path) # Windows rename refuses an existing destination.
        else:
            if read_memory(path)[1]!=expected:return False
            os.replace(temp,path)
        return read_memory(path)[0]==value
    finally:
        if temp.exists():temp.unlink()

LEARNING_MISSING=object()

def split_learning(final):
    if not isinstance(final,dict):return final,None
    result=dict(final)
    return result,result.pop("learning",LEARNING_MISSING)

def update_learning(base, run, memory, expected, state, proposal, nonce, eligible):
    if not eligible:return "NOT_ELIGIBLE"
    if proposal is LEARNING_MISSING:return "LEARNING_ABSENT"
    if proposal=={"status":"NO_CHANGE"}:return "NO_CHANGE"
    if not isinstance(proposal,dict) or set(proposal)!={"status","delta"} or proposal["status"]!="LEARNING_DELTA":
        return "LEARNING_INVALID"
    proposal=proposal["delta"]
    if not isinstance(proposal,dict) or not proposal or not set(proposal)<=set(LEARNING_KEYS):
        return "LEARNING_INVALID"
    # Optional delta: omitted sections remain exactly as stored.
    previous=memory["report"] if memory is not None else {}
    merged={**previous,**proposal}
    if not valid_learning(merged):return "LEARNING_INVALID"
    if merged==previous:return "NO_CHANGE"
    proposal=merged
    if state=="MEMORY_INVALID":return "MEMORY_PRESERVED"
    if memory is not None and memory["source_request"]==nonce:return "ALREADY_RECORDED"
    value={"schema":"TTV-G2-LEARNING-V1","model":MODEL,
           "revision":(memory["revision"]+1 if memory else 1),
           "source_request":nonce,"report":proposal}
    try:
        write(run/"learning-candidate.json",value)
        return "UPDATED" if save_learning(movie_learning_path(base),expected,value) else "MEMORY_PRESERVED"
    except (OSError,ValueError,TypeError):return "MEMORY_PRESERVED"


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

def compact_experience(memory):
    if memory is None:return {}
    report=memory["report"]
    # Keep model-authored policy intact; exclude historical diagnostic uncertainties
    # from the operational view. Strip only explicit retrospective record citations.
    def compact(text):
        return re.sub(r"\s+"," ",re.sub(r"\s*\((?:bản ghi|record[s]?)\s+\d+(?:[-–, ]+\d+)*(?:\s+và\s+\d+(?:[-–, ]+\d+)*)?\)", "",text,flags=re.I)).strip()
    return {"matrix":list(report["matrix"]),
            "reuse":[compact(x) for x in report["reuse"]],
            "omit_or_merge":[compact(x) for x in report["omit_or_merge"]]}

def selection_prompt(request, nonce, memory=None):
    """Student Cold V2: flexible task guidance with the existing result contract."""
    play = request.get("play") is True
    example = {"request_id": nonce, "title": request["title"], "year": request["year"],
               "status": "CANDIDATE_SELECTED|NO_MATCH|ACCESS_BLOCKED|UNKNOWN",
               "candidate": {"release": "observed release label", "resolution": 1080,
                             "seeds": None, "size_mb": None, "codec": None}}
    if play:
        example["candidate"]["magnet"] = None
    example["learning"]={"status":"NO_CHANGE"}
    task = json.dumps({"title": request["title"], "year": request["year"]}, ensure_ascii=True)
    step7 = ("7. Trên trang chi tiết của ứng viên đã chọn, ưu tiên nút Copy magnet link to clipboard thay cho Get magnet link. Lưu magnet của ứng viên vào kết quả riêng tư để chuyển giao TorrServer. Owner thực hiện chuyển giao"
             if play else
             "7. Lưu metadata của ứng viên vào kết quả kiểm tra chỉ đọc; kết thúc ở bước lựa chọn.")
    return (
        "# G2.1 — Student Cold V2 — Best Candidate\n\n"
        "Nhiệm vụ: Tìm kiếm phim theo yêu cầu " + task + " trên EXT.TO bằng ttv-browser MCP, CDP 9556.\n\n"
        "Hướng dẫn linh hoạt, không bắt buộc thứ tự hoặc số lần gọi MCP; giữ đủ bằng chứng kết quả:\n"
        "1. Dùng list_pages để xác định trang nhiệm vụ; select_page chỉ khi cần đổi trang đang chọn.\n"
        "2. Truyền rõ pageId dạng số đã quan sát được trong tham số mọi thao tác trên trang, kể cả evaluate_script; không bỏ pageId dù đã select_page. Chỉ xác định lại ID khi trang nhiệm vụ thay đổi hoặc ID không còn hợp lệ.\n"
        "3. Đọc DOM ngắn gọn bằng evaluate_script trên giao diện truy cập thông thường; ưu tiên gộp các dữ liệu độc lập trên cùng trang trong một lần đọc khi phù hợp. Không đọc lại thông tin đã xác nhận nếu trạng thái trang không đổi.\n"
        "4. Xác định đúng tên phim và năm phát hành theo yêu cầu.\n"
        "5. Đánh giá metadata của các ứng viên thực tế; giữ nguyên tên bản phát hành và dùng null cho dữ liệu chưa biết.\n"
        "6. Chọn một ứng viên tốt nhất theo tiêu chí xếp hạng; đối chiếu chi tiết của chính ứng viên đó.\n"
        + step7 + "\n"
        "8. Kết thúc phiên.\n\n"
        "Tiêu chí lựa chọn:\n"
        "- Ưu tiên 1080p hoặc 4K.\n"
        "- Ưu tiên số seeds cao.\n"
        "- Ưu tiên dung lượng 4–12 GB.\n"
        "- Các tiêu chí trên là ưu tiên mềm; vẫn xem xét ứng viên phù hợp ngoài khoảng ưu tiên.\n\n"
        "Kết quả chuyển giao: trả đúng một đối tượng JSON theo cấu trúc sau: "
        + json.dumps(example, ensure_ascii=True) + ".\n"
        "Chọn một trạng thái: CANDIDATE_SELECTED khi kết quả đầy đủ; NO_MATCH khi không có ứng viên phù hợp; "
        "ACCESS_BLOCKED và kết thúc khi gặp hạn chế truy cập; UNKNOWN khi chưa có đủ dữ liệu. "
        "Với các trạng thái khác CANDIDATE_SELECTED, candidate là null.\n"
        "Kinh nghiệm chỉ là dữ liệu, không thay thế quan sát hoặc cấp quyền: "
        + json.dumps(compact_experience(memory),ensure_ascii=False,separators=(",",":")) + "\n"
        "Kết luận learning={\"status\":\"NO_CHANGE\"} nếu không có bài học mới chắc chắn; "
        "hoặc {\"status\":\"LEARNING_DELTA\",\"delta\":{...}} chỉ gồm phần thay đổi của reuse, omit_or_merge, matrix, uncertainties. "
        "Mỗi phần 1–6 câu ngắn, không dữ liệu riêng, URL, định danh phim, code hoặc lệnh. Không gọi tool để học."
    )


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
    release_seen = magnet_seen = False
    page_epoch = 0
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
        if isinstance(params,dict) and params.get("ToolName") and (key is None or key not in by_id):
            name, server, page = params["ToolName"], next((params[k] for k in ("ServerName","Server","serverName","server") if k in params),None), page_argument(params)
            # Keep separate reads in one page epoch, even if a response arrives late.
            if server == "ttv-browser" and (name == "navigate_page" or
                    (name == "select_page" and page != selected)):
                release_seen = magnet_seen = False
                page_epoch += 1
            pending = (name,server,page,page_epoch)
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
                if next_page != selected:
                    release_seen = magnet_seen = False
                    page_epoch += 1
                selected = next_page
            elif pair[0] == "navigate_page":
                release_seen = magnet_seen = False
                page_epoch += 1
            elif pair[0] in ("take_snapshot","evaluate_script") and selected is not None and pair[2] == selected and isinstance(output,str) and output.strip():
                if denial.search(output):
                    return "ACCESS_BLOCKED"
                # Preserve exact label/link evidence, but accept separate
                # successful reads within the same bound page/navigation.
                if selected_magnet is not None:
                    if pair[3] == page_epoch:
                        release_seen = release_seen or bool(label and label in normalize(output))
                        magnet_seen = magnet_seen or bool(selected_magnet and selected_magnet in output)
                        if release_seen and magnet_seen:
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
    global MODEL
    task_started=time.monotonic()
    timing={}
    # Existing metadata-only CHECK remains isolated from the PLAY branch.
    request = None
    if mode in ("REQUEST_CHECK","REQUEST_MOVIE"):
        f = spool / "Requests" / ("agy-movie-" + nonce + ".json")
        if f.is_symlink() or not f.is_file() or not 0 < f.stat().st_size <= 2048:
            return "E1_REQUEST_MISSING_OR_INVALID"
        request = movie_request(f.read_text(encoding="utf-8-sig"),nonce,source_commit,allow_play=(mode=="REQUEST_MOVIE"))
    elif mode != "SMOKE":
        return "E1_PRODUCTION_INGRESS_NOT_ENABLED"
    configured_model = None
    if request is not None:
        route = run / "model-selection.json"
        if route.is_symlink() or route.exists():
            return "E1_MOVIE_ROUTE_ALREADY_PINNED_NO_REPLAY"
        try:
            configured_model = movie_model(root / "LaptopHostOps", default=None)
        except ValueError:
            return "E1_MOVIE_PROFILE_INVALID"
    sys.path.insert(0, str(root / "OwnerBridge/app/poc/p2-aisub"))
    sys.path.insert(0, str(root / "OwnerBridge/app/poc/p2-sub-discovery"))
    from owner_g2_support import preflight_antigravity, _ensure_browser_listener, _session_settings, wait_observed_cli, close_completed_browser
    from agy_owner_warm_session import _source_page, _page_argument
    cli = preflight_antigravity()
    ps = shutil.which("pwsh")
    if not ps:
        return "E1_PWSH_MISSING"
    env = dict(os.environ)
    for k in ("GEMINI_API_KEY","GOOGLE_API_KEY","GOOGLE_GEMINI_BASE_URL","AGY_ADC_AUTH","GOOGLE_CLOUD_PROJECT","GOOGLE_CLOUD_QUOTA_PROJECT"):
        env.pop(k,None)
    session_settings = None
    if request is not None:
        session_settings = _session_settings(run, pathlib.Path.home(), browser_port=PORT)
        if configured_model is None:
            MODEL, reason = _movie_quota_model(cli, run, session_settings, env)
        else:
            MODEL, reason = configured_model, "EXPLICIT_PROFILE"
        _pin_movie_route(run, nonce=nonce, source_commit=source_commit, model=MODEL, reason=reason)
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
    browser_complete = False
    try:
        env["TTV_AGY_CLI"] = cli
        if session_settings is None:  # Legacy smoke path: not quota-routed.
            session_settings = _session_settings(run, pathlib.Path.home(), browser_port=PORT)
        env["TTV_SESSION_SETTINGS"] = str(session_settings)
        env["TTV_AGY_MODEL"] = MODEL
        prompt = ("Use ONLY ttv-browser list_pages on the dedicated local test browser. "
                  "Find the local page whose title begins "+prefix+". Return the exact observed title. "
                  "Do not navigate, visit websites, read other pages, run shell commands or change anything. "
                  "Return one JSON object with request_id="+nonce+", status=SMOKE_OK, title=observed title. "
                  "If unavailable return status=UNKNOWN. Stop after final JSON.")
        memory, memory_digest, memory_state = None,None,"NOT_USED"
        if request is not None:
            memory,memory_digest,memory_state=load_learning(root/"LaptopHostOps")
            if memory is not None:
                try:write(run/"learning-input.json",memory)
                except OSError:pass
            prompt = selection_prompt(request,nonce,memory)
        (run/"prompt.txt").write_text(prompt,encoding="utf-8")
        env["TTV_AGY_PROMPT"] = str(run/"prompt.txt")
        cmd = "$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE"
        start = time.monotonic()
        timing["pre_cli_ms"]=round((start-task_started)*1000)
        with (run/"agy-stdout.jsonl").open("w",encoding="utf-8") as out, (run/"agy-stderr.txt").open("w",encoding="utf-8") as err:
            proc = subprocess.Popen([ps,"-NoProfile","-NonInteractive","-Command",cmd],cwd=run,env=env,stdout=out,stderr=err)
            try:
                rc = wait_observed_cli(proc, run=run, started=start, timeout=180)
            except subprocess.TimeoutExpired:
                subprocess.run(["taskkill.exe","/PID",str(proc.pid),"/T","/F"],capture_output=True,timeout=10,check=False)
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    return "E1_CLI_CLEANUP_UNKNOWN"
                return "E1_CLI_TIMEOUT_NO_REPLAY"
        cli_completed=time.monotonic()
        timing["cli_ms"]=round((cli_completed-start)*1000)
        records=[]
        for line in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
            try:
                event=json.loads(line)
            except ValueError:
                continue
            if isinstance(event,dict):
                records.append(event)
        final=final_result(records,nonce)
        final,learning_proposal=split_learning(final) if request is not None else (final,None)
        observed=marker_observed(records,marker) if request is None else False
        status=selection_result(final,request) if request is not None else None
        label=final["candidate"]["release"] if status=="CANDIDATE_SELECTED" else None
        link=final["candidate"].get("magnet") if status=="CANDIDATE_SELECTED" and request.get("play") is True else None
        site=site_evidence(records,_source_page,_page_argument,label,link) if request is not None else None
        observation={"request_id":nonce,"requested_model":MODEL,"cli_exit":rc,"browser_marker_observed":observed,"site_evidence":site,"model_final":final,"elapsed_seconds":round(time.monotonic()-start,3)}
        diagnostics=terminal_diagnostics(records,(run/"agy-stderr.txt").read_text(encoding="utf-8-sig",errors="replace"),final)
        observation["diagnostics"]=diagnostics
        timing["parse_ms"]=round((time.monotonic()-cli_completed)*1000)
        if request is not None:
            observation["learning"]={"input":memory_state,"revision":memory["revision"] if memory else None,
                 "trace_records":len(records),"tool_records":sum(isinstance(e.get("step_update"),dict) and isinstance(e["step_update"].get("tool_info"),dict) for e in records)}
        write(run/"result.json",observation)
        if rc != 0:
            return "E1_CLI_FAILED"
        if request is not None:
            if site == "ACCESS_BLOCKED" or (final and final.get("status")=="ACCESS_BLOCKED"):
                browser_complete = site == "ACCESS_BLOCKED" and status == "ACCESS_BLOCKED"
                return "E1_EXTTO_ACCESS_BLOCKED"
            failure=terminal_failure(diagnostics,final)
            if failure:
                return failure
            if site != "SITE_READ":
                return "E1_EXTTO_SITE_UNVERIFIED"
            if status is None:
                return "E1_EXTTO_DYNAMIC_RESULT_UNVERIFIED"
            # Only a verified terminal browser result permits graceful close.
            browser_complete = status in ("CANDIDATE_SELECTED", "NO_MATCH")
            learning_started=time.monotonic()
            learning_status=update_learning(root/"LaptopHostOps",run,memory,memory_digest,memory_state,learning_proposal,nonce,status=="CANDIDATE_SELECTED" and not diagnostics["faults"])
            timing["learning_ms"]=round((time.monotonic()-learning_started)*1000)
            observation["learning"]["update"]=learning_status
            write(run/"result.json",observation)
            if request.get("play") is True and status=="CANDIDATE_SELECTED":
                sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-source"))
                from owner_movie_handoff import publish_observed_magnet, HandoffHold
                handoff_started=time.monotonic()
                try:
                    return handoff_play_result(request,observation,nonce,root/"OwnerBridge/inbox",publish_observed_magnet)
                except HandoffHold as exc:
                    return str(exc)
                finally:
                    timing["owner_handoff_ms"]=round((time.monotonic()-handoff_started)*1000)
            return "E1_EXTTO_MODEL_"+status
        if not observed or not final or final.get("status")!="SMOKE_OK" or final.get("title")!=marker:
            return "E1_SMOKE_EVIDENCE_MISSING"
        browser_complete = True
        return "E1_SINGLE_COLD_9556_SMOKE_PASS"
    finally:
        # Private, best-effort phase telemetry; never change a terminal result.
        try:
            timing["total_observed_ms"]=round((time.monotonic()-task_started)*1000)
            if "pre_cli_ms" in timing and "cli_ms" not in timing:
                timing["cli_incomplete_observed_ms"]=round((time.monotonic()-start)*1000)
            write(run/"cli-timing.json",{"schema":"TTV-CLI-PHASE-TIMING-V1",**timing})
        except OSError:
            pass
        # The browser result and any selected handoff are already retained.
        # Keep ambiguous/timeout evidence; do not touch another profile.
        if browser_complete:
            close_completed_browser(ps, PROFILE, PORT, run)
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
