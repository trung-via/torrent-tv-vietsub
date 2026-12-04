# E1: one cold AGY invocation in the existing enrolled Owner context.
# Smoke uses the dedicated browser only. No provider fallback, media or TV effects.
param([switch]$Smoke,[switch]$RequestCheck,[switch]$RequestMovie,[switch]$LearningCheck,[switch]$HandoffCheck)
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
MODEL = "gemini-4-neon-low"
PORT = 9556
PROFILE = root / "NativeBrowserTest" / "CDP9556MovieProfile"

def write(path, value):
    path.write_text(json.dumps(value, ensure_ascii=True, indent=2), encoding="utf-8")


# ST-02: one local experience file, no additional provider invocation.
import hashlib
import tempfile
LEARNING_KEYS=("reuse","omit_or_merge","matrix","uncertainties")
SEED_TRACE="38737374f5ffd2194d3ce0e11e717e1e9fd376ae1ad93d0cb494e7ce49faaf0b"
SEED_REPORT="a1cb381f0f848b8c288354b7fcd238eca49ff3e6403e1e9ec6d45cd5c2b0af88"

def canonical(value):
    return json.dumps(value,ensure_ascii=False,sort_keys=True,separators=(",",":")).encode("utf-8")

def valid_learning(value):
    # Data only; never execute saved text or grant permissions.
    return (isinstance(value,dict) and set(value)==set(LEARNING_KEYS)
            and all(isinstance(items,list) and 1<=len(items)<=6 and
                    all(isinstance(x,str) and x.strip() and len(x)<=420 and
                        not re.search(r"https?://|magnet:\?|[A-Za-z]:\\|[a-fA-F0-9]{40,}|[\x00-\x1f]",x)
                        for x in items) for items in value.values()))

def seed_memory(base):
    # Generic HostOps uses a random nonce; only typed movie ingress derives it from comment ID.
    # Resolve the exact ST01 artifact by both pinned content hashes and its own retained receipt.
    matches=[]
    for folder in base.glob("g2-st01-*"):
        match=re.fullmatch(r"g2-st01-([a-f0-9]{32})",folder.name)
        if match is None or folder.is_symlink() or not folder.is_dir():continue
        request_id=match.group(1)
        path=folder/"learning-candidate.json"
        receipt=spool/"Receipts"/("g2-st01-"+request_id+".json")
        try:
            if any(f.is_symlink() or not f.is_file() or f.stat().st_size>32000 for f in (path,receipt)):continue
            value=json.loads(path.read_text(encoding="utf-8-sig"))
            record=json.loads(receipt.read_text(encoding="utf-8-sig"))
            report=value.get("report")
            data=record.get("data",{})
            if (value.get("model")!=MODEL or value.get("trace_sha256")!=SEED_TRACE
                    or hashlib.sha256(canonical(report)).hexdigest()!=SEED_REPORT
                    or record.get("schema")!="TTV-G2-ST01-V1" or record.get("nonce")!=request_id
                    or data.get("status")!="ST01_LEARNING_CANDIDATE" or data.get("model")!=MODEL
                    or data.get("trace_hash")!=SEED_TRACE
                    or hashlib.sha256(canonical(data.get("report"))).hexdigest()!=SEED_REPORT):
                continue
            lessons={k:report[k] for k in LEARNING_KEYS}
            if valid_learning(lessons):matches.append((request_id,lessons))
        except (OSError,ValueError,TypeError,KeyError,AttributeError):continue
    if len(matches)!=1:raise ValueError("ST02_SEED_NOT_UNIQUE" if matches else "ST02_SEED_UNAVAILABLE")
    request_id,lessons=matches[0]
    return {"schema":"TTV-G2-LEARNING-V1","model":MODEL,"revision":1,
            "source_request":request_id,"report":lessons}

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

def load_learning(base):
    path=base/"movie-learning.json"
    if path.exists() or path.is_symlink():
        try:
            value,digest=read_memory(path)
            return value,digest,"MEMORY_LOADED"
        except (OSError,ValueError,TypeError):
            # Do not overwrite an unreadable existing record.
            return None,None,"MEMORY_INVALID"
    try:return seed_memory(base),None,"ST01_SEED_LOADED"
    except (OSError,ValueError,TypeError,KeyError):return None,None,"SEED_UNAVAILABLE"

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
ST06_TRACE="ba6f065faf726dcfa81cb6f2cf5066bd6661864fa16335cecaef386801458bfc"
ST06_REPORT="9e53be94e2532bd779e70281ee2fa46fea61a1def901d8c0585f048f825368dc"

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
        return "UPDATED" if save_learning(base/"movie-learning.json",expected,value) else "MEMORY_PRESERVED"
    except (OSError,ValueError,TypeError):return "MEMORY_PRESERVED"

