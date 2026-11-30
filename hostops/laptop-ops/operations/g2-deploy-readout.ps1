# E3: read latest PID-bound Cosmos P2 blocked event; no replay.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e3-read-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E3_READ_LOCAL_ERROR'
try{
$py=@'
import ast,json,pathlib,re,sys,time
root,run=map(pathlib.Path,sys.argv[1:3])
owner=root/"OwnerBridge"
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    h=read(owner/"agent-health.json")
    d=read(owner/"p3-p4-runtime-diagnostic.json")
    if h.get("state")!="READY" or d.get("state")!="READY" or h.get("pid")!=d.get("pid") or not 0<=time.time()-h.get("observed_utc_epoch",0)<=30 or not 0<=time.time()-d.get("observed_utc_epoch",0)<=5:
        return "E3_P2_OWNER_NOT_FRESH"
    p=owner/"diagnostics"/"owner-full.log"
    with p.open("rb") as f:
        f.seek(0,2); size=f.tell(); start=max(0,size-4194304);f.seek(start); raw=f.read()
    lines=raw.decode("utf-8",errors="replace").splitlines()
    if start:lines=lines[1:]
    starts=[i for i,l in enumerate(lines) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(h["pid"])+r" epoch=\d+",l)]
    if not starts:return "E3_P2_PID_NOT_IN_TAIL"
    lines=lines[starts[-1]+1:]
    records=[]
    for i,l in enumerate(lines):
        m=re.search(r"OWNER_FULL_TRACE '([A-Z0-9_]+)' (\{.*\})$",l)
        if not m:continue
        try:c=ast.literal_eval(m[2])
        except (ValueError,SyntaxError):continue
        if isinstance(c,dict):records.append((i,m[1],c))
    claims=[(i,c) for i,s,c in records if s=="P2_EVENT_CLAIMED"]
    if not claims:return "E3_P2_NO_CLAIM"
    i,c=claims[-1]
    video=str(c.get("video",""))
    if not re.search(r"cosmos",video,re.I):return "E3_P2_LATEST_CLAIM_OTHER_MEDIA"
    eid=c.get("event_id"); session=c.get("tv_session_id");fp=c.get("source_fingerprint")
    if not eid or not session or not fp:return "E3_P2_CLAIM_IDENTITY_INCOMPLETE"
    blocks=[(j,b) for j,s,b in records if j>i and s=="P2_EVENT_BLOCKED" and b.get("event_id")==eid and b.get("tv_session_id")==session and b.get("source_fingerprint")==fp]
    if not blocks:
        return "E3_P2_EXACT_CLAIM_NO_BLOCK"
    j,b=blocks[-1]
    end=next((k for k,s,t in records if k>j),min(len(lines),j+160))
    seg=lines[j+1:end]
    safe=[]
    for l in seg:
        m=re.fullmatch(r"(?:[A-Za-z_][A-Za-z0-9_.]*Error|[A-Za-z_][A-Za-z0-9_.]*Exception|[A-Za-z_][A-Za-z0-9_.]*TimeoutExpired): ((?:AGY|AUTO|LEAN120|P4|P3|RESOLVER|V3|EN|SOURCE|SRT|OWNER|TRANSLATION|MISSING|INVALID|EMPTY|STALE|TV|MCP|PROVIDER)_[A-Z0-9_]{2,65})",l.strip())
        if m:safe.append(m[1])
    codes=[l.split("=",1)[1] for l in seg if re.fullmatch(r"OWNER_BRIDGE_BLOCK_REASON=[A-Z0-9_]{2,70}",l)]
    reason=next((v for v in reversed(safe+codes) if v!="UNCLASSIFIED"),"UNCLASSIFIED")
    # Only allowlisted source-owned codes, never free exception text or private paths.
    # Keep traceback, event identity and media data local; emit only bounded enum.
    (run/"result.json").write_text(json.dumps({"event_id":eid,"session":session,"fingerprint":fp,"reason":reason,"scope":"LATEST_PID_BOUND_COSMOS_CLAIM"}),encoding="utf-8")
    # Bind to the already reconciled claim, not a later request.
    import datetime
    start=datetime.datetime.fromisoformat("2026-11-30T17:26:00+00:00").timestamp()
    prior=[q/"result.json" for q in run.parent.glob("e3-read-*") if q!=run and (q/"result.json").is_file() and start<=(q/"result.json").stat().st_mtime<=start+20]
    if len(prior)!=1:return "E3_P2_PRIOR_DIAG_AMBIGUOUS"
    prev=read(prior[0])
    if (prev.get("event_id"),prev.get("session"),prev.get("fingerprint"))!=(eid,session,fp):return "E3_P2_PRIOR_EVENT_CHANGED"
    # Exact native producer key equals the authorized selection fingerprint.
    if not re.fullmatch(r"[0-9a-f]{64}",str(fp)):return "E3_P2_FINGERPRINT_INVALID"
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,120}",str(eid)):return "E3_P2_EVENT_ID_INVALID"
    block=owner/"inbox"/("event-"+eid+".blocked")
    if not block.is_file() or block.is_symlink():return "E3_P2_BLOCK_FILE_MISSING"
    ev=read(block)
    if ev.get("source_fingerprint")!=fp or ev.get("tv_session_id")!=session:return "E3_P2_BLOCK_FILE_BINDING_MISMATCH"
    dirs=[root]+[q for q in root.iterdir() if q.is_dir() and not q.is_symlink()]
    candidates=[q/".native-v13"/fp for q in dirs if (q/".native-v13"/fp).is_dir() and not (q/".native-v13"/fp).is_symlink()]
    direct=[re.search(r"(?:AgyEnglishUnavailable|NativeNoCall|NativeTerminalNoSource): (AGY_EN_[A-Z0-9_]{2,65})$",l.strip()) for l in seg]
    direct=[m[1] for m in direct if m]
    if len(candidates)!=1:
        return "E3_P2_TRACE_"+direct[-1] if direct else "E3_P2_NATIVE_RECORD_COUNT_"+str(len(candidates))
    job=candidates[0]
    term=job/"terminal.json"
    provider=int((job/"provider.started.json").is_file())
    pending=job.parent/"browser.pending"
    bound=int(pending.is_file() and pending.stat().st_size<256 and pending.read_text(encoding="utf-8").strip()==fp)
    verified=int((job/"verified.json").is_file())
    if not term.is_file() or term.is_symlink() or not 0<term.stat().st_size<=4096:
        return "E3_P2_NO_TERMINAL_P"+str(provider)+"_B"+str(bound)+"_V"+str(verified)+(("_"+direct[-1]) if direct else "")
    t=read(term)
    status={"PRE_PROVIDER_BLOCKED":"PRE","NO_SOURCE":"NOSOURCE","SOURCE_REJECTED":"REJECT","RESULT_UNKNOWN_REVIEW_REQUIRED":"UNKNOWN"}.get(t.get("status"),"OTHER")
    code=t.get("reason")
    if not isinstance(code,str) or not re.fullmatch(r"AGY_EN_[A-Z0-9_]{2,55}",code):code=direct[-1] if direct else "UNCLASSIFIED"
    if status!="REJECT" or code!="AGY_EN_SELECTED_CANDIDATE_UNBOUND":return "E3_EVIDENCE_TERMINAL_CHANGED"
    import hashlib, urllib.parse
    evidence=job/"evidence.json"; blob=job/"download.bin"
    if not evidence.is_file() or evidence.is_symlink() or not 0<evidence.stat().st_size<=16777216:return "E3_EVIDENCE_MISSING"
    e=read(evidence)
    m=e["media"]
    if hashlib.sha256("\0".join((m["server_profile_id"],m["torrent_hash"].lower(),str(m["file_index"]))).encode()).hexdigest()!=fp:return "E3_EVIDENCE_MEDIA_CHANGED"
    a=e["artifacts"]
    blob_ok=int(len(a)==1 and blob.is_file() and not blob.is_symlink() and 0<blob.stat().st_size<=6291456 and a[0].get("bytes")==blob.stat().st_size and a[0].get("sha256")==hashlib.sha256(blob.read_bytes()).hexdigest())
    paths=[pathlib.Path(x) for l in seg for x in re.findall(r'File "([^"]*agy_v13_native_producer\.py)"',l)]
    vp=paths[-1].with_name("agy_v13_browser_evidence.py") if paths else None
    vm=int(vp is not None and vp.is_file() and hashlib.sha256(vp.read_text(encoding="utf-8-sig").encode()).hexdigest()=="2eef508014e2670b5b3fe09a4b25ae122a0cfc677200a31d84bc0e95b3bc1ea5")
    pm=int(bool(paths) and paths[-1].is_file() and hashlib.sha256(paths[-1].read_text(encoding="utf-8-sig").encode()).hexdigest()=="1433674e1af9569c2fa9ae58a948f40a1c3a396b177961651582873385169011")
    code_src="def filter_gate(outputs,artifacts):\n    def url(v):\n        if not isinstance(v,str) or not v:return None\n        try:u=urllib.parse.urlsplit(urllib.parse.urljoin(\"https://www.opensubtitles.org/\",v))\n        except ValueError:return None\n        return u if u.scheme==\"https\" and u.hostname in (os_hosts|{\"dl.opensubtitles.org\"}) else None\n    def sid(v):\n        u=url(v)\n        m=re.search(r\"/(?:subtitles|download/sub|subtitleserve/sub)/(\\d+)(?:/|$)\",u.path) if u else None\n        return m[1] if m else \"\"\n    def lang_en(v):\n        return isinstance(v,str) and \" \".join(v.casefold().split()) in {\"english\",\"en\",\"eng\",\"flag en\"}\n    def language_state(v):\n        if v is None or (isinstance(v,str) and v.strip().casefold() in {\"\",\"unknown\",\"null\",\"n/a\"}):\n            return \"unknown\"\n        return \"english\" if lang_en(v) else \"conflict\"\n    def english_detail(d):\n        # First-party selected detail title + language-specific slug, not\n        # a model's final claim. Only used with an English-filtered row.\n        u=url(d.get(\"url\"))\n        return bool(u and u.hostname in os_hosts and\n                    re.search(r\"/subtitles/\\d+/[^/]+-en/?$\",u.path,re.I) and\n                    isinstance(d.get(\"title\"),str) and re.search(r\"\\benglish\\b\",d[\"title\"],re.I))\n    def docs(v):\n        if isinstance(v,dict):return [v]\n        if not isinstance(v,str):return []\n        blocks=re.findall(r\"(?s)\\x60\\x60\\x60(?:json)?\\s*(\\{.*?\\})\\s*\\x60\\x60\\x60\",v) or [v.strip()]\n        result=[]\n        for block in blocks:\n            try:x=json.loads(block)\n            except (ValueError,TypeError):continue\n            if isinstance(x,dict):result.append(x)\n        return result\n    groups={};details={};detail_text={};clicks=[];selected_rows={}; non_english={};detail_english=set();detail_conflicts={}\n    for out in outputs:\n        if out.get(\"error\") or out.get(\"tool\")!=\"evaluate_script\":continue\n        for d in docs(out.get(\"output\")):\n            u=url(d.get(\"url\"))\n            event=out[\"event\"]\n            did=sid(d.get(\"url\"))\n            if did and d.get(\"btnVisible\") is True and isinstance(d.get(\"fieldsetText\"),str) and d[\"fieldsetText\"] and sid(d.get(\"downloadHref\"))==did:\n                details.setdefault(did,[]).append(event)\n                detail_text[(did,event)]=d[\"fieldsetText\"]\n                if english_detail(d):detail_english.add((did,event))\n                if any(language_state(d.get(k))==\"conflict\" for k in (\"lang\",\"language\",\"language_code\",\"languageCode\")):\n                    detail_conflicts.setdefault(did,[]).append(event)\n            if d.get(\"clicked\") is True:\n                cid=sid(d.get(\"pageUrl\"))\n                if cid and str(d.get(\"id\"))==cid and sid(d.get(\"href\"))==cid and \"downloaderChecked\" in d and d[\"downloaderChecked\"] in (False,None):\n                    clicks.append((cid,event,d[\"pageUrl\"]))\n            if not u:continue\n            heading=str(d.get(\"heading\",\"\"))\n            filtered=bool(re.search(r\"(?:^|/)sublanguageid-eng(?:/|$)\",u.path) and re.search(r\"\\benglish\\b\",heading,re.I))\n            total=d.get(\"total_english\"); rows=d.get(\"rows\"); nxt=d.get(\"has_next\")\n            # Row provenance is independent of page count/pagination reporting.\n            # English language is a result property. A blank row field is\n            # not a contradictory language when independent page evidence agrees.\n            if u.hostname in os_hosts and re.search(r\"(?:^|/)search(?:/|$)\",u.path) and isinstance(rows,list):\n                for row in rows:\n                    if not isinstance(row,dict):continue\n                    rid=sid(row.get(\"href\"))\n                    if not rid:continue\n                    observed=[row.get(k) for k in (\"lang\",\"language\",\"language_code\",\"languageCode\")]\n                    states={language_state(v) for v in observed}\n                    release=row.get(\"release\")\n                    if \"conflict\" in states:\n                        non_english.setdefault(rid,[]).append(event)\n                        continue\n                    explicit=any(isinstance(v,str) and \" \".join(v.casefold().split()) in {\"english\",\"en\",\"eng\"} for v in observed)\n                    row_en=explicit or (filtered and \"english\" in states)\n                    contextual=filtered and states=={\"unknown\"}\n                    if (row_en or contextual) and isinstance(release,str) and release.strip().casefold() not in (\"\",\"unknown\",\"null\"):\n                        selected_rows.setdefault(rid,[]).append((event,\" \".join(release.casefold().split()),row_en))\n            if not filtered:continue\n            if type(nxt) is not bool or not isinstance(rows,list) or not rows:continue\n            found={sid(x.get(\"href\")) for x in rows if isinstance(x,dict) and lang_en(x.get(\"lang\"))}-{\"\"}\n            if len(found)!=len(rows):continue\n            key=re.sub(r\"/offset-\\d+\",\"\",u.path)\n            g=groups.setdefault(key,{\"ids\":set(),\"totals\":set(),\"last\":False,\"events\":[],\"bad_count\":False,\"release_groups\":{},\"release_labels\":{},\"pagination_reports\":[]})\n            g[\"ids\"].update(found);g[\"last\"]|=not nxt;g[\"events\"].append(event);g[\"pagination_reports\"].append({\"event\":event,\"path\":u.path,\"has_next\":nxt,\"next_href\":d.get(\"next_href\")})\n            for row in rows:\n                if isinstance(row,dict) and isinstance(row.get(\"release\"),str) and row[\"release\"].strip().casefold() not in (\"\",\"unknown\",\"null\"):\n                    g[\"release_labels\"][sid(row.get(\"href\"))]=\" \".join(row[\"release\"].casefold().split())\n                if isinstance(row,dict) and isinstance(row.get(\"release_group\"),str) and row[\"release_group\"].strip().casefold() not in (\"\",\"unknown\",\"null\"):\n                    g[\"release_groups\"][sid(row.get(\"href\"))]=row[\"release_group\"].strip().casefold()\n            page_title=d.get(\"page_title\")\n            match=re.search(r\"\\bEnglish\\s*\\|\\s*(\\d+)\\s+subtitles?\\s*$\",page_title,re.I) if isinstance(page_title,str) else None\n            if type(total) is int and 0<total<=500 and match and int(match[1])==total and d.get(\"count_scope\")==\"filtered_results\" and d.get(\"count_label\")==page_title:g[\"totals\"].add(total)\n            else:g[\"bad_count\"]=True\n    count_matched=[g for g in groups.values() if not g[\"bad_count\"] and g[\"totals\"]=={len(g[\"ids\"])}]\n    def consistent_pages(g):\n        # Count equality alone does not resolve contradictory pagination.\n        # Require one terminal and a complete, acyclic observed next-link chain.\n        pages={}\n        for row in g[\"pagination_reports\"]:\n            path=row[\"path\"]; nxt=row[\"has_next\"]; href=row[\"next_href\"]\n            target=url(href) if href else None\n            if nxt and (not target or target.path==path):\n                return False\n            if not nxt and href:\n                return False\n            edge=target.path if target else None\n            if path in pages and pages[path]!=edge:\n                return False\n            pages[path]=edge\n        targets={x for x in pages.values() if x is not None}\n        if not targets.issubset(pages) or list(pages.values()).count(None)!=1:\n            return False\n        starts=set(pages)-targets\n        if len(starts)!=1:\n            return False\n        current=next(iter(starts)); seen=set()\n        while current is not None:\n            if current in seen:\n                return False\n            seen.add(current);current=pages[current]\n        return seen==set(pages)\n    complete=[g for g in count_matched if g[\"last\"] and consistent_pages(g)]\n    count_ok=len(count_matched)==1\n    list_ok=len(complete)==1\n    chosen=\"\";chosen_release=\"\";chosen_page=\"\";click_ok=False;selected_list_ok=False;compared_groups=0;compared_details=0;compared_labels=0;missing_group=0\n    chosen_details=[]; release_rows={}; compared_ids=set()\n    if len(clicks)==1:\n        chosen,event,chosen_page=clicks[0]\n        matching=[g for g in groups.values() if chosen in g[\"ids\"] and any(max(g[\"events\"])<x<event for x in details.get(chosen,[]))]\n        click_ok=len(matching)==1\n        if click_ok:\n            group=matching[0]\n            selected_list_ok=any(group is g for g in complete)\n            chosen_release=group[\"release_labels\"].get(chosen,\"\")\n            eligible={candidate for candidate,events in details.items() if candidate in group[\"ids\"] and any(max(group[\"events\"])<x<event for x in events)}\n            chosen_details=[detail_text[(chosen,x)] for x in details[chosen] if max(group[\"events\"])<x<event]\n            release_rows={candidate:{\"release\":label,\"group\":group[\"release_groups\"].get(candidate)} for candidate,label in group[\"release_labels\"].items()}\n            compared_ids=eligible\n            compared_details=len(eligible)\n            compared_groups=len({group[\"release_groups\"][candidate] for candidate in eligible if candidate in group[\"release_groups\"]})\n            compared_labels=len({group[\"release_labels\"][candidate] for candidate in eligible if candidate in group[\"release_labels\"]})\n            missing_group=len(eligible-set(group[\"release_groups\"]))\n    # Bind the one chosen English row to an observed detail and ordinary click.\n    # No exhaustive scan, total count, terminal page or unique search group required.\n    click_ok=False;chosen_release=\"\";chosen_details=[]\n    if len(clicks)==1:\n        chosen,event,chosen_page=clicks[0]\n        rows=[(e,label,en) for e,label,en in selected_rows.get(chosen,[]) if e<event]\n        labels={label for e,label,en in rows}\n        if (len(labels)==1 and not any(e<event for e in non_english.get(chosen,[]))\n                and not any(e<event for e in detail_conflicts.get(chosen,[]))):\n            detail_events=[x for x in details.get(chosen,[]) if x<event]\n            # Accept independently observed row and detail in either order.\n            # For blank row language require corroboration from the selected\n            # first-party detail, in addition to the English filtered page.\n            language_ok=any(en for e,label,en in rows) or any((chosen,x) in detail_english for x in detail_events)\n            chosen_details=[detail_text[(chosen,x)] for x in detail_events]\n            click_ok=bool(chosen_details and language_ok)\n            if click_ok:chosen_release=next(iter(labels))\n    ids={sid(x) for x in artifacts[0].get(\"candidate_refs\",[])}-{\"\"} if len(artifacts)==1 and artifacts[0].get(\"copied_to_job\") is True else set()\n    download_ok=bool(click_ok and ids=={chosen})\n    return {\"accepted\":download_ok,\"reason\":\"SELECTED_ENGLISH_AND_DOWNLOAD_BOUND\" if download_ok else \"DOWNLOAD_UNVERIFIED\" if click_ok else \"SELECTED_CANDIDATE_UNBOUND\",\"chosen_candidate\":chosen,\"chosen_release\":chosen_release,\"chosen_page\":chosen_page,\"selected_list_verified\":selected_list_ok,\"english_list_verified\":list_ok,\"scoped_count_matches_unique_rows\":count_ok,\"pagination_terminal_verified\":list_ok,\"english_candidates\":len(complete[0][\"ids\"]) if list_ok else 0,\"english_rows_observed\":len(next(iter(groups.values()))[\"ids\"]) if len(groups)==1 else 0,\"ordinary_click_bound\":click_ok,\"download_verified\":download_ok,\"detail_candidates\":len(details),\"distinct_release_groups_compared\":compared_groups,\"candidate_details_compared_before_click\":compared_details,\"distinct_observed_release_labels_compared\":compared_labels,\"compared_candidates_missing_group\":missing_group,\"release_compatibility_verified\":False,\"chosen_detail_texts\":chosen_details,\"release_rows\":release_rows,\"compared_candidate_ids\":sorted(compared_ids)}\n"
    ns={"re":re,"json":json,"urllib":urllib,"os_hosts":{"www.opensubtitles.org","opensubtitles.org"}}
    exec(compile(code_src,"<reviewed-filter-gate>","exec"),ns)
    state={}
    def trace(frame,event,arg):
        if event=="return" and frame.f_code.co_name=="filter_gate":state.update(frame.f_locals)
        return trace
    sys.settrace(trace)
    try:g=ns["filter_gate"](e["outcomes"],a)
    finally:sys.settrace(None)
    clicks=state.get("clicks",[])
    refs=state.get("ids",set())
    cid=next(iter(refs)) if len(refs)==1 else ""
    rows=state.get("selected_rows",{}).get(cid,[])
    details=state.get("details",{}).get(cid,[])
    labels={row[1] for row in rows}
    selected_click=[x for x in clicks if x[0]==cid]
    en=any(row[2] for row in rows) or any((cid,x) in state.get("detail_english",set()) for x in details)
    conflict=bool(state.get("non_english",{}).get(cid) or state.get("detail_conflicts",{}).get(cid))
    # No raw URL, ID, release, text, or paths exported.
    summary={"blob_ok":blob_ok,"verifier_match":vm,"producer_match":pm,"gate_reason":g["reason"],"clicks":len(clicks),"artifact_refs":len(refs),"selected_clicks":len(selected_click),"rows":len(rows),"labels":len(labels),"details":len(details),"english":int(en),"conflict":int(conflict)}
    (run/"evidence-summary.json").write_text(json.dumps(summary),encoding="utf-8")
    return "E3_EV_A"+str(blob_ok)+"_V"+str(vm)+"_P"+str(pm)+"_C"+str(len(clicks))+"_F"+str(len(refs))+"_K"+str(len(selected_click))+"_R"+str(len(rows))+"_L"+str(len(labels))+"_D"+str(len(details))+"_E"+str(int(en))+"_X"+str(int(conflict))
try:print(main())
except Exception:print("E3_P2_READ_LOCAL_ERROR")
'@
$f=Join-Path $run 'read.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
