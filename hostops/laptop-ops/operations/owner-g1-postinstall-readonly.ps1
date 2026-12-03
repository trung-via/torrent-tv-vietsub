# Read-only postinstall observation; no film, provider navigation or process start.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$py=@'
import pathlib,sys,json,re,time,hashlib
from urllib.request import build_opener,ProxyHandler
from urllib.parse import urlsplit
root=pathlib.Path(sys.argv[1])
out=dict(health="UNVERIFIED",modules=0,tab="UNVERIFIED",pending="UNVERIFIED",archive="UNVERIFIED",log_scope="UNVERIFIED",claimed=-1,finished=-1,blocked=-1,preprovider=-1,access_blocked=-1,unknown_access=-1,p4_200=-1,p4_204=-1,new_events=-1)
def blob(p):
    raw=p.read_text(encoding="utf-8-sig").encode("utf-8")
    return hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()
for name,expected in (("agy_v13_native_producer.py","6698d00ba2dfaba0f88118e8ada3af4e179a5582"),("owner_session_bridge.py","f2b3f8212509af8534fb6a6cdb303c67d181321a")):
    try:out["modules"]+=int(blob(root/"app/poc/p2-sub-discovery"/name)==expected)
    except Exception:pass
base=root.parent/"subtitle-trials/.native-v13"
for field,name in (("pending","browser.pending"),("archive","browser.pending.unknown-effect-20261203")):
    try:
        p=base/name
        out[field]="INVALID" if p.is_symlink() else "PRESENT" if p.is_file() else "ABSENT" if not p.exists() else "INVALID"
    except Exception:pass
try:
    op=build_opener(ProxyHandler({}))
    with op.open("http://127.0.0.1:9555/json/list",timeout=3) as f:tabs=[x for x in json.loads(f.read(65536)) if x.get("type")=="page"]
    if len(tabs)!=1:out["tab"]="AMBIGUOUS"
    else:
        v=tabs[0];u=urlsplit(v.get("url",""))
        if re.search(r"captcha|access denied|just a moment|making sure you.re not a bot|/\.within\.website/",str(v.get("title",""))+" "+str(v.get("url","")),re.I):out["tab"]="CHALLENGE"
        elif u.scheme=="https" and u.hostname in ("opensubtitles.org","www.opensubtitles.org"):out["tab"]="PROVIDER_TAB"
        else:out["tab"]="OTHER_TAB"
except Exception:out["tab"]="CDP_UNAVAILABLE"
try:
    h=json.loads((root/"agent-health.json").read_text(encoding="utf-8-sig"))
    if h.get("schema")=="TTV-OWNER-AGENT-HEALTH-V1" and h.get("state")=="READY" and 0<=time.time()-h["observed_utc_epoch"]<=30 and int(h["pid"])>0:
        import subprocess
        proc=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command","$p=Get-CimInstance Win32_Process -Filter ('ProcessId="+str(int(h["pid"]))+"'); if($p -and $p.CommandLine -match 'owner_p3_p4_entrypoint\\.py'){ 'READY' }"],capture_output=True,timeout=10,check=True)
        if proc.stdout.strip()==b"READY":out["health"]="READY_PID"
        log=root/"diagnostics/owner-full.log"
        with log.open("rb") as f:
            size=f.seek(0,2);off=max(0,size-8388608);f.seek(off);raw=f.read(8388608)
        if off:raw=raw.partition(b"\n")[2]
        lines=raw.decode("utf-8","replace").splitlines()
        starts=[i for i,l in enumerate(lines) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
        if starts:
            out["log_scope"]="CURRENT_PID"
            text="\n".join(lines[starts[-1]+1:])
            for field,needle in (("claimed","OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'"),("finished","OWNER_FULL_TRACE 'P2_EVENT_FINISHED'"),("blocked","OWNER_FULL_TRACE 'P2_EVENT_BLOCKED'"),("preprovider","OWNER_FULL_TRACE 'P2_PREPROVIDER_TRANSIENT'"),("access_blocked","OWNER_BRIDGE_BLOCK_REASON=AGY_EN_NATIVE_ACCESS_BLOCKED\n"),("unknown_access","OWNER_BRIDGE_BLOCK_REASON=AGY_EN_NATIVE_ACCESS_BLOCKED_RESULT_UNKNOWN"),("p4_200","P4_REVISION_HTTP_200"),("p4_204","P4_REVISION_HTTP_204")):out[field]=text.count(needle)
    else:out["health"]="STALE_OR_NOT_READY"
except Exception:pass
try:
    out["new_events"]=sum(1 for p in (root/"inbox").glob("event-*") if p.suffix in (".json",".done",".blocked",".review") and p.stat().st_mtime>=1796312371)
except Exception:pass
print(json.dumps(out,separators=(",",":")))
'@
$lines=@(& py -3 -I -B -c $py $root 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -ne 1){throw 'G1_POSTINSTALL_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-G1-POSTINSTALL-READ-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\g1-postinstall-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'G1_POSTINSTALL_READ_COMPLETE'
