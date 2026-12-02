# Read-only: correlate exact retained Library file with the post-U5 launch on 2026-12-02; no replay or provider call.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $rq.source_commit -cnotmatch '^[a-f0-9]{40}$' -or $rq.manifest_path -cne 'hostops/laptop-ops/manifests/current.json' -or $rq.manifest_sha256 -cnotmatch '^[a-f0-9]{64}$'){throw 'U5_AUDIT_REQUEST_INVALID'}
$py=@'
import os,sys,pathlib,json,hashlib,re,ast,datetime
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
spool=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub"/"LaptopHostOps"
nonce=sys.argv[1]
rid=f"{7348333373:032x}"
out={"schema":"TTV-U5-P4-SOURCE-AUDIT-V1","nonce":nonce,"activation":"MISSING","feed":"MISSING","registry":"MISSING","bridge":"MISSING","event":"UNVERIFIED","p2":"UNVERIFIED","en":"UNVERIFIED","log":"UNVERIFIED"}
def blob(p):
    if not p.is_file() or p.is_symlink() or p.stat().st_size>2097152:return "MISSING"
    b=p.read_bytes().replace(b"\r\n",b"\n")
    return hashlib.sha1(("blob "+str(len(b))+"\0").encode()+b).hexdigest()
def read(p,limit):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:raise ValueError("INVALID")
    return json.loads(p.read_text(encoding="utf-8-sig"))