def activate_st06(base, previous, digest):
    # Explicit LearningCheck only: consume the actual accepted report, never re-invoke AGY.
    matches=[]
    for folder in base.glob("g2-st04-*"):
        match=re.fullmatch(r"g2-st04-([a-f0-9]{32})",folder.name)
        if match is None or folder.is_symlink():continue
        request_id=match.group(1)
        candidate=folder/"learning-candidate.json"
        receipt=spool/"Receipts"/("g2-st04-"+request_id+".json")
        try:
            if any(f.is_symlink() or not f.is_file() or f.stat().st_size>32000 for f in (candidate,receipt)):continue
            value=json.loads(candidate.read_bytes())
            record=json.loads(receipt.read_text(encoding="utf-8-sig"))
            report=value.get("report")
            data=record.get("data",{})
            if (value.get("model")!=MODEL or value.get("trace_sha256")!=ST06_TRACE
                    or hashlib.sha256(canonical(report)).hexdigest()!=ST06_REPORT
                    or record.get("schema")!="TTV-G2-ST04-V1" or record.get("nonce")!=request_id
                    or data.get("status")!="ST04_LEARNING_CANDIDATE" or data.get("model")!=MODEL
                    or data.get("trace_hash")!=ST06_TRACE
                    or hashlib.sha256(canonical(data.get("report"))).hexdigest()!=ST06_REPORT):
                continue
            lessons={k:report[k] for k in LEARNING_KEYS}
            if valid_learning(lessons):matches.append((request_id,value,lessons))
        except (OSError,ValueError,TypeError,KeyError,AttributeError):continue
    if len(matches)!=1:return "ST06_CANDIDATE_UNVERIFIED"
    request_id,value,lessons=matches[0]
    path=base/"movie-learning.json"
    if previous["source_request"]==request_id and previous["revision"]==4:
        return "ST06_R2_ALREADY_READY"
    if previous["revision"]!=3 or value.get("base_revision")!=3 or value.get("base_memory_sha256")!=digest:
        return "ST06_BASE_MEMORY_DRIFT"
    if lessons["matrix"]!=previous["report"]["matrix"]:
        return "ST06_MATRIX_DRIFT"
    # Compact operational experience per reviewed Neon report; retain full prior bytes and report.
    merged={k:list(previous["report"][k]) for k in LEARNING_KEYS}
    merged["reuse"]=["Mọi thao tác theo trang truyền pageId số nguyên đã xác nhận; xác định lại khi đổi trang.",
                     "Chỉ trả các trường cần thiết; ưu tiên kết quả hợp lệ, dựa trên quan sát hiện tại."]
    merged["omit_or_merge"]=["Gộp lượt đọc trùng lặp khi đủ bằng chứng ràng buộc đúng yêu cầu; không bỏ xác minh cần thiết.",
                             "Kết thúc ngay khi đủ dữ liệu hợp lệ; không gọi model hoặc bàn giao lặp."]
    merged["uncertainties"]=list(lessons["uncertainties"])
    if not valid_learning(merged):return "ST06_DELTA_BOUNDS"
    next_memory={"schema":"TTV-G2-LEARNING-V1","model":MODEL,"revision":4,"source_request":request_id,"report":merged}
    projection=compact_experience(next_memory)
    prompt=selection_prompt({"title":"Offline fixture","year":None,"play":True},nonce,next_memory)
    if projection["matrix"]!=previous["report"]["matrix"] or json.dumps(projection,ensure_ascii=False,separators=(",",":")) not in prompt:
        return "ST06_NEW_PROMPT_UNVERIFIED"
    old_projection=compact_experience(previous)
    if len(canonical(projection))>=len(canonical(old_projection)):return "ST06_R2_COMPACTION_MISSING"
    # Retain exact prior bytes before replacing active experience with the reviewed model output.
    raw=path.read_bytes()
    if hashlib.sha256(raw).hexdigest()!=digest:return "ST06_BASE_MEMORY_DRIFT"
    backup=run/"learning-prior.json"
    with backup.open("xb") as f:
        f.write(raw)
        f.flush()
        os.fsync(f.fileno())
    if hashlib.sha256(backup.read_bytes()).hexdigest()!=digest:return "ST06_BACKUP_UNVERIFIED"
    write(run/"learning-candidate.json",next_memory)
    if not save_learning(path,digest,next_memory):return "ST06_ACTIVATION_UNVERIFIED"
    current,current_hash=read_memory(path)
    if current!=next_memory:return "ST06_READBACK_UNVERIFIED"
    write(run/"learning-activation.json",{"state":"ST06_R2_READY","revision":current["revision"],
          "prior_sha256":digest,"memory_sha256":current_hash,"report_sha256":ST06_REPORT,
          "matrix_entries":len(projection["matrix"]),"prompt_chars":len(prompt)})
    return "ST06_R2_READY"

