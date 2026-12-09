Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$py=@'
import hashlib,json,os,pathlib,re,time
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
base=root.parent
state=base/"P2/auto-lean120-state"
recipe=[["p2-aisub/automatic_lean120_worker.py","e05e1bdb11d597a72e9c3002feafccbf0481c582","b4f258658179d93562c9dc7ccff7d1bd909fb295"],["p2-sub-discovery/automatic_vietsub_flow.py","68f7896d78a42909cd9ea49eb29b7c2c1da6b3a2","53f99634b295c16ae08e24c7d996ac7efa860231"],["p2-sub-discovery/dual_subtitle_catalog.py","0a661a03f9e7668d1ed3978bcd15fbdd85576def","6db3ce4de3d56c5808540b77dfbc07ed300d30c0"],["p2-sub-discovery/owner_embedded_smart_seek.py","037c6ecdcadef6692519ebe358b4a3031949405a","bee51dfccfb87bd060c86e340ac45dce8100be29"],["p2-sub-discovery/owner_torrserver_embedded_en.py","e7c5e189de575b7d4eb1b73f7bd7ba0334f8fab8","77ae7f2b5242371469ce6e08b6745da8fe65b1db"]]
def blob(p):
    if p.is_symlink() or not p.is_file():return ""
    raw=p.read_bytes().replace(b"\r\n",b"\n")
    return hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()
out=dict(health="UNVERIFIED",baseline=0,target=0,drift=0,pending=-1,active=-1,inflight=-1,native="UNVERIFIED",parallel="UNVERIFIED",pid_log="UNVERIFIED")
try:
    h=json.loads((root/"agent-health.json").read_bytes())
    if h.get("schema")=="TTV-OWNER-AGENT-HEALTH-V1" and h.get("state")=="READY" and 0<=time.time()-h["observed_utc_epoch"]<=30 and type(h["pid"]) is int and h["pid"]>0:
        out["health"]="READY_FRESH"
        with (root/"diagnostics/owner-full.log").open("rb") as f:
            end=f.seek(0,2); f.seek(max(0,end-16777216)); logs=f.read(16777216).decode("utf-8","replace").splitlines()
        if any(re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(h["pid"])+r" epoch=\d+",l) for l in logs):out["pid_log"]="MATCH"
    for path,old,new in recipe:
        x=blob(root/"app/poc"/path)
        out["baseline" if x==old else "target" if x==new else "drift"]+=1
    if (root/"inbox").is_dir():out["pending"]=sum(1 for p in (root/"inbox").glob("event-*.json"))
    if state.is_dir():
        out["active"]=sum(1 for p in state.rglob("active.lock"))
        out["inflight"]=sum(1 for p in state.rglob("batch-*.inflight"))
    claim=base/"subtitle-trials/.native-v13/browser.pending"
    if not claim.exists():out["native"]="ABSENT"
    elif claim.is_file() and not claim.is_symlink() and claim.stat().st_size==64:
        key=claim.read_text()
        if re.fullmatch(r"[a-f0-9]{64}",key):
            terminal=claim.parent/key/"terminal.json"
            if terminal.is_file() and not terminal.is_symlink() and 0<terminal.stat().st_size<=4096:
                if json.loads(terminal.read_bytes()).get("status")=="RESULT_UNKNOWN_REVIEW_REQUIRED":out["native"]="RETAINED_UNKNOWN"
    # Inspect current launcher assignment only, never claim process environment
    # from this separate helper's environment.
    candidates=list(root.glob("start-owner-session-agent.ps1"))
    if len(candidates)==1 and candidates[0].is_file() and candidates[0].stat().st_size<=262144:
        code=candidates[0].read_text(encoding="utf-8-sig")
        values=re.findall(r"(?im)^\s*\$env:TTV_LEAN120_PARALLEL_BATCHES\s*=\s*['\"]([123])['\"]\s*(?:#.*)?$",code)
        if len(set(values))==1:out["parallel"]="LAUNCHER_"+values[0]
except Exception:out["health"]="READ_INCOMPLETE"
print(json.dumps(out,separators=(",",":")))
'@
$tempPy=Join-Path $env:TEMP ('ttv-avd15-preflight-'+$rq.nonce+'.py')
try {
    [IO.File]::WriteAllText($tempPy,$py,[Text.UTF8Encoding]::new($false))
    $lines=@(& py -3 -I -B $tempPy 2>$null)
    $pythonExit=$LASTEXITCODE
} finally {Remove-Item -LiteralPath $tempPy -Force -ErrorAction SilentlyContinue}
if($pythonExit -ne 0 -or $lines.Count -ne 1){throw 'AVD15_READ_FAILED'}
$v=$lines[0]|ConvertFrom-Json
$doc=@{schema='TTV-AVD15-PREFLIGHT-V1';nonce=$rq.nonce;data=$v}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\avd15-preflight-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Depth 5 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output 'AVD15_PREFLIGHT_READ_COMPLETE'
