# PR264: one G1 module; preserve the exact completed historical claim until new Owner reconciles it.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sourceCommit='f43f5443c5950e8a91e549b1b35ad933b2ce4967'
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$installed=Join-Path $owner 'app\poc'
$entryRoot=Join-Path $installed 'p2-sub-discovery'
$stateRoot=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\P2\auto-lean120-state'
$taskName='TorrentTV-Vietsub-OwnerAgent'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '^[0-9a-f]{32}$'){throw 'G1_RCA_REQUEST_INVALID'}
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$stage=$null;$backup=$null;$stopped=$false;$touched=$false;$oldPid=0L
$phase='PREFLIGHT';$code='UNKNOWN';$count=0;$newPid=0L
$recipe=@'
[{"path":"p2-sub-discovery/agy_v13_native_producer.py","old":"d8ee7b80bd3ebc6fadacbf2ffb8d83a9c9e577f6","sha":"322183d5c6a94468eadcfaea425bda100d9ef4ef","source":"\"\"\"Native V13.1 producer, adapted from BT26 f42af2a2 (no fixture IDs).\nNo startup effects: constructed only for the explicit Owner native candidate.\nOne dedicated existing Chrome 9555 profile, one AGY call, no fallback.\n\"\"\"\nfrom __future__ import annotations\n\nfrom dataclasses import asdict\nfrom fractions import Fraction\nimport hashlib\nimport json\nimport os\nfrom pathlib import Path\nimport re\nimport shutil\nimport sqlite3\nfrom contextlib import closing\nimport subprocess\nfrom threading import Lock\nimport time\nimport uuid\nfrom urllib.parse import urlsplit\nfrom urllib.request import build_opener, ProxyHandler\n\nfrom agy_opensubtitles_acquisition import AgyEnglishUnavailable\nfrom agy_v13_browser_evidence import (\n    BrowserEvidence, BrowserRequest, MAX_DOWNLOAD_BYTES, _valid_probe,\n    verify_evidence, VERIFICATION_REVISION,\n)\nfrom matcher import Media\nfrom owner_selected_file_resolver import _one_basename\nfrom owner_torrserver_readonly import OwnerTorrServerReadError\nfrom owner_torrserver_ffp_tracks import TorrServerProbeBlocked, _read_local_ffp\nfrom translator_gateway import preflight_antigravity, _validated_antigravity_alias\nfrom agy_owner_warm_session import WarmSessionError\nfrom owner_g2_support import (\n    run_observed_cli, close_completed_browser,\n    _ensure_browser_listener as _shared_ensure_browser_listener,\n    _session_settings as _shared_session_settings,\n)\n\nSITE = {\"opensubtitles.org\", \"www.opensubtitles.org\"}\nTOOLS = (\"list_pages\", \"select_page\", \"navigate_page\", \"take_snapshot\",\n         \"click\", \"fill\", \"press_key\", \"wait_for\", \"evaluate_script\")\nMAX_JSON = 16 * 1024 * 1024\n\n\nclass NativeNoCall(AgyEnglishUnavailable):\n    \"\"\"Only a proven pre-provider failure may be retried by Owner.\"\"\"\n\n\nclass NativeTerminalNoSource(AgyEnglishUnavailable):\n    \"\"\"Known finished CLI and proven absence of a download-capable action.\"\"\"\n\n\nclass NativeTerminalAccessBlocked(AgyEnglishUnavailable):\n    \"\"\"Completed access denial with independently reconciled no-download effect.\"\"\"\n\n\ndef _hold(code):\n    raise AgyEnglishUnavailable(\"AGY_EN_NATIVE_\" + code)\n\n\ndef _json(path, limit=MAX_JSON):\n    if path.is_symlink() or not path.is_file() or not 0 < path.stat().st_size <= limit:\n        _hold(\"PRIVATE_RECORD_INVALID\")\n    return json.loads(path.read_text(encoding=\"utf-8-sig\"))\n\n\ndef _write(path, obj):\n    tmp = path.with_suffix(path.suffix + \".tmp\")\n    with tmp.open(\"x\", encoding=\"utf-8\") as f:\n        json.dump(obj, f, ensure_ascii=True, separators=(\",\", \":\"))\n        f.flush()\n        os.fsync(f.fileno())\n    os.replace(tmp, path)\n\n\ndef _job(root, media):\n    key = hashlib.sha256(\"\\0\".join((\n        media.server_profile_id, media.torrent_hash.lower(),\n        str(media.file_index))).encode()).hexdigest()\n    return root / \".native-v13\" / key\n\n\ndef _digest(data):\n    return hashlib.sha256(data).hexdigest()\n\n\ndef _receipt(media, asset):\n    return {\"filename\": media.filename, \"sha256\": asset.sha256,\n            \"cues\": asset.cues, \"verification_revision\": VERIFICATION_REVISION}\n\n\ndef _receipt_matches(row, media, asset):\n    if not isinstance(row, dict):\n        return False\n    # Accept old receipt shape only AFTER revalidating original bytes/evidence.\n    expected = _receipt(media, asset)\n    return (row == expected or\n            {k: v for k, v in row.items() if k != \"verification_revision\"} ==\n            {k: v for k, v in expected.items() if k != \"verification_revision\"})\n\n\ndef _retained_proof(run, media, *, observation=None):\n    evidence = _json(run / \"evidence.json\")\n    original = Media(**evidence[\"media\"])\n    # P4 may only have exact file coordinates, not the optional release hint.\n    if (original.key != media.key or original.filename != media.filename\n            or (media.torrent_title is not None and original.torrent_title != media.torrent_title)\n            or (media.movie_hash is not None and original.movie_hash != media.movie_hash)):\n        _hold(\"RETAINED_MEDIA_MISMATCH\")\n    artifact = run / \"download.bin\"\n    if artifact.is_symlink() or not artifact.is_file() or not 0 < artifact.stat().st_size <= MAX_DOWNLOAD_BYTES:\n        _hold(\"RETAINED_ARTIFACT_INVALID\")\n    proof = BrowserEvidence(original, evidence[\"duration\"], evidence[\"fps\"],\n        tuple(evidence[\"outcomes\"]), tuple(evidence[\"artifacts\"]), artifact.read_bytes(), True)\n    return proof, verify_evidence(BrowserRequest(original), proof, observation=observation)\n\n\ndef _retained_verified(run, media):\n    proof, asset = _retained_proof(run, media)\n    if not _receipt_matches(_json(run / \"verified.json\", 4096), proof.media, asset):\n        _hold(\"RETAINED_RECEIPT_MISMATCH\")\n    return proof, asset\n\n\ndef recover_comparison_rejected(run, media):\n    \"\"\"Owner maintenance: revalidate completed, retained release-policy rejection.\n\n    No browser/provider call; preserve terminal evidence and original ZIP.\n    Caller must stop Owner and bind the exact event/media before requeue.\n    \"\"\"\n    if run.is_symlink() or run.parent.is_symlink() or (run.parent / \"browser.pending\").exists():\n        _hold(\"BROWSER_BUSY_OR_UNKNOWN\")\n    terminal = _json(run / \"terminal.json\", 4096)\n    if (terminal.get(\"status\") != \"SOURCE_REJECTED\"\n            or terminal.get(\"reason\") not in {\"AGY_EN_RELEASE_COMPARISON_MISSING\",\n                                              \"AGY_EN_MEDIA_RELEASE_MISMATCH\",\n                                              \"AGY_EN_EXPLICIT_RUNTIME_CONFLICT\",\n                                              \"AGY_EN_ARTIFACT_OVERRUN\",\n                                              \"AGY_EN_LIST_COVERAGE_UNVERIFIED\",\n                                              \"AGY_EN_DOWNLOAD_BOUND_LIST_COVERAGE_HOLD\"}\n            or not (run / \"provider.started.json\").is_file()):\n        _hold(\"PRIOR_ATTEMPT_REVIEW_REQUIRED\")\n    observation = {}\n    proof, asset = _retained_proof(run, media, observation=observation)\n    receipt = run / \"verified.json\"\n    existing = receipt.exists()\n    if existing and not _receipt_matches(_json(receipt, 4096), proof.media, asset):\n        _hold(\"RETAINED_RECEIPT_MISMATCH\")\n    evidence = _json(run / \"evidence.json\")\n    evidence[\"timeline_observation\"] = observation\n    _write(run / \"evidence.json\", evidence)\n    if not existing:\n        _write(receipt, _receipt(proof.media, asset))\n    return asset\n\n\ndef native_cache_verified(root, media, sha, cues):\n    \"\"\"A V13 receipt or a previously independently staged exact EN source.\"\"\"\n    try:\n        job = _job(root, media)\n        if root.is_symlink() or job.parent.is_symlink() or job.is_symlink():\n            return False\n        row = _json(job / \"verified.json\", 4096)\n        expected = {\"filename\": media.filename, \"sha256\": sha, \"cues\": cues,\n                    \"verification_revision\": VERIFICATION_REVISION}\n        if row == expected:\n            return True\n        if isinstance(row, dict) and all(row.get(k) == expected[k] for k in (\"filename\", \"sha256\", \"cues\")):\n            _, asset = _retained_verified(job, media)\n            return (asset.sha256, asset.cues) == (sha, cues)\n    except (OSError, ValueError, TypeError, KeyError, AgyEnglishUnavailable):\n        pass\n    from brain_english_inbox import acquire_brain_english\n    try:\n        staged = acquire_brain_english(media, root)\n        return staged.sha256 == sha and staged.cues == cues\n    except (OSError, ValueError):\n        return False\n\n\ndef measured_metadata(raw):\n    \"\"\"Use actual container duration and a single real video stream's FPS.\"\"\"\n    try:\n        doc = json.loads(raw)\n        tracks = [v for v in doc[\"streams\"] if v[\"codec_type\"] == \"video\"\n                  and not v.get(\"disposition\", {}).get(\"attached_pic\")]\n        if len(tracks) != 1:\n            _hold(\"VIDEO_PROBE_AMBIGUOUS\")\n        duration = float(doc[\"format\"][\"duration\"])\n        fps = float(Fraction(tracks[0][\"avg_frame_rate\"]))\n    except (TypeError, ValueError, KeyError, ZeroDivisionError, OverflowError):\n        _hold(\"VIDEO_PROBE_REQUIRED\")\n    if not _valid_probe(duration, fps):\n        _hold(\"VIDEO_PROBE_REQUIRED\")\n    return duration, fps\n\n\ndef _probe_local_stream(url):\n    \"\"\"BT24H bounded ffprobe on the already-authorized exact local /play URL.\n\n    Metadata only; no subtitle extraction, transcode, or provider. This read\n    may fetch torrent pieces, so it is only used inside the explicit native\n    Owner request after the verified /ffp metadata path fails.\n    \"\"\"\n    executable = shutil.which(\"ffprobe\")\n    if not executable:\n        _hold(\"FFPROBE_REQUIRED\")\n    env = {k: v for k, v in os.environ.items()\n           if k.lower() not in {\"http_proxy\", \"https_proxy\", \"all_proxy\", \"no_proxy\"}}\n    env[\"NO_PROXY\"] = \"127.0.0.1\"\n    try:\n        q = subprocess.run([executable, \"-v\", \"error\", \"-rw_timeout\", \"12000000\",\n            \"-protocol_whitelist\", \"http,tcp\", \"-show_entries\",\n            \"format=duration:stream=codec_type,avg_frame_rate:stream_disposition=attached_pic\",\n            \"-of\", \"json\", url], env=env, capture_output=True, timeout=45, check=False)\n    except (OSError, subprocess.TimeoutExpired):\n        _hold(\"FFPROBE_UNAVAILABLE\")\n    if q.returncode or not 0 < len(q.stdout) <= 65536:\n        _hold(\"FFPROBE_UNAVAILABLE\")\n    return q.stdout\n\n\ndef probe_selected(reader, media, transport=_read_local_ffp, stream_probe=_probe_local_stream):\n    \"\"\"Exact P3 identity, preferred /ffp, one local metadata fallback.\"\"\"\n    if (not re.fullmatch(r\"[0-9a-f]{40}|[0-9a-f]{64}\", media.torrent_hash)\n            or type(media.file_index) is not int or not 0 <= media.file_index < 4096):\n        _hold(\"MEDIA_ID_INVALID\")\n    record = reader(*media.key)\n    if (_one_basename(record.path) != media.filename\n            or record.id != media.file_index or record.length <= 0\n            or record.torrent_title != media.torrent_title):\n        _hold(\"MEDIA_CHANGED\")\n    port = reader.config.localhost_port\n    try:\n        result = measured_metadata(transport(\n            f\"http://127.0.0.1:{port}/ffp/{media.torrent_hash}/{media.file_index}\", 8.0))\n    except (TorrServerProbeBlocked, AgyEnglishUnavailable, OSError, TimeoutError):\n        # Recheck before reading a stream; no provider or alternative subtitle\n        # source is involved. Never probe a different hash/index.\n        if reader(*media.key) != record:\n            _hold(\"MEDIA_CHANGED\")\n        try:\n            result = measured_metadata(stream_probe(\n                f\"http://127.0.0.1:{port}/play/{media.torrent_hash}/{media.file_index}\"))\n        except (TorrServerProbeBlocked, AgyEnglishUnavailable, OSError, TimeoutError):\n            # The exact selected record is independently verified again below.\n            # Missing measurements are not a different movie or a sync proof.\n            result = (None, None)\n    if reader(*media.key) != record:\n        _hold(\"MEDIA_CHANGED\")\n    return result\n\n\ndef _load_settings(path):\n    return _json(path, 4194304) if path.exists() else {}\n\n\ndef _session_settings(run, home):\n    try:\n        return _shared_session_settings(run, home, browser_port=9555)\n    except WarmSessionError as exc:\n        _hold(str(exc).removeprefix(\"G2_NATIVE_\"))\n\n\ndef _ensure_browser_listener(ps, profile):\n    try:\n        return _shared_ensure_browser_listener(ps, profile, browser_port=9555)\n    except WarmSessionError as exc:\n        _hold(str(exc).removeprefix(\"G2_NATIVE_\"))\n\n\ndef _verify_browser(ps, profile):\n    _ensure_browser_listener(ps, profile)\n    opener = build_opener(ProxyHandler({}))\n    def local(path):\n        with opener.open(\"http://127.0.0.1:9555\" + path, timeout=3) as f:\n            return json.loads(f.read(65536))\n    version = local(\"/json/version\")\n    if (not str(version.get(\"Browser\", \"\")).startswith(\"Chrome/\")\n            or not str(version.get(\"webSocketDebuggerUrl\", \"\")).startswith(\"ws://127.0.0.1:9555/\")):\n        _hold(\"CDP_IDENTITY\")\n    tabs = [p for p in local(\"/json/list\") if p.get(\"type\") == \"page\"]\n    if len(tabs) != 1:\n        _hold(\"TASK_TAB_AMBIGUOUS\")\n    tab = tabs[0]\n    u = urlsplit(tab.get(\"url\", \"\"))\n    if u.scheme != \"https\" or u.hostname not in SITE or re.search(\n            r\"captcha|access denied|just a moment|making sure you.re not a bot\",\n            tab.get(\"title\", \"\") + \" \" + tab.get(\"url\", \"\"), re.I):\n        _hold(\"TASK_TAB_UNAVAILABLE\")\n    return u.hostname\n\n\ndef _observed_outcomes(stdout, host):\n    outcomes = []\n    names = set()\n    first = None\n    for i, line in enumerate(stdout.splitlines()):\n        try:\n            event = json.loads(line)\n        except ValueError:\n            continue\n        if not isinstance(event, dict):\n            continue\n        step = event.get(\"step_update\")\n        if not isinstance(step, dict) or step.get(\"tool_name\") != \"call_mcp_tool\":\n            continue\n        info = step.get(\"tool_info\", {})\n        params = info.get(\"parameters\", {})\n        name = params.get(\"ToolName\")\n        for key in (\"ServerName\", \"Server\", \"serverName\", \"server\"):\n            if isinstance(params.get(key), str):\n                names.add(params[key])\n        if name in TOOLS and (\"output\" in info or \"error\" in info):\n            row = {\"event\": i, \"tool\": name, \"output\": info.get(\"output\", \"\"),\n                   \"error\": info.get(\"error\")}\n            outcomes.append(row)\n            if name == \"list_pages\" and first is None:\n                first = row[\"output\"]\n    pages = re.findall(r\"(?m)^\\s*\\d+:\\s*(.+)$\", str(first or \"\"))\n    if (names != {\"ttv-browser\"} or len(pages) != 1\n            or not re.search(r\"https://\" + re.escape(host) + r\"(?:/|[)\\s]|$)\", pages[0], re.I)):\n        _hold(\"MCP_TAB_UNBOUND\")\n    if re.search(r\"making sure you.re not a bot|/\\.within\\.website/|anti.bot challenge|captcha\",\n                 \"\\n\".join(str(row[\"output\"]) for row in outcomes), re.I):\n        _hold(\"ACCESS_BLOCKED\")\n    return tuple(outcomes)\n\n\ndef _terminal_no_source(stdout, *, expected=\"NO_PLAUSIBLE_CANDIDATE\"):\n    \"\"\"Completed V13.1 trace without explicit download initiation.\n\n    This is necessary, not sufficient: the browser/download observations\n    in _finish_no_source independently decide whether to release the claim.\n    \"\"\"\n    terminal = []\n    seen = False\n    pending = {}\n    try:\n        for line in stdout.splitlines():\n            if not line.strip():\n                continue\n            event = json.loads(line)\n            if not isinstance(event, dict):\n                return False\n            if event.get(\"event\") == \"result\":\n                terminal.append(event.get(\"result\"))\n            step = event.get(\"step_update\")\n            if not isinstance(step, dict):\n                continue\n            name = step.get(\"tool_name\")\n            if not name:\n                continue\n            if terminal or name != \"call_mcp_tool\":\n                return False\n            info = step.get(\"tool_info\")\n            if not isinstance(info, dict):\n                return False\n            params = info.get(\"parameters\")\n            if not isinstance(params, dict) or params.get(\"ToolName\") not in TOOLS:\n                return False\n            tool = params[\"ToolName\"]\n            if not (\"output\" in info or \"error\" in info):\n                pending[tool] = pending.get(tool, 0) + 1\n                continue\n            if info.get(\"error\"):\n                return False\n            output = info.get(\"output\", \"\")\n            encoded = json.dumps(output) if not isinstance(output, str) else output\n            if re.search(r'\"clicked\"\\s*:\\s*true|\\bDOWNLOAD_INITIATED\\b', encoded, re.I):\n                return False\n            if pending.get(tool, 0):\n                pending[tool] -= 1\n            seen = True\n        if any(pending.values()) or len(terminal) != 1 or not isinstance(terminal[0], dict):\n            return False\n        result = terminal[0]\n        if result.get(\"status\") != \"SUCCESS\":\n            return False\n        payload = result.get(\"structured_output\")\n        if not isinstance(payload, dict):\n            response = result.get(\"response\")\n            payload = json.loads(response) if isinstance(response, str) else None\n        return seen and isinstance(payload, dict) and payload.get(\"status\") == expected\n    except (ValueError, TypeError, AttributeError):\n        return False\n\n\ndef _download_destination(profile):\n    prefs = _load_settings(profile / \"Default/Preferences\")\n    dest = Path(os.path.expandvars(prefs.get(\"download\", {}).get(\"default_directory\") or str(Path.home() / \"Downloads\")))\n    if not dest.is_absolute() or not dest.is_dir() or dest.is_symlink():\n        _hold(\"DOWNLOAD_DIR_UNVERIFIED\")\n    return dest\n\n\ndef _browser_identity():\n    \"\"\"Read the existing CDP identity only; never navigate/start it here.\"\"\"\n    opener = build_opener(ProxyHandler({}))\n    def local(path):\n        with opener.open(\"http://127.0.0.1:9555\" + path, timeout=3) as f:\n            return json.loads(f.read(65536))\n    version = local(\"/json/version\")\n    ws = version.get(\"webSocketDebuggerUrl\", \"\")\n    if not str(version.get(\"Browser\", \"\")).startswith(\"Chrome/\") or not ws.startswith(\"ws://127.0.0.1:9555/\"):\n        return None\n    tabs = [p for p in local(\"/json/list\") if p.get(\"type\") == \"page\"]\n    if len(tabs) != 1 or not tabs[0].get(\"id\"):\n        return None\n    url = urlsplit(tabs[0].get(\"url\", \"\"))\n    if url.scheme != \"https\" or url.hostname not in SITE:\n        return None\n    return ws, tabs[0][\"id\"]\n\n\ndef _download_observation(profile, dest):\n    \"\"\"Bounded read-only observation of the same browser, history and files.\n\n    Missing/locked History, active/unknown download rows, partial files,\n    changed destination or browser identity are uncertainty, never 'zero'.\n    Fingerprint actual records, including cancelled/interrupted downloads.\n    \"\"\"\n    try:\n        identity = _browser_identity()\n        if identity is None or _download_destination(profile).resolve() != dest.resolve():\n            return None\n        history = profile / \"Default/History\"\n        if history.is_symlink() or not history.is_file():\n            return None\n        with closing(sqlite3.connect(history.resolve().as_uri() + \"?mode=ro\", uri=True, timeout=3)) as con:\n            rows = con.execute(\"select id,state,start_time,received_bytes,total_bytes,target_path,current_path from downloads order by id limit 10001\").fetchall()\n        if len(rows)>10000 or any(row[1] not in (1,2,3) for row in rows):\n            return None\n        files = []\n        for i, path in enumerate(dest.iterdir()):\n            if i>=10000 or path.is_symlink() or path.suffix.lower() in (\".crdownload\", \".part\", \".tmp\", \".download\"):\n                return None\n            st = path.stat()\n            if path.is_file():\n                files.append((path.name, st.st_size, st.st_mtime_ns, st.st_ctime_ns))\n        if _browser_identity() != identity:\n            return None\n        return {\"browser\": _digest(repr(identity).encode()),\n                \"history\": _digest(repr(rows).encode()),\n                \"files\": _digest(repr(sorted(files)).encode())}\n    except (OSError, ValueError, TypeError, AttributeError, sqlite3.Error, AgyEnglishUnavailable):\n        return None\n\n\ndef _finish_no_source(stdout, profile, dest, before, run, *, observe=None, wait=None,\n                      expected=\"NO_PLAUSIBLE_CANDIDATE\"):\n    \"\"\"Reconcile the real search path, not just the model's final message.\n\n    Two unchanged post-CLI observations separated by a quiet interval are\n    bounded local evidence, not a guarantee about future asynchronous JS.\n    Any observed mutation/download/partial/unknown state retains the claim.\n    \"\"\"\n    if before is None or not _terminal_no_source(stdout, expected=expected):\n        return False\n    observe = observe or _download_observation\n    wait = wait or time.sleep\n    first = observe(profile, dest)\n    if first != before:\n        return False\n    wait(2)\n    second = observe(profile, dest)\n    if second != before:\n        return False\n    observation = {\"schema\": \"TTV-NATIVE-NO-SOURCE-V1\",\n        \"basis\": \"CLI_TERMINAL_AND_STABLE_BROWSER_HISTORY_DIRECTORY\",\n        \"before\": before, \"after\": [first, second], \"quiet_seconds\": 2}\n    if expected == \"ACCESS_BLOCKED\":\n        observation[\"terminal_status\"] = expected\n    _write(run / \"no-source-observation.json\", observation)\n    return True\n\n\ndef _download_refs(urls):\n    result = []\n    for url in urls:\n        u = urlsplit(str(url).strip(\"\\0\"))\n        if u.scheme == \"https\" and u.hostname in SITE | {\"dl.opensubtitles.org\"}:\n            result.append(u.path)\n    return list(dict.fromkeys(result))\n\n\ndef _fresh_downloads(profile, dest, before, wall):\n    \"\"\"Actual Chrome completion history or first-party Windows ADS, as BT26.\"\"\"\n    found = {}\n    history = profile / \"Default/History\"\n    if history.is_file():\n        try:\n            with closing(sqlite3.connect(history.resolve().as_uri() + \"?mode=ro\", uri=True, timeout=3)) as con:\n                cutoff = int((wall + 11644473600) * 1000000)\n                for row in con.execute(\"select id,target_path,state,received_bytes from downloads where start_time>=?\", (cutoff,)):\n                    if row[2] != 1 or row[3] <= 0:\n                        continue\n                    f = Path(row[1])\n                    if f.is_symlink() or f.parent.resolve() != dest.resolve():\n                        continue\n                    refs = _download_refs(x[0] for x in con.execute(\n                        \"select url from downloads_url_chains where id=? order by chain_index\", (row[0],)))\n                    if refs:\n                        found[f.resolve()] = (refs, \"ChromeHistory\")\n        except (OSError, sqlite3.Error):\n            pass\n    for f in dest.iterdir():\n        if f.suffix.lower() not in (\".zip\", \".srt\") or f.is_symlink() or not f.is_file():\n            continue\n        if f.resolve() in before or f.stat().st_mtime < wall - 1:\n            continue\n        if f.resolve() not in found:\n            try:\n                with open(str(f) + \":Zone.Identifier\", encoding=\"utf-8\", errors=\"replace\") as z:\n                    ads = dict(v.split(\"=\", 1) for v in z.read(8192).splitlines() if \"=\" in v)\n                refs = _download_refs([ads.get(\"HostUrl\", \"\")])\n                if refs:\n                    found[f.resolve()] = (refs, \"Zone.Identifier\")\n            except (OSError, ValueError):\n                pass\n    fresh = []\n    for f, (refs, provenance) in found.items():\n        if (f in before or f.parent != dest.resolve() or f.is_symlink() or not f.is_file()\n                or f.suffix.lower() not in (\".zip\", \".srt\")\n                or f.stat().st_mtime < wall - 1 or not 0 < f.stat().st_size <= MAX_DOWNLOAD_BYTES):\n            continue\n        blob = f.read_bytes()\n        fresh.append((blob, {\"candidate_refs\": refs, \"provenance\": provenance,\n                             \"sha256\": _digest(blob), \"bytes\": len(blob), \"copied_to_job\": True}))\n    return fresh\n\n\ndef run_windows(request, run, profile, duration, fps):\n    \"\"\"Execute one bounded CLI call; never retry or infer file from final JSON.\"\"\"\n    task_started=time.monotonic()\n    timing={}\n    if os.name != \"nt\" or any(os.environ.get(k, \"\").lower() == \"true\" for k in (\"CI\", \"GITHUB_ACTIONS\")):\n        _hold(\"WINDOWS_OWNER_REQUIRED\")\n    ps = shutil.which(\"pwsh\")\n    if not ps or not profile.is_dir() or profile.is_symlink():\n        _hold(\"PROFILE_REQUIRED\")\n    cli = preflight_antigravity()\n    host = _verify_browser(ps, profile)\n    env = dict(os.environ)\n    for k in (\"GEMINI_API_KEY\", \"GOOGLE_API_KEY\", \"GOOGLE_GEMINI_BASE_URL\",\n              \"AGY_ADC_AUTH\", \"GOOGLE_CLOUD_PROJECT\", \"GOOGLE_CLOUD_QUOTA_PROJECT\"):\n        env.pop(k, None)\n    env.update(TTV_AGY_CLI=str(cli), TTV_AGY_MODEL=_validated_antigravity_alias(request.model, request.thinking_level))\n    # Do not parse human-oriented help output for each film: AGY 1.5.17\n    # writes --settings to stderr (HostOps 45833062581). Keep the actual\n    # session-local settings argument and existing unknown-effect handling.\n    override = _session_settings(run, Path.home())\n    try:\n        dest = _download_destination(profile)\n        before = {f.resolve() for f in dest.iterdir()}\n        baseline = _download_observation(profile, dest)\n        prompt = run / \"prompt.txt\"\n        prompt.write_text(request.prompt(duration_seconds=duration, fps=fps), encoding=\"utf-8\")\n        env.update(TTV_AGY_PROMPT=str(prompt), TTV_SESSION_SETTINGS=str(override))\n        cmd = \"$ErrorActionPreference='Stop'; $p=Get-Content -LiteralPath $env:TTV_AGY_PROMPT -Raw; & $env:TTV_AGY_CLI --model $env:TTV_AGY_MODEL --sandbox --settings $env:TTV_SESSION_SETTINGS --output-format stream-json -p $p; exit $LASTEXITCODE\"\n        wall = time.time()\n        _write(run / \"provider.started.json\", {\"started\": wall})\n        cli_started=time.monotonic()\n        timing[\"pre_cli_ms\"]=round((cli_started-task_started)*1000)\n        with (run / \"agy-stdout.jsonl\").open(\"xb\") as out, (run / \"agy-stderr.txt\").open(\"xb\") as err:\n            completed = run_observed_cli([ps, \"-NoProfile\", \"-NonInteractive\", \"-Command\", cmd],\n                run=run, started=cli_started, env=env, cwd=run, stdout=out, stderr=err, timeout=420)\n        cli_completed=time.monotonic()\n        timing[\"cli_ms\"]=round((cli_completed-cli_started)*1000)\n        if completed.returncode:\n            _hold(\"CLI_RESULT_UNKNOWN\")\n        stream = run / \"agy-stdout.jsonl\"\n        if not 0 < stream.stat().st_size <= MAX_JSON:\n            _hold(\"STREAM_INVALID\")\n        stdout = stream.read_text(encoding=\"utf-8\", errors=\"strict\")\n        try:\n            outcomes = _observed_outcomes(stdout, host)\n        except AgyEnglishUnavailable as exc:\n            if str(exc) != \"AGY_EN_NATIVE_ACCESS_BLOCKED\":\n                raise\n            # Do not continue navigating, download, or bypass an access denial.\n            # Reuse the existing no-effect reconciliation: completed CLI,\n            # complete trace/final result, and stable local download evidence.\n            if _finish_no_source(stdout, profile, dest, baseline, run,\n                                 expected=\"ACCESS_BLOCKED\"):\n                raise NativeTerminalAccessBlocked(\"AGY_EN_NATIVE_ACCESS_BLOCKED\") from None\n            raise\n        timing[\"parse_ms\"]=round((time.monotonic()-cli_completed)*1000)\n        download_observation_started=time.monotonic()\n        fresh = []\n        for attempt in range(12):\n            fresh = _fresh_downloads(profile, dest, before, wall)\n            if fresh:\n                break\n            time.sleep(1)\n        if not fresh and _finish_no_source(stdout, profile, dest, baseline, run):\n            raise NativeTerminalNoSource(\"AGY_EN_NATIVE_NO_SOURCE\")\n        if len(fresh) != 1:\n            _hold(\"DOWNLOAD_UNVERIFIED\")\n        data, artifact = fresh[0]\n        timing[\"artifact_observation_ms\"]=round((time.monotonic()-download_observation_started)*1000)\n        # Private copy is independently read back by the durable producer.\n        return BrowserEvidence(request.media, duration, fps, outcomes, (artifact,), data, True)\n    finally:\n        # Best-effort diagnostic sidecar, not a new product gate.\n        try:\n            timing[\"total_observed_ms\"]=round((time.monotonic()-task_started)*1000)\n            if \"pre_cli_ms\" in timing and \"cli_ms\" not in timing:\n                timing[\"cli_incomplete_observed_ms\"]=round((time.monotonic()-cli_started)*1000)\n            _write(run/\"cli-timing.json\",{\"schema\":\"TTV-CLI-PHASE-TIMING-V1\",**timing})\n        except OSError:\n            pass\n        override.unlink(missing_ok=True)\n\n\n\ndef _completed_download_failure_idle(profile, run):\n    \"\"\"Reconcile a completed CLI with no accepted download before a new request.\n\n    A timeout, live/partial download, late file, unknown history or access denial\n    is not a completed no-artifact failure. Preserve it for review.\n    \"\"\"\n    try:\n        terminal = _json(run / \"terminal.json\", 4096)\n        if (terminal.get(\"status\") != \"RESULT_UNKNOWN_REVIEW_REQUIRED\"\n                or terminal.get(\"reason\") != \"AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED\"\n                or any((run / name).exists() or (run / name).is_symlink()\n                       for name in (\"download.bin\", \"evidence.json\", \"verified.json\"))):\n            return False\n        timing = _json(run / \"cli-timing.json\", 4096)\n        wall = _json(run / \"provider.started.json\", 4096).get(\"started\")\n        if (timing.get(\"schema\") != \"TTV-CLI-PHASE-TIMING-V1\"\n                or type(timing.get(\"cli_ms\")) is not int or timing[\"cli_ms\"] < 0\n                or type(wall) not in (int, float) or not 0 < wall <= time.time()):\n            return False\n        dest = _download_destination(profile)\n        before = _download_observation(profile, dest)\n        if before is None:\n            return False\n        cutoff = int((wall + 11644473600) * 1000000)\n        history = profile / \"Default/History\"\n        with closing(sqlite3.connect(history.resolve().as_uri() + \"?mode=ro\", uri=True, timeout=3)) as con:\n            if con.execute(\"select 1 from downloads where start_time>=? and state=1 limit 1\",\n                           (cutoff,)).fetchone():\n                return False\n        if any(f.is_file() and f.suffix.lower() in (\".srt\", \".zip\")\n               and f.stat().st_mtime >= wall - 1 for f in dest.iterdir()):\n            return False\n        time.sleep(2)\n        return _download_observation(profile, dest) == before\n    except (OSError, ValueError, TypeError, AttributeError, sqlite3.Error, AgyEnglishUnavailable):\n        return False\n\n\nclass NativeBrowserProducer:\n    \"\"\"Existing Owner callback. Durable unknown-effect marker blocks replay.\n\n    On success the exact job evidence is retained, so a crash after acquisition\n    but before catalog/checkpoint creation does not trigger another AGY request.\n    Browser serialization does not serialize the separate LEAN120 workers.\n    \"\"\"\n    def __init__(self, *, profile, probe, execute=run_windows):\n        self.profile = profile\n        self.probe = probe\n        self.execute = execute\n        self._browser_lock = Lock()\n        self._priority_lock = Lock()\n        self._g1_waiting = 0\n\n    def __call__(self, request, cache_root):\n        # Announce G1 before waiting for the single browser.\n        with self._priority_lock:\n            self._g1_waiting += 1\n        try:\n            with self._browser_lock:\n                return self._acquire(request, cache_root)\n        finally:\n            with self._priority_lock:\n                self._g1_waiting -= 1\n\n    def _g1_pending(self):\n        with self._priority_lock:\n            return self._g1_waiting > 0\n\n\n    def _acquire(self, request, cache_root):\n        run = _job(cache_root, request.media)\n        parent = run.parent\n        parent.mkdir(parents=True, exist_ok=True)\n        if parent.is_symlink() or run.is_symlink():\n            _hold(\"PRIVATE_ROOT_INVALID\")\n        pending = parent / \"browser.pending\"\n        if run.is_dir() and (run / \"verified.json\").is_file():\n            proof, asset = _retained_verified(run, request.media)\n            if proof.media != request.media:\n                _hold(\"RETAINED_MEDIA_MISMATCH\")\n            # Recover the narrow crash window after a verified receipt but\n            # before releasing this job\\'s browser claim. Never clear another job.\n            if pending.is_file() and not pending.is_symlink() and pending.read_text(\"utf-8\") == run.name:\n                pending.unlink()\n            return proof\n        # A NEW Owner request may recover a completed no-artifact failure.\n        # The existing single Owner/browser lock serializes this reconciliation.\n        # Never replay an old event, discard a late download, or clear a live claim.\n        if self.execute is run_windows and pending.is_file() and not pending.is_symlink():\n            prior_key = pending.read_text(\"utf-8\").strip()\n            if re.fullmatch(r\"[0-9a-f]{64}\", prior_key):\n                prior = parent / prior_key\n                if (prior.is_dir() and not prior.is_symlink()\n                        and _completed_download_failure_idle(self.profile, prior)):\n                    if pending.read_text(\"utf-8\").strip() == prior_key:\n                        prior.rename(parent / (prior_key + \".download-failed-\" + uuid.uuid4().hex))\n                        pending.unlink()\n        # Recover only a known no-call attempt and preserve its audit.\n        recover = False\n        if run.exists():\n            terminal = _json(run / \"terminal.json\", 4096)\n            recover = (terminal.get(\"status\") == \"PRE_PROVIDER_BLOCKED\"\n                       and not (run / \"provider.started.json\").exists()\n                       and not (run / \"provider.started.json\").is_symlink()\n                       and not pending.exists() and not pending.is_symlink())\n            if not recover:\n                _hold(\"PRIOR_ATTEMPT_REVIEW_REQUIRED\")\n        try:\n            duration, fps = self.probe(request.media)\n            if not _valid_probe(duration, fps) and (duration, fps) != (None, None):\n                raise AgyEnglishUnavailable(\"AGY_EN_NATIVE_VIDEO_PROBE_REQUIRED\")\n        except (AgyEnglishUnavailable, OwnerTorrServerReadError, OSError, TimeoutError) as exc:\n            if str(exc) in (\"AGY_EN_NATIVE_MEDIA_CHANGED\", \"AGY_EN_NATIVE_MEDIA_ID_INVALID\"):\n                raise\n            raise NativeNoCall(\"AGY_EN_NATIVE_PRE_PROVIDER_BLOCKED\") from None\n        # One cross-process browser claim. Do not automatically remove a stale\n        # marker: PowerShell timeout may leave a native descendant alive.\n        try:\n            with pending.open(\"x\", encoding=\"utf-8\") as f:\n                f.write(run.name)\n                f.flush()\n                os.fsync(f.fileno())\n        except FileExistsError:\n            _hold(\"BROWSER_BUSY_OR_UNKNOWN\")\n        completed_artifact = False\n        try:\n            if recover:\n                run.rename(parent / (run.name + \".preprovider-\" + uuid.uuid4().hex))\n            run.mkdir()\n            proof = self.execute(request, run, self.profile, duration, fps)\n            # A returned synchronous browser receipt proves the invocation\n            # finished. A later source-quality rejection is not an uncertain\n            # browser effect. Keep the raw evidence even if the gate rejects.\n            completed_artifact = isinstance(proof, BrowserEvidence)\n            if not completed_artifact or (proof.duration_seconds, proof.fps) != (duration, fps):\n                _hold(\"PROBE_BINDING_MISMATCH\")\n            with (run / \"download.bin\").open(\"xb\") as f:\n                f.write(proof.download_bytes)\n                f.flush()\n                os.fsync(f.fileno())\n            if (run / \"download.bin\").read_bytes() != proof.download_bytes:\n                _hold(\"ARTIFACT_READBACK_MISMATCH\")\n            evidence = {\"media\": asdict(request.media), \"duration\": duration,\n                \"fps\": fps, \"outcomes\": proof.outcomes, \"artifacts\": proof.artifacts}\n            _write(run / \"evidence.json\", evidence)\n            observation = {}\n            asset = verify_evidence(request, proof, observation=observation)\n            evidence[\"timeline_observation\"] = observation\n            _write(run / \"evidence.json\", evidence)\n            _write(run / \"verified.json\", _receipt(request.media, asset))\n            if self.execute is run_windows:\n                close_completed_browser(shutil.which(\"pwsh\"), self.profile, 9555, run)\n            pending.unlink()\n            return proof\n        except Exception as exc:\n            pre_provider = self.execute is run_windows and not (run / \"provider.started.json\").exists()\n            terminal_no_source = isinstance(exc, NativeTerminalNoSource)\n            terminal_access_blocked = isinstance(exc, NativeTerminalAccessBlocked)\n            known = completed_artifact or pre_provider or terminal_no_source or terminal_access_blocked\n            status = (\"PRE_PROVIDER_BLOCKED\" if pre_provider else\n                      \"ACCESS_BLOCKED\" if terminal_access_blocked else\n                      \"NO_SOURCE\" if terminal_no_source else\n                      \"SOURCE_REJECTED\" if completed_artifact else \"RESULT_UNKNOWN_REVIEW_REQUIRED\")\n            if run.is_dir():\n                code = str(exc) if isinstance(exc, AgyEnglishUnavailable) and re.fullmatch(r\"AGY_EN_[A-Z0-9_]+\", str(exc)) else None\n                _write(run / \"terminal.json\", {\"status\": status,\n                    \"error_type\": type(exc).__name__, \"reason\": code})\n            if known:\n                if self.execute is run_windows and (completed_artifact or terminal_no_source or terminal_access_blocked):\n                    close_completed_browser(shutil.which(\"pwsh\"), self.profile, 9555, run)\n                pending.unlink()\n                if pre_provider:\n                    raise NativeNoCall(\"AGY_EN_NATIVE_PRE_PROVIDER_BLOCKED\") from None\n                if terminal_no_source:\n                    raise NativeTerminalNoSource(\"AGY_EN_NATIVE_NO_SOURCE\") from None\n                if terminal_access_blocked:\n                    raise NativeTerminalAccessBlocked(\"AGY_EN_NATIVE_ACCESS_BLOCKED\") from None\n                raise AgyEnglishUnavailable(\"AGY_EN_NATIVE_\" + status) from None\n            if isinstance(exc, AgyEnglishUnavailable) and str(exc) == \"AGY_EN_NATIVE_ACCESS_BLOCKED\":\n                # Keep the unknown-effect claim, but expose the actual failed boundary.\n                raise AgyEnglishUnavailable(\"AGY_EN_NATIVE_ACCESS_BLOCKED_RESULT_UNKNOWN\") from None\n            raise AgyEnglishUnavailable(\"AGY_EN_NATIVE_RESULT_UNKNOWN\") from None\n\n\ndef owner_native_runner(reader):\n    \"\"\"BT26's dedicated enrolled profile; no new browser or scheduled task.\"\"\"\n    root = Path(os.environ[\"LOCALAPPDATA\"]) / \"TorrentTVVietsub/NativeBrowserTest/CDP9555Profile\"\n    return NativeBrowserProducer(profile=root, probe=lambda media: probe_selected(reader, media))\n"}]
'@ | ConvertFrom-Json
function Fail([string]$reason) { throw ('SELECTOR_' + $reason) }
function Hash([string]$file) {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes([IO.File]::ReadAllText($file).Replace("`r`n","`n"))
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}
function BlobHash([string]$file) {
    $raw = [Text.UTF8Encoding]::new($false).GetBytes([IO.File]::ReadAllText($file).Replace("`r`n","`n"))
    $header = [Text.Encoding]::ASCII.GetBytes(('blob '+$raw.Length+[char]0))
    [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header+$raw))).ToLowerInvariant()
}
function ExactFile([string]$file) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
        ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Fail 'UNTRUSTED_SOURCE'
    }
}
function Task {
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    $taskSid = [string]$task.Principal.UserId
    if ($taskSid -notmatch '^S-\d+(?:-\d+){2,}$') {
        $taskSid = ([Security.Principal.NTAccount]::new($taskSid).Translate(
            [Security.Principal.SecurityIdentifier])).Value
    }
    if ($taskSid -cne $sid -or [string]$task.Principal.LogonType -ine 'Interactive' -or
        @($task.Actions).Count -ne 1 -or
        [string]$task.Actions[0].Arguments -notmatch '(?i)start-owner-session-agent\.ps1') {
        Fail 'TASK_IDENTITY_DRIFT'
    }
    return $task
}
function Workers {
    @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('python.exe','pythonw.exe','py.exe') -and
        [string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'
    })
}
function NoWork {
    $claim = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\subtitle-trials\.native-v13\browser.pending'
    # Deployment is not a provider retry. Preserve the old claim byte-for-byte.
    # Only the exact completed DOWNLOAD_UNVERIFIED receipt may coexist with install.
    if (Test-Path -LiteralPath $claim) {
        ExactFile $claim
        $key=[IO.File]::ReadAllText($claim).Trim()
        if($key -cnotmatch '^[a-f0-9]{64}
    $inbox = Join-Path $owner 'inbox'
    if (-not (Test-Path -LiteralPath $inbox -PathType Container)) { Fail 'INBOX_MISSING' }
    if (@(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json').Count -gt 0) {
        Fail 'PENDING_OWNER_EVENT'
    }
    NoP2InFlight
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        foreach ($pattern in @('batch-*.inflight','active.lock')) {
            if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter $pattern).Count -gt 0) {
                Fail 'P2_ACTIVE_OR_UNCERTAIN'
            }
        }
    }
}
function WaitOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 1
        if ([string](Task).State -cne 'Running') { continue }
        $healthPath = Join-Path $owner 'agent-health.json'
        if (-not (Test-Path -LiteralPath $healthPath -PathType Leaf)) { continue }
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw | ConvertFrom-Json
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            if ($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or
                $health.state -cne 'READY' -or [long]$health.pid -le 0 -or
                [long]$health.pid -eq $oldPid -or
                [long]$health.observed_utc_epoch -lt ($since - 2) -or
                $now - [long]$health.observed_utc_epoch -gt 30 -or
                [long]$health.observed_utc_epoch -gt $now) { continue }
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$health.pid)
            if ($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $identity = Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            if ($identity.ReturnValue -eq 0 -and $identity.Sid -ceq $sid) { return $true }
        } catch { continue }
    }
    return $false
}
function Quiesce {
    NoWork
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    # Windows may stop the scheduled-task wrapper yet leave its child Python
    # Owner process alive. The old six-file installer already handled this.
    # Stop only an exact, identity-verified Owner process, never arbitrary py.
    $left = @(Workers)
    if ($left.Count -gt 3) { Fail 'RESIDUAL_WORKER_COUNT_UNVERIFIED' }
    $allowed = @((Join-Path $entryRoot 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $entryRoot 'owner_session_bridge.py'))
    foreach ($worker in $left) {
        $matching = @($allowed | Where-Object {
            [string]$worker.CommandLine -and
            $worker.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
        if ($matching.Count -ne 1 -or $null -eq $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_IDENTITY_UNVERIFIED'
        }
    }
    foreach ($worker in $left) {
        NoP2InFlight
        if ([string](Task).State -ne 'Disabled') { Fail 'TASK_REENABLED_DURING_STOP' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
        if ($live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_CHANGED'
        }
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    Fail 'OWNER_WORKER_STILL_RUNNING'
}

function Destination($row){Join-Path $installed ([string]$row.path)}
function CurrentBlob([string]$file){
    if(!(Test-Path -LiteralPath $file)){return 'ABSENT'}
    ExactFile $file
    return BlobHash $file
}
function ReadReadyPid {
    $health=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$health.observed_utc_epoch
    if($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or $health.state -cne 'READY' -or $age -lt 0 -or $age -gt 30 -or [long]$health.pid -le 0){Fail 'OWNER_HEALTH_NOT_READY'}
    $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$health.pid)
    if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){Fail 'OWNER_PID_NOT_READY'}
    return [long]$health.pid
}
function RestoreOriginal {
    if(@(Workers).Count -ne 0){Quiesce}
    NoP2InFlight
    foreach($row in $recipe){
        $dest=Destination $row;$before=$original[$row.path];$actual=CurrentBlob $dest
        if($actual -ceq $before){continue}
        if($actual -cne $row.sha){Fail 'ROLLBACK_TARGET_DRIFT'}
        if($before -ceq 'ABSENT'){Remove-Item -LiteralPath $dest -Force;continue}
        $saved=Join-Path $backup $row.path
        if((CurrentBlob $saved) -cne $before){Fail 'ROLLBACK_BACKUP_DRIFT'}
        $temp=$dest+'.g1-rca-restore-'+[Guid]::NewGuid().ToString('N')
        [IO.File]::Copy($saved,$temp,$false)
        [IO.File]::Replace($temp,$dest,(Join-Path $backup ($row.path+'.failed')))
        if((CurrentBlob $dest) -cne $before){Fail 'ROLLBACK_HASH_DRIFT'}
    }
    if(!(WaitOwner $oldPid)){Fail 'ROLLBACK_OWNER_NOT_READY'}
}
$original=[ordered]@{}
try{
    $task=Task
    if([string]$task.State -notin @('Running','Ready')){Fail 'TASK_NOT_RUNNABLE'}
    $oldPid=ReadReadyPid
    $phase='BASELINE'
    foreach($row in $recipe){
        $dest=Destination $row;$actual=CurrentBlob $dest
        $expected=if($null -eq $row.old){'ABSENT'}else{[string]$row.old}
        if($actual -cne $expected -and $actual -cne $row.sha){Fail 'INSTALLED_BASELINE_DRIFT'}
        $original[$row.path]=$actual
        if($actual -ceq $row.sha){$count++}
    }
    if($count -eq $recipe.Count){$code='ALREADY_INSTALLED';$newPid=$oldPid}
    elseif($count -ne 0){Fail 'PARTIAL_INSTALL_NEEDS_RECONCILIATION'}
    else{
        NoWork
        $phase='STAGE'
        $stage=Join-Path $env:TEMP ('ttv-g1-rca-install-'+$request.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        foreach($row in $recipe){
            $file=Join-Path $stage $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::WriteAllText($file,[string]$row.source,[Text.UTF8Encoding]::new($false))
            if((CurrentBlob $file) -cne $row.sha){Fail 'SOURCE_HASH_DRIFT'}
        }
        $phase='BACKUP'
        $backup=Join-Path $owner ('backups\owner-pr264-'+$request.nonce)
        [IO.Directory]::CreateDirectory($backup)|Out-Null
        foreach($row in $recipe){
            if($original[$row.path] -eq 'ABSENT'){continue}
            $file=Join-Path $backup $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::Copy((Destination $row),$file,$false)
            if((CurrentBlob $file) -cne $original[$row.path]){Fail 'BACKUP_HASH_MISMATCH'}
        }
        [IO.File]::WriteAllText((Join-Path $backup 'recovery.json'),(@{source_commit=$sourceCommit;original=$original;target=@($recipe|ForEach-Object{@{path=$_.path;sha=$_.sha}})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $phase='STOP';Quiesce;NoP2InFlight
        $phase='APPLY'
        foreach($row in $recipe){
            $dest=Destination $row
            if((CurrentBlob $dest) -cne $original[$row.path]){Fail 'BASELINE_CHANGED'}
            $tmp=$dest+'.g1-rca-'+[Guid]::NewGuid().ToString('N')
            [IO.File]::Copy((Join-Path $stage $row.path),$tmp,$false)
            if((CurrentBlob $tmp) -cne $row.sha){Fail 'STAGE_HASH_DRIFT'}
            $touched=$true
            if($original[$row.path] -ceq 'ABSENT'){[IO.File]::Move($tmp,$dest)}
            else{[IO.File]::Replace($tmp,$dest,(Join-Path $backup ($row.path+'.displaced')))}
            if((CurrentBlob $dest) -cne $row.sha){Fail 'INSTALLED_HASH_DRIFT'}
        }
        $phase='START'
        if(!(WaitOwner $oldPid)){Fail 'NEW_OWNER_NOT_READY'}
        $newPid=ReadReadyPid
        foreach($row in $recipe){if((CurrentBlob (Destination $row)) -cne $row.sha){Fail 'POSTSTART_HASH_DRIFT'}}
        $count=$recipe.Count;$code='INSTALLED_OWNER_READY'
    }
}catch{
    $reason=[string]$_.Exception.Message
    if($stopped){
        try{
            if($touched){RestoreOriginal}
            elseif(@(Workers).Count -eq 0){if(!(WaitOwner $oldPid)){Fail 'OLD_OWNER_NOT_READY'}}
            else{Fail 'OWNER_STOP_UNCERTAIN'}
            $code='ROLLED_BACK_OWNER_READY';$count=0
        }catch{$code='ROLLBACK_UNCERTAIN';$count=0}
    }else{
        $code=if($reason -cmatch '^SELECTOR_[A-Z0-9_]{1,80}$'){$reason}else{'PRESTOP_'+$phase}
        $count=0
    }
}finally{
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
}
$target=Join-Path $spool ('Receipts\g1-rca-install-'+$request.nonce+'.json')
$record=@{schema='TTV-G1-RCA-OWNER-INSTALL-V1';nonce=$request.nonce;source=$sourceCommit;result=$code;phase=$phase;count=$count;old_pid=$oldPid;new_pid=$newPid}
[IO.File]::WriteAllText($target,($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G1_RCA_OWNER_INSTALL='+$code)
){Fail 'NATIVE_BROWSER_CLAIM_INVALID'}
        $job=Join-Path (Split-Path $claim -Parent) $key
        if(!(Test-Path -LiteralPath $job -PathType Container) -or ((Get-Item -LiteralPath $job).Attributes -band [IO.FileAttributes]::ReparsePoint)){Fail 'NATIVE_BROWSER_CLAIM_INVALID'}
        foreach($name in @('terminal.json','provider.started.json','cli-timing.json')){ExactFile (Join-Path $job $name)}
        $terminal=Get-Content -LiteralPath (Join-Path $job 'terminal.json') -Raw|ConvertFrom-Json
        $timing=Get-Content -LiteralPath (Join-Path $job 'cli-timing.json') -Raw|ConvertFrom-Json
        if($terminal.status -cne 'RESULT_UNKNOWN_REVIEW_REQUIRED' -or $terminal.reason -cne 'AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED' -or $timing.schema -cne 'TTV-CLI-PHASE-TIMING-V1' -or $null -eq $timing.PSObject.Properties['cli_ms'] -or [long]$timing.cli_ms -lt 0){Fail 'NATIVE_BROWSER_CLAIM_PRESENT'}
        foreach($name in @('download.bin','evidence.json','verified.json')){if(Test-Path -LiteralPath (Join-Path $job $name)){Fail 'NATIVE_BROWSER_ARTIFACT_PRESENT'}}
        # No process for this specific old invocation may still be running.
        $active=@(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
            $_.Name -match '^(agy|antigravity|pwsh|powershell|node|python|py)(\.exe)?
    $inbox = Join-Path $owner 'inbox'
    if (-not (Test-Path -LiteralPath $inbox -PathType Container)) { Fail 'INBOX_MISSING' }
    if (@(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json').Count -gt 0) {
        Fail 'PENDING_OWNER_EVENT'
    }
    NoP2InFlight
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        foreach ($pattern in @('batch-*.inflight','active.lock')) {
            if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter $pattern).Count -gt 0) {
                Fail 'P2_ACTIVE_OR_UNCERTAIN'
            }
        }
    }
}
function WaitOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 1
        if ([string](Task).State -cne 'Running') { continue }
        $healthPath = Join-Path $owner 'agent-health.json'
        if (-not (Test-Path -LiteralPath $healthPath -PathType Leaf)) { continue }
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw | ConvertFrom-Json
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            if ($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or
                $health.state -cne 'READY' -or [long]$health.pid -le 0 -or
                [long]$health.pid -eq $oldPid -or
                [long]$health.observed_utc_epoch -lt ($since - 2) -or
                $now - [long]$health.observed_utc_epoch -gt 30 -or
                [long]$health.observed_utc_epoch -gt $now) { continue }
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$health.pid)
            if ($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $identity = Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            if ($identity.ReturnValue -eq 0 -and $identity.Sid -ceq $sid) { return $true }
        } catch { continue }
    }
    return $false
}
function Quiesce {
    NoWork
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    # Windows may stop the scheduled-task wrapper yet leave its child Python
    # Owner process alive. The old six-file installer already handled this.
    # Stop only an exact, identity-verified Owner process, never arbitrary py.
    $left = @(Workers)
    if ($left.Count -gt 3) { Fail 'RESIDUAL_WORKER_COUNT_UNVERIFIED' }
    $allowed = @((Join-Path $entryRoot 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $entryRoot 'owner_session_bridge.py'))
    foreach ($worker in $left) {
        $matching = @($allowed | Where-Object {
            [string]$worker.CommandLine -and
            $worker.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
        if ($matching.Count -ne 1 -or $null -eq $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_IDENTITY_UNVERIFIED'
        }
    }
    foreach ($worker in $left) {
        NoP2InFlight
        if ([string](Task).State -ne 'Disabled') { Fail 'TASK_REENABLED_DURING_STOP' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
        if ($live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_CHANGED'
        }
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    Fail 'OWNER_WORKER_STILL_RUNNING'
}

function Destination($row){Join-Path $installed ([string]$row.path)}
function CurrentBlob([string]$file){
    if(!(Test-Path -LiteralPath $file)){return 'ABSENT'}
    ExactFile $file
    return BlobHash $file
}
function ReadReadyPid {
    $health=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$health.observed_utc_epoch
    if($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or $health.state -cne 'READY' -or $age -lt 0 -or $age -gt 30 -or [long]$health.pid -le 0){Fail 'OWNER_HEALTH_NOT_READY'}
    $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$health.pid)
    if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){Fail 'OWNER_PID_NOT_READY'}
    return [long]$health.pid
}
function RestoreOriginal {
    if(@(Workers).Count -ne 0){Quiesce}
    NoP2InFlight
    foreach($row in $recipe){
        $dest=Destination $row;$before=$original[$row.path];$actual=CurrentBlob $dest
        if($actual -ceq $before){continue}
        if($actual -cne $row.sha){Fail 'ROLLBACK_TARGET_DRIFT'}
        if($before -ceq 'ABSENT'){Remove-Item -LiteralPath $dest -Force;continue}
        $saved=Join-Path $backup $row.path
        if((CurrentBlob $saved) -cne $before){Fail 'ROLLBACK_BACKUP_DRIFT'}
        $temp=$dest+'.g1-rca-restore-'+[Guid]::NewGuid().ToString('N')
        [IO.File]::Copy($saved,$temp,$false)
        [IO.File]::Replace($temp,$dest,(Join-Path $backup ($row.path+'.failed')))
        if((CurrentBlob $dest) -cne $before){Fail 'ROLLBACK_HASH_DRIFT'}
    }
    if(!(WaitOwner $oldPid)){Fail 'ROLLBACK_OWNER_NOT_READY'}
}
$original=[ordered]@{}
try{
    $task=Task
    if([string]$task.State -notin @('Running','Ready')){Fail 'TASK_NOT_RUNNABLE'}
    $oldPid=ReadReadyPid
    $phase='BASELINE'
    foreach($row in $recipe){
        $dest=Destination $row;$actual=CurrentBlob $dest
        $expected=if($null -eq $row.old){'ABSENT'}else{[string]$row.old}
        if($actual -cne $expected -and $actual -cne $row.sha){Fail 'INSTALLED_BASELINE_DRIFT'}
        $original[$row.path]=$actual
        if($actual -ceq $row.sha){$count++}
    }
    if($count -eq $recipe.Count){$code='ALREADY_INSTALLED';$newPid=$oldPid}
    elseif($count -ne 0){Fail 'PARTIAL_INSTALL_NEEDS_RECONCILIATION'}
    else{
        NoWork
        $phase='STAGE'
        $stage=Join-Path $env:TEMP ('ttv-g1-rca-install-'+$request.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        foreach($row in $recipe){
            $file=Join-Path $stage $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::WriteAllText($file,[string]$row.source,[Text.UTF8Encoding]::new($false))
            if((CurrentBlob $file) -cne $row.sha){Fail 'SOURCE_HASH_DRIFT'}
        }
        $phase='BACKUP'
        $backup=Join-Path $owner ('backups\owner-avd06-'+$request.nonce)
        [IO.Directory]::CreateDirectory($backup)|Out-Null
        foreach($row in $recipe){
            if($original[$row.path] -eq 'ABSENT'){continue}
            $file=Join-Path $backup $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::Copy((Destination $row),$file,$false)
            if((CurrentBlob $file) -cne $original[$row.path]){Fail 'BACKUP_HASH_MISMATCH'}
        }
        [IO.File]::WriteAllText((Join-Path $backup 'recovery.json'),(@{source_commit=$sourceCommit;original=$original;target=@($recipe|ForEach-Object{@{path=$_.path;sha=$_.sha}})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $phase='STOP';Quiesce;NoP2InFlight
        $phase='APPLY'
        foreach($row in $recipe){
            $dest=Destination $row
            if((CurrentBlob $dest) -cne $original[$row.path]){Fail 'BASELINE_CHANGED'}
            $tmp=$dest+'.g1-rca-'+[Guid]::NewGuid().ToString('N')
            [IO.File]::Copy((Join-Path $stage $row.path),$tmp,$false)
            if((CurrentBlob $tmp) -cne $row.sha){Fail 'STAGE_HASH_DRIFT'}
            $touched=$true
            if($original[$row.path] -ceq 'ABSENT'){[IO.File]::Move($tmp,$dest)}
            else{[IO.File]::Replace($tmp,$dest,(Join-Path $backup ($row.path+'.displaced')))}
            if((CurrentBlob $dest) -cne $row.sha){Fail 'INSTALLED_HASH_DRIFT'}
        }
        $phase='START'
        if(!(WaitOwner $oldPid)){Fail 'NEW_OWNER_NOT_READY'}
        $newPid=ReadReadyPid
        foreach($row in $recipe){if((CurrentBlob (Destination $row)) -cne $row.sha){Fail 'POSTSTART_HASH_DRIFT'}}
        $count=$recipe.Count;$code='INSTALLED_OWNER_READY'
    }
}catch{
    $reason=[string]$_.Exception.Message
    if($stopped){
        try{
            if($touched){RestoreOriginal}
            elseif(@(Workers).Count -eq 0){if(!(WaitOwner $oldPid)){Fail 'OLD_OWNER_NOT_READY'}}
            else{Fail 'OWNER_STOP_UNCERTAIN'}
            $code='ROLLED_BACK_OWNER_READY';$count=0
        }catch{$code='ROLLBACK_UNCERTAIN';$count=0}
    }else{
        $code=if($reason -cmatch '^SELECTOR_[A-Z0-9_]{1,80}$'){$reason}else{'PRESTOP_'+$phase}
        $count=0
    }
}finally{
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
}
$target=Join-Path $spool ('Receipts\g1-rca-install-'+$request.nonce+'.json')
$record=@{schema='TTV-G1-RCA-OWNER-INSTALL-V1';nonce=$request.nonce;source=$sourceCommit;result=$code;phase=$phase;count=$count;old_pid=$oldPid;new_pid=$newPid}
[IO.File]::WriteAllText($target,($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G1_RCA_OWNER_INSTALL='+$code)
 -and
            $_.CommandLine -and $_.CommandLine.IndexOf($key,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        if($active.Count -ne 0){Fail 'NATIVE_BROWSER_JOB_PROCESS_PRESENT'}
    }
    $inbox = Join-Path $owner 'inbox'
    if (-not (Test-Path -LiteralPath $inbox -PathType Container)) { Fail 'INBOX_MISSING' }
    if (@(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json').Count -gt 0) {
        Fail 'PENDING_OWNER_EVENT'
    }
    NoP2InFlight
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        foreach ($pattern in @('batch-*.inflight','active.lock')) {
            if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter $pattern).Count -gt 0) {
                Fail 'P2_ACTIVE_OR_UNCERTAIN'
            }
        }
    }
}
function WaitOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 1
        if ([string](Task).State -cne 'Running') { continue }
        $healthPath = Join-Path $owner 'agent-health.json'
        if (-not (Test-Path -LiteralPath $healthPath -PathType Leaf)) { continue }
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw | ConvertFrom-Json
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            if ($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or
                $health.state -cne 'READY' -or [long]$health.pid -le 0 -or
                [long]$health.pid -eq $oldPid -or
                [long]$health.observed_utc_epoch -lt ($since - 2) -or
                $now - [long]$health.observed_utc_epoch -gt 30 -or
                [long]$health.observed_utc_epoch -gt $now) { continue }
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$health.pid)
            if ($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $identity = Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            if ($identity.ReturnValue -eq 0 -and $identity.Sid -ceq $sid) { return $true }
        } catch { continue }
    }
    return $false
}
function Quiesce {
    NoWork
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    # Windows may stop the scheduled-task wrapper yet leave its child Python
    # Owner process alive. The old six-file installer already handled this.
    # Stop only an exact, identity-verified Owner process, never arbitrary py.
    $left = @(Workers)
    if ($left.Count -gt 3) { Fail 'RESIDUAL_WORKER_COUNT_UNVERIFIED' }
    $allowed = @((Join-Path $entryRoot 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $entryRoot 'owner_session_bridge.py'))
    foreach ($worker in $left) {
        $matching = @($allowed | Where-Object {
            [string]$worker.CommandLine -and
            $worker.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
        if ($matching.Count -ne 1 -or $null -eq $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_IDENTITY_UNVERIFIED'
        }
    }
    foreach ($worker in $left) {
        NoP2InFlight
        if ([string](Task).State -ne 'Disabled') { Fail 'TASK_REENABLED_DURING_STOP' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
        if ($live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_CHANGED'
        }
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    Fail 'OWNER_WORKER_STILL_RUNNING'
}

function Destination($row){Join-Path $installed ([string]$row.path)}
function CurrentBlob([string]$file){
    if(!(Test-Path -LiteralPath $file)){return 'ABSENT'}
    ExactFile $file
    return BlobHash $file
}
function ReadReadyPid {
    $health=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$health.observed_utc_epoch
    if($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or $health.state -cne 'READY' -or $age -lt 0 -or $age -gt 30 -or [long]$health.pid -le 0){Fail 'OWNER_HEALTH_NOT_READY'}
    $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$health.pid)
    if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){Fail 'OWNER_PID_NOT_READY'}
    return [long]$health.pid
}
function RestoreOriginal {
    if(@(Workers).Count -ne 0){Quiesce}
    NoP2InFlight
    foreach($row in $recipe){
        $dest=Destination $row;$before=$original[$row.path];$actual=CurrentBlob $dest
        if($actual -ceq $before){continue}
        if($actual -cne $row.sha){Fail 'ROLLBACK_TARGET_DRIFT'}
        if($before -ceq 'ABSENT'){Remove-Item -LiteralPath $dest -Force;continue}
        $saved=Join-Path $backup $row.path
        if((CurrentBlob $saved) -cne $before){Fail 'ROLLBACK_BACKUP_DRIFT'}
        $temp=$dest+'.g1-rca-restore-'+[Guid]::NewGuid().ToString('N')
        [IO.File]::Copy($saved,$temp,$false)
        [IO.File]::Replace($temp,$dest,(Join-Path $backup ($row.path+'.failed')))
        if((CurrentBlob $dest) -cne $before){Fail 'ROLLBACK_HASH_DRIFT'}
    }
    if(!(WaitOwner $oldPid)){Fail 'ROLLBACK_OWNER_NOT_READY'}
}
$original=[ordered]@{}
try{
    $task=Task
    if([string]$task.State -notin @('Running','Ready')){Fail 'TASK_NOT_RUNNABLE'}
    $oldPid=ReadReadyPid
    $phase='BASELINE'
    foreach($row in $recipe){
        $dest=Destination $row;$actual=CurrentBlob $dest
        $expected=if($null -eq $row.old){'ABSENT'}else{[string]$row.old}
        if($actual -cne $expected -and $actual -cne $row.sha){Fail 'INSTALLED_BASELINE_DRIFT'}
        $original[$row.path]=$actual
        if($actual -ceq $row.sha){$count++}
    }
    if($count -eq $recipe.Count){$code='ALREADY_INSTALLED';$newPid=$oldPid}
    elseif($count -ne 0){Fail 'PARTIAL_INSTALL_NEEDS_RECONCILIATION'}
    else{
        NoWork
        $phase='STAGE'
        $stage=Join-Path $env:TEMP ('ttv-g1-rca-install-'+$request.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        foreach($row in $recipe){
            $file=Join-Path $stage $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::WriteAllText($file,[string]$row.source,[Text.UTF8Encoding]::new($false))
            if((CurrentBlob $file) -cne $row.sha){Fail 'SOURCE_HASH_DRIFT'}
        }
        $phase='BACKUP'
        $backup=Join-Path $owner ('backups\owner-avd06-'+$request.nonce)
        [IO.Directory]::CreateDirectory($backup)|Out-Null
        foreach($row in $recipe){
            if($original[$row.path] -eq 'ABSENT'){continue}
            $file=Join-Path $backup $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::Copy((Destination $row),$file,$false)
            if((CurrentBlob $file) -cne $original[$row.path]){Fail 'BACKUP_HASH_MISMATCH'}
        }
        [IO.File]::WriteAllText((Join-Path $backup 'recovery.json'),(@{source_commit=$sourceCommit;original=$original;target=@($recipe|ForEach-Object{@{path=$_.path;sha=$_.sha}})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $phase='STOP';Quiesce;NoP2InFlight
        $phase='APPLY'
        foreach($row in $recipe){
            $dest=Destination $row
            if((CurrentBlob $dest) -cne $original[$row.path]){Fail 'BASELINE_CHANGED'}
            $tmp=$dest+'.g1-rca-'+[Guid]::NewGuid().ToString('N')
            [IO.File]::Copy((Join-Path $stage $row.path),$tmp,$false)
            if((CurrentBlob $tmp) -cne $row.sha){Fail 'STAGE_HASH_DRIFT'}
            $touched=$true
            if($original[$row.path] -ceq 'ABSENT'){[IO.File]::Move($tmp,$dest)}
            else{[IO.File]::Replace($tmp,$dest,(Join-Path $backup ($row.path+'.displaced')))}
            if((CurrentBlob $dest) -cne $row.sha){Fail 'INSTALLED_HASH_DRIFT'}
        }
        $phase='START'
        if(!(WaitOwner $oldPid)){Fail 'NEW_OWNER_NOT_READY'}
        $newPid=ReadReadyPid
        foreach($row in $recipe){if((CurrentBlob (Destination $row)) -cne $row.sha){Fail 'POSTSTART_HASH_DRIFT'}}
        $count=$recipe.Count;$code='INSTALLED_OWNER_READY'
    }
}catch{
    $reason=[string]$_.Exception.Message
    if($stopped){
        try{
            if($touched){RestoreOriginal}
            elseif(@(Workers).Count -eq 0){if(!(WaitOwner $oldPid)){Fail 'OLD_OWNER_NOT_READY'}}
            else{Fail 'OWNER_STOP_UNCERTAIN'}
            $code='ROLLED_BACK_OWNER_READY';$count=0
        }catch{$code='ROLLBACK_UNCERTAIN';$count=0}
    }else{
        $code=if($reason -cmatch '^SELECTOR_[A-Z0-9_]{1,80}$'){$reason}else{'PRESTOP_'+$phase}
        $count=0
    }
}finally{
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
}
$target=Join-Path $spool ('Receipts\g1-rca-install-'+$request.nonce+'.json')
$record=@{schema='TTV-G1-RCA-OWNER-INSTALL-V1';nonce=$request.nonce;source=$sourceCommit;result=$code;phase=$phase;count=$count;old_pid=$oldPid;new_pid=$newPid}
[IO.File]::WriteAllText($target,($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G1_RCA_OWNER_INSTALL='+$code)
