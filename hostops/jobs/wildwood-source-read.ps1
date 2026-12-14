$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$sid=[string]$task.Principal.UserId
if($sid -notmatch '^S-\d+(?:-\d+){2,}$'){$sid=([Security.Principal.NTAccount]::new($sid).Translate([Security.Principal.SecurityIdentifier])).Value}
$prof=@(Get-CimInstance Win32_UserProfile | Where-Object {$_.SID -ceq $sid})
if($prof.Count -ne 1){throw 'OWNER_PROFILE_UNVERIFIED'}
$base=Join-Path $prof[0].LocalPath 'AppData\Local\TorrentTVVietsub'
$owner=Join-Path $base 'OwnerBridge'
$snap=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') -Raw|ConvertFrom-Json
Write-Output ('WW_TASK='+$task.State)
Write-Output ('WW_SNAPSHOT_AGE='+([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch))
Write-Output ('WW_P3_STATE='+$snap.p3_state)
Write-Output ('WW_PENDING='+[int]$snap.p2.pending_events)
Write-Output ('WW_INFLIGHT='+[int]$snap.p2.inflight_count)
$code=@'
import pathlib,sys,json,re,time,hashlib
base=pathlib.Path(sys.argv[1]); owner=base/"OwnerBridge"; inbox=owner/"inbox"; cache=base/"subtitle-trials"; native=cache/".native-v13"
def out(k,v): print("WW_"+k+"="+str(v))
def obj(p):
    if p.is_symlink() or not p.is_file() or p.stat().st_size>1000000: return {}
    try: return json.loads(p.read_bytes())
    except (ValueError,OSError): return {}
def token(v): return v if isinstance(v,str) and re.fullmatch(r"[A-Z][A-Z0-9_]{0,100}",v) else "OTHER"
health=obj(owner/"agent-health.json")
out("OWNER_READY",health.get("state")=="READY")
out("HEALTH_AGE",round(time.time()-health.get("observed_utc_epoch",0)))
events=[]
for p in inbox.glob("event-*"):
    if not re.fullmatch(r"event-[a-f0-9]{32}\.(json|done|review|blocked|reset)",p.name): continue
    e=obj(p)
    if "wildwood" not in str(e.get("selected_video_filename","")).casefold(): continue
    events.append((p.stat().st_mtime,p,e))
events.sort(key=lambda x:x[0],reverse=True)
out("EVENT_COUNT",len(events))
ids=set()
sys.path.insert(0,str(owner/"app/poc/p2-sub-discovery"))
for i,(mt,p,e) in enumerate(events[:4]):
    ident=p.stem[6:]; ids.add(ident)
    claim=inbox/("claim-"+ident); retry=obj(inbox/("preprovider-retry-"+ident+".json"))
    fp=e.get("source_fingerprint","")
    out("EVENT_"+str(i)+"_STATE",p.suffix[1:].upper())
    out("EVENT_"+str(i)+"_AGE",round(time.time()-mt))
    out("EVENT_"+str(i)+"_MODE",str((e.get("authorized_selection") or {}).get("source_mode","ordinary")).upper())
    out("EVENT_"+str(i)+"_CLAIM",claim.is_file())
    out("EVENT_"+str(i)+"_RETRY",retry.get("attempts",0))
    if re.fullmatch(r"[a-f0-9]{64}",fp):
        try:
            from owner_selected_file_resolver import history_key
            run=native/history_key(cache,fp)
            terminal=obj(run/"terminal.json"); out("EVENT_"+str(i)+"_NATIVE_TERMINAL",token(terminal.get("status")))
            out("EVENT_"+str(i)+"_NATIVE_REASON",token(terminal.get("reason")))
            out("EVENT_"+str(i)+"_PROVIDER_STARTED",(run/"provider.started.json").is_file())
            out("EVENT_"+str(i)+"_VERIFIED",(run/"verified.json").is_file())
            out("EVENT_"+str(i)+"_BROWSER_CLAIM_MATCH",(native/"browser.pending").is_file() and (native/"browser.pending").read_text().strip()==run.name)
        except Exception as ex: out("EVENT_"+str(i)+"_NATIVE_READ_ERROR",type(ex).__name__)
pending=native/"browser.pending"
out("GLOBAL_BROWSER_PENDING",pending.is_file())
if pending.is_file() and not pending.is_symlink():
    k=pending.read_text().strip()
    if re.fullmatch(r"[a-f0-9]{64}",k):
        run=native/k; t=obj(run/"terminal.json"); timing=obj(run/"cli-timing.json")
        out("GLOBAL_TERMINAL",token(t.get("status")));out("GLOBAL_REASON",token(t.get("reason")))
        out("GLOBAL_PROVIDER_STARTED",(run/"provider.started.json").is_file())
        out("GLOBAL_CLI_COMPLETED",type(timing.get("cli_ms")) is int)
        out("GLOBAL_ARTIFACT",(run/"download.bin").is_file())
        out("GLOBAL_PENDING_AGE",round(time.time()-pending.stat().st_mtime))
log=owner/"diagnostics/owner-full.log"
if log.is_file() and not log.is_symlink():
    with log.open("rb") as f:
        f.seek(max(0,log.stat().st_size-2_000_000)); data=f.read().decode("utf-8","replace").splitlines()
    found=[]
    for i,line in enumerate(data):
        if not ("wildwood" in line.casefold() or any(x in line for x in ids)): continue
        stage=re.search(r"OWNER_FULL_TRACE ['\"]([A-Z_0-9]+)['\"]",line)
        if stage:
            codes=[]
            for l in data[i:min(i+16,len(data))]:
                if l!=line and "OWNER_FULL_TRACE" in l: break
                codes+=re.findall(r"\b(?:AGY_EN_NATIVE|SMART_SEEK|AUTO_LEAN120|RESOLVER|V3|OWNER_BRIDGE|P4|F3)_[A-Z0-9_]{2,90}\b",l)
            found.append(stage.group(1)+":"+(",".join(dict.fromkeys(codes)) or "NONE"))
    for row in found[-25:]: out("TRACE",row)
else: out("LOG_AVAILABLE",False)
out("READ_ONLY",True)
'@
$lines=@(& py -3 -I -B -c $code $base 2>$null)
if($LASTEXITCODE -ne 0){throw 'WW_OWNER_READ_FAILED'}
foreach($line in $lines){if($line -cmatch '^WW_[A-Z_0-9]+=[A-Za-z0-9_.,:-]{1,500}$'){Write-Output $line}}