def learning_check():
    # Uses exact same functions as production, but never starts Chrome or AGY.
    base=root/"LaptopHostOps"
    seed=seed_memory(base)
    value,expected,state=load_learning(base)
    if state=="MEMORY_INVALID":return "ST02_MEMORY_INVALID"
    if value is None:return "ST02_SEED_UNAVAILABLE"
    prompt=selection_prompt({"title":"Offline fixture","year":None,"play":False},nonce,value)
    projection=compact_experience(value)
    if json.dumps(projection,ensure_ascii=False,separators=(",",":")) not in prompt:
        return "ST03_PROMPT_UNVERIFIED"
    if projection["matrix"]!=value["report"]["matrix"] or "uncertainties" in projection:
        return "ST03_MATRIX_PROJECTION_DRIFT"
    if json.dumps(value["report"],ensure_ascii=False,separators=(",",":")) in prompt:
        return "ST03_FULL_MEMORY_IN_PROMPT"
    if "Ưu tiên hoàn thành nhiệm vụ" not in prompt or "NO_CHANGE" not in prompt or "LEARNING_DELTA" not in prompt:
        return "ST03_RESULT_PRIORITY_MISSING"
    before=read_memory(base/"movie-learning.json") if state=="MEMORY_LOADED" else None
    # Compare same fixture's compact projection against full experience payload.
    full_chars=len(json.dumps(value["report"],ensure_ascii=False,separators=(",",":")))
    compact_chars=len(json.dumps(projection,ensure_ascii=False,separators=(",",":")))
    if compact_chars>=full_chars:return "ST03_COMPACTION_MISSING"
    if "4–12 GB" in prompt:return "ST02_OLD_POLICY_RETAINED"
    # Fixture update uses actual model-produced lessons, no new model call.
    with tempfile.TemporaryDirectory(dir=run) as temp:
        work=pathlib.Path(temp)
        path=work/"movie-learning.json"
        if not save_learning(path,None,seed):return "ST02_FIXTURE_SEED_FAILED"
        old,digest=read_memory(path)
        final={"status":"CANDIDATE_SELECTED","candidate":{},"learning":{"status":"LEARNING_DELTA","delta":seed["report"]}}
        stripped,proposal=split_learning(final)
        if "learning" in stripped or stripped["candidate"]!={}:return "ST02_CONSUMER_DRIFT"
        if update_learning(work,work,old,digest,"MEMORY_LOADED",proposal,nonce,False)!="NOT_ELIGIBLE" or read_memory(path)[0]!=old:
            return "ST02_FAILURE_PRESERVATION_FAILED"
        if update_learning(work,work,old,digest,"MEMORY_LOADED",{},nonce,True)!="LEARNING_INVALID" or read_memory(path)[0]!=old:
            return "ST02_INVALID_UPDATE_FAILED"
        _,missing=split_learning({"status":"CANDIDATE_SELECTED","candidate":{}})
        if update_learning(work,work,old,digest,"MEMORY_LOADED",missing,nonce,True)!="LEARNING_ABSENT" or read_memory(path)[0]!=old:
            return "ST05_ABSENT_FAILED"
        if update_learning(work,work,old,digest,"MEMORY_LOADED",{"status":"NO_CHANGE"},nonce,True)!="NO_CHANGE" or read_memory(path)[0]!=old:
            return "ST05_EXPLICIT_NO_CHANGE_FAILED"
        if update_learning(work,work,old,digest,"MEMORY_LOADED",proposal,nonce,True)!="NO_CHANGE":
            return "ST03_UNCHANGED_UPDATE_FAILED"
        delta={"status":"LEARNING_DELTA","delta":{"uncertainties":["Offline fixture: new observation not yet verified."]}}
        if update_learning(work,work,old,digest,"MEMORY_LOADED",delta,nonce,True)!="UPDATED":
            return "ST02_UPDATE_FAILED"
        newer,new_digest=read_memory(path)
        if newer["revision"]!=2 or newer["source_request"]!=nonce:return "ST02_REVISION_FAILED"
        if any(newer["report"][k]!=old["report"][k] for k in LEARNING_KEYS if k!="uncertainties"):
            return "ST03_DELTA_LOST_MEMORY"
        if save_learning(path,digest,seed) or read_memory(path)[1]!=new_digest:return "ST02_STALE_UPDATE_FAILED"
    if state!="MEMORY_LOADED":return "ST03_EXISTING_MEMORY_REQUIRED"
    installed,hash_value=read_memory(base/"movie-learning.json")
    if installed!=value:return "ST02_READBACK_FAILED"
    if before is not None and (installed,hash_value)!=before:return "ST03_REAL_MEMORY_CHANGED"
    write(run/"learning-check.json",{"state":"READY","revision":installed["revision"],"seed_report_sha256":SEED_REPORT,"memory_sha256":hash_value,
           "prompt_chars":len(prompt),"full_experience_chars":full_chars,"compact_experience_chars":compact_chars,"matrix_entries":len(projection["matrix"])})
    return activate_st06(base,installed,hash_value)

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
    """Student Cold V2: sequential task instructions with the existing result contract."""
    play = request.get("play") is True
    example = {"request_id": nonce, "title": request["title"], "year": request["year"],
               "status": "CANDIDATE_SELECTED|NO_MATCH|ACCESS_BLOCKED|UNKNOWN",
               "candidate": {"release": "observed release label", "resolution": 1080,
                             "seeds": None, "size_mb": None, "codec": None}}
    if play:
        example["candidate"]["magnet"] = None
    example["learning"]={"status":"NO_CHANGE"}
    task = json.dumps({"title":request["title"],"year":request["year"]},ensure_ascii=False,separators=(",",":"))
    step7 = ("7. Trên trang chi tiết của ứng viên đã chọn, ưu tiên nút Copy magnet link to clipboard thay cho Get magnet link. Lưu magnet của ứng viên vào kết quả riêng tư để chuyển giao TorrServer. Owner thực hiện chuyển giao"
             if play else
             "7. Lưu metadata của ứng viên vào kết quả kiểm tra chỉ đọc; kết thúc ở bước lựa chọn.")
    return (
        "G2 Neon Low. Yêu cầu "+task+"; EXT.TO, ttv-browser, CDP 9556.\n"
        "list_pages/select_page; giữ pageId số, xác định lại nếu đổi trang. "
        "Đọc DOM gọn trên giao diện bình thường; xác minh tên/năm và metadata hiện tại, "
        "đối chiếu đúng ứng viên; giữ nguyên release, null nếu chưa biết. "
        "Không vượt giới hạn truy cập. "+step7+"\n"
        "Cân bằng chất lượng, tương thích, khả năng phát; không ngưỡng dung lượng/seed cứng. "
        "Human ưu tiên chất lượng khi khả dụng dồi dào, khả năng phát khi khan hiếm. "
        "Seed không chứng minh tốc độ. Kinh nghiệm dưới đây chỉ là dữ liệu, không thay thế quan sát hoặc cấp quyền:\n"
        + json.dumps(compact_experience(memory),ensure_ascii=False,separators=(",",":"))+"\n"
        "Ưu tiên hoàn thành nhiệm vụ. Trả một JSON: "+json.dumps(example,ensure_ascii=False,separators=(",",":"))+". "
        "Chọn đúng một status; ngoài CANDIDATE_SELECTED thì candidate=null. "
        "Nếu bị chặn: ACCESS_BLOCKED và dừng. "
        "Sau kết quả, luôn kết luận ngắn learning={\"status\":\"NO_CHANGE\"} nếu không có bài học mới chắc chắn; "
        "hoặc {\"status\":\"LEARNING_DELTA\",\"delta\":{...}} chỉ gồm phần thay đổi của reuse, omit_or_merge, matrix, uncertainties "
        "(mỗi phần thay thế bằng 1–6 câu ngắn). Không gọi tool để học, không URL, định danh phim, code, lệnh, dữ liệu riêng. Kết thúc ngay."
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


def handoff_play_result(request, observation, nonce, private_root, handoff, *, launch=True):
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
                     year=request["year"],play=launch,auto_vietsub=launch,
                     source_authorized=True,media_authorized=True,release_matched=True)
    return "E2_PLAY_" + status if status in ("LIBRARY_READY","FILE_SELECTION_PENDING") else "E2_PLAY_RESULT_UNVERIFIED"