try:
    for key,rel in (("activation","poc/p2-aisub/paired_activation.py"),("feed","poc/p2-aisub/lan_revision_feed.py"),("registry","poc/p2-sub-discovery/owner_r2_progressive_registry.py"),("bridge","poc/p2-sub-discovery/owner_session_bridge.py")):
        out[key]=blob(root/"app"/rel)
    lib=read(spool/"Receipts"/("g2-"+rid+".library.json"),8192)
    if lib.get("request_id")!=rid or lib.get("status")!="LIBRARY_READY":raise ValueError("LIBRARY")
    h=lib["torrent_hash"];idx=lib["file_id"]
    if not re.fullmatch("[a-f0-9]{40}",h) or type(idx)!=int:raise ValueError("MEDIA")
    profile=read(root/"p3-p4-policy.json",32768)["profile_id"]
    fp=hashlib.sha256("\0".join((profile,h,str(idx))).encode()).hexdigest()
    begin=datetime.datetime(2026,12,2,14,39,37,tzinfo=datetime.timezone.utc).timestamp()
    # Existing event records contain exact source fingerprint, not just title.
    hits=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".done",".json",".blocked",".review"):continue
        try:
            d=read(p,32768)
            if d.get("source_fingerprint")!=fp:continue
            # Windows creation time preserves event identity through rename; do not use last-write as launch time.
            created=getattr(p.stat(),"st_birthtime",p.stat().st_ctime)
            if begin-2<=created<=begin+280:hits.append((p,d))
        except Exception:continue
    out["event"]="UNIQUE" if len(hits)==1 else ("MISSING" if not hits else "AMBIGUOUS")
    out.update({"p4_scope":"UNVERIFIED","activate_200":0,"revision_200":0,"revision_204":0,"source_hold":0,"activate_rejected":0,"reason":"NONE"})
    if len(hits)==1:
        p,d=hits[0]
        eid=d.get("event_id")
        if not isinstance(eid,str) or not re.fullmatch("[a-f0-9]{32}",eid):raise ValueError("EVENT")
        out["p2"]={".done":"DONE",".json":"PENDING",".blocked":"BLOCKED",".review":"REVIEW"}[p.suffix]
        log=root/"diagnostics"/"owner-full.log"
        if log.is_file() and not log.is_symlink():
            with log.open("rb") as f:
                f.seek(max(0,log.stat().st_size-16777216));lines=f.read(16777216).splitlines()
            claims=[i for i,l in enumerate(lines) if b"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'" in l and eid.encode() in l]
            ends=[i for i,l in enumerate(lines) if b"OWNER_FULL_TRACE 'P2_EVENT_FINISHED'" in l and eid.encode() in l]
            terminals=[i for i,l in enumerate(lines) if b"OWNER_FULL_TRACE 'P2_EVENT_BLOCKED'" in l and eid.encode() in l]
            ends=sorted(set(ends+terminals))
            if len(claims)==1 and not ends:
                # Ongoing job: include current log interval, but flag it as live context.
                ends=[len(lines)-1]
                out["cold_live"]=1
            if len(claims)==1 and len(ends)==1 and claims[0]<=ends[0]:
                segment=lines[claims[0]:ends[0]+1]
                others=[l for l in segment if b"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'" in l and eid.encode() not in l]
                out["log"]="BOUND_NONOVERLAP" if not others else "BOUND_CONCURRENT"
                # Count only the exact event's nonoverlapping P2 log segment.
                # Subsequent lines are not session-bound; report separately as context.
                stop=next((j for j in range(ends[0]+1,len(lines)) if b"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'" in lines[j] or b"OWNER_FULL_DIAGNOSTICS_STARTED" in lines[j]),len(lines))
                after=lines[ends[0]+1:stop]
                if not others:
                    out["p4_scope"]="EVENT_PLUS_UNBOUND_TAIL"
                    # These are fixed literal marker counts, never raw lines.
                    window=segment+after
                    for key,mark in (("activate_200",b"P4_ACTIVATE_HTTP_200"),("revision_200",b"P4_REVISION_HTTP_200"),("revision_204",b"P4_REVISION_HTTP_204"),("source_hold",b"P4_REVISION_CURRENT_SOURCE_HOLD"),("activate_rejected",b"P4_ACTIVATE_REJECTED_")):
                        out[key]=sum(mark in line for line in window)
                    allowed={"UNCLASSIFIED"}
                    tree=ast.parse((root/"app/poc/p2-aisub/paired_activation.py").read_text(encoding="utf-8"))
                    for node in ast.walk(tree):
                        if isinstance(node,ast.Assign) and any(isinstance(t,ast.Name) and t.id=="_SAFE_ACTIVATION_REASONS" for t in node.targets):
                            allowed.update(x.value for x in ast.walk(node.value) if isinstance(x,ast.Constant) and isinstance(x.value,str) and re.fullmatch(r"[A-Z0-9_]{1,100}",x.value))
                    reasons=set()
                    for line in window:
                        for match in re.finditer(rb"P4_ACTIVATE_REJECTED_([A-Z0-9_]{1,100})\b",line):
                            code=match.group(1).decode("ascii")
                            if code in allowed:reasons.add(code)
                    out["reason"]=next(iter(reasons)) if len(reasons)==1 else ("MULTIPLE" if reasons else "NONE")
                    # Event and subsequent context are separate; no assertion of HTTP session attribution.
                    markers_v2={
                        "checkpoint_ready":b"'P4_ROLLING_STATUS' {'code': 'P2_CHECKPOINT_READY'}",
                        "checkpoint_pending":b"'P4_ROLLING_STATUS' {'code': 'P2_CHECKPOINT_PENDING'}",
                        "en_index_missing":b"'P4_ROLLING_STATUS' {'code': 'EN_INDEX_NOT_READY'}",
                        "ready_deferred":b"OWNER_FULL_TRACE 'P4_READY_DEFERRED_TRANSLATION_SAVED'",
                        "progressive_hold":b"OWNER_P4_PROGRESSIVE_HOLD_NO_PROVIDER_RETRY",
                        "final_reused":b"AUTO_VI_FINAL_SRT_REUSED=YES",
                        "registry_missing":b"'P4_ROLLING_STATUS' {'code': 'ROLLING_FEED_MISSING'}",
                        "media_mismatch":b"'P4_ROLLING_STATUS' {'code': 'MEDIA_KEY_MISMATCH'}",
                        "flow_unbound":b"'P4_ROLLING_STATUS' {'code': 'FLOW_UNBOUND'}",
                    }
                    for label,rows in (("event",segment),("tail",after)):
                        out[label+"_markers"]={key:sum(mark in line for line in rows) for key,mark in markers_v2.items()}

                # Separate exact event terminal error from contextual log counts.
                if not others:
                    cold={key:sum(mark in l for l in segment) for key,mark in (
                        ("p2_start",b"AUTO_EN_TO_P2=STARTED"),
                        ("p2_complete",b"AUTO_EN_TO_P2=COMPLETE"),
                        ("blocked",b"OWNER_FULL_TRACE 'P2_EVENT_BLOCKED'"),
                        ("transient",b"OWNER_FULL_TRACE 'P2_PREPROVIDER_TRANSIENT'"),
                        ("en_cache",b"AUTO_EN_CACHED_REUSED=YES"),
                        ("final_reuse",b"AUTO_VI_FINAL_SRT_REUSED=YES"))}
                    out["cold_counts"]=cold
                    allowed=set()
                    for rel in ("poc/p2-sub-discovery/owner_session_bridge.py","poc/p2-sub-discovery/automatic_vietsub_flow.py","poc/p2-aisub/automatic_lean120_worker.py"):
                        tree=ast.parse((root/"app"/rel).read_text(encoding="utf-8"))
                        allowed.update(n.value for n in ast.walk(tree) if isinstance(n,ast.Constant) and isinstance(n.value,str) and re.fullmatch(r"(?:AUTO_|AGY_|V3_|P4_|BRAIN_|RESOLVER_|OWNER_|API_)[A-Z0-9_]{1,90}",n.value))
                    # Error traceback immediately follows the exact terminal event.
                    errors=set()
                    for i in terminals:
                        for row in lines[i+1:min(i+100,len(lines))]:
                            if b"OWNER_FULL_TRACE " in row:break
                            match=re.search(rb"(?:Error|Exception|Rejected|Hold|Unavailable): ([A-Z0-9_]{3,95})\s*$",row)
                            if match and match.group(1).decode() in allowed:errors.add(match.group(1).decode())
                    out["cold_reason"]=next(iter(errors)) if len(errors)==1 else ("MULTIPLE" if errors else "UNCLASSIFIED" if terminals else "NONE")
                    # Source-owned frame names and line numbers only. Never export exception messages,
                    # paths, source lines, subtitle data or provider responses.
                    frames=[]
                    types=[]
                    codes=[]
                    for i in terminals:
                        for row in lines[i+1:min(i+120,len(lines))]:
                            if b"OWNER_FULL_TRACE " in row:break
                            match=re.search(rb'File "[^"]*[\\/]([A-Za-z0-9_]+\.py)", line (\d+), in ([A-Za-z0-9_]+)',row)
                            if match:
                                file,num,func=(x.decode("ascii") for x in match.groups())
                                candidates=[root/"app"/part/file for part in ("poc/p2-sub-discovery","poc/p2-aisub","poc/p2-source")]
                                files=[q for q in candidates if q.is_file() and not q.is_symlink()]
                                if len(files)==1 and len(file)<=64 and len(func)<=64:
                                    tree=ast.parse(files[0].read_text(encoding="utf-8"))
                                    if any(isinstance(n,(ast.FunctionDef,ast.AsyncFunctionDef)) and n.name==func and n.lineno<=int(num)<=getattr(n,"end_lineno",0) for n in ast.walk(tree)):
                                        frames.append(file+":"+num+":"+func)
                            match=re.fullmatch(rb"(?:[A-Za-z_][A-Za-z0-9_]*\.)*([A-Za-z][A-Za-z0-9_]{0,70})(?:: (.*))?",row.strip())
                            if match and (match[1].endswith((b"Error",b"Exception",b"Unavailable",b"Rejected",b"Hold"))):
                                types.append(match[1].decode("ascii"))
                                if match[2] and re.fullmatch(rb"(?:AGY_EN_NATIVE_|AGY_EN_|DUAL_|AUTO_|P4_|V3_|OWNER_|LEAN120_)[A-Z0-9_]{1,80}",match[2]):
                                    codes.append(match[2].decode("ascii"))
                    out["cold_frames"]=frames[-5:]
                    out["cold_type"]=types[-1] if types else "NONE"
                    out["cold_code"]=codes[-1] if codes else "NONE"
                    # Inspect the live Owner's declared cache root and bounded app-local fallback.
                    jobs=[]
                    bases=set()
                    for cmd in json.loads(os.environ.get("TTV_AUDIT_OWNER_CMDLINES","[]")):
                        if not isinstance(cmd,str) or "owner_session_bridge" not in cmd.lower():continue
                        import ctypes
                        from ctypes import wintypes
                        argv=ctypes.windll.shell32.CommandLineToArgvW
                        argv.argtypes=(wintypes.LPCWSTR,ctypes.POINTER(ctypes.c_int))
                        argv.restype=ctypes.POINTER(wintypes.LPWSTR)
                        argc=ctypes.c_int()
                        ptr=argv(cmd,ctypes.byref(argc))
                        if not ptr:continue
                        try:args=[ptr[n] for n in range(argc.value)]
                        finally:
                            ctypes.windll.kernel32.LocalFree.argtypes=(ctypes.c_void_p,)
                            ctypes.windll.kernel32.LocalFree.restype=ctypes.c_void_p
                            ctypes.windll.kernel32.LocalFree(ctypes.cast(ptr,ctypes.c_void_p))
                        for n,arg in enumerate(args):
                            if arg=="--cache-root" and n+1<len(args):bases.add(pathlib.Path(args[n+1]))
                            elif arg.startswith("--cache-root="):bases.add(pathlib.Path(arg.split("=",1)[1]))
                    for base in bases:
                        job=base/".native-v13"/fp
                        if base.is_absolute() and job.is_dir() and not job.is_symlink():jobs.append((base,job))
                    if not jobs:
                        scanned=0
                        for dirpath,dirs,names in os.walk(root.parent):
                            scanned+=1
                            if scanned>2000:break
                            base=pathlib.Path(dirpath)
                            depth=len(base.relative_to(root.parent).parts)
                            dirs[:]=[name for name in dirs if name.lower() not in ("app","diagnostics","inbox","__pycache__",".git","nativebrowsertest","laptophostops","node_modules","chrome","user data") and not (base/name).is_symlink()]
                            if ".native-v13" in dirs:
                                job=base/".native-v13"/fp
                                if job.is_dir() and not job.is_symlink():jobs.append((base,job))
                                dirs.remove(".native-v13")
                            if depth>=5:dirs[:]=[]
                    jobs=list({str(job):(base,job) for base,job in jobs}.values())
                    out["native_count"]=len(jobs)
                    if len(jobs)==1:
                        base,job=jobs[0]
                        out["native_artifact"]=int((job/"download.bin").is_file())
                        out["native_evidence"]=int((job/"evidence.json").is_file())
                        out["native_verified"]=int((job/"verified.json").is_file())
                        out["native_index"]=int((base/(".dual-source-native-v13-"+fp+"-ai_en.json")).is_file())
                        out["native_status"]="NONE"
                        out["native_reason"]="NONE"
                        if (job/"terminal.json").is_file():
                            term=read(job/"terminal.json",4096)
                            status=term.get("status")
                            reason=term.get("reason")
                            if status in ("PRE_PROVIDER_BLOCKED","NO_SOURCE","SOURCE_REJECTED","RESULT_UNKNOWN_REVIEW_REQUIRED"):out["native_status"]=status
                            if isinstance(reason,str) and re.fullmatch(r"AGY_EN_[A-Z0-9_]{1,80}",reason):out["native_reason"]=reason
                        # Read-only verification of the exact retained browser evidence. No producer call.
                        if out["native_reason"]=="AGY_EN_MEDIA_RELEASE_MISMATCH":
                            out["release_probe"]="UNVERIFIED"
                            try:
                                app=root/"app"/"poc"
                                sys.path[:0]=[str(app/"p2-sub-discovery"),str(app/"p2-aisub"),str(app/"p2-source")]
                                from matcher import Media,preferred_media_release,parse_release
                                import agy_v13_browser_evidence as v
                                e=read(job/"evidence.json",16777216)
                                media=Media(**e["media"])
                                if media.torrent_hash.lower()!=h or media.file_index!=idx or media.server_profile_id!=profile:raise ValueError("MEDIA_BINDING")
                                gate=v.filter_gate(e["outcomes"],e["artifacts"])
                                target=preferred_media_release(media)
                                selected=parse_release(gate["chosen_release"])
                                title=lambda t:" ".join(t.casefold().removeprefix("the ").split())
                                out["release_gate"]=int(bool(gate["accepted"]))
                                out["release_title_equal"]=int(bool(target.title and selected.title and title(target.title)==title(selected.title)))
                                out["release_target_breeder"]=int(title(target.title)=="breeder")
                                out["release_selected_breeder"]=int(title(selected.title)=="breeder")
                                out["release_target_year"]=target.year if type(target.year)==int else 0
                                out["release_selected_year"]=selected.year if type(selected.year)==int else 0
                                out["release_detail_breeder_2026"]=int(any(re.search(r"(?i)\bbreeder\b[^\r\n]{0,40}\b2026\b",t) for t in gate["chosen_detail_texts"]))
                                # Check candidate-specific title and release row, not unrelated search rows.
                                detail=0; row_match=0; row_year_conflict=0
                                import urllib.parse
                                def sid(url):
                                    match=re.search(r"/subtitles/(\d+)(?:/|$)",urllib.parse.urlsplit(str(url or "")).path)
                                    return match[1] if match else ""
                                for outcome in e["outcomes"]:
                                    if outcome.get("error") or outcome.get("tool")!="evaluate_script":continue
                                    data=outcome.get("output")
                                    if isinstance(data,str):
                                        data=data.strip()
                                        if data.startswith(chr(96)*3):data=re.sub(r"^"+chr(96)*3+r"(?:json)?\s*|\s*"+chr(96)*3+r"$","",data)
                                        try:data=json.loads(data)
                                        except ValueError:continue
                                    if not isinstance(data,dict):continue
                                    if sid(data.get("url"))==gate["chosen_candidate"] and data.get("btnVisible") is True:
                                        detail|=int(bool(re.search(r"(?i)\bbreeder\b[^\r\n]{0,50}\b2026\b",str(data.get("title","")))))
                                    for row in data.get("rows") or []:
                                        if not isinstance(row,dict) or sid(row.get("href"))!=gate["chosen_candidate"]:continue
                                        parsed=parse_release(str(row.get("title") or ""))
                                        row_match|=int(title(parsed.title)=="breeder" and parsed.year==2026)
                                        row_year_conflict|=int(parsed.year is not None and parsed.year!=2026)
                                out["release_detail_title_match"]=detail
                                out["release_row_title_match"]=row_match
                                out["release_row_year_conflict"]=row_year_conflict
                                # Test remaining existing runtime/SRT checks independently, without changing receipt.
                                raw=(job/"download.bin").read_bytes()
                                out["release_artifact_digest_ok"]=int(len(e["artifacts"])==1 and e["artifacts"][0].get("sha256")==hashlib.sha256(raw).hexdigest() and e["artifacts"][0].get("bytes")==len(raw))
                                try:
                                    v._check_selected_runtime(gate,e["duration"])
                                    content=v._subtitle_bytes(raw)
                                    count=v.validate_timed_text(content,"srt")
                                    obs=v.timeline_observation(content,e["duration"])
                                    out["release_timeline_ok"]=int(count>0 and obs["last_cue_ms"]<=(e["duration"]+2)*1000)
                                except Exception:out["release_timeline_ok"]=0
                                out["release_probe"]="COMPLETE"
                                # Execute only the two changed functions from the pinned candidate in memory.
                                out["year_fix_baseline"]="UNVERIFIED"
                                out["year_fix_candidate"]="UNVERIFIED"
                                out["year_fix_regression"]="UNVERIFIED"
                                out["year_fix_module"]=blob(pathlib.Path(v.__file__))
                                if out["year_fix_module"]=="0da4aa3449d717683c49f8da9e83e9376ca61c60":
                                    proof=v.BrowserEvidence(media,e["duration"],e["fps"],tuple(e["outcomes"]),tuple(e["artifacts"]),raw,True)
                                    try:
                                        v.verify_evidence(v.BrowserRequest(media),proof)
                                        out["year_fix_baseline"]="UNEXPECTED_PASS"
                                    except v.AgyEnglishUnavailable as exc:
                                        if str(exc)=="AGY_EN_MEDIA_RELEASE_MISMATCH":out["year_fix_baseline"]="EXPECTED_REJECTION"
                                    if out["year_fix_baseline"]=="EXPECTED_REJECTION":
                                        candidate="def _check_selected_movie(media, release, detail_texts=()):\n    \"\"\"AGY chooses the cut; Owner verifies film identity, not encoding similarity.\n\n    Unknown runtime/FPS are not synchronization proof. Explicit conflicts and\n    invalid SRT remain rejected by the separate timeline checks.\n    \"\"\"\n    target = preferred_media_release(media)\n    selected = parse_release(release)\n    if (not target.title or not selected.title\n            or target.title.removeprefix(\"the \") != selected.title.removeprefix(\"the \")):\n        raise AgyEnglishUnavailable(\"AGY_EN_MEDIA_RELEASE_MISMATCH\")\n    if target.year is None or selected.year == target.year:\n        return\n    if selected.year is not None:\n        raise AgyEnglishUnavailable(\"AGY_EN_MEDIA_RELEASE_MISMATCH\")\n    # Missing release year is not a conflict. Use only the already bound\n    # candidate detail's explicit movie title/year, never the requested year.\n    years = set()\n    for text in detail_texts:\n        for line in text.splitlines():\n            # OpenSubtitles may put the observed full release after its\n            # subtitle-description sentence, e.g. \"... subtitles. Film.2026\".\n            # Parse only that delimited release, not arbitrary title substrings.\n            for suffix in re.split(r\"(?i)\\bsubtitles\\.\\s*\", line)[1:]:\n                # Only match the complete target title at the beginning of\n                # the observed release field, followed by an explicit year.\n                title_pattern = r\"[. _-]+\".join(re.escape(word) for word in target.title.removeprefix(\"the \").split())\n                year_match = re.match(r\"(?i)^(?:the[. _-]+)?\" + title_pattern + r\"[. _-]+\\(?((?:19|20)\\d{2})\\)?(?!\\d)\", suffix.strip())\n                if year_match:\n                    years.add(int(year_match[1]))\n            # The candidate detail may render the title as a heading, a\n            # labelled movie field, or a subtitle/download heading.\n            line = re.sub(r\"(?i)^\\s*(?:(?:(?:movie|film)\\s+)?(?:name|title)|movie|film)\\s*:\\s*\", \"\", line.strip())\n            line = re.sub(r\"(?i)^(?:download\\s+)?(?:english\\s+)?subtitles?\\s*(?:for\\s+|of\\s+|:\\s*|\\s+)\", \"\", line)\n            match = re.match(r\"^(.+?)\\s*(?:[-–—:|,]\\s*)?[\\[(]?\\s*((?:19|20)\\d{2})\\s*[\\])]?(?=\\s|$|[.,:;|\\-])\", line)\n            if match and parse_release(match[1].strip(\" -–—:|,\")).title.removeprefix(\"the \") == target.title.removeprefix(\"the \"):\n                years.add(int(match[2]))\n    if years != {target.year}:\n        raise AgyEnglishUnavailable(\"AGY_EN_MEDIA_RELEASE_MISMATCH\")\n\n\ndef verify_evidence(request: BrowserRequest, proof: BrowserEvidence) -> Asset:\n    if not isinstance(proof, BrowserEvidence) or proof.media != request.media:\n        raise AgyEnglishUnavailable(\"AGY_EN_MEDIA_BINDING_MISMATCH\")\n    if not _valid_probe(proof.duration_seconds, proof.fps):\n        raise AgyEnglishUnavailable(\"AGY_EN_VIDEO_PROBE_REQUIRED\")\n    if (proof.fresh_download_verified is not True\n            or not isinstance(proof.download_bytes, bytes)\n            or not 0 < len(proof.download_bytes) <= MAX_DOWNLOAD_BYTES\n            or len(proof.artifacts) != 1 or not isinstance(proof.artifacts[0], dict)):\n        raise AgyEnglishUnavailable(\"AGY_EN_ARTIFACT_UNVERIFIED\")\n    a = proof.artifacts[0]\n    if (a.get(\"sha256\") != hashlib.sha256(proof.download_bytes).hexdigest()\n            or a.get(\"bytes\") != len(proof.download_bytes)):\n        raise AgyEnglishUnavailable(\"AGY_EN_ARTIFACT_HASH_MISMATCH\")\n    try:\n        gate = filter_gate(proof.outcomes, proof.artifacts)\n    except (TypeError, ValueError, KeyError, AttributeError):\n        raise AgyEnglishUnavailable(\"AGY_EN_EVIDENCE_INVALID\") from None\n    if not gate[\"accepted\"] or not gate[\"chosen_release\"]:\n        raise AgyEnglishUnavailable(\"AGY_EN_\" + gate[\"reason\"]\n                                    if not gate[\"accepted\"] else \"AGY_EN_RELEASE_UNOBSERVED\")\n    # The selected candidate's observed download remains bound above.\n    # Encoding metadata (group/source/resolution/codec) is not a cut proof.\n    _check_selected_movie(request.media, gate[\"chosen_release\"], gate[\"chosen_detail_texts\"])\n    _check_selected_runtime(gate, proof.duration_seconds)\n    contents = _subtitle_bytes(proof.download_bytes)\n    try:\n        count = validate_timed_text(contents, \"srt\")\n    except SubtitleApiError:\n        raise AgyEnglishUnavailable(\"AGY_EN_ARTIFACT_TIMELINE_INVALID\") from None\n    # Reject impossible overrun (2s allowance for container rounding/outro).\n    # This sanity bound is not evidence of dialogue alignment or completeness.\n    observation = timeline_observation(contents, proof.duration_seconds)\n    if observation[\"last_cue_ms\"] > (proof.duration_seconds + 2) * 1000:\n        raise AgyEnglishUnavailable(\"AGY_EN_ARTIFACT_OVERRUN\")\n    # A valid SRT is not proof of exact playback synchronization.\n    return Asset(0, \"en\", \"srt\", contents, hashlib.sha256(contents).hexdigest(), count)\n\n\n"
                                        exec(compile(candidate,"pinned-g1-year-fix","exec"),v.__dict__)
                                        try:
                                            asset=v.verify_evidence(v.BrowserRequest(media),proof)
                                            out["year_fix_candidate"]="PASS" if asset.cues>0 else "UNVERIFIED"
                                        except v.AgyEnglishUnavailable as exc:
                                            out["year_fix_candidate"]="REJECTED"
                                            # Safe diagnostic: retain only public title/year and known UI labels;
                                            # mask arbitrary words, numbers, locators and all other fields.
                                            out["year_fix_reason"]=str(exc) if re.fullmatch(r"AGY_EN_[A-Z0-9_]{1,80}",str(exc)) else "UNCLASSIFIED"
                                            shapes=[]
                                            for text in gate["chosen_detail_texts"]:
                                                for line in text.splitlines():
                                                    match=re.search(r"(?i)\bbreeder\b[^\r\n]{0,40}\b2026\b",line)
                                                    if match:
                                                        fragment=line[max(0,match.start()-48):match.end()]
                                                        fragment=re.sub(r"[A-Za-z0-9]+",lambda w:w.group(0).lower() if w.group(0).lower() in {"breeder","2026","movie","film","name","title","download","subtitles","subtitle","for","of","english","year","release","in","the","imdb"} else "X",fragment)
                                                        fragment=re.sub(r"[^a-zA-Z0-9 :()\[\],.\-–—|]","_",fragment).replace("–","-").replace("—","-").strip()
                                                        shapes.append(fragment[:100])
                                            # Read discriminating flags; never export raw metadata.
                                            flags=set()
                                            for text in gate["chosen_detail_texts"]:
                                                for line in text.splitlines():
                                                    for suffix in re.split(r"(?i)\bsubtitles\.\s*",line)[1:]:
                                                        ident=parse_release(suffix.strip())
                                                        title_pattern=r"[. _-]+".join(re.escape(w) for w in target.title.removeprefix("the ").split())
                                                        ym=re.match(r"(?i)^(?:the[. _-]+)?"+title_pattern+r"[. _-]+\(?((?:19|20)\d{2})\)?(?!\d)",suffix.strip())
                                                        flags.add("D%d_P%d_Y%d_A%d"%(1,int(ident.title.removeprefix("the ")==target.title.removeprefix("the ")),ident.year or 0,int(bool(ym))))
                                            out["year_fix_shape"]=" ".join(sorted(flags))[:100] if flags else "DELIMITER_NOT_FOUND"
                                        dummy=Media("fixture","a"*40,0,"Example.Film.2017.1080p.mkv")
                                        passed=0
                                        for release,details,wanted in (
                                            ("Example.Film.2017.1080p.srt",(),True),
                                            ("Example.Film.1080p.srt",("Example Film (2017)",),True),
                                            ("Example.Film.1080p.srt",("Movie title: Example Film 2017",),True),
                                            ("Example.Film.1080p.srt",("Subtitles for Example Film (2017)",),True),
                                            ("Example.Film.1080p.srt",("Download English subtitles for Example Film - (2017)",),True),
                                            ("Example.Film.1080p.srt",("Movie name: Example Film [2017]",),True),
                                            ("Example.Film.1080p.srt",("Example Film: 2017",),True),
                                            ("Example.Film.1080p.srt",("Download movie English subtitles. Example.Film.2017.1080p.WEB-DL.srt",),True),
                                            ("Example.Film.1080p.srt",("Download movie English subtitles.Example.Film.2017.1080p.srt / metadata",),True),
                                            ("Example.Film.1080p.srt",("Download movie English subtitles. Other.Example.Film.2017.1080p.srt / metadata",),False),
                                            ("Example.Film.1080p.srt",("Download movie English subtitles. Other.Example.Film.2017.1080p.srt",),False),
                                            ("Example.Film.1080p.srt",("Download movie English subtitles. Example.Film.2018.1080p.srt",),False),
                                            ("Example.Film.1080p.srt",("Download movie English subtitles. Example.Film.2017.1080p.srt\nExample Film (2018)",),False),
                                            ("Example.Film.1080p.srt",("Not Example Film (2017)",),False),
                                            ("Example.Film.1080p.srt",("Other Film Example Film (2017)",),False),
                                            ("Example.Film.1080p.srt",(),False),
                                            ("Example.Film.1080p.srt",("Example Film (2018)",),False),
                                            ("Example.Film.1080p.srt",("Example Film (2017)\\nExample Film (2018)",),False),
                                            ("Different.Film.1080p.srt",("Example Film (2017)",),False),
                                            ("Example.Film.2018.1080p.srt",("Example Film (2017)",),False)):
                                            try:
                                                v._check_selected_movie(dummy,release,details)
                                                actual=True
                                            except v.AgyEnglishUnavailable:actual=False
                                            passed+=int(actual==wanted)
                                        out["year_fix_regression"]="PASS" if passed==20 else "FAIL"
                            except Exception:
                                out["release_probe"]="UNVERIFIED"
                if not others:
                    markers={b"AUTO_EN_CACHED_REUSED=YES":"CACHE",b"AUTO_DUAL_AI_CACHED_REUSED=YES":"CACHE",b"AUTO_EN_SOURCE=VERIFIED_EN_STAGED_OR_ACQUIRED":"ACQUIRED_OR_STAGED",b"AUTO_EN_SOURCE=LOCAL_DIRECT":"LOCAL",b"AUTO_EN_SOURCE=TORRENT_SIDECAR":"SIDECAR"}
                    found={v for k,v in markers.items() if any(k in l for l in segment)}
                    out["en"]=next(iter(found)) if len(found)==1 else "UNVERIFIED"
            else:out["log"]="MISSING_OR_AMBIGUOUS"
