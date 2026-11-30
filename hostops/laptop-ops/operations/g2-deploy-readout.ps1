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
    modules={"automatic_vietsub_flow":"AUTO_FLOW","agy_opensubtitles_acquisition":"AGY_ACQ","agy_v13_native_producer":"AGY_NATIVE","agy_owner_warm_session":"AGY_WARM","owner_session_bridge":"BRIDGE","owner_p3_p4_runtime":"RUNTIME","cached_en_direct_handoff":"EN_HANDOFF","subtitle_api":"SUB_API","opensubtitles_client":"OST_CLIENT","agy_cli_provider":"AGY_CLI","lean120":"LEAN120"}
    frames=[]
    types=[]
    for l in seg:
        fm=re.search(r'File "([^"]+)", line (\d+), in ([A-Za-z_][A-Za-z0-9_]*)',l)
        if fm:
            name=re.split(r"[/\\]",fm[1])[-1].removesuffix(".py")
            if name in modules:frames.append((modules[name],int(fm[2])))
        ex=re.match(r"^\s*(?:[A-Za-z_][A-Za-z0-9_.]*\.)?(ValueError|RuntimeError|TypeError|KeyError|AttributeError|OSError|FileNotFoundError|PermissionError|TimeoutError|TimeoutExpired|ConnectionError|ConnectionResetError|JSONDecodeError|UnicodeDecodeError|SubtitleApiError|HTTPError|URLError|AssertionError|CalledProcessError|ImportError|ModuleNotFoundError)(?::\s*(.*))?$",l)
        if ex:types.append((ex[1].upper(),ex[2] or ""))
    kind,msg=types[-1] if types else ("UNKNOWN","")
    file,line=frames[-1] if frames else ("UNKNOWN",0)
    lower=msg.lower()
    category="OTHER"
    for k,pat in [("NO_MATCH",r"no (matching|suitable|valid|eligible|english|subtitle|candidate)|not found|no_match"),("ACCESS",r"captcha|cloudflare|forbidden|access denied|401|403"),("TIMEOUT",r"timed? ?out|timeout"),("CONFIG",r"not configured|not provisioned|configuration|missing.*key|not enabled"),("BROWSER",r"browser|cdp|devtools|mcp"),("DOWNLOAD",r"download|archive|zip"),("INDEX",r"index|fingerprint|digest|sha256"),("CUES",r"cue|subtitle.*parse|srt|vtt"),("CLI",r"agy|cli|provider|model")]:
        if re.search(pat,lower):category=k;break
    # Exports only fixed classes and source-module aliases, not exception text.
    return "E3_P2_ERR_"+kind+"_"+file+"_L"+str(line)+"_"+category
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
