Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$owner=Join-Path $base 'OwnerBridge'
$cache=Join-Path $base 'subtitle-trials'
$p2=Join-Path $base 'P2\auto-lean120-state'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,hashlib,os,time,importlib.util,subprocess,xml.etree.ElementTree as ET
from dataclasses import replace
root,cache,state=map(pathlib.Path,sys.argv[1:])
sys.path[:0]=[str(root/"app"/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
def emit(k,v): print("SDH_"+k+"="+str(v))
def fail_provider(*a,**k): raise AssertionError("NO_PROVIDER")
def main():
    # Read-only observation of active Owner and staged exact candidate.
    snap_path=pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub/OwnerBridge/Diagnostics/owner-snapshot.json"
    snap=json.loads(snap_path.read_bytes())
    emit("SNAPSHOT_AGE_SEC",max(0,int(time.time()-snap["snapshot_utc_epoch"])))
    emit("SNAPSHOT_READY",snap.get("status")=="READY_FRESH")
    emit("P2_INFLIGHT",snap["p2"]["inflight_count"])
    emit("P2_PENDING",snap["p2"]["pending_events"])
    emit("P3_STATE",snap["p3_state"])
    emit("ACTIVE_LOCKS",sum(1 for p in state.glob("*/active.lock")))
    def blob(p):
        b=p.read_bytes().replace(b"\r\n",b"\n")
        return hashlib.sha1(b"blob "+str(len(b)).encode()+b"\0"+b).hexdigest()
    installed=root/"app/poc/p2-sub-discovery/owner_embedded_smart_seek.py"
    candidate_hash="45739607e3ece1ecee7f687f4a1ef5e2af3b792c"
    installed_match=blob(installed)==candidate_hash
    emit("CLEAN_INSTALLED",installed_match)
    if not installed_match:
        candidates=[p for p in (root/"staged-releases").glob("pr317-*/owner_embedded_smart_seek.py") if p.is_file() and not p.is_symlink() and blob(p)==candidate_hash]
        if not candidates: raise ValueError("STAGED_CANDIDATE_MISSING")
        # Load verified candidate in this isolated diagnostic process only.
        # No write to app, no Owner restart, no provider.
        spec=importlib.util.spec_from_file_location("owner_embedded_smart_seek",candidates[-1])
        module=importlib.util.module_from_spec(spec)
        sys.modules[spec.name]=module
        spec.loader.exec_module(module)
    emit("EXACT_CANDIDATE_PROJECTION",True)
    from owner_session_bridge import _authorized_selection
    from owner_selected_file_resolver import history_key
    from owner_embedded_smart_seek import load_manual_capture,aggregate_segments,clean_embedded_display,read_segments
    from owner_torrserver_readonly import OwnerLocalTorrServer,OwnerTorrServerReader
    from automatic_lean120_worker import AutomaticLean120Worker
    from lean120_api import load_profile
    from cue_pipeline import parse_cues
    from progressive_handoff import SubtitleRevision
    from revision_delivery import sign_revision
    from voiceover_revision import plan_voiceover
    health=json.loads((root/"agent-health.json").read_bytes())
    emit("OWNER_READY",health["state"]=="READY")
    events=[]
    for p in (root/"inbox").glob("event-*"):
        if p.suffix not in (".json",".done",".review",".blocked",".reset") or p.is_symlink(): continue
        try:
            e=json.loads(p.read_bytes()); fp=e["source_fingerprint"]
            if not fp.startswith("15aba3192cb3") or "mutiny" not in e["selected_video_filename"].casefold(): continue
            a=_authorized_selection(e["authorized_selection"],fp,e["tv_session_id"])
            if a.get("source_mode")=="embedded": events.append((p.stat().st_ctime,e,a))
        except (KeyError,ValueError,OSError,TypeError): continue
    if not events or len({x[1]["source_fingerprint"] for x in events})!=1: raise ValueError("EVENT_IDENTITY")
    _,e,a=max(events,key=lambda x:x[0])
    fp=e["source_fingerprint"]; scope=history_key(cache,fp)
    emit("EXACT_MUTINY",True); emit("RESET_GENERATION",scope!=fp)
    pol=json.loads((root/"p3-p4-policy.json").read_bytes())
    selected=OwnerTorrServerReader(OwnerLocalTorrServer(pol["profile_id"],pol["torrserver_port"]))(a["server_id"],a["torrent_hash"],a["file_index"])
    if selected.path.rsplit("/",1)[-1]!=e["selected_video_filename"]: raise ValueError("FILE_MISMATCH")
    saved=load_manual_capture(cache,scope,selected.length)
    if saved is None: raise ValueError("CAPTURE_MISSING")
    emit("CAPTURE_CUES",len(saved.cues)); emit("TRACK",saved.index.track)
    worker=AutomaticLean120Worker(state_root=state,profile=load_profile(root/"app"/"poc"/"p2-aisub"/"translator_profile.json"),glossary={},runner=fail_provider,first_window_cues=20,preserve_hydrogen_jobs=True)
    segs=read_segments(cache,saved,worker)
    files=[p for s in segs for p in (state/s.job).glob("batch-*.json")]
    before={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in files}
    raw=aggregate_segments(cache,saved,worker)
    if raw is None: raise ValueError("RAW_NOT_READY")
    r1=clean_embedded_display(saved,raw)
    if r1 is None: raise ValueError("R1_NOT_READY")
    import owner_embedded_smart_seek as sdh_module
    # Exact candidate projection injected into THIS isolated process only.
    # No installed code, files, checkpoint or Owner process modification.
    candidate_projection = "_SDH_EN = re.compile(\n    r\"(?:(?:distant |loud |soft |faint |dramatic |tense |ominous |\"\n    r\"upbeat |gentle |background |suspenseful |indistinct )*\"\n    r\"(?:music(?: plays| continues| stops| fades(?: out| in)?)?|\"\n    r\"gunfire|gunshots?|explosions?|footsteps?|thunder|applause|\"\n    r\"cheering|clapping|screaming|whispering|inaudible|\"\n    r\"(?:engine|motor|vehicle|car|truck)s? (?:revving|revs|roaring|roars|\"\n    r\"starts?|stops?|rumbling|rumbles|idling|humming)|\"\n    r\"(?:door|phone|bell|alarm|siren)s? (?:closes?|closing|opens?|opening|\"\n    r\"slams?|slamming|rings?|ringing|sounds?|blaring|beeps?|beeping)|\"\n    r\"(?:laugh(?:s|ing|ter)?|chuckl(?:es|ing)|sigh(?:s|ing)?|gasp(?:s|ing)?|\"\n    r\"grunt(?:s|ing)?|groan(?:s|ing)?|cough(?:s|ing)?|pant(?:s|ing)?|\"\n    r\"breath(?:ing|es)|sniff(?:s|ing)?|sob(?:s|bing)?)))\", re.I)\n\n\n# Additional SDH grammar: anchored sound/event descriptions, not arbitrary\n# bracketed words or a substring of spoken dialogue.\n_SDH_EN_EXTRA = re.compile(\n    r\"(?:\"\n    r\"(?:[\\w'-]+ ){0,4}(?:music|score|song|soundtrack|theme|beat|melody)\"\n    r\"(?: (?:intensifies|swells|builds|rises|begins|resumes|ends|\"\n    r\"fades(?: in| out)?|continues|plays|stops|pulses|changes))?\"\n    r\"|(?:[\\w'-]+ ){0,4}(?:clanging|clattering|rattling|creaking|squeaking|\"\n    r\"scraping|crunching|crashing|thudding|thumping|banging|knocking|\"\n    r\"whirring|buzzing|hissing|clicking|ticking|beeping|ringing|rumbling|\"\n    r\"roaring|revving|screeching|squealing|whistling|whooshing|\"\n    r\"rustling|splashes|splashing|dripping|crackling|shattering|\"\n    r\"grunting|groaning|gasping|panting|sighing|laughing|chuckling|\"\n    r\"coughing|sobbing|sniffling|breathing|screaming|crying|\"\n    r\"chattering|murmuring|muttering|whimpering|cheering|clapping|\"\n    r\"barking|growling|howling|chirping|cawing|\"\n    r\"footsteps|gunfire|gunshots?|explosions?|applause)\"\n    r\"(?: (?:loudly|softly|heavily|rapidly|slowly|quietly|faintly|\"\n    r\"nearby|indistinctly|in the distance|continues|stops))?\"\n    r\"|(?:[\\w'-]+ ){0,3}(?:speaking|talking|shouting|yelling|whispering)\"\n    r\" (?:indistinctly|inaudibly|unintelligibly|in background|\"\n    r\"in the background|over (?:the )?(?:radio|phone))\"\n    r\"|(?:indistinct|unintelligible|inaudible|muffled|distant)\"\n    r\" (?:speech|voices?|conversation|chatter|talking|dialogue|shouting)\"\n    r\")\", re.I)\n\n# Generalized event grammar is limited to square SDH brackets. Ordinary\n# parenthetical dialogue remains governed by the original conservative list.\ndef _sound_note(match):\n    note = \" \".join((match.group(1) or match.group(2)).split()).rstrip(\".!,\")\n    if _SDH_EN.fullmatch(note) is not None:\n        return True\n    if match.group(1) is None:\n        return False\n    # A subject + dialogue clause must not be treated as a stage direction.\n    if re.search(r\"\\b(?:i|you|we|he|she|they|it|my|your|our|\"\n                 r\"not|never|don't|can't|won't|isn't|wasn't)\\b\", note, re.I):\n        return False\n    return _SDH_EN_EXTRA.fullmatch(note) is not None\n\n_SDH_VI = re.compile(\n    r\"^(?:tiếng(?:\\s+.+)?|âm thanh(?:\\s+.+)?|nhạc(?:\\s+.+)?|\"\n    r\"(?:nhạc nền|bản nhạc|động cơ|máy móc|kim loại|còi|chuông)\"\n    r\"(?:\\s+.+)?|(?:cả hai|mọi người|người đàn ông|người phụ nữ|\"\n    r\"ai đó|đám đông)\\s+(?:rên|thở|cười|ho|khóc|hét|nói không rõ|\"\n    r\"nói lí nhí|lẩm bẩm)(?:\\s+.+)?|\"\n    r\"(?:rồ ga|thở dốc|thở dài|thở hổn hển|cười khúc khích|\"\n    r\"cười lớn|cười|ho|khóc|rên|hét|vỗ tay|không nghe rõ|\"\n    r\"nói không rõ|nói lí nhí|lẩm bẩm|lạch cạch|leng keng|\"\n    r\"rầm rầm|ầm ầm|rì rầm|xì xào|rít lên|gầm rú)\"\n    r\"(?:\\s+(?:lớn|nhẹ|khẽ|to|liên tục|từ xa|ở xa|không rõ))?)$\",\n    re.I)\n_ANNOTATION = re.compile(r\"\\[([^\\[\\]\\n]+)\\]|\\(([^()\\n]+)\\)\")\n_STYLE = re.compile(r\"</?(?:i|b|u)\\s*>\", re.I)\n\n\ndef _vi_sound_note(match):\n    note = \" \".join(_STYLE.sub(\"\", match.group(1) or match.group(2)).split())\n    return _SDH_VI.fullmatch(note.rstrip(\".!,\")) is not None\n\n\ndef _sdh_projection_text(source, translated):\n    \"\"\"Project paired EN/VI cues; never rewrite the stored translation.\"\"\"\n    source = _STYLE.sub(\"\", source)\n    annotations = list(_ANNOTATION.finditer(source))\n    notes = [m for m in annotations if _sound_note(m)]\n    if not notes:\n        return translated\n    def en_note(m):\n        return \"\" if _sound_note(m) else m.group()\n    if not _ANNOTATION.sub(en_note, source).strip():\n        return None\n    targets = list(_ANNOTATION.finditer(translated))\n    remove = set()\n    if len(targets) == len(annotations):\n        remove.update(t.start() for a, t in zip(annotations, targets)\n                      if _sound_note(a) and _vi_sound_note(t))\n    elif len(notes) == len(annotations):\n        # Translation may split one sound annotation into several, or omit\n        # some of them. All EN annotations are known SDH; remove only\n        # independently recognizable VI sound descriptions.\n        remove.update(t.start() for t in targets if _vi_sound_note(t))\n    clean = _ANNOTATION.sub(lambda m: \"\" if m.start() in remove else m.group(), translated)\n    clean = \"\\n\".join(line.strip() for line in clean.splitlines()\n                      if _STYLE.sub(\"\", line).strip())\n    # Never erase a mixed cue if the translation did not retain dialogue.\n    return clean if _STYLE.sub(\"\", clean).strip() else translated"
    if hashlib.sha256(candidate_projection.encode("utf-8")).hexdigest() != "d569e0a59aba262fd28ba32978931e6c6d69b4310dc5983ebb18fbfdecaf458a":
        raise ValueError("R2_PROJECTION_HASH_DRIFT")
    exec(compile(candidate_projection,"<verified-r2-projection>","exec"), vars(sdh_module))
    clean=clean_embedded_display(saved,raw)
    if clean is None: raise ValueError("CLEAN_NOT_READY")
    emit("R2_PROJECTION_EXACT",True)
    emit("R1_VISIBLE",len(r1.ordinals))
    emit("R2_VISIBLE",len(clean.ordinals))
    emit("R2_EXTRA_REMOVED",len(set(r1.ordinals)-set(clean.ordinals)))
    r1_by=dict(zip(r1.ordinals,parse_cues(r1.payload,"srt")))
    r2_by=dict(zip(clean.ordinals,parse_cues(clean.payload,"srt")))
    emit("R2_EXTRA_MIXED_CLEANED",sum(r1_by[o].text!=c.text for o,c in r2_by.items() if o in r1_by))
    emit("R2_NO_REINTRODUCED",not (set(clean.ordinals)-set(r1.ordinals)))
    original=dict(zip(raw.ordinals,parse_cues(raw.payload,"srt")))
    display=dict(zip(clean.ordinals,parse_cues(clean.payload,"srt")))
    removed=set(original)-set(display)
    emit("COMMITTED_CUES",len(original)); emit("VISIBLE_CUES",len(display))
    emit("REMOVED_CUES",len(removed))
    emit("MIXED_CUES_CLEANED",sum(original[o].text!=c.text for o,c in display.items()))
    emit("TIMESTAMPS_UNCHANGED",all((original[o].start_ms,original[o].end_ms)==(c.start_ms,c.end_ms) for o,c in display.items()))
    near={o for o,c in original.items() if c.start_ms<=58000<=c.end_ms}
    emit("RAW_CUES_AT_58S",len(near)); emit("REMOVED_CUES_AT_58S",len(near & removed))
    emit("CHECKPOINT_HASHES_UNCHANGED",before=={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in files})
    emit("CHECKPOINT_FILES",len(files))
    # Exercise actual signed offer validation and narration planner, offline.
    cues=list(display.values()); n=len(cues)
    rev=SubtitleRevision(n,"a"*64,"media."+"b"*64,"srt",n,clean.indexed_count,cues[-1].end_ms,clean.sha256,clean.payload,coverage="embedded_index",embedded_ordinals=clean.ordinals,embedded_voice_runs=clean.voice_runs)
    sign_revision(rev,"c"*32,b"d"*32)
    emit("P4_SIGNED_OFFER_VALID",True)
    # No synthesis: only structural check of cleaned ordinal runs.
    emit("VOICE_RUNS_EXCLUDE_REMOVED",not any(o in removed for run in clean.voice_runs for o in run))
    emit("NO_PROVIDER_CALL",True)
    source_doc={"fingerprint":saved.index.source_fingerprint,"size":saved.index.file_size,"track":saved.index.track,"index":saved.index.sha256}
    def source_id(schema):
        return hashlib.sha256(json.dumps(dict(source_doc,schema=schema),sort_keys=True,separators=(",",":")).encode("ascii")).hexdigest()
    old_id=source_id("TTV-P4-EMBEDDED-INDEX-V1")
    r1_id=source_id("TTV-P4-EMBEDDED-INDEX-SDH-CLEAN-V1")
    new_id=source_id("TTV-P4-EMBEDDED-INDEX-SDH-CLEAN-V2")
    for key in ("activate_ok","activate_rejected","revision_ready","revision_empty","revision_hold","last_delivery","status"):
        value=snap.get("p4",{}).get(key,"UNKNOWN")
        if re.fullmatch("[A-Z0-9_]+",str(value)): emit("P4_"+key.upper(),value)
    found={o:text for o,_,_,text in saved.cues}
    emit("REMAINING_BRACKET_CUES",sum(bool(re.search(r"\[[^\]\n]+\]|\([^)\n]+\)",c.text)) for c in display.values()))
    emit("REMAINING_BRACKET_ONLY_SOURCE",sum(bool(re.fullmatch(r"\s*(?:\[[^\]\n]+\]|\([^)\n]+\))\s*",found[o])) for o in display))

    # Count only fixed categories. Never export subtitle text or speaker names.
    remaining=[]
    for o,c in display.items():
        source=sdh_module._STYLE.sub("",found[o])
        matches=list(sdh_module._ANNOTATION.finditer(source))
        if not matches: continue
        for match in matches:
            if sdh_module._sound_note(match): continue
            note=" ".join((match.group(1) or match.group(2)).split()).rstrip(".!,")
            only=not sdh_module._ANNOTATION.sub("",source).strip()
            remaining.append((note,match.group(1) is not None,only))
    emit("UNMATCHED_NOTES",len(remaining))
    emit("UNMATCHED_SQUARE",sum(x[1] for x in remaining))
    emit("UNMATCHED_PAREN",sum(not x[1] for x in remaining))
    emit("UNMATCHED_ONLY",sum(x[2] for x in remaining))
    emit("UNMATCHED_PAREN_EXTRA_GRAMMAR",sum(not x[1] and bool(sdh_module._SDH_EN_EXTRA.fullmatch(x[0])) for x in remaining))
    buckets={
        "MUSIC":r"\b(?:music|score|song|theme|melody|beat|instrumental|orchestral|soundtrack|choir|singing)\b",
        "SPEECH":r"\b(?:speaks?|speaking|talks?|talking|shouts?|shouting|yells?|yelling|whispers?|whispering|mumbles?|mumbling|voices?|speech|chatter|conversation|radio)\b",
        "BODY":r"\b(?:grunts?|grunting|groans?|groaning|gasps?|gasping|pants?|panting|sighs?|sighing|laughs?|laughing|laughter|chuckles?|chuckling|coughs?|coughing|breathes?|breathing|screams?|screaming|cries|crying|sniffs?|sniffing|sobs?|sobbing|exhales?|exhaling|inhales?|inhaling|winces?|wincing|moans?|moaning|gulps?|gulping|straining|effort)\b",
        "VEHICLE":r"\b(?:engine|motor|vehicle|car|truck|ship|boat|helicopter|aircraft|tires?|brakes?|horn|accelerates?|revving|revs?|rumble|rumbling|roar|roaring)\b",
        "IMPACT":r"\b(?:gunfire|shots?|gunshots?|explosions?|exploding|bangs?|banging|slams?|slamming|clangs?|clanging|clattering|rattle|rattling|metal|crash|crashes|crashing|thud|thuds|thudding|thump|thumps|thumping|impact|shatters?|shattering|clinks?|clinking)\b",
        "MACHINE":r"\b(?:beep|beeps|beeping|buzz|buzzes|buzzing|whir|whirs|whirring|hiss|hisses|hissing|click|clicks|clicking|static|alarm|siren|ring|rings|ringing|crackling|ringtones?|phone|cellphone|telephone|monitor|electronic|mechanical|machine|machinery)\b",
        "ENVIRONMENT":r"\b(?:water|waves?|wind|rain|thunder|storm|birds?|dogs?|footsteps?|steps?|doors?|knocks?|knocking|crowd|people|background|ambient|rustles?|rustling|crinkles?|crinkling|creaks?|creaking|splashes?|splashing|drips?|dripping|squeaks?|squeaking|screeches?|screeching)\b",
        "SOUND":r"\b(?:sound|sounds|noise|noises|silence|audible|inaudible|indistinct|muffled|unintelligible|distant)\b",
        "PRONOUN":r"\b(?:i|you|we|he|she|they|it|my|your|our|not|never|don't|can't|won't|isn't|wasn't)\b",
        "SPEAKER_LABEL":r"^[\w -]{1,35}:",
        "FOREIGN_LANGUAGE":r"\b(?:speaking|speaks|in) (?:english|french|spanish|russian|arabic|mandarin|chinese|german|hindi|italian|japanese|korean|portuguese|foreign language)\b",
    }
    hit=set()
    for name,pattern in buckets.items():
        matched={i for i,(note,square,only) in enumerate(remaining) if re.search(pattern,note,re.I)}
        emit("UNMATCHED_"+name,len(matched))
        if name not in ("PRONOUN","SPEAKER_LABEL"): hit.update(matched)
    emit("UNMATCHED_NO_GENERIC_CATEGORY",len(remaining)-len(hit))
    adb=pathlib.Path(r"C:\TOOL\Android-SDK\platform-tools\adb.exe")
    def call(*args):
        p=subprocess.run([str(adb),*args],capture_output=True,timeout=8)
        if p.returncode: raise ValueError("ADB_READ_FAILED")
        return p.stdout
    try:
        rows=re.findall(rb"(?m)^(\S+)\s+device(?:\s|$)",call("devices"))
        if len(rows)!=1: raise ValueError("TV_DEVICE_UNBOUND")
        serial=rows[0].decode("ascii")
        def tv(*args): return call("-s",serial,*args)
        if tv("shell","getprop","ro.product.model").strip()!=b"MiTV-ASTR0": raise ValueError("TV_IDENTITY")
        pkg="com.spacesarmat.omp.test"
        pid=tv("shell","pidof",pkg).strip().decode("ascii")
        if not re.fullmatch(r"\d+",pid): raise ValueError("TV_APP_NOT_RUNNING")
        emit("TV_DEVICE_MATCH",True)
        try:
            data=tv("exec-out","run-as",pkg,"cat","shared_prefs/p1-production-subtitles.xml")
            if len(data)>262144: raise ValueError("PREFS_OVERSIZE")
            prefs={x.get("name"):x.text for x in ET.fromstring(data)}
            keys=[k[9:] for k,v in prefs.items() if k and k.startswith("embedded.") and v in (old_id,r1_id,new_id)]
            emit("TV_EXACT_MUTINY_SAVED_MATCHES",len(keys))
            for key in keys:
                src=prefs.get("embedded."+key)
                digest=prefs.get("sha."+key,"")
                emit("TV_SAVED_SOURCE","OLD_RAW" if src==old_id else "SDH_R1" if src==r1_id else "SDH_R2")
                emit("TV_SAVED_PAYLOAD","RAW_FULL" if digest==raw.sha256 else "CLEAN_FULL" if digest==clean.sha256 else "OTHER_REVISION")
                emit("TV_SAVED_CHOICE",prefs.get("selection."+key,"UNKNOWN") if prefs.get("selection."+key) in ("ON","OFF","OTHER") else "UNKNOWN")
        except Exception: emit("TV_SAVED_PREFS","READ_UNAVAILABLE")
        log=tv("logcat","-d","-v","epoch","-t","4000","--pid="+pid,"-s","TorrentTV-Vietsub:I").decode("utf-8","replace")
        events=[]
        for line in log.splitlines():
            m=re.search(r"\b(P4_TV_SESSION_ACCEPTED|P4_TV_OFFER_RECEIVED_UNVERIFIED|P4_TV_OVERLAY_INSTALLED|P4_TV_SAVED_OVERLAY_RESTORED|P4_TV_ACTIVATE_NOT_READY)\s*$",line)
            if m: events.append(m[1])
        for code in ("SESSION_ACCEPTED","OFFER_RECEIVED_UNVERIFIED","OVERLAY_INSTALLED","SAVED_OVERLAY_RESTORED","ACTIVATE_NOT_READY"):
            emit("TV_"+code,events.count("P4_TV_"+code))
        emit("TV_LAST_EVENT",events[-1] if events else "NONE")

    except Exception as exc:
        emit("TV_READ","UNAVAILABLE_"+type(exc).__name__)

try: main()
except Exception as e: emit("AUDIT_ERROR",type(e).__name__+"_"+(str(e) if re.fullmatch("[A-Z_0-9]{1,90}",str(e)) else "UNCLASSIFIED"))
'@
$lines=@(& py -3 -I -B -c $code $owner $cache $p2 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'SDH_AUDIT_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