except Exception:
    pass
print(json.dumps(out,separators=(",",":")))
'@
# Only pass matching local process command lines to the local parser; never print them.
try {
    $cmds=@(Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe'" -ErrorAction Stop | Where-Object {$_.CommandLine -and $_.CommandLine -match 'owner_session_bridge'} | ForEach-Object {[string]$_.CommandLine})
    $env:TTV_AUDIT_OWNER_CMDLINES=ConvertTo-Json -InputObject $cmds -Compress
}catch{$env:TTV_AUDIT_OWNER_CMDLINES='[]'}
# Windows command lines are bounded; execute the identical Python source as a file.
$pyFile=Join-Path ([IO.Path]::GetTempPath()) ('ttv-u5-audit-'+[Guid]::NewGuid().ToString('N')+'.py')
try {
    [IO.File]::WriteAllText($pyFile,$py,[Text.UTF8Encoding]::new($false))
    $raw=& py -3 -I -B $pyFile $rq.nonce 2>$null
    if($LASTEXITCODE -ne 0){throw 'U5_OWNER_AUDIT_PYTHON_FAILED'}
} finally {
    Remove-Item -LiteralPath $pyFile -Force -ErrorAction SilentlyContinue
    Remove-Item Env:TTV_AUDIT_OWNER_CMDLINES -ErrorAction SilentlyContinue
}
$v=($raw|Out-String).Trim()|ConvertFrom-Json
if($v.schema -cne 'TTV-U5-P4-SOURCE-AUDIT-V1' -or $v.nonce -cne $rq.nonce){throw 'U5_OWNER_AUDIT_BINDING'}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\u5-p4-source-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'U5_OWNER_AUDIT_RECEIPT_WRITTEN'
