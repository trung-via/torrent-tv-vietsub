Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v3-9556-reconcile-r2-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,datetime,subprocess,urllib.request,os
root,spool,run=map(pathlib.Path,sys.argv[1:4]);nonce=sys.argv[4]
def write(p,v):p.write_text(json.dumps(v,ensure_ascii=True,sort_keys=True),encoding="utf-8")
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def finish(status,**data):
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",AGY_CALLS:0,PROVIDER_CALLS:0"]
    for i,(k,v) in enumerate(data.items(),1):
        s=str(v).upper().replace("-","_")
        if not re.fullmatch("[A-Z0-9_+]{1,90}",s):s="UNOBSERVED"
        lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{s}")
    write(run/"reconcile.json",{"status":status,**data})
    write(spool/"Receipts"/("g21-full-report-"+nonce+".json"),{"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines})
    print("G21_V3_RECONCILE_"+status)
def _decode_cold_metadata_outcome(output):
    """Decode a single complete structured value, not arbitrary text fragments.

    Accept a JSON value, an explicit JSON fence, or a single MCP text-content
    envelope or the explicit Chrome DevTools script-result wrapper. The caller still binds the outcome to the current request/page
    and the metadata-only field contract. Unknown formats remain unverified.
    """
    def parse(value):
        if not isinstance(value, str):
            return value
        value = value.strip()
        # Chrome DevTools MCP evaluate_script wraps its JSON result in a fence.
        prefix = "Script ran on page and returned:"
        if value.startswith(prefix):
            value = value[len(prefix):].lstrip()
            if not value.startswith("\x60\x60\x60json"):
                return None
        fence = re.fullmatch(r"\x60{3}(?:json)?\s*(.*?)\s*\x60{3}", value, re.S)
        if fence:
            value = fence.group(1)
        try:
            return json.loads(value)
        except ValueError:
            return None

    value = parse(output)
    if isinstance(value, dict) and set(value) == {"content"}:
        blocks = value["content"]
        if (not isinstance(blocks, list) or len(blocks) != 1
                or not isinstance(blocks[0], dict)
                or set(blocks[0]) != {"type", "text"}
                or blocks[0]["type"] != "text"):
            return None
        value = parse(blocks[0]["text"])
    return value if isinstance(value, dict) else None


def main():
    start=datetime.datetime(2026,11,29,10,52,0,tzinfo=datetime.timezone.utc).timestamp()
    end=datetime.datetime(2026,11,29,10,53,30,tzinfo=datetime.timezone.utc).timestamp()
    parent=root.parent/"subtitle-trials"/"movie-discovery"/".native-v13"
    hits=[]
    for p in parent.glob("g2-*/terminal.json"):
        if not start<=p.stat().st_mtime<=end:continue
        d=read(p)
        if d.get("reason")!="G2_COLD_STRUCTURED_METADATA_UNOBSERVED" or d.get("browser_restored") is not False:continue
        ts=list(p.parent.glob("*/agy-stdout.jsonl"))
        if len(ts)!=1 or ts[0].stat().st_size>16*1024*1024:continue
        t=ts[0]
        prompt=t.parent/"capture-prompt.txt"
        if prompt.is_file() and "Heart of the Beast (2026)" in prompt.read_text(encoding="utf-8"):hits.append((p,d,t))
    if len(hits)!=1:return finish("JOURNAL_UNVERIFIED",matches=len(hits))
    p,d,t=hits[0]
    # Inspect only representation and schema shape, never emit source payload,
    # media locators or candidate records. Synthetic value exercises the decoder.
    events=[json.loads(x) for x in t.read_text(encoding="utf-8").splitlines() if x.strip()]
    wrappers=0;objects=0;shape=0;fixture_ok=0;finals=[]
    for e in events:
        if not isinstance(e,dict):continue
        st=e.get("step_update")
        if isinstance(st,dict) and st.get("tool_name")=="call_mcp_tool":
            info=st.get("tool_info")
            if isinstance(info,dict) and not info.get("error") and not st.get("error"):
                o=info.get("output")
                if isinstance(o,str) and o.strip().startswith("Script ran on page and returned:"):
                    wrappers+=1
                    v=_decode_cold_metadata_outcome(o)
                    objects+=int(isinstance(v,dict))
                    shape+=int(isinstance(v,dict) and set(v)=={"request_id","status","candidates"} and isinstance(v.get("candidates"),list))
                    # Preserve framing only; replace all original data with synthetic metadata.
                    if re.fullmatch(r"Script ran on page and returned:\s*\x60{3}json\s*.*?\s*\x60{3}",o.strip(),re.S):
                        fixture={"request_id":"0"*32,"status":"MATCH_FOUND","candidates":[{"title":"Licensed fixture","year":2026}]}
                        probe=re.sub(r"(?<=\x60{3}json).*?(?=\x60{3}\s*$)","\n"+json.dumps(fixture)+"\n",o.strip(),flags=re.S)
                        fixture_ok+=int(_decode_cold_metadata_outcome(probe)==fixture)
        if e.get("event")=="result" and isinstance(e.get("result"),dict):finals.append(str(e["result"].get("response","")).strip())
    result={"wrapper_count":wrappers,"decoded_objects":objects,"schema_shape_count":shape,"synthetic_framing_pass":fixture_ok,"ack_count":finals.count("SNAPSHOT_RECEIVED"),"original_snapshot":int((t.parent/"captured-snapshot.json").exists())}
    pending=parent/"browser.pending"
    if not pending.is_file() or pending.is_symlink() or pending.read_text(encoding="utf-8")!=p.parent.name:
        return finish("MARKER_NOT_OWNED",**result)
    if finals!=["SNAPSHOT_RECEIVED"] or wrappers!=2 or d.get("cleanup_reason")!="G2_BROWSER_EFFECT_REVIEW_REQUIRED":
        return finish("TERMINAL_UNVERIFIED",**result)
    inbox=root.parent/"OwnerBridge"/"inbox"
    if not inbox.is_dir() or any(re.fullmatch(r"g2-[a-f0-9]{32}\.json",x.name) and not x.with_suffix(".receipt.json").exists() for x in inbox.glob("g2-*.json")):
        return finish("INBOX_NOT_IDLE",**result)
    # Validate listener ownership and no surviving 9556 MCP/job process.
    cmd=r"""
$ErrorActionPreference='Stop'
$l=@(Get-NetTCPConnection -State Listen -LocalPort 9556 -ErrorAction Stop)
$ids=@($l|Select-Object -ExpandProperty OwningProcess -Unique)
if($ids.Count -ne 1 -or @($l|Where-Object {$_.LocalAddress -notin @('127.0.0.1','::1')}).Count){exit 3}
$all=@(Get-CimInstance Win32_Process)
$p=@($all|Where-Object {$_.ProcessId -eq $ids[0]})
if($p.Count -ne 1 -or $p[0].Name -ne 'chrome.exe' -or $p[0].CommandLine -notmatch 'CDP9556MovieProfile'){exit 4}
$matchesOld=@($all|Where-Object {$_.Name -ne 'chrome.exe' -and $_.CommandLine -and ($_.CommandLine.Contains($env:TTV_OLD_RUN) -or ($_.CommandLine -match 'chrome-devtools-mcp' -and $_.CommandLine -match '9556'))})
$selfMatch=@($matchesOld|Where-Object {$_.ProcessId -eq $PID}).Count
$busy=@($matchesOld|Where-Object {$_.ProcessId -ne $PID})
Write-Output ('OBSERVER_MATCH='+$selfMatch)
Write-Output ('OTHER_MATCHES='+$busy.Count)
if($busy.Count){exit 5}
"""
    env=dict(os.environ,TTV_OLD_RUN=str(p.parent))
    cp=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command",cmd],env=env,capture_output=True,timeout=20)
    for name in ("OBSERVER_MATCH","OTHER_MATCHES"):
        matches=re.findall(r"(?m)^"+name+r"=(\d+)\s*$",cp.stdout.decode("utf-8",errors="replace"))
        if len(matches)==1:result[name.lower()]=int(matches[0])
    if cp.returncode:return finish("PROCESS_UNVERIFIED",process_code=cp.returncode,**result)
    if result.get("other_matches")!=0:return finish("PROCESS_EVIDENCE_MISSING",**result)
    op=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    def state():
        with op.open("http://127.0.0.1:9556/json/version",timeout=3) as f:v=json.load(f)
        with op.open("http://127.0.0.1:9556/json/list",timeout=3) as f:tabs=json.load(f)
        pages=[x for x in tabs if x.get("type")=="page"]
        if not str(v.get("webSocketDebuggerUrl","")).startswith("ws://127.0.0.1:9556/devtools/browser/") or len(pages)!=1 or pages[0].get("url") not in ("about:blank","chrome://newtab/","chrome://new-tab-page/"):return None
        return (v["webSocketDebuggerUrl"],pages[0].get("id"))
    first=state()
    if first is None or state()!=first:return finish("IDLE_BASELINE_UNVERIFIED",**result)
    if pending.read_text(encoding="utf-8")!=p.parent.name:return finish("MARKER_CHANGED",**result)
    # User authorized recovery of this exact abandoned job. Archive the lease
    # rather than deleting evidence; do not assert original browser restoration.
    archived=p.parent/"browser.pending.reconciled"
    if archived.exists():return finish("ARCHIVE_EXISTS",**result)
    pending.rename(archived)
    finish("IDLE_RECOVERED",marker_archived=int(archived.is_file()),original_restoration_proven=0,**result)
try:main()
except Exception as e:finish("LOCAL_ERROR",error_kind=type(e).__name__)

'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