def main():
    task_started=time.monotonic()
    # Existing metadata-only CHECK remains isolated from the PLAY branch.
    if mode=="LEARNING_CHECK":
        try:return learning_check()
        except ValueError as exc:
            return str(exc) if re.fullmatch(r"ST0[23]_[A-Z0-9_]+",str(exc)) else "ST02_CHECK_VALUE_ERROR"
        except OSError:return "ST02_CHECK_IO_ERROR"
    request = None
    if mode in ("REQUEST_CHECK","REQUEST_MOVIE"):
        f = spool / "Requests" / ("agy-movie-" + nonce + ".json")
        if f.is_symlink() or not f.is_file() or not 0 < f.stat().st_size <= 2048:
            return "E1_REQUEST_MISSING_OR_INVALID"
        request = movie_request(f.read_text(encoding="utf-8-sig"),nonce,source_commit,allow_play=(mode=="REQUEST_MOVIE"))
    elif mode=="HANDOFF_CHECK":
        # Human-approved single ST06 trial; same live discovery, no TV launch.
        request={"title":"Thor: Love and Thunder","year":2022,"play":True}
        base=root/"LaptopHostOps"
        memory,digest,state=load_learning(base)
        if state!="MEMORY_LOADED" or memory is None:return "ST06_R2_MEMORY_UNAVAILABLE"
        activation=activate_st06(base,memory,digest)
        if activation not in ("ST06_R2_READY","ST06_R2_ALREADY_READY"):return activation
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
        memory, memory_digest, memory_state = None,None,"NOT_USED"
        if request is not None:
            memory,memory_digest,memory_state=load_learning(root/"LaptopHostOps")
            if mode=="HANDOFF_CHECK" and (memory_state!="MEMORY_LOADED" or memory["revision"]!=4):
                return "ST06_REV4_NOT_LOADED"
            if memory is not None:write(run/"learning-input.json",memory)
            prompt = selection_prompt(request,nonce,memory)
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
        cli_completed=time.monotonic()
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
        observation={"request_id":nonce,"cli_exit":rc,"browser_marker_observed":observed,"site_evidence":site,"model_final":final,"elapsed_seconds":round(time.monotonic()-start,3)}
        diagnostics=terminal_diagnostics(records,(run/"agy-stderr.txt").read_text(encoding="utf-8-sig",errors="replace"),final)
        observation["diagnostics"]=diagnostics
        if request is not None:
            # Store measured counts separately from AGY suggestions; never infer per-step timings.
            observation["learning"]={"input":memory_state,"revision":memory["revision"] if memory else None,
                 "trace_records":len(records),"tool_records":sum(isinstance(e.get("step_update"),dict) and isinstance(e["step_update"].get("tool_info"),dict) for e in records)}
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
            learning_status=update_learning(root/"LaptopHostOps",run,memory,memory_digest,memory_state,learning_proposal,nonce,status=="CANDIDATE_SELECTED" and not diagnostics["faults"])
            observation["learning"]["update"]=learning_status
            write(run/"result.json",observation)
            if request.get("play") is True and status=="CANDIDATE_SELECTED":
                sys.path.insert(0,str(root/"OwnerBridge/app/poc/p2-source"))
                from owner_movie_handoff import publish_observed_magnet, HandoffHold
                try:
                    handoff_started=time.monotonic()
                    result=handoff_play_result(request,observation,nonce,root/"OwnerBridge/inbox",publish_observed_magnet,launch=(mode!="HANDOFF_CHECK"))
                    if mode=="HANDOFF_CHECK":
                        observation["handoff_metrics"]={"pre_cli_ms":round((start-task_started)*1000),"cli_elapsed_ms":round((cli_completed-start)*1000),"cli_exit_to_handoff_ms":round((handoff_started-cli_completed)*1000),"owner_handoff_ms":round((time.monotonic()-handoff_started)*1000),"play":False,"auto_vietsub":False,"status":result}
                        write(run/"result.json",observation)
                    return result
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
$mode=if($HandoffCheck){'HANDOFF_CHECK'}elseif($LearningCheck){'LEARNING_CHECK'}elseif($RequestCheck){'REQUEST_CHECK'}elseif($RequestMovie){'REQUEST_MOVIE'}elseif($Smoke){'SMOKE'}else{'PRODUCTION'}
$out=@(& py -3 -I -B $f $root $run $spool $rq.nonce $mode $rq.source_commit 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{[IO.File]::WriteAllText((Join-Path $run 'host-private-error.txt'),($_|Out-String),[Text.UTF8Encoding]::new($false))}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
